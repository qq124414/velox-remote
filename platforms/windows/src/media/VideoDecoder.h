#pragma once

#include "media/VideoEncoder.h"

#include <codecapi.h>
#include <d3d11.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <strmif.h>
#include <wil/com.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <span>
#include <thread>
#include <vector>

namespace velox::media {

/// Zero-copy GPU texture produced by MediaFoundation D3D11VA hardware decoder.
struct DecodedVideoFrame {
    wil::com_ptr<ID3D11Texture2D> texture;
    UINT subresource_index = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_NV12;
    uint64_t pts_us = 0;
    uint32_t vx_flags = 0;
    float decode_latency_ms = 0.0f;
};

/// Hardware MediaFoundation D3D11VA low-latency decoder outputting GPU `ID3D11Texture2D`
/// directly to `D3D11SwapChainRenderer` with zero CPU readback.
/// Safe to feed directly from Rust `VxClientCallbacks::on_video_frame` via non-blocking queue.
class VideoDecoder final {
public:
    using DecodedCallback = std::function<void(const DecodedVideoFrame& frame)>;

    VideoDecoder() = default;
    ~VideoDecoder();

    VideoDecoder(const VideoDecoder&) = delete;
    VideoDecoder& operator=(const VideoDecoder&) = delete;

    /// Initializes the decoder sharing `d3d_device` with `D3D11SwapChainRenderer`.
    HRESULT Initialize(ID3D11Device* d3d_device, DecodedCallback callback);

    /// Non-blocking enqueue safe to call directly from `VxClientCallbacks::on_video_frame`.
    void EnqueueAccessUnit(std::span<const uint8_t> nal_data, uint32_t width, uint32_t height, uint64_t pts_us,
                           uint32_t vx_flags);

    /// Flushes decoder pipeline (e.g. after resolution/codec switch or PLI keyframe recovery).
    void Flush();

    /// Stops decode thread and releases MediaFoundation/D3D11 resources.
    void Shutdown();

    [[nodiscard]] float GetLastDecodeLatencyMs() const noexcept {
        return last_decode_ms_.load(std::memory_order_relaxed);
    }
    [[nodiscard]] VideoCodec GetActiveCodec() const noexcept { return active_codec_; }

private:
    struct QueuedAccessUnit {
        std::vector<uint8_t> bytes;
        uint32_t width = 0;
        uint32_t height = 0;
        uint64_t pts_us = 0;
        uint32_t vx_flags = 0;
        double enqueue_ms = 0.0;
    };

    void DecodeWorkerLoop();
    HRESULT EnsureDecoderConfigured(VideoCodec codec, uint32_t width, uint32_t height, uint32_t vx_flags);
    HRESULT NegotiateOutputType(uint32_t vx_flags);
    HRESULT DecodeSingleUnit(const QueuedAccessUnit& unit);
    bool DrainOneOutputSample(uint64_t fallback_pts_us, uint32_t vx_flags, double start_ms, HRESULT& out_hr);
    void DrainOutputSamples(uint64_t fallback_pts_us, uint32_t vx_flags, double start_ms);
    void EmitDecodedSample(IMFSample* sample, uint64_t fallback_pts_us, uint32_t vx_flags, double start_ms);
    void ReleaseDecoderObjects() noexcept;
    [[nodiscard]] static VideoCodec CodecFromVxFlags(uint32_t vx_flags) noexcept;
    [[nodiscard]] static double NowMs() noexcept;

    wil::com_ptr<ID3D11Device> device_;
    wil::com_ptr<ID3D11DeviceContext> device_ctx_;
    wil::com_ptr<IMFDXGIDeviceManager> dxgi_manager_;
    wil::com_ptr<IMFTransform> mf_decoder_;
    wil::com_ptr<IMFMediaEventGenerator> mf_event_gen_;
    wil::com_ptr<ICodecAPI> codec_api_;
    wil::com_ptr<ID3D11Texture2D> cpu_upload_tex_;
    uint32_t cpu_upload_w_ = 0;
    uint32_t cpu_upload_h_ = 0;
    DecodedCallback callback_;

    bool mf_started_ = false;
    UINT mf_reset_token_ = 0;
    bool mf_is_async_ = false;
    uint32_t mf_need_input_count_ = 0;
    bool use_cpu_upload_ = false;
    VideoCodec active_codec_ = VideoCodec::HEVC;
    uint32_t configured_width_ = 0;
    uint32_t configured_height_ = 0;
    bool configured_hdr10_ = false;
    bool configured_yuv444_ = false;
    DXGI_FORMAT negotiated_output_format_ = DXGI_FORMAT_NV12;
    bool output_provides_samples_ = false;

    std::mutex queue_mutex_;
    std::condition_variable queue_cv_;
    std::deque<QueuedAccessUnit> input_queue_;
    std::atomic<bool> running_{false};
    std::atomic<bool> flush_requested_{false};
    std::atomic<float> last_decode_ms_{0.0f};
    std::thread decode_thread_;
};

} // namespace velox::media
