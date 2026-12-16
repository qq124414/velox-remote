#include "pch.h"
#include "FilesPage.xaml.h"
#if __has_include("FilesPage.g.cpp")
#include "FilesPage.g.cpp"
#endif

#include "MotionHelpers.h"
#include "VeloxAppState.h"
#include "VeloxLocalize.h"
#include "VeloxSurfaceKit.h"

#include <shlobj_core.h>

using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using namespace winrt::Microsoft::UI::Xaml::Documents;
using namespace winrt::Microsoft::UI::Xaml::Input;
using namespace winrt::Microsoft::UI::Xaml::Media;
using namespace winrt::Windows::ApplicationModel::DataTransfer;
using namespace winrt::Windows::Storage;
using namespace winrt::Windows::Storage::Pickers;

namespace
{
    std::wstring DetectInitialLocalDir()
    {
        wil::unique_cotaskmem_string path;
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Desktop, 0, nullptr, &path)))
        {
            return std::wstring(path.get());
        }
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Profile, 0, nullptr, &path)))
        {
            return std::wstring(path.get());
        }
        return L"C:\\";
    }

    std::vector<std::pair<std::string, std::string>> SplitRemotePathBreadcrumbs(std::string const& remotePath)
    {
        std::vector<std::pair<std::string, std::string>> crumbs;
        if (remotePath.empty())
        {
            return crumbs;
        }
        bool const isPosix = (remotePath[0] == '/');
        char const sep = isPosix ? '/' : '\\';
        std::string accum;
        if (isPosix)
        {
            crumbs.emplace_back("/", "/");
            accum = "/";
        }

        size_t pos = isPosix ? 1 : 0;
        while (pos < remotePath.size())
        {
            size_t next = remotePath.find_first_of("/\\", pos);
            std::string seg = (next == std::string::npos)
                ? remotePath.substr(pos)
                : remotePath.substr(pos, next - pos);
            if (!seg.empty())
            {
                if (accum.empty())
                {
                    accum = seg;
                    if (seg.size() == 2 && seg[1] == ':')
                    {
                        accum.push_back('\\');
                    }
                }
                else
                {
                    if (accum.back() != '/' && accum.back() != '\\')
                    {
                        accum.push_back(sep);
                    }
                    accum += seg;
                }
                crumbs.emplace_back(seg, accum);
            }
            if (next == std::string::npos)
            {
                break;
            }
            pos = next + 1;
        }
        return crumbs;
    }
}

namespace winrt::VeloxRemote::implementation
{
    FilesPage::FilesPage()
    {
        InitializeComponent();
        ApplyLocalizedStrings();

        local_dir_ = DetectInitialLocalDir();
        NavigateLocalDir(local_dir_);
        RefreshTransferState();

        poll_timer_ = DispatcherQueue().CreateTimer();
        poll_timer_.Interval(std::chrono::milliseconds(400));
        poll_timer_.Tick([this](auto const&, auto const&) {
            RefreshTransferState();
        });
        poll_timer_.Start();

        Unloaded([this](IInspectable const&, RoutedEventArgs const&) {
            if (poll_timer_) poll_timer_.Stop();
        });
    }

    FilesPage::~FilesPage()
    {
        if (poll_timer_) poll_timer_.Stop();
    }

    void FilesPage::ApplyLocalizedStrings()
    {
        PageTitleText().Text(VXL(L"文件传输", L"File Transfer"));
        ReceiveDirLabelText().Text(VXL(L"接收目录", L"Save To"));
        ChangeFolderButton().Content(box_value(VXL(L"更改", L"Change")));
        OpenFolderButton().Content(box_value(VXL(L"打开", L"Open")));

        LocalPaneTitleText().Text(VXL(L"本机文件", L"Local Files"));
        PickFilesButton().Content(box_value(VXL(L"选择上传", L"Upload")));
        RemotePaneTitleText().Text(VXL(L"远程文件", L"Remote Files"));
        RemoteEmptyTitleText().Text(VXL(L"未连接远程设备", L"Not Connected"));
        RemoteEmptySubtitleText().Text(VXL(
            L"连接设备后可浏览并双向传输文件与文件夹",
            L"Connect to a device to browse and transfer files & folders"));

        QueueTitleText().Text(VXL(L"传输队列", L"Transfers"));
        ClearCompletedButton().Content(box_value(VXL(L"清空已完成", L"Clear Done")));

        ToolTipService::SetToolTip(LocalParentButton(), box_value(VXL(L"返回上级目录", L"Parent folder")));
        ToolTipService::SetToolTip(LocalRefreshButton(), box_value(VXL(L"刷新本机目录", L"Refresh local folder")));
        ToolTipService::SetToolTip(RemoteParentButton(), box_value(VXL(L"返回上级目录", L"Parent folder")));
        ToolTipService::SetToolTip(RemoteRefreshButton(), box_value(VXL(L"刷新远程目录", L"Refresh remote folder")));
        ToolTipService::SetToolTip(ToggleQueueDrawerButton(), box_value(VXL(L"展开或收起传输队列", L"Toggle transfer queue")));
    }

