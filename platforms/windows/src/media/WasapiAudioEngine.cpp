#include "media/WasapiAudioEngine.h"

#if __has_include(<audioclientactivationparams.h>)
#include <audioclientactivationparams.h>
#endif
#include <avrt.h>
#include <functiondiscoverykeys_devpkey.h>
#include <ksmedia.h>
#include <mferror.h>
#include <mmreg.h>
#include <propsys.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstring>
#include <cwctype>

namespace velox::media {

namespace {

// Standard Windows 10/11 Media Foundation Opus subtype (WAVE_FORMAT_OPUS 0x704F)
constexpr GUID kVeloxAudioFormatOpus = {
    0x0000704F, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}};

// Distinct event context GUID for Velox host speaker auto-mute tracking
constexpr GUID kVeloxAudioMuteContext = {
    0x7c93b18a, 0x2f15, 0x4b44, {0x9d, 0x12, 0x50, 0x8e, 0x2c, 0x71, 0xa0, 0x44}};

// Explicit constexpr GUIDs avoid MSVC LNK2001 when INITGUID is not defined
constexpr GUID kSubformatIeeeFloat = {
    0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}};

constexpr PROPERTYKEY kPkeyDeviceFriendlyName = {
    {0xa45c254e, 0xdf1c, 0x4efd, {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}}, 14};

// Windows 10 2004+ Process-Tree Loopback activation ABI (compile-safe across SDK 19041+)
#ifndef VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK
constexpr wchar_t kVirtualAudioDeviceProcessLoopback[] = L"VAD\\Process_Loopback";
constexpr DWORD kActivationTypeProcessLoopback = 1;
constexpr DWORD kProcessLoopbackModeExcludeTree = 1;
struct VeloxProcessLoopbackParams {
    DWORD TargetProcessId;
    DWORD ProcessLoopbackMode;
};
struct VeloxAudioClientActivationParams {
    DWORD ActivationType;
    union {
        VeloxProcessLoopbackParams ProcessLoopbackParams;
    };
};
#else
constexpr const wchar_t* kVirtualAudioDeviceProcessLoopback = VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK;
constexpr AUDIOCLIENT_ACTIVATION_TYPE kActivationTypeProcessLoopback = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
constexpr PROCESS_LOOPBACK_MODE kProcessLoopbackModeExcludeTree = PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE;
using VeloxAudioClientActivationParams = AUDIOCLIENT_ACTIVATION_PARAMS;
#endif

// Agile COM completion handler for ActivateAudioInterfaceAsync
class ProcessLoopbackCompletionHandler final : public IActivateAudioInterfaceCompletionHandler, public IAgileObject {
public:
    ProcessLoopbackCompletionHandler() { completed_event_.create(wil::EventOptions::ManualReset); }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == __uuidof(IUnknown) || riid == __uuidof(IActivateAudioInterfaceCompletionHandler)) {
            *ppv = static_cast<IActivateAudioInterfaceCompletionHandler*>(this);
            AddRef();
            return S_OK;
        }
        if (riid == __uuidof(IAgileObject)) {
            *ppv = static_cast<IAgileObject*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef() override { return ref_count_.fetch_add(1, std::memory_order_relaxed) + 1; }

    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG next = ref_count_.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (next == 0) {
            delete this;
        }
        return next;
    }

    HRESULT STDMETHODCALLTYPE ActivateCompleted(IActivateAudioInterfaceAsyncOperation* operation) override {
        if (operation) {
            HRESULT act_hr = E_FAIL;
            wil::com_ptr<IUnknown> unk;
            if (SUCCEEDED(operation->GetActivateResult(&act_hr, &unk)) && SUCCEEDED(act_hr) && unk) {
                audio_client_ = unk.try_query<IAudioClient>();
                result_hr_ = audio_client_ ? S_OK : E_NOINTERFACE;
            } else {
                result_hr_ = FAILED(act_hr) ? act_hr : E_FAIL;
            }
        }
        completed_event_.SetEvent();
        return S_OK;
    }

    HRESULT WaitForResult(DWORD timeout_ms, wil::com_ptr<IAudioClient>& out_client) {
        if (WaitForSingleObject(completed_event_.get(), timeout_ms) != WAIT_OBJECT_0) {
            return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
        }
        out_client = audio_client_;
        return result_hr_;
    }

private:
    ~ProcessLoopbackCompletionHandler() = default;

    std::atomic<ULONG> ref_count_{1};
    wil::unique_event completed_event_;
    wil::com_ptr<IAudioClient> audio_client_;
    HRESULT result_hr_ = E_FAIL;
};

// Safe COM apartment initializer that tolerates STA/MTA caller threads (e.g. WinUI 3 UI thread).
struct ScopedComApartment {
    bool should_uninit = false;
    explicit ScopedComApartment(DWORD coinit = COINIT_MULTITHREADED) noexcept {
        const HRESULT hr = CoInitializeEx(nullptr, coinit);
        should_uninit = (hr == S_OK || hr == S_FALSE);
    }
    ~ScopedComApartment() {
        if (should_uninit) {
            CoUninitialize();
        }
    }
    ScopedComApartment(const ScopedComApartment&) = delete;
    ScopedComApartment& operator=(const ScopedComApartment&) = delete;
};

size_t NextPowerOfTwo(size_t n) noexcept {
    size_t p = 1;
    while (p < n) p <<= 1u;
    return p;
}

bool IsFloatFormat(const WAVEFORMATEX* fmt) noexcept {
    if (!fmt) return false;
    if (fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) return true;
    if (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE && fmt->cbSize >= 22) {
        const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(fmt);
        return IsEqualGUID(ext->SubFormat, kSubformatIeeeFloat) != FALSE;
    }
    return false;
}

void ConvertCaptureFramesToStereoFloat(const BYTE* src, UINT32 num_frames, const WAVEFORMATEX* fmt,
                                       std::vector<float>& out_stereo) {
    if (!fmt || num_frames == 0) return;
    const uint32_t ch = std::max<uint32_t>(1u, fmt->nChannels);
    const size_t base = out_stereo.size();
    out_stereo.resize(base + static_cast<size_t>(num_frames) * 2u);
    float* dst = out_stereo.data() + base;

    if (!src) {
        std::fill(dst, dst + static_cast<size_t>(num_frames) * 2u, 0.0f);
        return;
    }

    if (IsFloatFormat(fmt) && fmt->wBitsPerSample == 32) {
        const auto* fsrc = reinterpret_cast<const float*>(src);
        for (UINT32 i = 0; i < num_frames; ++i) {
            const float l = fsrc[i * ch];
            const float r = (ch >= 2) ? fsrc[i * ch + 1] : l;
            dst[i * 2 + 0] = std::clamp(l, -1.0f, 1.0f);
            dst[i * 2 + 1] = std::clamp(r, -1.0f, 1.0f);
        }
    } else if (fmt->wBitsPerSample == 16) {
        const auto* isrc = reinterpret_cast<const int16_t*>(src);
        constexpr float kInv = 1.0f / 32768.0f;
        for (UINT32 i = 0; i < num_frames; ++i) {
            const float l = static_cast<float>(isrc[i * ch]) * kInv;
            const float r = (ch >= 2) ? static_cast<float>(isrc[i * ch + 1]) * kInv : l;
            dst[i * 2 + 0] = std::clamp(l, -1.0f, 1.0f);
            dst[i * 2 + 1] = std::clamp(r, -1.0f, 1.0f);
        }
    } else {
        std::fill(dst, dst + static_cast<size_t>(num_frames) * 2u, 0.0f);
    }
}

