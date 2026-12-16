#include "pch.h"
#include "resource.h"
#include "App.xaml.h"
#include "MainWindow.xaml.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"

#include "service/VeloxService.h"

#if !defined(VELOX_WINAPPSDK_SELF_CONTAINED)
#include <appmodel.h>
#endif
#include <shellapi.h>

using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;

namespace
{
#if !defined(VELOX_WINAPPSDK_SELF_CONTAINED)
    bool IsPackagedProcess() noexcept
    {
        UINT32 length = 0;
        LONG const rc = GetCurrentPackageFullName(&length, nullptr);
        return rc != APPMODEL_ERROR_NO_PACKAGE;
    }
#endif

    bool IsServiceCommandLine(int argc, wchar_t* argv[]) noexcept
    {
        for (int i = 1; i < argc; ++i)
        {
            std::wstring_view arg(argv[i]);
            if (arg == L"--service" || arg == L"--install" || arg == L"--uninstall" ||
                arg == L"--worker" || arg == L"--status")
            {
                return true;
            }
        }
        return false;
    }
}

/// Primary unpackaged Windows App SDK (WinUI 3) entry point.
/// Dispatches Session 0 service flags directly to `VeloxService::RunCommandLine`.
/// Self-contained builds ship the Windows App Runtime side-by-side (UndockedRegFreeWinRT)
/// and skip `MddBootstrapInitialize2` so newer/older system runtimes never block launch.
int WINAPI wWinMain(HINSTANCE /*hInstance*/, HINSTANCE /*hPrevInstance*/, PWSTR /*pCmdLine*/, int /*nCmdShow*/)
{
    int argc = 0;
    wil::unique_hlocal_ptr<LPWSTR[]> argv(CommandLineToArgvW(GetCommandLineW(), &argc));
    if (argv && IsServiceCommandLine(argc, argv.get()))
    {
        return velox::service::VeloxService::RunCommandLine(argc, argv.get());
    }

    // Enforce single interactive UI instance so two copies never fight over UDP 47989 / identity.
    wil::unique_mutex singleInstanceMutex(CreateMutexW(nullptr, FALSE, L"Local\\VeloxRemoteUI_SingleInstance"));
    if (singleInstanceMutex && GetLastError() == ERROR_ALREADY_EXISTS)
    {
        if (HWND existing = FindWindowW(nullptr, L"Velox Remote"))
        {
            ShowWindow(existing, SW_RESTORE);
            SetForegroundWindow(existing);
        }
        return 0;
    }

    winrt::init_apartment(winrt::apartment_type::single_threaded);

#if !defined(VELOX_WINAPPSDK_SELF_CONTAINED)
    bool bootstrapInitialized = false;
    if (!IsPackagedProcess())
    {
        PACKAGE_VERSION minVersion{};
        minVersion.Major = WINDOWSAPPSDK_RELEASE_MAJOR;
        minVersion.Minor = WINDOWSAPPSDK_RELEASE_MINOR;
        minVersion.Build = 0;
        minVersion.Revision = 0;

        HRESULT const hr = MddBootstrapInitialize2(
            WINDOWSAPPSDK_RELEASE_MAJORMINOR,
            WINDOWSAPPSDK_RELEASE_VERSION_SHORTTAG_W,
            minVersion,
            MddBootstrapInitializeOptions_OnNoMatch_ShowUI);
        if (FAILED(hr))
        {
            MessageBoxW(
                nullptr,
                L"Velox Remote requires Windows App Runtime 1.6.\n"
                L"Please install the Microsoft Windows App SDK 1.6 Redistributable and relaunch.",
                L"Velox Remote — Windows App Runtime Missing",
                MB_OK | MB_ICONERROR);
            return static_cast<int>(hr);
        }
        bootstrapInitialized = true;
    }
#endif

    auto cleanupBootstrap = wil::scope_exit([&]() {
        ::VeloxRemote::VeloxAppState::Instance().Shutdown();
#if !defined(VELOX_WINAPPSDK_SELF_CONTAINED)
        if (bootstrapInitialized)
        {
            MddBootstrapShutdown();
        }
#endif
    });

    Application::Start([](auto&&) {
        winrt::make<winrt::VeloxRemote::implementation::App>();
    });

    return 0;
}

namespace winrt::VeloxRemote::implementation
{
    App::App()
    {
        InitializeComponent();

        UnhandledException([](IInspectable const&, UnhandledExceptionEventArgs const& e) {
            e.Handled(true);
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(
                L"Recovered from UI error: " + e.Message(), true);
        });
    }

    App::~App()
    {
        DestroySystemTray();
    }

    void App::OnLaunched(LaunchActivatedEventArgs const&)
    {
        auto dispatcher = winrt::Microsoft::UI::Dispatching::DispatcherQueue::GetForCurrentThread();
        ::VeloxRemote::VeloxAppState::Instance().Initialize(dispatcher);

        window_ = winrt::make<MainWindow>();
        window_.Activate();

        InitializeSystemTray();
    }

