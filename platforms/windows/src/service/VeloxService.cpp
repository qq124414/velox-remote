#include "service/VeloxService.h"

#include "bridge/VxCoreBridge.h"
#include "media/DxgiCapture.h"
#include "media/HostInputInjector.h"
#include "media/VideoEncoder.h"
#include "media/VirtualDisplayManager.h"
#include "media/WasapiAudioEngine.h"

#include <shlobj.h>
#include <tlhelp32.h>
#include <userenv.h>
#include <wtsapi32.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <filesystem>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <thread>
#include <vector>

namespace velox::service {

SERVICE_STATUS_HANDLE VeloxService::status_handle_ = nullptr;
SERVICE_STATUS VeloxService::service_status_{};
wil::unique_event VeloxService::stop_event_;
wil::unique_event VeloxService::session_change_event_;
std::atomic<DWORD> VeloxService::active_session_id_{0xFFFFFFFFu};

namespace {

struct PendingDisplayChange {
    uint32_t monitor_idx = 0;
    uint32_t width = 1920;
    uint32_t height = 1080;
    uint32_t refresh_hz = 60;
    bool virtual_display = false;
    bool privacy_blank = false;
    bool yuv444 = false;
    bool hdr = false;
};

struct QueuedInputItem {
    bool is_unicode_text = false;
    VxInputEvent event{};
    std::string text;
};

constexpr wchar_t kWorkerStopEventName[] = L"Global\\VeloxRemoteSvc_StopWorker";

void AttachThreadToInputDesktop() noexcept {
    HDESK input_desk = OpenInputDesktop(0, FALSE, GENERIC_ALL);
    if (input_desk != nullptr) {
        if (!SetThreadDesktop(input_desk)) {
            CloseDesktop(input_desk);
        }
    }
}

std::atomic<HANDLE> g_console_stop_event{nullptr};

BOOL WINAPI WorkerConsoleCtrlHandler(DWORD ctrl_type) {
    if (ctrl_type == CTRL_C_EVENT || ctrl_type == CTRL_BREAK_EVENT || ctrl_type == CTRL_CLOSE_EVENT ||
        ctrl_type == CTRL_SHUTDOWN_EVENT) {
        if (HANDLE ev = g_console_stop_event.load(std::memory_order_acquire)) {
            SetEvent(ev);
        }
        return TRUE;
    }
    return FALSE;
}

DWORD FindWinlogonPidInSession(DWORD target_session_id) noexcept {
    HANDLE raw_snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (raw_snap == INVALID_HANDLE_VALUE) {
        return 0;
    }
    wil::unique_handle snap(raw_snap);
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    if (Process32FirstW(snap.get(), &entry)) {
        do {
            if (_wcsicmp(entry.szExeFile, L"winlogon.exe") == 0) {
                DWORD proc_session = 0xFFFFFFFFu;
                if (ProcessIdToSessionId(entry.th32ProcessID, &proc_session) && proc_session == target_session_id) {
                    return entry.th32ProcessID;
                }
            }
        } while (Process32NextW(snap.get(), &entry));
    }
    return 0;
}

bool IsInteractiveUiRunningInSession(DWORD target_session_id) noexcept {
    HANDLE raw_snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (raw_snap == INVALID_HANDLE_VALUE) {
        return false;
    }
    wil::unique_handle snap(raw_snap);
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    if (Process32FirstW(snap.get(), &entry)) {
        do {
            if (_wcsicmp(entry.szExeFile, L"VeloxRemoteUI.exe") == 0) {
                if (target_session_id == 0xFFFFFFFFu) {
                    return true;
                }
                DWORD proc_session = 0xFFFFFFFFu;
                if (ProcessIdToSessionId(entry.th32ProcessID, &proc_session) && proc_session == target_session_id) {
                    return true;
                }
            }
        } while (Process32NextW(snap.get(), &entry));
    }
    return false;
}

std::string WideToUtf8Local(std::wstring_view wide) {
    if (wide.empty()) return {};
    const int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
    if (len <= 0) return {};
    std::string out(static_cast<size_t>(len), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), out.data(), len, nullptr, nullptr);
    return out;
}

std::string ResolveServiceDataDirUtf8() {
    wchar_t* path = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_CREATE, nullptr, &path)) && path) {
        std::filesystem::path dir = std::filesystem::path(path) / L"VeloxRemote";
        CoTaskMemFree(path);
        std::error_code ec;
        std::filesystem::create_directories(dir, ec);
        return WideToUtf8Local(dir.wstring());
    }
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_ProgramData, KF_FLAG_CREATE, nullptr, &path)) && path) {
        std::filesystem::path dir = std::filesystem::path(path) / L"VeloxRemote";
        CoTaskMemFree(path);
        std::error_code ec;
        std::filesystem::create_directories(dir, ec);
        return WideToUtf8Local(dir.wstring());
    }
    return {};
}