void WriteStereoFloatToRenderBuffer(const float* src_stereo, UINT32 num_frames, const WAVEFORMATEX* fmt, BYTE* dst) {
    if (!fmt || !dst || num_frames == 0) return;
    const uint32_t ch = std::max<uint32_t>(1u, fmt->nChannels);

    if (IsFloatFormat(fmt) && fmt->wBitsPerSample == 32) {
        auto* fdst = reinterpret_cast<float*>(dst);
        for (UINT32 i = 0; i < num_frames; ++i) {
            const float l = src_stereo[i * 2 + 0];
            const float r = src_stereo[i * 2 + 1];
            fdst[i * ch + 0] = l;
            if (ch >= 2) fdst[i * ch + 1] = r;
            for (uint32_t c = 2; c < ch; ++c) fdst[i * ch + c] = 0.0f;
        }
    } else if (fmt->wBitsPerSample == 16) {
        auto* idst = reinterpret_cast<int16_t*>(dst);
        for (UINT32 i = 0; i < num_frames; ++i) {
            const int16_t l = static_cast<int16_t>(std::clamp(src_stereo[i * 2 + 0], -1.0f, 1.0f) * 32767.0f);
            const int16_t r = static_cast<int16_t>(std::clamp(src_stereo[i * 2 + 1], -1.0f, 1.0f) * 32767.0f);
            idst[i * ch + 0] = l;
            if (ch >= 2) idst[i * ch + 1] = r;
            for (uint32_t c = 2; c < ch; ++c) idst[i * ch + c] = 0;
        }
    } else {
        std::memset(dst, 0, static_cast<size_t>(num_frames) * fmt->nBlockAlign);
    }
}

std::string WideToUtf8(const wchar_t* wstr) {
    if (!wstr || !*wstr) return {};
    const int needed = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) return {};
    std::string out(static_cast<size_t>(needed - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr, -1, out.data(), needed, nullptr, nullptr);
    return out;
}

bool IsVirtualAudioSinkName(std::string_view name) {
    std::string lower;
    lower.reserve(name.size());
    for (char c : name) {
        lower.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
    }
    return lower.find("cable input") != std::string::npos ||
           lower.find("vb-audio") != std::string::npos ||
           lower.find("virtual audio") != std::string::npos ||
           lower.find("virtual mic") != std::string::npos ||
           lower.find("voicemeeter") != std::string::npos ||
           lower.find("steam streaming") != std::string::npos;
}

} // namespace

// ---------------------------------------------------------------------------
// Lock-Free SPSC Ring Buffer
// ---------------------------------------------------------------------------

LockFreePcmRingBuffer::LockFreePcmRingBuffer(size_t capacity_samples) {
    const size_t cap = NextPowerOfTwo(std::max<size_t>(1024, capacity_samples));
    buffer_.resize(cap, 0.0f);
    mask_ = cap - 1;
}

size_t LockFreePcmRingBuffer::Write(std::span<const float> samples) noexcept {
    const size_t cap = buffer_.size();
    const size_t w = write_pos_.load(std::memory_order_relaxed);
    const size_t r = read_pos_.load(std::memory_order_acquire);
    const size_t free_space = cap - (w - r);
    const size_t to_write = std::min(samples.size(), free_space);
    for (size_t i = 0; i < to_write; ++i) {
        buffer_[(w + i) & mask_] = samples[i];
    }
    write_pos_.store(w + to_write, std::memory_order_release);
    return to_write;
}

size_t LockFreePcmRingBuffer::Read(std::span<float> out_samples) noexcept {
    const size_t r = read_pos_.load(std::memory_order_relaxed);
    const size_t w = write_pos_.load(std::memory_order_acquire);
    const size_t avail = w - r;
    const size_t to_read = std::min(out_samples.size(), avail);
    for (size_t i = 0; i < to_read; ++i) {
        out_samples[i] = buffer_[(r + i) & mask_];
    }
    read_pos_.store(r + to_read, std::memory_order_release);
    return to_read;
}

void LockFreePcmRingBuffer::Clear() noexcept {
    read_pos_.store(write_pos_.load(std::memory_order_acquire), std::memory_order_release);
}

