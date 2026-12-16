#include "pch.h"
#include "resource.h"
#include "SecondaryMonitorWindow.xaml.h"
#if __has_include("SecondaryMonitorWindow.g.cpp")
#include "SecondaryMonitorWindow.g.cpp"
#endif

#include "VeloxAppState.h"
#include "VeloxLocalize.h"

using namespace winrt;
using namespace winrt::Microsoft::UI;
using namespace winrt::Microsoft::UI::Input;
using namespace winrt::Microsoft::UI::Windowing;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Input;

namespace winrt::VeloxRemote::implementation
{
    SecondaryMonitorWindow::SecondaryMonitorWindow(uint32_t monitorIndex, winrt::hstring const& monitorTitle)
        : monitor_index_(monitorIndex)
    {
        InitializeComponent();
        ConfigureChrome();
        UpdateMonitorTitle(monitorTitle);

        Closed([this](IInspectable const&, WindowEventArgs const&) {
            closing_ = true;
            if (renderer_attached_)
            {
                renderer_attached_ = false;
                ::VeloxRemote::VeloxAppState::Instance().DetachSecondarySwapChainPanel();
            }
        });
    }

    SecondaryMonitorWindow::~SecondaryMonitorWindow()
    {
        if (renderer_attached_)
        {
            renderer_attached_ = false;
            ::VeloxRemote::VeloxAppState::Instance().DetachSecondarySwapChainPanel();
        }
    }

    void SecondaryMonitorWindow::ConfigureChrome()
    {
        if (auto native = this->try_as<::IWindowNative>())
        {
            wil::com_ptr<::IWindowNative> windowNative;
            if (SUCCEEDED(native->QueryInterface(IID_PPV_ARGS(&windowNative))) && windowNative)
            {
                windowNative->get_WindowHandle(&hwnd_);
            }
        }

        ExtendsContentIntoTitleBar(true);
        SetTitleBar(SecondaryTitleBar());

        if (hwnd_)
        {
            HINSTANCE const hInst = GetModuleHandleW(nullptr);
            icon_big_.reset(static_cast<HICON>(LoadImageW(
                hInst, MAKEINTRESOURCEW(IDI_VELOX_APP), IMAGE_ICON,
                GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR)));
            icon_small_.reset(static_cast<HICON>(LoadImageW(
                hInst, MAKEINTRESOURCEW(IDI_VELOX_APP), IMAGE_ICON,
                GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR)));
            if (icon_big_)
            {
                SendMessageW(hwnd_, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(icon_big_.get()));
            }
            if (icon_small_)
            {
                SendMessageW(hwnd_, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(icon_small_.get()));
            }

            WindowId const windowId = GetWindowIdFromWindow(hwnd_);
            if (auto appWin = AppWindow::GetFromWindowId(windowId))
            {
                appWin.Resize({ 1280, 760 });
                if (AppWindowTitleBar::IsCustomizationSupported())
                {
                    auto titleBar = appWin.TitleBar();
                    titleBar.ExtendsContentIntoTitleBar(true);
                    titleBar.ButtonBackgroundColor(Colors::Transparent());
                    titleBar.ButtonInactiveBackgroundColor(Colors::Transparent());
                }
            }
        }
    }

    void SecondaryMonitorWindow::UpdateMonitorTitle(winrt::hstring const& monitorTitle)
    {
        winrt::hstring const resolved = monitorTitle.empty()
            ? (VXL(L"副屏窗口 · 屏幕 ", L"Secondary Window · Display ") + winrt::to_hstring(monitor_index_ + 1))
            : monitorTitle;
        MonitorTitleText().Text(resolved);
        Title(L"Velox Remote — " + resolved);
    }

    void SecondaryMonitorWindow::CloseSafely()
    {
        if (closing_)
        {
            return;
        }
        closing_ = true;
        if (renderer_attached_)
        {
            renderer_attached_ = false;
            ::VeloxRemote::VeloxAppState::Instance().DetachSecondarySwapChainPanel();
        }
        Close();
    }

    void SecondaryMonitorWindow::InitializeSecondaryRendererIfReady()
    {
        if (closing_ || renderer_attached_)
        {
            return;
        }
        double const w = SecondarySwapChainPanel().ActualWidth();
        double const h = SecondarySwapChainPanel().ActualHeight();
        if (w < 16.0 || h < 16.0)
        {
            return;
        }

        float const scale = std::max(SecondarySwapChainPanel().CompositionScaleX(), 1.0f);
        uint32_t const pixelW = static_cast<uint32_t>(std::lround(w * scale));
        uint32_t const pixelH = static_cast<uint32_t>(std::lround(h * scale));
        HRESULT const hr = ::VeloxRemote::VeloxAppState::Instance().AttachSecondarySwapChainPanel(
            SecondarySwapChainPanel(), pixelW, pixelH, scale);
        if (SUCCEEDED(hr))
        {
            renderer_attached_ = true;
        }
    }

    void SecondaryMonitorWindow::OnSecondaryPanelSizeChanged(IInspectable const&, SizeChangedEventArgs const& args)
    {
        if (closing_)
        {
            return;
        }
        if (!renderer_attached_)
        {
            InitializeSecondaryRendererIfReady();
            return;
        }
        float const scale = std::max(SecondarySwapChainPanel().CompositionScaleX(), 1.0f);
        uint32_t const pixelW = static_cast<uint32_t>(std::lround(args.NewSize().Width * scale));
        uint32_t const pixelH = static_cast<uint32_t>(std::lround(args.NewSize().Height * scale));
        if (pixelW > 16 && pixelH > 16)
        {
            ::VeloxRemote::VeloxAppState::Instance().SecondaryRenderer().Resize(pixelW, pixelH, scale);
        }
    }

