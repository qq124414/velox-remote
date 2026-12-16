#include "pch.h"
#include "LobbyPage.xaml.h"
#if __has_include("LobbyPage.g.cpp")
#include "LobbyPage.g.cpp"
#endif

#include "MotionHelpers.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"
#include "VeloxSurfaceKit.h"

#include <cctype>

using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Documents;
using namespace winrt::Microsoft::UI::Xaml::Input;
using namespace winrt::Microsoft::UI::Xaml::Media;
using namespace winrt::Microsoft::UI::Xaml::Shapes;
using namespace winrt::Windows::ApplicationModel::DataTransfer;

namespace
{
    winrt::hstring GlyphForOs(std::string_view os, uint32_t osCode)
    {
        if (os == "macos" || osCode == VX_OS_MACOS)
        {
            return L"\uE7F8";
        }
        if (os == "android" || os == "harmonyos" || osCode == VX_OS_ANDROID || osCode == VX_OS_HARMONYOS)
        {
            return L"\uE8EA";
        }
        return L"\uE7F4";
    }
}

namespace winrt::VeloxRemote::implementation
{
    LobbyPage::LobbyPage()
    {
        InitializeComponent();

        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto prefs = state.Preferences();
        pin_masked_ = prefs.auto_hide_pin;

        LocalDeviceNameText().Text(::VeloxRemote::Utf8ToHstring(state.LocalComputerName()));
        HostReadyToggle().IsOn(state.IsHostRunning());
        initializing_toggle_ = false;

        ApplyLocalizedStrings();
        UpdateFilterSegmentVisuals();
        RefreshIdentityAndDevices();
        ProbeReadinessWarningsAsync();

        poll_timer_ = DispatcherQueue().CreateTimer();
        poll_timer_.Interval(std::chrono::milliseconds(1000));
        poll_timer_.Tick([this](auto const&, auto const&) {
            RefreshDiscoveredDevices();
            UpdateConnectButtonVisual();
        });
        poll_timer_.Start();

        Unloaded([this](IInspectable const&, RoutedEventArgs const&) {
            if (poll_timer_) poll_timer_.Stop();
            if (copy_reset_timer_) copy_reset_timer_.Stop();
        });
    }

    LobbyPage::~LobbyPage()
    {
        if (poll_timer_) poll_timer_.Stop();
        if (copy_reset_timer_) copy_reset_timer_.Stop();
    }

    void LobbyPage::SetDevicesOnlyMode(bool devicesOnly)
    {
        devices_only_mode_ = devicesOnly;
        HostAccessCard().Visibility(devicesOnly ? Visibility::Collapsed : Visibility::Visible);
        ConnectDeviceCard().Visibility(devicesOnly ? Visibility::Collapsed : Visibility::Visible);
        DeviceFilterSegmentTrack().Visibility(devicesOnly ? Visibility::Visible : Visibility::Collapsed);
        ApplyLocalizedStrings();
        RebuildDeviceGrid();
    }