size_t LockFreePcmRingBuffer::AvailableRead() const noexcept {
    return write_pos_.load(std::memory_order_acquire) - read_pos_.load(std::memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Windows Built-in Media Foundation Opus MFT Wrapper (Zero libopus build!)
// ---------------------------------------------------------------------------

class WasapiAudioEngine::MediaFoundationOpusCodec final {
public:
    MediaFoundationOpusCodec() = default;
    ~MediaFoundationOpusCodec() { Shutdown(); }

    MediaFoundationOpusCodec(const MediaFoundationOpusCodec&) = delete;
    MediaFoundationOpusCodec& operator=(const MediaFoundationOpusCodec&) = delete;

    static bool ProbeAvailable() {
        if (FAILED(MFStartup(MF_VERSION, MFSTARTUP_LITE))) return false;
        auto mf_guard = wil::scope_exit([] { MFShutdown(); });
        MFT_REGISTER_TYPE_INFO opus_info{MFMediaType_Audio, kVeloxAudioFormatOpus};
        IMFActivate** acts = nullptr;
        UINT32 count = 0;
        const HRESULT hr = MFTEnumEx(MFT_CATEGORY_AUDIO_DECODER, MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER,
                                     &opus_info, nullptr, &acts, &count);
        if (FAILED(hr) || !acts) return false;
        for (UINT32 i = 0; i < count; ++i) {
            wil::com_ptr<IMFActivate> g;
            g.attach(acts[i]);
        }
        CoTaskMemFree(acts);
        return count > 0;
    }

    HRESULT InitEncoder(uint32_t sample_rate, uint16_t channels, uint32_t bitrate_bps = 128000) {
        Shutdown();
        HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
        if (FAILED(hr)) return hr;
        mf_started_ = true;

        MFT_REGISTER_TYPE_INFO out_info{MFMediaType_Audio, kVeloxAudioFormatOpus};
        IMFActivate** acts = nullptr;
        UINT32 count = 0;
        hr = MFTEnumEx(MFT_CATEGORY_AUDIO_ENCODER, MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER, nullptr,
                       &out_info, &acts, &count);
        if (FAILED(hr) || count == 0 || !acts) {
            Shutdown();
            return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
        }

        wil::com_ptr<IMFActivate> first;
        first.attach(acts[0]);
        for (UINT32 i = 1; i < count; ++i) {
            wil::com_ptr<IMFActivate> g;
            g.attach(acts[i]);
        }
        CoTaskMemFree(acts);

        hr = first->ActivateObject(IID_PPV_ARGS(&mft_));
        if (FAILED(hr)) {
            Shutdown();
            return hr;
        }

        wil::com_ptr<IMFMediaType> out_type;
        hr = MFCreateMediaType(&out_type);
        if (FAILED(hr)) return hr;
        out_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
        out_type->SetGUID(MF_MT_SUBTYPE, kVeloxAudioFormatOpus);
        out_type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, sample_rate);
        out_type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels);
        out_type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, bitrate_bps / 8u);
        hr = mft_->SetOutputType(0, out_type.get(), 0);
        if (FAILED(hr)) {
            Shutdown();
            return hr;
        }

        auto try_input = [&](GUID subtype, UINT32 bits) -> HRESULT {
            wil::com_ptr<IMFMediaType> in_type;
            HRESULT thr = MFCreateMediaType(&in_type);
            if (FAILED(thr)) return thr;
            in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
            in_type->SetGUID(MF_MT_SUBTYPE, subtype);
            in_type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, sample_rate);
            in_type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels);
            in_type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, bits);
            const UINT32 align = channels * (bits / 8u);
            in_type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, align);
            in_type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, sample_rate * align);
            return mft_->SetInputType(0, in_type.get(), 0);
        };

        if (SUCCEEDED(try_input(MFAudioFormat_Float, 32))) {
            pcm_is_float_ = true;
        } else if (SUCCEEDED(try_input(MFAudioFormat_PCM, 16))) {
            pcm_is_float_ = false;
        } else {
            Shutdown();
            return MF_E_INVALIDMEDIATYPE;
        }

        mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
        mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
        sample_rate_ = sample_rate;
        channels_ = channels;
        return S_OK;
    }

    HRESULT InitDecoder(uint32_t sample_rate, uint16_t channels) {
        Shutdown();
        HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
        if (FAILED(hr)) return hr;
        mf_started_ = true;

        MFT_REGISTER_TYPE_INFO in_info{MFMediaType_Audio, kVeloxAudioFormatOpus};
        IMFActivate** acts = nullptr;
        UINT32 count = 0;
        hr = MFTEnumEx(MFT_CATEGORY_AUDIO_DECODER, MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER, &in_info,
                       nullptr, &acts, &count);
        if (FAILED(hr) || count == 0 || !acts) {
            Shutdown();
            return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
        }

        wil::com_ptr<IMFActivate> first;
        first.attach(acts[0]);
        for (UINT32 i = 1; i < count; ++i) {
            wil::com_ptr<IMFActivate> g;
            g.attach(acts[i]);
        }
        CoTaskMemFree(acts);

        hr = first->ActivateObject(IID_PPV_ARGS(&mft_));
        if (FAILED(hr)) {
            Shutdown();
            return hr;
        }

        wil::com_ptr<IMFMediaType> in_type;
        hr = MFCreateMediaType(&in_type);
        if (FAILED(hr)) return hr;
        in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
        in_type->SetGUID(MF_MT_SUBTYPE, kVeloxAudioFormatOpus);
        in_type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, sample_rate);
        in_type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels);
        hr = mft_->SetInputType(0, in_type.get(), 0);
        if (FAILED(hr)) {
            Shutdown();
            return hr;
        }

        auto try_output = [&](GUID subtype, UINT32 bits) -> HRESULT {
            wil::com_ptr<IMFMediaType> out_type;
            HRESULT thr = MFCreateMediaType(&out_type);
            if (FAILED(thr)) return thr;
            out_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
            out_type->SetGUID(MF_MT_SUBTYPE, subtype);
            out_type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, sample_rate);
            out_type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, channels);
            out_type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, bits);
            const UINT32 align = channels * (bits / 8u);
            out_type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, align);
            out_type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, sample_rate * align);
            return mft_->SetOutputType(0, out_type.get(), 0);
        };

        if (SUCCEEDED(try_output(MFAudioFormat_Float, 32))) {
            pcm_is_float_ = true;
        } else if (SUCCEEDED(try_output(MFAudioFormat_PCM, 16))) {
            pcm_is_float_ = false;
        } else {
            Shutdown();
            return MF_E_INVALIDMEDIATYPE;
        }

        mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
        mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
        sample_rate_ = sample_rate;
        channels_ = channels;
        return S_OK;
    }

    HRESULT EncodePcm(std::span<const float> stereo_pcm, uint64_t pts_us, std::vector<uint8_t>& out_opus) {
        out_opus.clear();
        if (!mft_ || stereo_pcm.empty()) return E_UNEXPECTED;

        const DWORD byte_len =
            static_cast<DWORD>(stereo_pcm.size() * (pcm_is_float_ ? sizeof(float) : sizeof(int16_t)));
        wil::com_ptr<IMFMediaBuffer> in_buf;
        HRESULT hr = MFCreateMemoryBuffer(byte_len, &in_buf);
        if (FAILED(hr)) return hr;

        BYTE* ptr = nullptr;
        hr = in_buf->Lock(&ptr, nullptr, nullptr);
        if (FAILED(hr)) return hr;
        if (pcm_is_float_) {
            std::memcpy(ptr, stereo_pcm.data(), byte_len);
        } else {
            auto* i16 = reinterpret_cast<int16_t*>(ptr);
            for (size_t i = 0; i < stereo_pcm.size(); ++i) {
                i16[i] = static_cast<int16_t>(std::clamp(stereo_pcm[i], -1.0f, 1.0f) * 32767.0f);
            }
        }
        in_buf->Unlock();
        in_buf->SetCurrentLength(byte_len);

        wil::com_ptr<IMFSample> in_sample;
        hr = MFCreateSample(&in_sample);
        if (FAILED(hr)) return hr;
        in_sample->AddBuffer(in_buf.get());
        in_sample->SetSampleTime(static_cast<LONGLONG>(pts_us * 10ull));
        in_sample->SetSampleDuration(200000LL);

        hr = mft_->ProcessInput(0, in_sample.get(), 0);
        if (FAILED(hr)) return hr;

        return DrainSingleOutputBytes(out_opus, 4096);
    }

    HRESULT DecodeOpus(std::span<const uint8_t> opus_bytes, uint64_t pts_us, std::vector<float>& out_pcm) {
        out_pcm.clear();
        if (!mft_ || opus_bytes.empty()) return E_UNEXPECTED;

        wil::com_ptr<IMFMediaBuffer> in_buf;
        HRESULT hr = MFCreateMemoryBuffer(static_cast<DWORD>(opus_bytes.size()), &in_buf);
        if (FAILED(hr)) return hr;
        BYTE* ptr = nullptr;
        hr = in_buf->Lock(&ptr, nullptr, nullptr);
        if (FAILED(hr)) return hr;
        std::memcpy(ptr, opus_bytes.data(), opus_bytes.size());
        in_buf->Unlock();
        in_buf->SetCurrentLength(static_cast<DWORD>(opus_bytes.size()));

        wil::com_ptr<IMFSample> in_sample;
        hr = MFCreateSample(&in_sample);
        if (FAILED(hr)) return hr;
        in_sample->AddBuffer(in_buf.get());
        in_sample->SetSampleTime(static_cast<LONGLONG>(pts_us * 10ull));

        hr = mft_->ProcessInput(0, in_sample.get(), 0);
        if (FAILED(hr)) return hr;

        std::vector<uint8_t> raw_pcm;
        hr = DrainSingleOutputBytes(raw_pcm, 32768);
        if (FAILED(hr) || raw_pcm.empty()) return hr;

        if (pcm_is_float_) {
            const size_t count = raw_pcm.size() / sizeof(float);
            out_pcm.resize(count);
            std::memcpy(out_pcm.data(), raw_pcm.data(), count * sizeof(float));
        } else {
            const size_t count = raw_pcm.size() / sizeof(int16_t);
            out_pcm.resize(count);
            const auto* i16 = reinterpret_cast<const int16_t*>(raw_pcm.data());
            for (size_t i = 0; i < count; ++i) {
                out_pcm[i] = static_cast<float>(i16[i]) / 32768.0f;
            }
        }
        return S_OK;
    }

    void Shutdown() noexcept {
        if (mft_) {
            mft_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
            mft_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
            mft_.reset();
        }
        if (mf_started_) {
            MFShutdown();
            mf_started_ = false;
        }
    }

