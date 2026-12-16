#pragma once

#include "media/VideoEncoder.h"

#include <d3d11.h>
#include <d3d11_4.h>
#include <dxgi1_6.h>
#include <mfreadwrite.h>
#include <wil/com.h>
#include <wil/resource.h>

#include <atomic>
#include <cstdint>
#include <list>
#include <mutex>
#include <span>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

namespace velox::media {

/// Normalized viewport rect inside the render surface where aspect-fitted video is drawn.
struct VideoViewportRect {
    float left = 0.0f;
    float top = 0.0f;
    float width = 0.0f;
    float height = 0.0f;
};

/// Zero-copy `IDXGISwapChain3` Flip-Model renderer supporting:
/// - `DXGI_SWAP_EFFECT_FLIP_DISCARD`, `DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING`,
///   `DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT`, `SetMaximumFrameLatency(1)`
/// - 2K@170Hz / 4K@120Hz+ VRR / unlocked presentation
/// - HDR10 (`DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020`, `DXGI_FORMAT_R10G10B10A2_UNORM`)
/// - HLSL zero-copy NV12 / P010 PQ / YUV 4:4:4 / BGRA shaders + hardware cursor sprite overlay
/// - Both Win32 child HWND (tearing-capable) and WinUI 3 `SwapChainPanel` (`ISwapChainPanelNative`) hosts
/// - Client local PNG screenshot capture (WIC) & compressed MP4 stream recording (`IMFSinkWriter`)
class D3D11SwapChainRenderer final {
public:
    D3D11SwapChainRenderer() = default;
    ~D3D11SwapChainRenderer();

    D3D11SwapChainRenderer(const D3D11SwapChainRenderer&) = delete;
    D3D11SwapChainRenderer& operator=(const D3D11SwapChainRenderer&) = delete;

    /// Initializes Flip-Model tearing-capable swapchain targeting a Win32 HWND.
    HRESULT InitializeForHwnd(HWND hwnd, uint32_t width, uint32_t height, bool enable_hdr = false);

    /// Initializes Flip-Model composition swapchain attached to a WinUI 3 `SwapChainPanel`
    /// (`IUnknown*` supporting `ISwapChainPanelNative` / `winrt::get_unknown(panel)`).
    HRESULT InitializeForSwapChainPanel(IUnknown* swap_chain_panel_unknown, uint32_t width, uint32_t height,
                                        float dpi_scale = 1.0f, bool enable_hdr = false);

    /// Resizes swapchain buffers cleanly (call on window/panel SizeChanged or DPI change).
    HRESULT Resize(uint32_t width, uint32_t height, float dpi_scale = 1.0f);

    /// Switches between SDR (BT.709) and HDR10 (BT.2020 PQ G2084) output dynamically.
    HRESULT SetHdrOutputEnabled(bool enable_hdr);

    /// Enables or disables `DXGI_PRESENT_ALLOW_TEARING` unlocked presentation (HWND mode).
    void SetAllowTearing(bool allow_tearing) noexcept {
        allow_tearing_enabled_.store(allow_tearing, std::memory_order_relaxed);
    }

    /// Renders a decoded GPU texture (`NV12`, `P010`, `AYUV`, `Y410`, or `B8G8R8A8`) zero-copy
    /// and presents immediately with hardware cursor overlay.
    HRESULT RenderVideoTexture(ID3D11Texture2D* video_texture, UINT subresource_index, uint32_t video_width,
                               uint32_t video_height, DXGI_FORMAT format, uint32_t vx_flags);

    /// Updates hardware cursor position & cached BGRA texture shape (`on_cursor_update`).
    /// Safe to call from Rust callback thread; triggers low-latency cursor overlay update.
    void UpdateHardwareCursor(float norm_x, float norm_y, bool visible, uint64_t shape_hash, uint32_t width,
                              uint32_t height, uint32_t hot_x, uint32_t hot_y, std::span<const uint8_t> bgra);

    /// Re-presents the latest video frame with updated hardware cursor state (e.g. local 170Hz pointer refresh).
    HRESULT PresentCursorOnly();

    /// Captures the current displayed stream frame to an RGBA/BGRA PNG file on disk via WIC.
    HRESULT SaveScreenshotPng(std::wstring_view output_path);

    /// Captures the current displayed stream frame into an in-memory PNG byte buffer via WIC.
    HRESULT CaptureCurrentFramePng(std::vector<uint8_t>& out_png_bytes);

    /// Starts local MP4 recording via Media Foundation `IMFSinkWriter` (remuxing compressed Annex-B video packets).
    HRESULT StartRecordingMp4(std::wstring_view output_path, uint32_t width, uint32_t height, uint32_t fps = 60,
                              VideoCodec codec = VideoCodec::HEVC);

    /// Appends an incoming compressed Annex-B video access unit to the active MP4 recording (safe from callback thread).
    HRESULT WriteRecordingVideoPacket(std::span<const uint8_t> annexb_nal, uint64_t pts_us, bool is_keyframe);

    /// Finalizes and closes the active MP4 file cleanly.
    HRESULT StopRecordingMp4();

    [[nodiscard]] bool IsRecording() const noexcept { return recording_active_.load(std::memory_order_acquire); }

    /// Releases swapchain, shaders, recorder, cached cursor textures, and D3D11 device.
    void Shutdown();

