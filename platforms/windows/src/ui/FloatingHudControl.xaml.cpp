#include "pch.h"
#include "FloatingHudControl.xaml.h"
#if __has_include("FloatingHudControl.g.cpp")
#include "FloatingHudControl.g.cpp"
#endif

#include "MotionHelpers.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"
#include "VeloxSurfaceKit.h"

using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Controls::Primitives;
using namespace winrt::Microsoft::UI::Xaml::Input;
using namespace winrt::Microsoft::UI::Xaml::Media;
using namespace winrt::Windows::Foundation::Numerics;
using namespace winrt::Windows::Storage::Pickers;

namespace winrt::VeloxRemote::implementation
{
    FloatingHudControl::FloatingHudControl()
    {
        InitializeComponent();

        winrt::Microsoft::UI::Xaml::Hosting::ElementCompositionPreview::SetIsTranslationEnabled(CollapsedPill(), true);
        ApplyLocalizedStrings();
        UpdatePresetSegmentVisuals("native");
        UpdateVoiceModeLabel();

        telemetry_timer_ = DispatcherQueue().CreateTimer();
        telemetry_timer_.Interval(std::chrono::milliseconds(250));
        telemetry_timer_.Tick([this](auto const&, auto const&) {
            UpdateTelemetryFromCore();
        });
        telemetry_timer_.Start();

        idle_fade_timer_ = DispatcherQueue().CreateTimer();
        idle_fade_timer_.Interval(std::chrono::seconds(3));
        idle_fade_timer_.IsRepeating(false);
        idle_fade_timer_.Tick([this](auto const&, auto const&) {
            if (!expanded_ && !dragging_ && !pill_hovered_)
            {
                float const idleAlpha = ::VeloxRemote::VeloxAppState::Instance().Preferences().hud_idle_opacity;
                ::VeloxRemote::Motion::AnimateOpacity(CollapsedPill(), idleAlpha, ::VeloxRemote::Motion::Presets::TelemetryTick);
            }
        });
        idle_fade_timer_.Start();

        Unloaded([this](IInspectable const&, RoutedEventArgs const&) {
            if (telemetry_timer_) telemetry_timer_.Stop();
            if (idle_fade_timer_) idle_fade_timer_.Stop();
        });
    }

    FloatingHudControl::~FloatingHudControl()
    {
        if (telemetry_timer_) telemetry_timer_.Stop();
        if (idle_fade_timer_) idle_fade_timer_.Stop();
    }

    void FloatingHudControl::ApplyLocalizedStrings()
    {
        ReconnectingBannerText().Text(VXL(L"网络波动，正在重新连接…", L"Reconnecting…"));
        TeleEncLabel().Text(VXL(L"编码", L"Enc"));
        TeleDecLabel().Text(VXL(L"解码", L"Dec"));
        TeleRttLabel().Text(VXL(L"延迟", L"RTT"));
        TeleMbpsLabel().Text(VXL(L"码率", L"Bitrate"));
        TeleLossLabel().Text(VXL(L"丢包", L"Loss"));

        DisplaySectionLabel().Text(VXL(L"画面", L"Display"));
        PresetNativeButton().Content(box_value(VXL(L"自适应", L"Auto")));
        Preset4k120Button().Content(box_value(L"4K 120"));
        Preset2k170Button().Content(box_value(L"2K 170"));
        Preset1080p60Button().Content(box_value(L"1080P"));

        Yuv444Toggle().Content(box_value(VXL(L"真彩 4:4:4", L"4:4:4 Color")));
        HdrToggle().Content(box_value(L"HDR"));
        VirtualDisplayToggle().Content(box_value(VXL(L"虚拟扩展屏", L"Virtual Display")));
        PrivacyBlankToggle().Content(box_value(VXL(L"防窥锁屏", L"Privacy Blank")));

        InputSectionLabel().Text(VXL(L"操控", L"Input"));
        SwapCmdCtrlToggle().Content(box_value(VXL(L"Cmd↔Ctrl 智能映射", L"Smart Cmd↔Ctrl")));
        AutoMouseLockToggle().Content(box_value(VXL(L"自动游戏鼠标锁定", L"Auto Game Mouse Lock")));
        RelativeMouseToggle().Content(box_value(VXL(L"手动锁定游戏鼠标", L"Manual Mouse Lock")));

        ToolsSectionLabel().Text(VXL(L"工具", L"Tools"));
        ScreenshotButton().Content(box_value(VXL(L"截图", L"Screenshot")));
        RecordButtonLabel().Text(recording_active_ ? VXL(L"停止录屏", L"Stop Rec") : VXL(L"录屏", L"Record"));
        UpdateVoiceModeLabel();

        PowerMenuButton().Content(box_value(VXL(L"远程电源", L"Power")));
        PowerLockItem().Text(VXL(L"锁屏", L"Lock Screen"));
        PowerSleepItem().Text(VXL(L"休眠", L"Sleep"));
        PowerRebootItem().Text(VXL(L"重启", L"Restart"));
        PowerShutdownItem().Text(VXL(L"关机", L"Shut Down"));

        SyncClipboardButton().Content(box_value(VXL(L"同步剪贴板", L"Clipboard")));
        SendFileButton().Content(box_value(VXL(L"发送文件", L"Send File")));
        RequestIdrButton().Content(box_value(VXL(L"刷新画面", L"Refresh")));
        DisconnectButton().Content(box_value(VXL(L"断开连接", L"Disconnect")));

        ToolTipService::SetToolTip(PinMiniHudToggle(), box_value(VXL(L"置顶监控条", L"Pin telemetry bar")));
        ToolTipService::SetToolTip(PipButton(), box_value(VXL(L"小窗模式", L"Picture-in-Picture")));
        ToolTipService::SetToolTip(FullscreenButton(), box_value(VXL(L"切换全屏", L"Toggle fullscreen")));
        ToolTipService::SetToolTip(CollapseDrawerButton(), box_value(VXL(L"收起", L"Collapse")));
        ToolTipService::SetToolTip(PopOutMonitorButton(), box_value(VXL(L"在副屏窗口打开", L"Secondary display window")));
        ToolTipService::SetToolTip(PillPrivacyShield(), box_value(VXL(L"防窥锁屏已开启", L"Privacy blank active")));
    }