private:
    HRESULT DrainSingleOutputBytes(std::vector<uint8_t>& out_bytes, DWORD alloc_hint) {
        MFT_OUTPUT_STREAM_INFO info{};
        mft_->GetOutputStreamInfo(0, &info);
        const bool mft_provides =
            (info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;

        MFT_OUTPUT_DATA_BUFFER odb{};
        odb.dwStreamID = 0;
        wil::com_ptr<IMFSample> sample_holder;
        if (!mft_provides) {
            HRESULT hr = MFCreateSample(&sample_holder);
            if (FAILED(hr)) return hr;
            wil::com_ptr<IMFMediaBuffer> mb;
            hr = MFCreateMemoryBuffer(std::max<DWORD>(info.cbSize, alloc_hint), &mb);
            if (FAILED(hr)) return hr;
            sample_holder->AddBuffer(mb.get());
            odb.pSample = sample_holder.get();
        }

        DWORD status = 0;
        HRESULT hr = mft_->ProcessOutput(0, 1, &odb, &status);
        wil::com_ptr<IMFCollection> events_guard;
        events_guard.attach(odb.pEvents);
        wil::com_ptr<IMFSample> owned_mft_sample;
        if (mft_provides && odb.pSample) {
            owned_mft_sample.attach(odb.pSample);
        }
        if (FAILED(hr)) return hr;

        IMFSample* sample = mft_provides ? owned_mft_sample.get() : sample_holder.get();
        if (!sample) return S_FALSE;

        wil::com_ptr<IMFMediaBuffer> contig;
        if (SUCCEEDED(sample->ConvertToContiguousBuffer(&contig)) && contig) {
            BYTE* data = nullptr;
            DWORD len = 0;
            if (SUCCEEDED(contig->Lock(&data, nullptr, &len)) && data && len > 0) {
                auto unlock = wil::scope_exit([&] { contig->Unlock(); });
                out_bytes.assign(data, data + len);
            }
        }
        return S_OK;
    }

    bool mf_started_ = false;
    bool pcm_is_float_ = true;
    uint32_t sample_rate_ = 48000;
    uint16_t channels_ = 2;
    wil::com_ptr<IMFTransform> mft_;
};

// ---------------------------------------------------------------------------
// WasapiAudioEngine
// ---------------------------------------------------------------------------

WasapiAudioEngine::WasapiAudioEngine() = default;

WasapiAudioEngine::~WasapiAudioEngine() {
    Shutdown();
}

uint64_t WasapiAudioEngine::NowMicros() noexcept {
    LARGE_INTEGER freq{};
    LARGE_INTEGER counter{};
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&counter);
    if (freq.QuadPart <= 0) return 0;
    return static_cast<uint64_t>((counter.QuadPart * 1000000LL) / freq.QuadPart);
}

HRESULT WasapiAudioEngine::QueryEndpointFriendlyName(IMMDevice* device, std::string& out_name) {
    if (!device) return E_INVALIDARG;
    wil::com_ptr<IPropertyStore> store;
    HRESULT hr = device->OpenPropertyStore(STGM_READ, &store);
    if (FAILED(hr)) return hr;
    PROPVARIANT pv{};
    PropVariantInit(&pv);
    auto pv_clear = wil::scope_exit([&] { PropVariantClear(&pv); });
    hr = store->GetValue(kPkeyDeviceFriendlyName, &pv);
    if (SUCCEEDED(hr) && pv.vt == VT_LPWSTR && pv.pwszVal) {
        out_name = WideToUtf8(pv.pwszVal);
        return S_OK;
    }
    return E_FAIL;
}

HRESULT WasapiAudioEngine::FindVirtualAudioRenderEndpoint(IMMDeviceEnumerator* enumerator,
                                                          wil::com_ptr<IMMDevice>& out_device, std::string& out_name) {
    out_device.reset();
    out_name.clear();
    if (!enumerator) return E_INVALIDARG;

    wil::com_ptr<IMMDeviceCollection> collection;
    HRESULT hr = enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &collection);
    if (FAILED(hr) || !collection) return hr;

    UINT count = 0;
    collection->GetCount(&count);
    for (UINT i = 0; i < count; ++i) {
        wil::com_ptr<IMMDevice> dev;
        if (FAILED(collection->Item(i, &dev)) || !dev) continue;
        std::string friendly;
        if (SUCCEEDED(QueryEndpointFriendlyName(dev.get(), friendly)) && IsVirtualAudioSinkName(friendly)) {
            out_device = std::move(dev);
            out_name = std::move(friendly);
            return S_OK;
        }
    }
    return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
}

HRESULT WasapiAudioEngine::ActivateProcessTreeLoopbackClient(wil::com_ptr<IAudioClient>& out_client) {
    out_client.reset();
    wil::unique_hmodule mmdevapi(LoadLibraryW(L"mmdevapi.dll"));
    if (!mmdevapi) {
        return HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND);
    }

    using PFN_ActivateAudioInterfaceAsync = HRESULT(WINAPI*)(LPCWSTR, REFIID, PROPVARIANT*,
                                                             IActivateAudioInterfaceCompletionHandler*,
                                                             IActivateAudioInterfaceAsyncOperation**);
    auto activate_fn = reinterpret_cast<PFN_ActivateAudioInterfaceAsync>(
        GetProcAddress(mmdevapi.get(), "ActivateAudioInterfaceAsync"));
    if (!activate_fn) {
        return E_NOINTERFACE;
    }

    VeloxAudioClientActivationParams act_params{};
    act_params.ActivationType = kActivationTypeProcessLoopback;
    act_params.ProcessLoopbackParams.TargetProcessId = GetCurrentProcessId();
    act_params.ProcessLoopbackParams.ProcessLoopbackMode = kProcessLoopbackModeExcludeTree;

    PROPVARIANT prop{};
    PropVariantInit(&prop);
    prop.vt = VT_BLOB;
    prop.blob.cbSize = sizeof(act_params);
    prop.blob.pBlobData = reinterpret_cast<BYTE*>(&act_params);

    wil::com_ptr<ProcessLoopbackCompletionHandler> handler;
    handler.attach(new ProcessLoopbackCompletionHandler());

    wil::com_ptr<IActivateAudioInterfaceAsyncOperation> async_op;
    HRESULT hr = activate_fn(kVirtualAudioDeviceProcessLoopback, __uuidof(IAudioClient), &prop, handler.get(),
                             &async_op);
    if (FAILED(hr)) {
        return hr;
    }
    return handler->WaitForResult(2000, out_client);
}

HRESULT WasapiAudioEngine::StartHostLoopbackCapture(EncodedAudioCallback on_opus_packet) {
    StopHostLoopbackCapture();
    loopback_cb_ = std::move(on_opus_packet);
    loopback_stop_event_.create();
    loopback_running_.store(true, std::memory_order_release);
    loopback_thread_ = std::thread(&WasapiAudioEngine::HostLoopbackThreadLoop, this);
    return S_OK;
}

