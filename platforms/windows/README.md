# Velox Remote — Windows Native WinUI 3 / Fluent Design 2 & Direct3D 11

Native Windows 10 (21H2+) & Windows 11 host and client for **Velox Remote**, delivering ultra-low-latency **4K@120Hz / 2K@170Hz, 4:4:4 True Color, HDR10 (BT.2020 PQ)** P2P streaming over QUIC (`libvx_ffi`) with zero-copy GPU capture/decode, separated hardware cursors, virtual displays, virtual Xbox 360 gamepads with rumble, and Session 0 UAC/Lock-Screen service continuity.

---

## Architecture & Directory Layout (`platforms/windows/`)

```text
platforms/windows/
├── CMakeLists.txt                       # Builds VeloxMediaCore (static/shared) & VeloxRemoteSvc (Session 0)
├── vcpkg.json                           # wil, cppwinrt, vigemclient, nlohmann-json
├── app.manifest                         # PerMonitorV2, longPathAware, UTF-8, Windows 10/11 GUID, asInvoker
├── Package.appxmanifest                 # Optional MSIX client packaging template (omitted for unpackaged builds)
├── VeloxRemote.sln                      # Visual Studio 2022 solution
├── VeloxRemoteUI.vcxproj                # MSBuild WinUI 3 C++/WinRT project (WindowsPackageType=None primary)
├── assets/
│   ├── velox.ico                        # Multi-res Windows icon (16, 32, 48, 64, 128, 256 px PNG-ICO)
│   └── velox-logo.svg                   # Master brand SVG copy (1:1 with ../../assets/logo/velox-logo.svg)
├── installer/
│   └── VeloxRemote.iss                  # Inno Setup 6 script -> dist/VeloxRemote-Setup-0.1.0-x64.exe
├── scripts/
│   └── build_windows.ps1                # End-to-end Cargo + CMake/vcpkg + MSBuild + -Package automation
└── src/
    ├── bridge/
    │   └── VxCoreBridge.{h,cpp}         # C++20 RAII bridge over all 65 symbols in ../../include/vx_core.h
    ├── media/
    │   ├── DxgiCapture.{h,cpp}          # IDXGIOutput5::DuplicateOutput1 + multi-monitor combined + Idle VRR + cursor-lock detect
    │   ├── VideoEncoder.{h,cpp}         # Dynamic NVENC ULL (P1, 0 B-frames, 4:4:4/HDR10) + MF D3D11VA fallback
    │   ├── VideoDecoder.{h,cpp}         # MediaFoundation D3D11VA zero-copy decode -> ID3D11Texture2D
    │   ├── D3D11SwapChainRenderer.{h,cpp} # IDXGISwapChain3 FLIP_DISCARD + HDR10 + WIC PNG screenshot + MF MP4 recorder
    │   ├── WasapiAudioEngine.{h,cpp}    # Process-Tree Loopback + isolated mute + Virtual Mic cable routing + MF Opus MFT
    │   ├── HostInputInjector.{h,cpp}    # SendInput + KEYEVENTF_UNICODE + Windows Ink Pen + Privacy input lock + ViGEmBus + Power/Clipboard
    │   └── VirtualDisplayManager.{h,cpp}# Virtual-Display-Driver / SudoVDA + exact VDD DXGI index resolve + WDA_EXCLUDEFROMCAPTURE
    ├── service/
    │   └── VeloxService.{h,cpp}         # Session 0 LocalSystem SCM service + SetThreadExecutionState keep-awake
    └── ui/                              # 100% Native WinUI 3 / Fluent Design 2 / DirectComposition
        ├── pch.{h,cpp}                  # Precompiled WinUI 3, WIL, Windows App SDK, nlohmann-json & vx_core.h headers
        ├── resource.h / VeloxRemote.rc  # Win32 embedded icon (IDI_VELOX_APP -> assets/velox.ico) & version info
        ├── MotionHelpers.h              # DirectComposition SpringScalar/SpringVector3 presets (R=0.28/0.38/0.42/0.15/0.22s)
        ├── VeloxAppState.{h,cpp}        # Thread-safe controller orchestrating VxCoreBridge & media pipelines (primary + secondary)
        ├── VeloxLocalize.h              # Pure single-language zh-Hans / en localization (VXL)
        ├── VeloxSurfaceKit.h            # RokBot Sand WinUI 3 primitives (SandCard, CircleIconButton, StatusBadge, SegmentButton)
        ├── VeloxTheme.xaml              # RokBot Sand adaptive Light (#FCFCFC/#FFFFFF/#141414) & Dark (#141414/#1E1E22/#F5F5F7) + Cascadia Mono Tabular
        ├── App.xaml{,.h,.cpp}           # Unpackaged MddBootstrapInitialize2 entry + Shell_NotifyIconW system tray
        ├── MainWindow.{idl,xaml,.xaml.h,.xaml.cpp}              # MicaBackdrop (BaseAlt) + CompactOverlay DesktopAcrylicBackdrop + NavigationView
        ├── SecondaryMonitorWindow.{idl,xaml,.xaml.h,.xaml.cpp}  # Dedicated secondary-monitor pop-out window with independent SwapChainPanel
        ├── LobbyPage.{idl,xaml,.xaml.h,.xaml.cpp}               # Local Host Hero Card (9-digit ID / 6-digit PIN), Quick Connect, Loopback, WOL Device Grid
        ├── StreamPage.{idl,xaml,.xaml.h,.xaml.cpp}              # Full-bleed SwapChainPanel + cross-OS keymap + WM_POINTER pen + auto FPS mouse lock + XInput
        ├── FloatingHudControl.{idl,xaml,.xaml.h,.xaml.cpp}      # Magnetic glass pill + grouped drawer (画面/操控/工具), screenshot/MP4, voice, power & reconnect banner
        ├── FilesPage.{idl,xaml,.xaml.h,.xaml.cpp}               # Dual-pane local/remote file explorer + recursive folder push/pull + pause/resume/cancel queue
        └── SettingsPage.{idl,xaml,.xaml.h,.xaml.cpp}            # Preferences (auto-match resolution, theme, language) + live NVENC / ViGEmBus / VDD / VeloxRemoteSvc diagnostics
```

