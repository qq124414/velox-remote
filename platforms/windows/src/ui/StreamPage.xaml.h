#pragma once

#include "StreamPage.g.h"

namespace winrt::VeloxRemote::implementation
{
    struct StreamPage : StreamPageT<StreamPage>
    {
        StreamPage();
        ~StreamPage();

        void ActivateStream(winrt::hstring const& peerDisplayName);
        void DeactivateStream();

        void OnSwapChainPanelSizeChanged(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::SizeChangedEventArgs const& args);
        void OnSwapChainCompositionScaleChanged(
            Microsoft::UI::Xaml::Controls::SwapChainPanel const& sender,
            Windows::Foundation::IInspectable const& args);

        void OnCanvasPointerMoved(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnCanvasPointerPressed(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnCanvasPointerReleased(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);
        void OnCanvasPointerWheelChanged(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::PointerRoutedEventArgs const& args);

        void OnCanvasKeyDown(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::KeyRoutedEventArgs const& args);
        void OnCanvasKeyUp(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::KeyRoutedEventArgs const& args);

        void OnStreamDragOver(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::DragEventArgs const& args);
        void OnStreamDragLeave(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::DragEventArgs const& args);
        winrt::fire_and_forget OnStreamDrop(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::DragEventArgs const& args);

    private:
        void InitializeSwapChainIfReady();
        void SetRelativeMouseCapture(bool enabled);
        void InstallRawInputHook();
        void RemoveRawInputHook() noexcept;
        void HandleRawInputMessage(HRAWINPUT rawInputHandle);
        void HandlePointerPenMessage(UINT msg, WPARAM wParam);
        void StartGamepadPolling();
        void StopGamepadPolling();
        void UpdatePinnedMiniTelemetry();

        static LRESULT CALLBACK RawInputSubclassProc(
            HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR subclassId, DWORD_PTR refData);
        static uint32_t QueryCurrentModifiers() noexcept;
        static uint32_t PointerButtonsToVxMask(Microsoft::UI::Input::PointerPointProperties const& props) noexcept;
        static uint32_t XInputButtonsToVxMask(WORD xinputButtons) noexcept;

        static constexpr UINT_PTR kRawInputSubclassId = 0x56585249; // "VXRI"

        bool stream_active_ = false;
        bool swapchain_initialized_ = false;
        uint32_t zero_fps_ticks_ = 0;
        std::atomic<bool> relative_mouse_enabled_{ false };
        bool last_host_cursor_captured_ = false;
        HWND hooked_hwnd_ = nullptr;
        uint32_t last_button_mask_ = 0;

        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer mini_hud_timer_{ nullptr };

        std::atomic<bool> gamepad_running_{ false };
        std::thread gamepad_thread_;
    };
}

namespace winrt::VeloxRemote::factory_implementation
{
    struct StreamPage : StreamPageT<StreamPage, implementation::StreamPage>
    {
    };
}
