#include "media/VirtualDisplayManager.h"

#include "media/DxgiCapture.h"

#include <devguid.h>
#include <setupapi.h>
#include <winioctl.h>

#include <algorithm>
#include <cwctype>
#include <sstream>

namespace velox::media {

namespace {

constexpr wchar_t kPrivacyWindowClass[] = L"VeloxPrivacyBlackoutWindowClass";

#ifndef WDA_EXCLUDEFROMCAPTURE
constexpr DWORD WDA_EXCLUDEFROMCAPTURE = 0x00000011u;
#endif

// Explicit Display class GUID (avoids MSVC LNK2001 when INITGUID is omitted)
constexpr GUID kGuidDevClassDisplay = {
    0x4d36e968, 0xe325, 0x11ce, {0xbf, 0xc1, 0x08, 0x00, 0x2b, 0xe1, 0x03, 0x18}};

// SudoVDA / Virtual-Display-Driver (IddCx) custom IOCTL definitions
constexpr DWORD kSudoVdaIoctlAttachDisplay = CTL_CODE(FILE_DEVICE_UNKNOWN, 0x801, METHOD_BUFFERED, FILE_ANY_ACCESS);
constexpr DWORD kSudoVdaIoctlDetachDisplay = CTL_CODE(FILE_DEVICE_UNKNOWN, 0x802, METHOD_BUFFERED, FILE_ANY_ACCESS);

struct SudoVdaModeRequest {
    uint32_t width;
    uint32_t height;
    uint32_t refresh_hz;
    uint32_t hdr_enabled;
};

std::wstring ToLowerWide(std::wstring_view s) {
    std::wstring out;
    out.reserve(s.size());
    for (wchar_t c : s) {
        out.push_back(static_cast<wchar_t>(std::towlower(c)));
    }
    return out;
}

std::string WideToUtf8(std::wstring_view wstr) {
    if (wstr.empty()) return {};
    const int needed =
        WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()), out.data(), needed, nullptr, nullptr);
    return out;
}

bool ContainsAnyVirtualDisplayToken(std::wstring_view text) {
    const std::wstring lower = ToLowerWide(text);
    return lower.find(L"virtual display") != std::wstring::npos ||
           lower.find(L"sudovda") != std::wstring::npos ||
           lower.find(L"mttvdd") != std::wstring::npos ||
           lower.find(L"iddsampledriver") != std::wstring::npos ||
           lower.find(L"indirect display") != std::wstring::npos ||
           lower.find(L"parsec virtual") != std::wstring::npos;
}

std::optional<uint32_t> ResolveVddDxgiMonitorIndex(std::wstring_view expected_gdi_device) {
    const auto monitors = DxgiCapture::EnumerateMonitors();
    if (!expected_gdi_device.empty()) {
        for (const auto& m : monitors) {
            if (_wcsicmp(m.device_name.c_str(), std::wstring(expected_gdi_device).c_str()) == 0) {
                return m.index;
            }
        }
    }
    for (const auto& m : monitors) {
        if (m.is_virtual) {
            return m.index;
        }
    }
    return std::nullopt;
}

} // namespace

VirtualDisplayManager::~VirtualDisplayManager() {
    SetPrivacyBlankEnabled(false);
    RestoreOriginalTopology();
}

bool VirtualDisplayManager::IsVirtualDisplayDeviceName(const std::wstring& friendly_name,
                                                       const std::wstring& device_path) {
    return ContainsAnyVirtualDisplayToken(friendly_name) || ContainsAnyVirtualDisplayToken(device_path);
}

std::optional<uint32_t> VirtualDisplayManager::FindVirtualDisplayMonitorIndex() {
    return ResolveVddDxgiMonitorIndex({});
}

std::optional<uint32_t> VirtualDisplayManager::GetActiveVirtualMonitorIndex() const noexcept {
    std::scoped_lock lock(mutex_);
    return active_virtual_monitor_index_;
}

