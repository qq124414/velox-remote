#include "pch.h"
#include "resource.h"
#include "MainWindow.xaml.h"
#if __has_include("MainWindow.g.cpp")
#include "MainWindow.g.cpp"
#endif

#include "FilesPage.xaml.h"
#include "LobbyPage.xaml.h"
#include "MotionHelpers.h"
#include "SettingsPage.xaml.h"
#include "StreamPage.xaml.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"
#include "VeloxSurfaceKit.h"

using namespace winrt;
using namespace winrt::Microsoft::UI;
using namespace winrt::Microsoft::UI::Windowing;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Media;

namespace winrt::VeloxRemote::implementation
{
    MainWindow::MainWindow()
    {
        InitializeComponent();
        ConfigureWindowChrome();
        BindAppStateCallbacks();
        StartEventPumpTimer();

        // Follow Windows System Light/Dark mode by default (RokBot Sand rule)
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        ::VeloxRemote::Localize::SetLanguageMode(prefs.language);
        ApplyThemePreference(::VeloxRemote::Utf8ToHstring(prefs.theme));
        ApplyLocalizedChrome();

        RootShellGrid().ActualThemeChanged([this](FrameworkElement const&, IInspectable const&) {
            SyncTitleBarCaptionColors();
            UpdateSidebarHostBadge();
        });

        ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::LobbyPage>());
        UpdateSidebarHostBadge();

