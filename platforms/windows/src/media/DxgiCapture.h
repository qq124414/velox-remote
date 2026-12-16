#pragma once

#if __has_include("vx_core.h")
#include "vx_core.h"
#else
#include "../../../../include/vx_core.h"
#endif

#include <d3d11.h>
#include <d3d11_4.h>
#include <dxgi1_6.h>
#include <wil/com.h>
#include <wil/resource.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <span>
#include <string>
#include <thread>
#include <vector>

namespace velox::media {

/// Metadata describing an active Windows display output enumerable via DXGI + Win32 CCD.
struct MonitorInfo {
    uint32_t index = 0;
    uint32_t adapter_index = 0;
    uint32_t output_index = 0;
    std::wstring device_name;
    std::wstring friendly_name;
    std::wstring adapter_name;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t refresh_hz = 60;
    RECT desktop_rect{};
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    bool is_primary = false;
    bool is_hdr = false;
    bool is_virtual = false;
};

/// Zero-copy GPU frame delivered from DXGI Desktop Duplication.
struct CapturedDesktopFrame {
    wil::com_ptr<ID3D11Texture2D> texture;
    uint32_t width = 0;
    uint32_t height = 0;
    DXGI_FORMAT format = DXGI_FORMAT_B8G8R8A8_UNORM;
    uint64_t pts_us = 0;
    bool is_hdr = false;
    bool has_visual_change = true;
};

/// Extracted hardware cursor update ready for `vx_host_push_cursor`.
struct HardwareCursorUpdate {
    float norm_x = 0.0f;
    float norm_y = 0.0f;
    bool visible = true;
    uint64_t shape_hash = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t hot_x = 0;
    uint32_t hot_y = 0;
    /// Empty when `shape_hash` matches the previously sent cursor shape (deduped).
    std::vector<uint8_t> bgra_pixels;
};

/// Zero-copy DXGI Desktop Duplication (`IDXGIOutput5::DuplicateOutput1`) engine with:
/// - Sub-100ms `DXGI_ERROR_ACCESS_LOST` desktop-rebind recovery
/// - Hardware cursor separation + 64-bit shape deduplication
/// - `VX_MONITOR_ALL_COMBINED` multi-monitor GPU bounding-box composition
/// - Dirty/Move rect Idle VRR detection (`vx_host_notify_frame_dirty`)
/// - FPS game cursor capture/clip detection (`vx_host_set_cursor_captured`)
class DxgiCapture final {
public:
    using FrameCallback = std::function<void(const CapturedDesktopFrame& frame)>;
    using CursorCallback = std::function<void(const HardwareCursorUpdate& cursor)>;
    using DirtyNotifyCallback = std::function<void(bool has_visual_change)>;
    using CursorCaptureCallback = std::function<void(bool captured)>;

    DxgiCapture() = default;
    ~DxgiCapture();

    DxgiCapture(const DxgiCapture&) = delete;
    DxgiCapture& operator=(const DxgiCapture&) = delete;

    /// Enumerates all attached desktop outputs across DXGI adapters enriched with CCD friendly names & VDD flags.
    [[nodiscard]] static std::vector<MonitorInfo> EnumerateMonitors();

    /// Serializes `EnumerateMonitors()` into exact JSON schema accepted by `vx_host_set_monitors_json`.
    [[nodiscard]] static std::string SerializeMonitorsJson(std::span<const MonitorInfo> monitors);

    /// Initializes D3D11 device & `IDXGIOutput5::DuplicateOutput1` on `monitor_index`
    /// (pass `VX_MONITOR_ALL_COMBINED` for unified multi-monitor bounding-box desktop view).
    HRESULT Initialize(uint32_t monitor_index = 0, bool prefer_hdr = false);

    /// Switches capture target to another monitor index (or `VX_MONITOR_ALL_COMBINED`) cleanly.
    HRESULT SwitchMonitor(uint32_t monitor_index, bool prefer_hdr);

    /// Registers optional Idle VRR visual-dirty notification callback (`vx_host_notify_frame_dirty`).
    void SetDirtyNotifyCallback(DirtyNotifyCallback cb);

    /// Registers optional FPS cursor-capture state callback (`vx_host_set_cursor_captured`).
    void SetCursorCaptureCallback(CursorCaptureCallback cb);

    /// Acquires a single GPU desktop frame (`ID3D11Texture2D` stays in VRAM) and optional cursor update.
    /// Returns `DXGI_ERROR_WAIT_TIMEOUT` if desktop is unchanged; automatically recovers from
    /// `DXGI_ERROR_ACCESS_LOST` via `OpenInputDesktop`/`SetThreadDesktop` rebind within <100ms.
    HRESULT AcquireFrame(uint32_t timeout_ms, CapturedDesktopFrame& out_frame,
                         CursorCallback const& cursor_cb = nullptr);