void WasapiAudioEngine::StopHostLoopbackCapture() {
    loopback_running_.store(false, std::memory_order_release);
    if (loopback_stop_event_) {
        loopback_stop_event_.SetEvent();
    }
    if (loopback_thread_.joinable()) {
        loopback_thread_.join();
    }
    process_loopback_active_.store(false, std::memory_order_release);
    virtual_capture_sink_active_.store(false, std::memory_order_release);

    // Automatically restore physical host speakers if they were muted during remote session
    {
        std::scoped_lock lock(mute_mutex_);
        pending_speaker_mute_ = false;
        if (mute_overridden_) {
            mute_overridden_ = false;
            const bool orig = original_speaker_muted_;
            current_speaker_muted_ = orig;
            ScopedComApartment co_init(COINIT_MULTITHREADED);
            wil::com_ptr<IMMDeviceEnumerator> enumerator;
            wil::com_ptr<IMMDevice> device;
            wil::com_ptr<IAudioEndpointVolume> volume;
            if (SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                           IID_PPV_ARGS(&enumerator))) &&
                SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device)) &&
                SUCCEEDED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                                           reinterpret_cast<void**>(&volume)))) {
                volume->SetMute(orig ? TRUE : FALSE, &kVeloxAudioMuteContext);
            }
        }
    }
}

HRESULT WasapiAudioEngine::SetHostSpeakersMuted(bool muted) {
    std::scoped_lock lock(mute_mutex_);
    pending_speaker_mute_ = muted;

    // P0-5 Critical Guard:
    // NEVER call IAudioEndpointVolume::SetMute(TRUE) on the same physical render endpoint
    // currently being captured via classic endpoint loopback, or the remote stream goes silent!
    // Only mute the physical endpoint when pre-endpoint Process-Tree Loopback or a separate
    // virtual audio sink isolates capture from the physical speakers (or when restoring unmute).
    const bool isolated = process_loopback_active_.load(std::memory_order_acquire) ||
                          virtual_capture_sink_active_.load(std::memory_order_acquire) ||
                          !loopback_running_.load(std::memory_order_acquire);
    if (muted && !isolated) {
        current_speaker_muted_ = false;
        status_message_ =
            "Classic endpoint loopback active: skipped physical speaker mute to avoid silencing remote audio "
            "(upgrade to Windows 10 2004+ for Process-Tree Loopback or install VB-Cable)";
        return S_FALSE;
    }

    ScopedComApartment co_init(COINIT_MULTITHREADED);
    wil::com_ptr<IMMDeviceEnumerator> enumerator;
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
    if (FAILED(hr)) return hr;

    wil::com_ptr<IMMDevice> device;
    hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
    if (FAILED(hr)) return hr;

    wil::com_ptr<IAudioEndpointVolume> endpoint_vol;
    hr = device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                          reinterpret_cast<void**>(&endpoint_vol));
    if (FAILED(hr)) return hr;

    if (!mute_overridden_) {
        BOOL was_muted = FALSE;
        if (SUCCEEDED(endpoint_vol->GetMute(&was_muted))) {
            original_speaker_muted_ = (was_muted != FALSE);
        }
        mute_overridden_ = true;
    }

    hr = endpoint_vol->SetMute(muted ? TRUE : FALSE, &kVeloxAudioMuteContext);
    if (SUCCEEDED(hr)) {
        current_speaker_muted_ = muted;
        status_message_ = muted ? "Host physical speakers muted (Process-Tree Loopback isolated)"
                                : "Host physical speakers active";
    }
    return hr;
}

void WasapiAudioEngine::HostLoopbackThreadLoop() {
    ScopedComApartment co_init(COINIT_MULTITHREADED);
    DWORD mmcss_idx = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &mmcss_idx);
    auto revert_mmcss = wil::scope_exit([&] {
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    });

    wil::com_ptr<IAudioClient> audio_client;
    WAVEFORMATEX process_fmt{};
    wil::unique_cotaskmem_ptr<WAVEFORMATEX> mix_fmt_owned;
    const WAVEFORMATEX* active_fmt = nullptr;

    // Tier 1: Prefer Windows 10 2004+ Process-Tree Loopback (pre-endpoint tap; safe with speaker mute!)
    if (SUCCEEDED(ActivateProcessTreeLoopbackClient(audio_client)) && audio_client) {
        process_fmt.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
        process_fmt.nChannels = kChannels;
        process_fmt.nSamplesPerSec = kSampleRate;
        process_fmt.wBitsPerSample = 32;
        process_fmt.nBlockAlign = (process_fmt.nChannels * process_fmt.wBitsPerSample) / 8;
        process_fmt.nAvgBytesPerSec = process_fmt.nSamplesPerSec * process_fmt.nBlockAlign;
        process_fmt.cbSize = 0;

        constexpr REFERENCE_TIME kLoopbackBuffer100ns = 100000; // 10 ms
        const HRESULT hr = audio_client->Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
            kLoopbackBuffer100ns, 0, &process_fmt, nullptr);
        if (SUCCEEDED(hr)) {
            active_fmt = &process_fmt;
            process_loopback_active_.store(true, std::memory_order_release);
            std::scoped_lock lock(mute_mutex_);
            status_message_ = "Process-Tree Loopback active (speaker mute isolated)";
        } else {
            audio_client.reset();
        }
    }

    // Tier 2 / Tier 3 fallback: standard endpoint loopback on default render device
    if (!audio_client) {
        process_loopback_active_.store(false, std::memory_order_release);
        wil::com_ptr<IMMDeviceEnumerator> enumerator;
        if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
            return;
        }
        wil::com_ptr<IMMDevice> render_device;
        if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &render_device))) {
            return;
        }
        std::string default_name;
        QueryEndpointFriendlyName(render_device.get(), default_name);
        virtual_capture_sink_active_.store(IsVirtualAudioSinkName(default_name), std::memory_order_release);

        wil::com_ptr<IAudioClient3> client3;
        if (FAILED(render_device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr,
                                           reinterpret_cast<void**>(&client3)))) {
            return;
        }
        WAVEFORMATEX* raw_mix = nullptr;
        if (FAILED(client3->GetMixFormat(&raw_mix)) || !raw_mix) {
            return;
        }
        mix_fmt_owned.reset(raw_mix);

        constexpr REFERENCE_TIME kLoopbackBuffer100ns = 100000;
        HRESULT hr = client3->Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
            kLoopbackBuffer100ns, 0, mix_fmt_owned.get(), nullptr);
        if (FAILED(hr)) {
            hr = client3->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK, kLoopbackBuffer100ns, 0,
                                     mix_fmt_owned.get(), nullptr);
            if (FAILED(hr)) return;
        }
        audio_client = client3;
        active_fmt = mix_fmt_owned.get();
    }

    // Apply any pending speaker mute now that isolation state is known
    {
        bool should_apply_mute = false;
        {
            std::scoped_lock lock(mute_mutex_);
            should_apply_mute = pending_speaker_mute_;
        }
        if (should_apply_mute) {
            (void)SetHostSpeakersMuted(true);
        }
    }

    wil::com_ptr<IAudioCaptureClient> capture_client;
    if (FAILED(audio_client->GetService(IID_PPV_ARGS(&capture_client)))) {
        return;
    }

    MediaFoundationOpusCodec encoder;
    const uint32_t cap_rate = (active_fmt && active_fmt->nSamplesPerSec) ? active_fmt->nSamplesPerSec : kSampleRate;
    if (FAILED(encoder.InitEncoder(cap_rate, kChannels, 128000))) {
        return;
    }

    if (FAILED(audio_client->Start())) {
        return;
    }
    auto stop_client = wil::scope_exit([&] { audio_client->Stop(); });

    const size_t samples_per_packet = static_cast<size_t>((cap_rate / 50u) * kChannels); // 20 ms stereo
    std::vector<float> accum_pcm;
    accum_pcm.reserve(samples_per_packet * 2);
    std::vector<uint8_t> opus_out;

    while (loopback_running_.load(std::memory_order_acquire)) {
        if (WaitForSingleObject(loopback_stop_event_.get(), 5) == WAIT_OBJECT_0) {
            break;
        }

        UINT32 packet_frames = 0;
        while (SUCCEEDED(capture_client->GetNextPacketSize(&packet_frames)) && packet_frames > 0) {
            BYTE* data = nullptr;
            UINT32 num_frames = 0;
            DWORD flags = 0;
            if (FAILED(capture_client->GetBuffer(&data, &num_frames, &flags, nullptr, nullptr))) {
                break;
            }
            const BYTE* effective = (flags & AUDCLNT_BUFFERFLAGS_SILENT) ? nullptr : data;
            ConvertCaptureFramesToStereoFloat(effective, num_frames, active_fmt, accum_pcm);
            capture_client->ReleaseBuffer(num_frames);

            while (accum_pcm.size() >= samples_per_packet) {
                const uint64_t pts_us = NowMicros();
                if (SUCCEEDED(encoder.EncodePcm(std::span<const float>(accum_pcm.data(), samples_per_packet), pts_us,
                                                opus_out)) &&
                    !opus_out.empty() && loopback_cb_) {
                    loopback_cb_(opus_out, cap_rate, kChannels, pts_us, false);
                }
                accum_pcm.erase(accum_pcm.begin(),
                                accum_pcm.begin() + static_cast<std::ptrdiff_t>(samples_per_packet));
            }
        }
    }
}

