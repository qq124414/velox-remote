; =============================================================================
; Velox Remote — Windows Production Installer (Inno Setup 6)
; Produces: dist\VeloxRemote-Setup-0.1.0-x64.exe
;
; Staging directory contract (populated by scripts\build_windows.ps1 -Package):
;   platforms\windows\build\stage\
;     ├── VeloxRemoteUI.exe          (Unpackaged WinUI 3 / Windows App SDK 1.6+)
;     ├── VeloxRemoteSvc.exe         (Session 0 LocalSystem SCM Service)
;     ├── vx_ffi.dll                 (Shared Rust QUIC/FEC/Input/Sync Core)
;     ├── vx-relay.exe               (Standalone Signaling & Relay Server)
;     ├── app.manifest               (PerMonitorV2 / longPathAware / asInvoker)
;     └── <WinUI 3 XBF/PRI/AppSDK runtime payloads & optional ViGEmClient.dll>
; =============================================================================

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif
#ifndef AppArch
  #define AppArch "x64"
#endif
#ifndef StageDir
  #define StageDir "..\build\stage"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\..\dist"
#endif

#define AppName "Velox Remote"
#define AppPublisher "Velox Remote"
#define AppURL "https://github.com/qq124414/velox-remote"
#define AppExeName "VeloxRemoteUI.exe"
#define ServiceExeName "VeloxRemoteSvc.exe"
#define RelayExeName "vx-relay.exe"

[Setup]
; NOTE: Double opening brace escapes '{' in Inno Setup AppId GUID.
AppId={{A7F4C2E1-6B9D-4F3A-9C1E-8D2B5A7E4C10}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
AppUpdatesURL={#AppURL}/releases
DefaultDirName={autopf}\Velox Remote
DefaultGroupName={#AppName}
AllowNoIcons=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
#if LowerCase(AppArch) == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
MinVersion=10.0.19041
SetupIconFile=..\assets\velox.ico
OutputDir={#OutputDir}
OutputBaseFilename=VeloxRemote-Setup-{#AppVersion}-{#AppArch}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no
UninstallDisplayIcon={app}\{#AppExeName},0
UninstallDisplayName={#AppName} {#AppVersion}
VersionInfoVersion={#AppVersion}.0
VersionInfoProductName={#AppName}
VersionInfoCompany={#AppPublisher}
VersionInfoDescription=Velox Remote 4K@120Hz / 2K@170Hz P2P Remote Streaming Installer

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "installservice"; Description: "Install Session 0 unattended host service (advanced: for UAC and lock-screen control)"; GroupDescription: "Optional Unattended Service:"; Flags: unchecked
Name: "autostart"; Description: "Start Velox Remote automatically when signing in to Windows"; GroupDescription: "Startup Options:"; Flags: unchecked

[Files]
; Core required executables & Rust FFI library (compile fails if any core artifact is missing from build\stage\)
Source: "{#StageDir}\{#AppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\{#ServiceExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\vx_ffi.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\{#RelayExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\app.manifest"; DestDir: "{app}"; Flags: ignoreversion

; WinUI 3 XBF/PRI resources, Windows App SDK runtime payloads, and optional ViGEmClient.dll
Source: "{#StageDir}\*"; DestDir: "{app}"; Excludes: "{#AppExeName},{#ServiceExeName},vx_ffi.dll,{#RelayExeName},app.manifest,*.pdb,*.lib,*.exp"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Registry]
; Optional user-level tray autostart (never runs elevated)
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "VeloxRemote"; ValueData: """{app}\{#AppExeName}"""; Flags: uninsdeletevalue; Tasks: autostart

[Run]
; Register and start Session 0 LocalSystem SCM service when selected by user
Filename: "{app}\{#ServiceExeName}"; Parameters: "--install"; StatusMsg: "Installing and starting Session 0 VeloxRemoteSvc..."; Flags: runhidden waituntilterminated; Tasks: installservice

; Launch WinUI 3 client under the original unelevated desktop user token (matches app.manifest asInvoker)
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
; Cleanly stop and unregister Session 0 VeloxRemoteSvc before removing binaries
Filename: "{app}\{#ServiceExeName}"; Parameters: "--uninstall"; RunOnceId: "UninstallVeloxRemoteSvc"; Flags: runhidden waituntilterminated

[Code]
// Stop any existing VeloxRemoteSvc instance prior to in-place upgrade file copy
// so VeloxRemoteSvc.exe and vx_ffi.dll are never file-locked by SCM.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  Result := '';
  Exec(ExpandConstant('{sys}\sc.exe'), 'stop VeloxRemoteSvc', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(500);
  // Remove any previously installed legacy background service when unattended service task is unchecked
  // so VeloxRemoteSvc never shadows VeloxRemoteUI with a duplicate LAN host.
  if not WizardIsTaskSelected('installservice') then
  begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'delete VeloxRemoteSvc', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    Sleep(250);
  end;
end;

// Ensure VeloxRemoteSvc is stopped before file removal even if --uninstall was skipped or already removed.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  ResultCode: Integer;
begin
  if CurUninstallStep = usUninstall then
  begin
    Exec(ExpandConstant('{sys}\sc.exe'), 'stop VeloxRemoteSvc', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
    Sleep(300);
  end;
end;
