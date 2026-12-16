#pragma once

#include "SecondaryMonitorWindow.g.h"
#include "media/D3D11SwapChainRenderer.h"

namespace winrt::VeloxRemote::implementation
{
    struct SecondaryMonitorWindow : SecondaryMonitorWindowT<SecondaryMonitorWindow>
    {
        SecondaryMonitorWindow(uint32_t monitorIndex, winrt::hstring const& monitorTitle);
        ~SecondaryMonitorWindow();

        uint32_t MonitorIndex() const noexcept { return monitor_index_; }
        void UpdateMonitorTitle(winrt::hstring const& monitorTitle);
        void CloseSafely();

        void OnSecondaryPanelSizeChanged(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::SizeChangedEventArgs const& args);
        void OnSecondaryScaleChanged(
            Microsoft::UI::Xaml::Controls::SwapChainPanel const& sender,
            Windows::Foundation::IInspectable const& args);

        void OnSecondaryPointerMoved(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnSecondaryPointerPressed(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnSecondaryPointerReleased(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnSecondaryPointerWheelChanged(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnSecondaryKeyDown(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::KeyRoutedEventArgs const& args);
        void OnSecondaryKeyUp(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::KeyRoutedEventArgs const& args);

    private:
        void ConfigureChrome();
        void InitializeSecondaryRendererIfReady();
        static uint32_t QueryModifiers() noexcept;
        static uint32_t PointerButtonsToMask(Microsoft::UI::Input::PointerPointProperties const& props) noexcept;

        uint32_t monitor_index_ = 1;
        HWND hwnd_ = nullptr;
        wil::unique_hicon icon_big_;
        wil::unique_hicon icon_small_;
        bool renderer_attached_ = false;
        bool closing_ = false;
    };
}

namespace winrt::VeloxRemote::factory_implementation
{
    struct SecondaryMonitorWindow : SecondaryMonitorWindowT<SecondaryMonitorWindow, implementation::SecondaryMonitorWindow>
    {
    };
}