    void LobbyPage::ApplyLocalizedStrings()
    {
        PageTitleText().Text(devices_only_mode_
            ? VXL(L"设备列表", L"Devices")
            : VXL(L"远程控制", L"Remote Control"));
        HostSectionTitleText().Text(VXL(L"允许控制本机", L"Allow Remote Control"));
        DeviceIdLabelText().Text(VXL(L"本机设备码", L"Device ID"));
        PinLabelText().Text(VXL(L"验证码", L"Verification Code"));
        CustomPinTitleText().Text(VXL(L"自定义 6 位验证码", L"Custom 6-Digit Code"));
        CustomPinInput().PlaceholderText(VXL(L"输入 6 位数字", L"6 digits"));
        SaveCustomPinButton().Content(box_value(VXL(L"保存", L"Save")));
        DriverNoticeActionButton().Content(box_value(VXL(L"前往查看", L"Inspect")));

        ToolTipService::SetToolTip(CopyIdButton(), box_value(VXL(L"复制设备码", L"Copy Device ID")));
        ToolTipService::SetToolTip(TogglePinMaskButton(), box_value(VXL(L"显示或隐藏验证码", L"Show or hide code")));
        ToolTipService::SetToolTip(RefreshPinButton(), box_value(VXL(L"刷新验证码", L"Refresh code")));
        ToolTipService::SetToolTip(EditPinButton(), box_value(VXL(L"自定义验证码", L"Edit code")));
        ToolTipService::SetToolTip(RefreshDevicesButton(), box_value(VXL(L"刷新设备列表", L"Refresh devices")));

        ConnectSectionTitleText().Text(VXL(L"远程控制设备", L"Connect to a Device"));
        LoopbackButton().Content(box_value(VXL(L"本机画面测试", L"Local Preview")));
        TargetIdInput().PlaceholderText(VXL(L"输入伙伴设备码", L"Enter partner device ID"));
        TargetPinInput().PlaceholderText(VXL(L"验证码", L"Code"));

        DevicesSectionTitleText().Text(devices_only_mode_
            ? VXL(L"所有设备", L"All Devices")
            : VXL(L"附近与常用设备", L"Nearby & Saved Devices"));
        FilterAllButton().Content(box_value(VXL(L"全部", L"All")));
        FilterLanButton().Content(box_value(VXL(L"局域网", L"Local")));
        FilterTrustedButton().Content(box_value(VXL(L"已信任", L"Trusted")));
        DeviceSearchInput().PlaceholderText(VXL(L"搜索设备", L"Search devices"));

        EmptyDevicesTitleText().Text(VXL(L"暂未发现可用设备", L"No devices found"));
        EmptyDevicesSubtitleText().Text(VXL(
            L"确保目标设备已开启远控并处于同一网络",
            L"Make sure the target device is ready on your network"));
        LobbyErrorBar().Title(VXL(L"连接提示", L"Connection Notice"));

        UpdateConnectButtonVisual();
    }

    void LobbyPage::UpdateFilterSegmentVisuals()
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