std::string ResolveComputerNameUtf8() {
    wchar_t buf[256]{};
    DWORD len = ARRAYSIZE(buf);
    if (GetComputerNameW(buf, &len) && len > 0) {
        return WideToUtf8Local(std::wstring_view(buf, len));
    }
    return "Windows";
}

std::string ServiceStateToString(DWORD state) {
    switch (state) {
        case SERVICE_RUNNING:
            return "Running (Session 0 LocalSystem)";
        case SERVICE_START_PENDING:
            return "Starting";
        case SERVICE_STOP_PENDING:
            return "Stopping";
        case SERVICE_PAUSED:
            return "Paused";
        case SERVICE_STOPPED:
        default:
            return "Stopped";
    }
}

} // namespace

void VeloxService::SetHostKeepAwake(bool keep_awake) noexcept {
    if (keep_awake) {
        SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED);
    } else {
        SetThreadExecutionState(ES_CONTINUOUS);
    }
}

std::wstring VeloxService::GetCurrentExecutablePath() {
    std::wstring buf(MAX_PATH, L'\0');
    for (;;) {
        const DWORD len = GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
        if (len == 0) return {};
        if (len < buf.size() - 1) {
            buf.resize(len);
            return buf;
        }
        buf.resize(buf.size() * 2);
    }
}

bool VeloxService::EnablePrivilege(HANDLE token, LPCWSTR privilege_name) {
    LUID luid{};
    if (!LookupPrivilegeValueW(nullptr, privilege_name, &luid)) {
        return false;
    }
    TOKEN_PRIVILEGES tp{};
    tp.PrivilegeCount = 1;
    tp.Privileges[0].Luid = luid;
    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    return AdjustTokenPrivileges(token, FALSE, &tp, sizeof(tp), nullptr, nullptr) != FALSE &&
           GetLastError() == ERROR_SUCCESS;
}

HRESULT VeloxService::InstallService(std::wstring_view executable_path) {
    const std::wstring exe_path =
        executable_path.empty() ? GetCurrentExecutablePath() : std::wstring(executable_path);
    if (exe_path.empty()) {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    wil::unique_schandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CREATE_SERVICE));
    if (!scm) {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    const std::wstring cmd_line = L"\"" + exe_path + L"\" --service";
    wil::unique_schandle svc(CreateServiceW(
        scm.get(), kServiceName, kServiceDisplayName, SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS,
        SERVICE_AUTO_START, SERVICE_ERROR_NORMAL, cmd_line.c_str(), nullptr, nullptr, nullptr, nullptr, nullptr));

    if (!svc) {
        const DWORD err = GetLastError();
        if (err == ERROR_SERVICE_EXISTS) {
            svc.reset(OpenServiceW(scm.get(), kServiceName, SERVICE_CHANGE_CONFIG | SERVICE_START));
            if (!svc) return HRESULT_FROM_WIN32(GetLastError());
            ChangeServiceConfigW(svc.get(), SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START, SERVICE_ERROR_NORMAL,
                                 cmd_line.c_str(), nullptr, nullptr, nullptr, nullptr, nullptr, kServiceDisplayName);
        } else {
            return HRESULT_FROM_WIN32(err);
        }
    }

    SERVICE_DESCRIPTIONW desc{};
    desc.lpDescription = const_cast<LPWSTR>(kServiceDescription);
    ChangeServiceConfig2W(svc.get(), SERVICE_CONFIG_DESCRIPTION, &desc);

    SC_ACTION actions[3] = {
        {SC_ACTION_RESTART, 3000},
        {SC_ACTION_RESTART, 5000},
        {SC_ACTION_RESTART, 10000},
    };
    SERVICE_FAILURE_ACTIONSW failure{};
    failure.dwResetPeriod = 86400;
    failure.cActions = ARRAYSIZE(actions);
    failure.lpsaActions = actions;
    ChangeServiceConfig2W(svc.get(), SERVICE_CONFIG_FAILURE_ACTIONS, &failure);

    StartServiceW(svc.get(), 0, nullptr);
    return S_OK;
}