    void FloatingHudControl::UpdatePresetSegmentVisuals(std::string_view activePreset)
    {
        active_preset_ = std::string(activePreset);
        auto styleSeg = [this](Button const& btn, bool active) {
            btn.Background(active
                ? ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxBgElevatedBrush")
                : SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            btn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, active ? L"VeloxTextPrimaryBrush" : L"VeloxTextSecondaryBrush"));
            btn.BorderBrush(active
                ? ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxGlassBorderBrush")
                : SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            btn.BorderThickness(active ? Thickness{ 1, 1, 1, 1 } : Thickness{ 0, 0, 0, 0 });
        };

        styleSeg(PresetNativeButton(), active_preset_ == "native");
        styleSeg(Preset4k120Button(), active_preset_ == "4k120");
        styleSeg(Preset2k170Button(), active_preset_ == "2k170");
        styleSeg(Preset1080p60Button(), active_preset_ == "1080p60");
    }

    void FloatingHudControl::UpdateVoiceModeLabel()
    {
        switch (voice_mode_)
        {
        case VoiceMode::VoiceTalk:
            VoiceModeButton().Content(box_value(VXL(L"语音对讲", L"Voice")));
            VoiceModeButton().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxBlueAccentBrush"));
            break;
        case VoiceMode::Muted:
            VoiceModeButton().Content(box_value(VXL(L"静音", L"Mute")));
            VoiceModeButton().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextSecondaryBrush"));
            break;
        default:
            VoiceModeButton().Content(box_value(VXL(L"仅收听", L"Listen")));
            VoiceModeButton().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            break;
        }
    }

    void FloatingHudControl::SetPeerInfo(winrt::hstring const& peerName, uint32_t connectionState)
    {
        DrawerPeerNameText().Text(peerName.empty() ? VXL(L"远程设备", L"Remote Device") : peerName);
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto const prefs = state.Preferences();
        PinMiniHudToggle().IsChecked(prefs.pin_mini_hud_default || state.IsMiniHudPinned());
        SwapCmdCtrlToggle().IsChecked(prefs.auto_swap_cmd_ctrl);
        AutoMouseLockToggle().IsChecked(prefs.auto_mouse_lock);
        last_monitors_json_.clear();
        UpdateRouteBadge(connectionState);
        UpdateTelemetryFromCore();
    }

