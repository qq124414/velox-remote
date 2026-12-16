#include "media/VideoDecoder.h"

#if __has_include("vx_core.h")
#include "vx_core.h"
#else
#include "../../../../include/vx_core.h"
#endif

#include <avrt.h>
#include <mfapi.h>
#include <mferror.h>

#include <algorithm>
#include <cstring>

namespace velox::media {

namespace {

constexpr size_t kMaxQueuedAccessUnits = 4;

constexpr GUID kVeloxVideoFormatAV1 = {
    0x31305641, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}};

GUID CodecToMfInputSubtype(VideoCodec codec) noexcept {
    switch (codec) {
        case VideoCodec::AV1:
            return kVeloxVideoFormatAV1;
        case VideoCodec::H264:
            return MFVideoFormat_H264;
        case VideoCodec::HEVC:
        default:
            return MFVideoFormat_HEVC;
    }
}

DXGI_FORMAT MfSubtypeToDxgi(const GUID& subtype) noexcept {
    if (subtype == MFVideoFormat_P010) return DXGI_FORMAT_P010;
    if (subtype == MFVideoFormat_AYUV) return DXGI_FORMAT_AYUV;
    if (subtype == MFVideoFormat_Y410) return DXGI_FORMAT_Y410;
    if (subtype == MFVideoFormat_NV12) return DXGI_FORMAT_NV12;
    return DXGI_FORMAT_UNKNOWN;
}

} // namespace

VideoDecoder::~VideoDecoder() {
    Shutdown();
}

VideoCodec VideoDecoder::CodecFromVxFlags(uint32_t vx_flags) noexcept {
    if ((vx_flags & VX_CODEC_AV1) != 0) return VideoCodec::AV1;
    if ((vx_flags & VX_CODEC_H264) != 0) return VideoCodec::H264;
    return VideoCodec::HEVC;
}

double VideoDecoder::NowMs() noexcept {
    LARGE_INTEGER freq{};
    LARGE_INTEGER counter{};
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&counter);
    if (freq.QuadPart <= 0) return 0.0;
    return (static_cast<double>(counter.QuadPart) * 1000.0) / static_cast<double>(freq.QuadPart);
}

HRESULT VideoDecoder::Initialize(ID3D11Device* d3d_device, DecodedCallback callback) {
    if (!d3d_device) {
        return E_INVALIDARG;
    }
    Shutdown();

    HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
    if (FAILED(hr)) return hr;
    mf_started_ = true;

    device_ = d3d_device;
    device_->GetImmediateContext(&device_ctx_);
    callback_ = std::move(callback);

    hr = MFCreateDXGIDeviceManager(&mf_reset_token_, &dxgi_manager_);
    if (FAILED(hr)) {
        Shutdown();
        return hr;
    }
    hr = dxgi_manager_->ResetDevice(device_.get(), mf_reset_token_);
    if (FAILED(hr)) {
        Shutdown();
        return hr;
    }

    running_.store(true, std::memory_order_release);
    decode_thread_ = std::thread(&VideoDecoder::DecodeWorkerLoop, this);
    return S_OK;
}

void VideoDecoder::EnqueueAccessUnit(std::span<const uint8_t> nal_data, uint32_t width, uint32_t height,
                                     uint64_t pts_us, uint32_t vx_flags) {
    if (nal_data.empty() || !running_.load(std::memory_order_acquire)) {
        return;
    }

    QueuedAccessUnit unit{};
    unit.bytes.assign(nal_data.begin(), nal_data.end());
    unit.width = width;
    unit.height = height;
    unit.pts_us = pts_us;
    unit.vx_flags = vx_flags;
    unit.enqueue_ms = NowMs();

    {
        std::scoped_lock lock(queue_mutex_);
        // Bounded queue guarantees zero Rust callback blocking & prevents latency drift.
        if ((vx_flags & VX_FRAME_KEYFRAME) != 0 && input_queue_.size() >= kMaxQueuedAccessUnits) {
            input_queue_.clear();
        } else {
            while (input_queue_.size() >= kMaxQueuedAccessUnits) {
                input_queue_.pop_front();
            }
        }
        input_queue_.push_back(std::move(unit));
    }
    queue_cv_.notify_one();
}

void VideoDecoder::Flush() {
    {
        std::scoped_lock lock(queue_mutex_);
        input_queue_.clear();
        flush_requested_.store(true, std::memory_order_release);
    }
    queue_cv_.notify_one();
}

