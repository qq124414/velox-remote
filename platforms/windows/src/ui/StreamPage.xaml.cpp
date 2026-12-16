#include "pch.h"
#include "StreamPage.xaml.h"
#if __has_include("StreamPage.g.cpp")
#include "StreamPage.g.cpp"
#endif

#include "FloatingHudControl.xaml.h"
#include "MotionHelpers.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"
#include "VeloxSurfaceKit.h"

#include <commctrl.h>
#pragma comment(lib, "comctl32.lib")

using namespace winrt;
using namespace winrt::Microsoft::UI::Input;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Input;
using namespace winrt::Microsoft::UI::Xaml::Media;
using namespace winrt::Windows::ApplicationModel::DataTransfer;
using namespace winrt::Windows::Storage;
using namespace winrt::Windows::System;

namespace winrt::VeloxRemote::implementation
{
    StreamPage::StreamPage()
    {
        InitializeComponent();

        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto weakThis = get_weak();

        state.SetMiniHudPinCallback([weakThis](bool pinned) {
            if (auto strong = weakThis.get())
            {
                strong->PinnedMiniTelemetryBadge().Visibility(
                    pinned ? Visibility::Visible : Visibility::Collapsed);
            }
        });

        state.SetRelativeMouseCallback([weakThis](bool enabled) {
            if (auto strong = weakThis.get())
            {
                strong->SetRelativeMouseCapture(enabled);
            }
        });

        RelativeMouseBannerText().Text(VXL(
            L"游戏鼠标已锁定，按 Ctrl+Alt+Shift 释放",
            L"Relative mouse locked · Press Ctrl+Alt+Shift to release"));
        DropOverlayTitleText().Text(VXL(
            L"松开鼠标以发送文件到远程设备",
            L"Drop files to send to remote device"));

        Unloaded([this](IInspectable const&, RoutedEventArgs const&) {
            DeactivateStream();
        });
    }

    StreamPage::~StreamPage()
    {
        DeactivateStream();
    }

    void StreamPage::ActivateStream(winrt::hstring const& peerDisplayName)
    {
        stream_active_ = true;
        zero_fps_ticks_ = 0;
        last_host_cursor_captured_ = false;
        auto& state = ::VeloxRemote::VeloxAppState::Instance();

        uint32_t connState = VX_STATE_CONNECTED_LAN;
        if (auto* bridge = state.Bridge())
        {
            connState = bridge->get_telemetry().connection_state;
        }
        FloatingHud().SetPeerInfo(peerDisplayName, connState);

        bool const pinByDefault = state.Preferences().pin_mini_hud_default || state.IsMiniHudPinned();
        PinnedMiniTelemetryBadge().Visibility(pinByDefault ? Visibility::Visible : Visibility::Collapsed);

        InitializeSwapChainIfReady();
        InstallRawInputHook();
        StartGamepadPolling();

        mini_hud_timer_ = DispatcherQueue().CreateTimer();
        mini_hud_timer_.Interval(std::chrono::milliseconds(250));
        mini_hud_timer_.Tick([this](auto const&, auto const&) {
            UpdatePinnedMiniTelemetry();
        });
        mini_hud_timer_.Start();

        StreamRootGrid().Focus(FocusState::Programmatic);
    }

    void StreamPage::DeactivateStream()
    {
        if (!stream_active_ && !swapchain_initialized_)
        {
            return;
        }
        stream_active_ = false;
        last_host_cursor_captured_ = false;

        if (mini_hud_timer_)
        {
            mini_hud_timer_.Stop();
        }
        SetRelativeMouseCapture(false);
        RemoveRawInputHook();
        StopGamepadPolling();

        if (swapchain_initialized_)
        {
            swapchain_initialized_ = false;
            ::VeloxRemote::VeloxAppState::Instance().DetachStreamRenderer();
        }
    }

