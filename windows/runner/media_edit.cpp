#include <windows.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <wrl/client.h>
#include <winrt/Windows.Foundation.h>
#include <string>
#include <winrt/Windows.Media.MediaProperties.h>
#include <winrt/Windows.Media.Transcoding.h>
#include <winrt/Windows.Storage.h>

#include <algorithm>
#include <chrono>
#include <cstdint>

namespace {

using Microsoft::WRL::ComPtr;
using winrt::Windows::Media::MediaProperties::AudioEncodingQuality;
using winrt::Windows::Media::MediaProperties::MediaEncodingProfile;
using winrt::Windows::Media::MediaProperties::VideoEncodingQuality;
using winrt::Windows::Media::Transcoding::MediaTranscoder;
using winrt::Windows::Storage::StorageFile;

constexpr DWORD kAudio = static_cast<DWORD>(MF_SOURCE_READER_FIRST_AUDIO_STREAM);
constexpr DWORD kVideo = static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
constexpr DWORD kAll = static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS);
constexpr std::int64_t kTicksPerMillisecond = 10000;
constexpr UINT kPeaks = 96;

struct FoundationSession {
  FoundationSession() { winrt::check_hresult(MFStartup(MF_VERSION)); }
  ~FoundationSession() { MFShutdown(); }
};

void RequireSubtype(IMFMediaType* type, const GUID& expected) {
  GUID subtype{};
  winrt::check_hresult(type->GetGUID(MF_MT_SUBTYPE, &subtype));
  if (subtype != expected) winrt::throw_hresult(MF_E_INVALIDMEDIATYPE);
}

std::int64_t MediaDuration(IMFSourceReader* reader) {
  PROPVARIANT value{};
  const HRESULT status = reader->GetPresentationAttribute(
      static_cast<DWORD>(MF_SOURCE_READER_MEDIASOURCE), MF_PD_DURATION, &value);
  const auto duration = value.vt == VT_UI8 ? value.uhVal.QuadPart : 0;
  PropVariantClear(&value);
  winrt::check_hresult(status);
  return static_cast<std::int64_t>(duration);
}

void ReadWaveform(IMFSourceReader* reader, std::int64_t duration, UINT count,
                  std::uint8_t* peaks) {
  ComPtr<IMFMediaType> pcm;
  ComPtr<IMFMediaType> actual;
  winrt::check_hresult(MFCreateMediaType(&pcm));
  winrt::check_hresult(pcm->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio));
  winrt::check_hresult(pcm->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM));
  winrt::check_hresult(pcm->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16));
  winrt::check_hresult(reader->SetStreamSelection(kAll, FALSE));
  winrt::check_hresult(reader->SetStreamSelection(kAudio, TRUE));
  winrt::check_hresult(reader->SetCurrentMediaType(kAudio, nullptr, pcm.Get()));
  winrt::check_hresult(reader->GetCurrentMediaType(kAudio, &actual));
  UINT32 channels = 0, rate = 0, bits = 0;
  winrt::check_hresult(actual->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &channels));
  winrt::check_hresult(actual->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate));
  winrt::check_hresult(actual->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &bits));
  if (channels == 0 || rate == 0 || bits != 16) {
    winrt::throw_hresult(MF_E_INVALIDMEDIATYPE);
  }
  std::fill_n(peaks, count, std::uint8_t{0});
  for (;;) {
    DWORD flags = 0;
    LONGLONG timestamp = 0;
    ComPtr<IMFSample> sample;
    winrt::check_hresult(reader->ReadSample(kAudio, 0, nullptr, &flags,
                                           &timestamp, &sample));
    if (flags & MF_SOURCE_READERF_ERROR) winrt::throw_hresult(E_FAIL);
    if (sample) {
      ComPtr<IMFMediaBuffer> buffer;
      winrt::check_hresult(sample->ConvertToContiguousBuffer(&buffer));
      BYTE* data = nullptr;
      DWORD bytes = 0;
      winrt::check_hresult(buffer->Lock(&data, nullptr, &bytes));
      const auto* samples = reinterpret_cast<const std::int16_t*>(data);
      const auto sample_count = bytes / sizeof(std::int16_t);
      for (std::size_t i = 0; i < sample_count; i += channels) {
        const auto elapsed = std::max<std::int64_t>(0, timestamp +
            static_cast<std::int64_t>(i / channels) * 10'000'000 / rate);
        const auto index = std::min<std::int64_t>(count - 1,
                                                 elapsed * count / duration);
        for (std::size_t channel = 0;
             channel < channels && i + channel < sample_count; ++channel) {
          const int value = samples[i + channel];
          const int magnitude = value < 0 ? -value : value;
          const auto peak = static_cast<std::uint8_t>(magnitude * 255 / 32768);
          peaks[index] = std::max(peaks[index], peak);
        }
      }
      winrt::check_hresult(buffer->Unlock());
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) return;
  }
}