    winrt::hstring FilesPage::FormatFileSize(uint64_t bytes)
    {
        constexpr double kKB = 1024.0;
        constexpr double kMB = kKB * 1024.0;
        constexpr double kGB = kMB * 1024.0;
        if (bytes >= static_cast<uint64_t>(kGB))
        {
            return ::VeloxRemote::Utf8ToHstring(std::format("{:.2f} GB", static_cast<double>(bytes) / kGB));
        }
        if (bytes >= static_cast<uint64_t>(kMB))
        {
            return ::VeloxRemote::Utf8ToHstring(std::format("{:.1f} MB", static_cast<double>(bytes) / kMB));
        }
        if (bytes >= static_cast<uint64_t>(kKB))
        {
            return ::VeloxRemote::Utf8ToHstring(std::format("{:.1f} KB", static_cast<double>(bytes) / kKB));
        }
        return ::VeloxRemote::Utf8ToHstring(std::format("{} B", bytes));
    }

    void FilesPage::UpdateSessionBadge()
    {
        auto& state = ::VeloxRemote::VeloxAppState::Instance();
        auto prefs = state.Preferences();
        ReceiveDirText().Text(::VeloxRemote::Utf8ToHstring(prefs.receive_dir));

        bool const connected = state.IsClientConnected();
        std::string const peer = state.ActivePeerName();
        if (connected)
        {
            SessionTargetText().Text(VXL(L"已连接：", L"Connected: ") + ::VeloxRemote::Utf8ToHstring(peer));
            SessionTargetDot().Fill(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxSuccessBrush"));
            SessionTargetBadge().Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxSuccessSoftBrush"));
            SessionTargetText().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxSuccessBrush"));
        }
        else
        {
            SessionTargetText().Text(VXL(L"未连接远程设备", L"Not Connected"));
            SessionTargetDot().Fill(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
            SessionTargetBadge().Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxInputBgBrush"));
            SessionTargetText().Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextSecondaryBrush"));
        }

        if (connected && !was_connected_)
        {
            was_connected_ = true;
            remote_requested_initial_ = false;
            last_listing_signature_.clear();
            RemoteEmptyState().Visibility(Visibility::Collapsed);
            RemoteListScroll().Visibility(Visibility::Visible);
            RequestRemoteDir("");
        }
        else if (!connected)
        {
            was_connected_ = false;
            remote_requested_initial_ = false;
            remote_dir_.clear();
            remote_parent_.clear();
            RemoteLoadingRing().IsActive(false);
            RemoteLoadingRing().Visibility(Visibility::Collapsed);
            RemoteBreadcrumbPanel().Children().Clear();
            RemoteEntriesPanel().Children().Clear();
            RemoteListScroll().Visibility(Visibility::Collapsed);
            RemoteEmptyState().Visibility(Visibility::Visible);
        }
    }

    void FilesPage::RefreshTransferState()
    {
        UpdateSessionBadge();
        if (was_connected_)
        {
            PollRemoteListing();
        }
        PollTransferQueue();
    }

    // =========================================================================
    // LEFT PANE: Local File Explorer
    // =========================================================================
    void FilesPage::NavigateLocalDir(std::wstring const& dirPath)
    {
        local_dir_ = dirPath;
        local_entries_.clear();

        if (local_dir_.empty())
        {
            // Drive root listing (C:\, D:\, ...)
            DWORD const mask = GetLogicalDrives();
            for (int i = 0; i < 26; ++i)
            {
                if ((mask & (1u << i)) != 0)
                {
                    wchar_t letter = static_cast<wchar_t>(L'A' + i);
                    std::wstring drivePath;
                    drivePath.push_back(letter);
                    drivePath += L":\\";
                    LocalEntry e{};
                    e.name = drivePath;
                    e.full_path = drivePath;
                    e.is_dir = true;
                    local_entries_.push_back(std::move(e));
                }
            }
        }
        else
        {
            std::error_code ec;
            for (auto const& entry : std::filesystem::directory_iterator(
                     std::filesystem::path(local_dir_),
                     std::filesystem::directory_options::skip_permission_denied,
                     ec))
            {
                if (ec) break;
                LocalEntry item{};
                item.name = entry.path().filename().wstring();
                if (item.name.empty()) continue;
                item.full_path = entry.path().wstring();
                std::error_code stEc;
                item.is_dir = entry.is_directory(stEc);
                if (!item.is_dir)
                {
                    item.size_bytes = entry.file_size(stEc);
                }
                local_entries_.push_back(std::move(item));
            }

            std::sort(local_entries_.begin(), local_entries_.end(), [](LocalEntry const& a, LocalEntry const& b) {
                if (a.is_dir != b.is_dir) return a.is_dir > b.is_dir;
                return _wcsicmp(a.name.c_str(), b.name.c_str()) < 0;
            });
        }

        RebuildLocalBreadcrumbs();
        RebuildLocalList();
    }

    void FilesPage::RebuildLocalBreadcrumbs()
    {
        LocalBreadcrumbPanel().Children().Clear();

        auto addCrumb = [this](winrt::hstring const& label, std::wstring const& targetPath, bool isLast) {
            Button btn;
            btn.Content(box_value(label));
            btn.Padding({ 7, 3, 7, 3 });
            btn.MinHeight(26);
            btn.MinWidth(0);
            btn.CornerRadius({ 6, 6, 6, 6 });
            btn.Background(SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            btn.BorderThickness({ 0, 0, 0, 0 });
            btn.FontSize(12.5);
            btn.FontWeight(isLast
                ? winrt::Microsoft::UI::Text::FontWeights::SemiBold()
                : winrt::Microsoft::UI::Text::FontWeights::Normal());
            btn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, isLast ? L"VeloxTextPrimaryBrush" : L"VeloxTextSecondaryBrush"));
            btn.Click([this, targetPath](IInspectable const&, RoutedEventArgs const&) {
                NavigateLocalDir(targetPath);
            });
            LocalBreadcrumbPanel().Children().Append(btn);
        };

        auto addSep = [this]() {
            TextBlock sep;
            sep.Text(L"›");
            sep.FontSize(12);
            sep.VerticalAlignment(VerticalAlignment::Center);
            sep.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
            LocalBreadcrumbPanel().Children().Append(sep);
        };

        if (local_dir_.empty())
        {
            addCrumb(VXL(L"此电脑", L"This PC"), L"", true);
            return;
        }

        addCrumb(VXL(L"此电脑", L"This PC"), L"", false);

        std::filesystem::path cur(local_dir_);
        std::vector<std::pair<std::wstring, std::wstring>> parts;
        std::filesystem::path accum;
        for (auto const& comp : cur)
        {
            std::wstring s = comp.wstring();
            if (s == L"\\" || s == L"/") continue;
            if (accum.empty())
            {
                accum = comp;
                if (s.size() == 2 && s[1] == L':')
                {
                    accum /= L"\\";
                }
            }
            else
            {
                accum /= comp;
            }
            parts.emplace_back(s, accum.wstring());
        }

        for (size_t i = 0; i < parts.size(); ++i)
        {
            addSep();
            addCrumb(winrt::hstring(parts[i].first), parts[i].second, i + 1 == parts.size());
        }
    }

    void FilesPage::RebuildLocalList()
    {
        LocalEntriesPanel().Children().Clear();

        if (local_entries_.empty())
        {
            TextBlock emptyLbl;
            emptyLbl.Text(VXL(L"当前文件夹为空", L"Folder is empty"));
            emptyLbl.Margin({ 8, 24, 8, 24 });
            emptyLbl.HorizontalAlignment(HorizontalAlignment::Center);
            emptyLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
            LocalEntriesPanel().Children().Append(emptyLbl);
            return;
        }

        for (auto const& entry : local_entries_)
        {
            Border row;
            row.Height(44);
            row.Padding({ 8, 0, 4, 0 });
            row.BorderBrush(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxDividerBrush"));
            row.BorderThickness({ 0, 0, 0, 1 });
            row.Background(SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));

            row.PointerEntered([this, row](IInspectable const&, PointerRoutedEventArgs const&) {
                row.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardHoverBgBrush"));
            });
            row.PointerExited([row](IInspectable const&, PointerRoutedEventArgs const&) {
                row.Background(SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            });

            Grid g;
            g.ColumnSpacing(10);
            ColumnDefinition c0; c0.Width(GridLengthHelper::Auto());
            ColumnDefinition c1; c1.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
            ColumnDefinition c2; c2.Width(GridLengthHelper::Auto());
            ColumnDefinition c3; c3.Width(GridLengthHelper::Auto());
            g.ColumnDefinitions().Append(c0);
            g.ColumnDefinitions().Append(c1);
            g.ColumnDefinitions().Append(c2);
            g.ColumnDefinitions().Append(c3);

            FontIcon icon;
            icon.Glyph(entry.is_dir ? L"\uE8B7" : L"\uE8A5");
            icon.FontSize(15);
            icon.VerticalAlignment(VerticalAlignment::Center);
            icon.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, entry.is_dir ? L"VeloxBlueAccentBrush" : L"VeloxTextSecondaryBrush"));
            Grid::SetColumn(icon, 0);
            g.Children().Append(icon);

            TextBlock nameLbl;
            nameLbl.Text(winrt::hstring(entry.name));
            nameLbl.FontSize(13.5);
            nameLbl.VerticalAlignment(VerticalAlignment::Center);
            nameLbl.TextTrimming(TextTrimming::CharacterEllipsis);
            nameLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            Grid::SetColumn(nameLbl, 1);
            g.Children().Append(nameLbl);

            TextBlock sizeLbl;
            sizeLbl.Text(entry.is_dir ? VXL(L"文件夹", L"Folder") : FormatFileSize(entry.size_bytes));
            sizeLbl.FontFamily(winrt::Microsoft::UI::Xaml::Media::FontFamily(L"Cascadia Mono, Consolas"));
            sizeLbl.FontSize(11.5);
            Typography::SetNumeralAlignment(sizeLbl, FontNumeralAlignment::Tabular);
            sizeLbl.VerticalAlignment(VerticalAlignment::Center);
            sizeLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
            Grid::SetColumn(sizeLbl, 2);
            g.Children().Append(sizeLbl);

            // Push ↑ action button (supports both single files & recursive folders via vx_sync_push_path)
            auto pushBtn = ::VeloxRemote::SurfaceKit::MakeCircleIconButton(
                L"\uE898",
                VXL(L"上传到远程当前目录", L"Upload to remote folder"),
                32.0);
            pushBtn.Click([this, fullPath = entry.full_path, name = entry.name](IInspectable const&, RoutedEventArgs const&) {
                auto& state = ::VeloxRemote::VeloxAppState::Instance();
                auto* bridge = state.Bridge();
                if (!bridge || !bridge->is_valid() || !state.IsClientConnected())
                {
                    state.ShowToast(VXL(L"请先连接远程设备", L"Connect to a device first"), true);
                    return;
                }
                uint64_t tid = 0;
                int32_t const rc = bridge->sync_push_path(::VeloxRemote::WideToUtf8(fullPath), remote_dir_, &tid);
                if (rc == VX_OK)
                {
                    SetQueueDrawerExpanded(true);
                    state.ShowToast(VXL(L"已加入上传队列：", L"Queued upload: ") + winrt::hstring(name), false);
                }
                else
                {
                    state.ShowToast(VXL(L"上传启动失败", L"Failed to start upload"), true);
                }
            });
            Grid::SetColumn(pushBtn, 3);
            g.Children().Append(pushBtn);

            if (entry.is_dir)
            {
                row.Tapped([this, fullPath = entry.full_path](IInspectable const&, TappedRoutedEventArgs const&) {
                    NavigateLocalDir(fullPath);
                });
            }

            row.Child(g);
            LocalEntriesPanel().Children().Append(row);
        }
    }