HRESULT VeloxService::UninstallService() {
    wil::unique_schandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
    if (!scm) {
        return HRESULT_FROM_WIN32(GetLastError());
    }
    wil::unique_schandle svc(OpenServiceW(scm.get(), kServiceName, SERVICE_STOP | SERVICE_QUERY_STATUS | DELETE));
    if (!svc) {
        const DWORD err = GetLastError();
        if (err == ERROR_SERVICE_DOES_NOT_EXIST) return S_OK;
        return HRESULT_FROM_WIN32(err);
    }

    SERVICE_STATUS status{};
    if (ControlService(svc.get(), SERVICE_CONTROL_STOP, &status)) {
        for (int i = 0; i < 25; ++i) {
            Sleep(200);
            if (QueryServiceStatus(svc.get(), &status) && status.dwCurrentState == SERVICE_STOPPED) {
                break;
            }
        }
    }

    if (!DeleteService(svc.get())) {
        return HRESULT_FROM_WIN32(GetLastError());
    }
    return S_OK;
}

HRESULT VeloxService::RunServiceDispatcher() {
    SERVICE_TABLE_ENTRYW dispatch_table[] = {
        {const_cast<LPWSTR>(kServiceName), &VeloxService::ServiceMain},
        {nullptr, nullptr},
    };
    if (!StartServiceCtrlDispatcherW(dispatch_table)) {
        return HRESULT_FROM_WIN32(GetLastError());
    }
    return S_OK;
}

void VeloxService::ReportServiceStatus(DWORD current_state, DWORD win32_exit_code, DWORD wait_hint_ms) {
    static DWORD checkpoint = 1;
    service_status_.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
    service_status_.dwCurrentState = current_state;
    service_status_.dwWin32ExitCode = win32_exit_code;
    service_status_.dwWaitHint = wait_hint_ms;

    if (current_state == SERVICE_START_PENDING) {
        service_status_.dwControlsAccepted = 0;
    } else {
        service_status_.dwControlsAccepted = SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN | SERVICE_ACCEPT_SESSIONCHANGE;
    }

    if (current_state == SERVICE_RUNNING || current_state == SERVICE_STOPPED) {
        service_status_.dwCheckPoint = 0;
    } else {
        service_status_.dwCheckPoint = checkpoint++;
    }

    if (status_handle_) {
        SetServiceStatus(status_handle_, &service_status_);
    }
}

DWORD WINAPI VeloxService::ServiceCtrlHandlerEx(DWORD control, DWORD event_type, LPVOID event_data, LPVOID /*context*/) {
    switch (control) {
        case SERVICE_CONTROL_STOP:
        case SERVICE_CONTROL_SHUTDOWN:
            ReportServiceStatus(SERVICE_STOP_PENDING, NO_ERROR, 5000);
            if (stop_event_) {
                stop_event_.SetEvent();
            }
            return NO_ERROR;

        case SERVICE_CONTROL_SESSIONCHANGE:
            if (event_data && (event_type == WTS_CONSOLE_CONNECT || event_type == WTS_SESSION_LOGON ||
                               event_type == WTS_SESSION_LOGOFF || event_type == WTS_SESSION_UNLOCK ||
                               event_type == WTS_SESSION_LOCK)) {
                const auto* notify = static_cast<const WTSSESSION_NOTIFICATION*>(event_data);
                active_session_id_.store(notify->dwSessionId, std::memory_order_release);
                if (session_change_event_) {
                    session_change_event_.SetEvent();
                }
            }
            return NO_ERROR;

        case SERVICE_CONTROL_INTERROGATE:
            return NO_ERROR;

        default:
            return ERROR_CALL_NOT_IMPLEMENTED;
    }
}

