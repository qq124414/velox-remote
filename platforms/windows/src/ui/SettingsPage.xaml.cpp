#include "pch.h"
#include "SettingsPage.xaml.h"
#if __has_include("SettingsPage.g.cpp")
#include "SettingsPage.g.cpp"
#endif

#include "MotionHelpers.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"
#include "VeloxSurfaceKit.h"

using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Controls::Primitives;
using namespace winrt::Microsoft::UI::Xaml::Documents;
using namespace winrt::Microsoft::UI::Xaml::Media;
using namespace winrt::Windows::ApplicationModel::DataTransfer;

namespace winrt::VeloxRemote::implementation
{
    SettingsPage::SettingsPage()
    {
        InitializeComponent();
        ApplyLocalizedStrings();
        LoadCurrentPreferences();
        RefreshTrustedDevices();
        RefreshDiagnostics();
        loading_ = false;
    }

    void SettingsPage::ApplyLocalizedStrings()
    {
        PageTitleText().Text(VXL(L"设置", L"Settings"));
        AppearanceSectionTitle().Text(VXL(L"外观与语言", L"Appearance & Language"));
        ThemeLabelText().Text(VXL(L"外观", L"Appearance"));
        ThemeSystemButton().Content(box_value(VXL(L"跟随系统", L"System")));
        ThemeLightButton().Content(box_value(VXL(L"浅色", L"Light")));
        ThemeDarkButton().Content(box_value(VXL(L"深色", L"Dark")));
        LanguageLabelText().Text(VXL(L"语言", L"Language"));
        LangSystemButton().Content(box_value(VXL(L"跟随系统", L"System")));
        DefaultPinMiniHudToggle().Header(box_value(VXL(L"串流时默认置顶监控条", L"Pin telemetry bar during streams")));
        HudOpacityLabelText().Text(VXL(L"悬浮球静置透明度", L"Floating pill idle opacity"));

        SecuritySectionTitle().Text(VXL(L"本机与安全", L"Host & Security"));
        SettingsCustomPinInput().Header(box_value(VXL(L"自定义 6 位验证码", L"Custom 6-Digit Verification Code")));
        SettingsCustomPinInput().PlaceholderText(VXL(L"留空恢复随机临时验证码", L"Leave empty for rotating code"));
        ApplySettingsPinButton().Content(box_value(VXL(L"保存", L"Save")));
        AutoHidePinToggle().Header(box_value(VXL(L"在主页默认隐藏验证码", L"Hide verification code by default")));
        TrustedTitleText().Text(VXL(L"已信任设备", L"Trusted Devices"));
        NoTrustedDevicesText().Text(VXL(L"暂无已信任设备", L"No trusted devices"));

        VideoSectionTitle().Text(VXL(L"画质与编码", L"Video & Quality"));
        PreferredCodecCombo().Header(box_value(VXL(L"首选硬件编码", L"Preferred Codec")));
        DefaultPresetCombo().Header(box_value(VXL(L"默认画面规格", L"Default Preset")));
        MaxBitrateLabelText().Text(VXL(L"最大码率上限", L"Max Bitrate"));
        AutoMatchResolutionToggle().Header(box_value(VXL(L"连接时自动匹配本机分辨率", L"Auto-match native display resolution")));
        Default444Toggle().Header(box_value(VXL(L"默认开启 4:4:4 真彩", L"Enable 4:4:4 color by default")));
        DefaultHdrToggle().Header(box_value(VXL(L"默认开启 HDR10", L"Enable HDR10 by default")));

        NetworkSectionTitle().Text(VXL(L"网络与操控", L"Network & Input"));
        RelayServerInput().Header(box_value(VXL(L"中继服务器地址", L"Relay Server")));
        ApplyRelayButton().Content(box_value(VXL(L"应用", L"Apply")));
        PreferIpv6Toggle().Header(box_value(VXL(L"优先 IPv6 直连", L"Prefer IPv6 direct")));
        EnableMdnsToggle().Header(box_value(VXL(L"局域网自动发现", L"LAN discovery")));
        TouchSensLabelText().Text(VXL(L"指针灵敏度", L"Pointer Sensitivity"));
        TouchScrollLabelText().Text(VXL(L"双指滚动速度", L"Scroll Speed"));
        TouchInertiaLabelText().Text(VXL(L"惯性衰减", L"Inertia Decay"));
        NaturalScrollToggle().Header(box_value(VXL(L"自然滚动", L"Natural Scrolling")));
        TapToClickToggle().Header(box_value(VXL(L"轻触点击", L"Tap to Click")));

        DiagSectionTitle().Text(VXL(L"网络与权限诊断", L"Network & Diagnostics"));
        RefreshDiagnosticsButton().Content(box_value(VXL(L"重新检测", L"Re-Scan")));
        DiagNetTitleText().Text(VXL(L"本地监听端口与通道", L"Listening Port & Transport"));
        CopyServiceInstallCmdButton().Content(box_value(VXL(L"复制安装命令", L"Copy Install Cmd")));
    }

