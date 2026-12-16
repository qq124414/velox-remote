#pragma once

#include <windows.h>
#include <wil/resource.h>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace velox::media {

/// Diagnostic status of open-source Virtual-Display-Driver / SudoVDA & Privacy Blank.
struct VirtualDisplayDiagnostics {
    bool driver_installed = false;
    bool virtual_display_active = false;
    bool privacy_blank_active = false;
    uint32_t active_width = 0;
    uint32_t active_height = 0;
    uint32_t active_hz = 0;
    std::optional<uint32_t> virtual_monitor_index;
    std::string driver_name;
    std::string status_message;
};

/// Manages dynamic virtual displays (4K@120Hz / 2K@170Hz / HDR10) via WHQL-signed open-source
/// `Virtual-Display-Driver` (`MttVDD`) / `SudoVDA` (`IddCx`) + Win32 CCD (`QueryDisplayConfig` /
/// `SetDisplayConfig`), resolves the exact DXGI monitor index of the newly attached VDD output,
/// and manages `WDA_EXCLUDEFROMCAPTURE` physical monitor privacy blackout windows.
class VirtualDisplayManager final {
public:
    VirtualDisplayManager() = default;
    ~VirtualDisplayManager();

    VirtualDisplayManager(const VirtualDisplayManager&) = delete;
    VirtualDisplayManager& operator=(const VirtualDisplayManager&) = delete;

    /// Probes installed IddCx Virtual Display Drivers (`SudoVDA` / `Virtual-Display-Driver`).
    [[nodiscard]] static VirtualDisplayDiagnostics ProbeDiagnostics();

    /// Re-enumerates DXGI outputs and returns the exact DXGI monitor index matching the active
    /// virtual display adapter (`SudoVDA`/`MttVDD`/`IddSampleDriver`), or `std::nullopt` if absent.
    [[nodiscard]] static std::optional<uint32_t> FindVirtualDisplayMonitorIndex();

    /// Configures virtual display resolution, refresh rate, HDR10 state, and optional
    /// physical-monitor disconnection / privacy blackout (wired to `on_configure_display`).
    /// After attaching VDD, automatically resolves `GetActiveVirtualMonitorIndex()`.
    HRESULT ApplyDisplayConfig(uint32_t width, uint32_t height, uint32_t refresh_hz, bool enable_virtual_display,
                               bool enable_privacy_blank, bool enable_hdr);

    /// Returns the exact DXGI monitor index of the active virtual display resolved by the last
    /// `ApplyDisplayConfig(..., enable_virtual_display=true, ...)` call (or `std::nullopt`).
    [[nodiscard]] std::optional<uint32_t> GetActiveVirtualMonitorIndex() const noexcept;

    /// Enables or disables `WDA_EXCLUDEFROMCAPTURE` pure-black privacy overlay windows on all physical monitors.
    HRESULT SetPrivacyBlankEnabled(bool enable);

    /// Restores the original physical monitor CCD topology and destroys any privacy windows.
    HRESULT RestoreOriginalTopology();

    /// Queries live runtime state + driver diagnostics.
    [[nodiscard]] VirtualDisplayDiagnostics GetDiagnostics() const;

    /// Shared helper classifying whether a display friendly name / device path belongs to a virtual display driver.
    [[nodiscard]] static bool IsVirtualDisplayDeviceName(const std::wstring& friendly_name,
                                                         const std::wstring& device_path);

private:
    struct SavedTopology {
        std::vector<DISPLAYCONFIG_PATH_INFO> paths;
        std::vector<DISPLAYCONFIG_MODE_INFO> modes;
        bool valid = false;
    };

    bool SaveOriginalTopologyIfNeeded();
    bool SendVddControlCommand(bool attach, uint32_t width, uint32_t height, uint32_t refresh_hz, bool hdr);
    HRESULT ConfigureCcdMode(uint32_t width, uint32_t height, uint32_t refresh_hz, bool isolate_virtual_only,
                             bool enable_hdr, std::wstring& out_vdd_gdi_device_name);
    static bool SetAdvancedColorState(LUID adapter_id, UINT32 target_id, bool enable_hdr);

    void PrivacyWindowThreadMain();
    static LRESULT CALLBACK PrivacyWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);

    mutable std::mutex mutex_;
    SavedTopology saved_topology_{};
    bool virtual_display_active_ = false;
    uint32_t active_width_ = 0;
    uint32_t active_height_ = 0;
    uint32_t active_hz_ = 0;
    std::optional<uint32_t> active_virtual_monitor_index_;
    std::string detected_driver_name_;
    std::string status_message_ = "Idle";

    // Privacy blackout thread + window handles
    std::atomic<bool> privacy_active_{false};
    std::thread privacy_thread_;
    DWORD privacy_thread_id_ = 0;
    wil::unique_event privacy_ready_event_;
};

} // namespace velox::media