---

## Prerequisites (Windows 10 21H2+ / Windows 11, x64 or ARM64)

1. **Visual Studio 2022 (17.10+)** with:
   - *Desktop development with C++* (MSVC v143 toolset, Windows 11 SDK `10.0.22621.0+`)
   - *Windows application development* (**Windows App SDK 1.6+** C++ templates & NuGet restore)
2. **Rust Toolchain (`1.80+`, `x86_64-pc-windows-msvc` or `aarch64-pc-windows-msvc`)** — compiles `vx-ffi` with zero CMake dependencies (`ring`-only).
3. **CMake `3.26+`** and **`vcpkg`** (`VCPKG_ROOT` environment variable set) for `wil`, `cppwinrt`, `vigemclient`, and `nlohmann-json`.
4. **Windows App Runtime 1.6 Redistributable** (installed automatically on dev machines or deployed alongside unpackaged binaries).
5. **Inno Setup 6 (`ISCC.exe`)** *(for building the `.exe` installer)*: Install via `winget install JRSoftware.InnoSetup` or `choco install innosetup`.

---

## Build Instructions

### Step 1 — Build the Shared Rust Core (`vx_ffi.dll`, `vx_ffi.dll.lib`, and `vx-relay.exe`)

From the repository root:

```powershell
cargo build --release -p vx-ffi -p vx-relay
```

This produces `target\release\vx_ffi.dll`, `target\release\vx_ffi.dll.lib` (all 65 C99 symbols declared in `include\vx_core.h`), and the standalone signaling/relay binary `target\release\vx-relay.exe`.

### Step 2 — Build `VeloxMediaCore` & Session 0 `VeloxRemoteSvc` (CMake + vcpkg)

```powershell
cmake -B platforms/windows/build/x64 -S platforms/windows `
  -G "Visual Studio 17 2022" -A x64 `
  -DCMAKE_TOOLCHAIN_FILE="$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake"

cmake --build platforms/windows/build/x64 --config Release --parallel
```

Outputs:
- `platforms/windows/build/x64/Release/VeloxMediaCore.lib`
- `platforms/windows/build/x64/Release/VeloxRemoteSvc.exe`

### Step 3 — Build the Native WinUI 3 App (`VeloxRemoteUI.vcxproj` / `VeloxRemote.sln`)

**Unpackaged Primary Build (Recommended — coexists cleanly with Session 0 service & WHQL drivers):**

```powershell
msbuild platforms/windows/VeloxRemote.sln `
  /t:Restore,Build `
  /p:Configuration=Release `
  /p:Platform=x64 `
  /p:VeloxMediaCoreLibDir="$PWD\platforms\windows\build\x64\Release" `
  /p:VeloxRustLibDir="$PWD\target\x86_64-pc-windows-msvc\release"