void VideoDecoder::Shutdown() {
    running_.store(false, std::memory_order_release);
    queue_cv_.notify_all();
    if (decode_thread_.joinable()) {
        decode_thread_.join();
    }

    {
        std::scoped_lock lock(queue_mutex_);
        input_queue_.clear();
    }

    ReleaseDecoderObjects();
    cpu_upload_tex_.reset();
    cpu_upload_w_ = 0;
    cpu_upload_h_ = 0;
    dxgi_manager_.reset();
    device_ctx_.reset();
    device_.reset();

    if (mf_started_) {
        MFShutdown();
        mf_started_ = false;
    }
}

void VideoDecoder::ReleaseDecoderObjects() noexcept {
    if (mf_decoder_) {
        mf_decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
        mf_decoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    }
    mf_event_gen_.reset();
    mf_is_async_ = false;
    mf_need_input_count_ = 0;
    use_cpu_upload_ = false;
    codec_api_.reset();
    mf_decoder_.reset();
    configured_width_ = 0;
    configured_height_ = 0;
}

HRESULT VideoDecoder::EnsureDecoderConfigured(VideoCodec codec, uint32_t width, uint32_t height, uint32_t vx_flags) {
    const bool hdr10 = (vx_flags & (VX_FRAME_HDR10 | VX_FRAME_HDR_VIVID)) != 0;
    const bool yuv444 = (vx_flags & VX_FRAME_YUV444) != 0;

    if (mf_decoder_ && active_codec_ == codec && configured_width_ == width && configured_height_ == height &&
        configured_hdr10_ == hdr10 && configured_yuv444_ == yuv444) {
        return S_OK;
    }

    ReleaseDecoderObjects();

    const GUID in_subtype = CodecToMfInputSubtype(codec);
    MFT_REGISTER_TYPE_INFO in_info{MFMediaType_Video, in_subtype};
    IMFActivate** raw_activates = nullptr;
    UINT32 count = 0;
    HRESULT hr = MFTEnumEx(MFT_CATEGORY_VIDEO_DECODER,
                           MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_ASYNCMFT |
                               MFT_ENUM_FLAG_SORTANDFILTER,
                           &in_info, nullptr, &raw_activates, &count);
    if (FAILED(hr) || count == 0 || !raw_activates) {
        return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
    }

    wil::com_ptr<IMFTransform> chosen;
    wil::com_ptr<IMFTransform> cpu_fallback;
    bool chosen_is_async = false;
    bool fallback_is_async = false;
    for (UINT32 i = 0; i < count; ++i) {
        wil::com_ptr<IMFActivate> act;
        act.attach(raw_activates[i]);
        if (!chosen && act) {
            wil::com_ptr<IMFTransform> candidate;
            if (SUCCEEDED(act->ActivateObject(IID_PPV_ARGS(&candidate))) && candidate) {
                UINT32 async_flag = 0;
                wil::com_ptr<IMFAttributes> attrs;
                if (SUCCEEDED(candidate->GetAttributes(&attrs)) && attrs) {
                    attrs->GetUINT32(MF_TRANSFORM_ASYNC, &async_flag);
                    if (async_flag != 0) {
                        attrs->SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, TRUE);
                    }
                    attrs->SetUINT32(MF_LOW_LATENCY, TRUE);
                    attrs->SetUINT32(MF_SA_D3D11_AWARE, TRUE);
                }
                if (SUCCEEDED(candidate->ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
                                                        reinterpret_cast<ULONG_PTR>(dxgi_manager_.get())))) {
                    chosen = std::move(candidate);
                    chosen_is_async = (async_flag != 0);
                } else if (!cpu_fallback) {
                    cpu_fallback = std::move(candidate);
                    fallback_is_async = (async_flag != 0);
                }
            }
        }
    }
    CoTaskMemFree(raw_activates);

    if (chosen) {
        mf_decoder_ = std::move(chosen);
        mf_is_async_ = chosen_is_async;
        use_cpu_upload_ = false;
    } else if (cpu_fallback) {
        mf_decoder_ = std::move(cpu_fallback);
        mf_is_async_ = fallback_is_async;
        use_cpu_upload_ = true;
    } else {
        return E_FAIL;
    }
    mf_need_input_count_ = 0;
    if (mf_is_async_) {
        mf_event_gen_ = mf_decoder_.try_query<IMFMediaEventGenerator>();
        if (!mf_event_gen_) {
            mf_is_async_ = false;
        }
    }

    // Enable hardware low-latency decode (zero picture reorder delay)
    codec_api_ = mf_decoder_.try_query<ICodecAPI>();
    if (codec_api_) {
        VARIANT v{};
        v.vt = VT_BOOL;
        v.boolVal = VARIANT_TRUE;
        codec_api_->SetValue(&CODECAPI_AVLowLatencyMode, &v);
    }

    // Ensure decoder allocates D3D11 textures with SHADER_RESOURCE bind flags for zero-copy HLSL sampling
    wil::com_ptr<IMFAttributes> out_attrs;
    if (SUCCEEDED(mf_decoder_->GetOutputStreamAttributes(0, &out_attrs)) && out_attrs) {
        out_attrs->SetUINT32(MF_SA_D3D11_BINDFLAGS, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_DECODER);
        out_attrs->SetUINT32(MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT, 4);
    }

    wil::com_ptr<IMFMediaType> in_type;
    hr = MFCreateMediaType(&in_type);
    if (FAILED(hr)) return hr;
    in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    in_type->SetGUID(MF_MT_SUBTYPE, in_subtype);
    in_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    if (width > 0 && height > 0) {
        MFSetAttributeSize(in_type.get(), MF_MT_FRAME_SIZE, width, height);
    }
    hr = mf_decoder_->SetInputType(0, in_type.get(), 0);
    if (FAILED(hr)) return hr;

    hr = NegotiateOutputType(vx_flags);
    if (FAILED(hr)) return hr;

    mf_decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
    mf_decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);

    active_codec_ = codec;
    configured_width_ = width;
    configured_height_ = height;
    configured_hdr10_ = hdr10;
    configured_yuv444_ = yuv444;
    return S_OK;
}

