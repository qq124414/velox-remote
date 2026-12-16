#pragma once

#if __has_include("vx_core.h")
#include "vx_core.h"
#else
#include "../../../../include/vx_core.h"
#endif

#include <windows.h>
#include <wil/resource.h>

#include <array>
#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace velox::media {

/// Diagnostic status of the optional WHQL-signed ViGEmBus virtual gamepad driver.
struct ViGEmDiagnostics {
    bool dll_loaded = false;
    bool driver_connected = false;
    uint32_t active_controllers = 0;
    std::string status_message;
};

/// Native Windows host input injector combining:
/// - Win32 `SendInput` (absolute/relative mouse, scancode keyboard, combo keys, `KEYEVENTF_UNICODE` UTF-16 text)
///   tagged with `kVeloxInjectedExtraInfo` (`0x56454C58`)
/// - Privacy local physical input lock (`BlockInput` + `WH_KEYBOARD_LL` / `WH_MOUSE_LL` blocking local physical
///   input while passing Velox-injected events & keeping `Ctrl+Alt+Del` OS failsafe)
/// - Windows Ink stylus injection (`CreateSyntheticPointerDevice(PT_PEN)` + `InjectSyntheticPointerInput`)
/// - Dynamic `ViGEmClient.dll` Xbox 360 virtual controller emulation with rumble callback -> `vx_host_send_rumble`
/// - Host power actions (`LockWorkStation`, `SetSuspendState`, `ExitWindowsEx`) & rich Windows clipboard helpers
class HostInputInjector final {
public:
    using RumbleCallback =
        std::function<void(uint8_t gamepad_id, float low_freq, float high_freq, uint32_t duration_ms)>;

    static constexpr size_t kMaxGamepads = 4;
    /// Magic extra-info tag (`"VELX"`) distinguishing Velox-injected input from local physical devices.
    static constexpr ULONG_PTR kVeloxInjectedExtraInfo = 0x56454C58ull;

    HostInputInjector() = default;
    ~HostInputInjector();

    HostInputInjector(const HostInputInjector&) = delete;
    HostInputInjector& operator=(const HostInputInjector&) = delete;

    /// Initializes input injection and attempts optional connection to `ViGEmBus`.
    /// Never fails if ViGEmBus is absent; gamepad diagnostics will reflect unavailable driver.
    HRESULT Initialize(RumbleCallback on_rumble = nullptr);

    /// Sets the target monitor bounding rectangle in Windows virtual-desktop coordinates
    /// so `VX_INPUT_POINTER_ABS` and `VX_INPUT_PEN` normalized `[0,1]` coordinates map accurately.
    void SetTargetMonitorRect(RECT monitor_rect) noexcept;

    /// Dispatches any `VxInputEvent` received from `VxHostCallbacks::on_inject_input`
    /// (pointer, mouse button/wheel, keyboard, gamepad, pen).
    void InjectEvent(const VxInputEvent& event);

    /// Injects full UTF-8 text (CJK, symbols, emoji surrogate pairs) via `SendInput` `KEYEVENTF_UNICODE`.
    void InjectUnicodeText(std::string_view utf8_text);

    /// Convenience helper for host-side combo hotkeys (e.g. Ctrl+Alt+Del -> SendSAS, Win+D, Alt+Tab).
    void InjectComboKeys(std::span<const uint32_t> vk_codes, uint32_t vx_modifiers);

    /// Blocks or unblocks local physical keyboard & mouse input during Privacy Blank mode
    /// using `BlockInput` + `WH_KEYBOARD_LL`/`WH_MOUSE_LL` while passing `0x56454C58` remote input.
    HRESULT SetLocalInputBlocked(bool blocked);
    [[nodiscard]] bool IsLocalInputBlocked() const noexcept {
        return local_input_blocked_.load(std::memory_order_acquire);
    }

    /// Executes a remote host power action (`VX_POWER_LOCK`, `VX_POWER_SLEEP`, `VX_POWER_REBOOT`, `VX_POWER_SHUTDOWN`).
    static HRESULT ExecutePowerAction(uint32_t power_action);

    /// Rich Windows clipboard writers (UTF-8 text, PNG/RGBA8 -> `CF_DIB` + `"PNG"`, JSON path list -> `CF_HDROP`).
    static bool SetClipboardUtf8Text(std::string_view utf8_text);
    static bool SetClipboardImage(std::span<const uint8_t> data, uint32_t width, uint32_t height, uint32_t format);
    static bool SetClipboardFilePaths(std::string_view paths_json);

    /// Releases local input hooks, synthetic pen device, virtual Xbox 360 controllers, and disconnects `ViGEmBus`.
    void Shutdown();

    /// Queries live `ViGEmBus` driver status for `SettingsPage` diagnostics.
    [[nodiscard]] ViGEmDiagnostics GetViGEmDiagnostics() const;

    /// Static probe usable by UI settings even before starting a host session.
    [[nodiscard]] static ViGEmDiagnostics ProbeViGEmDiagnostics();

private:
    struct ViGEmApi;
    struct PenApi;
    struct GamepadSlot {
        void* target = nullptr;
        uint8_t pad_id = 0;
        HostInputInjector* owner = nullptr;
        bool connected = false;
    };

    void InjectPointerAbsolute(float norm_x, float norm_y);
    void InjectPointerButtonAt(float norm_x, float norm_y, uint32_t button_mask, bool pressed);
    void InjectPointerRelative(float dx, float dy);
    void InjectMouseButton(uint32_t button_mask, bool pressed);
    void InjectMouseWheel(float wheel_x, float wheel_y);
    void InjectKeyboard(uint32_t key_code, uint32_t modifiers, bool pressed);
    void InjectGamepad(const VxInputEvent& event);
    void InjectPen(const VxInputEvent& event);
    void TrySendSecureAttentionSequence();

    bool LoadViGEmApi();
    bool EnsureGamepadSlot(uint8_t pad_id);
    bool EnsureSyntheticPen();
    void ReleaseSyntheticPen() noexcept;
    static void CALLBACK OnX360Notification(void* client, void* target, uint8_t large_motor, uint8_t small_motor,
                                            uint8_t led_number, void* user_data);

    void InputLockHookThreadMain();
    static LRESULT CALLBACK LowLevelKeyboardProc(int code, WPARAM wp, LPARAM lp);
    static LRESULT CALLBACK LowLevelMouseProc(int code, WPARAM wp, LPARAM lp);

    mutable std::mutex mutex_;
    RumbleCallback rumble_cb_;
    RECT target_monitor_rect_{0, 0, 1920, 1080};
    bool has_custom_monitor_rect_ = false;
    float rel_accum_x_ = 0.0f;
    float rel_accum_y_ = 0.0f;

    std::unique_ptr<ViGEmApi> vigem_;
    void* vigem_client_ = nullptr;
    std::array<GamepadSlot, kMaxGamepads> gamepads_{};
    bool vigem_dll_loaded_ = false;
    bool vigem_connected_ = false;
    std::string vigem_status_ = "Not initialized";

    // Windows Ink synthetic pointer pen state
    std::unique_ptr<PenApi> pen_api_;
    HANDLE synthetic_pen_device_ = nullptr;
    bool pen_in_contact_ = false;

    // Privacy local physical input lock hook state
    std::atomic<bool> local_input_blocked_{false};
    std::thread hook_thread_;
    DWORD hook_thread_id_ = 0;
    wil::unique_event hook_ready_event_;
    static std::atomic<bool> g_block_local_physical_input_;
};

} // namespace velox::media