bool VeloxService::AcquireSessionPrimaryToken(DWORD session_id, wil::unique_handle& out_primary_token) {
    out_primary_token.reset();

    HANDLE raw_user_token = nullptr;
    if (WTSQueryUserToken(session_id, &raw_user_token) && raw_user_token) {
        wil::unique_handle user_token(raw_user_token);
        HANDLE dup = nullptr;
        if (DuplicateTokenEx(user_token.get(), MAXIMUM_ALLOWED, nullptr, SecurityImpersonation, TokenPrimary, &dup)) {
            out_primary_token.reset(dup);
            return true;
        }
    }

    wil::unique_handle source_token;
    const DWORD winlogon_pid = FindWinlogonPidInSession(session_id);
    if (winlogon_pid != 0) {
        wil::unique_handle proc(OpenProcess(PROCESS_QUERY_INFORMATION, FALSE, winlogon_pid));
        if (proc) {
            HANDLE raw_tok = nullptr;
            if (OpenProcessToken(proc.get(), TOKEN_DUPLICATE | TOKEN_QUERY, &raw_tok)) {
                source_token.reset(raw_tok);
            }
        }
    }

    if (!source_token) {
        HANDLE self_tok = nullptr;
        if (!OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_ADJUST_PRIVILEGES, &self_tok)) {
            return false;
        }
        source_token.reset(self_tok);
    }

    HANDLE dup = nullptr;
    if (!DuplicateTokenEx(source_token.get(), MAXIMUM_ALLOWED, nullptr, SecurityImpersonation, TokenPrimary, &dup)) {
        return false;
    }
    wil::unique_handle primary(dup);

    EnablePrivilege(primary.get(), SE_TCB_NAME);
    EnablePrivilege(primary.get(), SE_INCREASE_QUOTA_NAME);
    EnablePrivilege(primary.get(), SE_ASSIGNPRIMARYTOKEN_NAME);
    EnablePrivilege(primary.get(), SE_DEBUG_NAME);

    if (!SetTokenInformation(primary.get(), TokenSessionId, &session_id, sizeof(session_id))) {
        return false;
    }

    out_primary_token = std::move(primary);
    return true;
}

bool VeloxService::LaunchWorkerInSession(DWORD session_id, wil::unique_handle& out_process_handle) {
    out_process_handle.reset();
    if (session_id == 0xFFFFFFFFu) {
        return false;
    }

    wil::unique_handle primary_token;
    if (!AcquireSessionPrimaryToken(session_id, primary_token)) {
        return false;
    }

    LPVOID env_block = nullptr;
    const BOOL has_env = CreateEnvironmentBlock(&env_block, primary_token.get(), FALSE);
    auto free_env = wil::scope_exit([&] {
        if (has_env && env_block) {
            DestroyEnvironmentBlock(env_block);
        }
    });

    const std::wstring exe_path = GetCurrentExecutablePath();
    if (exe_path.empty()) return false;
    std::wstring cmd_line = L"\"" + exe_path + L"\" --worker";

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    si.lpDesktop = const_cast<LPWSTR>(L"winsta0\\default");

    PROCESS_INFORMATION pi{};
    const DWORD create_flags = CREATE_NO_WINDOW | (has_env ? CREATE_UNICODE_ENVIRONMENT : 0u);
    const BOOL created = CreateProcessAsUserW(primary_token.get(), exe_path.c_str(), cmd_line.data(), nullptr, nullptr,
                                              FALSE, create_flags, has_env ? env_block : nullptr, nullptr, &si, &pi);
    if (!created) {
        return false;
    }

    wil::unique_handle thread_guard(pi.hThread);
    out_process_handle.reset(pi.hProcess);
    return true;
}

void VeloxService::MonitorAndSuperviseLoop() {
    wil::unique_handle worker_proc;
    DWORD current_worker_session = 0xFFFFFFFFu;

    auto stop_worker_gracefully = [&]() {
        if (!worker_proc) return;
        if (HANDLE raw_ev = OpenEventW(EVENT_MODIFY_STATE, FALSE, kWorkerStopEventName)) {
            wil::unique_handle ev(raw_ev);
            SetEvent(ev.get());
        }
        if (WaitForSingleObject(worker_proc.get(), 3000) != WAIT_OBJECT_0) {
            TerminateProcess(worker_proc.get(), 0);
            WaitForSingleObject(worker_proc.get(), 2000);
        }
        worker_proc.reset();
    };

    while (WaitForSingleObject(stop_event_.get(), 0) != WAIT_OBJECT_0) {
        const DWORD console_session = WTSGetActiveConsoleSessionId();
        const bool ui_active = (console_session != 0xFFFFFFFFu) && IsInteractiveUiRunningInSession(console_session);
        if (ui_active) {
            // Yield UDP 47989 and mDNS advertisement cleanly whenever interactive VeloxRemoteUI.exe is running
            // so the desktop never shows duplicate LAN hosts or rejects the UI's displayed 6-digit PIN.
            if (worker_proc) {
                stop_worker_gracefully();
                current_worker_session = 0xFFFFFFFFu;
            }
        } else if (console_session != 0xFFFFFFFFu && (!worker_proc || current_worker_session != console_session)) {
            stop_worker_gracefully();
            if (LaunchWorkerInSession(console_session, worker_proc)) {
                current_worker_session = console_session;
            }
        }

        HANDLE wait_handles[3] = {stop_event_.get(), session_change_event_.get(), worker_proc.get()};
        const DWORD wait_count = worker_proc ? 3u : 2u;
        const DWORD wait_res = WaitForMultipleObjects(wait_count, wait_handles, FALSE, 2000);

        if (wait_res == WAIT_OBJECT_0) {
            break;
        }
        if (wait_res == WAIT_OBJECT_0 + 1) {
            session_change_event_.ResetEvent();
            continue;
        }
        if (worker_proc && wait_res == WAIT_OBJECT_0 + 2) {
            worker_proc.reset();
            current_worker_session = 0xFFFFFFFFu;
            Sleep(500);
        }
    }

    stop_worker_gracefully();
}