    void FilesPage::OnLocalParentClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (local_dir_.empty())
        {
            return;
        }
        std::filesystem::path cur(local_dir_);
        std::filesystem::path parent = cur.parent_path();
        if (parent.empty() || parent == cur)
        {
            NavigateLocalDir(L"");
        }
        else
        {
            NavigateLocalDir(parent.wstring());
        }
    }

    void FilesPage::OnLocalRefreshClicked(IInspectable const&, RoutedEventArgs const&)
    {
        NavigateLocalDir(local_dir_);
    }

    // =========================================================================
    // RIGHT PANE: Remote File Explorer (vx_fs_request_list_dir / vx_fs_poll_listing_json)
    // =========================================================================
    void FilesPage::RequestRemoteDir(std::string const& remotePath)
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        remote_requested_initial_ = true;
        RemoteLoadingRing().IsActive(true);
        RemoteLoadingRing().Visibility(Visibility::Visible);
        bridge->fs_request_list_dir(remotePath);
    }

    void FilesPage::PollRemoteListing()
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }
        if (!remote_requested_initial_)
        {
            RequestRemoteDir(remote_dir_);
            return;
        }

        std::string const raw = bridge->fs_poll_listing_json();
        if (raw.empty() || raw == "null" || raw == last_listing_signature_)
        {
            return;
        }

        auto parsed = nlohmann::json::parse(raw, nullptr, false);
        if (parsed.is_discarded() || !parsed.is_object())
        {
            return;
        }

        last_listing_signature_ = raw;
        last_listing_req_id_ = parsed.value("req_id", static_cast<uint64_t>(0));
        remote_dir_ = parsed.value("path", "");
        remote_parent_ = (parsed.contains("parent") && parsed["parent"].is_string())
            ? parsed["parent"].get<std::string>()
            : std::string{};

        RemoteLoadingRing().IsActive(false);
        RemoteLoadingRing().Visibility(Visibility::Collapsed);

        RebuildRemoteBreadcrumbs();
        RebuildRemoteList(parsed);
    }

    void FilesPage::RebuildRemoteBreadcrumbs()
    {
        RemoteBreadcrumbPanel().Children().Clear();
        auto const crumbs = SplitRemotePathBreadcrumbs(remote_dir_);

        if (crumbs.empty())
        {
            TextBlock rootLbl;
            rootLbl.Text(VXL(L"远程根目录", L"Remote Root"));
            rootLbl.FontSize(12.5);
            rootLbl.Margin({ 8, 0, 8, 0 });
            rootLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            RemoteBreadcrumbPanel().Children().Append(rootLbl);
            return;
        }

        for (size_t i = 0; i < crumbs.size(); ++i)
        {
            if (i > 0)
            {
                TextBlock sep;
                sep.Text(L"›");
                sep.FontSize(12);
                sep.VerticalAlignment(VerticalAlignment::Center);
                sep.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
                RemoteBreadcrumbPanel().Children().Append(sep);
            }

            bool const isLast = (i + 1 == crumbs.size());
            Button btn;
            btn.Content(box_value(::VeloxRemote::Utf8ToHstring(crumbs[i].first)));
            btn.Padding({ 7, 3, 7, 3 });
            btn.MinHeight(26);
            btn.MinWidth(0);
            btn.CornerRadius({ 6, 6, 6, 6 });
            btn.Background(SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            btn.BorderThickness({ 0, 0, 0, 0 });
            btn.FontSize(12.5);
            btn.FontWeight(isLast
                ? winrt::Microsoft::UI::Text::FontWeights::SemiBold()
                : winrt::Microsoft::UI::Text::FontWeights::Normal());
            btn.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, isLast ? L"VeloxTextPrimaryBrush" : L"VeloxTextSecondaryBrush"));
            btn.Click([this, targetPath = crumbs[i].second](IInspectable const&, RoutedEventArgs const&) {
                RequestRemoteDir(targetPath);
            });
            RemoteBreadcrumbPanel().Children().Append(btn);
        }
    }

    void FilesPage::RebuildRemoteList(nlohmann::json const& listing)
    {
        RemoteEntriesPanel().Children().Clear();

        if (listing.contains("error") && listing["error"].is_string() && !listing["error"].get<std::string>().empty())
        {
            TextBlock errLbl;
            errLbl.Text(::VeloxRemote::Utf8ToHstring(listing["error"].get<std::string>()));
            errLbl.Margin({ 8, 24, 8, 24 });
            errLbl.TextWrapping(TextWrapping::Wrap);
            errLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxDangerBrush"));
            RemoteEntriesPanel().Children().Append(errLbl);
            return;
        }

        if (!listing.contains("entries") || !listing["entries"].is_array() || listing["entries"].empty())
        {
            TextBlock emptyLbl;
            emptyLbl.Text(VXL(L"远程目录为空", L"Remote folder is empty"));
            emptyLbl.Margin({ 8, 24, 8, 24 });
            emptyLbl.HorizontalAlignment(HorizontalAlignment::Center);
            emptyLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
            RemoteEntriesPanel().Children().Append(emptyLbl);
            return;
        }

        struct RemoteItem
        {
            std::string name;
            std::string path;
            bool is_dir = false;
            uint64_t size_bytes = 0;
        };
        std::vector<RemoteItem> items;
        items.reserve(listing["entries"].size());
        for (auto const& e : listing["entries"])
        {
            if (!e.is_object()) continue;
            RemoteItem ri{};
            ri.name = e.value("name", "");
            ri.path = e.value("path", "");
            ri.is_dir = e.value("is_dir", false);
            ri.size_bytes = e.value("size_bytes", static_cast<uint64_t>(0));
            if (!ri.name.empty())
            {
                items.push_back(std::move(ri));
            }
        }

        std::sort(items.begin(), items.end(), [](RemoteItem const& a, RemoteItem const& b) {
            if (a.is_dir != b.is_dir) return a.is_dir > b.is_dir;
            return a.name < b.name;
        });

        for (auto const& item : items)
        {
            Border row;
            row.Height(44);
            row.Padding({ 8, 0, 4, 0 });
            row.BorderBrush(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxDividerBrush"));
            row.BorderThickness({ 0, 0, 0, 1 });
            row.Background(SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));

            row.PointerEntered([this, row](IInspectable const&, PointerRoutedEventArgs const&) {
                row.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardHoverBgBrush"));
            });
            row.PointerExited([row](IInspectable const&, PointerRoutedEventArgs const&) {
                row.Background(SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
            });

            Grid g;
            g.ColumnSpacing(10);
            ColumnDefinition c0; c0.Width(GridLengthHelper::Auto());
            ColumnDefinition c1; c1.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
            ColumnDefinition c2; c2.Width(GridLengthHelper::Auto());
            ColumnDefinition c3; c3.Width(GridLengthHelper::Auto());
            g.ColumnDefinitions().Append(c0);
            g.ColumnDefinitions().Append(c1);
            g.ColumnDefinitions().Append(c2);
            g.ColumnDefinitions().Append(c3);

            FontIcon icon;
            icon.Glyph(item.is_dir ? L"\uE8B7" : L"\uE8A5");
            icon.FontSize(15);
            icon.VerticalAlignment(VerticalAlignment::Center);
            icon.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, item.is_dir ? L"VeloxBlueAccentBrush" : L"VeloxTextSecondaryBrush"));
            Grid::SetColumn(icon, 0);
            g.Children().Append(icon);

            TextBlock nameLbl;
            nameLbl.Text(::VeloxRemote::Utf8ToHstring(item.name));
            nameLbl.FontSize(13.5);
            nameLbl.VerticalAlignment(VerticalAlignment::Center);
            nameLbl.TextTrimming(TextTrimming::CharacterEllipsis);
            nameLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            Grid::SetColumn(nameLbl, 1);
            g.Children().Append(nameLbl);

            TextBlock sizeLbl;
            sizeLbl.Text(item.is_dir ? VXL(L"文件夹", L"Folder") : FormatFileSize(item.size_bytes));
            sizeLbl.FontFamily(winrt::Microsoft::UI::Xaml::Media::FontFamily(L"Cascadia Mono, Consolas"));
            sizeLbl.FontSize(11.5);
            Typography::SetNumeralAlignment(sizeLbl, FontNumeralAlignment::Tabular);
            sizeLbl.VerticalAlignment(VerticalAlignment::Center);
            sizeLbl.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextTertiaryBrush"));
            Grid::SetColumn(sizeLbl, 2);
            g.Children().Append(sizeLbl);

            // Pull ↓ action button (downloads file or recursive folder via vx_sync_pull_path)
            auto pullBtn = ::VeloxRemote::SurfaceKit::MakeCircleIconButton(
                L"\uE896",
                VXL(L"下载到本机当前目录", L"Download to local folder"),
                32.0);
            pullBtn.Click([this, remotePath = item.path, name = item.name](IInspectable const&, RoutedEventArgs const&) {
                auto& state = ::VeloxRemote::VeloxAppState::Instance();
                auto* bridge = state.Bridge();
                if (!bridge || !bridge->is_valid())
                {
                    return;
                }
                std::string const saveDir = local_dir_.empty()
                    ? state.Preferences().receive_dir
                    : ::VeloxRemote::WideToUtf8(local_dir_);
                uint64_t tid = 0;
                int32_t const rc = bridge->sync_pull_path(remotePath, saveDir, &tid);
                if (rc == VX_OK)
                {
                    SetQueueDrawerExpanded(true);
                    state.ShowToast(VXL(L"已加入下载队列：", L"Queued download: ") + ::VeloxRemote::Utf8ToHstring(name), false);
                }
                else
                {
                    state.ShowToast(VXL(L"下载启动失败", L"Failed to start download"), true);
                }
            });
            Grid::SetColumn(pullBtn, 3);
            g.Children().Append(pullBtn);

            if (item.is_dir)
            {
                row.Tapped([this, remotePath = item.path](IInspectable const&, TappedRoutedEventArgs const&) {
                    RequestRemoteDir(remotePath);
                });
            }

            row.Child(g);
            RemoteEntriesPanel().Children().Append(row);
        }
    }

    void FilesPage::OnRemoteParentClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (!was_connected_)
        {
            return;
        }
        RequestRemoteDir(remote_parent_);
    }

    void FilesPage::OnRemoteRefreshClicked(IInspectable const&, RoutedEventArgs const&)
    {
        if (!was_connected_)
        {
            return;
        }
        last_listing_signature_.clear();
        RequestRemoteDir(remote_dir_);
    }

    // =========================================================================
    // BOTTOM COLLAPSIBLE TRANSFER QUEUE DRAWER (vx_sync_poll_transfers_json)
    // =========================================================================
    void FilesPage::SetQueueDrawerExpanded(bool expanded)
    {
        queue_expanded_ = expanded;
        QueueListScroll().Visibility(expanded ? Visibility::Visible : Visibility::Collapsed);
        QueueDrawerChevron().Glyph(expanded ? L"\uE70D" : L"\uE70E");
        if (expanded)
        {
            ::VeloxRemote::Motion::AnimateOpacity(QueueListScroll(), 1.0f, ::VeloxRemote::Motion::Presets::Drawer);
        }
    }

    void FilesPage::OnToggleQueueDrawerClicked(IInspectable const&, RoutedEventArgs const&)
    {
        SetQueueDrawerExpanded(!queue_expanded_);
    }

    void FilesPage::PollTransferQueue()
    {
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (!bridge || !bridge->is_valid())
        {
            return;
        }

        std::string const raw = bridge->sync_poll_transfers_json();
        if (raw == last_transfers_signature_)
        {
            return;
        }

        auto parsed = nlohmann::json::parse(raw, nullptr, false);
        if (parsed.is_discarded() || !parsed.is_array())
        {
            return;
        }

        last_transfers_signature_ = raw;
        RebuildTransferQueue(parsed);
    }

    void FilesPage::RebuildTransferQueue(nlohmann::json const& transfers)
    {
        TransferQueuePanel().Children().Clear();

        uint32_t activeCount = 0;
        uint32_t doneCount = 0;
        float totalMbps = 0.0f;

        for (auto const& item : transfers)
        {
            if (!item.is_object()) continue;
            uint64_t const tid = item.value("transfer_id", static_cast<uint64_t>(0));
            std::string const dir = item.value("direction", "push");
            std::string const name = item.value("name", "");
            uint64_t const bytesDone = item.value("bytes_done", static_cast<uint64_t>(0));
            uint64_t const totalBytes = item.value("total_bytes", static_cast<uint64_t>(0));
            uint64_t const filesDone = item.value("files_done", static_cast<uint64_t>(0));
            uint64_t const totalFiles = item.value("total_files", static_cast<uint64_t>(0));
            float const progress = std::clamp(item.value("progress", 0.0f), 0.0f, 1.0f);
            float const mbps = item.value("mbps", 0.0f);
            std::string const stateStr = item.value("state", "queued");
            bool const hasBlake3 = item.contains("blake3_hex") && item["blake3_hex"].is_string() && !item["blake3_hex"].get<std::string>().empty();

            bool const isRunning = (stateStr == "running" || stateStr == "queued");
            bool const isPaused = (stateStr == "paused");
            bool const isDone = (stateStr == "completed");
            bool const isCancelled = (stateStr == "cancelled");
            bool const isFailed = (stateStr == "failed");

            if (isRunning || isPaused) ++activeCount;
            if (isRunning) totalMbps += mbps;
            if (isDone) ++doneCount;

            Border card;
            card.Padding({ 12, 10, 12, 10 });
            card.CornerRadius({ 12, 12, 12, 12 });
            card.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxInputBgBrush"));

            Grid row;
            row.ColumnSpacing(10);
            ColumnDefinition c0; c0.Width(GridLengthHelper::Auto());
            ColumnDefinition c1; c1.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
            ColumnDefinition c2; c2.Width(GridLengthHelper::Auto());
            row.ColumnDefinitions().Append(c0);
            row.ColumnDefinitions().Append(c1);
            row.ColumnDefinitions().Append(c2);

            FontIcon dirIcon;
            dirIcon.Glyph(dir == "pull" ? L"\uE896" : L"\uE898");
            dirIcon.FontSize(14);
            dirIcon.VerticalAlignment(VerticalAlignment::Center);
            dirIcon.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this, dir == "pull" ? L"VeloxSuccessBrush" : L"VeloxBlueAccentBrush"));
            Grid::SetColumn(dirIcon, 0);
            row.Children().Append(dirIcon);

            StackPanel meta;
            meta.Spacing(5);
            meta.VerticalAlignment(VerticalAlignment::Center);

            Grid topLine;
            ColumnDefinition t0; t0.Width(GridLengthHelper::FromValueAndType(1.0, GridUnitType::Star));
            ColumnDefinition t1; t1.Width(GridLengthHelper::Auto());
            topLine.ColumnDefinitions().Append(t0);
            topLine.ColumnDefinitions().Append(t1);

            TextBlock title;
            title.Text(::VeloxRemote::Utf8ToHstring(name.empty() ? "Transfer" : name));
            title.FontSize(13);
            title.FontWeight(winrt::Microsoft::UI::Text::FontWeights::SemiBold());
            title.TextTrimming(TextTrimming::CharacterEllipsis);
            title.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextPrimaryBrush"));
            Grid::SetColumn(title, 0);
            topLine.Children().Append(title);

            std::string statStr = ::VeloxRemote::WideToUtf8(FormatFileSize(bytesDone).c_str());
            if (totalBytes > 0)
            {
                statStr += " / " + ::VeloxRemote::WideToUtf8(FormatFileSize(totalBytes).c_str());
            }
            if (totalFiles > 1)
            {
                statStr += std::format(" · {}/{}", filesDone, totalFiles);
            }
            if (isRunning && mbps > 0.05f)
            {
                statStr += std::format(" · {:.1f} Mbps", mbps);
            }

            TextBlock statText;
            statText.Text(::VeloxRemote::Utf8ToHstring(statStr));
            statText.FontFamily(winrt::Microsoft::UI::Xaml::Media::FontFamily(L"Cascadia Mono, Consolas"));
            statText.FontSize(11.5);
            Typography::SetNumeralAlignment(statText, FontNumeralAlignment::Tabular);
            statText.Foreground(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxTextSecondaryBrush"));
            Grid::SetColumn(statText, 1);
            topLine.Children().Append(statText);
            meta.Children().Append(topLine);

            // Ultra-clean 3px rounded blueAccent progress bar
            Border track;
            track.Height(3);
            track.CornerRadius({ 2, 2, 2, 2 });
            track.Background(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardBorderBrush"));
            Border fill;
            fill.Height(3);
            fill.CornerRadius({ 2, 2, 2, 2 });
            fill.HorizontalAlignment(HorizontalAlignment::Stretch);
            fill.Background(::VeloxRemote::SurfaceKit::ThemeBrush(
                *this,
                isFailed ? L"VeloxDangerBrush" : (isDone ? L"VeloxSuccessBrush" : L"VeloxBlueAccentBrush")));
            ::VeloxRemote::Motion::AnimateProgressScaleX(
                fill, isDone ? 1.0f : progress, ::VeloxRemote::Motion::Presets::TelemetryTick);
            track.Child(fill);
            meta.Children().Append(track);

            Grid::SetColumn(meta, 1);
            row.Children().Append(meta);

            // Right side: Pause/Resume & Cancel CircleIconButtons OR Completed Verified Badge
            StackPanel ctrlRow;
            ctrlRow.Orientation(Orientation::Horizontal);
            ctrlRow.Spacing(6);
            ctrlRow.VerticalAlignment(VerticalAlignment::Center);

            if (isRunning || isPaused)
            {
                auto pauseResumeBtn = ::VeloxRemote::SurfaceKit::MakeCircleIconButton(
                    isPaused ? L"\uE768" : L"\uE769",
                    isPaused ? VXL(L"继续传输", L"Resume") : VXL(L"暂停传输", L"Pause"),
                    30.0);
                pauseResumeBtn.Click([tid, isPaused](IInspectable const&, RoutedEventArgs const&) {
                    if (auto* b = ::VeloxRemote::VeloxAppState::Instance().Bridge())
                    {
                        b->sync_control_transfer(tid, isPaused ? VX_TRANSFER_RESUME : VX_TRANSFER_PAUSE);
                    }
                });
                ctrlRow.Children().Append(pauseResumeBtn);

                auto cancelBtn = ::VeloxRemote::SurfaceKit::MakeCircleIconButton(
                    L"\uE711",
                    VXL(L"取消传输", L"Cancel"),
                    30.0);
                cancelBtn.Click([tid](IInspectable const&, RoutedEventArgs const&) {
                    if (auto* b = ::VeloxRemote::VeloxAppState::Instance().Bridge())
                    {
                        b->sync_control_transfer(tid, VX_TRANSFER_CANCEL);
                    }
                });
                ctrlRow.Children().Append(cancelBtn);
            }
            else if (isDone)
            {
                auto badge = ::VeloxRemote::SurfaceKit::MakeStatusBadge(
                    *this,
                    hasBlake3 ? VXL(L"已校验", L"Verified") : VXL(L"已完成", L"Done"),
                    ::VeloxRemote::SurfaceKit::BadgeTone::Success,
                    true);
                ctrlRow.Children().Append(badge);
            }
            else if (isCancelled)
            {
                auto badge = ::VeloxRemote::SurfaceKit::MakeStatusBadge(
                    *this, VXL(L"已取消", L"Cancelled"), ::VeloxRemote::SurfaceKit::BadgeTone::Neutral, true);
                ctrlRow.Children().Append(badge);
            }
            else if (isFailed)
            {
                auto badge = ::VeloxRemote::SurfaceKit::MakeStatusBadge(
                    *this, VXL(L"失败", L"Failed"), ::VeloxRemote::SurfaceKit::BadgeTone::Danger, true);
                ctrlRow.Children().Append(badge);
            }

            Grid::SetColumn(ctrlRow, 2);
            row.Children().Append(ctrlRow);
            card.Child(row);
            TransferQueuePanel().Children().Append(card);
        }

        if (activeCount == 0 && doneCount == 0 && transfers.empty())
        {
            QueueSummaryText().Text(VXL(L"暂无任务", L"No active transfers"));
            QueueAggregateSpeedText().Text(L"");
        }
        else
        {
            QueueSummaryText().Text(
                VXL(L"进行中 ", L"Active ") + winrt::to_hstring(activeCount) +
                VXL(L" · 已完成 ", L" · Done ") + winrt::to_hstring(doneCount));
            QueueAggregateSpeedText().Text(
                totalMbps > 0.05f
                    ? ::VeloxRemote::Utf8ToHstring(std::format("{:.1f} Mbps", totalMbps))
                    : L"");
        }
    }

    // =========================================================================
    // DRAG-AND-DROP, FILE PICKER & RECEIVE FOLDER CONTROLS
    // =========================================================================
    void FilesPage::OnDropZoneDragOver(IInspectable const&, DragEventArgs const& args)
    {
        if (args.DataView().Contains(StandardDataFormats::StorageItems()))
        {
            args.AcceptedOperation(DataPackageOperation::Copy);
            LocalPaneCard().BorderBrush(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxBlueAccentBrush"));
            RemotePaneCard().BorderBrush(::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxBlueAccentBrush"));
        }
    }

    void FilesPage::OnDropZoneDragLeave(IInspectable const&, DragEventArgs const&)
    {
        auto neutral = ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardBorderBrush");
        LocalPaneCard().BorderBrush(neutral);
        RemotePaneCard().BorderBrush(neutral);
    }

    winrt::fire_and_forget FilesPage::OnDropZoneDrop(IInspectable const&, DragEventArgs const& args)
    {
        auto lifetime = get_strong();
        auto neutral = ::VeloxRemote::SurfaceKit::ThemeBrush(*this, L"VeloxCardBorderBrush");
        LocalPaneCard().BorderBrush(neutral);
        RemotePaneCard().BorderBrush(neutral);

        if (args.DataView().Contains(StandardDataFormats::StorageItems()))
        {
            auto deferral = args.GetDeferral();
            try
            {
                auto items = co_await args.DataView().GetStorageItemsAsync();
                auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
                for (auto const& item : items)
                {
                    std::string const path = ::VeloxRemote::HstringToUtf8(item.Path());
                    if (!path.empty() && bridge && bridge->is_valid())
                    {
                        uint64_t tid = 0;
                        bridge->sync_push_path(path, remote_dir_, &tid);
                        SetQueueDrawerExpanded(true);
                    }
                }
                PollTransferQueue();
            }
            catch (...)
            {
            }
            deferral.Complete();
        }
    }

    winrt::fire_and_forget FilesPage::OnPickFilesClicked(IInspectable const&, RoutedEventArgs const&)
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

        auto files = co_await picker.PickMultipleFilesAsync();
        auto* bridge = ::VeloxRemote::VeloxAppState::Instance().Bridge();
        if (files && files.Size() > 0 && bridge && bridge->is_valid())
        {
            for (auto const& file : files)
            {
                uint64_t tid = 0;
                bridge->sync_push_path(::VeloxRemote::HstringToUtf8(file.Path()), remote_dir_, &tid);
            }
            SetQueueDrawerExpanded(true);
            PollTransferQueue();
        }
    }

    winrt::fire_and_forget FilesPage::OnChangeFolderClicked(IInspectable const&, RoutedEventArgs const&)
    {
        auto lifetime = get_strong();
        FolderPicker picker;
        picker.FileTypeFilter().Append(L"*");

        if (HWND hwnd = ::VeloxRemote::VeloxAppState::Instance().MainWindowHandle())
        {
            if (auto initWithWindow = picker.try_as<::IInitializeWithWindow>())
            {
                initWithWindow->Initialize(hwnd);
            }
        }

        auto folder = co_await picker.PickSingleFolderAsync();
        if (folder)
        {
            std::string const path = ::VeloxRemote::HstringToUtf8(folder.Path());
            ::VeloxRemote::VeloxAppState::Instance().SetReceiveDirectory(path);
            ReceiveDirText().Text(folder.Path());
            ::VeloxRemote::VeloxAppState::Instance().ShowToast(VXL(L"接收目录已更新", L"Receive folder updated"), false);
        }
    }

    void FilesPage::OnOpenFolderClicked(IInspectable const&, RoutedEventArgs const&)
    {
        std::wstring const dir = ::VeloxRemote::Utf8ToWide(::VeloxRemote::VeloxAppState::Instance().Preferences().receive_dir);
        if (!dir.empty())
        {
            ShellExecuteW(nullptr, L"open", dir.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
        }
    }

    void FilesPage::OnClearHistoryClicked(IInspectable const&, RoutedEventArgs const&)
    {
        ::VeloxRemote::VeloxAppState::Instance().ClearCompletedTransfers();
        last_transfers_signature_.clear();
        PollTransferQueue();
    }
}
