#pragma once

#include "LobbyPage.g.h"
#include "bridge/VxCoreBridge.h"

namespace winrt::VeloxRemote::implementation
{
    struct LobbyPage : LobbyPageT<LobbyPage>
    {
        LobbyPage();
        ~LobbyPage();

        void RefreshIdentityAndDevices();
        void SetDevicesOnlyMode(bool devicesOnly);

        void OnTargetIdTextChanging(
            Microsoft::UI::Xaml::Controls::TextBox const& sender,
            Microsoft::UI::Xaml::Controls::TextBoxTextChangingEventArgs const& args);
        void OnTargetPinTextChanging(
            Microsoft::UI::Xaml::Controls::TextBox const& sender,
            Microsoft::UI::Xaml::Controls::TextBoxTextChangingEventArgs const& args);
        void OnQuickConnectKeyDown(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Input::KeyRoutedEventArgs const& args);
        void OnQuickConnectClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnLoopbackClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);

        void OnHostReadyToggled(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnCopyDeviceIdClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnTogglePinMaskClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnRefreshPinClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnApplyCustomPinClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnDriverWarningClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);

        void OnDeviceFilterChanged(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::Controls::TextChangedEventArgs const& args);
        void OnDeviceCategoryFilterClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnRefreshDevicesClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);

    private:
        void ApplyLocalizedStrings();
        void UpdateFilterSegmentVisuals();
        void LoadLocalIdentity();
        void RefreshDiscoveredDevices();
        void RebuildDeviceGrid();
        void ProbeReadinessWarningsAsync();
        void UpdateConnectButtonVisual();
        winrt::Microsoft::UI::Xaml::UIElement BuildDeviceCard(velox::bridge::DiscoveredDevice const& dev);
        winrt::fire_and_forget PromptPinAndConnectAsync(velox::bridge::DiscoveredDevice dev);

        static std::string StripWhitespace(std::string_view input);
        static bool IsAllDigits(std::string_view input);

        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer poll_timer_{ nullptr };
        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer copy_reset_timer_{ nullptr };
        std::vector<velox::bridge::DiscoveredDevice> cached_devices_;
        std::string raw_device_id_;
        std::string raw_verify_pin_;
        std::string active_category_ = "all"; // "all" | "lan" | "trusted"
        bool devices_only_mode_ = false;
        bool pin_masked_ = false;
        bool formatting_target_ = false;
        bool initializing_toggle_ = true;
    };
}

namespace winrt::VeloxRemote::factory_implementation
{
    struct LobbyPage : LobbyPageT<LobbyPage, implementation::LobbyPage>
    {
    };
}