void WINAPI VeloxService::ServiceMain(DWORD /*argc*/, LPWSTR* /*argv*/) {
    status_handle_ = RegisterServiceCtrlHandlerExW(kServiceName, &VeloxService::ServiceCtrlHandlerEx, nullptr);
    if (!status_handle_) {
        return;
    }

    ReportServiceStatus(SERVICE_START_PENDING, NO_ERROR, 3000);
    stop_event_.create(wil::EventOptions::ManualReset);
    session_change_event_.create(wil::EventOptions::ManualReset);

    HANDLE proc_tok = nullptr;
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &proc_tok)) {
        wil::unique_handle tok_guard(proc_tok);
        EnablePrivilege(tok_guard.get(), SE_TCB_NAME);
        EnablePrivilege(tok_guard.get(), SE_INCREASE_QUOTA_NAME);
        EnablePrivilege(tok_guard.get(), SE_ASSIGNPRIMARYTOKEN_NAME);
        EnablePrivilege(tok_guard.get(), SE_DEBUG_NAME);
    }

    ReportServiceStatus(SERVICE_RUNNING, NO_ERROR, 0);
    MonitorAndSuperviseLoop();
    ReportServiceStatus(SERVICE_STOPPED, NO_ERROR, 0);
}

HRESULT VeloxService::RunInteractiveHostWorker(uint16_t host_port) {
    AttachThreadToInputDesktop();

    DWORD self_session = 0xFFFFFFFFu;
    ProcessIdToSessionId(GetCurrentProcessId(), &self_session);
    if (IsInteractiveUiRunningInSession(self_session)) {
        return S_OK;
    }

    bridge::EngineConfig cfg{};
    cfg.data_dir = ResolveServiceDataDirUtf8();
    cfg.device_name = ResolveComputerNameUtf8();
    cfg.os_type = "windows";
    cfg.preferred_codec = "hevc";
    cfg.enable_mdns = true;
    cfg.enable_ipv6 = true;
    cfg.max_bitrate_kbps = 120000;

    bridge::VxCoreBridge engine(cfg);
    if (!engine.is_valid()) {
        return E_FAIL;
    }
    engine.set_os_info(VX_OS_WINDOWS);

    media::DxgiCapture capture;
    media::VideoEncoder encoder;
    media::WasapiAudioEngine audio;
    media::HostInputInjector input;
    media::VirtualDisplayManager vdd;

    auto publish_monitors = [&](uint32_t active_idx) {
        const auto list = media::DxgiCapture::EnumerateMonitors();
        engine.set_monitors(static_cast<uint32_t>(std::max<size_t>(1, list.size())), active_idx);
        engine.set_monitors_json(media::DxgiCapture::SerializeMonitorsJson(list));
    };
    publish_monitors(0);

    HRESULT hr = capture.Initialize(0, false);
    if (FAILED(hr)) {
        return hr;
    }
    const auto active_mon = capture.GetActiveMonitor();

    media::VideoEncoderConfig enc_cfg{};
    enc_cfg.codec = media::VideoCodec::HEVC;
    enc_cfg.width = active_mon.width ? active_mon.width : 1920;
    enc_cfg.height = active_mon.height ? active_mon.height : 1080;
    enc_cfg.fps = active_mon.refresh_hz ? active_mon.refresh_hz : 60;
    enc_cfg.bitrate_kbps = 45000;
    enc_cfg.hdr10 = active_mon.is_hdr;

    hr = encoder.Initialize(capture.GetDevice(), enc_cfg, [&](const media::EncodedPacket& pkt) {
        engine.report_encode_latency(pkt.encode_latency_ms);
        engine.push_video_frame(pkt.annexb_data, pkt.width, pkt.height, pkt.pts_us, pkt.vx_flags);
    });
    if (FAILED(hr)) {
        return hr;
    }

    // Wire Idle VRR dirty-rect & FPS cursor capture feedback directly to Rust core
    capture.SetDirtyNotifyCallback([&](bool has_visual_change) { engine.notify_frame_dirty(has_visual_change); });
    capture.SetCursorCaptureCallback([&](bool captured) { engine.set_cursor_captured(captured); });

    input.Initialize([&](uint8_t pad_id, float lo, float hi, uint32_t dur_ms) {
        engine.send_rumble(pad_id, lo, hi, dur_ms);
    });
    input.SetTargetMonitorRect(active_mon.desktop_rect);

    // Non-blocking worker control & input queues (strictly obeying Rust FFI callback discipline)
    std::atomic<bool> worker_running{true};
    std::atomic<bool> keep_awake_active{false};
    std::atomic<bool> session_cleanup_requested{false};

    std::mutex input_mutex;
    std::condition_variable input_cv;
    std::deque<QueuedInputItem> input_queue;

    std::mutex display_mutex;
    std::optional<PendingDisplayChange> pending_display;

    std::thread input_thread([&] {
        while (worker_running.load(std::memory_order_acquire)) {
            if (session_cleanup_requested.exchange(false, std::memory_order_acq_rel)) {
                SetHostKeepAwake(false);
                input.SetLocalInputBlocked(false);
                vdd.SetPrivacyBlankEnabled(false);
                vdd.RestoreOriginalTopology();
                audio.SetHostSpeakersMuted(false);
                audio.StopHostRemoteMicPlayback();
                capture.SwitchMonitor(0, false);
                const auto restored_mon = capture.GetActiveMonitor();
                input.SetTargetMonitorRect(restored_mon.desktop_rect);
                publish_monitors(0);
            }

            QueuedInputItem item{};
            {
                std::unique_lock lock(input_mutex);
                input_cv.wait_for(lock, std::chrono::milliseconds(50), [&] {
                    return !worker_running.load(std::memory_order_acquire) || !input_queue.empty() ||
                           session_cleanup_requested.load(std::memory_order_acquire);
                });
                if (!worker_running.load(std::memory_order_acquire)) break;
                if (input_queue.empty()) continue;
                item = std::move(input_queue.front());
                input_queue.pop_front();
            }
            AttachThreadToInputDesktop();
            if (item.is_unicode_text) {
                input.InjectUnicodeText(item.text);
            } else {
                input.InjectEvent(item.event);
            }
        }
    });

    bridge::HostCallbacks host_cb{};
    host_cb.on_request_keyframe = [&] {
        if (!keep_awake_active.exchange(true, std::memory_order_acq_rel)) {
            SetHostKeepAwake(true);
        }
        encoder.ForceKeyframe();
        capture.ForceNextFrame();
    };
    host_cb.on_target_bitrate = [&](uint32_t kbps, uint32_t fps) { encoder.ReconfigureBitrate(kbps, fps); };
    host_cb.on_configure_display = [&](uint32_t monitor_idx, uint32_t width, uint32_t height, uint32_t refresh_hz,
                                       bool virtual_display, bool privacy_blank, bool yuv444, bool hdr) {
        if (!keep_awake_active.exchange(true, std::memory_order_acq_rel)) {
            SetHostKeepAwake(true);
        }
        std::scoped_lock lock(display_mutex);
        pending_display = PendingDisplayChange{monitor_idx, width, height, refresh_hz, virtual_display, privacy_blank,
                                               yuv444, hdr};
    };
    host_cb.on_inject_input = [&](const VxInputEvent& ev) {
        {
            std::scoped_lock lock(input_mutex);
            if (input_queue.size() < 256) {
                QueuedInputItem item{};
                item.is_unicode_text = false;
                item.event = ev;
                input_queue.push_back(std::move(item));
            }
        }
        input_cv.notify_one();
    };
    host_cb.on_inject_text = [&](std::string_view utf8_text) {
        {
            std::scoped_lock lock(input_mutex);
            if (input_queue.size() < 256) {
                QueuedInputItem item{};
                item.is_unicode_text = true;
                item.text.assign(utf8_text);
                input_queue.push_back(std::move(item));
            }
        }
        input_cv.notify_one();
    };
    host_cb.on_clipboard_text = [](std::string_view text) { media::HostInputInjector::SetClipboardUtf8Text(text); };
    host_cb.on_clipboard_image = [](std::span<const uint8_t> data, uint32_t w, uint32_t h, uint32_t fmt) {
        media::HostInputInjector::SetClipboardImage(data, w, h, fmt);
    };
    host_cb.on_clipboard_files = [](std::string_view paths_json) {
        media::HostInputInjector::SetClipboardFilePaths(paths_json);
    };
    host_cb.on_audio_packet = [&](std::span<const uint8_t> opus, uint32_t sr, uint16_t ch, uint64_t pts, bool is_mic) {
        if (is_mic) {
            audio.PushIncomingMicPacket(opus, sr, ch, pts);
        }
    };
    host_cb.on_configure_audio = [&](bool mute_host_speakers, bool enable_mic_passthrough) {
        audio.SetHostSpeakersMuted(mute_host_speakers);
        if (enable_mic_passthrough) {
            audio.StartHostRemoteMicPlayback(false);
        } else {
            audio.StopHostRemoteMicPlayback();
        }
    };
    host_cb.on_client_disconnected = [&](uint32_t remaining_clients) {
        if (remaining_clients == 0) {
            keep_awake_active.store(false, std::memory_order_release);
            SetHostKeepAwake(false);
            session_cleanup_requested.store(true, std::memory_order_release);
            input_cv.notify_one();
        }
    };
    host_cb.on_power_action = [](uint32_t power_action) {
        media::HostInputInjector::ExecutePowerAction(power_action);
    };

    if (engine.start_host(host_port, std::move(host_cb)) != VX_OK) {
        worker_running.store(false, std::memory_order_release);
        input_cv.notify_all();
        if (input_thread.joinable()) input_thread.join();
        return E_FAIL;
    }

    audio.StartHostLoopbackCapture([&](std::span<const uint8_t> opus, uint32_t sr, uint16_t ch, uint64_t pts,
                                       bool is_mic) { engine.push_audio_packet(opus, sr, ch, pts, is_mic); });

    capture.StartCaptureLoop(
        enc_cfg.fps,
        [&](const media::CapturedDesktopFrame& frame) {
            // Keep host awake while active clients are streaming (checked cheaply from telemetry)
            const auto snap = engine.get_telemetry();
            if (snap.connected_clients > 0) {
                if (!keep_awake_active.exchange(true, std::memory_order_acq_rel)) {
                    SetHostKeepAwake(true);
                }
            }

            std::optional<PendingDisplayChange> change;
            {
                std::scoped_lock lock(display_mutex);
                if (pending_display.has_value()) {
                    change = pending_display;
                    pending_display.reset();
                }
            }
            if (change.has_value()) {
                vdd.ApplyDisplayConfig(change->width, change->height, change->refresh_hz, change->virtual_display,
                                       change->privacy_blank, change->hdr);
                input.SetLocalInputBlocked(change->privacy_blank);

                // P1-9 Fix: resolve the exact newly attached virtual display DXGI index instead of assuming monitor 0!
                uint32_t target_idx = change->monitor_idx;
                if (change->virtual_display) {
                    if (auto vdd_idx = vdd.GetActiveVirtualMonitorIndex()) {
                        target_idx = *vdd_idx;
                    }
                }

                capture.SwitchMonitor(target_idx, change->hdr);
                const auto updated_mon = capture.GetActiveMonitor();
                input.SetTargetMonitorRect(updated_mon.desktop_rect);
                publish_monitors(target_idx);

                media::VideoEncoderConfig next_cfg = encoder.GetConfig();
                next_cfg.width = change->width ? change->width : updated_mon.width;
                next_cfg.height = change->height ? change->height : updated_mon.height;
                next_cfg.fps = change->refresh_hz ? change->refresh_hz : updated_mon.refresh_hz;
                next_cfg.yuv444 = change->yuv444;
                next_cfg.hdr10 = change->hdr;
                HRESULT enc_hr = encoder.Initialize(capture.GetDevice(), next_cfg, [&](const media::EncodedPacket& pkt) {
                    engine.report_encode_latency(pkt.encode_latency_ms);
                    engine.push_video_frame(pkt.annexb_data, pkt.width, pkt.height, pkt.pts_us, pkt.vx_flags);
                });
                if (FAILED(enc_hr)) {
                    next_cfg.width = updated_mon.width ? updated_mon.width : 1920;
                    next_cfg.height = updated_mon.height ? updated_mon.height : 1080;
                    next_cfg.fps = updated_mon.refresh_hz ? updated_mon.refresh_hz : 60;
                    next_cfg.yuv444 = false;
                    next_cfg.hdr10 = false;
                    encoder.Initialize(capture.GetDevice(), next_cfg, [&](const media::EncodedPacket& pkt) {
                        engine.report_encode_latency(pkt.encode_latency_ms);
                        engine.push_video_frame(pkt.annexb_data, pkt.width, pkt.height, pkt.pts_us, pkt.vx_flags);
                    });
                }
                capture.ForceNextFrame();
                return;
            }
            encoder.EncodeTexture(frame.texture.get(), frame.pts_us);
        },
        [&](const media::HardwareCursorUpdate& cur) {
            engine.push_cursor(cur.norm_x, cur.norm_y, cur.visible, cur.shape_hash, cur.width, cur.height, cur.hot_x,
                               cur.hot_y, cur.bgra_pixels);
        });

    wil::unique_event shutdown_wait;
    shutdown_wait.create(wil::EventOptions::ManualReset, kWorkerStopEventName);
    shutdown_wait.ResetEvent();
    g_console_stop_event.store(shutdown_wait.get(), std::memory_order_release);
    SetConsoleCtrlHandler(&WorkerConsoleCtrlHandler, TRUE);
    while (WaitForSingleObject(shutdown_wait.get(), 1000) == WAIT_TIMEOUT) {
        if (IsInteractiveUiRunningInSession(self_session)) {
            break;
        }
    }
    SetConsoleCtrlHandler(&WorkerConsoleCtrlHandler, FALSE);
    g_console_stop_event.store(nullptr, std::memory_order_release);

    // Strict race-free teardown ordering
    engine.stop_host();
    capture.StopCaptureLoop();
    audio.Shutdown();
    worker_running.store(false, std::memory_order_release);
    input_cv.notify_all();
    if (input_thread.joinable()) input_thread.join();
    input.Shutdown();
    encoder.Shutdown();
    vdd.SetPrivacyBlankEnabled(false);
    vdd.RestoreOriginalTopology();
    SetHostKeepAwake(false);
    return S_OK;
}

