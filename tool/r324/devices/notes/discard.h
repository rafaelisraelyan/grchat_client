// Test-only adapter for the two private plugin copies built by run-notes.ps1.
// The supplied IStream can seek and count bytes. Write never accesses the
// caller's memory. Read, Clone and CopyTo cannot return any media.
#pragma once

#include <mfapi.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <mfcaptureengine.h>
#include <wrl/implements.h>
#include <wrl/client.h>
#include <atomic>
#include <cstdint>
#include <mutex>

namespace discard_lab {
using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;

static std::atomic<uint64_t> bytes{0};
static std::atomic<uint64_t> attempts{0};
static std::atomic<bool> refuse{false};

extern "C" __declspec(dllexport) uint64_t GrChatDiscardProbe(int code) {
  switch (code) {
    case 0: return 0x47524324;
    case 1: return bytes.load();
    case 2: return attempts.load();
    case 3: refuse.store(true); return 1;
    default: return 0;
  }
}

class Discard final : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IStream> {
 public:
  STDMETHODIMP Write(const void*, ULONG count, ULONG* written) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (count > limit_ - position_) return STG_E_MEDIUMFULL;
    position_ += count;
    if (position_ > length_) length_ = position_;
    bytes.fetch_add(count);
    if (written) *written = count;
    return S_OK;
  }
  STDMETHODIMP Read(void*, ULONG, ULONG* read) override {
    if (read) *read = 0;
    return S_FALSE;
  }
  STDMETHODIMP Seek(LARGE_INTEGER offset, DWORD origin,
                    ULARGE_INTEGER* result) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (origin != STREAM_SEEK_SET && origin != STREAM_SEEK_CUR &&
        origin != STREAM_SEEK_END) return STG_E_INVALIDFUNCTION;
    const auto base = origin == STREAM_SEEK_CUR ? position_ :
                      origin == STREAM_SEEK_END ? length_ : 0;
    if (offset.QuadPart < -static_cast<int64_t>(base) ||
        offset.QuadPart > static_cast<int64_t>(limit_ - base)) {
      return STG_E_INVALIDFUNCTION;
    }
    position_ = static_cast<uint64_t>(static_cast<int64_t>(base) + offset.QuadPart);
    if (result) result->QuadPart = position_;
    return S_OK;
  }
  STDMETHODIMP SetSize(ULARGE_INTEGER requestedSize) override {
    std::lock_guard<std::mutex> lock(mutex_);
    if (requestedSize.QuadPart > limit_) return STG_E_MEDIUMFULL;
    length_ = requestedSize.QuadPart;
    return S_OK;
  }
  STDMETHODIMP Stat(STATSTG* result, DWORD) override {
    if (!result) return E_POINTER;
    std::lock_guard<std::mutex> lock(mutex_);
    *result = {};
    result->type = STGTY_STREAM;
    result->cbSize.QuadPart = length_;
    result->grfMode = STGM_WRITE;
    return S_OK;
  }
  STDMETHODIMP Commit(DWORD) override { return S_OK; }
  STDMETHODIMP Revert() override { return E_NOTIMPL; }
  STDMETHODIMP CopyTo(IStream*, ULARGE_INTEGER, ULARGE_INTEGER*,
                     ULARGE_INTEGER*) override { return E_NOTIMPL; }
  STDMETHODIMP LockRegion(ULARGE_INTEGER, ULARGE_INTEGER,
                         DWORD) override { return E_NOTIMPL; }
  STDMETHODIMP UnlockRegion(ULARGE_INTEGER, ULARGE_INTEGER,
                           DWORD) override { return E_NOTIMPL; }
  STDMETHODIMP Clone(IStream**) override { return E_NOTIMPL; }
 private:
  static constexpr uint64_t limit_ = 1ULL << 30;
  std::mutex mutex_;
  uint64_t position_ = 0;
  uint64_t length_ = 0;
};

inline HRESULT CreateStream(IMFByteStream** out) {
  attempts.fetch_add(1);
  if (refuse.exchange(false)) return E_ACCESSDENIED;
  auto discard = Microsoft::WRL::Make<Discard>();
  if (!discard) return E_OUTOFMEMORY;
  return MFCreateMFByteStreamOnStream(discard.Get(), out);
}

inline HRESULT BindCamera(IMFCaptureRecordSink* sink) {
  ComPtr<IMFByteStream> stream;
  const auto hr = CreateStream(&stream);
  if (FAILED(hr)) return hr;
  return sink->SetOutputByteStream(stream.Get(), MFTranscodeContainerType_MPEG4);
}

inline HRESULT VoiceWriter(IMFSinkWriter** writer) {
  ComPtr<IMFByteStream> stream;
  auto hr = CreateStream(&stream);
  if (FAILED(hr)) return hr;
  ComPtr<IMFAttributes> attrs;
  hr = MFCreateAttributes(&attrs, 1);
  if (FAILED(hr)) return hr;
  hr = attrs->SetGUID(MF_TRANSCODE_CONTAINERTYPE, MFTranscodeContainerType_MPEG4);
  if (FAILED(hr)) return hr;
  return MFCreateSinkWriterFromURL(nullptr, stream.Get(), attrs.Get(), writer);
}
}  // namespace discard_lab