    void FloatingHudControl::SetExpanded(bool expanded)
    {
        if (expanded_ == expanded)
        {
            return;
        }
        expanded_ = expanded;

        if (expanded_)
        {
            DrawerDismissScrim().Visibility(Visibility::Visible);
            ExpandedDrawer().Visibility(Visibility::Visible);
            CollapsedPill().Visibility(Visibility::Collapsed);

            ::VeloxRemote::Motion::AnimateScale(ExpandedDrawer(), 1.0f, ::VeloxRemote::Motion::Presets::Drawer, 0.90f);
            ::VeloxRemote::Motion::AnimateOpacity(ExpandedDrawer(), 1.0f, ::VeloxRemote::Motion::Presets::Drawer);
            UpdateTelemetryFromCore();
        }
        else
        {
            DrawerDismissScrim().Visibility(Visibility::Collapsed);
            ExpandedDrawer().Visibility(Visibility::Collapsed);
            CollapsedPill().Visibility(Visibility::Visible);

            ::VeloxRemote::Motion::AnimateScale(CollapsedPill(), 1.0f, ::VeloxRemote::Motion::Presets::Drawer, 0.92f);
            ::VeloxRemote::Motion::AnimateOpacity(CollapsedPill(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
            ResetIdleFadeTimer();
        }
    }

    void FloatingHudControl::OnHudOverlaySizeChanged(IInspectable const&, SizeChangedEventArgs const& args)
    {
        float const w = static_cast<float>(args.NewSize().Width);
        if (w < 120.0f)
        {
            return;
        }
        if (!pill_positioned_)
        {
            pill_positioned_ = true;
            float const pillW = std::max(static_cast<float>(CollapsedPill().ActualWidth()), 120.0f);
            pill_pos_ = { (w - pillW) * 0.5f, 14.0f, 0.0f };
            ::VeloxRemote::Motion::AnimateTranslation(CollapsedPill(), pill_pos_, ::VeloxRemote::Motion::Presets::DockSnap);
        }
        else
        {
            SnapPillToNearestEdge({ 0.0f, 0.0f, 0.0f });
        }
    }

    void FloatingHudControl::OnDismissScrimPressed(IInspectable const&, PointerRoutedEventArgs const&)
    {
        SetExpanded(false);
    }

    void FloatingHudControl::ResetIdleFadeTimer()
    {
        if (idle_fade_timer_)
        {
            idle_fade_timer_.Stop();
            idle_fade_timer_.Start();
        }
    }

    void FloatingHudControl::OnPillPointerEntered(IInspectable const&, PointerRoutedEventArgs const&)
    {
        pill_hovered_ = true;
        ::VeloxRemote::Motion::AnimateOpacity(CollapsedPill(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(CollapsedPill(), 1.02f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void FloatingHudControl::OnPillPointerExited(IInspectable const&, PointerRoutedEventArgs const&)
    {
        pill_hovered_ = false;
        ::VeloxRemote::Motion::AnimateScale(CollapsedPill(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        ResetIdleFadeTimer();
    }

    void FloatingHudControl::OnPillPointerPressed(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        dragging_ = true;
        drag_moved_ = false;
        pointer_velocity_ = { 0.0f, 0.0f, 0.0f };
        CollapsedPill().CapturePointer(args.Pointer());
        drag_start_root_ = args.GetCurrentPoint(HudOverlayRoot()).Position();
        last_pointer_root_ = drag_start_root_;
        last_pointer_time_ = std::chrono::steady_clock::now();
        drag_start_pill_ = pill_pos_;
        ::VeloxRemote::Motion::AnimateOpacity(CollapsedPill(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        args.Handled(true);
    }

    void FloatingHudControl::OnPillPointerMoved(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        if (!dragging_)
        {
            return;
        }
        auto const now = std::chrono::steady_clock::now();
        auto const cur = args.GetCurrentPoint(HudOverlayRoot()).Position();
        float const dxTotal = static_cast<float>(cur.X - drag_start_root_.X);
        float const dyTotal = static_cast<float>(cur.Y - drag_start_root_.Y);
        if (std::hypot(dxTotal, dyTotal) > 6.0f)
        {
            drag_moved_ = true;
        }

        double const dt = std::chrono::duration<double>(now - last_pointer_time_).count();
        if (dt > 0.001)
        {
            pointer_velocity_ = {
                static_cast<float>((cur.X - last_pointer_root_.X) / dt),
                static_cast<float>((cur.Y - last_pointer_root_.Y) / dt),
                0.0f
            };
            last_pointer_root_ = cur;
            last_pointer_time_ = now;
        }

        pill_pos_ = { drag_start_pill_.x + dxTotal, drag_start_pill_.y + dyTotal, 0.0f };
        ::VeloxRemote::Motion::AnimateTranslation(CollapsedPill(), pill_pos_, ::VeloxRemote::Motion::Presets::InteractiveDrag);
        args.Handled(true);
    }

    void FloatingHudControl::OnPillPointerReleased(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        if (!dragging_)
        {
            return;
        }
        dragging_ = false;
        CollapsedPill().ReleasePointerCapture(args.Pointer());

        if (!drag_moved_)
        {
            SetExpanded(true);
        }
        else
        {
            SnapPillToNearestEdge(pointer_velocity_);
            ResetIdleFadeTimer();
        }
        args.Handled(true);
    }

    void FloatingHudControl::OnPillPointerCaptureLost(IInspectable const&, PointerRoutedEventArgs const&)
    {
        if (dragging_)
        {
            dragging_ = false;
            SnapPillToNearestEdge({ 0.0f, 0.0f, 0.0f });
            ResetIdleFadeTimer();
        }
    }

    void FloatingHudControl::SnapPillToNearestEdge(float3 releaseVelocity)
    {
        float const rootW = std::max(static_cast<float>(HudOverlayRoot().ActualWidth()), 320.0f);
        float const rootH = std::max(static_cast<float>(HudOverlayRoot().ActualHeight()), 240.0f);
        float const pillW = std::max(static_cast<float>(CollapsedPill().ActualWidth()), 120.0f);
        float const pillH = std::max(static_cast<float>(CollapsedPill().ActualHeight()), 36.0f);
        constexpr float kMargin = 14.0f;

        float const projX = std::clamp(pill_pos_.x + releaseVelocity.x * 0.08f, kMargin, rootW - pillW - kMargin);
        float const projY = std::clamp(pill_pos_.y + releaseVelocity.y * 0.08f, kMargin, rootH - pillH - kMargin);

        float const distTop = projY - kMargin;
        float const distLeft = projX - kMargin;
        float const distRight = (rootW - pillW - kMargin) - projX;

        if (distTop <= distLeft && distTop <= distRight && distTop < 140.0f)
        {
            pill_pos_ = { projX, kMargin, 0.0f };
        }
        else if (distLeft <= distRight)
        {
            pill_pos_ = { kMargin, projY, 0.0f };
        }
        else
        {
            pill_pos_ = { rootW - pillW - kMargin, projY, 0.0f };
        }

        ::VeloxRemote::Motion::AnimateTranslation(
            CollapsedPill(), pill_pos_, ::VeloxRemote::Motion::Presets::DockSnap, releaseVelocity);
    }

    void FloatingHudControl::UpdateTelemetryFromCore()
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto* bridge = state.Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }

        VxTelemetrySnapshot const t = bridge->get_telemetry();
        UpdateRouteBadge(t.connection_state);

        ReconnectingBanner().Visibility(t.reconnecting ? Visibility::Visible : Visibility::Collapsed);

        bool const recNow = state.IsRecordingMp4();
        if (recNow != recording_active_)
        {
            recording_active_ = recNow;
            RecordToggleButton().IsChecked(recNow);
            RecordButtonDot().Visibility(recNow ? Visibility::Visible : Visibility::Collapsed);
            PillRecordDot().Visibility(recNow ? Visibility::Visible : Visibility::Collapsed);
            RecordButtonLabel().Text(recNow ? VXL(L"停止录屏", L"Stop Rec") : VXL(L"录屏", L"Record"));
        }

        PillFpsText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.0f}", t.current_fps)));
        PillRttText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.0f}ms", t.network_rtt_ms)));
        PillPrivacyShield().Visibility(t.privacy_blank_on ? Visibility::Visible : Visibility::Collapsed);

        float const targetHz = t.remote_hz > 0 ? static_cast<float>(t.remote_hz) : 60.0f;
        float const fpsRatio = t.current_fps / targetHz;
        wchar_t const* fpsKey = (fpsRatio >= 0.90f)
            ? L"VeloxSuccessBrush"
            : (fpsRatio >= 0.60f ? L"VeloxWarningBrush" : L"VeloxDangerBrush");
        wchar_t const* rttKey = (t.network_rtt_ms < 15.0f)
            ? L"VeloxSuccessBrush"
            : (t.network_rtt_ms <= 45.0f ? L"VeloxWarningBrush" : L"VeloxDangerBrush");
        wchar_t const* lossKey = (t.packet_loss_pct > 3.0f)
            ? L"VeloxDangerBrush"
            : (t.packet_loss_pct > 1.0f ? L"VeloxWarningBrush" : L"VeloxTextPrimaryBrush");

        auto rttBrush = ::VeloxRemote::SurfaceKit::ThemeBrush(*this, rttKey);
        PillRttText().Foreground(rttBrush);
        PillStatusDot().Fill(t.reconnecting
            ? ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxWarningBrush")
            : rttBrush);

        TeleFpsText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.0f}", t.current_fps)));
        TeleFpsText().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, fpsKey));
        TeleEncText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f}ms", t.encode_latency_ms)));
        TeleDecText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f}ms", t.decode_latency_ms)));
        TeleRttText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f}ms", t.network_rtt_ms)));
        TeleRttText().Foreground(rttBrush);
        TeleMbpsText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f} Mbps", t.bitrate_mbps)));
        TeleLossText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f}%", t.packet_loss_pct)));
        TeleLossText().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, lossKey));
        TeleFecText().Text(winrt::to_hstring(t.fec_recovered_frames));

        Yuv444Toggle().IsChecked(t.yuv444_on);
        HdrToggle().IsChecked(t.hdr_on);
        VirtualDisplayToggle().IsChecked(t.virtual_display_on);
        PrivacyBlankToggle().IsChecked(t.privacy_blank_on);
        UpdateToggleHighlights();

        PollAndRebuildMonitors(std::max<uint32_t>(t.monitor_count, 1u), t.active_monitor);
    }

    void FloatingHudControl::UpdateRouteBadge(uint32_t connectionState)
    {
        auto tone = ::VeloxRemote::SurfaceKit::BadgeTone::Success;
        winrt::hstring label = VXL(L"局域网", L"LAN");

        switch (connectionState)
        {
        case VX_STATE_CONNECTED_IPV6:
            tone = ::VeloxRemote::SurfaceKit::BadgeTone::Info;
            label = VXL(L"直连", L"Direct");
            break;
        case VX_STATE_CONNECTED_P2P:
            tone = ::VeloxRemote::SurfaceKit::BadgeTone::Neutral;
            label = VXL(L"点对点", L"P2P");
            break;
        case VX_STATE_CONNECTED_RELAY:
            tone = ::VeloxRemote::SurfaceKit::BadgeTone::Warning;
            label = VXL(L"中继", L"Relay");
            break;
        default:
            break;
        }

        auto fgBrush = ::VeloxRemote::SurfaceKit::ThemeBrush(*this, ::VeloxRemote::SurfaceKit::BadgeForegroundKey(tone));
        auto bgBrush = ::VeloxRemote::SurfaceKit::ThemeBrush(*this, ::VeloxRemote::SurfaceKit::BadgeBackgroundKey(tone));
        DrawerRouteText().Text(label);
        DrawerRouteText().Foreground(fgBrush);
        DrawerRouteBadge().Background(bgBrush);
        DrawerConnDot().Fill(fgBrush);
    }

    void FloatingHudControl::PollAndRebuildMonitors(uint32_t monitorCount, uint32_t activeMonitor)
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }

        std::string const rawJson = bridge->poll_monitors_json();
        bool const jsonChanged = (rawJson != last_monitors_json_);
        bool const countChanged = (monitorCount != last_monitor_count_);
        bool const activeChanged = (activeMonitor != active_monitor_);

        if (!jsonChanged && !countChanged && !activeChanged)
        {
            return;
        }

        last_monitors_json_ = rawJson;
        last_monitor_count_ = monitorCount;
        active_monitor_ = activeMonitor;

        std::vector<RemoteMonitorEntry> entries;
        auto parsed = bridge->poll_monitors();
        if (!parsed.empty())
        {
            entries.reserve(parsed.size());
            for (auto const& m : parsed)
            {
                RemoteMonitorEntry e{};
                e.index = m.index;
                e.name = m.name;
                e.width = m.width;
                e.height = m.height;
                e.hz = m.hz;
                e.is_primary = m.is_primary;
                e.is_virtual = m.is_virtual;
                entries.push_back(std::move(e));
            }
        }
        else
        {
            for (uint32_t i = 0; i < monitorCount; ++i)
            {
                RemoteMonitorEntry e{};
                e.index = i;
                entries.push_back(std::move(e));
            }
        }

        cached_monitors_ = entries;
        RebuildMonitorButtons(cached_monitors_, active_monitor_);
    }

    void FloatingHudControl::RebuildMonitorButtons(std::vector<RemoteMonitorEntry> const& monitors, uint32_t activeMonitor)
    {
        MonitorSwitcherPanel().Children().Clear();

        for (auto const& mon : monitors)
        {
            bool const active = (mon.index == activeMonitor);
            winrt::hstring lbl;
            if (!mon.name.empty())
            {
                std::string shortName = mon.name;
                if (shortName.size() > 14)
                {
                    shortName.resize(13);
                    shortName += "…";
                }
                lbl = winrt::to_hstring(mon.index + 1) + L" · " + ::VeloxRemote::Utf8ToHstring(shortName);
            }
            else
            {
                lbl = VXL(L"屏幕 ", L"Display ") + winrt::to_hstring(mon.index + 1);
            }

            auto btn = ::VeloxRemote::SurfaceKit::MakeSegmentButton(*this, lbl, active);
            if (mon.width > 0 && mon.height > 0)
            {
                ToolTipService::SetToolTip(
                    btn,
                    box_value(::VeloxRemote::Utf8ToHstring(
                        std::format("{} ({}x{} @{}Hz)", mon.name.empty() ? "Display" : mon.name, mon.width, mon.height, mon.hz))));
            }
            btn.Click([this, idx = mon.index](IInspectable const&, RoutedEventArgs const&) {
                active_monitor_ = idx;
                ApplyDisplayPreset(target_width_, target_height_, target_hz_);
                RebuildMonitorButtons(cached_monitors_, active_monitor_);
            });
            MonitorSwitcherPanel().Children().Append(btn);
        }

        // Append "多屏同显" (All Displays) pill whenever remote host exposes 2+ monitors
        if (monitors.size() > 1)
        {
            bool const allActive = (activeMonitor == VX_MONITOR_ALL_COMBINED);
            auto allBtn = ::VeloxRemote::SurfaceKit::MakeSegmentButton(
                *this, VXL(L"多屏同显", L"All Displays"), allActive);
            allBtn.Click([this](IInspectable const&, RoutedEventArgs const&) {
                active_monitor_ = VX_MONITOR_ALL_COMBINED;
                ApplyDisplayPreset(0, 0, 0);
                RebuildMonitorButtons(cached_monitors_, active_monitor_);
            });
            MonitorSwitcherPanel().Children().Append(allBtn);
        }
    }

    void FloatingHudControl::UpdateToggleHighlights()
    {
        auto isOn = [](ToggleButton const& btn) noexcept {
            auto v = btn.IsChecked();
            return v && v.Value();
        };
        auto styleToggle = [&](ToggleButton const& btn, bool dangerStyle) {
            bool const active = isOn(btn);
            if (active)
            {
                btn.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, dangerStyle ? L"VeloxDangerSoftBrush" : L"VeloxBlueTintBrush"));
                btn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, dangerStyle ? L"VeloxDangerBrush" : L"VeloxBlueAccentBrush"));
                btn.BorderBrush(::VeloxRemote::SurfaceKit::ThemeBrush(*this, dangerStyle ? L"VeloxDangerBrush" : L"VeloxBlueAccentBrush"));
            }
            else
            {
                btn.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxGlassChipBrush"));
                btn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
                btn.BorderBrush(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxGlassBorderBrush"));
            }
        };

        styleToggle(Yuv444Toggle(), false);
        styleToggle(HdrToggle(), false);
        styleToggle(VirtualDisplayToggle(), false);
        styleToggle(PrivacyBlankToggle(), true);
        styleToggle(SwapCmdCtrlToggle(), false);
        styleToggle(AutoMouseLockToggle(), false);
        styleToggle(RelativeMouseToggle(), false);
        styleToggle(RecordToggleButton(), true);
    }

    void FloatingHudControl::ApplyDisplayPreset(uint32_t width, uint32_t height, uint32_t hz)
    {
        auto isOn = [](ToggleButton const& btn) noexcept {
            auto v = btn.IsChecked();
            return v && v.Value();
        };
        target_width_ = width;
        target_height_ = height;
        target_hz_ = hz;
        ::VeloxRemote::VeloxAppState::Instance().ConfigureDisplay(
            active_monitor_,
            width,
            height,
            hz,
            isOn(VirtualDisplayToggle()),
            isOn(PrivacyBlankToggle()),
            isOn(Yuv444Toggle()),
            isOn(HdrToggle()));
    }

    void FloatingHudControl::OnPinMiniHudClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto v = PinMiniHudToggle().IsChecked();
        ::VeloxRemote::VeloxAppState::Instance().RequestSetMiniHudPinned(v && v.Value());
    }

    void FloatingHudControl::OnPipClicked(IInspectable const&, RoutedEventArgs const&)
    {
        SetExpanded(false);
        ::VeloxRemote::VeloxAppState::Instance().RequestToggleCompactOverlay();
    }

    void FloatingHudControl::OnFullscreenClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().RequestToggleFullscreen();
    }

    void FloatingHudControl::OnCollapseDrawerClicked(IInspectable const&, RoutedEventArgs const&)
    {
        SetExpanded(false);
    }

    void FloatingHudControl::OnPresetNativeClicked(IInspectable const&, RoutedEventArgs const&)
    {
        DEVMODEW dm{};
        dm.dmSize = sizeof(dm);
        uint32_t w = 1920, h = 1080, hz = 60;
        if (EnumDisplaySettingsW(nullptr, ENUM_CURRENT_SETTINGS, &dm))
        {
            w = dm.dmPelsWidth;
            h = dm.dmPelsHeight;
            hz = dm.dmDisplayFrequency > 0 ? dm.dmDisplayFrequency : 60;
        }
        UpdatePresetSegmentVisuals("native");
        ApplyDisplayPreset(w, h, hz);
        ::VeloxRemote::Motion::AnimateScale(PresetNativeButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(PresetNativeButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void FloatingHudControl::OnPreset4k120Clicked(IInspectable const&, RoutedEventArgs const&)
    {
        UpdatePresetSegmentVisuals("4k120");
        ApplyDisplayPreset(3840, 2160, 120);
        ::VeloxRemote::Motion::AnimateScale(Preset4k120Button(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(Preset4k120Button(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void FloatingHudControl::OnPreset2k170Clicked(IInspectable const&, RoutedEventArgs const&)
    {
        UpdatePresetSegmentVisuals("2k170");
        ApplyDisplayPreset(2560, 1440, 170);
        ::VeloxRemote::Motion::AnimateScale(Preset2k170Button(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(Preset2k170Button(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void FloatingHudControl::OnPreset1080p60Clicked(IInspectable const&, RoutedEventArgs const&)
    {
        UpdatePresetSegmentVisuals("1080p60");
        ApplyDisplayPreset(1920, 1080, 60);
        ::VeloxRemote::Motion::AnimateScale(Preset1080p60Button(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(Preset1080p60Button(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void FloatingHudControl::OnPopOutMonitorClicked(IInspectable const&, RoutedEventArgs const&)
    {
        uint32_t targetIdx = active_monitor_;
        std::string targetTitle;
        if (cached_monitors_.size() > 1)
        {
            // Prefer opening a secondary display distinct from active_monitor_
            for (auto const& m : cached_monitors_)
            {
                if (m.index != active_monitor_)
                {
                    targetIdx = m.index;
                    targetTitle = m.name;
                    break;
                }
            }
        }
        else if (!cached_monitors_.empty())
        {
            targetIdx = cached_monitors_.front().index;
            targetTitle = cached_monitors_.front().name;
        }
        ::VeloxRemote::VeloxAppState::Instance().OpenSecondaryMonitorWindow(targetIdx, targetTitle);
    }

    void FloatingHudControl::OnDisplayFeatureToggled(IInspectable const&, RoutedEventArgs const&)
    {
        UpdateToggleHighlights();
        ApplyDisplayPreset(target_width_, target_height_, target_hz_);
    }

    void FloatingHudControl::OnSwapCmdCtrlToggled(IInspectable const&, RoutedEventArgs const&)
    {
        auto v = SwapCmdCtrlToggle().IsChecked();
        bool const enabled = v && v.Value();
        UpdateToggleHighlights();
        ::VeloxRemote::VeloxAppState::Instance().SetKeymapAutoSwap(enabled);
    }

    void FloatingHudControl::OnAutoMouseLockToggled(IInspectable const&, RoutedEventArgs const&)
    {
        auto v = AutoMouseLockToggle().IsChecked();
        bool const enabled = v && v.Value();
        UpdateToggleHighlights();
        ::VeloxRemote::VeloxAppState::Instance().SetAutoMouseLock(enabled);
    }

    void FloatingHudControl::OnRelativeMouseToggled(IInspectable const&, RoutedEventArgs const&)
    {
        auto rm = RelativeMouseToggle().IsChecked();
        bool const enabled = rm && rm.Value();
        UpdateToggleHighlights();
        ::VeloxRemote::VeloxAppState::Instance().RequestSetRelativeMouse(enabled);
        if (enabled)
        {
            SetExpanded(false);
        }
    }

    void FloatingHudControl::OnScreenshotClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().SaveScreenshotToPictures();
        ::VeloxRemote::Motion::AnimateScale(ScreenshotButton(), 0.96f, ::VeloxRemote::Motion::Presets::Snappy);
        ::VeloxRemote::Motion::AnimateScale(ScreenshotButton(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
    }

    void FloatingHudControl::OnRecordToggled(IInspectable const&, RoutedEventArgs const&)
    {
        bool const nowRecording = ::VeloxRemote::VeloxAppState::Instance().ToggleRecordingMp4();
        recording_active_ = nowRecording;
        RecordToggleButton().IsChecked(nowRecording);
        RecordButtonDot().Visibility(nowRecording ? Visibility::Visible : Visibility::Collapsed);
        PillRecordDot().Visibility(nowRecording ? Visibility::Visible : Visibility::Collapsed);
        RecordButtonLabel().Text(nowRecording ? VXL(L"停止录屏", L"Stop Rec") : VXL(L"录屏", L"Record"));
        UpdateToggleHighlights();
    }

    void FloatingHudControl::OnVoiceModeCycled(IInspectable const&, RoutedEventArgs const&)
    {
        if (voice_mode_ == VoiceMode::ListenOnly)
        {
            voice_mode_ = VoiceMode::VoiceTalk;
            ::VeloxRemote::VeloxAppState::Instance().ConfigureAudio(/*muteHostSpeakers=*/false, /*enableMicPassthrough=*/true);
        }
        else if (voice_mode_ == VoiceMode::VoiceTalk)
        {
            voice_mode_ = VoiceMode::Muted;
            ::VeloxRemote::VeloxAppState::Instance().ConfigureAudio(/*muteHostSpeakers=*/true, /*enableMicPassthrough=*/false);
        }
        else
        {
            voice_mode_ = VoiceMode::ListenOnly;
            ::VeloxRemote::VeloxAppState::Instance().ConfigureAudio(/*muteHostSpeakers=*/false, /*enableMicPassthrough=*/false);
        }
        UpdateVoiceModeLabel();
    }

    void FloatingHudControl::OnPowerLockClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().SendPowerAction(VX_POWER_LOCK);
    }

    void FloatingHudControl::OnPowerSleepClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().SendPowerAction(VX_POWER_SLEEP);
    }

    winrt::fire_and_forget FloatingHudControl::OnPowerRebootClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        co_await ConfirmAndSendPowerActionAsync(
            VX_POWER_REBOOT,
            VXL(L"确认重启远程设备", L"Restart Remote Device?"),
            VXL(L"远程计算机将立即重启，当前串流会话会暂时中断。", L"The remote computer will restart immediately and interrupt this session."));
    }

    winrt::fire_and_forget FloatingHudControl::OnPowerShutdownClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        co_await ConfirmAndSendPowerActionAsync(
            VX_POWER_SHUTDOWN,
            VXL(L"确认关闭远程设备", L"Shut Down Remote Device?"),
            VXL(L"远程计算机将立即关机，关机后需通过远程开机唤醒。", L"The remote computer will shut down immediately. You will need Wake-on-LAN to wake it."));
    }

    winrt::Windows::Foundation::IAsyncAction FloatingHudControl::ConfirmAndSendPowerActionAsync(
        uint32_t powerAction, winrt::hstring title, winrt::hstring body)
    {
        auto lifetime = get_strong();
        ContentDialog dialog;
        dialog.XamlRoot(this->XamlRoot());
        dialog.Title(box_value(title));
        dialog.Content(box_value(body));
        dialog.PrimaryButtonText(VXL(L"确认执行", L"Confirm"));
        dialog.CloseButtonText(VXL(L"取消", L"Cancel"));
        dialog.DefaultButton(ContentDialogButton::Close);

        auto result = co_await dialog.ShowAsync();
        if (result == ContentDialogResult::Primary)
        {
            ::VeloxRemote::VeloxAppState::Instance().SendPowerAction(powerAction);
        }
    }

    void FloatingHudControl::OnSyncClipboardClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().PushLocalClipboardToRemote();
    }

    winrt::fire_and_forget FloatingHudControl::OnSendFileClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        FileOpenPicker picker;
        picker.FileTypeFilter().Append(L"*");

        if (HWND hwnd = ::VeloxRemote::VeloxAppState::Instance().MainWindowHandle())
        {
            if (auto initWithWindow = picker.try_as<::IInitializeWithWindow>())
            {
                initWithWindow->Initialize(hwnd);
            }
        }

        auto file = co_await picker.PickSingleFileAsync();
        if (file)
        {
            ::VeloxRemote::VeloxAppState::Instance().SendFile(::VeloxRemote::HstringToUtf8(file.Path()));
        }
    }

    void FloatingHudControl::OnRequestIdrClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            bridge->request_keyframe();
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"已请求刷新关键帧", L"Keyframe refresh requested"), false);
        }
    }

    void FloatingHudControl::OnComboCtrlAltDelClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            std::array<uint32_t, 1> keys{ VK_DELETE };
            bridge->send_combo_keys(keys, VX_MOD_CTRL | VX_MOD_ALT);
        }
    }

    void FloatingHudControl::OnComboWinDClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            std::array<uint32_t, 1> keys{ 'D' };
            bridge->send_combo_keys(keys, VX_MOD_META);
        }
    }

    void FloatingHudControl::OnComboAltTabClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            std::array<uint32_t, 1> keys{ VK_TAB };
            bridge->send_combo_keys(keys, VX_MOD_ALT);
        }
    }

    void FloatingHudControl::OnComboEscClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            std::array<uint32_t, 1> keys{ VK_ESCAPE };
            bridge->send_combo_keys(keys, 0);
        }
    }

    void FloatingHudControl::OnDisconnectClicked(IInspectable const&, RoutedEventArgs const&)
    {
        SetExpanded(false);
        ::VeloxRemote::VeloxAppState::Instance().DisconnectSession();
    }
}
