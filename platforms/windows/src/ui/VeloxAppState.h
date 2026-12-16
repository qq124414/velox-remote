#pragma once

#include "pch.h"

#include "bridge/VxCoreBridge.h"
#include "media/D3D11SwapChainRenderer.h"
#include "media/DxgiCapture.h"
#include "media/HostInputInjector.h"
#include "media/VideoDecoder.h"
#include "media/VideoEncoder.h"
#include "media/VirtualDisplayManager.h"
#include "media/WasapiAudioEngine.h"
#include "service/VeloxService.h"

#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_set>
#include <vector>

namespace VeloxRemote
{
    /// UTF-8 <-> UTF-16 conversion helpers using native Win32 APIs.
    inline std::wstring Utf8ToWide(std::string_view utf8)
    {
        if (utf8.empty())
        {
            return {};
        }
        int const required = MultiByteToWideChar(
            CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
        if (required <= 0)
        {
            return {};
        }
        std::wstring result(static_cast<size_t>(required), L'\0');
        MultiByteToWideChar(
            CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), result.data(), required);
        return result;
    }

    inline winrt::hstring Utf8ToHstring(std::string_view utf8)
    {
        return winrt::hstring{ Utf8ToWide(utf8) };
    }

    inline std::string WideToUtf8(std::wstring_view wide)
    {
        if (wide.empty())
        {
            return {};
        }
        int const required = WideCharToMultiByte(
            CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
        if (required <= 0)
        {
            return {};
        }
        std::string result(static_cast<size_t>(required), '\0');
        WideCharToMultiByte(
            CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), result.data(), required, nullptr, nullptr);
        return result;
    }

    inline std::string HstringToUtf8(winrt::hstring const& str)
    {
        return WideToUtf8(std::wstring_view{ str.c_str(), str.size() });
    }

    /// Persistent UI & session preferences mirrored to SettingsPage and FloatingHudControl.
    struct UiPreferences
    {
        std::string theme = "system";    // "system" (default) | "light" | "dark"
        std::string language = "system"; // "system" (default) | "zh" | "en"
        bool auto_hide_pin = false;
        bool pin_mini_hud_default = false;
        float hud_idle_opacity = 0.55f;
        std::string preferred_codec = "auto"; // "auto" | "hevc" | "av1" | "h264"
        std::string default_preset = "native";
        uint32_t max_bitrate_mbps = 120;
        bool auto_match_resolution = true;
        bool auto_swap_cmd_ctrl = true;
        bool auto_mouse_lock = true;
        bool default_yuv444 = false;
        bool default_hdr = false;
        std::string relay_addr;
        bool prefer_ipv6 = true;
        bool enable_mdns = true;
        uint16_t host_port = 47989;
        std::string receive_dir;

        // Touch / trackpad physics forwarded to vx_client_set_touch_config
        float touch_sensitivity = 1.0f;
        float touch_scroll_speed = 1.0f;
        float touch_inertia_decay = 0.92f;
        bool touch_natural_scroll = true;
        bool touch_tap_to_click = true;
    };

    /// Recorded upload/download entry displayed in legacy/single-file history fallback.
    struct TransferRecord
    {
        std::string filename;
        std::string path;
        uint64_t bytes = 0;
        bool is_upload = true;
        bool completed = false;
        bool blake3_verified = false;
        float mbps = 0.0f;
        std::string status_text;
    };

    /// Aggregated Windows hardware, driver, and Session 0 service diagnostics.
    struct SystemDiagnosticsReport
    {
        velox::media::EncoderDiagnostics encoder{};
        velox::media::ViGEmDiagnostics vigem{};
        velox::media::VirtualDisplayDiagnostics vdd{};
        velox::service::ServiceDiagnostics service{};
        velox::media::AudioDiagnostics audio{};
    };

    /// Central thread-safe coordinator bridging WinUI 3 pages to `VeloxMediaCore` & `VxCoreBridge`.
    class VeloxAppState final
    {
    public:
        static VeloxAppState& Instance();

        VeloxAppState(VeloxAppState const&) = delete;
        VeloxAppState& operator=(VeloxAppState const&) = delete;

        /// Initializes the Rust engine bridge and starts host listening if configured.
        bool Initialize(winrt::Microsoft::UI::Dispatching::DispatcherQueue const& uiDispatcher);

        /// Tears down streaming, host capture, audio, and FFI engine cleanly on app exit.
        void Shutdown();

        /// Direct access to the RAII Rust FFI bridge.
        [[nodiscard]] velox::bridge::VxCoreBridge* Bridge() const noexcept { return bridge_.get(); }

        /// Direct access to the primary Flip-Model D3D11 renderer for StreamPage binding.
        [[nodiscard]] velox::media::D3D11SwapChainRenderer& Renderer() noexcept { return renderer_; }

        /// Direct access to the secondary Flip-Model D3D11 renderer for SecondaryMonitorWindow.
        [[nodiscard]] velox::media::D3D11SwapChainRenderer& SecondaryRenderer() noexcept { return secondary_renderer_; }