    /// Returns the shared D3D11 device so `VideoDecoder` decodes zero-copy onto the same adapter.
    [[nodiscard]] ID3D11Device* GetDevice() const noexcept { return device_.get(); }
    [[nodiscard]] ID3D11DeviceContext* GetContext() const noexcept { return context_.get(); }
    [[nodiscard]] bool IsTearingSupported() const noexcept { return tearing_supported_; }
    [[nodiscard]] bool IsHdrOutputActive() const noexcept { return hdr_output_active_; }
    [[nodiscard]] VideoViewportRect GetVideoViewportRect() const noexcept;

private:
    struct CursorTextureEntry {
        wil::com_ptr<ID3D11Texture2D> texture;
        wil::com_ptr<ID3D11ShaderResourceView> srv;
        uint32_t width = 0;
        uint32_t height = 0;
        uint32_t hot_x = 0;
        uint32_t hot_y = 0;
    };

    struct CursorOverlayState {
        float norm_x = 0.5f;
        float norm_y = 0.5f;
        bool visible = false;
        uint64_t shape_hash = 0;
        uint32_t width = 0;
        uint32_t height = 0;
        uint32_t hot_x = 0;
        uint32_t hot_y = 0;
        bool shape_dirty = false;
        std::vector<uint8_t> pending_bgra;
    };

    HRESULT CreateDeviceAndFactory();
    HRESULT CreateShadersAndPipelineStates();
    HRESULT CreateRenderTargetView();
    HRESULT ConfigureColorSpace(bool hdr10);
    HRESULT ApplyCompositionScale(float dpi_scale);
    HRESULT RenderVideoPassToTarget(ID3D11RenderTargetView* target_rtv, uint32_t target_w, uint32_t target_h,
                                    ID3D11Texture2D* video_texture, UINT subresource_index, uint32_t video_width,
                                    uint32_t video_height, DXGI_FORMAT format, uint32_t vx_flags,
                                    bool force_sdr_tonemap, bool draw_cursor);
    HRESULT DrawFrameInternal(ID3D11Texture2D* video_texture, UINT subresource_index, uint32_t video_width,
                              uint32_t video_height, DXGI_FORMAT format, uint32_t vx_flags);
    void UploadPendingCursorIfNeeded();
    void DrawHardwareCursor(const VideoViewportRect& video_rect, uint32_t video_w, uint32_t video_h);
    [[nodiscard]] VideoViewportRect ComputeLetterboxRect(uint32_t video_w, uint32_t video_h, uint32_t surf_w,
                                                         uint32_t surf_h) const noexcept;

    mutable std::mutex render_mutex_;
    wil::com_ptr<IDXGIFactory6> factory_;
    wil::com_ptr<ID3D11Device> device_;
    wil::com_ptr<ID3D11DeviceContext> context_;
    wil::com_ptr<IDXGISwapChain3> swap_chain_;
    wil::com_ptr<ID3D11RenderTargetView> rtv_;
    wil::unique_handle frame_latency_waitable_;

    // Shaders & GPU pipeline states
    wil::com_ptr<ID3D11VertexShader> vs_fullscreen_;
    wil::com_ptr<ID3D11VertexShader> vs_cursor_;
    wil::com_ptr<ID3D11PixelShader> ps_nv12_bt709_;
    wil::com_ptr<ID3D11PixelShader> ps_p010_pq_;
    wil::com_ptr<ID3D11PixelShader> ps_yuv444_;
    wil::com_ptr<ID3D11PixelShader> ps_bgra_;
    wil::com_ptr<ID3D11PixelShader> ps_cursor_;
    wil::com_ptr<ID3D11SamplerState> linear_sampler_;
    wil::com_ptr<ID3D11BlendState> alpha_blend_state_;
    wil::com_ptr<ID3D11RasterizerState> rasterizer_state_;
    wil::com_ptr<ID3D11Buffer> video_cbuffer_;
    wil::com_ptr<ID3D11Buffer> cursor_cbuffer_;

    // Cached last frame for zero-latency cursor-only re-presents & PNG screenshots
    wil::com_ptr<ID3D11Texture2D> last_video_tex_;
    UINT last_subresource_index_ = 0;
    uint32_t last_video_width_ = 0;
    uint32_t last_video_height_ = 0;
    DXGI_FORMAT last_video_format_ = DXGI_FORMAT_UNKNOWN;
    uint32_t last_video_flags_ = 0;

    // Hardware cursor LRU cache (bounded to 64 shapes)
    mutable std::mutex cursor_mutex_;
    CursorOverlayState cursor_state_{};
    std::list<uint64_t> cursor_lru_;
    std::unordered_map<uint64_t, std::pair<CursorTextureEntry, std::list<uint64_t>::iterator>> cursor_cache_;

    // Local MP4 IMFSinkWriter recording state
    std::mutex record_mutex_;
    wil::com_ptr<IMFSinkWriter> sink_writer_;
    DWORD record_stream_index_ = 0;
    bool record_mf_started_ = false;
    bool record_seen_keyframe_ = false;
    uint64_t record_base_pts_us_ = 0;
    uint32_t record_fps_ = 60;
    std::atomic<bool> recording_active_{false};

    uint32_t surface_width_ = 1280;
    uint32_t surface_height_ = 720;
    float dpi_scale_ = 1.0f;
    bool composition_mode_ = false;
    bool tearing_supported_ = false;
    bool hdr_output_active_ = false;
    std::atomic<bool> allow_tearing_enabled_{true};
    VideoViewportRect current_video_rect_{};
};

} // namespace velox::media