HRESULT WasapiAudioEngine::StartHostRemoteMicPlayback(bool voice_intercom_speaker_mode) {
    StopHostRemoteMicPlayback();
    voice_intercom_speaker_mode_.store(voice_intercom_speaker_mode, std::memory_order_release);
    {
        std::scoped_lock lock(host_mic_decoder_mutex_);
        host_mic_decoder_ = std::make_unique<MediaFoundationOpusCodec>();
        HRESULT hr = host_mic_decoder_->InitDecoder(kSampleRate, kChannels);
        if (FAILED(hr)) {
            host_mic_decoder_.reset();
            return hr;
        }
    }
    host_mic_ring_.Clear();
    host_mic_stop_event_.create();
    host_mic_running_.store(true, std::memory_order_release);
    host_mic_thread_ = std::thread(&WasapiAudioEngine::HostRemoteMicThreadLoop, this);
    return S_OK;
}

void WasapiAudioEngine::StopHostRemoteMicPlayback() {
    host_mic_running_.store(false, std::memory_order_release);
    if (host_mic_stop_event_) {
        host_mic_stop_event_.SetEvent();
    }
    if (host_mic_thread_.joinable()) {
        host_mic_thread_.join();
    }
    std::scoped_lock lock(host_mic_decoder_mutex_);
    host_mic_decoder_.reset();
}

HRESULT WasapiAudioEngine::PushIncomingMicPacket(std::span<const uint8_t> opus, uint32_t /*sample_rate*/,
                                                 uint16_t /*channels*/, uint64_t pts_us) {
    if (opus.empty() || !host_mic_running_.load(std::memory_order_acquire)) {
        return S_FALSE;
    }
    std::vector<float> decoded_pcm;
    {
        std::scoped_lock lock(host_mic_decoder_mutex_);
        if (!host_mic_decoder_) return E_UNEXPECTED;
        HRESULT hr = host_mic_decoder_->DecodeOpus(opus, pts_us, decoded_pcm);
        if (FAILED(hr)) return hr;
    }
    if (!decoded_pcm.empty()) {
        host_mic_ring_.Write(decoded_pcm);
    }
    return S_OK;
}

void WasapiAudioEngine::HostRemoteMicThreadLoop() {
    ScopedComApartment co_init(COINIT_MULTITHREADED);
    DWORD mmcss_idx = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &mmcss_idx);
    auto revert_mmcss = wil::scope_exit([&] {
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    });

    wil::com_ptr<IMMDeviceEnumerator> enumerator;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
        return;
    }

    // P0-5 Virtual Mic Routing:
    // Strictly prefer an installed virtual audio cable input (`CABLE Input` / VB-Cable / Virtual Mic)
    // so remote apps receive microphone input cleanly. Fall back to physical speakers ONLY when
    // explicit Voice Intercom Speaker Mode is enabled!
    wil::com_ptr<IMMDevice> target_device;
    std::string sink_name;
    if (FAILED(FindVirtualAudioRenderEndpoint(enumerator.get(), target_device, sink_name))) {
        if (!voice_intercom_speaker_mode_.load(std::memory_order_acquire)) {
            std::scoped_lock lock(mute_mutex_);
            status_message_ =
                "No virtual audio cable (VB-Cable) found for remote mic passthrough; "
                "enable Voice Intercom Speaker Mode to route remote mic to host speakers";
            return;
        }
        if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &target_device))) {
            return;
        }
    }

    wil::com_ptr<IAudioClient3> audio_client;
    if (FAILED(target_device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr,
                                       reinterpret_cast<void**>(&audio_client)))) {
        return;
    }

    WAVEFORMATEX* raw_mix = nullptr;
    if (FAILED(audio_client->GetMixFormat(&raw_mix)) || !raw_mix) {
        return;
    }
    wil::unique_cotaskmem_ptr<WAVEFORMATEX> mix_fmt(raw_mix);

    UINT32 def_p = 0, fund_p = 0, min_p = 0, max_p = 0;
    HRESULT hr = E_FAIL;
    if (SUCCEEDED(audio_client->GetSharedModeEnginePeriod(mix_fmt.get(), &def_p, &fund_p, &min_p, &max_p)) &&
        min_p > 0) {
        hr = audio_client->InitializeSharedAudioStream(AUDCLNT_STREAMFLAGS_EVENTCALLBACK, min_p, mix_fmt.get(),
                                                       nullptr);
    }
    if (FAILED(hr)) {
        hr = audio_client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 100000, 0,
                                      mix_fmt.get(), nullptr);
        if (FAILED(hr)) return;
    }

    wil::unique_event audio_event;
    audio_event.create();
    if (FAILED(audio_client->SetEventHandle(audio_event.get()))) {
        return;
    }

    UINT32 buffer_frames = 0;
    audio_client->GetBufferSize(&buffer_frames);
    wil::com_ptr<IAudioRenderClient> render_client;
    if (FAILED(audio_client->GetService(IID_PPV_ARGS(&render_client)))) {
        return;
    }

    if (FAILED(audio_client->Start())) {
        return;
    }
    auto stop_client = wil::scope_exit([&] { audio_client->Stop(); });

    std::vector<float> pull_buf(static_cast<size_t>(buffer_frames) * kChannels, 0.0f);
    HANDLE wait_handles[2] = {host_mic_stop_event_.get(), audio_event.get()};

    while (host_mic_running_.load(std::memory_order_acquire)) {
        if (WaitForMultipleObjects(2, wait_handles, FALSE, 25) == WAIT_OBJECT_0) {
            break;
        }
        UINT32 padding = 0;
        if (FAILED(audio_client->GetCurrentPadding(&padding)) || padding >= buffer_frames) {
            continue;
        }
        const UINT32 avail_frames = buffer_frames - padding;
        if (avail_frames == 0) continue;

        BYTE* render_data = nullptr;
        if (FAILED(render_client->GetBuffer(avail_frames, &render_data)) || !render_data) {
            continue;
        }

        const size_t needed_samples = static_cast<size_t>(avail_frames) * kChannels;
        if (pull_buf.size() < needed_samples) {
            pull_buf.resize(needed_samples, 0.0f);
        }
        const size_t got = host_mic_ring_.Read(std::span<float>(pull_buf.data(), needed_samples));
        if (got < needed_samples) {
            std::fill(pull_buf.begin() + static_cast<std::ptrdiff_t>(got),
                      pull_buf.begin() + static_cast<std::ptrdiff_t>(needed_samples), 0.0f);
        }

        WriteStereoFloatToRenderBuffer(pull_buf.data(), avail_frames, mix_fmt.get(), render_data);
        render_client->ReleaseBuffer(avail_frames, got == 0 ? AUDCLNT_BUFFERFLAGS_SILENT : 0);
    }
}