ServiceDiagnostics VeloxService::QueryDiagnostics() {
    ServiceDiagnostics diag{};
    diag.active_console_session_id = WTSGetActiveConsoleSessionId();

    DWORD self_session = 0xFFFFFFFFu;
    if (ProcessIdToSessionId(GetCurrentProcessId(), &self_session)) {
        diag.running_in_session0 = (self_session == 0);
    }

    wil::unique_schandle scm(OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT));
    if (!scm) {
        diag.status_message = "Unable to query Service Control Manager";
        return diag;
    }

    wil::unique_schandle svc(OpenServiceW(scm.get(), kServiceName, SERVICE_QUERY_STATUS));
    if (!svc) {
        diag.installed = false;
        diag.running = false;
        diag.status_message =
            "VeloxRemoteSvc not installed (run VeloxRemoteSvc.exe --install as Administrator for UAC/lock-screen streaming)";
        return diag;
    }

    diag.installed = true;
    SERVICE_STATUS_PROCESS ssp{};
    DWORD bytes_needed = 0;
    if (QueryServiceStatusEx(svc.get(), SC_STATUS_PROCESS_INFO, reinterpret_cast<LPBYTE>(&ssp), sizeof(ssp),
                             &bytes_needed)) {
        diag.current_state = ssp.dwCurrentState;
        diag.running = (ssp.dwCurrentState == SERVICE_RUNNING);
        diag.status_message = "VeloxRemoteSvc: " + ServiceStateToString(ssp.dwCurrentState);
    } else {
        diag.status_message = "VeloxRemoteSvc installed (status unavailable)";
    }
    return diag;
}

int VeloxService::RunCommandLine(int argc, wchar_t* argv[]) {
    if (argc < 2 || !argv) {
        return SUCCEEDED(RunServiceDispatcher()) ? 0 : 1;
    }

    const std::wstring_view arg(argv[1]);
    if (arg == L"--install") {
        return SUCCEEDED(InstallService()) ? 0 : 1;
    }
    if (arg == L"--uninstall") {
        return SUCCEEDED(UninstallService()) ? 0 : 1;
    }
    if (arg == L"--service") {
        return SUCCEEDED(RunServiceDispatcher()) ? 0 : 1;
    }
    if (arg == L"--worker") {
        uint16_t port = 47989;
        if (argc >= 3 && argv[2]) {
            const unsigned long parsed = wcstoul(argv[2], nullptr, 10);
            if (parsed > 0 && parsed <= 65535) {
                port = static_cast<uint16_t>(parsed);
            }
        }
        return SUCCEEDED(RunInteractiveHostWorker(port)) ? 0 : 1;
    }
    if (arg == L"--status") {
        const auto d = QueryDiagnostics();
        return d.running ? 0 : 2;
    }
    return 1;
}

} // namespace velox::service
