#pragma once

#include "App.xaml.g.h"

namespace winrt::VeloxRemote::implementation
{
    struct App : AppT<App>
    {
        App();
        ~App();

        void OnLaunched(Microsoft::UI::Xaml::LaunchActivatedEventArgs const& args);

    private:
        void InitializeSystemTray();
        void DestroySystemTray() noexcept;
        void ShowTrayContextMenu();
        static LRESULT CALLBACK TrayWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);

        static constexpr UINT kTrayCallbackMsg = WM_APP + 0x101;
        static constexpr UINT kTrayIconId = 1;
        static constexpr UINT kCmdOpenWindow = 1001;
        static constexpr UINT kCmdToggleHost = 1002;
        static constexpr UINT kCmdOpenSettings = 1003;
        static constexpr UINT kCmdExitApp = 1004;

        winrt::VeloxRemote::MainWindow window_{ nullptr };
        HWND tray_hwnd_ = nullptr;
        wil::unique_hicon tray_icon_;
        NOTIFYICONDATAW tray_icon_data_{};
        bool tray_added_ = false;
    };
}