    void SettingsPage::UpdateThemeAndLanguageSegments(std::string_view themeKey, std::string_view langKey)
    {
        auto styleSeg = [this](Button const& btn, bool active) {
            btn.Background(active
                ? ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxBgElevatedBrush")
                : SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            btn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, active ? L"VeloxTextPrimaryBrush" : L"VeloxTextSecondaryBrush"));
            btn.BorderBrush(active
                ? ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardBorderBrush")
                : SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            btn.BorderThickness(active ? Thickness{ 1, 1, 1, 1 } : Thickness{ 0, 0, 0, 0 });
        };

        styleSeg(ThemeSystemButton(), themeKey == "system" || themeKey.empty());
        styleSeg(ThemeLightButton(), themeKey == "light");
        styleSeg(ThemeDarkButton(), themeKey == "dark");

        styleSeg(LangSystemButton(), langKey == "system" || langKey.empty());
        styleSeg(LangZhButton(), langKey == "zh");
        styleSeg(LangEnButton(), langKey == "en");
    }

    void SettingsPage::LoadCurrentPreferences()
    {
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();

        AutoHidePinToggle().IsOn(prefs.auto_hide_pin);
        DefaultPinMiniHudToggle().IsOn(prefs.pin_mini_hud_default);
        HudIdleOpacitySlider().Value(static_cast<double>(prefs.hud_idle_opacity) * 100.0);
        HudIdleOpacityValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.0f}%", prefs.hud_idle_opacity * 100.0f)));
        UpdateThemeAndLanguageSegments(prefs.theme, prefs.language);

        MaxBitrateSlider().Value(static_cast<double>(prefs.max_bitrate_mbps));
        MaxBitrateValueText().Text(winrt::to_hstring(prefs.max_bitrate_mbps) + L" Mbps");
        AutoMatchResolutionToggle().IsOn(prefs.auto_match_resolution);
        Default444Toggle().IsOn(prefs.default_yuv444);
        DefaultHdrToggle().IsOn(prefs.default_hdr);
        RelayServerInput().Text(::VeloxRemote::Utf8ToHstring(prefs.relay_addr));
        PreferIpv6Toggle().IsOn(prefs.prefer_ipv6);
        EnableMdnsToggle().IsOn(prefs.enable_mdns);

        TouchSensSlider().Value(static_cast<double>(prefs.touch_sensitivity));
        TouchScrollSlider().Value(static_cast<double>(prefs.touch_scroll_speed));
        TouchInertiaSlider().Value(static_cast<double>(prefs.touch_inertia_decay));
        NaturalScrollToggle().IsOn(prefs.touch_natural_scroll);
        TapToClickToggle().IsOn(prefs.touch_tap_to_click);

        TouchSensValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.2f}x", prefs.touch_sensitivity)));
        TouchScrollValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.2f}x", prefs.touch_scroll_speed)));
        TouchInertiaValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.2f}", prefs.touch_inertia_decay)));
    }

    void SettingsPage::StyleStatusPill(
        Border const& badge,
        TextBlock const& label,
        winrt::hstring const& text,
        bool healthy,
        bool warningOnly)
    {
        auto tone = healthy
            ? ::VeloxRemote::SurfaceKit::BadgeTone::Success
            : (warningOnly ? ::VeloxRemote::SurfaceKit::BadgeTone::Warning : ::VeloxRemote::SurfaceKit::BadgeTone::Danger);

        badge.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, ::VeloxRemote::SurfaceKit::BadgeBackgroundKey(tone)));
        label.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, ::VeloxRemote::SurfaceKit::BadgeForegroundKey(tone)));
        label.Text(text);
    }

    void SettingsPage::RefreshDiagnostics()
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto prefs = state.Preferences();
        bool const hostRunning = state.IsHostRunning();
        DiagNetDetailText().Text(
            L"UDP :" + winrt::to_hstring(prefs.host_port) + L" · IPv4 / IPv6");
        StyleStatusPill(
            DiagNetBadge(),
            DiagNetStatusText(),
            hostRunning ? VXL(L"已就绪", L"Ready") : VXL(L"已暂停", L"Paused"),
            hostRunning,
            true);

        auto dispatcher = DispatcherQueue();
        auto weakThis = get_weak();

        std::thread([dispatcher, weakThis]() {
            auto report = ::VeloxRemote::VeloxAppState::Instance().QuerySystemDiagnostics();

            dispatcher.TryEnqueue([weakThis, report = std::move(report)]() {
                auto strong = weakThis.get();
                if (!strong)
                {
                    return;
                }

                // 1. NVENC / MediaFoundation D3D11VA Hardware Adapter
                bool const hwOk = report.encoder.nvenc_session_supported || report.encoder.mf_hevc_hw || report.encoder.mf_av1_hw || report.encoder.mf_h264_hw;
                std::string gpuLine = report.encoder.gpu_adapter_name.empty() ? "DXGI Adapter" : report.encoder.gpu_adapter_name;
                gpuLine += " · ";
                gpuLine += report.encoder.nvenc_session_supported
                    ? "NVENC"
                    : (report.encoder.mf_hevc_hw ? "D3D11VA HEVC" : report.encoder.status_message);
                strong->DiagGpuDetailText().Text(::VeloxRemote::Utf8ToHstring(gpuLine));
                strong->StyleStatusPill(
                    strong->DiagGpuBadge(),
                    strong->DiagGpuStatusText(),
                    hwOk ? VXL(L"硬件加速", L"Hardware") : VXL(L"软件回退", L"Fallback"),
                    hwOk,
                    !hwOk);

                // 2. ViGEmBus Virtual Gamepad Driver
                strong->DiagVigemDetailText().Text(report.vigem.status_message.empty()
                    ? (report.vigem.driver_connected
                        ? VXL(L"虚拟手柄驱动已连接", L"Virtual controller driver connected")
                        : VXL(L"未安装（可选，用于虚拟 Xbox 360 手柄）", L"Not installed (optional for virtual Xbox 360 gamepad)"))
                    : ::VeloxRemote::Utf8ToHstring(report.vigem.status_message));
                strong->StyleStatusPill(
                    strong->DiagVigemBadge(),
                    strong->DiagVigemStatusText(),
                    report.vigem.driver_connected ? VXL(L"已安装", L"Installed") : VXL(L"未安装", L"Optional"),
                    report.vigem.driver_connected,
                    true);

                // 3. Virtual-Display-Driver / SudoVDA
                strong->DiagVddDetailText().Text(report.vdd.driver_installed
                    ? ::VeloxRemote::Utf8ToHstring(report.vdd.driver_name)
                    : (report.vdd.status_message.empty()
                        ? VXL(L"未安装（可选，用于无屏高刷虚拟显示器）", L"Not installed (optional for headless virtual displays)")
                        : ::VeloxRemote::Utf8ToHstring(report.vdd.status_message)));
                strong->StyleStatusPill(
                    strong->DiagVddBadge(),
                    strong->DiagVddStatusText(),
                    report.vdd.driver_installed ? VXL(L"已安装", L"Installed") : VXL(L"未安装", L"Optional"),
                    report.vdd.driver_installed,
                    true);

                // 4. VeloxRemoteSvc Session 0 LocalSystem Service
                strong->DiagServiceDetailText().Text(report.service.status_message.empty()
                    ? (report.service.running
                        ? VXL(L"后台服务运行中，支持锁屏与 UAC 远程控制", L"Service running (lock-screen & UAC supported)")
                        : VXL(L"未运行，管理员权限安装后可支持锁屏与 UAC", L"Not running — install with admin privileges for UAC & lock-screen"))
                    : ::VeloxRemote::Utf8ToHstring(report.service.status_message));
                strong->StyleStatusPill(
                    strong->DiagServiceBadge(),
                    strong->DiagServiceStatusText(),
                    report.service.running
                        ? VXL(L"运行中", L"Running")
                        : (report.service.installed ? VXL(L"已停止", L"Stopped") : VXL(L"未安装", L"Not Installed")),
                    report.service.running,
                    true);
            });
        }).detach();
    }

    void SettingsPage::RefreshTrustedDevices()
    {
        TrustedDevicesPanel().Children().Clear();
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            NoTrustedDevicesText().Visibility(Visibility::Visible);
            return;
        }

        auto devices = bridge->poll_devices();
        int trustedCount = 0;
        for (auto const& dev : devices)
        {
            if (!dev.trusted)
            {
                continue;
            }
            ++trustedCount;

            Border row;
            row.Padding({ 12, 9, 12, 9 });
            row.CornerRadius({ 12, 12, 12, 12 });
            row.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxInputBgBrush"));

            Grid g;
            ColumnDefinition c0; c0.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
            ColumnDefinition c1; c1.Width(GridLengthHelper::Auto());
            g.ColumnDefinitions().Append(c0);
            g.ColumnDefinitions().Append(c1);

            StackPanel meta;
            TextBlock title;
            title.Text(::VeloxRemote::Utf8ToHstring(dev.name.empty() ? dev.device_id : dev.name));
            title.FontSize(13.5);
            title.FontWeight(winrt::Microsoft::UI::Text::FontWeights::SemiBold());
            title.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            meta.Children().Append(title);

            TextBlock idLbl;
            idLbl.Text(::VeloxRemote::Utf8ToHstring(velox::bridge::VxCoreBridge::format_grouped_digits(dev.device_id, 3)));
            idLbl.FontFamily(winrt::Microsoft::UI::Xaml::Media::FontFamily(L"Cascadia Mono, Consolas"));
            idLbl.FontSize(12);
            Typography::SetNumeralAlignment(idLbl, FontNumeralAlignment::Tabular);
            idLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextSecondaryBrush"));
            meta.Children().Append(idLbl);
            Grid::SetColumn(meta, 0);
            g.Children().Append(meta);

            Button revokeBtn;
            revokeBtn.Content(box_value(VXL(L"移除", L"Revoke")));
            revokeBtn.CornerRadius({ 999, 999, 999, 999 });
            revokeBtn.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxDangerSoftBrush"));
            revokeBtn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxDangerBrush"));
            revokeBtn.BorderThickness({ 0, 0, 0, 0 });
            revokeBtn.Click([this, id = dev.device_id](IInspectable const&, RoutedEventArgs const&) {
                if (auto* b = ::VeloxRemote::VeloxAppState::Instance().Bridge())
                {
                    b->trust_device(id, false);
                    RefreshTrustedDevices();
                }
            });
            Grid::SetColumn(revokeBtn, 1);
            g.Children().Append(revokeBtn);

            row.Child(g);
            TrustedDevicesPanel().Children().Append(row);
        }

        NoTrustedDevicesText().Visibility(trustedCount == 0 ? Visibility::Visible : Visibility::Collapsed);
    }

    void SettingsPage::OnRefreshDiagnosticsClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::Motion::AnimateScale(RefreshDiagnosticsButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(RefreshDiagnosticsButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        RefreshDiagnostics();
    }

    void SettingsPage::OnCopyServiceInstallCmdClicked(IInspectable const&, RoutedEventArgs const&)
    {
        DataPackage pkg;
        pkg.SetText(L"VeloxRemoteSvc.exe --install");
        Clipboard::SetContent(pkg);
        ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"已复制安装命令", L"Install command copied"), false);
    }

    void SettingsPage::OnApplySettingsPinClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        std::string pin = ::VeloxRemote::HstringToUtf8(SettingsCustomPinInput().Text());
        if (bridge->set_verify_pin(pin) == VX_OK)
        {
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(
                pin.empty()
                    ? VXL(L"已恢复随机临时验证码", L"Switched to rotating verification code")
                    : VXL(L"自定义验证码已保存", L"Custom verification code saved"),
                false);
        }
        else
        {
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(
                VXL(L"验证码需留空或为 6 位数字", L"Code must be empty or 6 digits"),
                true);
        }
    }

    void SettingsPage::OnAutoHidePinToggled(IInspectable const&, RoutedEventArgs const&)
    {
        if (loading_) return;
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        prefs.auto_hide_pin = AutoHidePinToggle().IsOn();
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);
    }

    void SettingsPage::OnThemeSegmentClicked(IInspectable const& sender, RoutedEventArgs const&)
    {
        if (loading_) return;
        if (auto btn = sender.try_as<Button>())
        {
            if (auto tag = btn.Tag().try_as<winrt::hstring>())
            {
                std::string const themeKey = ::VeloxRemote::HstringToUtf8(*tag);
                auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
                ::VeloxRemote::VeloxAppState::Instance().RequestApplyTheme(themeKey);
                UpdateThemeAndLanguageSegments(themeKey, prefs.language);
            }
        }
    }

    void SettingsPage::OnLanguageSegmentClicked(IInspectable const& sender, RoutedEventArgs const&)
    {
        if (loading_) return;
        if (auto btn = sender.try_as<Button>())
        {
            if (auto tag = btn.Tag().try_as<winrt::hstring>())
            {
                std::string const langKey = ::VeloxRemote::HstringToUtf8(*tag);
                auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
                ::VeloxRemote::VeloxAppState::Instance().RequestApplyLanguage(langKey);
                UpdateThemeAndLanguageSegments(prefs.theme, langKey);
                ApplyLocalizedStrings();
            }
        }
    }

    void SettingsPage::OnAppearanceSettingsChanged(IInspectable const&, RoutedEventArgs const&)
    {
        if (loading_) return;
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        prefs.pin_mini_hud_default = DefaultPinMiniHudToggle().IsOn();
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);
    }

    void SettingsPage::OnHudOpacityChanged(IInspectable const&, RangeBaseValueChangedEventArgs const& args)
    {
        HudIdleOpacityValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.0f}%", args.NewValue())));
        if (loading_) return;
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        prefs.hud_idle_opacity = static_cast<float>(args.NewValue() / 100.0);
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);
    }

    void SettingsPage::OnVideoPrefsChanged(IInspectable const&, IInspectable const&)
    {
        if (loading_) return;
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        if (auto codecItem = PreferredCodecCombo().SelectedItem().try_as<ComboBoxItem>())
        {
            if (auto tag = codecItem.Tag().try_as<winrt::hstring>())
            {
                prefs.preferred_codec = ::VeloxRemote::HstringToUtf8(*tag);
            }
        }
        if (auto presetItem = DefaultPresetCombo().SelectedItem().try_as<ComboBoxItem>())
        {
            if (auto tag = presetItem.Tag().try_as<winrt::hstring>())
            {
                prefs.default_preset = ::VeloxRemote::HstringToUtf8(*tag);
            }
        }
        prefs.auto_match_resolution = AutoMatchResolutionToggle().IsOn();
        prefs.default_yuv444 = Default444Toggle().IsOn();
        prefs.default_hdr = DefaultHdrToggle().IsOn();
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);
    }

    void SettingsPage::OnMaxBitrateChanged(IInspectable const&, RangeBaseValueChangedEventArgs const& args)
    {
        uint32_t const mbps = static_cast<uint32_t>(std::lround(args.NewValue()));
        MaxBitrateValueText().Text(winrt::to_hstring(mbps) + L" Mbps");
        if (loading_) return;
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        prefs.max_bitrate_mbps = mbps;
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);
    }

    void SettingsPage::OnApplyRelayClicked(IInspectable const&, RoutedEventArgs const&)
    {
        std::string const relay = ::VeloxRemote::HstringToUtf8(RelayServerInput().Text());
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        prefs.relay_addr = relay;
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);

        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            if (bridge->set_relay_server(relay) == VX_OK)
            {
                ::VeloxRemote::VeloxAppState::Instance().ShowToast(
                    relay.empty()
                        ? VXL(L"已清除自定义中继", L"Relay server cleared")
                        : VXL(L"中继服务器已更新", L"Relay server updated"),
                    false);
            }
        }
    }

    void SettingsPage::PushTouchConfig()
    {
        if (loading_) return;
        auto prefs = ::VeloxRemote::VeloxAppState::Instance().Preferences();
        prefs.touch_sensitivity = static_cast<float>(TouchSensSlider().Value());
        prefs.touch_scroll_speed = static_cast<float>(TouchScrollSlider().Value());
        prefs.touch_inertia_decay = static_cast<float>(TouchInertiaSlider().Value());
        prefs.touch_natural_scroll = NaturalScrollToggle().IsOn();
        prefs.touch_tap_to_click = TapToClickToggle().IsOn();
        ::VeloxRemote::VeloxAppState::Instance().UpdatePreferences(prefs);
    }

    void SettingsPage::OnTouchConfigChanged(IInspectable const&, RangeBaseValueChangedEventArgs const&)
    {
        TouchSensValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.2f}x", TouchSensSlider().Value())));
        TouchScrollValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.2f}x", TouchScrollSlider().Value())));
        TouchInertiaValueText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.2f}", TouchInertiaSlider().Value())));
        PushTouchConfig();
    }

    void SettingsPage::OnTouchToggleChanged(IInspectable const&, RoutedEventArgs const&)
    {
        PushTouchConfig();
    }
}
