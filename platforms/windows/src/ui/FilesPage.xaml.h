#pragma once

#include "FilesPage.g.h"

namespace winrt::VeloxRemote::implementation
{
    struct FilesPage : FilesPageT<FilesPage>
    {
        FilesPage();
        ~FilesPage();

        void RefreshTransferState();

        void OnDropZoneDragOver(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::DragEventArgs const& args);
        void OnDropZoneDragLeave(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::DragEventArgs const& args);
        winrt::fire_and_forget OnDropZoneDrop(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::DragEventArgs const& args);

        winrt::fire_and_forget OnPickFilesClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        winrt::fire_and_forget OnChangeFolderClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnOpenFolderClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnClearHistoryClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);

        // Dual-pane local & remote directory navigation
        void OnLocalParentClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnLocalRefreshClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnRemoteParentClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnRemoteRefreshClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);
        void OnToggleQueueDrawerClicked(
            Windows::Foundation::IInspectable const& sender,
            Microsoft::UI::Xaml::RoutedEventArgs const& args);

    private:
        struct LocalEntry
        {
            std::wstring name;
            std::wstring full_path;
            bool is_dir = false;
            uint64_t size_bytes = 0;
        };

        void ApplyLocalizedStrings();
        void UpdateSessionBadge();
        void NavigateLocalDir(std::wstring const& dirPath);
        void RebuildLocalBreadcrumbs();
        void RebuildLocalList();

        void RequestRemoteDir(std::string const& remotePath);
        void PollRemoteListing();
        void RebuildRemoteBreadcrumbs();
        void RebuildRemoteList(nlohmann::json const& listing);

        void PollTransferQueue();
        void RebuildTransferQueue(nlohmann::json const& transfers);
        void SetQueueDrawerExpanded(bool expanded);

        static winrt::hstring FormatFileSize(uint64_t bytes);

        winrt::Microsoft::UI::Dispatching::DispatcherQueueTimer poll_timer_{ nullptr };
        std::wstring local_dir_;
        std::vector<LocalEntry> local_entries_;

        std::string remote_dir_;
        std::string remote_parent_;
        bool remote_requested_initial_ = false;
        uint64_t last_listing_req_id_ = 0;
        std::string last_listing_signature_;
        std::string last_transfers_signature_;
        bool queue_expanded_ = false;
        bool was_connected_ = false;
    };
}

namespace winrt::VeloxRemote::factory_implementation
{
    struct FilesPage : FilesPageT<FilesPage, implementation::FilesPage>
    {
    };
}