HRESULT VideoDecoder::NegotiateOutputType(uint32_t vx_flags) {
    if (!mf_decoder_) return E_UNEXPECTED;

    const bool want_hdr10 = (vx_flags & (VX_FRAME_HDR10 | VX_FRAME_HDR_VIVID)) != 0;
    const bool want_yuv444 = (vx_flags & VX_FRAME_YUV444) != 0;

    GUID preferred_order[4] = {};
    if (want_hdr10 && want_yuv444) {
        preferred_order[0] = MFVideoFormat_Y410;
        preferred_order[1] = MFVideoFormat_P010;
        preferred_order[2] = MFVideoFormat_AYUV;
        preferred_order[3] = MFVideoFormat_NV12;
    } else if (want_hdr10) {
        preferred_order[0] = MFVideoFormat_P010;
        preferred_order[1] = MFVideoFormat_NV12;
        preferred_order[2] = MFVideoFormat_AYUV;
        preferred_order[3] = MFVideoFormat_Y410;
    } else if (want_yuv444) {
        preferred_order[0] = MFVideoFormat_AYUV;
        preferred_order[1] = MFVideoFormat_Y410;
        preferred_order[2] = MFVideoFormat_NV12;
        preferred_order[3] = MFVideoFormat_P010;
    } else {
        preferred_order[0] = MFVideoFormat_NV12;
        preferred_order[1] = MFVideoFormat_P010;
        preferred_order[2] = MFVideoFormat_AYUV;
        preferred_order[3] = MFVideoFormat_Y410;
    }

    wil::com_ptr<IMFMediaType> selected_type;
    int best_rank = 999;

    for (DWORD idx = 0;; ++idx) {
        wil::com_ptr<IMFMediaType> candidate;
        HRESULT hr = mf_decoder_->GetOutputAvailableType(0, idx, &candidate);
        if (hr == MF_E_NO_MORE_TYPES || FAILED(hr)) {
            break;
        }
        GUID subtype{};
        if (FAILED(candidate->GetGUID(MF_MT_SUBTYPE, &subtype))) {
            continue;
        }
        for (int rank = 0; rank < 4; ++rank) {
            if (subtype == preferred_order[rank] && rank < best_rank) {
                best_rank = rank;
                selected_type = candidate;
                break;
            }
        }
    }

    if (!selected_type) {
        return MF_E_INVALIDMEDIATYPE;
    }

    GUID selected_subtype{};
    selected_type->GetGUID(MF_MT_SUBTYPE, &selected_subtype);
    HRESULT hr = mf_decoder_->SetOutputType(0, selected_type.get(), 0);
    if (FAILED(hr)) return hr;

    negotiated_output_format_ = MfSubtypeToDxgi(selected_subtype);
    if (negotiated_output_format_ == DXGI_FORMAT_UNKNOWN) {
        negotiated_output_format_ = DXGI_FORMAT_NV12;
    }

    MFT_OUTPUT_STREAM_INFO stream_info{};
    if (SUCCEEDED(mf_decoder_->GetOutputStreamInfo(0, &stream_info))) {
        output_provides_samples_ =
            (stream_info.dwFlags & (MFT_OUTPUT_STREAM_PROVIDES_SAMPLES | MFT_OUTPUT_STREAM_CAN_PROVIDE_SAMPLES)) != 0;
    }
    return S_OK;
}

