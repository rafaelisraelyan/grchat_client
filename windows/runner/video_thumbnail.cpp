#include <windows.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace {

using Microsoft::WRL::ComPtr;

constexpr UINT kSize = 128;
constexpr UINT kMaxDimension = 4096;
constexpr UINT kMaxJpeg = 8 * 1024;
constexpr UINT kMaxTimelineFrames = 12;
constexpr auto kVideoStream = static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
constexpr UINT kBgrStride = kSize * 3;
using ThumbnailPixels = std::array<BYTE, kBgrStride * kSize>;

class WorkerMediaSession {
 public:
  WorkerMediaSession()
      : com_(CoInitializeEx(nullptr, COINIT_MULTITHREADED)),
        foundation_(SUCCEEDED(com_) ? MFStartup(MF_VERSION) : com_) {}

  ~WorkerMediaSession() {
    if (SUCCEEDED(foundation_)) MFShutdown();
    if (SUCCEEDED(com_)) CoUninitialize();
  }

  bool ready() const { return SUCCEEDED(foundation_); }

 private:
  const HRESULT com_;
  const HRESULT foundation_;
};

struct FrameArea {
  UINT left;
  UINT top;
  UINT width;
  UINT height;
};

bool ApertureAxis(MFOffset offset, LONG length, UINT storage,
                  UINT& origin, UINT& size) {
  if (offset.value < 0 || length <= 0 ||
      length > static_cast<LONG>(storage) - offset.value) {
    return false;
  }
  const UINT right = static_cast<UINT>(offset.value) + static_cast<UINT>(length);
  // Round fractional origins inward so RGB32 reads only whole visible pixels.
  const UINT left = static_cast<UINT>(offset.value) + (offset.fract != 0 ? 1 : 0);
  if (left >= right || (right == storage && offset.fract != 0)) return false;
  origin = left;
  size = right - left;
  return true;
}

FrameArea VisibleFrame(IMFMediaType* type, UINT width, UINT height) {
  for (const GUID* attribute : {&MF_MT_GEOMETRIC_APERTURE,
                                &MF_MT_MINIMUM_DISPLAY_APERTURE}) {
    MFVideoArea aperture{};
    UINT32 bytes = 0;
    FrameArea area{};
    if (SUCCEEDED(type->GetBlob(*attribute, reinterpret_cast<UINT8*>(&aperture),
                                sizeof(aperture), &bytes)) &&
        bytes == sizeof(aperture) &&
        ApertureAxis(aperture.OffsetX, aperture.Area.cx, width,
                     area.left, area.width) &&
        ApertureAxis(aperture.OffsetY, aperture.Area.cy, height,
                     area.top, area.height)) {
      return area;
    }
  }
  return {0, 0, width, height};
}

// Pack the center square of the visible RGB32 image into WIC BGR24.
bool CopyCenter(const BYTE* first_row, LONG pitch, UINT storage_width,
                const FrameArea& area, ThumbnailPixels& pixels) {
  const auto stride = static_cast<std::int64_t>(pitch);
  if (stride > -static_cast<std::int64_t>(storage_width) * 4 &&
      stride < static_cast<std::int64_t>(storage_width) * 4) {
    return false;
  }
  const UINT crop = std::min(area.width, area.height);
  const UINT left = area.left + (area.width - crop) / 2;
  const UINT top = area.top + (area.height - crop) / 2;
  for (UINT y = 0; y < kSize; ++y) {
    const UINT source_y = top + ((2 * y + 1) * crop) / (2 * kSize);
    const auto* row = first_row + static_cast<std::ptrdiff_t>(source_y) * pitch;
    for (UINT x = 0; x < kSize; ++x) {
      const UINT source_x = left + ((2 * x + 1) * crop) / (2 * kSize);
      std::memcpy(&pixels[y * kBgrStride + x * 3], row + source_x * 4, 3);
    }
  }
  return true;
}