VirtualDisplayDiagnostics VirtualDisplayManager::ProbeDiagnostics() {
    VirtualDisplayDiagnostics diag{};

    HDEVINFO dev_info = SetupDiGetClassDevsW(&kGuidDevClassDisplay, nullptr, nullptr, DIGCF_PRESENT);
    if (dev_info != INVALID_HANDLE_VALUE) {
        auto close_dev_info = wil::scope_exit([&] { SetupDiDestroyDeviceInfoList(dev_info); });

        SP_DEVINFO_DATA dev_data{};
        dev_data.cbSize = sizeof(dev_data);
        for (DWORD idx = 0; SetupDiEnumDeviceInfo(dev_info, idx, &dev_data); ++idx) {
            wchar_t desc_buf[512] = {};
            DWORD reg_type = 0;
            if (SetupDiGetDeviceRegistryPropertyW(dev_info, &dev_data, SPDRP_DEVICEDESC, &reg_type,
                                                  reinterpret_cast<PBYTE>(desc_buf), sizeof(desc_buf), nullptr)) {
                if (ContainsAnyVirtualDisplayToken(desc_buf)) {
                    diag.driver_installed = true;
                    diag.driver_name = WideToUtf8(desc_buf);
                    break;
                }
            }
            wchar_t hwid_buf[512] = {};
            if (SetupDiGetDeviceRegistryPropertyW(dev_info, &dev_data, SPDRP_HARDWAREID, &reg_type,
                                                  reinterpret_cast<PBYTE>(hwid_buf), sizeof(hwid_buf), nullptr)) {
                if (ContainsAnyVirtualDisplayToken(hwid_buf)) {
                    diag.driver_installed = true;
                    diag.driver_name = WideToUtf8(desc_buf[0] ? desc_buf : hwid_buf);
                    break;
                }
            }
        }
    }

    diag.virtual_monitor_index = FindVirtualDisplayMonitorIndex();
    if (diag.driver_installed) {
        diag.status_message = "Virtual Display Driver ready (" + diag.driver_name + ")";
    } else {
        diag.status_message = "Virtual-Display-Driver / SudoVDA not installed (using physical monitors + privacy overlay)";
    }
    return diag;
}

bool VirtualDisplayManager::SaveOriginalTopologyIfNeeded() {
    if (saved_topology_.valid) {
        return true;
    }
    UINT32 path_count = 0;
    UINT32 mode_count = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &path_count, &mode_count) != ERROR_SUCCESS) {
        return false;
    }
    std::vector<DISPLAYCONFIG_PATH_INFO> paths(path_count);
    std::vector<DISPLAYCONFIG_MODE_INFO> modes(mode_count);
    if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &path_count, paths.data(), &mode_count, modes.data(), nullptr) !=
        ERROR_SUCCESS) {
        return false;
    }
    paths.resize(path_count);
    modes.resize(mode_count);
    saved_topology_.paths = std::move(paths);
    saved_topology_.modes = std::move(modes);
    saved_topology_.valid = true;
    return true;
}

bool VirtualDisplayManager::SendVddControlCommand(bool attach, uint32_t width, uint32_t height, uint32_t refresh_hz,
                                                  bool hdr) {
    // 1. Try SudoVDA kernel IOCTL device first (`\\.\SudoVDA`)
    wil::unique_hfile sudo_dev(CreateFileW(L"\\\\.\\SudoVDA", GENERIC_READ | GENERIC_WRITE,
                                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_EXISTING,
                                           FILE_ATTRIBUTE_NORMAL, nullptr));
    if (sudo_dev) {
        SudoVdaModeRequest req{width, height, refresh_hz, hdr ? 1u : 0u};
        DWORD returned = 0;
        const DWORD ioctl = attach ? kSudoVdaIoctlAttachDisplay : kSudoVdaIoctlDetachDisplay;
        if (DeviceIoControl(sudo_dev.get(), ioctl, &req, sizeof(req), nullptr, 0, &returned, nullptr)) {
            return true;
        }
    }

    // 2. Try Virtual-Display-Driver (MttVDD) named pipe control interface (`\\.\pipe\MttVDD`)
    wil::unique_hfile pipe(CreateFileW(L"\\\\.\\pipe\\MttVDD", GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING,
                                       0, nullptr));
    if (pipe) {
        std::ostringstream oss;
        if (attach) {
            oss << "CREATEMONITOR " << width << " " << height << " " << refresh_hz << (hdr ? " HDR\n" : " SDR\n");
        } else {
            oss << "REMOVEMONITOR\n";
        }
        const std::string cmd = oss.str();
        DWORD written = 0;
        if (WriteFile(pipe.get(), cmd.data(), static_cast<DWORD>(cmd.size()), &written, nullptr) && written > 0) {
            return true;
        }
    }

    return false;
}