    /// Starts dedicated MMCSS-boosted capture thread pushing GPU textures, cursor updates,
    /// Idle VRR dirty flags, and FPS cursor-capture state.
    HRESULT StartCaptureLoop(uint32_t target_fps, FrameCallback frame_cb, CursorCallback cursor_cb);
    void StopCaptureLoop();

    /// Signals the capture loop to immediately re-emit the last captured desktop texture even when
    /// the desktop is static (so PLI / new client connections receive an instant IDR keyframe).
    void ForceNextFrame() noexcept { force_emit_frame_.store(true, std::memory_order_release); }

    [[nodiscard]] bool IsRunning() const noexcept { return running_.load(std::memory_order_acquire); }
    [[nodiscard]] ID3D11Device* GetDevice() const noexcept { return device_.get(); }
    [[nodiscard]] ID3D11DeviceContext* GetContext() const noexcept { return context_.get(); }
    [[nodiscard]] MonitorInfo GetActiveMonitor() const;
    [[nodiscard]] uint32_t GetRecoveryCount() const noexcept { return recovery_count_.load(std::memory_order_relaxed); }
    [[nodiscard]] bool IsHostCursorCaptured() const noexcept {
        return last_cursor_captured_.load(std::memory_order_relaxed);
    }

    /// Computes a deterministic 64-bit FNV-1a hash over cursor shape geometry & BGRA payload.
    [[nodiscard]] static uint64_t ComputeCursorShapeHash(uint32_t width, uint32_t height, uint32_t hot_x,
                                                         uint32_t hot_y, std::span<const uint8_t> bgra) noexcept;

private:
    struct CombinedOutputSlot {
        MonitorInfo info{};
        wil::com_ptr<IDXGIOutputDuplication> duplication;
        LONG offset_x = 0;
        LONG offset_y = 0;
    };

    HRESULT CreateDeviceAndDuplication(uint32_t monitor_index, bool prefer_hdr);
    HRESULT CreateCombinedDuplications(const std::vector<MonitorInfo>& monitors, bool prefer_hdr);
    HRESULT AcquireCombinedFrame(uint32_t timeout_ms, CapturedDesktopFrame& out_frame, const CursorCallback& cursor_cb);
    HRESULT RecoverAccessLost();
    static bool RebindThreadToInputDesktop() noexcept;
    bool DetectFrameVisualChange(IDXGIOutputDuplication* dupl, const DXGI_OUTDUPL_FRAME_INFO& frame_info);
    void PollHostCursorCaptureState();
    void ExtractAndEmitCursor(IDXGIOutputDuplication* dupl, const DXGI_OUTDUPL_FRAME_INFO& frame_info,
                              LONG origin_offset_x, LONG origin_offset_y, const CursorCallback& cursor_cb);
    bool ConvertPointerShapeToBgra(const DXGI_OUTDUPL_POINTER_SHAPE_INFO& shape_info,
                                   std::span<const uint8_t> raw_shape, std::vector<uint8_t>& out_bgra,
                                   uint32_t& out_width, uint32_t& out_height) const;
    [[nodiscard]] static uint64_t NowMicros() noexcept;

    mutable std::mutex state_mutex_;
    wil::com_ptr<IDXGIFactory6> factory_;
    wil::com_ptr<IDXGIAdapter1> adapter_;
    wil::com_ptr<ID3D11Device> device_;
    wil::com_ptr<ID3D11DeviceContext> context_;
    wil::com_ptr<IDXGIOutputDuplication> duplication_;
    std::vector<CombinedOutputSlot> combined_slots_;
    bool combined_mode_ = false;
    wil::com_ptr<ID3D11Texture2D> gpu_copy_texture_;
    D3D11_TEXTURE2D_DESC gpu_copy_desc_{};

    MonitorInfo active_monitor_{};
    uint32_t target_monitor_index_ = 0;
    bool prefer_hdr_ = false;

    // Cursor tracking & shape dedup state
    std::vector<uint8_t> pointer_shape_scratch_;
    std::vector<uint8_t> dirty_rect_scratch_;
    uint64_t last_cursor_hash_ = 0;
    float last_cursor_x_ = 0.0f;
    float last_cursor_y_ = 0.0f;
    bool last_cursor_visible_ = false;
    uint32_t last_cursor_w_ = 0;
    uint32_t last_cursor_h_ = 0;
    uint32_t last_cursor_hot_x_ = 0;
    uint32_t last_cursor_hot_y_ = 0;

    // Idle VRR & FPS cursor capture callbacks
    std::mutex cb_mutex_;
    DirtyNotifyCallback dirty_cb_;
    CursorCaptureCallback cursor_capture_cb_;
    std::atomic<bool> last_cursor_captured_{false};
    bool cursor_capture_initialized_ = false;

    std::atomic<bool> running_{false};
    std::atomic<bool> force_emit_frame_{true};
    std::atomic<uint32_t> recovery_count_{0};
    std::thread capture_thread_;
};

} // namespace velox::media
