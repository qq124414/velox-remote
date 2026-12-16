#pragma once

#include <windows.h>
#include <wil/resource.h>

#include <atomic>
#include <cstdint>
#include <string>
#include <string_view>

namespace velox::service {

/// Live Windows Service Control Manager (SCM) diagnostic report for `VeloxRemoteSvc`.
struct ServiceDiagnostics {
    bool installed = false;
    bool running = false;
    DWORD current_state = SERVICE_STOPPED;
    DWORD active_console_session_id = 0xFFFFFFFF;
    bool running_in_session0 = false;
    std::string status_message;
};

/// Production Session 0 `LocalSystem` SCM Service (`VeloxRemoteSvc`).
/// Launches and supervises the interactive host capture/input worker across reboot,
/// `Winlogon` lock screen, and UAC secure desktops via `WTSGetActiveConsoleSessionId`,
/// `WTSQueryUserToken`, `DuplicateTokenEx`, and `CreateProcessAsUserW`.
class VeloxService final {
public:
    static constexpr wchar_t kServiceName[] = L"VeloxRemoteSvc";
    static constexpr wchar_t kServiceDisplayName[] = L"Velox Remote Host Service";
    static constexpr wchar_t kServiceDescription[] =
        L"Runs zero-copy GPU host streaming and secure desktop input injection across reboot, lock screen, and UAC.";

    /// Dispatches CLI flags: `--install`, `--uninstall`, `--service`, `--worker`, `--status`.
    /// Returns standard process exit code (0 = success).
    static int RunCommandLine(int argc, wchar_t* argv[]);

    /// Installs `VeloxRemoteSvc` as `LocalSystem` (`SERVICE_AUTO_START`) with auto-restart recovery.
    static HRESULT InstallService(std::wstring_view executable_path = {});

    /// Stops and deletes `VeloxRemoteSvc` from the Service Control Manager.
    static HRESULT UninstallService();

    /// Enters the SCM service control dispatcher loop (`--service`).
    static HRESULT RunServiceDispatcher();

    /// Runs the interactive host capture/encode/audio/input worker inside the active user desktop (`--worker`).
    static HRESULT RunInteractiveHostWorker(uint16_t host_port = 47989);

    /// Prevents or releases Windows host sleep/display-off via `SetThreadExecutionState`
    /// (`ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED` while streaming, `ES_CONTINUOUS` on idle).
    static void SetHostKeepAwake(bool keep_awake) noexcept;

    /// Queries real SCM installation & running status for `SettingsPage` diagnostics.
    [[nodiscard]] static ServiceDiagnostics QueryDiagnostics();

private:
    static void WINAPI ServiceMain(DWORD argc, LPWSTR* argv);
    static DWORD WINAPI ServiceCtrlHandlerEx(DWORD control, DWORD event_type, LPVOID event_data, LPVOID context);

    static void ReportServiceStatus(DWORD current_state, DWORD win32_exit_code, DWORD wait_hint_ms);
    static void MonitorAndSuperviseLoop();
    static bool LaunchWorkerInSession(DWORD session_id, wil::unique_handle& out_process_handle);
    static bool AcquireSessionPrimaryToken(DWORD session_id, wil::unique_handle& out_primary_token);
    static bool EnablePrivilege(HANDLE token, LPCWSTR privilege_name);
    static std::wstring GetCurrentExecutablePath();

    static SERVICE_STATUS_HANDLE status_handle_;
    static SERVICE_STATUS service_status_;
    static wil::unique_event stop_event_;
    static wil::unique_event session_change_event_;
    static std::atomic<DWORD> active_session_id_;
};

} // namespace velox::service