    void SecondaryMonitorWindow::OnSecondaryScaleChanged(SwapChainPanel const& sender, IInspectable const&)
    {
        if (closing_ || !renderer_attached_)
        {
            return;
        }
        float const scale = std::max(sender.CompositionScaleX(), 1.0f);
        uint32_t const pixelW = static_cast<uint32_t>(std::lround(sender.ActualWidth() * scale));
        uint32_t const pixelH = static_cast<uint32_t>(std::lround(sender.ActualHeight() * scale));
        if (pixelW > 16 && pixelH > 16)
        {
            ::VeloxRemote::VeloxAppState::Instance().SecondaryRenderer().Resize(pixelW, pixelH, scale);
        }
    }

    uint32_t SecondaryMonitorWindow::PointerButtonsToMask(PointerPointProperties const& props) noexcept
    {
        uint32_t mask = 0;
        if (props.IsLeftButtonPressed())   mask |= VX_MOUSE_BTN_LEFT;
        if (props.IsRightButtonPressed())  mask |= VX_MOUSE_BTN_RIGHT;
        if (props.IsMiddleButtonPressed()) mask |= VX_MOUSE_BTN_MIDDLE;
        if (props.IsXButton1Pressed())     mask |= VX_MOUSE_BTN_X1;
        if (props.IsXButton2Pressed())     mask |= VX_MOUSE_BTN_X2;
        return mask;
    }

    uint32_t SecondaryMonitorWindow::QueryModifiers() noexcept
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

    void SecondaryMonitorWindow::OnSecondaryPointerMoved(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto* bridge = state.Bridge();
        if (!bridge || closing_)
        {
            return;
        }

        auto pt = args.GetCurrentPoint(SecondarySwapChainPanel());
        float const scale = std::max(SecondarySwapChainPanel().CompositionScaleX(), 1.0f);
        float const px = static_cast<float>(pt.Position().X) * scale;
        float const py = static_cast<float>(pt.Position().Y) * scale;

        auto rect = state.SecondaryRenderer().GetVideoViewportRect();
        float nx = 0.0f;
        float ny = 0.0f;
        if (rect.width > 1.0f && rect.height > 1.0f)
        {
            nx = std::clamp((px - rect.left) / rect.width, 0.0f, 1.0f);
            ny = std::clamp((py - rect.top) / rect.height, 0.0f, 1.0f);
        }
        else
        {
            float const panelW = std::max(static_cast<float>(SecondarySwapChainPanel().ActualWidth()), 1.0f);
            float const panelH = std::max(static_cast<float>(SecondarySwapChainPanel().ActualHeight()), 1.0f);
            nx = std::clamp(static_cast<float>(pt.Position().X) / panelW, 0.0f, 1.0f);
            ny = std::clamp(static_cast<float>(pt.Position().Y) / panelH, 0.0f, 1.0f);
        }

        bridge->send_pointer(nx, ny, PointerButtonsToMask(pt.Properties()), 0.0f, 0.0f, false);
    }

    void SecondaryMonitorWindow::OnSecondaryPointerPressed(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        OnSecondaryPointerMoved(nullptr, args);
    }

    void SecondaryMonitorWindow::OnSecondaryPointerReleased(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        OnSecondaryPointerMoved(nullptr, args);
    }

    void SecondaryMonitorWindow::OnSecondaryPointerWheelChanged(IInspectable const&, PointerRoutedEventArgs const& args)
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || closing_)
        {
            return;
        }
        auto pt = args.GetCurrentPoint(SecondarySwapChainPanel());
        auto props = pt.Properties();
        float const delta = static_cast<float>(props.MouseWheelDelta()) / static_cast<float>(WHEEL_DELTA);
        float const wx = props.IsHorizontalMouseWheel() ? delta : 0.0f;
        float const wy = props.IsHorizontalMouseWheel() ? 0.0f : delta;

        float const panelW = std::max(static_cast<float>(SecondarySwapChainPanel().ActualWidth()), 1.0f);
        float const panelH = std::max(static_cast<float>(SecondarySwapChainPanel().ActualHeight()), 1.0f);
        float const nx = std::clamp(static_cast<float>(pt.Position().X) / panelW, 0.0f, 1.0f);
        float const ny = std::clamp(static_cast<float>(pt.Position().Y) / panelH, 0.0f, 1.0f);
        bridge->send_pointer(nx, ny, PointerButtonsToMask(props), wx, wy, false);
    }

    void SecondaryMonitorWindow::OnSecondaryKeyDown(IInspectable const&, KeyRoutedEventArgs const& args)
    {
        if (closing_)
        {
            return;
        }
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            bridge->send_keyboard_ex(
                VX_KEY_DOMAIN_WIN_VK,
                static_cast<uint32_t>(args.Key()),
                QueryModifiers(),
                true);
            args.Handled(true);
        }
    }

    void SecondaryMonitorWindow::OnSecondaryKeyUp(IInspectable const&, KeyRoutedEventArgs const& args)
    {
        if (closing_)
        {
            return;
        }
        if (auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge())
        {
            bridge->send_keyboard_ex(
                VX_KEY_DOMAIN_WIN_VK,
                static_cast<uint32_t>(args.Key()),
                QueryModifiers(),
                false);
            args.Handled(true);
        }
    }
}