HRESULT WasapiAudioEngine::StartClientPlayback(uint32_t sample_rate, uint16_t channels) {
    StopClientPlayback();
    {
        std::scoped_lock lock(decoder_mutex_);
        opus_decoder_ = std::make_unique<MediaFoundationOpusCodec>();
        HRESULT hr = opus_decoder_->InitDecoder(sample_rate ? sample_rate : kSampleRate,
                                                channels ? channels : kChannels);
        if (FAILED(hr)) {
            opus_decoder_.reset();
            return hr;
        }
    }
    playback_ring_.Clear();
    playback_stop_event_.create();
    playback_running_.store(true, std::memory_order_release);
    playback_thread_ = std::thread(&WasapiAudioEngine::ClientPlaybackThreadLoop, this);
    return S_OK;
}

void WasapiAudioEngine::StopClientPlayback() {
    playback_running_.store(false, std::memory_order_release);
    if (playback_stop_event_) {
        playback_stop_event_.SetEvent();
    }
    if (playback_thread_.joinable()) {
        playback_thread_.join();
    }
    std::scoped_lock lock(decoder_mutex_);
    opus_decoder_.reset();
}

HRESULT WasapiAudioEngine::PushEncodedPlaybackPacket(std::span<const uint8_t> opus, uint32_t /*sample_rate*/,
                                                     uint16_t /*channels*/, uint64_t pts_us, bool /*is_mic*/) {
    if (opus.empty() || !playback_running_.load(std::memory_order_acquire)) {
        return S_FALSE;
    }
    std::vector<float> decoded_pcm;
    {
        std::scoped_lock lock(decoder_mutex_);
        if (!opus_decoder_) return E_UNEXPECTED;
        HRESULT hr = opus_decoder_->DecodeOpus(opus, pts_us, decoded_pcm);
        if (FAILED(hr)) return hr;
    }
    if (!decoded_pcm.empty()) {
        playback_ring_.Write(decoded_pcm);
    }
    return S_OK;
}

void WasapiAudioEngine::ClientPlaybackThreadLoop() {
    ScopedComApartment co_init(COINIT_MULTITHREADED);
    DWORD mmcss_idx = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &mmcss_idx);
    auto revert_mmcss = wil::scope_exit([&] {
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    });

    wil::com_ptr<IMMDeviceEnumerator> enumerator;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
        return;
    }
    wil::com_ptr<IMMDevice> render_device;
    if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &render_device))) {
        return;
    }
    wil::com_ptr<IAudioClient3> audio_client;
    if (FAILED(render_device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr,
                                       reinterpret_cast<void**>(&audio_client)))) {
        return;
    }

    WAVEFORMATEX* raw_mix = nullptr;
    if (FAILED(audio_client->GetMixFormat(&raw_mix)) || !raw_mix) {
        return;
    }
    wil::unique_cotaskmem_ptr<WAVEFORMATEX> mix_fmt(raw_mix);

    UINT32 default_period = 0;
    UINT32 fundamental_period = 0;
    UINT32 min_period = 0;
    UINT32 max_period = 0;
    HRESULT hr = E_FAIL;
    if (SUCCEEDED(audio_client->GetSharedModeEnginePeriod(mix_fmt.get(), &default_period, &fundamental_period,
                                                          &min_period, &max_period)) &&
        min_period > 0) {
        hr = audio_client->InitializeSharedAudioStream(AUDCLNT_STREAMFLAGS_EVENTCALLBACK, min_period, mix_fmt.get(),
                                                       nullptr);
        if (SUCCEEDED(hr)) {
            playback_period_frames_.store(min_period, std::memory_order_relaxed);
        }
    }
    if (FAILED(hr)) {
        hr = audio_client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 100000, 0,
                                      mix_fmt.get(), nullptr);
        if (FAILED(hr)) return;
        playback_period_frames_.store(480, std::memory_order_relaxed);
    }

    wil::unique_event audio_event;
    audio_event.create();
    if (FAILED(audio_client->SetEventHandle(audio_event.get()))) {
        return;
    }

    UINT32 buffer_frames = 0;
    audio_client->GetBufferSize(&buffer_frames);
    wil::com_ptr<IAudioRenderClient> render_client;
    if (FAILED(audio_client->GetService(IID_PPV_ARGS(&render_client)))) {
        return;
    }

    if (FAILED(audio_client->Start())) {
        return;
    }
    auto stop_client = wil::scope_exit([&] { audio_client->Stop(); });

    std::vector<float> pull_buf(static_cast<size_t>(buffer_frames) * kChannels, 0.0f);
    HANDLE wait_handles[2] = {playback_stop_event_.get(), audio_event.get()};

    while (playback_running_.load(std::memory_order_acquire)) {
        const DWORD wait_res = WaitForMultipleObjects(2, wait_handles, FALSE, 25);
        if (wait_res == WAIT_OBJECT_0) {
            break;
        }

        UINT32 padding = 0;
        if (FAILED(audio_client->GetCurrentPadding(&padding)) || padding >= buffer_frames) {
            continue;
        }
        const UINT32 avail_frames = buffer_frames - padding;
        if (avail_frames == 0) continue;

        BYTE* render_data = nullptr;
        if (FAILED(render_client->GetBuffer(avail_frames, &render_data)) || !render_data) {
            continue;
        }

        const size_t needed_samples = static_cast<size_t>(avail_frames) * kChannels;
        if (pull_buf.size() < needed_samples) {
            pull_buf.resize(needed_samples, 0.0f);
        }
        const size_t got = playback_ring_.Read(std::span<float>(pull_buf.data(), needed_samples));
        if (got < needed_samples) {
            std::fill(pull_buf.begin() + static_cast<std::ptrdiff_t>(got),
                      pull_buf.begin() + static_cast<std::ptrdiff_t>(needed_samples), 0.0f);
        }

        WriteStereoFloatToRenderBuffer(pull_buf.data(), avail_frames, mix_fmt.get(), render_data);
        render_client->ReleaseBuffer(avail_frames, got == 0 ? AUDCLNT_BUFFERFLAGS_SILENT : 0);
    }
}