HRESULT VideoDecoder::DecodeSingleUnit(const QueuedAccessUnit& unit) {
    const VideoCodec codec = CodecFromVxFlags(unit.vx_flags);
    HRESULT hr = EnsureDecoderConfigured(codec, unit.width, unit.height, unit.vx_flags);
    if (FAILED(hr)) {
        return hr;
    }

    wil::com_ptr<IMFMediaBuffer> in_buf;
    hr = MFCreateMemoryBuffer(static_cast<DWORD>(unit.bytes.size()), &in_buf);
    if (FAILED(hr)) return hr;

    BYTE* dst = nullptr;
    hr = in_buf->Lock(&dst, nullptr, nullptr);
    if (FAILED(hr)) return hr;
    std::memcpy(dst, unit.bytes.data(), unit.bytes.size());
    in_buf->Unlock();
    in_buf->SetCurrentLength(static_cast<DWORD>(unit.bytes.size()));

    wil::com_ptr<IMFSample> in_sample;
    hr = MFCreateSample(&in_sample);
    if (FAILED(hr)) return hr;
    in_sample->AddBuffer(in_buf.get());
    in_sample->SetSampleTime(static_cast<LONGLONG>(unit.pts_us * 10ull));
    if ((unit.vx_flags & VX_FRAME_KEYFRAME) != 0) {
        in_sample->SetUINT32(MFSampleExtension_CleanPoint, TRUE);
    }

    const double t0 = unit.enqueue_ms > 0.0 ? unit.enqueue_ms : NowMs();

    // Async Hardware MFTs (Microsoft HEVC / Intel / AMD / NVIDIA) require IMFMediaEventGenerator pumping.
    if (mf_is_async_ && mf_event_gen_) {
        for (int spin = 0; spin < 16 && mf_need_input_count_ == 0; ++spin) {
            wil::com_ptr<IMFMediaEvent> ev;
            hr = mf_event_gen_->GetEvent(0, &ev);
            if (FAILED(hr) || !ev) return hr;
            MediaEventType ev_type = MEUnknown;
            ev->GetType(&ev_type);
            if (ev_type == METransformNeedInput) {
                ++mf_need_input_count_;
            } else if (ev_type == METransformHaveOutput) {
                HRESULT out_hr = S_OK;
                DrainOneOutputSample(unit.pts_us, unit.vx_flags, t0, out_hr);
                if (out_hr == MF_E_TRANSFORM_STREAM_CHANGE) {
                    DrainOneOutputSample(unit.pts_us, unit.vx_flags, t0, out_hr);
                }
            } else if (ev_type == MEError) {
                ReleaseDecoderObjects();
                return E_FAIL;
            }
        }
        if (mf_need_input_count_ == 0) {
            return MF_E_NOTACCEPTING;
        }
        --mf_need_input_count_;
        hr = mf_decoder_->ProcessInput(0, in_sample.get(), 0);
        if (FAILED(hr)) return hr;

        bool got_output = false;
        for (int spin = 0; spin < 12; ++spin) {
            const DWORD flags = (spin == 0 && !got_output && mf_need_input_count_ == 0) ? 0u : MF_EVENT_FLAG_NO_WAIT;
            wil::com_ptr<IMFMediaEvent> ev;
            hr = mf_event_gen_->GetEvent(flags, &ev);
            if (hr == MF_E_NO_EVENTS_AVAILABLE) {
                break;
            }
            if (FAILED(hr) || !ev) {
                break;
            }
            MediaEventType ev_type = MEUnknown;
            ev->GetType(&ev_type);
            if (ev_type == METransformHaveOutput) {
                HRESULT out_hr = S_OK;
                bool emitted = DrainOneOutputSample(unit.pts_us, unit.vx_flags, t0, out_hr);
                if (out_hr == MF_E_TRANSFORM_STREAM_CHANGE) {
                    emitted = DrainOneOutputSample(unit.pts_us, unit.vx_flags, t0, out_hr);
                }
                if (emitted) {
                    got_output = true;
                }
            } else if (ev_type == METransformNeedInput) {
                ++mf_need_input_count_;
            } else if (ev_type == MEError) {
                ReleaseDecoderObjects();
                return E_FAIL;
            }
        }
        return S_OK;
    }

    // Synchronous MFT fast path
    hr = mf_decoder_->ProcessInput(0, in_sample.get(), 0);
    if (hr == MF_E_NOTACCEPTING) {
        DrainOutputSamples(unit.pts_us, unit.vx_flags, t0);
        hr = mf_decoder_->ProcessInput(0, in_sample.get(), 0);
    }
    if (FAILED(hr)) return hr;

    DrainOutputSamples(unit.pts_us, unit.vx_flags, t0);
    return S_OK;
}