    void StreamPage::InitializeSwapChainIfReady()
    {
        if (!stream_active_ || swapchain_initialized_)
        {
            return;
        }
        double const w = VideoSwapChainPanel().ActualWidth();
        double const h = VideoSwapChainPanel().ActualHeight();
        if (w < 16.0 || h < 16.0)
        {
            return;
        }

        float const scale = std::max(VideoSwapChainPanel().CompositionScaleX(), 1.0f);
        uint32_t const pixelW = static_cast<uint32_t>(std::lround(w * scale));
        uint32_t const pixelH = static_cast<uint32_t>(std::lround(h * scale));

        HRESULT const hr = ::VeloxRemote::VeloxAppState::Instance().AttachStreamSwapChainPanel(
            VideoSwapChainPanel(), pixelW, pixelH, scale);
        if (SUCCEEDED(hr))
        {
            swapchain_initialized_ = true;
            if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge(); bridge && bridge->is_valid())
            {
                bridge->request_keyframe();
            }
        }
    }

    void StreamPage::OnSwapChainPanelSizeChanged(IInspectable const&, SizeChangedEventArgs const& args)
    {
        if (!stream_active_)
        {
            return;
        }
        if (!swapchain_initialized_)
        {
            InitializeSwapChainIfReady();
            return;
        }

        float const scale = std::max(VideoSwapChainPanel().CompositionScaleX(), 1.0f);
        uint32_t const pixelW = static_cast<uint32_t>(std::lround(args.NewSize().Width * scale));
        uint32_t const pixelH = static_cast<uint32_t>(std::lround(args.NewSize().Height * scale));
        if (pixelW > 16 && pixelH > 16)
        {
            ::VeloxRemote::VeloxAppState::Instance().Renderer().Resize(pixelW, pixelH, scale);
        }
    }

    void StreamPage::OnSwapChainCompositionScaleChanged(SwapChainPanel const& sender, IInspectable const&)
    {
        if (!swapchain_initialized_)
        {
            return;
        }
        float const scale = std::max(sender.CompositionScaleX(), 1.0f);
        uint32_t const pixelW = static_cast<uint32_t>(std::lround(sender.ActualWidth() * scale));
        uint32_t const pixelH = static_cast<uint32_t>(std::lround(sender.ActualHeight() * scale));
        if (pixelW > 16 && pixelH > 16)
        {
            ::VeloxRemote::VeloxAppState::Instance().Renderer().Resize(pixelW, pixelH, scale);
        }
    }

    void StreamPage::SetRelativeMouseCapture(bool enabled)
    {
        if (relative_mouse_enabled_.exchange(enabled, std::memory_order_acq_rel) == enabled)
        {
            return;
        }
        RelativeMouseBanner().Visibility(enabled ? Visibility::Visible : Visibility::Collapsed);

        HWND const hwnd = ::VeloxRemote::VeloxAppState::Instance().MainWindowHandle();
        if (enabled && hwnd)
        {
            RECT rect{};
            if (GetClientRect(hwnd, &rect))
            {
                POINT tl{ rect.left, rect.top };
                POINT br{ rect.right, rect.bottom };
                ClientToScreen(hwnd, &tl);
                ClientToScreen(hwnd, &br);
                RECT clipRect{ tl.x, tl.y, br.x, br.y };
                ClipCursor(&clipRect);
            }
            ShowCursor(FALSE);
        }
        else
        {
            ClipCursor(nullptr);
            ShowCursor(TRUE);
        }
    }

    void StreamPage::InstallRawInputHook()
    {
        HWND const hwnd = ::VeloxRemote::VeloxAppState::Instance().MainWindowHandle();
        if (!hwnd || hooked_hwnd_ == hwnd)
        {
            return;
        }

        RAWINPUTDEVICE rid{};
        rid.usUsagePage = 0x01; // HID_USAGE_PAGE_GENERIC
        rid.usUsage = 0x02;     // HID_USAGE_GENERIC_MOUSE
        rid.dwFlags = 0;
        rid.hwndTarget = hwnd;
        RegisterRawInputDevices(&rid, 1, sizeof(rid));

        if (SetWindowSubclass(hwnd, &StreamPage::RawInputSubclassProc, kRawInputSubclassId, reinterpret_cast<DWORD_PTR>(this)))
        {
            hooked_hwnd_ = hwnd;
        }
    }

    void StreamPage::RemoveRawInputHook() noexcept
    {
        if (hooked_hwnd_)
        {
            RemoveWindowSubclass(hooked_hwnd_, &StreamPage::RawInputSubclassProc, kRawInputSubclassId);
            RAWINPUTDEVICE rid{};
            rid.usUsagePage = 0x01;
            rid.usUsage = 0x02;
            rid.dwFlags = RIDEV_REMOVE;
            rid.hwndTarget = nullptr;
            RegisterRawInputDevices(&rid, 1, sizeof(rid));
            hooked_hwnd_ = nullptr;
        }
    }

    LRESULT CALLBACK StreamPage::RawInputSubclassProc(
        HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR /*subclassId*/, DWORD_PTR refData)
    {
        auto* self = reinterpret_cast<StreamPage*>(refData);
        if (self)
        {
            if (msg == WM_INPUT && self->relative_mouse_enabled_.load(std::memory_order_acquire))
            {
                self->HandleRawInputMessage(reinterpret_cast<HRAWINPUT>(lParam));
            }
            else if (self->stream_active_ &&
                     (msg == WM_POINTERDOWN || msg == WM_POINTERUPDATE || msg == WM_POINTERUP || msg == WM_POINTERENTER))
            {
                self->HandlePointerPenMessage(msg, wParam);
            }
        }
        return DefSubclassProc(hwnd, msg, wParam, lParam);
    }

    void StreamPage::HandlePointerPenMessage(UINT msg, WPARAM wParam)
    {
        if (!hooked_hwnd_ || FloatingHud().IsExpanded())
        {
            return;
        }
        UINT32 const pointerId = GET_POINTERID_WPARAM(wParam);
        POINTER_INPUT_TYPE ptType = PT_POINTER;
        if (!GetPointerType(pointerId, &ptType) || ptType != PT_PEN)
        {
            return;
        }

        POINTER_PEN_INFO penInfo{};
        if (!GetPointerPenInfo(pointerId, &penInfo))
        {
            return;
        }

        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto* bridge = state.Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }

        POINT pt = penInfo.pointerInfo.ptPixelLocation;
        ScreenToClient(hooked_hwnd_, &pt);

        auto const rect = state.Renderer().GetVideoViewportRect();
        float nx = 0.0f;
        float ny = 0.0f;
        if (rect.width > 1.0f && rect.height > 1.0f)
        {
            nx = std::clamp((static_cast<float>(pt.x) - rect.left) / rect.width, 0.0f, 1.0f);
            ny = std::clamp((static_cast<float>(pt.y) - rect.top) / rect.height, 0.0f, 1.0f);
        }
        else
        {
            RECT clientRect{};
            GetClientRect(hooked_hwnd_, &clientRect);
            float const cw = std::max(static_cast<float>(clientRect.right - clientRect.left), 1.0f);
            float const ch = std::max(static_cast<float>(clientRect.bottom - clientRect.top), 1.0f);
            nx = std::clamp(static_cast<float>(pt.x) / cw, 0.0f, 1.0f);
            ny = std::clamp(static_cast<float>(pt.y) / ch, 0.0f, 1.0f);
        }

        bool const isEraser = (penInfo.penFlags & PEN_FLAG_ERASER) != 0;
        bool const inContact = (penInfo.pointerInfo.pointerFlags & POINTER_FLAG_INCONTACT) != 0;
        float const pressure = (penInfo.penMask & PEN_MASK_PRESSURE)
            ? std::clamp(static_cast<float>(penInfo.pressure) / 1024.0f, 0.0f, 1.0f)
            : (inContact ? 0.5f : 0.0f);
        float const tiltX = (penInfo.penMask & PEN_MASK_TILT_X) ? static_cast<float>(penInfo.tiltX) : 0.0f;
        float const tiltY = (penInfo.penMask & PEN_MASK_TILT_Y) ? static_cast<float>(penInfo.tiltY) : 0.0f;
        float const twist = (penInfo.penMask & PEN_MASK_ROTATION) ? static_cast<float>(penInfo.rotation) : 0.0f;

        uint32_t buttons = 0;
        if (isEraser) buttons |= VX_PEN_FLAG_ERASER;
        if (inContact) buttons |= VX_PEN_FLAG_IN_CONTACT;
        if ((penInfo.penFlags & PEN_FLAG_BARREL) != 0) buttons |= VX_PEN_FLAG_BARREL;

        uint32_t phase = VX_PEN_HOVER;
        if (msg == WM_POINTERDOWN) phase = VX_PEN_DOWN;
        else if (msg == WM_POINTERUP) phase = VX_PEN_UP;
        else if (msg == WM_POINTERUPDATE) phase = inContact ? VX_PEN_MOVE : VX_PEN_HOVER;

        bridge->send_pen(nx, ny, pressure, tiltX, tiltY, twist, buttons, phase, isEraser);
    }

    void StreamPage::HandleRawInputMessage(HRAWINPUT rawInputHandle)
    {
        UINT size = 0;
        if (GetRawInputData(rawInputHandle, RID_INPUT, nullptr, &size, sizeof(RAWINPUTHEADER)) != 0 || size == 0)
        {
            return;
        }

        std::vector<uint8_t> buffer(size);
        if (GetRawInputData(rawInputHandle, RID_INPUT, buffer.data(), &size, sizeof(RAWINPUTHEADER)) != size)
        {
            return;
        }

        auto const* raw = reinterpret_cast<RAWINPUT const*>(buffer.data());
        if (raw->header.dwType != RIM_TYPEMOUSE)
        {
            return;
        }

        auto const& m = raw->data.mouse;
        if ((m.usFlags & MOUSE_MOVE_ABSOLUTE) != 0)
        {
            return;
        }

        if (m.usButtonFlags & RI_MOUSE_LEFT_BUTTON_DOWN)   last_button_mask_ |= VX_MOUSE_BTN_LEFT;
        if (m.usButtonFlags & RI_MOUSE_LEFT_BUTTON_UP)     last_button_mask_ &= ~VX_MOUSE_BTN_LEFT;
        if (m.usButtonFlags & RI_MOUSE_RIGHT_BUTTON_DOWN)  last_button_mask_ |= VX_MOUSE_BTN_RIGHT;
        if (m.usButtonFlags & RI_MOUSE_RIGHT_BUTTON_UP)    last_button_mask_ &= ~VX_MOUSE_BTN_RIGHT;
        if (m.usButtonFlags & RI_MOUSE_MIDDLE_BUTTON_DOWN) last_button_mask_ |= VX_MOUSE_BTN_MIDDLE;
        if (m.usButtonFlags & RI_MOUSE_MIDDLE_BUTTON_UP)   last_button_mask_ &= ~VX_MOUSE_BTN_MIDDLE;
        if (m.usButtonFlags & RI_MOUSE_BUTTON_4_DOWN)      last_button_mask_ |= VX_MOUSE_BTN_X1;
        if (m.usButtonFlags & RI_MOUSE_BUTTON_4_UP)        last_button_mask_ &= ~VX_MOUSE_BTN_X1;
        if (m.usButtonFlags & RI_MOUSE_BUTTON_5_DOWN)      last_button_mask_ |= VX_MOUSE_BTN_X2;
        if (m.usButtonFlags & RI_MOUSE_BUTTON_5_UP)        last_button_mask_ &= ~VX_MOUSE_BTN_X2;

        float wheelY = 0.0f;
        float wheelX = 0.0f;
        if (m.usButtonFlags & RI_MOUSE_WHEEL)
        {
            wheelY = static_cast<float>(static_cast<SHORT>(m.usButtonData)) / static_cast<float>(WHEEL_DELTA);
        }
        if (m.usButtonFlags & RI_MOUSE_HWHEEL)
        {
            wheelX = static_cast<float>(static_cast<SHORT>(m.usButtonData)) / static_cast<float>(WHEEL_DELTA);
        }

        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            bridge->send_pointer(
                static_cast<float>(m.lLastX),
                static_cast<float>(m.lLastY),
                last_button_mask_,
                wheelX,
                wheelY,
                true);
        }
    }

    uint32_t StreamPage::PointerButtonsToVxMask(PointerPointProperties const& props) noexcept
    {
        uint32_t mask = 0;
        if (props.IsLeftButtonPressed())   mask |= VX_MOUSE_BTN_LEFT;
        if (props.IsRightButtonPressed())  mask |= VX_MOUSE_BTN_RIGHT;
        if (props.IsMiddleButtonPressed()) mask |= VX_MOUSE_BTN_MIDDLE;
        if (props.IsXButton1Pressed())     mask |= VX_MOUSE_BTN_X1;
        if (props.IsXButton2Pressed())     mask |= VX_MOUSE_BTN_X2;
        return mask;
    }

    uint32_t StreamPage::QueryCurrentModifiers() noexcept
    {
        uint32_t mods = 0;
        if ((GetKeyState(VK_SHIFT) & 0x8000) != 0)   mods |= VX_MOD_SHIFT;
        if ((GetKeyState(VK_CONTROL) & 0x8000) != 0) mods |= VX_MOD_CTRL;
        if ((GetKeyState(VK_MENU) & 0x8000) != 0)    mods |= VX_MOD_ALT;
        if ((GetKeyState(VK_LWIN) & 0x8000) != 0 || (GetKeyState(VK_RWIN) & 0x8000) != 0)
        {
            mods |= VX_MOD_META;
        }
        return mods;
    }

    void StreamPage::OnCanvasPointerMoved(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        if (!stream_active_ || relative_mouse_enabled_.load(std::memory_order_acquire) || FloatingHud().IsExpanded())
        {
            return;
        }
        if (args.Pointer().PointerDeviceType() == winrt::Microsoft::UI::Input::PointerDeviceType::Pen)
        {
            return;
        }
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto* bridge = state.Bridge();
        if (!bridge)
        {
            return;
        }

        auto pt = args.GetCurrentPoint(VideoSwapChainPanel());
        float const scale = std::max(VideoSwapChainPanel().CompositionScaleX(), 1.0f);
        float const px = static_cast<float>(pt.Position().X) * scale;
        float const py = static_cast<float>(pt.Position().Y) * scale;

        auto rect = state.Renderer().GetVideoViewportRect();
        float nx = 0.0f;
        float ny = 0.0f;
        if (rect.width > 1.0f && rect.height > 1.0f)
        {
            nx = std::clamp((px - rect.left) / rect.width, 0.0f, 1.0f);
            ny = std::clamp((py - rect.top) / rect.height, 0.0f, 1.0f);
        }
        else
        {
            float const panelW = std::max(static_cast<float>(VideoSwapChainPanel().ActualWidth()), 1.0f);
            float const panelH = std::max(static_cast<float>(VideoSwapChainPanel().ActualHeight()), 1.0f);
            nx = std::clamp(static_cast<float>(pt.Position().X) / panelW, 0.0f, 1.0f);
            ny = std::clamp(static_cast<float>(pt.Position().Y) / panelH, 0.0f, 1.0f);
        }

        last_button_mask_ = PointerButtonsToVxMask(pt.Properties());
        bridge->send_pointer(nx, ny, last_button_mask_, 0.0f, 0.0f, false);
    }

    void StreamPage::OnCanvasPointerPressed(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        if (args.Handled() || FloatingHud().IsExpanded())
        {
            return;
        }
        StreamRootGrid().Focus(FocusState::Programmatic);
        OnCanvasPointerMoved(nullptr, args);
    }

    void StreamPage::OnCanvasPointerReleased(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        if (args.Handled() || FloatingHud().IsExpanded())
        {
            return;
        }
        OnCanvasPointerMoved(nullptr, args);
    }

    void StreamPage::OnCanvasPointerWheelChanged(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        if (!stream_active_ || relative_mouse_enabled_.load(std::memory_order_acquire) || FloatingHud().IsExpanded())
        {
            return;
        }
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge)
        {
            return;
        }

        auto pt = args.GetCurrentPoint(VideoSwapChainPanel());
        auto props = pt.Properties();
        float const delta = static_cast<float>(props.MouseWheelDelta()) / static_cast<float>(WHEEL_DELTA);
        float const wx = props.IsHorizontalMouseWheel() ? delta : 0.0f;
        float const wy = props.IsHorizontalMouseWheel() ? 0.0f : delta;

        float const panelW = std::max(static_cast<float>(VideoSwapChainPanel().ActualWidth()), 1.0f);
        float const panelH = std::max(static_cast<float>(VideoSwapChainPanel().ActualHeight()), 1.0f);
        float const nx = std::clamp(static_cast<float>(pt.Position().X) / panelW, 0.0f, 1.0f);
        float const ny = std::clamp(static_cast<float>(pt.Position().Y) / panelH, 0.0f, 1.0f);
        bridge->send_pointer(nx, ny, PointerButtonsToVxMask(props), wx, wy, false);
    }

    void StreamPage::OnCanvasKeyDown(IInspectable const&, KeyRoutedEventArgs const& args)
    {
        if (!stream_active_)
        {
            return;
        }

        uint32_t const mods = QueryCurrentModifiers();

        // Ctrl+Alt+Shift releases Relative FPS Mouse lock
        if (relative_mouse_enabled_.load(std::memory_order_acquire) &&
            (mods & (VX_MOD_CTRL | VX_MOD_ALT | VX_MOD_SHIFT)) == (VX_MOD_CTRL | VX_MOD_ALT | VX_MOD_SHIFT))
        {
            SetRelativeMouseCapture(false);
            args.Handled(true);
            return;
        }

        // Escape collapses expanded Floating HUD drawer first
        if (args.Key() == VirtualKey::Escape && FloatingHud().IsExpanded())
        {
            FloatingHud().SetExpanded(false);
            args.Handled(true);
            return;
        }

        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            bridge->send_keyboard_ex(VX_KEY_DOMAIN_WIN_VK, static_cast<uint32_t>(args.Key()), mods, true);
            args.Handled(true);
        }
    }

    void StreamPage::OnCanvasKeyUp(IInspectable const&, KeyRoutedEventArgs const& args)
    {
        if (!stream_active_)
        {
            return;
        }
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            bridge->send_keyboard_ex(VX_KEY_DOMAIN_WIN_VK, static_cast<uint32_t>(args.Key()), QueryCurrentModifiers(), false);
            args.Handled(true);
        }
    }

    void StreamPage::OnStreamDragOver(IInspectable const&, DragEventArgs const& args)
    {
        if (args.DataView().Contains(StandardDataFormats::StorageItems()))
        {
            args.AcceptedOperation(DataPackageOperation::Copy);
            FileDropOverlay().Visibility(Visibility::Visible);
            ::VeloxRemote::Motion::AnimateOpacity(FileDropOverlay(), 1.0f, ::VeloxRemote::Motion::Presets::Snappy);
        }
    }

    void StreamPage::OnStreamDragLeave(IInspectable const&, DragEventArgs const&)
    {
        FileDropOverlay().Visibility(Visibility::Collapsed);
    }

    winrt::fire_and_forget StreamPage::OnStreamDrop(IInspectable const&, DragEventArgs const& args)
    {
        auto lifetime = get_strong();
        FileDropOverlay().Visibility(Visibility::Collapsed);

        if (args.DataView().Contains(StandardDataFormats::StorageItems()))
        {
            auto deferral = args.GetDeferral();
            try
            {
                auto items = co_await args.DataView().GetStorageItemsAsync();
                for (auto const& item : items)
                {
                    if (auto file = item.try_as<StorageFile>())
                    {
                        ::VeloxRemote::VeloxAppState::Instance().SendFile(::VeloxRemote::HstringToUtf8(file.Path()));
                    }
                    else if (auto folder = item.try_as<StorageFolder>())
                    {
                        ::VeloxRemote::VeloxAppState::Instance().SendFile(::VeloxRemote::HstringToUtf8(folder.Path()));
                    }
                }
            }
            catch (...)
            {
            }
            deferral.Complete();
        }
    }

    uint32_t StreamPage::XInputButtonsToVxMask(WORD b) noexcept
    {
        uint32_t out = 0;
        if (b & XINPUT_GAMEPAD_DPAD_UP)        out |= VX_GAMEPAD_DPAD_UP;
        if (b & XINPUT_GAMEPAD_DPAD_DOWN)      out |= VX_GAMEPAD_DPAD_DOWN;
        if (b & XINPUT_GAMEPAD_DPAD_LEFT)      out |= VX_GAMEPAD_DPAD_LEFT;
        if (b & XINPUT_GAMEPAD_DPAD_RIGHT)     out |= VX_GAMEPAD_DPAD_RIGHT;
        if (b & XINPUT_GAMEPAD_START)          out |= VX_GAMEPAD_START;
        if (b & XINPUT_GAMEPAD_BACK)           out |= VX_GAMEPAD_BACK;
        if (b & XINPUT_GAMEPAD_LEFT_THUMB)     out |= VX_GAMEPAD_LEFT_THUMB;
        if (b & XINPUT_GAMEPAD_RIGHT_THUMB)    out |= VX_GAMEPAD_RIGHT_THUMB;
        if (b & XINPUT_GAMEPAD_LEFT_SHOULDER)  out |= VX_GAMEPAD_LEFT_SHOULDER;
        if (b & XINPUT_GAMEPAD_RIGHT_SHOULDER) out |= VX_GAMEPAD_RIGHT_SHOULDER;
        if (b & XINPUT_GAMEPAD_A)              out |= VX_GAMEPAD_A;
        if (b & XINPUT_GAMEPAD_B)              out |= VX_GAMEPAD_B;
        if (b & XINPUT_GAMEPAD_X)              out |= VX_GAMEPAD_X;
        if (b & XINPUT_GAMEPAD_Y)              out |= VX_GAMEPAD_Y;
        return out;
    }

    void StreamPage::StartGamepadPolling()
    {
        if (gamepad_running_.exchange(true))
        {
            return;
        }
        gamepad_thread_ = std::thread([this]() {
            std::array<DWORD, XUSER_MAX_COUNT> lastPacket{};
            while (gamepad_running_.load(std::memory_order_acquire))
            {
                auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
                if (bridge && bridge->is_valid())
                {
                    for (DWORD i = 0; i < XUSER_MAX_COUNT; ++i)
                    {
                        XINPUT_STATE st{};
                        if (XInputGetState(i, &st) == ERROR_SUCCESS && st.dwPacketNumber != lastPacket[i])
                        {
                            lastPacket[i] = st.dwPacketNumber;
                            auto const& gp = st.Gamepad;
                            auto normStick = [](SHORT v) -> float {
                                return std::clamp(static_cast<float>(v) / 32767.0f, -1.0f, 1.0f);
                            };
                            bridge->send_gamepad(
                                static_cast<uint8_t>(i),
                                XInputButtonsToVxMask(gp.wButtons),
                                normStick(gp.sThumbLX),
                                normStick(gp.sThumbLY),
                                normStick(gp.sThumbRX),
                                normStick(gp.sThumbRY),
                                static_cast<float>(gp.bLeftTrigger) / 255.0f,
                                static_cast<float>(gp.bRightTrigger) / 255.0f);
                        }
                    }
                }
                Sleep(4); // 250 Hz controller polling
            }
        });
    }

    void StreamPage::StopGamepadPolling()
    {
        if (gamepad_running_.exchange(false))
        {
            if (gamepad_thread_.joinable())
            {
                gamepad_thread_.join();
            }
        }
    }

    void StreamPage::UpdatePinnedMiniTelemetry()
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto* bridge = state.Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        auto const t = bridge->get_telemetry();

        if (stream_active_ && swapchain_initialized_)
        {
            if (t.current_fps < 0.5f)
            {
                ++zero_fps_ticks_;
                if (zero_fps_ticks_ == 1u || (zero_fps_ticks_ % 3u) == 0u)
                {
                    bridge->request_keyframe();
                }
            }
            else
            {
                zero_fps_ticks_ = 0;
            }
        }

        // Auto-toggle FPS relative mouse capture when host reports game cursor capture state
        if (state.Preferences().auto_mouse_lock && !FloatingHud().IsExpanded())
        {
            if (t.host_cursor_captured != last_host_cursor_captured_)
            {
                last_host_cursor_captured_ = t.host_cursor_captured;
                SetRelativeMouseCapture(t.host_cursor_captured);
            }
        }
        else
        {
            last_host_cursor_captured_ = t.host_cursor_captured;
        }

        if (PinnedMiniTelemetryBadge().Visibility() != Visibility::Visible)
        {
            return;
        }
        PinnedFpsText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.0f} FPS", t.current_fps)));
        PinnedRttText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f}ms", t.network_rtt_ms)));
        PinnedMbpsText().Text(::VeloxRemote::Utf8ToHstring(std::format("{:.1f} Mbps", t.bitrate_mbps)));

        wchar_t const* dotKey = (t.network_rtt_ms < 15.0f)
            ? L"VeloxSuccessBrush"
            : (t.network_rtt_ms <= 45.0f ? L"VeloxWarningBrush" : L"VeloxDangerBrush");
        PinnedStatusDot().Fill(::VeloxRemote::SurfaceKit::ThemeBrush(*this, dotKey));
    }
}