HRESULT WasapiAudioEngine::StartMicCapture(EncodedAudioCallback on_mic_opus_packet) {
    StopMicCapture();
    mic_cb_ = std::move(on_mic_opus_packet);
    mic_stop_event_.create();
    mic_running_.store(true, std::memory_order_release);
    mic_thread_ = std::thread(&WasapiAudioEngine::MicCaptureThreadLoop, this);
    return S_OK;
}

void WasapiAudioEngine::StopMicCapture() {
    mic_running_.store(false, std::memory_order_release);
    if (mic_stop_event_) {
        mic_stop_event_.SetEvent();
    }
    if (mic_thread_.joinable()) {
        mic_thread_.join();
    }
}

void WasapiAudioEngine::MicCaptureThreadLoop() {
    ScopedComApartment co_init(COINIT_MULTITHREADED);
    DWORD mmcss_idx = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &mmcss_idx);
    auto revert_mmcss = wil::scope_exit([&] {
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    });

    wil::com_ptr<IMMDeviceEnumerator> enumerator;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
        return;
    }
    wil::com_ptr<IMMDevice> mic_device;
    if (FAILED(enumerator->GetDefaultAudioEndpoint(eCapture, eCommunications, &mic_device))) {
        return;
    }
    wil::com_ptr<IAudioClient3> audio_client;
    if (FAILED(mic_device->Activate(__uuidof(IAudioClient3), CLSCTX_ALL, nullptr,
                                    reinterpret_cast<void**>(&audio_client)))) {
        return;
    }

    WAVEFORMATEX* raw_mix = nullptr;
    if (FAILED(audio_client->GetMixFormat(&raw_mix)) || !raw_mix) {
        return;
    }
    wil::unique_cotaskmem_ptr<WAVEFORMATEX> mix_fmt(raw_mix);

    UINT32 def_p = 0, fund_p = 0, min_p = 0, max_p = 0;
    HRESULT hr = E_FAIL;
    if (SUCCEEDED(audio_client->GetSharedModeEnginePeriod(mix_fmt.get(), &def_p, &fund_p, &min_p, &max_p)) &&
        min_p > 0) {
        hr = audio_client->InitializeSharedAudioStream(AUDCLNT_STREAMFLAGS_EVENTCALLBACK, min_p, mix_fmt.get(),
                                                       nullptr);
    }
    if (FAILED(hr)) {
        hr = audio_client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 100000, 0,
                                      mix_fmt.get(), nullptr);
        if (FAILED(hr)) return;
    }

    wil::unique_event mic_event;
    mic_event.create();
    if (FAILED(audio_client->SetEventHandle(mic_event.get()))) {
        return;
    }

    wil::com_ptr<IAudioCaptureClient> capture_client;
    if (FAILED(audio_client->GetService(IID_PPV_ARGS(&capture_client)))) {
        return;
    }

    MediaFoundationOpusCodec encoder;
    const uint32_t mic_rate = mix_fmt->nSamplesPerSec ? mix_fmt->nSamplesPerSec : kSampleRate;
    if (FAILED(encoder.InitEncoder(mic_rate, kChannels, 64000))) {
        return;
    }

    if (FAILED(audio_client->Start())) {
        return;
    }
    auto stop_client = wil::scope_exit([&] { audio_client->Stop(); });

    const size_t samples_per_packet = static_cast<size_t>((mic_rate / 50u) * kChannels);
    std::vector<float> accum_pcm;
    accum_pcm.reserve(samples_per_packet * 2);
    std::vector<uint8_t> opus_out;
    HANDLE wait_handles[2] = {mic_stop_event_.get(), mic_event.get()};

    while (mic_running_.load(std::memory_order_acquire)) {
        const DWORD wait_res = WaitForMultipleObjects(2, wait_handles, FALSE, 25);
        if (wait_res == WAIT_OBJECT_0) {
            break;
        }
        UINT32 packet_frames = 0;
        while (SUCCEEDED(capture_client->GetNextPacketSize(&packet_frames)) && packet_frames > 0) {
            BYTE* data = nullptr;
            UINT32 num_frames = 0;
            DWORD flags = 0;
            if (FAILED(capture_client->GetBuffer(&data, &num_frames, &flags, nullptr, nullptr))) {
                break;
            }
            const BYTE* effective = (flags & AUDCLNT_BUFFERFLAGS_SILENT) ? nullptr : data;
            ConvertCaptureFramesToStereoFloat(effective, num_frames, mix_fmt.get(), accum_pcm);
            capture_client->ReleaseBuffer(num_frames);

            while (accum_pcm.size() >= samples_per_packet) {
                const uint64_t pts_us = NowMicros();
                if (SUCCEEDED(encoder.EncodePcm(std::span<const float>(accum_pcm.data(), samples_per_packet), pts_us,
                                                opus_out)) &&
                    !opus_out.empty() && mic_cb_) {
                    mic_cb_(opus_out, mic_rate, kChannels, pts_us, true);
                }
                accum_pcm.erase(accum_pcm.begin(),
                                accum_pcm.begin() + static_cast<std::ptrdiff_t>(samples_per_packet));
            }
        }
    }
}

void WasapiAudioEngine::Shutdown() {
    StopHostLoopbackCapture();
    StopHostRemoteMicPlayback();
    StopClientPlayback();
    StopMicCapture();
}

AudioDiagnostics WasapiAudioEngine::GetDiagnostics() const {
    AudioDiagnostics diag{};
    diag.opus_mft_available = MediaFoundationOpusCodec::ProbeAvailable();
    diag.loopback_active = loopback_running_.load(std::memory_order_relaxed);
    diag.process_loopback_active = process_loopback_active_.load(std::memory_order_relaxed);
    diag.speaker_mute_isolated = diag.process_loopback_active || virtual_capture_sink_active_.load(std::memory_order_relaxed);
    diag.playback_active = playback_running_.load(std::memory_order_relaxed);
    diag.mic_capture_active = mic_running_.load(std::memory_order_relaxed);
    diag.voice_intercom_speaker_mode = voice_intercom_speaker_mode_.load(std::memory_order_relaxed);
    diag.playback_engine_period_frames = playback_period_frames_.load(std::memory_order_relaxed);
    diag.sample_rate = kSampleRate;
    {
        std::scoped_lock lock(mute_mutex_);
        diag.host_speakers_muted = current_speaker_muted_;
        diag.status_message = status_message_;
    }

    ScopedComApartment co_init(COINIT_MULTITHREADED);
    wil::com_ptr<IMMDeviceEnumerator> enumerator;
    if (SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
        wil::com_ptr<IMMDevice> dev;
        if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &dev))) {
            QueryEndpointFriendlyName(dev.get(), diag.render_endpoint_name);
        }
        dev.reset();
        if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eCapture, eCommunications, &dev))) {
            QueryEndpointFriendlyName(dev.get(), diag.capture_endpoint_name);
        }
        wil::com_ptr<IMMDevice> vmic;
        if (SUCCEEDED(FindVirtualAudioRenderEndpoint(enumerator.get(), vmic, diag.virtual_mic_sink_name))) {
            diag.virtual_mic_sink_found = true;
        }
    }
    return diag;
}

} // namespace velox::media