        Closed([this](IInspectable const&, WindowEventArgs const&) {
            if (event_timer_) event_timer_.Stop();
            if (toast_timer_) toast_timer_.Stop();
            ::VeloxRemote::VeloxAppState::Instance().DisconnectSession();
        });
    }

    MainWindow::~MainWindow()
    {
        if (event_timer_) event_timer_.Stop();
        if (toast_timer_) toast_timer_.Stop();
    }

    void MainWindow::ConfigureWindowChrome()
    {
        if (auto native = this->try_as<::IWindowNative>())
        {
            wil::com_ptr<::IWindowNative> windowNative;
            if (SUCCEEDED(native->QueryInterface(IID_PPV_ARGS(&windowNative))) && windowNative)
            {
                windowNative->get_WindowHandle(&hwnd_);
            }
        }

        ::VeloxRemote::VeloxAppState::Instance().SetMainWindowHandle(hwnd_);

        ExtendsContentIntoTitleBar(true);
        SetTitleBar(AppTitleBar());
        ApplyBackdropForMode(false);

        if (hwnd_)
        {
            HINSTANCE const hInst = GetModuleHandleW(nullptr);
            window_icon_big_.reset(static_cast<HICON>(LoadImageW(
                hInst, MAKEINTRESOURCEW(IDI_VELOX_APP), IMAGE_ICON,
                GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR)));
            window_icon_small_.reset(static_cast<HICON>(LoadImageW(
                hInst, MAKEINTRESOURCEW(IDI_VELOX_APP), IMAGE_ICON,
                GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR)));
            if (window_icon_big_)
            {
                SendMessageW(hwnd_, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(window_icon_big_.get()));
            }
            if (window_icon_small_)
            {
                SendMessageW(hwnd_, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(window_icon_small_.get()));
            }

            WindowId const windowId = GetWindowIdFromWindow(hwnd_);
            app_window_ = AppWindow::GetFromWindowId(windowId);
            if (app_window_)
            {
                app_window_.Title(L"Velox Remote");
                app_window_.Resize({ 1180, 780 });
                if (AppWindowTitleBar::IsCustomizationSupported())
                {
                    auto titleBar = app_window_.TitleBar();
                    titleBar.ExtendsContentIntoTitleBar(true);
                    titleBar.ButtonBackgroundColor(Colors::Transparent());
                    titleBar.ButtonInactiveBackgroundColor(Colors::Transparent());
                    SyncTitleBarCaptionColors();
                }
            }
        }
    }

    void MainWindow::SyncTitleBarCaptionColors()
    {
        if (!app_window_ || !AppWindowTitleBar::IsCustomizationSupported())
        {
            return;
        }
        auto titleBar = app_window_.TitleBar();
        bool const isLight = (RootShellGrid().ActualTheme() == ElementTheme::Light);
        titleBar.ButtonForegroundColor(
            isLight ? winrt::Windows::UI::Color{ 0xFF, 0x14, 0x14, 0x14 }
                    : winrt::Windows::UI::Color{ 0xFF, 0xF5, 0xF5, 0xF7 });
        titleBar.ButtonHoverBackgroundColor(
            isLight ? winrt::Windows::UI::Color{ 0x12, 0x14, 0x14, 0x14 }
                    : winrt::Windows::UI::Color{ 0x18, 0xFF, 0xFF, 0xFF });
        titleBar.ButtonHoverForegroundColor(
            isLight ? winrt::Windows::UI::Color{ 0xFF, 0x14, 0x14, 0x14 }
                    : Colors::White());
    }

    void MainWindow::ApplyBackdropForMode(bool compactOverlay)
    {
        if (compactOverlay)
        {
            if (winrt::Microsoft::UI::Composition::SystemBackdrops::DesktopAcrylicController::IsSupported())
            {
                SystemBackdrop(DesktopAcrylicBackdrop());
            }
        }
        else
        {
            if (winrt::Microsoft::UI::Composition::SystemBackdrops::MicaController::IsSupported())
            {
                MicaBackdrop mica;
                mica.Kind(winrt::Microsoft::UI::Composition::SystemBackdrops::MicaKind::BaseAlt);
                SystemBackdrop(mica);
            }
            else if (winrt::Microsoft::UI::Composition::SystemBackdrops::DesktopAcrylicController::IsSupported())
            {
                SystemBackdrop(DesktopAcrylicBackdrop());
            }
        }
    }

    void MainWindow::BindAppStateCallbacks()
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto weakThis = get_weak();

        state.SetToastCallback([weakThis](winrt::hstring const& msg, bool isError) {
            if (auto strong = weakThis.get())
            {
                strong->ShowToastBanner(msg, isError);
            }
        });

        state.SetStreamLifecycleCallbacks(
            [weakThis](winrt::hstring const& peerName) {
                if (auto strong = weakThis.get())
                {
                    strong->EnterStreamSession(peerName);
                }
            },
            [weakThis]() {
                if (auto strong = weakThis.get())
                {
                    strong->ExitStreamSession();
                }
            });

        state.SetThemeApplyCallback([weakThis](std::string const& themeKey) {
            if (auto strong = weakThis.get())
            {
                strong->ApplyThemePreference(::VeloxRemote::Utf8ToHstring(themeKey));
            }
        });

        state.SetLanguageApplyCallback([weakThis](std::string const&) {
            if (auto strong = weakThis.get())
            {
                strong->ApplyLocalizedChrome();
                strong->NavigateToTab(::VeloxRemote::Utf8ToHstring(strong->current_tab_tag_));
            }
        });

        state.SetNavigateCallback([weakThis](std::string const& tabTag) {
            if (auto strong = weakThis.get())
            {
                strong->NavigateToTab(::VeloxRemote::Utf8ToHstring(tabTag));
            }
        });

        state.SetFullscreenToggleCallback([weakThis]() {
            if (auto strong = weakThis.get())
            {
                strong->ToggleFullscreen();
            }
        });

        state.SetCompactOverlayToggleCallback([weakThis]() {
            if (auto strong = weakThis.get())
            {
                strong->ToggleCompactOverlay();
            }
        });
    }

    void MainWindow::ApplyLocalizedChrome()
    {
        NavRemoteItem().Content(box_value(VXL(L"远程控制", L"Remote")));
        NavDevicesItem().Content(box_value(VXL(L"设备列表", L"Devices")));
        NavFilesItem().Content(box_value(VXL(L"文件传输", L"Files")));
        NavSettingsItem().Content(box_value(VXL(L"设置", L"Settings")));
        UpdateSidebarHostBadge();
    }

    void MainWindow::StartEventPumpTimer()
    {
        event_timer_ = DispatcherQueue().CreateTimer();
        event_timer_.Interval(std::chrono::milliseconds(500));
        event_timer_.Tick([this](auto const&, auto const&) {
            ::VeloxRemote::VeloxAppState::Instance().PumpCoreEvents();
            UpdateSidebarHostBadge();
        });
        event_timer_.Start();
    }

    void MainWindow::UpdateSidebarHostBadge()
    {
        bool const hostReady = ::VeloxRemote::VeloxAppState::Instance().IsHostRunning();
        SidebarHostStateText().Text(hostReady
            ? VXL(L"被控已就绪", L"Ready for control")
            : VXL(L"被控已暂停", L"Host paused"));
        SidebarHostDot().Fill(::VeloxRemote::SurfaceKit::ThemeBrush(
            RootShellGrid(),
            hostReady ? L"VeloxSuccessBrush" : L"VeloxTextTertiaryBrush"));
    }

    void MainWindow::NavigateToTab(winrt::hstring const& tag)
    {
        if (tag == L"devices")
        {
            current_tab_tag_ = "devices";
            MainNavView().SelectedItem(NavDevicesItem());
            ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::LobbyPage>());
            if (auto lobby = ContentFrame().Content().try_as<winrt::VeloxRemote::LobbyPage>())
            {
                lobby.SetDevicesOnlyMode(true);
            }
        }
        else if (tag == L"files")
        {
            current_tab_tag_ = "files";
            MainNavView().SelectedItem(NavFilesItem());
            ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::FilesPage>());
        }
        else if (tag == L"settings")
        {
            current_tab_tag_ = "settings";
            MainNavView().SelectedItem(NavSettingsItem());
            ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::SettingsPage>());
        }
        else
        {
            current_tab_tag_ = "remote";
            MainNavView().SelectedItem(NavRemoteItem());
            ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::LobbyPage>());
            if (auto lobby = ContentFrame().Content().try_as<winrt::VeloxRemote::LobbyPage>())
            {
                lobby.SetDevicesOnlyMode(false);
            }
        }
    }

    void MainWindow::OnNavSelectionChanged(
        NavigationView const&,
        NavigationViewSelectionChangedEventArgs const& args)
    {
        if (auto item = args.SelectedItemContainer())
        {
            if (auto tag = item.Tag().try_as<winrt::hstring>())
            {
                std::string const tagUtf8 = ::VeloxRemote::HstringToUtf8(*tag);
                if (tagUtf8 == "devices")
                {
                    current_tab_tag_ = "devices";
                    ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::LobbyPage>());
                    if (auto lobby = ContentFrame().Content().try_as<winrt::VeloxRemote::LobbyPage>())
                    {
                        lobby.SetDevicesOnlyMode(true);
                    }
                }
                else if (tagUtf8 == "files")
                {
                    current_tab_tag_ = "files";
                    ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::FilesPage>());
                }
                else if (tagUtf8 == "settings")
                {
                    current_tab_tag_ = "settings";
                    ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::SettingsPage>());
                }
                else
                {
                    current_tab_tag_ = "remote";
                    ContentFrame().Navigate(xaml_typename<winrt::VeloxRemote::LobbyPage>());
                    if (auto lobby = ContentFrame().Content().try_as<winrt::VeloxRemote::LobbyPage>())
                    {
                        lobby.SetDevicesOnlyMode(false);
                    }
                }
            }
        }
    }

    void MainWindow::EnterStreamSession(winrt::hstring const& peerDisplayName)
    {
        is_streaming_ = true;
        StreamLayerHost().Visibility(Visibility::Visible);
        StreamFrame().Navigate(xaml_typename<winrt::VeloxRemote::StreamPage>());

        if (auto streamPage = StreamFrame().Content().try_as<winrt::VeloxRemote::StreamPage>())
        {
            streamPage.ActivateStream(peerDisplayName);
        }

        ::VeloxRemote::Motion::AnimateOpacity(StreamLayerHost(), 1.0f, ::VeloxRemote::Motion::Presets::Drawer);
        UpdateSidebarHostBadge();
    }

    void MainWindow::ExitStreamSession()
    {
        if (!is_streaming_)
        {
            return;
        }
        is_streaming_ = false;

        if (is_fullscreen_ || is_compact_overlay_)
        {
            is_fullscreen_ = false;
            is_compact_overlay_ = false;
            if (app_window_)
            {
                app_window_.SetPresenter(AppWindowPresenterKind::Overlapped);
            }
            ApplyBackdropForMode(false);
        }

        if (auto streamPage = StreamFrame().Content().try_as<winrt::VeloxRemote::StreamPage>())
        {
            streamPage.DeactivateStream();
        }
        StreamFrame().Content(nullptr);
        StreamLayerHost().Visibility(Visibility::Collapsed);
        UpdateSidebarHostBadge();
    }

    void MainWindow::ApplyThemePreference(winrt::hstring const& themeKey)
    {
        ElementTheme target = ElementTheme::Default;
        if (themeKey == L"light")
        {
            target = ElementTheme::Light;
        }
        else if (themeKey == L"dark")
        {
            target = ElementTheme::Dark;
        }
        RootShellGrid().RequestedTheme(target);
        SyncTitleBarCaptionColors();
    }

    void MainWindow::ToggleFullscreen()
    {
        if (!app_window_)
        {
            return;
        }
        is_compact_overlay_ = false;
        is_fullscreen_ = !is_fullscreen_;
        app_window_.SetPresenter(is_fullscreen_
            ? AppWindowPresenterKind::FullScreen
            : AppWindowPresenterKind::Overlapped);
        ApplyBackdropForMode(false);
    }

    void MainWindow::ToggleCompactOverlay()
    {
        if (!app_window_)
        {
            return;
        }
        is_fullscreen_ = false;
        is_compact_overlay_ = !is_compact_overlay_;
        if (is_compact_overlay_)
        {
            auto presenter = CompactOverlayPresenter::Create();
            presenter.InitialSize(CompactOverlaySize::Medium);
            app_window_.SetPresenter(presenter);
            ApplyBackdropForMode(true);
        }
        else
        {
            app_window_.SetPresenter(AppWindowPresenterKind::Overlapped);
            ApplyBackdropForMode(false);
        }
    }

    void MainWindow::ShowToastBanner(winrt::hstring const& message, bool isError)
    {
        ToastMessageText().Text(message);
        ToastIcon().Glyph(isError ? L"\uE783" : L"\uE73E");
        ToastIcon().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
            RootShellGrid(),
            isError ? L"VeloxDangerBrush" : L"VeloxSuccessBrush"));
        ToastBanner().Visibility(Visibility::Visible);

        ::VeloxRemote::Motion::AnimateOpacity(ToastBanner(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateTranslation(
            ToastBanner(), { 0.0f, 0.0f, 0.0f }, ::VeloxRemote::Motion::Presets::Snappy);

        if (!toast_timer_)
        {
            toast_timer_ = DispatcherQueue().CreateTimer();
            toast_timer_.Interval(std::chrono::seconds(3));
            toast_timer_.IsRepeating(false);
            toast_timer_.Tick([this](auto const&, auto const&) {
                ToastBanner().Visibility(Visibility::Collapsed);
            });
        }
        toast_timer_.Stop();
        toast_timer_.Start();
    }
}