bool VideoDecoder::DrainOneOutputSample(uint64_t fallback_pts_us, uint32_t vx_flags, double start_ms, HRESULT& out_hr) {
    out_hr = E_UNEXPECTED;
    if (!mf_decoder_) return false;

    MFT_OUTPUT_DATA_BUFFER out_buf{};
    out_buf.dwStreamID = 0;
    wil::com_ptr<IMFSample> alloc_sample;
    if (!output_provides_samples_) {
        out_hr = MFCreateSample(&alloc_sample);
        if (FAILED(out_hr)) return false;
        MFT_OUTPUT_STREAM_INFO info{};
        if (SUCCEEDED(mf_decoder_->GetOutputStreamInfo(0, &info)) && info.cbSize > 0) {
            wil::com_ptr<IMFMediaBuffer> mem_buf;
            if (SUCCEEDED(MFCreateMemoryBuffer(info.cbSize, &mem_buf))) {
                alloc_sample->AddBuffer(mem_buf.get());
            }
        }
        out_buf.pSample = alloc_sample.get();
    }

    DWORD status = 0;
    out_hr = mf_decoder_->ProcessOutput(0, 1, &out_buf, &status);
    wil::com_ptr<IMFCollection> events_guard;
    events_guard.attach(out_buf.pEvents);
    wil::com_ptr<IMFSample> owned_sample;
    if (output_provides_samples_ && out_buf.pSample) {
        owned_sample.attach(out_buf.pSample);
    }

    if (out_hr == MF_E_TRANSFORM_STREAM_CHANGE) {
        (void)NegotiateOutputType(vx_flags);
        return false;
    }
    if (FAILED(out_hr)) {
        return false;
    }

    IMFSample* sample = output_provides_samples_ ? owned_sample.get() : alloc_sample.get();
    if (sample && callback_) {
        EmitDecodedSample(sample, fallback_pts_us, vx_flags, start_ms);
        return true;
    }
    return false;
}