bool VirtualDisplayManager::SetAdvancedColorState(LUID adapter_id, UINT32 target_id, bool enable_hdr) {
    DISPLAYCONFIG_SET_ADVANCED_COLOR_STATE set_hdr{};
    set_hdr.header.type = DISPLAYCONFIG_DEVICE_INFO_SET_ADVANCED_COLOR_STATE;
    set_hdr.header.size = sizeof(set_hdr);
    set_hdr.header.adapterId = adapter_id;
    set_hdr.header.id = target_id;
    set_hdr.enableAdvancedColor = enable_hdr ? 1u : 0u;
    return DisplayConfigSetDeviceInfo(&set_hdr.header) == ERROR_SUCCESS;
}

HRESULT VirtualDisplayManager::ConfigureCcdMode(uint32_t width, uint32_t height, uint32_t refresh_hz,
                                                bool isolate_virtual_only, bool enable_hdr,
                                                std::wstring& out_vdd_gdi_device_name) {
    out_vdd_gdi_device_name.clear();
    UINT32 path_count = 0;
    UINT32 mode_count = 0;
    LONG err = GetDisplayConfigBufferSizes(QDC_ALL_PATHS, &path_count, &mode_count);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);

    std::vector<DISPLAYCONFIG_PATH_INFO> paths(path_count);
    std::vector<DISPLAYCONFIG_MODE_INFO> modes(mode_count);
    err = QueryDisplayConfig(QDC_ALL_PATHS, &path_count, paths.data(), &mode_count, modes.data(), nullptr);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);
    paths.resize(path_count);
    modes.resize(mode_count);

    int virtual_path_idx = -1;
    for (size_t i = 0; i < paths.size(); ++i) {
        DISPLAYCONFIG_TARGET_DEVICE_NAME target_name{};
        target_name.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
        target_name.header.size = sizeof(target_name);
        target_name.header.adapterId = paths[i].targetInfo.adapterId;
        target_name.header.id = paths[i].targetInfo.id;
        if (DisplayConfigGetDeviceInfo(&target_name.header) == ERROR_SUCCESS) {
            if (IsVirtualDisplayDeviceName(target_name.monitorFriendlyDeviceName, target_name.monitorDevicePath)) {
                virtual_path_idx = static_cast<int>(i);
                detected_driver_name_ = WideToUtf8(target_name.monitorFriendlyDeviceName);
                break;
            }
        }
    }

    if (virtual_path_idx < 0) {
        return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
    }

    auto& vpath = paths[static_cast<size_t>(virtual_path_idx)];
    vpath.flags |= DISPLAYCONFIG_PATH_ACTIVE;

    if (vpath.sourceInfo.modeInfoIdx != DISPLAYCONFIG_PATH_MODE_IDX_INVALID &&
        vpath.sourceInfo.modeInfoIdx < modes.size()) {
        auto& sm = modes[vpath.sourceInfo.modeInfoIdx];
        if (sm.infoType == DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE) {
            sm.sourceMode.width = width;
            sm.sourceMode.height = height;
            sm.sourceMode.position = {0, 0};
        }
    }
    if (vpath.targetInfo.modeInfoIdx != DISPLAYCONFIG_PATH_MODE_IDX_INVALID &&
        vpath.targetInfo.modeInfoIdx < modes.size()) {
        auto& tm = modes[vpath.targetInfo.modeInfoIdx];
        if (tm.infoType == DISPLAYCONFIG_MODE_INFO_TYPE_TARGET) {
            tm.targetMode.targetVideoSignalInfo.vSyncFreq.Numerator = refresh_hz;
            tm.targetMode.targetVideoSignalInfo.vSyncFreq.Denominator = 1;
            tm.targetMode.targetVideoSignalInfo.activeSize.cx = width;
            tm.targetMode.targetVideoSignalInfo.activeSize.cy = height;
        }
    }

    if (isolate_virtual_only) {
        for (size_t i = 0; i < paths.size(); ++i) {
            if (static_cast<int>(i) != virtual_path_idx) {
                paths[i].flags &= ~DISPLAYCONFIG_PATH_ACTIVE;
            }
        }
    }

    err = SetDisplayConfig(static_cast<UINT32>(paths.size()), paths.data(), static_cast<UINT32>(modes.size()),
                           modes.data(),
                           SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES | SDC_SAVE_TO_DATABASE);
    if (err != ERROR_SUCCESS) {
        return HRESULT_FROM_WIN32(err);
    }

    SetAdvancedColorState(vpath.targetInfo.adapterId, vpath.targetInfo.id, enable_hdr);

    // Retrieve exact GDI source device name (`\\.\DISPLAYx`) so DXGI output matching is 100% deterministic
    DISPLAYCONFIG_SOURCE_DEVICE_NAME src_name{};
    src_name.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    src_name.header.size = sizeof(src_name);
    src_name.header.adapterId = vpath.sourceInfo.adapterId;
    src_name.header.id = vpath.sourceInfo.id;
    if (DisplayConfigGetDeviceInfo(&src_name.header) == ERROR_SUCCESS) {
        out_vdd_gdi_device_name = src_name.viewGdiDeviceName;
    }
    return S_OK;
}

