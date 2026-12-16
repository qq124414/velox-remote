#pragma once

#include "MainWindow.g.h"

namespace winrt::VeloxRemote::implementation
{
    struct MainWindow : MainWindowT<MainWindow>
    {
        MainWindow();
        ~MainWindow();

        void NavigateToTab(winrt::hstring const& tag);
        void EnterStreamSession(winrt::hstring const& peerDisplayName);
        void ExitStreamSession();
        void ApplyThemePreference(winrt::hstring const& themeKey);

        void OnNavSelectionChanged(
            Microsoft::UI::Xaml::Controls::NavigationView const& sender,
            Microsoft::UI::Xaml::Controls::NavigationViewSelectionChangedEventArgs const& args);

    private:
        void ConfigureWindowChrome();
        void BindAppStateCallbacks();
        void StartEventPumpTimer();
        void ApplyLocalizedChrome();
        void UpdateSidebarHostBadge();
        void SyncTitleBarCaptionColors();
        void ShowToastBanner(winrt::hstring const& message, bool isError);
        void ToggleFullscreen();
        void ToggleCompactOverlay();
        void ApplyBackdropForMode(bool compactOverlay);

        HWND hwnd_ = nullptr;
        wil::unique_hicon window_icon_big_;
        wil::unique_hicon window_icon_small_;
        winrt::Microsoft::UI::Windowing::AppWindow app_window_{ nullptr };
        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer event_timer_{ nullptr };
        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer toast_timer_{ nullptr };
        std::string current_tab_tag_ = "remote";
        bool is_streaming_ = false;
        bool is_fullscreen_ = false;
        bool is_compact_overlay_ = false;
    };
}

namespace winrt::VeloxRemote::factory_implementation
{
    struct MainWindow : MainWindowT<MainWindow, implementation::MainWindow>
    {
    };
}