bool ReadPixels(IMFSample* sample, IMFMediaType* type, UINT width, UINT height,
                ThumbnailPixels& pixels) {
  ComPtr<IMFMediaBuffer> buffer;
  if (FAILED(sample->ConvertToContiguousBuffer(&buffer))) return false;
  const auto area = VisibleFrame(type, width, height);
  ComPtr<IMF2DBuffer> surface;
  if (SUCCEEDED(buffer.As(&surface))) {
    BYTE* row = nullptr;
    LONG pitch = 0;
    if (FAILED(surface->Lock2D(&row, &pitch))) return false;
    const bool copied = CopyCenter(row, pitch, width, area, pixels);
    surface->Unlock2D();
    return copied;
  }

  UINT32 default_stride = 0;
  LONG pitch = 0;
  if (SUCCEEDED(type->GetUINT32(MF_MT_DEFAULT_STRIDE, &default_stride))) {
    pitch = static_cast<LONG>(default_stride);
  } else if (FAILED(MFGetStrideForBitmapInfoHeader(MFVideoFormat_RGB32.Data1,
                                                width, &pitch))) {
    return false;
  }
  const auto signed_pitch = static_cast<std::int64_t>(pitch);
  const auto abs_pitch = signed_pitch < 0 ? -signed_pitch : signed_pitch;
  BYTE* bytes = nullptr;
  DWORD length = 0;
  if (FAILED(buffer->Lock(&bytes, nullptr, &length))) return false;
  const auto last_row = abs_pitch * (height - 1);
  const bool in_bounds = last_row + static_cast<std::int64_t>(width) * 4 <= length;
  const bool copied = in_bounds &&
      CopyCenter(bytes + (pitch < 0 ? last_row : 0), pitch, width, area, pixels);
  buffer->Unlock();
  return copied;
}

ComPtr<IMFSourceReader> OpenVideo(const wchar_t* path) {
  ComPtr<IMFAttributes> options;
  ComPtr<IMFSourceReader> reader;
  ComPtr<IMFMediaType> output;
  constexpr auto all = static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS);
  if (FAILED(MFCreateAttributes(&options, 1)) ||
      FAILED(options->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE)) ||
      FAILED(MFCreateSourceReaderFromURL(path, options.Get(), &reader)) ||
      FAILED(reader->SetStreamSelection(all, FALSE)) ||
      FAILED(reader->SetStreamSelection(kVideoStream, TRUE)) ||
      FAILED(MFCreateMediaType(&output)) ||
      FAILED(output->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video)) ||
      FAILED(output->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32)) ||
      FAILED(reader->SetCurrentMediaType(kVideoStream, nullptr, output.Get()))) {
    return {};
  }
  return reader;
}

bool DecodeFrame(IMFSourceReader* reader, UINT start_ms, UINT* actual_ms,
                 ThumbnailPixels& pixels) {
  const auto desired = static_cast<LONGLONG>(start_ms) * 10000;
  if (desired != 0) {
    PROPVARIANT position{};
    position.vt = VT_I8;
    position.hVal.QuadPart = desired;
    if (FAILED(reader->SetCurrentPosition(GUID_NULL, position))) return false;
  }
  // A seek can land on the previous keyframe. Decode forward to the requested
  // position, keeping a bound on unusually long or damaged GOPs.
  const int maximum_samples = desired == 0 ? 8 : 240;
  for (int attempt = 0; attempt < maximum_samples; ++attempt) {
    ComPtr<IMFSample> sample;
    DWORD flags = 0;
    LONGLONG timestamp = 0;
    if (FAILED(reader->ReadSample(kVideoStream, 0, nullptr, &flags, &timestamp, &sample)) ||
        (flags & (MF_SOURCE_READERF_ERROR | MF_SOURCE_READERF_ENDOFSTREAM))) {
      return false;
    }
    if (!sample || (desired != 0 && timestamp < desired)) continue;
    ComPtr<IMFMediaType> actual;
    UINT width = 0;
    UINT height = 0;
    if (FAILED(reader->GetCurrentMediaType(kVideoStream, &actual)) ||
        FAILED(MFGetAttributeSize(actual.Get(), MF_MT_FRAME_SIZE, &width, &height)) ||
        width == 0 || height == 0 || width > kMaxDimension ||
        height > kMaxDimension) {
      return false;
    }
    *actual_ms = static_cast<UINT>(std::max<LONGLONG>(0, timestamp) / 10000);
    return ReadPixels(sample.Get(), actual.Get(), width, height, pixels);
  }
  return false;
}