        styleSeg(FilterAllButton(), active_category_ == "all");
        styleSeg(FilterLanButton(), active_category_ == "lan");
        styleSeg(FilterTrustedButton(), active_category_ == "trusted");
    }

    void LobbyPage::RefreshIdentityAndDevices()
    {
        LoadLocalIdentity();
        RefreshDiscoveredDevices();
        UpdateConnectButtonVisual();
    }

    std::string LobbyPage::StripWhitespace(std::string_view input)
    {
        std::string out;
        out.reserve(input.size());
        for (char c : input)
        {
            if (!std::isspace(static_cast<unsigned char>(c)))
            {
                out.push_back(c);
            }
        }
        return out;
    }

    bool LobbyPage::IsAllDigits(std::string_view input)
    {
        return !input.empty() && std::all_of(input.begin(), input.end(), [](unsigned char c) {
            return std::isdigit(c) != 0;
        });
    }

    void LobbyPage::LoadLocalIdentity()
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }

        auto id = bridge->get_local_identity();
        raw_device_id_ = id.device_id;
        raw_verify_pin_ = id.verify_pin;

        LocalDeviceIdText().Text(::VeloxRemote::Utf8ToHstring(id.formatted_device_id()));
        LocalPinText().Text(pin_masked_
            ? L"\u2022\u2022\u2022 \u2022\u2022\u2022"
            : ::VeloxRemote::Utf8ToHstring(id.formatted_pin()));
        PinMaskIcon().Glyph(pin_masked_ ? L"\uED1A" : L"\uE7B3");
    }

    void LobbyPage::ProbeReadinessWarningsAsync()
    {
        auto dispatcher = DispatcherQueue();
        auto weakThis = get_weak();
        std::thread([dispatcher, weakThis]() {
            auto report = ::VeloxRemote::VeloxAppState::Instance().QuerySystemDiagnostics();
            bool const needsServiceOrDrivers = !report.service.running;

            dispatcher.TryEnqueue([weakThis, needsServiceOrDrivers]() {
                auto strong = weakThis.get();
                if (!strong)
                {
                    return;
                }
                if (needsServiceOrDrivers)
                {
                    strong->DriverNoticeText().Text(VXL(
                        L"安装后台服务后可支持锁屏与管理员权限窗口的远程控制",
                        L"Install the background service for lock-screen and UAC control"));
                    strong->DriverNoticeBanner().Visibility(Visibility::Visible);
                }
                else
                {
                    strong->DriverNoticeBanner().Visibility(Visibility::Collapsed);
                }
            });
        }).detach();
    }

    void LobbyPage::UpdateConnectButtonVisual()
    {
        bool const connecting = ::VeloxRemote::VeloxAppState::Instance().IsConnecting();
        ConnectingRing().IsActive(connecting);
        ConnectingRing().Visibility(connecting ? Visibility::Visible : Visibility::Collapsed);
        ConnectButtonText().Text(connecting
            ? VXL(L"正在连接…", L"Connecting…")
            : VXL(L"远程连接", L"Connect"));
    }

    void LobbyPage::OnTargetIdTextChanging(TextBox const& sender, TextBoxTextChangingEventArgs const&)
    {
        if (formatting_target_)
        {
            return;
        }
        std::string raw = ::VeloxRemote::HstringToUtf8(sender.Text());
        std::string compact = StripWhitespace(raw);
        if (IsAllDigits(compact) && compact.size() <= 9)
        {
            std::string grouped = velox::bridge::VxCoreBridge::format_grouped_digits(compact, 3);
            if (grouped != raw)
            {
                formatting_target_ = true;
                sender.Text(::VeloxRemote::Utf8ToHstring(grouped));
                sender.SelectionStart(static_cast<int32_t>(grouped.size()));
                formatting_target_ = false;
            }
        }
    }

    void LobbyPage::OnTargetPinTextChanging(TextBox const& sender, TextBoxTextChangingEventArgs const&)
    {
        std::string raw = ::VeloxRemote::HstringToUtf8(sender.Text());
        std::string compact = StripWhitespace(raw);
        if (compact.size() > 6)
        {
            compact.resize(6);
        }
        if (compact != raw)
        {
            sender.Text(::VeloxRemote::Utf8ToHstring(compact));
            sender.SelectionStart(static_cast<int32_t>(compact.size()));
        }
    }

    void LobbyPage::OnQuickConnectKeyDown(IInspectable const&, KeyRoutedEventArgs const& args)
    {
        if (args.Key() == winrt::Windows::System::VirtualKey::Enter)
        {
            OnQuickConnectClicked(nullptr, nullptr);
        }
    }

    void LobbyPage::OnQuickConnectClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        ::VeloxRemote::Motion::AnimateScale(QuickConnectButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(QuickConnectButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);

        if (state.IsConnecting())
        {
            state.DisconnectSession();
            UpdateConnectButtonVisual();
            return;
        }

        std::string target = StripWhitespace(::VeloxRemote::HstringToUtf8(TargetIdInput().Text()));
        std::string pin = StripWhitespace(::VeloxRemote::HstringToUtf8(TargetPinInput().Text()));
        if (target.empty())
        {
            LobbyErrorBar().Message(VXL(L"请输入伙伴 9 位设备码或地址", L"Enter a 9-digit partner Device ID or address"));
            LobbyErrorBar().IsOpen(true);
            return;
        }

        LobbyErrorBar().IsOpen(false);
        state.ConnectToPeerAsync(target, pin, target);
        UpdateConnectButtonVisual();
    }

    void LobbyPage::OnLoopbackClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::Motion::AnimateScale(LoopbackButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(LoopbackButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::VeloxAppState::Instance().StartLoopbackAsync(1920, 1080, 60);
        UpdateConnectButtonVisual();
    }

    void LobbyPage::OnHostReadyToggled(IInspectable const&, RoutedEventArgs const&)
    {
        if (initializing_toggle_)
        {
            return;
        }
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        if (HostReadyToggle().IsOn())
        {
            state.StartHost(state.Preferences().host_port);
        }
        else
        {
            state.StopHost();
        }
    }

    void LobbyPage::OnCopyDeviceIdClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (raw_device_id_.empty())
        {
            return;
        }

        DataPackage pkg;
        pkg.SetText(::VeloxRemote::Utf8ToHstring(raw_device_id_));
        Clipboard::SetContent(pkg);

        CopyIdIcon().Glyph(L"\uE73E");
        CopyIdIcon().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxSuccessBrush"));
        ::VeloxRemote::Motion::AnimateScale(CopyIdButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(CopyIdButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"已复制设备码", L"Device ID copied"), false);

        if (!copy_reset_timer_)
        {
            copy_reset_timer_ = DispatcherQueue().CreateTimer();
            copy_reset_timer_.Interval(std::chrono::milliseconds(1600));
            copy_reset_timer_.IsRepeating(false);
            copy_reset_timer_.Tick([this](auto const&, auto const&) {
                CopyIdIcon().Glyph(L"\uE8C8");
                CopyIdIcon().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            });
        }
        copy_reset_timer_.Stop();
        copy_reset_timer_.Start();
    }

    void LobbyPage::OnTogglePinMaskClicked(IInspectable const&, RoutedEventArgs const&)
    {
        pin_masked_ = !pin_masked_;
        LoadLocalIdentity();
        ::VeloxRemote::Motion::AnimateScale(TogglePinMaskButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(TogglePinMaskButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void LobbyPage::OnRefreshPinClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        bridge->refresh_verify_pin();
        LoadLocalIdentity();
        ::VeloxRemote::Motion::AnimateSpin360(RefreshPinIcon(), ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"已刷新验证码", L"Code refreshed"), false);
    }

    void LobbyPage::OnApplyCustomPinClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        std::string pin = StripWhitespace(::VeloxRemote::HstringToUtf8(CustomPinInput().Text()));
        if (pin.size() != 6 || !IsAllDigits(pin))
        {
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"请输入 6 位数字验证码", L"Code must be 6 digits"), true);
            return;
        }
        if (bridge->set_verify_pin(pin) == VX_OK)
        {
            LoadLocalIdentity();
            CustomPinFlyout().Hide();
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"验证码已更新", L"Verification code updated"), false);
        }
    }

    void LobbyPage::OnDriverWarningClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().RequestNavigateTab("settings");
    }

    void LobbyPage::OnDeviceFilterChanged(IInspectable const&, TextChangedEventArgs const&)
    {
        RebuildDeviceGrid();
    }

    void LobbyPage::OnDeviceCategoryFilterClicked(IInspectable const& sender, RoutedEventArgs const&)
    {
        if (auto btn = sender.try_as<Button>())
        {
            if (auto tag = btn.Tag().try_as<winrt::hstring>())
            {
                active_category_ = ::VeloxRemote::HstringToUtf8(*tag);
                UpdateFilterSegmentVisuals();
                RebuildDeviceGrid();
            }
        }
    }

    void LobbyPage::OnRefreshDevicesClicked(IInspectable const&, RoutedEventArgs const&)
    {
        RefreshDiscoveredDevices();
        ::VeloxRemote::Motion::AnimateScale(RefreshDevicesButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(RefreshDevicesButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void LobbyPage::RefreshDiscoveredDevices()
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        cached_devices_ = bridge->poll_devices();
        RebuildDeviceGrid();
    }

    void LobbyPage::RebuildDeviceGrid()
    {
        std::string filter = ::VeloxRemote::HstringToUtf8(DeviceSearchInput().Text());
        std::transform(filter.begin(), filter.end(), filter.begin(), [](unsigned char c) {
            return static_cast<char>(std::tolower(c));
        });

        DevicesGridView().Items().Clear();
        size_t shown = 0;

        for (auto const& dev : cached_devices_)
        {
            if (::VeloxRemote::VeloxAppState::Instance().IsDeviceHidden(dev.device_id))
            {
                continue;
            }
            if (devices_only_mode_)
            {
                if (active_category_ == "lan" && dev.route_hint != "lan") continue;
                if (active_category_ == "trusted" && !dev.trusted) continue;
            }
            if (!filter.empty())
            {
                std::string nameLower = dev.name;
                std::transform(nameLower.begin(), nameLower.end(), nameLower.begin(), [](unsigned char c) {
                    return static_cast<char>(std::tolower(c));
                });
                if (nameLower.find(filter) == std::string::npos &&
                    dev.device_id.find(filter) == std::string::npos)
                {
                    continue;
                }
            }
            DevicesGridView().Items().Append(BuildDeviceCard(dev));
            ++shown;
        }

        DeviceCountText().Text(shown > 0 ? winrt::to_hstring(shown) : L"");
        EmptyDevicesPanel().Visibility(shown == 0 ? Visibility::Visible : Visibility::Collapsed);
    }

    UIElement LobbyPage::BuildDeviceCard(velox::bridge::DiscoveredDevice const& dev)
    {
        auto card = ::VeloxRemote::SurfaceKit::MakeSandCard(*this, 16.0, 16.0);
        card.Width(304);
        card.Margin({ 0, 0, 12, 12 });

        card.PointerEntered([this, card](IInspectable const&, PointerRoutedEventArgs const&) {
            card.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardHoverBgBrush"));
            ::VeloxRemote::Motion::AnimateCardHover(card, true);
        });
        card.PointerExited([this, card](IInspectable const&, PointerRoutedEventArgs const&) {
            card.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardBgBrush"));
            ::VeloxRemote::Motion::AnimateCardHover(card, false);
        });

        StackPanel root;
        root.Spacing(14);

        // 1. Header Row: OS icon well + Hostname + Online dot + MAX 1 restrained StatusBadge
        Grid header;
        ColumnDefinition c0; c0.Width(GridLengthHelper::Auto());
        ColumnDefinition c1; c1.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
        ColumnDefinition c2; c2.Width(GridLengthHelper::Auto());
        header.ColumnDefinitions().Append(c0);
        header.ColumnDefinitions().Append(c1);
        header.ColumnDefinitions().Append(c2);

        Border osWell;
        osWell.Width(36);
        osWell.Height(36);
        osWell.CornerRadius({ 10, 10, 10, 10 });
        osWell.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxInputBgBrush"));
        osWell.Margin({ 0, 0, 12, 0 });
        FontIcon osIcon;
        osIcon.Glyph(GlyphForOs(dev.os, dev.os_code));
        osIcon.FontSize(16);
        osIcon.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
        osWell.Child(osIcon);
        Grid::SetColumn(osWell, 0);
        header.Children().Append(osWell);

        StackPanel titleCol;
        titleCol.VerticalAlignment(VerticalAlignment::Center);
        titleCol.Spacing(2);

        StackPanel nameRow;
        nameRow.Orientation(Orientation::Horizontal);
        nameRow.Spacing(6);

        TextBlock hostName;
        hostName.Text(::VeloxRemote::Utf8ToHstring(dev.name.empty() ? dev.device_id : dev.name));
        hostName.FontSize(15);
        hostName.FontWeight(winrt::Microsoft::UI::Text::FontWeights::SemiBold());
        hostName.TextTrimming(TextTrimming::CharacterEllipsis);
        hostName.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
        nameRow.Children().Append(hostName);

        winrt::Microsoft::UI::Xaml::Shapes::Ellipse statusDot;
        statusDot.Width(7);
        statusDot.Height(7);
        statusDot.VerticalAlignment(VerticalAlignment::Center);
        statusDot.Fill(::VeloxRemote::SurfaceKit::ThemeBrush(
            *this, dev.online ? L"VeloxSuccessBrush" : L"VeloxTextTertiaryBrush"));
        nameRow.Children().Append(statusDot);
        titleCol.Children().Append(nameRow);

        // Plain tabular Device ID + subtle plain capability hint (no rainbow badges)
        std::string groupedId = velox::bridge::VxCoreBridge::format_grouped_digits(dev.device_id, 3);
        std::string subLine = groupedId;
        if (dev.capabilities.max_width >= 3840)
        {
            subLine += " · 4K " + std::to_string(dev.capabilities.max_hz) + "Hz";
        }
        else if (dev.capabilities.max_hz >= 120)
        {
            subLine += " · " + std::to_string(dev.capabilities.max_hz) + "Hz";
        }

        TextBlock idText;
        idText.Text(::VeloxRemote::Utf8ToHstring(subLine));
        idText.FontFamily(winrt::Microsoft::UI::Xaml::Media::FontFamily(L"Cascadia Mono, Consolas"));
        idText.FontSize(12);
        Typography::SetNumeralAlignment(idText, FontNumeralAlignment::Tabular);
        idText.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextSecondaryBrush"));
        titleCol.Children().Append(idText);
        Grid::SetColumn(titleCol, 1);
        header.Children().Append(titleCol);

        // Strict max-1 restrained soft StatusBadge
        winrt::hstring badgeText = VXL(L"局域网", L"LAN");
        auto badgeTone = ::VeloxRemote::SurfaceKit::BadgeTone::Success;
        if (dev.trusted)
        {
            badgeText = VXL(L"已信任", L"Trusted");
            badgeTone = ::VeloxRemote::SurfaceKit::BadgeTone::Info;
        }
        else if (dev.route_hint == "ipv6")
        {
            badgeText = VXL(L"直连", L"Direct");
            badgeTone = ::VeloxRemote::SurfaceKit::BadgeTone::Info;
        }
        else if (dev.route_hint == "p2p")
        {
            badgeText = VXL(L"点对点", L"P2P");
            badgeTone = ::VeloxRemote::SurfaceKit::BadgeTone::Neutral;
        }
        else if (dev.route_hint == "relay")
        {
            badgeText = VXL(L"中继", L"Relay");
            badgeTone = ::VeloxRemote::SurfaceKit::BadgeTone::Warning;
        }
        auto badge = ::VeloxRemote::SurfaceKit::MakeStatusBadge(*this, badgeText, badgeTone, true);
        badge.VerticalAlignment(VerticalAlignment::Top);
        Grid::SetColumn(badge, 2);
        header.Children().Append(badge);

        root.Children().Append(header);

        // 2. Action Row: Primary/Secondary Capsule CTA + 2 CircleIconButtons
        Grid actions;
        actions.ColumnSpacing(8);
        ColumnDefinition a0; a0.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
        ColumnDefinition a1; a1.Width(GridLengthHelper::Auto());
        ColumnDefinition a2; a2.Width(GridLengthHelper::Auto());
        actions.ColumnDefinitions().Append(a0);
        actions.ColumnDefinitions().Append(a1);
        actions.ColumnDefinitions().Append(a2);

        auto connectBtn = dev.online
            ? ::VeloxRemote::SurfaceKit::MakePrimaryCapsuleButton(VXL(L"连接", L"Connect"), 34.0)
            : ::VeloxRemote::SurfaceKit::MakeSecondaryCapsuleButton(VXL(L"连接", L"Connect"), 34.0);
        connectBtn.HorizontalAlignment(HorizontalAlignment::Stretch);
        connectBtn.Click([this, dev](IInspectable const&, RoutedEventArgs const&) {
            if (dev.trusted)
            {
                std::string target = !dev.device_id.empty()
                    ? dev.device_id
                    : (dev.addresses.empty() ? std::string{} : dev.addresses.front());
                ::VeloxRemote::VeloxAppState::Instance().ConnectToPeerAsync(target, "", dev.name);
            }
            else
            {
                PromptPinAndConnectAsync(dev);
            }
        });
        Grid::SetColumn(connectBtn, 0);
        actions.Children().Append(connectBtn);

        auto filesBtn = ::VeloxRemote::SurfaceKit::MakeCircleIconButton(
            L"\uE8B7", VXL(L"文件传输", L"File Transfer"), 34.0);
        filesBtn.Click([](IInspectable const&, RoutedEventArgs const&) {
            ::VeloxRemote::VeloxAppState::Instance().RequestNavigateTab("files");
        });
        Grid::SetColumn(filesBtn, 1);
        actions.Children().Append(filesBtn);

        auto moreBtn = ::VeloxRemote::SurfaceKit::MakeCircleIconButton(
            L"\uE712", VXL(L"更多", L"More"), 34.0);

        MenuFlyout menu;

        // 1. Wake-on-LAN (shown when host advertises a MAC address)
        if (!dev.mac_addrs.empty())
        {
            MenuFlyoutItem wolItem;
            wolItem.Text(VXL(L"远程开机", L"Wake Device"));
            wolItem.Click([mac = dev.mac_addrs.front(), peerId = dev.device_id](IInspectable const&, RoutedEventArgs const&) {
                ::VeloxRemote::VeloxAppState::Instance().SendWakeOnLan(mac, peerId);
            });
            menu.Items().Append(wolItem);
        }

        // 2. Trust / Revoke Trust
        MenuFlyoutItem trustItem;
        trustItem.Text(dev.trusted
            ? VXL(L"取消信任", L"Revoke Trust")
            : VXL(L"免密信任", L"Trust Device"));
        trustItem.Click([this, dev](IInspectable const&, RoutedEventArgs const&) {
            if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
            {
                bridge->trust_device(dev.device_id, !dev.trusted);
                RefreshDiscoveredDevices();
            }
        });
        menu.Items().Append(trustItem);

        // 3. File Transfer
        MenuFlyoutItem filesItem;
        filesItem.Text(VXL(L"文件传输", L"File Transfer"));
        filesItem.Click([](IInspectable const&, RoutedEventArgs const&) {
            ::VeloxRemote::VeloxAppState::Instance().RequestNavigateTab("files");
        });
        menu.Items().Append(filesItem);

        // 4. Copy Device ID
        MenuFlyoutItem copyItem;
        copyItem.Text(VXL(L"复制设备码", L"Copy Device ID"));
        copyItem.Click([dev](IInspectable const&, RoutedEventArgs const&) {
            DataPackage pkg;
            pkg.SetText(::VeloxRemote::Utf8ToHstring(dev.device_id));
            Clipboard::SetContent(pkg);
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"已复制设备码", L"Device ID copied"), false);
        });
        menu.Items().Append(copyItem);

        // 5. Separator + Destructive Remove Device
        menu.Items().Append(MenuFlyoutSeparator{});
        MenuFlyoutItem removeItem;
        removeItem.Text(VXL(L"移除设备", L"Remove Device"));
        removeItem.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxDangerBrush"));
        removeItem.Click([this, dev](IInspectable const&, RoutedEventArgs const&) {
            if (dev.trusted)
            {
                if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
                {
                    bridge->trust_device(dev.device_id, false);
                }
            }
            ::VeloxRemote::VeloxAppState::Instance().HideRemovedDevice(dev.device_id);
            RebuildDeviceGrid();
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"已从列表移除设备", L"Device removed from list"), false);
        });
        menu.Items().Append(removeItem);

        moreBtn.Flyout(menu);
        Grid::SetColumn(moreBtn, 2);
        actions.Children().Append(moreBtn);

        root.Children().Append(actions);
        card.Child(root);
        return card;
    }

    winrt::fire_and_forget LobbyPage::PromptPinAndConnectAsync(velox::bridge::DiscoveredDevice dev)
    {
        auto lifetime = get_strong();

        ContentDialog dialog;
        dialog.XamlRoot(this->XamlRoot());
        dialog.Title(box_value(VXL(L"输入验证码", L"Enter Verification Code")));
        dialog.PrimaryButtonText(VXL(L"连接", L"Connect"));
        dialog.CloseButtonText(VXL(L"取消", L"Cancel"));
        dialog.DefaultButton(ContentDialogButton::Primary);

        TextBox pinBox;
        pinBox.PlaceholderText(VXL(L"6 位验证码", L"6-digit code"));
        pinBox.MaxLength(7);
        pinBox.FontFamily(winrt::Microsoft::UI::Xaml::Media::FontFamily(L"Cascadia Mono, Consolas"));
        Typography::SetNumeralAlignment(pinBox, FontNumeralAlignment::Tabular);
        dialog.Content(pinBox);

        auto result = co_await dialog.ShowAsync();
        if (result == ContentDialogResult::Primary)
        {
            std::string pin = StripWhitespace(::VeloxRemote::HstringToUtf8(pinBox.Text()));
            std::string target = !dev.device_id.empty()
                ? dev.device_id
                : (dev.addresses.empty() ? std::string{} : dev.addresses.front());
            ::VeloxRemote::VeloxAppState::Instance().ConnectToPeerAsync(target, pin, dev.name);
            lifetime->UpdateConnectButtonVisual();
        }
    }
}