HRESULT VirtualDisplayManager::ApplyDisplayConfig(uint32_t width, uint32_t height, uint32_t refresh_hz,
                                                  bool enable_virtual_display, bool enable_privacy_blank,
                                                  bool enable_hdr) {
    HRESULT ccd_hr = S_OK;
    {
        std::scoped_lock lock(mutex_);
        if (enable_virtual_display) {
            SaveOriginalTopologyIfNeeded();
            const bool vdd_notified = SendVddControlCommand(true, width, height, refresh_hz, enable_hdr);
            if (vdd_notified) {
                Sleep(60);
            }
            std::wstring vdd_gdi_name;
            ccd_hr = ConfigureCcdMode(width, height, refresh_hz, enable_privacy_blank, enable_hdr, vdd_gdi_name);
            if (SUCCEEDED(ccd_hr)) {
                // Re-enumerate DXGI outputs (brief bounded retry for WDDM exposure) to resolve exact VDD monitorIdx
                std::optional<uint32_t> resolved_idx;
                for (int attempt = 0; attempt < 5; ++attempt) {
                    resolved_idx = ResolveVddDxgiMonitorIndex(vdd_gdi_name);
                    if (resolved_idx.has_value()) {
                        break;
                    }
                    Sleep(40);
                }
                active_virtual_monitor_index_ = resolved_idx;
                virtual_display_active_ = true;
                active_width_ = width;
                active_height_ = height;
                active_hz_ = refresh_hz;
                status_message_ = "Virtual display active at " + std::to_string(width) + "x" + std::to_string(height) +
                                  "@" + std::to_string(refresh_hz) + "Hz" +
                                  (resolved_idx ? (" (DXGI monitor #" + std::to_string(*resolved_idx) + ")") : "");
            } else {
                active_virtual_monitor_index_.reset();
                virtual_display_active_ = false;
                status_message_ = "Virtual display driver unavailable; streaming active physical display";
            }
        } else if (virtual_display_active_) {
            SendVddControlCommand(false, 0, 0, 0, false);
            virtual_display_active_ = false;
            active_virtual_monitor_index_.reset();
            active_width_ = 0;
            active_height_ = 0;
            active_hz_ = 0;
            status_message_ = "Physical display topology active";
        }
    }

    if (!enable_virtual_display) {
        RestoreOriginalTopology();
    }

    (void)SetPrivacyBlankEnabled(enable_privacy_blank);
    return ccd_hr;
}

