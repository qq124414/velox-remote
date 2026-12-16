#pragma once

#include "FloatingHudControl.g.h"

namespace winrt::VeloxRemote::implementation
{
    struct FloatingHudControl : FloatingHudControlT<FloatingHudControl>
    {
        FloatingHudControl();
        ~FloatingHudControl();

        void SetPeerInfo(winrt::hstring const& peerName, uint32_t connectionState);
        void SetExpanded(bool expanded);
        bool IsExpanded() const noexcept { return expanded_; }

        void OnHudOverlaySizeChanged(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::SizeChangedEventArgs const& args);
        void OnDismissScrimPressed(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);

        // Magnetic Floating Pill drag & idle-fade handlers
        void OnPillPointerEntered(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnPillPointerExited(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnPillPointerPressed(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnPillPointerMoved(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnPillPointerReleased(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnPillPointerCaptureLost(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);

        // Header actions
        void OnPinMiniHudClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPipClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnFullscreenClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnCollapseDrawerClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);

        // Section 1: 画面 (Display)
        void OnPresetNativeClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPreset4k120Clicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPreset2k170Clicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPreset1080p60Clicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPopOutMonitorClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnDisplayFeatureToggled(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);

        // Section 2: 操控 (Input)
        void OnSwapCmdCtrlToggled(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnAutoMouseLockToggled(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnRelativeMouseToggled(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);

        // Section 3: 工具 (Tools)
        void OnScreenshotClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnRecordToggled(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnVoiceModeCycled(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPowerLockClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnPowerSleepClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        winrt::fire_and_forget OnPowerRebootClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        winrt::fire_and_forget OnPowerShutdownClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);

        // Utilities & Combo Hotkeys
        void OnSyncClipboardClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        winrt::fire_and_forget OnSendFileClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnRequestIdrClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnComboCtrlAltDelClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnComboWinDClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnComboAltTabClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnComboEscClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);
        void OnDisconnectClicked(Windows::Foundation::IInspectable const&, Microsoft::UI::Xaml::RoutedEventArgs const&);

    private:
        enum class VoiceMode : uint8_t
        {
            ListenOnly = 0,
            VoiceTalk = 1,
            Muted = 2,
        };

        struct RemoteMonitorEntry
        {
            uint32_t index = 0;
            std::string name;
            uint32_t width = 0;
            uint32_t height = 0;
            uint32_t hz = 0;
            bool is_primary = false;
            bool is_virtual = false;
        };

        void ApplyLocalizedStrings();
        void UpdatePresetSegmentVisuals(std::string_view activePreset);
        void UpdateVoiceModeLabel();
        void UpdateTelemetryFromCore();
        void UpdateRouteBadge(uint32_t connectionState);
        void PollAndRebuildMonitors(uint32_t monitorCount, uint32_t activeMonitor);
        void RebuildMonitorButtons(std::vector<RemoteMonitorEntry> const& monitors, uint32_t activeMonitor);
        void ApplyDisplayPreset(uint32_t width, uint32_t height, uint32_t hz);
        void UpdateToggleHighlights();
        void SnapPillToNearestEdge(winrt::Windows::Foundation::Numerics::float3 releaseVelocity);
        void ResetIdleFadeTimer();
        winrt::Windows::Foundation::IAsyncAction ConfirmAndSendPowerActionAsync(
            uint32_t powerAction, winrt::hstring title, winrt::hstring body);

        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer telemetry_timer_{ nullptr };
        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer idle_fade_timer_{ nullptr };

        bool expanded_ = false;
        bool dragging_ = false;
        bool drag_moved_ = false;
        bool pill_hovered_ = false;
        bool pill_positioned_ = false;

        winrt::Windows::Foundation::Numerics::float3 pill_pos_{ 20.0f, 16.0f, 0.0f };
        winrt::Windows::Foundation::Point drag_start_root_{};
        winrt::Windows::Foundation::Numerics::float3 drag_start_pill_{};
        winrt::Windows::Foundation::Point last_pointer_root_{};
        std::chrono::steady_clock::time_point last_pointer_time_{};
        winrt::Windows::Foundation::Numerics::float3 pointer_velocity_{ 0.0f, 0.0f, 0.0f };

        uint32_t active_monitor_ = 0;
        uint32_t last_monitor_count_ = 0;
        std::string last_monitors_json_;
        std::vector<RemoteMonitorEntry> cached_monitors_;
        uint32_t target_width_ = 0;
        uint32_t target_height_ = 0;
        uint32_t target_hz_ = 0;
        std::string active_preset_ = "native";
        VoiceMode voice_mode_ = VoiceMode::ListenOnly;
        bool recording_active_ = false;
    };
}

namespace winrt::VeloxRemote::factory_implementation
{
    struct FloatingHudControl : FloatingHudControlT<FloatingHudControl, implementation::FloatingHudControl>
    {
    };
}