```

Launch `platforms/windows/bin/x64/Release/VeloxRemoteUI.exe` (`MddBootstrapInitialize2` automatically binds Windows App Runtime 1.6+, and `vx_ffi.dll` is staged next to the executable).

**Optional Packaged MSIX Client-Only Build:**

```powershell
msbuild platforms/windows/VeloxRemote.sln `
  /t:Restore,Build `
  /p:Configuration=Release `
  /p:Platform=x64 `
  /p:VeloxPackaged=true
```

**One-Command Automated Build & Packaging (`scripts/build_windows.ps1 -Package`):**

```powershell
# Builds vx-ffi + vx-relay, VeloxMediaCore + VeloxRemoteSvc, VeloxRemoteUI.exe,
# stages runtime payloads into platforms/windows/build/stage/, and packages:
#   - dist/VeloxRemote-0.1.0-win64-portable.zip
#   - dist/VeloxRemote-Setup-0.1.0-x64.exe  (via Inno Setup 6 ISCC.exe)
#   - dist/SHA256SUMS-windows.txt
.\platforms\windows\scripts\build_windows.ps1 -Configuration Release -Arch x64 -Package

# In CI (fail if Inno Setup ISCC.exe is missing):
.\platforms\windows\scripts\build_windows.ps1 -Configuration Release -Arch x64 -Package -RequireInstaller
```

### Packaging Details (`installer/VeloxRemote.iss`)

When `-Package` is passed, `build_windows.ps1` populates `platforms/windows/build/stage/` with the full unpackaged runtime tree:

- `VeloxRemoteUI.exe` — WinUI 3 / Windows App SDK 1.6+ client (`PerMonitorV2`, `asInvoker`)
- `VeloxRemoteSvc.exe` — Session 0 `LocalSystem` SCM service for UAC, Lock-Screen & reboot access
- `vx_ffi.dll` — Shared Rust QUIC/FEC/Input/Sync FFI library
- `vx-relay.exe` — Standalone signaling & relay server
- `app.manifest` — DPI awareness & execution level metadata
- All WinUI 3 XBF/PRI resources, Windows App SDK runtime payloads, and optional `ViGEmClient.dll`

From `platforms/windows/build/stage/`, packaging produces two distributable artifacts in `dist/`:

1. **Portable ZIP (`dist/VeloxRemote-0.1.0-win64-portable.zip`)**: Zero-install archive extractable anywhere.
2. **Inno Setup 6 Installer (`dist/VeloxRemote-Setup-0.1.0-x64.exe`)**:
   - Targets Windows 10 2004+ / Windows 11 x64 (`ArchitecturesAllowed=x64compatible`, `ArchitecturesInstallIn64BitMode=x64compatible`, modern wizard style).
   - Creates Start Menu shortcuts, optional Desktop shortcut, optional user sign-in autostart, and a clean uninstaller.
   - Provides a user checkbox task to register and start `VeloxRemoteSvc` (`VeloxRemoteSvc.exe --install`) during setup and cleanly stop/remove it (`VeloxRemoteSvc.exe --uninstall`) on uninstall or before in-place upgrades.
   - Launches `VeloxRemoteUI.exe` unelevated (`runasoriginaluser`) after installation.

You can also compile the installer directly after staging:

```powershell
ISCC.exe platforms\windows\installer\VeloxRemote.iss `
  /DAppVersion=0.1.0 /DAppArch=x64 `
  /DStageDir="$PWD\platforms\windows\build\stage" `
  /DOutputDir="$PWD\dist"
```

---

## Optional Host Drivers & Session 0 Service Setup

Velox Remote gracefully degrades when optional host drivers are absent and reports live status in **Settings → Windows Hardware & Driver Diagnostics**:

1. **Virtual Xbox 360 Gamepad + Rumble:** Install WHQL-signed [ViGEmBus](https://github.com/nefarius/ViGEmBus/releases).
2. **Headless 4K@120Hz / 2K@170Hz Virtual Display & Privacy Blank:** Install WHQL-signed [Virtual-Display-Driver (MttVDD)](https://github.com/VirtualDrivers/Virtual-Display-Driver) or [SudoVDA](https://github.com/ClassicOldSong/VirtualDisplayDriver).
3. **Session 0 LocalSystem Service (UAC, Ctrl+Alt+Del & Reboot Lock-Screen Access):** Run in an elevated PowerShell prompt:

```powershell
.\platforms\windows\build\Release\VeloxRemoteSvc.exe --install
# Or remove cleanly with:
.\platforms\windows\build\Release\VeloxRemoteSvc.exe --uninstall
```