UINT EncodeJpeg(IWICImagingFactory* factory, ThumbnailPixels& pixels,
                float quality, BYTE* bytes, UINT capacity) {
  ComPtr<IStream> stream;
  ComPtr<IWICBitmapEncoder> encoder;
  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> properties;
  if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) ||
      FAILED(factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder)) ||
      FAILED(encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache)) ||
      FAILED(encoder->CreateNewFrame(&frame, &properties))) {
    return 0;
  }
  wchar_t name[] = L"ImageQuality";
  PROPBAG2 property{};
  property.pstrName = name;
  VARIANT value{};
  value.vt = VT_R4;
  value.fltVal = quality;
  auto format = GUID_WICPixelFormat24bppBGR;
  if (FAILED(properties->Write(1, &property, &value)) ||
      FAILED(frame->Initialize(properties.Get())) ||
      FAILED(frame->SetSize(kSize, kSize)) ||
      FAILED(frame->SetPixelFormat(&format)) || format != GUID_WICPixelFormat24bppBGR ||
      FAILED(frame->WritePixels(kSize, kBgrStride, static_cast<UINT>(pixels.size()), pixels.data())) ||
      FAILED(frame->Commit()) || FAILED(encoder->Commit())) {
    return 0;
  }
  STATSTG stat{};
  if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart == 0 ||
      stat.cbSize.QuadPart > capacity ||
      FAILED(stream->Seek(LARGE_INTEGER{}, STREAM_SEEK_SET, nullptr))) {
    return 0;
  }
  const auto length = static_cast<ULONG>(stat.cbSize.QuadPart);
  ULONG read = 0;
  return SUCCEEDED(stream->Read(bytes, length, &read)) && read == length ? read : 0;
}

ComPtr<IWICImagingFactory> OpenImagingFactory() {
  ComPtr<IWICImagingFactory> factory;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&factory)))) {
    return {};
  }
  return factory;
}

UINT ReadThumbnail(IMFSourceReader* reader, IWICImagingFactory* factory,
                   UINT time_ms, UINT* actual_ms, BYTE* output, UINT capacity) {
  ThumbnailPixels pixels{};
  if (!DecodeFrame(reader, time_ms, actual_ms, pixels)) return 0;
  for (const float quality : {0.72f, 0.48f, 0.26f}) {
    const auto written = EncodeJpeg(factory, pixels, quality, output,
                                    std::min(capacity, kMaxJpeg));
    if (written != 0) return written;
  }
  return 0;
}

}  // namespace

// Called only on a Dart worker isolate. Returns zero when codec support is
// unavailable or the optional thumbnail cannot be generated.
extern "C" __declspec(dllexport) std::uint32_t GrchatExtractVideoThumbnail(
    const wchar_t* path, std::uint8_t* output, std::uint32_t capacity) {
  if (!path || !output || capacity == 0) return 0;
  const WorkerMediaSession session;
  if (!session.ready()) return 0;
  const auto reader = OpenVideo(path);
  const auto factory = OpenImagingFactory();
  UINT actual = 0;
  return reader && factory
      ? ReadThumbnail(reader.Get(), factory.Get(), 0, &actual, output, capacity)
      : 0;
}

// Caller provides count JPEG slots of kMaxJpeg bytes and two count-item output
// arrays. Each nonempty slot is an independent frame from the same reader.
extern "C" __declspec(dllexport) std::uint32_t GrchatExtractVideoTimeline(
    const wchar_t* path, const std::uint32_t* times, std::uint32_t count,
    std::uint8_t* output, std::uint32_t* lengths, std::uint32_t* positions) {
  if (!path || !times || !output || !lengths || !positions ||
      count == 0 || count > kMaxTimelineFrames) return 0;
  const WorkerMediaSession session;
  if (!session.ready()) return 0;
  const auto reader = OpenVideo(path);
  const auto factory = OpenImagingFactory();
  if (!reader || !factory) return 0;
  UINT written = 0;
  for (UINT i = 0; i < count; ++i) {
    lengths[i] = ReadThumbnail(reader.Get(), factory.Get(), times[i],
                               &positions[i], &output[i * kMaxJpeg], kMaxJpeg);
    if (lengths[i] != 0) ++written;
  }
  return written;
}