        // --- Window & UI Callbacks ---
        void SetMainWindowHandle(HWND hwnd) noexcept { main_hwnd_ = hwnd; }
        [[nodiscard]] HWND MainWindowHandle() const noexcept { return main_hwnd_; }

        void SetToastCallback(std::function<void(winrt::hstring const&, bool isError)> cb);
        void SetStreamLifecycleCallbacks(
            std::function<void(winrt::hstring const& peerName)> onEnterStream,
            std::function<void()> onExitStream);
        void SetThemeApplyCallback(std::function<void(std::string const& themeKey)> cb);
        void SetLanguageApplyCallback(std::function<void(std::string const& langKey)> cb);
        void SetNavigateCallback(std::function<void(std::string const& tabTag)> cb);
        void SetMiniHudPinCallback(std::function<void(bool pinned)> cb);
        void SetFullscreenToggleCallback(std::function<void()> cb);
        void SetCompactOverlayToggleCallback(std::function<void()> cb);
        void SetRelativeMouseCallback(std::function<void(bool enabled)> cb);

        void ShowToast(winrt::hstring const& message, bool isError = false);
        void RequestNavigateTab(std::string const& tabTag);
        void RequestApplyTheme(std::string const& themeKey);
        void RequestApplyLanguage(std::string const& langKey);
        void RequestSetMiniHudPinned(bool pinned);
        void RequestToggleFullscreen();
        void RequestToggleCompactOverlay();
        void RequestSetRelativeMouse(bool enabled);

        // --- Host & Client Session Control ---
        bool StartHost(uint16_t port = 47989);
        void StopHost();
        [[nodiscard]] bool IsHostRunning() const noexcept { return host_running_.load(std::memory_order_acquire); }

        /// Starts a client QUIC session asynchronously (invokes onEnterStream upon success).
        void ConnectToPeerAsync(std::string peerTarget, std::string verifyPin, std::string displayName);

        /// Starts local single-machine loopback pipeline (DXGI -> NVENC/MF -> QUIC -> D3D11VA -> SwapChain).
        void StartLoopbackAsync(uint32_t width = 1920, uint32_t height = 1080, uint32_t hz = 60);

        /// Disconnects active client/loopback session cleanly off callback threads.
        void DisconnectSession();

        /// Attaches D3D11SwapChainRenderer & VideoDecoder to StreamPage's SwapChainPanel.
        HRESULT AttachStreamSwapChainPanel(
            winrt::Microsoft::UI::Xaml::Controls::SwapChainPanel const& panel,
            uint32_t width,
            uint32_t height,
            float dpiScale);

        /// Detaches active swapchain & flushes VideoDecoder when leaving StreamPage.
        void DetachStreamRenderer();

        /// Opens or focuses a dedicated secondary-monitor pop-out window (`SecondaryMonitorWindow`).
        void OpenSecondaryMonitorWindow(uint32_t monitorIdx, std::string const& monitorTitle);
        void CloseSecondaryMonitorWindow();
        HRESULT AttachSecondarySwapChainPanel(
            winrt::Microsoft::UI::Xaml::Controls::SwapChainPanel const& panel,
            uint32_t width,
            uint32_t height,
            float dpiScale);
        void DetachSecondarySwapChainPanel();

        /// Applies display preset / 4:4:4 / HDR / virtual display / privacy blank via vx_client_configure_display.
        int32_t ConfigureDisplay(
            uint32_t monitorIdx,
            uint32_t width,
            uint32_t height,
            uint32_t refreshHz,
            bool virtualDisplay,
            bool privacyBlank,
            bool yuv444,
            bool hdr);

        /// Applies host speaker mute & client mic passthrough via vx_client_configure_audio.
        int32_t ConfigureAudio(bool muteHostSpeakers, bool enableMicPassthrough);

        /// Phase B client input, capture, recording, WOL & power actions.
        void SetKeymapAutoSwap(bool enabled);
        void SetAutoMouseLock(bool enabled);
        bool SaveScreenshotToPictures();
        bool ToggleRecordingMp4();
        [[nodiscard]] bool IsRecordingMp4() const noexcept { return renderer_.IsRecording(); }
        int32_t SendWakeOnLan(std::string const& macAddress, std::string const& viaRelayPeerId = {});
        int32_t SendPowerAction(uint32_t powerAction);

        /// Sends a file via BLAKE3-verified QUIC stream and appends to queue history.
        int32_t SendFile(std::string const& filePath);

        /// Updates receive directory in Rust core and preferences.
        int32_t SetReceiveDirectory(std::string const& dirPath);

        /// Synchronizes local Windows clipboard (image, files, or text) to remote peer.
        void PushLocalClipboardToRemote();

        /// Polls events from Rust core (call periodically from UI DispatcherQueueTimer).
        void PumpCoreEvents();

        /// Runs hardware/driver/SCM diagnostics without crashing when optional drivers are absent.
        [[nodiscard]] SystemDiagnosticsReport QuerySystemDiagnostics() const;

        // --- State & Preferences Accessors ---
        [[nodiscard]] UiPreferences Preferences() const;
        void UpdatePreferences(UiPreferences const& prefs);