void Inspect(const wchar_t* path, bool video, std::uint32_t* info,
             std::uint8_t* peaks, std::uint32_t max_duration_ms) {
  FoundationSession media;
  ComPtr<IMFSourceReader> reader;
  winrt::check_hresult(MFCreateSourceReaderFromURL(path, nullptr, &reader));
  const auto duration = MediaDuration(reader.Get());
  const auto milliseconds = (duration + kTicksPerMillisecond / 2) /
                            kTicksPerMillisecond;
  if (milliseconds <= 0 || milliseconds > max_duration_ms) {
    winrt::throw_hresult(MF_E_INVALIDMEDIATYPE);
  }
  ComPtr<IMFMediaType> audio;
  winrt::check_hresult(reader->GetNativeMediaType(kAudio, 0, &audio));
  RequireSubtype(audio.Get(), MFAudioFormat_AAC);
  info[0] = static_cast<std::uint32_t>(milliseconds);
  if (video) {
    ComPtr<IMFMediaType> type;
    winrt::check_hresult(reader->GetNativeMediaType(kVideo, 0, &type));
    RequireSubtype(type.Get(), MFVideoFormat_H264);
    winrt::check_hresult(MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE,
                                           &info[1], &info[2]));
  } else {
    info[3] = static_cast<UINT>(std::clamp(milliseconds / 35,
                                          std::int64_t{1}, std::int64_t{kPeaks}));
    ReadWaveform(reader.Get(), duration, info[3], peaks);
  }
}

}  // namespace