void VideoDecoder::EmitDecodedSample(IMFSample* sample, uint64_t fallback_pts_us, uint32_t vx_flags, double start_ms) {
    wil::com_ptr<IMFMediaBuffer> media_buf;
    if (FAILED(sample->GetBufferByIndex(0, &media_buf)) || !media_buf) {
        return;
    }

    wil::com_ptr<ID3D11Texture2D> gpu_tex;
    UINT subresource_idx = 0;
    uint32_t tex_w = configured_width_;
    uint32_t tex_h = configured_height_;
    DXGI_FORMAT tex_fmt = negotiated_output_format_;

    if (auto dxgi_buf = media_buf.try_query<IMFDXGIBuffer>()) {
        if (FAILED(dxgi_buf->GetResource(IID_PPV_ARGS(&gpu_tex))) || !gpu_tex) {
            return;
        }
        dxgi_buf->GetSubresourceIndex(&subresource_idx);
        D3D11_TEXTURE2D_DESC tex_desc{};
        gpu_tex->GetDesc(&tex_desc);
        tex_w = configured_width_ > 0 ? std::min(configured_width_, tex_desc.Width) : tex_desc.Width;
        tex_h = configured_height_ > 0 ? std::min(configured_height_, tex_desc.Height) : tex_desc.Height;
        if (tex_desc.Format != DXGI_FORMAT_UNKNOWN) {
            tex_fmt = tex_desc.Format;
        }
    } else if (device_ && device_ctx_ && configured_width_ >= 2 && configured_height_ >= 2) {
        // CPU-buffer MFT fallback: upload NV12 planes to a reusable D3D11 texture so video still paints.
        const uint32_t up_w = configured_width_ & ~1u;
        const uint32_t up_h = configured_height_ & ~1u;
        if (!cpu_upload_tex_ || cpu_upload_w_ != up_w || cpu_upload_h_ != up_h) {
            cpu_upload_tex_.reset();
            D3D11_TEXTURE2D_DESC desc{};
            desc.Width = up_w;
            desc.Height = up_h;
            desc.MipLevels = 1;
            desc.ArraySize = 1;
            desc.Format = DXGI_FORMAT_NV12;
            desc.SampleDesc.Count = 1;
            desc.Usage = D3D11_USAGE_DEFAULT;
            desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
            if (FAILED(device_->CreateTexture2D(&desc, nullptr, &cpu_upload_tex_))) {
                return;
            }
            cpu_upload_w_ = up_w;
            cpu_upload_h_ = up_h;
        }

        BYTE* src_ptr = nullptr;
        DWORD cur_len = 0;
        const size_t min_nv12_bytes = static_cast<size_t>(up_w) * up_h * 3 / 2;
        if (SUCCEEDED(media_buf->Lock(&src_ptr, nullptr, &cur_len)) && src_ptr && cur_len >= min_nv12_bytes) {
            device_ctx_->UpdateSubresource(cpu_upload_tex_.get(), 0, nullptr, src_ptr, up_w, 0);
            media_buf->Unlock();
            gpu_tex = cpu_upload_tex_;
            subresource_idx = 0;
            tex_w = up_w;
            tex_h = up_h;
            tex_fmt = DXGI_FORMAT_NV12;
        } else {
            if (src_ptr) media_buf->Unlock();
            return;
        }
    } else {
        return;
    }

    LONGLONG sample_time_100ns = 0;
    const uint64_t pts_us = SUCCEEDED(sample->GetSampleTime(&sample_time_100ns))
                                ? static_cast<uint64_t>(std::max<LONGLONG>(0, sample_time_100ns) / 10LL)
                                : fallback_pts_us;

    const float decode_ms = static_cast<float>(std::max(0.0, NowMs() - start_ms));
    last_decode_ms_.store(decode_ms, std::memory_order_relaxed);

    DecodedVideoFrame frame{};
    frame.texture = std::move(gpu_tex);
    frame.subresource_index = subresource_idx;
    frame.width = tex_w;
    frame.height = tex_h;
    frame.format = tex_fmt;
    frame.pts_us = pts_us;
    frame.vx_flags = vx_flags;
    frame.decode_latency_ms = decode_ms;
    callback_(frame);
}

void VideoDecoder::DrainOutputSamples(uint64_t fallback_pts_us, uint32_t vx_flags, double start_ms) {
    if (!mf_decoder_) return;
    for (;;) {
        HRESULT hr = S_OK;
        DrainOneOutputSample(fallback_pts_us, vx_flags, start_ms, hr);
        if (hr == MF_E_TRANSFORM_STREAM_CHANGE) {
            continue;
        }
        if (hr == MF_E_TRANSFORM_NEED_MORE_INPUT || FAILED(hr)) {
            break;
        }
    }
}

void VideoDecoder::DecodeWorkerLoop() {
    DWORD mmcss_idx = 0;
    HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Games", &mmcss_idx);
    auto revert_mmcss = wil::scope_exit([&] {
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
    });

    while (running_.load(std::memory_order_acquire)) {
        QueuedAccessUnit unit{};
        {
            std::unique_lock lock(queue_mutex_);
            queue_cv_.wait(lock, [&] {
                return !running_.load(std::memory_order_acquire) || flush_requested_.load(std::memory_order_acquire) ||
                       !input_queue_.empty();
            });
            if (!running_.load(std::memory_order_acquire)) {
                break;
            }
            if (flush_requested_.exchange(false, std::memory_order_acq_rel)) {
                if (mf_decoder_) {
                    mf_decoder_->ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
                    mf_need_input_count_ = 0;
                    mf_decoder_->ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
                }
                continue;
            }
            if (input_queue_.empty()) {
                continue;
            }
            unit = std::move(input_queue_.front());
            input_queue_.pop_front();
        }
        (void)DecodeSingleUnit(unit);
    }
}

} // namespace velox::media
