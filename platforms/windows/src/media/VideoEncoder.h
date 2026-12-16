#pragma once

#include <codecapi.h>
#include <d3d11.h>
#include <dxgi1_6.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mftransform.h>
#include <strmif.h>
#include <wil/com.h>
#include <wil/resource.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <span>
#include <string>
#include <vector>

namespace velox::media {

enum class VideoCodec : uint8_t {
    HEVC = 0,
    AV1 = 1,
    H264 = 2,
};

enum class EncoderBackend : uint8_t {
    None = 0,
    Nvenc = 1,
    MediaFoundationD3D11 = 2,
};

struct VideoEncoderConfig {
    VideoCodec codec = VideoCodec::HEVC;
    uint32_t width = 1920;
    uint32_t height = 1080;
    uint32_t fps = 60;
    uint32_t bitrate_kbps = 35000;
    bool yuv444 = false;
    bool hdr10 = false;
    bool prefer_nvenc = true;
};

struct EncodedPacket {
    std::vector<uint8_t> annexb_data;
    uint32_t width = 0;
    uint32_t height = 0;
    uint64_t pts_us = 0;
    uint32_t vx_flags = 0; // VX_CODEC_* | VX_FRAME_*
    float encode_latency_ms = 0.0f;
};

/// Live hardware encoder capability report for SettingsPage diagnostics.
struct EncoderDiagnostics {
    bool nvenc_dll_present = false;
    bool nvenc_session_supported = false;
    bool mf_hevc_hw = false;
    bool mf_av1_hw = false;
    bool mf_h264_hw = false;
    EncoderBackend active_backend = EncoderBackend::None;
    std::string gpu_adapter_name;
    std::string status_message;
};

/// Zero-copy GPU-to-GPU hardware video encoder taking `ID3D11Texture2D*` directly.
/// Primary fast path: dynamically loaded `nvEncodeAPI64.dll` (NVENC Ultra-Low-Latency P1,
/// zero B-frames, YUV 4:4:4 & 10-bit HDR10). Universal fallback: MediaFoundation D3D11VA
/// hardware `IMFTransform` (`IMFDXGIDeviceManager`, `CODECAPI_AVLowLatencyMode = TRUE`).
class VideoEncoder final {
public:
    using PacketCallback = std::function<void(const EncodedPacket& packet)>;

    VideoEncoder();
    ~VideoEncoder();

    VideoEncoder(const VideoEncoder&) = delete;
    VideoEncoder& operator=(const VideoEncoder&) = delete;

    /// Probes available NVIDIA NVENC and MediaFoundation hardware encoders on the host GPU.
    [[nodiscard]] static EncoderDiagnostics ProbeDiagnostics();

    /// Initializes the encoder bound directly to the capture `ID3D11Device`.
    HRESULT Initialize(ID3D11Device* d3d_device, const VideoEncoderConfig& config, PacketCallback callback);

    /// Encodes a GPU-resident `ID3D11Texture2D` zero-copy without CPU readback.
    HRESULT EncodeTexture(ID3D11Texture2D* gpu_texture, uint64_t pts_us);

    /// Requests an immediate IDR keyframe with inline VPS/SPS/PPS headers on the next frame.
    void ForceKeyframe() noexcept;

    /// Dynamically adjusts target bitrate & frame rate (from Rust ABR `on_target_bitrate`).
    HRESULT ReconfigureBitrate(uint32_t target_kbps, uint32_t target_fps);

    /// Releases GPU resources and encoder sessions cleanly.
    void Shutdown();

    [[nodiscard]] EncoderBackend GetActiveBackend() const noexcept { return active_backend_; }
    [[nodiscard]] VideoEncoderConfig GetConfig() const noexcept { return config_; }
    [[nodiscard]] float GetLastEncodeLatencyMs() const noexcept {
        return last_encode_ms_.load(std::memory_order_relaxed);
    }

private:
    struct NvencState;

    HRESULT InitializeNvenc(ID3D11Device* d3d_device, const VideoEncoderConfig& config);
    HRESULT EncodeWithNvenc(ID3D11Texture2D* gpu_texture, uint64_t pts_us, bool force_idr);
    HRESULT ReconfigureNvenc(uint32_t target_kbps, uint32_t target_fps);
    void ShutdownNvenc() noexcept;

    HRESULT InitializeMediaFoundation(ID3D11Device* d3d_device, const VideoEncoderConfig& config);
    HRESULT EncodeWithMediaFoundation(ID3D11Texture2D* gpu_texture, uint64_t pts_us, bool force_idr);
    HRESULT DrainSingleMfOutput(uint64_t pts_us, bool force_idr, double start_ms, bool& emitted);
    HRESULT ReconfigureMediaFoundation(uint32_t target_kbps, uint32_t target_fps);
    void ShutdownMediaFoundation() noexcept;

    HRESULT EnsureColorConvertSurface(ID3D11Texture2D* src_texture, DXGI_FORMAT target_format);
    HRESULT ConvertToEncoderInput(ID3D11Texture2D* src_texture, ID3D11Texture2D* dst_texture, bool hdr10);
    [[nodiscard]] uint32_t BuildVxFlags(bool is_keyframe) const noexcept;
    [[nodiscard]] static double NowMs() noexcept;

    mutable std::mutex mutex_;
    VideoEncoderConfig config_{};
    PacketCallback callback_;
    EncoderBackend active_backend_ = EncoderBackend::None;

    wil::com_ptr<ID3D11Device> device_;
    wil::com_ptr<ID3D11DeviceContext> context_;
    wil::com_ptr<ID3D11VideoDevice> video_device_;
    wil::com_ptr<ID3D11VideoContext> video_context_;
    wil::com_ptr<ID3D11VideoProcessorEnumerator> vp_enum_;
    wil::com_ptr<ID3D11VideoProcessor> vp_;
    wil::com_ptr<ID3D11Texture2D> converted_input_tex_;
    DXGI_FORMAT converted_format_ = DXGI_FORMAT_UNKNOWN;
    uint32_t vp_src_w_ = 0;
    uint32_t vp_src_h_ = 0;
    DXGI_FORMAT vp_src_fmt_ = DXGI_FORMAT_UNKNOWN;

    // NVENC dynamic state (pimpl hides NVENC ABI details from consumers)
    std::unique_ptr<NvencState> nvenc_;

    // MediaFoundation D3D11VA fallback state
    bool mf_started_ = false;
    UINT mf_reset_token_ = 0;
    wil::com_ptr<IMFDXGIDeviceManager> dxgi_manager_;
    wil::com_ptr<IMFTransform> mf_encoder_;
    wil::com_ptr<IMFMediaEventGenerator> mf_event_gen_;
    wil::com_ptr<ICodecAPI> codec_api_;
    DWORD mf_input_stream_id_ = 0;
    DWORD mf_output_stream_id_ = 0;
    bool mf_streaming_ = false;
    bool mf_is_async_ = false;
    uint32_t mf_need_input_count_ = 0;
    uint64_t frame_index_ = 0;

    std::atomic<bool> force_keyframe_{true};
    std::atomic<float> last_encode_ms_{0.0f};
};

} // namespace velox::media