// info is four uint32 values: duration in milliseconds, width, height,
// waveform length. peaks holds up to 96 decoded PCM peaks for AAC messages.
extern "C" __declspec(dllexport) std::int32_t GrchatTrimMedia(
    const wchar_t* source, const wchar_t* destination, std::uint32_t video,
    std::uint32_t start_ms, std::uint32_t end_ms, std::uint32_t width,
    std::uint32_t height, std::uint32_t max_duration_ms,
    std::uint32_t* info, std::uint8_t* peaks) {
  if (!source || !destination || !info || !peaks || start_ms >= end_ms ||
      (video && (width < 2 || height < 2 || width > 4096 || height > 4096 ||
                 width % 2 != 0 || height % 2 != 0))) {
    return E_INVALIDARG;
  }
  const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(hr)) return hr;
  std::fill_n(info, 4, 0);
  HRESULT status = S_OK;
  try {
    {
      const auto input = StorageFile::GetFileFromPathAsync(source).get();
      const auto output = StorageFile::GetFileFromPathAsync(destination).get();
      const auto profile = video
          ? MediaEncodingProfile::CreateMp4(VideoEncodingQuality::HD720p)
          : MediaEncodingProfile::CreateM4a(AudioEncodingQuality::Auto);
      if (video) {
        auto stream = profile.Video();
        stream.Width(width);
        stream.Height(height);
        // Keeps a complete 60-second video, AAC and container overhead
        // within the existing 24 MiB wire budget.
        stream.Bitrate(2'800'000);
      } else {
        // Match the native voice recorder and its 12 MiB upload contract.
        auto stream = profile.Audio();
        stream.ChannelCount(1);
        stream.SampleRate(44'100);
        stream.Bitrate(96'000);
      }
      MediaTranscoder transcoder;
      transcoder.HardwareAccelerationEnabled(false);
      transcoder.AlwaysReencode(true);
      transcoder.TrimStartTime(std::chrono::milliseconds(start_ms));
      transcoder.TrimStopTime(std::chrono::milliseconds(end_ms));
      const auto prepared = transcoder.PrepareFileTranscodeAsync(input, output, profile).get();
      if (!prepared.CanTranscode()) winrt::throw_hresult(MF_E_TOPO_CODEC_NOT_FOUND);
      prepared.TranscodeAsync().get();
    }
    Inspect(destination, video != 0, info, peaks, max_duration_ms);
  } catch (const winrt::hresult_error& error) {
    status = error.code().value;
  } catch (...) {
    status = E_FAIL;
  }
  CoUninitialize();
  return status;
}

// Camera Windows cannot pause a capture. Each resume starts a new local
// segment. Only the rendered MP4 enters the normal inspection/upload path.
extern "C" __declspec(dllexport) std::int32_t GrchatJoinSegments(
    const wchar_t* target, std::uint32_t count) {
  if (!target || count < 2) return E_INVALIDARG;
  const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(hr)) return hr;
  HRESULT status = S_OK;
  try {
    FoundationSession session;
    ComPtr<IMFSinkWriter> writer;
    winrt::check_hresult(MFCreateSinkWriterFromURL(target, nullptr, nullptr, &writer));
    DWORD streams[2] = {};
    LONGLONG offset = 0;
    for (std::uint32_t index = 0; index < count; ++index) {
      const auto path = std::wstring(target) + L"." + std::to_wstring(index) + L".mp4";
      ComPtr<IMFSourceReader> reader;
      winrt::check_hresult(MFCreateSourceReaderFromURL(path.c_str(), nullptr, &reader));
      // Pass through the two compressed streams from the same camera session.
      // Keep relative audio/video timing, but remove wall-clock gaps on pause.
      DWORD inputs[2] = {};
      for (DWORD track = 0; track < 2; ++track) {
        const DWORD stream = track == 0 ? kVideo : kAudio;
        ComPtr<IMFMediaType> type;
        winrt::check_hresult(reader->GetNativeMediaType(stream, 0, &type));
        RequireSubtype(type.Get(), track == 0 ? MFVideoFormat_H264 : MFAudioFormat_AAC);
        winrt::check_hresult(reader->SetCurrentMediaType(stream, nullptr, type.Get()));
        if (index == 0) {
          winrt::check_hresult(writer->AddStream(type.Get(), &streams[track]));
          winrt::check_hresult(writer->SetInputMediaType(streams[track], type.Get(), nullptr));
        }
      }
      if (index == 0) winrt::check_hresult(writer->BeginWriting());
      LONGLONG end = offset;
      LONGLONG origin = -1;
      bool received[2] = {};
      for (DWORD track = 0; track < 2; ++track) {
        const DWORD stream = track == 0 ? kVideo : kAudio;
        while (true) {
          ComPtr<IMFSample> sample;
          DWORD flags = 0;
          LONGLONG time = 0;
          winrt::check_hresult(reader->ReadSample(stream, 0, &inputs[track], &flags, &time, &sample));
          if (flags & MF_SOURCE_READERF_ERROR) winrt::throw_hresult(E_FAIL);
          if (sample) {
            if (origin < 0) origin = (std::max)(time, 0LL);
            LONGLONG duration = 0;
            winrt::check_hresult(sample->GetSampleDuration(&duration));
            const auto stamp = offset + (std::max)(0LL, time - origin);
            winrt::check_hresult(sample->SetSampleTime(stamp));
            UINT64 decode = 0;
            if (SUCCEEDED(sample->GetUINT64(MFSampleExtension_DecodeTimestamp, &decode))) {
              const auto dts = offset + (std::max)(0LL, static_cast<LONGLONG>(decode) - origin);
              winrt::check_hresult(sample->SetUINT64(MFSampleExtension_DecodeTimestamp, static_cast<UINT64>(dts)));
            }
            winrt::check_hresult(writer->WriteSample(streams[track], sample.Get()));
            received[track] = true;
            end = (std::max)(end, stamp + duration);
          }
          if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
        }
      }
      if (!received[0] || !received[1]) winrt::throw_hresult(MF_E_INVALIDMEDIATYPE);
      offset = end;
    }
    winrt::check_hresult(writer->Finalize());
  } catch (const winrt::hresult_error& error) {
    status = error.code().value;
  } catch (...) {
    status = E_FAIL;
  }
  CoUninitialize();
  return status;
}