        [[nodiscard]] std::string LocalComputerName() const;
        [[nodiscard]] std::string ActivePeerName() const;
        [[nodiscard]] bool IsClientConnected() const noexcept { return client_connected_.load(std::memory_order_acquire); }
        [[nodiscard]] bool IsConnecting() const noexcept { return connecting_.load(std::memory_order_acquire); }
        [[nodiscard]] bool IsMiniHudPinned() const noexcept { return mini_hud_pinned_.load(std::memory_order_acquire); }

        /// Local hidden/removed device filter used by LobbyPage "移除设备" action.
        void HideRemovedDevice(std::string const& deviceId);
        [[nodiscard]] bool IsDeviceHidden(std::string const& deviceId) const;

        [[nodiscard]] std::vector<TransferRecord> GetTransferHistory() const;
        void ClearCompletedTransfers();

    private:
        VeloxAppState() = default;
        ~VeloxAppState();

        velox::bridge::HostCallbacks BuildHostCallbacks();
        velox::bridge::ClientCallbacks BuildClientCallbacks();

        bool StartHostMediaPipelines(uint32_t width, uint32_t height, uint32_t fps, bool yuv444, bool hdr);
        void StopHostMediaPipelines();
        void StartClientMediaPipelines();
        void StopClientMediaPipelines();
        void PushClientCapabilitiesAndPolicies();
        void PublishHostMonitorsLocked(uint32_t activeMonitorIdx);

        void ApplyRemoteClipboardOnUiThread(std::string utf8Text);
        void ApplyRemoteClipboardImageAsync(std::vector<uint8_t> bytes, uint32_t width, uint32_t height, uint32_t format);
        void ApplyRemoteClipboardFilesAsync(std::string pathsJson);
        void TriggerXInputRumble(uint8_t gamepadId, float lowFreq, float highFreq, uint32_t durationMs);

        static std::string DetectDefaultDataDir();
        static std::string DetectDefaultReceiveDir();
        static std::filesystem::path DetectKnownMediaDir(REFKNOWNFOLDERID folderId);
        static std::wstring FormatTimestampFilename(wchar_t const* prefix, wchar_t const* ext);
        static std::string DetectComputerName();
        static velox::media::VideoCodec CodecFromPreference(std::string_view pref) noexcept;
        static velox::media::VideoCodec CodecFromVxFlags(uint32_t flags) noexcept;

        mutable std::mutex state_mutex_;
        mutable std::mutex host_media_mutex_;
        mutable std::mutex secondary_media_mutex_;

        winrt::Microsoft::UI::Dispatching::DispatcherQueue ui_dispatcher_{ nullptr };
        HWND main_hwnd_ = nullptr;

        std::unique_ptr<velox::bridge::VxCoreBridge> bridge_;

        // Client primary media pipeline
        velox::media::D3D11SwapChainRenderer renderer_;
        velox::media::VideoDecoder decoder_;
        velox::media::WasapiAudioEngine client_audio_;

        // Client secondary-monitor pop-out media pipeline (separate ID3D11Device, zero cross-device hazard)
        winrt::Microsoft::UI::Xaml::Window secondary_window_{ nullptr };
        velox::media::D3D11SwapChainRenderer secondary_renderer_;
        velox::media::VideoDecoder secondary_decoder_;
        std::atomic<bool> secondary_renderer_active_{ false };

        // Host media pipeline
        velox::media::DxgiCapture host_capture_;
        velox::media::VideoEncoder host_encoder_;
        velox::media::WasapiAudioEngine host_audio_;
        velox::media::HostInputInjector host_input_;
        velox::media::VirtualDisplayManager host_vdd_;

        UiPreferences prefs_{};
        std::string computer_name_;
        std::string active_peer_name_;
        std::vector<TransferRecord> transfer_history_;
        std::unordered_set<std::string> hidden_device_ids_;

        std::atomic<bool> initialized_{ false };
        std::atomic<bool> shutting_down_{ false };
        std::atomic<uint32_t> active_bg_tasks_{ 0 };
        std::atomic<bool> host_running_{ false };
        std::atomic<bool> host_keep_awake_active_{ false };
        std::atomic<bool> client_connected_{ false };
        std::atomic<bool> connecting_{ false };
        std::atomic<bool> loopback_active_{ false };
        std::atomic<bool> mini_hud_pinned_{ false };
        std::atomic<bool> av1_hw_supported_{ false };
        std::atomic<uint32_t> last_video_width_{ 1920 };
        std::atomic<uint32_t> last_video_height_{ 1080 };
        std::atomic<uint32_t> last_video_flags_{ VX_CODEC_HEVC };

        // UI notification hooks
        std::function<void(winrt::hstring const&, bool)> toast_cb_;
        std::function<void(winrt::hstring const&)> enter_stream_cb_;
        std::function<void()> exit_stream_cb_;
        std::function<void(std::string const&)> theme_cb_;
        std::function<void(std::string const&)> language_cb_;
        std::function<void(std::string const&)> navigate_cb_;
        std::function<void(bool)> mini_hud_pin_cb_;
        std::function<void()> fullscreen_cb_;
        std::function<void()> compact_overlay_cb_;
        std::function<void(bool)> relative_mouse_cb_;
    };
}