    void App::InitializeSystemTray()
    {
        static constexpr wchar_t kTrayClassName[] = L"VeloxRemoteTrayHostWnd";

        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = &App::TrayWndProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.lpszClassName = kTrayClassName;
        RegisterClassExW(&wc);

        tray_hwnd_ = CreateWindowExW(
            0,
            kTrayClassName,
            L"VeloxRemoteTray",
            0,
            0, 0, 0, 0,
            HWND_MESSAGE,
            nullptr,
            GetModuleHandleW(nullptr),
            this);
        if (!tray_hwnd_)
        {
            return;
        }

        HICON loadedIcon = static_cast<HICON>(LoadImageW(
            GetModuleHandleW(nullptr),
            MAKEINTRESOURCEW(IDI_VELOX_APP),
            IMAGE_ICON,
            GetSystemMetrics(SM_CXSMICON),
            GetSystemMetrics(SM_CYSMICON),
            LR_DEFAULTCOLOR));
        if (loadedIcon)
        {
            tray_icon_.reset(loadedIcon);
        }

        tray_icon_data_.cbSize = sizeof(NOTIFYICONDATAW);
        tray_icon_data_.hWnd = tray_hwnd_;
        tray_icon_data_.uID = kTrayIconId;
        tray_icon_data_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
        tray_icon_data_.uCallbackMessage = kTrayCallbackMsg;
        tray_icon_data_.hIcon = tray_icon_ ? tray_icon_.get() : LoadIconW(nullptr, IDI_APPLICATION);
        auto tip = VXL(L"Velox Remote", L"Velox Remote");
        wcscpy_s(tray_icon_data_.szTip, tip.c_str());

        tray_added_ = Shell_NotifyIconW(NIM_ADD, &tray_icon_data_) != FALSE;
    }

    void App::DestroySystemTray() noexcept
    {
        if (tray_added_)
        {
            Shell_NotifyIconW(NIM_DELETE, &tray_icon_data_);
            tray_added_ = false;
        }
        tray_icon_.reset();
        if (tray_hwnd_)
        {
            DestroyWindow(tray_hwnd_);
            tray_hwnd_ = nullptr;
        }
    }

    void App::ShowTrayContextMenu()
    {
        wil::unique_hmenu menu(CreatePopupMenu());
        if (!menu)
        {
            return;
        }

        bool const hostActive = ::VeloxRemote::VeloxAppState::Instance().IsHostRunning();
        auto openLabel = VXL(L"打开 Velox Remote", L"Open Velox Remote");
        auto hostLabel = VXL(L"允许控制本机", L"Allow Remote Control");
        auto settingsLabel = VXL(L"设置", L"Settings");
        auto exitLabel = VXL(L"退出", L"Quit");

        AppendMenuW(menu.get(), MF_STRING, kCmdOpenWindow, openLabel.c_str());
        AppendMenuW(
            menu.get(),
            MF_STRING | (hostActive ? MF_CHECKED : MF_UNCHECKED),
            kCmdToggleHost,
            hostLabel.c_str());
        AppendMenuW(menu.get(), MF_STRING, kCmdOpenSettings, settingsLabel.c_str());
        AppendMenuW(menu.get(), MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu.get(), MF_STRING, kCmdExitApp, exitLabel.c_str());

        POINT pt{};
        GetCursorPos(&pt);
        SetForegroundWindow(tray_hwnd_);
        UINT const cmd = TrackPopupMenu(
            menu.get(),
            TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY,
            pt.x,
            pt.y,
            0,
            tray_hwnd_,
            nullptr);

        switch (cmd)
        {
        case kCmdOpenWindow:
            if (window_)
            {
                window_.Activate();
            }
            break;
        case kCmdToggleHost:
        {
            auto& appState = ::VeloxRemote::VeloxAppState::Instance();
            if (appState.IsHostRunning())
            {
                appState.StopHost();
            }
            else
            {
                appState.StartHost(appState.Preferences().host_port);
            }
            break;
        }
        case kCmdOpenSettings:
            if (window_)
            {
                window_.Activate();
                window_.NavigateToTab(L"settings");
            }
            break;
        case kCmdExitApp:
            DestroySystemTray();
            ::VeloxRemote::VeloxAppState::Instance().Shutdown();
            Exit();
            break;
        default:
            break;
        }
    }

    LRESULT CALLBACK App::TrayWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam)
    {
        if (msg == WM_NCCREATE)
        {
            auto const* cs = reinterpret_cast<CREATESTRUCTW const*>(lParam);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
            return TRUE;
        }

        auto* self = reinterpret_cast<App*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (self && msg == kTrayCallbackMsg)
        {
            if (lParam == WM_RBUTTONUP || lParam == WM_CONTEXTMENU)
            {
                self->ShowTrayContextMenu();
                return 0;
            }
            if (lParam == WM_LBUTTONDBLCLK)
            {
                if (self->window_)
                {
                    self->window_.Activate();
                }
                return 0;
            }
        }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}