HRESULT VirtualDisplayManager::RestoreOriginalTopology() {
    std::scoped_lock lock(mutex_);
    if (virtual_display_active_) {
        SendVddControlCommand(false, 0, 0, 0, false);
        virtual_display_active_ = false;
    }
    active_virtual_monitor_index_.reset();
    if (!saved_topology_.valid || saved_topology_.paths.empty()) {
        return S_OK;
    }

    const LONG err = SetDisplayConfig(
        static_cast<UINT32>(saved_topology_.paths.size()), saved_topology_.paths.data(),
        static_cast<UINT32>(saved_topology_.modes.size()), saved_topology_.modes.data(),
        SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
    saved_topology_.valid = false;
    saved_topology_.paths.clear();
    saved_topology_.modes.clear();
    active_width_ = 0;
    active_height_ = 0;
    active_hz_ = 0;
    status_message_ = "Original physical monitor topology restored";
    return err == ERROR_SUCCESS ? S_OK : HRESULT_FROM_WIN32(err);
}

LRESULT CALLBACK VirtualDisplayManager::PrivacyWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_ERASEBKGND) {
        HDC hdc = reinterpret_cast<HDC>(wp);
        RECT rc{};
        GetClientRect(hwnd, &rc);
        FillRect(hdc, &rc, static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)));
        return 1;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

void VirtualDisplayManager::PrivacyWindowThreadMain() {
    privacy_thread_id_ = GetCurrentThreadId();
    HINSTANCE hinst = GetModuleHandleW(nullptr);

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &VirtualDisplayManager::PrivacyWndProc;
    wc.hInstance = hinst;
    wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = kPrivacyWindowClass;
    RegisterClassExW(&wc);

    std::vector<HWND> created_windows;
    auto enum_proc = [](HMONITOR /*mon*/, HDC /*hdc*/, LPRECT rect, LPARAM lparam) -> BOOL {
        auto* list = reinterpret_cast<std::vector<HWND>*>(lparam);
        if (!rect || !list) return TRUE;
        const int w = std::max<int>(1, rect->right - rect->left);
        const int h = std::max<int>(1, rect->bottom - rect->top);
        HWND hwnd = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT | WS_EX_LAYERED,
            kPrivacyWindowClass, L"", WS_POPUP | WS_VISIBLE, rect->left, rect->top, w, h, nullptr, nullptr,
            GetModuleHandleW(nullptr), nullptr);
        if (hwnd) {
            SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
            SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            UpdateWindow(hwnd);
            list->push_back(hwnd);
        }
        return TRUE;
    };

    EnumDisplayMonitors(nullptr, nullptr, enum_proc, reinterpret_cast<LPARAM>(&created_windows));
    if (privacy_ready_event_) {
        privacy_ready_event_.SetEvent();
    }

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    for (HWND hwnd : created_windows) {
        DestroyWindow(hwnd);
    }
    UnregisterClassW(kPrivacyWindowClass, hinst);
}

HRESULT VirtualDisplayManager::SetPrivacyBlankEnabled(bool enable) {
    if (enable) {
        if (privacy_active_.exchange(true, std::memory_order_acq_rel)) {
            return S_OK;
        }
        privacy_ready_event_.create();
        privacy_thread_ = std::thread(&VirtualDisplayManager::PrivacyWindowThreadMain, this);
        WaitForSingleObject(privacy_ready_event_.get(), 1000);
        return S_OK;
    }

    if (!privacy_active_.exchange(false, std::memory_order_acq_rel)) {
        return S_OK;
    }
    if (privacy_thread_id_ != 0) {
        PostThreadMessageW(privacy_thread_id_, WM_QUIT, 0, 0);
    }
    if (privacy_thread_.joinable()) {
        privacy_thread_.join();
    }
    privacy_thread_id_ = 0;
    return S_OK;
}

VirtualDisplayDiagnostics VirtualDisplayManager::GetDiagnostics() const {
    auto diag = ProbeDiagnostics();
    std::scoped_lock lock(mutex_);
    diag.virtual_display_active = virtual_display_active_;
    diag.privacy_blank_active = privacy_active_.load(std::memory_order_relaxed);
    diag.active_width = active_width_;
    diag.active_height = active_height_;
    diag.active_hz = active_hz_;
    if (active_virtual_monitor_index_.has_value()) {
        diag.virtual_monitor_index = active_virtual_monitor_index_;
    }
    if (!detected_driver_name_.empty()) {
        diag.driver_name = detected_driver_name_;
    }
    if (!status_message_.empty() && status_message_ != "Idle") {
        diag.status_message = status_message_;
    }
    return diag;
}

} // namespace velox::media
