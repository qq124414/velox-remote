# Velox Remote — Official Vendor Whitepaper Architecture & QA Compliance Checklist

> **Document Owner:** `spec-lead`  
> **Target Audience:** `macos-media`, `macos-ui`, `ohos-ndk`, `ohos-arkui`, `win-media`, `win-ui`, `android-ndk`, `android-ui`, `qa-auditor`  
> **Companion Specs:** [`OPEN_SOURCE_STACK.md`](./OPEN_SOURCE_STACK.md) · [`DESIGN_SYSTEM.md`](./DESIGN_SYSTEM.md) · [`include/vx_core.h`](../include/vx_core.h)

---

## 1. Global Cross-Platform Architectural Invariants

Before inspecting platform-specific vendor rules, every platform specialist MUST obey these four cross-cutting invariants:

1. **Single ABI Boundary (`include/vx_core.h`):** All transport, QUIC, mDNS, STUN, RS-FEC, pacer, ABR, touch-inertia physics, file transfer, and telemetry aggregation live strictly in `libvx_ffi`. Platform targets MUST NOT re-implement networking, FEC, or touch-inertia math in Swift, ArkTS, C++, or Kotlin.
2. **Non-Blocking FFI Callback Discipline:** `VxClientCallbacks` and `VxHostCallbacks` are invoked from Rust worker threads. Platform callbacks MUST NEVER perform blocking I/O, acquire UI main-thread locks synchronously, or call back into mutating `vx_engine_*` lifecycle functions (`vx_engine_disconnect`/`vx_engine_destroy`) synchronously from inside a callback. Copy or hand off buffers to bounded lock-free queues / dispatch queues immediately.
3. **Zero Stubs / Zero Fake Telemetry:** Every platform media bridge and UI screen must wire to real vendor SDK APIs and real `VxTelemetrySnapshot` / `vx_engine_poll_devices_json` calls. Fake random FPS timers, `todo!()`, empty codec stubs, or hardcoded mock device arrays are automatic QA failures.
4. **Graceful Optional Driver / Hardware Fallback:** Where OS permissions (macOS Screen Recording / Accessibility) or optional kernel drivers (Windows `ViGEmBus` / `Virtual-Display-Driver`) are missing, the app MUST NOT crash; it must surface actionable status in Settings Diagnostics and continue operating with reduced capability.

---

## 2. macOS Whitepaper Specification (Apple HIG + SwiftPM + `.app` Bundle)

### 2.1 Verifiable Directory Tree (`platforms/macos/`)

```text
platforms/macos/
├── Package.swift                             # Swift 5.10+, platforms: [.macOS(.v14)]
├── Resources/
│   ├── Info.plist                            # TCC UsageDescriptions, Bonjour, LSMinimumSystemVersion
│   └── VeloxRemote.entitlements              # Hardened Runtime + network/audio entitlements
├── Scripts/
│   └── package_app.sh                        # Builds release SwiftPM binary -> VeloxRemote.app + ad-hoc/DevID codesign
└── Sources/
    ├── CVeloxCore/
    │   ├── include/
    │   │   ├── module.modulemap              # Exposes ../../../../../include/vx_core.h to Swift
    │   │   └── vx_core_bridge.h              # Thin umbrella importing vx_core.h
    │   └── shim.c                            # Empty C TU required by SwiftPM C targets
    ├── VeloxMedia/                           # Owned by macos-media
    │   ├── Capture/
    │   │   ├── ScreenCaptureEngine.swift     # ScreenCaptureKit SCStream (video + system audio)
    │   │   ├── VirtualDisplayManager.swift   # CGVirtualDisplay lifecycle + Privacy Blank NSWindow
    │   │   └── HardwareCursorTracker.swift   # NSCursor/CGSCopyCurrentCursor -> shape_hash + BGRA
    │   ├── Codec/
    │   │   ├── VideoToolboxEncoder.swift     # VTCompressionSession (LowLatencyRateControl, HEVC 4:4:4/10bit)
    │   │   └── VideoToolboxDecoder.swift     # VTDecompressionSession (HEVC/AV1/H264 -> CVPixelBuffer)
    │   ├── Render/
    │   │   ├── MetalStreamRenderer.swift     # MTKView/CAMetalLayer + CVMetalTextureCache + EDR/HDR10 + cursor quad
    │   │   └── Shaders.metal                 # BT.709 / BT.2020 PQ / YUV 4:4:4 + BGRA cursor shaders
    │   ├── Audio/
    │   │   └── OpusAudioEngine.swift         # AudioToolbox kAudioFormatOpus + AVAudioEngine/HALOutput
    │   └── Input/
    │       ├── HostInputInjector.swift       # CGEventPost + Accessibility AXIsProcessTrusted check
    │       └── GameControllerBridge.swift    # GCController + CoreHaptics CHHapticEngine rumble
    └── VeloxRemoteApp/                       # Owned by macos-ui
        ├── VeloxRemoteApp.swift              # @main SwiftUI App + NSApplicationDelegate
        ├── Core/
        │   ├── VeloxEngineController.swift   # @Observable bridge wrapping VxEngine* + FFI callbacks
        │   └── DesignTokens.swift            # Exact DESIGN_SYSTEM.md colors, typography & VeloxMotion springs
        ├── Views/
        │   ├── MainShellView.swift           # NavigationSplitView / Left Rail (Remote, Files, Settings)
        │   ├── LobbyView.swift               # Local Host Hero Card + Quick Connect Bar + Discovered Device Grid
        │   ├── StreamWindowView.swift        # Full-bleed MetalStreamView + Input capture NSViewRepresentable
        │   ├── FloatingHudView.swift         # Edge-docked magnetic pill + flat 1st-level glass drawer
        │   ├── FileTransferView.swift        # Drag-and-drop BLAKE3 transfer queue
        │   └── SettingsView.swift            # Preferences + TCC/Hardware Diagnostics
        └── Components/
            ├── DeviceCardView.swift          # OS icon, online pulse, LAN/IPv6/4K120/4:4:4/HDR badges
            └── TelemetryStripView.swift      # .monospacedDigit() + .contentTransition(.numericText())
```

### 2.2 Required `Info.plist` & Entitlements Schema

* **`Resources/Info.plist` (Mandatory Keys):**
  * `CFBundleIdentifier`: `com.veloxremote.macos`
  * `CFBundlePackageType`: `APPL`, `LSMinimumSystemVersion`: `14.0`, `NSHighResolutionCapable`: `true`
  * `NSScreenCaptureUsageDescription`: Explains ScreenCaptureKit desktop & system audio streaming
  * `NSMicrophoneUsageDescription`: Explains remote microphone passthrough
  * `NSLocalNetworkUsageDescription`: Explains mDNS LAN peer discovery (`_velox-remote._udp.local.`)
  * `NSBonjourServices`: `["_velox-remote._udp"]`
* **`Resources/VeloxRemote.entitlements`:**
  * `com.apple.security.app-sandbox`: **`false`** *(Required by Apple policy: unsandboxed Direct Distribution / Developer ID is mandatory because `CGEventPost` host input injection and `CGVirtualDisplay` are blocked under Mac App Sandbox).*
  * `com.apple.security.network.client`: `true`
  * `com.apple.security.network.server`: `true`
  * `com.apple.security.device.audio-input`: `true`
  * Built & signed with **Hardened Runtime** (`codesign --force --options runtime --entitlements Resources/VeloxRemote.entitlements`).

### 2.3 Lifecycle & Build Verification Rules
* **App Bundle Requirement:** TCC prompts (`ScreenCaptureKit` & `Accessibility`) fail or crash if run from a bare SwiftPM executable without an `Info.plist` bundle. `Scripts/package_app.sh` MUST assemble `VeloxRemote.app/Contents/{MacOS/VeloxRemoteApp,Info.plist,Frameworks/libvx_ffi.dylib}` (or static-link `libvx_ffi.a`) and ad-hoc sign it for local testing.
* **Host Build Gate:** `swift build --package-path platforms/macos -c release` MUST succeed on this Apple Silicon Mac with **0 errors**.

---

## 3. HarmonyOS NEXT Whitepaper Specification (Huawei Stage Model 3-Layer Architecture)

### 3.1 Strict 3-Layer Directory Tree (`platforms/harmonyos/`)

Follows Huawei's official **Multi-Device 3-Layer Application Architecture** (`commons` -> `features` -> `products/default`) with zero upward or cyclic imports:

```text
platforms/harmonyos/
├── AppScope/
│   ├── app.json5                             # bundleName: "com.velox.remote", versionCode, minAPIVersion: 12
│   └── resources/base/{element,media}/       # App icon, strings, layered icon
├── build-profile.json5                       # Project-level: compileSdkVersion 12+, compatibleSdkVersion 12, useNormalizedOHMUrl: true
├── hvigorfile.ts                             # Project-level: export default { system: appTasks, plugins: [] }
├── hvigor/
│   └── hvigor-config.json5                   # modelVersion "5.0.0"
├── oh-package.json5                          # Workspace root dependencies
├── commons/                                  # LAYER 1: Common Capability Layer (HARs only — NEVER imports features/products)
│   ├── vx_core_napi/                         # Owned by ohos-ndk (Static HAR wrapping native C++ + libvx_ffi.so)
│   │   ├── oh-package.json5                  # "@velox/core_napi"
│   │   ├── build-profile.json5               # externalNativeOptions -> CMakeLists.txt, abiFilters: ["arm64-v8a", "x86_64"]
│   │   ├── hvigorfile.ts                     # harTasks
│   │   ├── Index.ets                         # Typed ArkTS facade over NAPI module
│   │   └── src/main/
│   │       ├── module.json5                  # type: "har"
│   │       ├── cpp/
│   │       │   ├── CMakeLists.txt            # Links libvx_ffi.so, libace_ndk.z.so, libnative_window.so, libnative_media_vdec.so, libnative_media_core.so, libohaudio.so, libace_napi.z.so, libhilog_ndk.z.so
│   │       │   ├── types/libvx_ohos_bridge/index.d.ts
│   │       │   ├── vx_napi_module.cpp        # NAPI exports + threadsafe function (napi_threadsafe_function) for Rust callbacks
│   │       │   ├── vx_xcomponent_surface.cpp # OH_NativeXComponent_RegisterCallback -> OHNativeWindow*
│   │       │   ├── vx_avcodec_decoder.cpp    # OH_VideoDecoder + OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY + HDR Vivid SEI/OBU
│   │       │   └── vx_ohaudio_engine.cpp     # OHAudio AUDIOSTREAM_LATENCY_MODE_FAST + OH_AudioCodec Opus
│   │       └── libs/arm64-v8a/               # Target placement for cross-compiled libvx_ffi.so
│   └── design_system/                        # Owned by ohos-arkui (Static HAR)
│       ├── oh-package.json5                  # "@velox/design_system"
│       ├── build-profile.json5
│       ├── hvigorfile.ts                     # harTasks
│       ├── Index.ets
│       └── src/main/
│           ├── module.json5                  # type: "har"
│           └── ets/
│               ├── tokens/VeloxTokens.ets    # Exact DESIGN_SYSTEM.md hex colors, radii, spacing, typography
│               ├── motion/VeloxMotion.ets    # curves.springMotion & curves.responsiveSpringMotion presets
│               ├── layout/BreakpointSystem.ets # sm (<600vp), md (600-840vp), lg (>=840vp)
│               └── components/               # GlassSurface, StatusBadge, TelemetryChip
├── features/                                 # LAYER 2: Basic Feature Layer (HARs — imports ONLY commons/*, NEVER sibling features)
│   ├── lobby/                                # "@velox/feature_lobby": Host Identity Card, Quick Connect, Discovered Device Grid
│   ├── stream/                               # "@velox/feature_stream": XComponent canvas, Floating Pill + 1st-Level Drawer, Virtual Gamepad, Touch feed
│   ├── files/                                # "@velox/feature_files": DocumentViewPicker + BLAKE3 transfer queue
│   └── settings/                             # "@velox/feature_settings": Touch physics config, codec/relay prefs, diagnostics
└── products/                                 # LAYER 3: Product Customization Layer (Entry HAP — composes features + commons)
    └── default/
        ├── oh-package.json5                  # Depends on @velox/core_napi, @velox/design_system, @velox/feature_*
        ├── build-profile.json5
        ├── hvigorfile.ts                     # hapTasks
        └── src/main/
            ├── module.json5                  # EntryAbility, requestPermissions, backgroundModes
            ├── resources/base/profile/main_pages.json
            └── ets/
                ├── entryability/EntryAbility.ets # UIAbility lifecycle, immersive window, keepScreenOn, backgroundTaskManager
                └── pages/Index.ets           # Adaptive Navigation / Tabs shell routing to features/*
```

### 3.2 Mandatory HarmonyOS Configuration Schemas

* **Root `build-profile.json5`:**
  ```json5
  {
    "app": {
      "signingConfigs": [],
      "products": [{
        "name": "default",
        "signingConfig": "default",
        "compatibleSdkVersion": "5.0.0(12)",
        "runtimeOS": "HarmonyOS"
      }],
      "buildModeSet": [
        { "name": "debug" },
        { "name": "release" }
      ]
    },
    "modules": [
      { "name": "default", "srcPath": "./products/default", "targets": [{ "name": "default", "applyToProducts": ["default"] }] },
      { "name": "vx_core_napi", "srcPath": "./commons/vx_core_napi" },
      { "name": "design_system", "srcPath": "./commons/design_system" },
      { "name": "lobby", "srcPath": "./features/lobby" },
      { "name": "stream", "srcPath": "./features/stream" },
      { "name": "files", "srcPath": "./features/files" },
      { "name": "settings", "srcPath": "./features/settings" }
    ]
  }
  ```
* **`products/default/src/main/module.json5` Required Permissions & Background Modes:**
  * `requestPermissions`:
    * `ohos.permission.INTERNET`
    * `ohos.permission.GET_NETWORK_INFO`
    * `ohos.permission.KEEP_BACKGROUND_RUNNING` (with `reason` + `usedScene`)
    * `ohos.permission.MICROPHONE` (with `reason` + `usedScene`, runtime requested on Mic Passthrough)
    * `ohos.permission.VIBRATE`
    * `ohos.permission.READ_PASTEBOARD` (with `reason` + `usedScene`, for clipboard sync)
  * `abilities[0]` (`EntryAbility`):
    * `backgroundModes`: `["audioPlayback", "dataTransfer"]`
    * `orientation`: `"auto_rotation_unspecified"` (supports portrait lobby + landscape streaming + foldable unfold)

### 3.3 Stage Model Lifecycle & Threading Rules
* `EntryAbility.onWindowStageCreate`: Configures `setWindowLayoutFullScreen(true)`, dark status bar content (`#F3F6FC`), and exposes `windowClass` for streaming `setWindowKeepScreenOn(true)` and `setWindowSystemBarEnable([])`.
* `EntryAbility.onBackground`: If an active stream or file transfer is running, invokes `backgroundTaskManager.startBackgroundRunning(...)` with `BackgroundMode.AUDIO_PLAYBACK` / `DATA_TRANSFER`; stops it immediately on disconnect or `onForeground` if idle.
* **NAPI Thread Safety:** Every callback coming from Rust (`on_clipboard_text`, `on_rumble`, connection events) MUST cross into ArkTS via `napi_call_threadsafe_function`, NEVER invoking `napi_call_function` directly on a Rust Tokio thread! Video (`on_video_frame`) and audio (`on_audio_packet`) stay 100% inside C++ NDK (`OH_VideoDecoder` / `OHAudio`) with zero ArkTS round-trips.

---

## 4. Windows Whitepaper Specification (Windows App SDK + WinUI 3 + PerMonitorV2 + Session 0 Service)

### 4.1 Verifiable Directory Tree (`platforms/windows/`)

```text
platforms/windows/
├── CMakeLists.txt                            # Builds VeloxMediaCore, VeloxRemoteSvc (Session 0), VeloxRemoteClient
├── vcpkg.json                                # wil, cppwinrt, vigemclient, nlohmann-json (+ optional opus)
├── app.manifest                              # PerMonitorV2, longPathAware, Windows 10/11 GUIDs, asInvoker
├── Package.appxmanifest                      # Optional MSIX packaged identity template (omitted for unpackaged builds)
├── VeloxRemote.sln / VeloxRemoteUI.vcxproj   # MSBuild XAML/WinUI 3 project compiling .xaml -> XBF & linking VeloxMediaCore
├── README.md                                 # Build instructions (VS 2022 + Windows App SDK 1.6+ + vcpkg)
└── src/
    ├── bridge/                               # Owned by win-media
    │   ├── VxCoreBridge.h / .cpp             # RAII wrapper over include/vx_core.h + dynamic/static vx_ffi link
    ├── media/                                # Owned by win-media
    │   ├── DxgiCapture.h / .cpp              # IDXGIOutput5::DuplicateOutput1 + hardware cursor shape hash
    │   ├── VideoEncoder.h / .cpp             # NVENC SDK Ultra-Low-Latency + MediaFoundation D3D11VA fallback
    │   ├── VideoDecoder.h / .cpp             # MediaFoundation D3D11VA low-latency decode -> ID3D11Texture2D
    │   ├── D3D11SwapChainRenderer.h / .cpp   # IDXGISwapChain3 FLIP_DISCARD + ALLOW_TEARING + HDR10 + HLSL 4:4:4/PQ
    │   ├── WasapiAudioEngine.h / .cpp        # IAudioClient3 low-latency loopback capture & playback + Opus
    │   ├── HostInputInjector.h / .cpp        # SendInput + ViGEmBus (vigemclient) Xbox 360 + rumble callback
    │   └── VirtualDisplayManager.h / .cpp    # Virtual-Display-Driver/SudoVDA + SetDisplayConfig + WDA_EXCLUDEFROMCAPTURE privacy
    ├── service/                              # Owned by win-media
    │   └── VeloxService.h / .cpp             # Session 0 LocalSystem SCM service + WTSQueryUserToken + CreateProcessAsUser + UAC Secure Desktop
    └── ui/                                   # Owned by win-ui (WinUI 3 / C++/WinRT)
        ├── App.xaml / App.xaml.cpp           # Unpackaged MddBootstrapInitialize (when unpackaged) + Theme resources
        ├── VeloxTheme.xaml                   # DESIGN_SYSTEM.md Dark/Light brushes, Cascadia Mono tabular styles
        ├── MotionHelpers.h                   # SpringScalarNaturalMotionAnimation & SpringVector3NaturalMotionAnimation helpers
        ├── MainWindow.xaml / .cpp            # MicaBackdrop + NavigationView (Remote, Files, Settings) + custom titlebar
        ├── LobbyPage.xaml / .cpp             # Local Host Hero Card, Quick Connect Bar, Discovered Device GridView
        ├── StreamPage.xaml / .cpp            # SwapChainPanel / Flip-Model HWND host + Raw Input mouse/keyboard/XInput
        ├── FloatingHudControl.xaml / .cpp    # DesktopAcrylicBackdrop magnetic pill + flat 1st-level quick drawer
        ├── FilesPage.xaml / .cpp             # Drag-and-drop BLAKE3 transfer queue
        └── SettingsPage.xaml / .cpp          # Preferences + ViGEmBus / VDD / NVENC / Service diagnostics
```

### 4.2 Mandatory `app.manifest` Schema (Verified)

```xml
<?xml version="1.0" encoding="utf-8"?>
<assembly manifestVersion="1.0" xmlns="urn:schemas-microsoft-com:asm.v1">
  <assemblyIdentity version="1.0.0.0" name="VeloxRemote.Client.app"/>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v2">
    <security>
      <requestedPrivileges xmlns="urn:schemas-microsoft-com:asm.v3">
        <!-- Client UI runs unelevated; privileged UAC/Secure Desktop capture is handled by VeloxRemoteSvc -->
        <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
      </requestedPrivileges>
    </security>
  </trustInfo>
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/> <!-- Windows 10 & 11 -->
    </application>
  </compatibility>
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2, PerMonitor</dpiAwareness>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
      <longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
    </windowsSettings>
  </application>
</assembly>
```

### 4.3 Windows Build, Packaging & Lifecycle Rules
* **Unpackaged vs. Packaged Deployment:** Because Velox Remote integrates with a Session 0 `LocalSystem` host service and WHQL drivers (`ViGEmBus` / `Virtual-Display-Driver`), **Unpackaged WinUI 3** (`MddBootstrapInitialize` in `wWinMain` with `Package.appxmanifest` excluded from unpackaged builds) is the primary installer path; `Package.appxmanifest` is kept only for optional Store-packaged client-only distribution.
* **CMake + MSBuild Interop:** `CMakeLists.txt` compiles the C++ media engine (`VeloxMediaCore`), FFI bridge, and Session 0 service (`VeloxRemoteSvc`) with `vcpkg.json` (`wil`, `cppwinrt`, `vigemclient`, `nlohmann-json`). WinUI 3 `.xaml` files are compiled by MSBuild (`VeloxRemoteUI.vcxproj` referencing `Microsoft.WindowsAppSDK`) which links `VeloxMediaCore` and `vx_ffi.dll.lib`.
* **DXGI Resilience & COM RAII:** All COM interfaces MUST use `wil::com_ptr` (zero raw `Release()` leaks). `DxgiCapture` MUST handle `DXGI_ERROR_ACCESS_LOST` by releasing `IDXGIOutputDuplication`, re-binding thread desktop (`OpenInputDesktop`/`SetThreadDesktop` when running under service worker), and re-creating duplication within `<100 ms`.

---

## 5. Android Whitepaper Specification (Google MAD Architecture + Gradle Version Catalog + NDK CMake)

### 5.1 Verifiable Directory Tree (`platforms/android/`)

Follows Google's official **Modern Android Development (MAD)** layered architecture (`data` -> `domain` -> `ui`) with Unidirectional Data Flow (UDF):

```text
platforms/android/
├── gradle/
│   └── libs.versions.toml                    # Centralized Gradle Version Catalog (AGP, Kotlin, Compose BOM, Material3, Navigation, Lifecycle)
├── settings.gradle.kts
├── build.gradle.kts
├── gradle.properties                         # org.gradle.jvmargs, android.useAndroidX=true
├── scripts/
│   └── build_rust_android.sh                 # Runs cargo-ndk for arm64-v8a & x86_64 -> app/src/main/jniLibs/
└── app/
    ├── build.gradle.kts                      # compileSdk=35, minSdk=29, targetSdk=35, externalNativeBuild.cmake, compose=true
    ├── proguard-rules.pro                    # Keeps JNI native methods & callback entrypoints
    └── src/main/
        ├── AndroidManifest.xml               # Permissions, PiP flags, StreamForegroundService
        ├── jniLibs/
        │   ├── arm64-v8a/                    # Target placement for cargo-ndk libvx_ffi.so
        │   └── x86_64/                       # Target placement for emulator testing
        ├── cpp/                              # Owned by android-ndk
        │   ├── CMakeLists.txt                # Links libvx_ffi.so, mediandk, android, aaudio, log
        │   ├── vx_jni_bridge.cpp             # JNI_OnLoad, JavaVM*, zero-overhead JNI bindings to include/vx_core.h
        │   ├── vx_android_decoder.cpp        # AMediaCodec (KEY_LOW_LATENCY + vendor hints) + ANativeWindow_setFrameRate
        │   └── vx_android_audio.cpp          # AAudio LOW_LATENCY + AMediaCodec audio/opus + mic capture
        └── java/com/velox/remote/            # Owned by android-ui (Strict MAD Layers)
            ├── VeloxApplication.kt           # DI container / AppContainer bootstrapping Repository
            ├── MainActivity.kt               # Edge-to-edge enableEdgeToEdge(), WindowSizeClass, PiP lifecycle
            ├── service/
            │   └── StreamForegroundService.kt # foregroundServiceType="mediaPlayback|dataSync"
            ├── data/                         # MAD DATA LAYER (Single Source of Truth)
            │   ├── VeloxNativeBridge.kt      # external fun JNI declarations + callback listener
            │   ├── VeloxRepository.kt        # Exposes StateFlow<TelemetryState>, StateFlow<List<PeerDevice>>, SharedFlow<VeloxEvent>
            │   └── PreferencesStore.kt       # DataStore / SharedPreferences for touch physics, theme, relay
            ├── domain/                       # MAD DOMAIN LAYER (Pure Kotlin — ZERO android.* imports)
            │   ├── model/
            │   │   ├── PeerDevice.kt         # Immutable domain models (DeviceId formatter, RouteType, Capabilities)
            │   │   ├── StreamTelemetry.kt    # Mapped VxTelemetrySnapshot + health status helpers
            │   │   └── DisplayPreset.kt      # Native / 4K@120 / 2K@170 / 1080P@60 + TouchMode enum
            │   └── usecase/
            │       ├── ConnectPeerUseCase.kt # Validates 9-digit ID / host + 6-digit PIN and invokes repository
            │       └── ConfigureDisplayUseCase.kt
            └── ui/                           # MAD UI LAYER (Jetpack Compose Material 3 + ViewModels)
                ├── theme/
                │   ├── VeloxTheme.kt         # Exact DESIGN_SYSTEM.md Dark/Light Material3 ColorScheme & Typography
                │   └── VeloxMotion.kt        # Exact spring(dampingRatio, stiffness) presets
                ├── navigation/
                │   └── VeloxNavShell.kt      # Adaptive NavigationBar / NavigationRail via WindowSizeClass
                ├── lobby/
                │   ├── LobbyViewModel.kt
                │   └── LobbyScreen.kt        # Local Identity Card, Quick Connect Bar, Discovered Device Cards
                ├── stream/
                │   ├── StreamViewModel.kt
                │   ├── StreamScreen.kt       # SurfaceView AndroidView + Choreographer inertia tick + PiP
                │   ├── FloatingHud.kt        # Magnetic draggable ball/pill + flat 1st-level quick drawer
                │   └── VirtualGamepadOverlay.kt # Ergonomic dual-stick + ABXY + D-pad + LT/RT overlay
                ├── files/
                │   └── FileTransferScreen.kt # SAF Document picker + BLAKE3 transfer progress UI
                └── settings/
                    └── SettingsScreen.kt     # Touch physics sliders, codec/relay prefs, NDK/AAudio diagnostics
```

### 5.2 Mandatory `AndroidManifest.xml` Permissions & Activity Attributes

* **Permissions:**
  * `android.permission.INTERNET`
  * `android.permission.ACCESS_NETWORK_STATE`, `android.permission.ACCESS_WIFI_STATE`
  * `android.permission.CHANGE_WIFI_MULTICAST_STATE` *(Required for `mdns-sd` multicast LAN discovery on Android devices! Acquire `WifiManager.MulticastLock` while Lobby is active).*
  * `android.permission.RECORD_AUDIO` *(Runtime requested for Mic Passthrough)*
  * `android.permission.VIBRATE`
  * `android.permission.FOREGROUND_SERVICE`, `android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `android.permission.FOREGROUND_SERVICE_DATA_SYNC`, `android.permission.POST_NOTIFICATIONS`
* **`MainActivity` Attributes:**
  * `android:supportsPictureInPicture="true"`
  * `android:resizeableActivity="true"`
  * `android:configChanges="screenSize|smallestScreenSize|screenLayout|orientation|keyboard|keyboardHidden|navigation"` *(Prevents Activity recreation tearing down the active QUIC stream and `AMediaCodec` session on rotation, foldable hinge change, or PiP entry!)*

### 5.3 Android Lifecycle & NDK Safety Rules
* **UDF State Collection:** All Composables MUST collect flows via `collectAsStateWithLifecycle()` (never raw `collectAsState()`).
* **SurfaceView Lifecycle:** `SurfaceHolder.Callback.surfaceCreated` passes `Surface` to native `vx_android_set_surface(env, surface)` which acquires `ANativeWindow_fromSurface` and configures `AMediaCodec` + `ANativeWindow_setFrameRate`; `surfaceDestroyed` MUST synchronously drain/detach the decoder before returning from `surfaceDestroyed` so SurfaceFlinger never writes to a freed buffer!
* **PiP Mode:** When `isInPictureInPictureMode == true`, hide `FloatingHud` and `VirtualGamepadOverlay` so the PiP window displays a crisp full-bleed stream with `setSeamlessResizeEnabled(true)`.

---

## 6. Master `qa-auditor` Pass/Fail Enforcement Checklist

Every platform and crate deliverable MUST pass **100% of applicable gates** before Phase 2 sign-off. Any single **FAIL** blocks release and returns to the owning specialist.

### Gate A — Rust Core & ABI Integrity (`core-lead`)
- [ ] **A1 (Zero CMake):** `cargo tree` contains **ZERO** `aws-lc-sys`, `aws-lc-rs`, `openssl-sys`, `opus-sys`, `audiopus_sys`, or `cmake` build-script dependencies.
- [ ] **A2 (Clean Build & Tests):** `cargo test --workspace --release` and `cargo build --workspace --release` pass with **0 warnings, 0 errors, 0 failed tests**, producing `libvx_ffi.a`, `libvx_ffi.dylib`, and `vx-relay`.
- [ ] **A3 (Panic Safety):** Every `extern "C"` entrypoint in `crates/vx-ffi` wraps execution in `std::panic::catch_unwind` and checks all pointer arguments for null.
- [ ] **A4 (No Stubs):** Zero `todo!()`, `unimplemented!()`, or fake telemetry generators in `crates/**`.

### Gate B — Cross-Platform RokBot Sand Design System, Anti-Slop & Motion Parity (All 4 UI Specialists)
- [ ] **B1 (Exact RokBot Sand Adaptive Tokens):** Implements both **Light** (`#FCFCFC`/`#F2F2F7` canvas, `#FFFFFF` card, `#E5E5EA` 0.5–0.8pt hairline, `#141414` monochrome primary capsule CTA with `#FFFFFF` text, `#F2F2F7` borderless input, `#80FFFFFF` liquid glass) and **Dark** (`#141414` canvas, `#1E1E22`/`#1C1C1E` card, `#303038` hairline, `#F5F5F7` monochrome primary capsule CTA with `#141414` text, `#2C2C32` input, `#781E2028` liquid glass) with restrained `#1677FF` accent, defaulting to System Light/Dark; **zero** legacy neon dark-blue palettes, glowing outlines, or gradient neon CTAs.
- [ ] **B2 (Pure Localization, Anti-Badge-Salad & `SurfaceKit`):** Implements `Theme + Localize + SurfaceKit` (`CircleIconButton`, `PrimaryCapsuleButton`, `SegmentControl`, `SandCard`, `StatusBadge`, `EmptyStateCard`); pure single-language copy (`zh-Hans` or `en` with zero bilingual dot-joined headings, zero English button leakage in Chinese mode, zero preachy subtitles, and zero raw IP/port/protocol/mDNS strings on home screens—all moved to Settings Diagnostics); max 1 soft `StatusBadge` per card/row.
- [ ] **B3 (Tabular Numerals & Clean UU远程 Screens):** 9-digit Device ID (`XXX XXX XXX`), 6-digit PIN (`XXX XXX`), and all streaming telemetry strictly enforce `tabular-nums`; all screens (`远程控制` with `允许控制本机` + `远程控制设备`, `设备列表`, `远程画面 + 悬浮控制栏`, `文件传输`, `设置 + 网络与权限诊断`) are complete and wired to `vx_core.h`.
- [ ] **B4 (Flat 1st-Level Liquid Glass HUD):** Edge-docked magnetic floating pill/ball (`glassFloating` + native blur + `glassBorder`) expands to a flat 1st-level drawer containing: live telemetry (`FPS`, `Enc ms`, `Dec ms`, `RTT`, `Mbps`, `FEC`), `SegmentControl` presets (`自适应`, `4K 120`, `2K 170`, `1080P`), `真彩 4:4:4`, `HDR`, `虚拟屏`, `隐私黑屏`, Multi-Monitor switcher, Audio/Mic, mobile `触控板/直触/手柄` switcher, Clipboard/File/Refresh, Combo hotkeys, and Disconnect.
- [ ] **B5 (Genuine Native Springs & Materials):** Uses platform-native spring physics matching the 5 `VeloxMotion` presets (`R=0.28/0.38/0.42/0.15/0.22s`) and genuine OS materials (`.ultraThinMaterial`, `BlurStyle.COMPONENT_ULTRA_THIN`, `MicaBackdrop`/`DesktopAcrylicBackdrop`, Material 3 `Surface` + PiP seamless resize).

### Gate C — macOS Whitepaper & Host Build Gate (`macos-media`, `macos-ui`)
- [ ] **C1 (Compiles Cleanly on Host):** `swift build --package-path platforms/macos -c release` succeeds with 0 errors and links `libvx_ffi`.
- [ ] **C2 (Real Official Media SDKs):** Uses real `ScreenCaptureKit`, `VideoToolbox` (`EnableLowLatencyRateControl` + 4:4:4/HDR profiles), `Metal` (`CVMetalTextureCacheCreateTextureFromImage` zero-copy + EDR/HDR + cursor overlay), `AudioToolbox` (`kAudioFormatOpus`), `CGVirtualDisplay` + `sharingType = .none` privacy blackout, `CGEvent`, and `GameController`.
- [ ] **C3 (Bundle & Permissions):** `Resources/Info.plist` includes `NSScreenCaptureUsageDescription`, `NSMicrophoneUsageDescription`, `NSLocalNetworkUsageDescription`, `NSBonjourServices = ["_velox-remote._udp"]`; `VeloxRemote.entitlements` disables App Sandbox with Hardened Runtime network/audio entitlements; `Scripts/package_app.sh` produces a valid `.app` bundle.

### Gate D — HarmonyOS NEXT Whitepaper Gate (`ohos-ndk`, `ohos-arkui`)
- [ ] **D1 (Strict 3-Layer Layout):** Contains `AppScope/app.json5`, `commons/{vx_core_napi,design_system}`, `features/{lobby,stream,files,settings}`, `products/default`, root `build-profile.json5`, `hvigorfile.ts`, and `oh-package.json5`.
- [ ] **D2 (Acyclic Layer Rules):** `commons/*` has ZERO imports from `features/*` or `products/*`; `features/*` has ZERO cross-feature sibling imports.
- [ ] **D3 (Real Official Kits & Thread Safety):** C++ NAPI bridge uses real `OH_VideoDecoder` (`OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY`, `OH_VideoDecoder_SetSurface`, HDR Vivid metadata), `OH_NativeXComponent` (`OHNativeWindow`), `OHAudio` (`AUDIOSTREAM_LATENCY_MODE_FAST`), and `napi_threadsafe_function` for Rust->ArkTS callbacks; ArkTS uses `@kit.ArkUI` `curves.springMotion` / `responsiveSpringMotion`, `geometryTransition`, `BlurStyle.COMPONENT_ULTRA_THIN`, `Game Controller Kit`, `Pasteboard Kit`, `@kit.SensorServiceKit` vibrator.
- [ ] **D4 (Manifest & Background):** `module.json5` declares all 6 required permissions (`INTERNET`, `GET_NETWORK_INFO`, `KEEP_BACKGROUND_RUNNING`, `MICROPHONE`, `VIBRATE`, `READ_PASTEBOARD`) and `backgroundModes: ["audioPlayback", "dataTransfer"]`.

### Gate E — Windows Whitepaper Gate (`win-media`, `win-ui`)
- [ ] **E1 (Real Official SDKs & Drivers):** Implements `IDXGIOutput5::DuplicateOutput1` (with `DXGI_ERROR_ACCESS_LOST` recovery + cursor shape hashing), `NVENC` Ultra-Low-Latency + `MediaFoundation D3D11VA` fallback, `IDXGISwapChain3` Flip-Model `DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING`, `WASAPI` `IAudioClient3` loopback, `ViGEmBus` (`vigemclient`), `Virtual-Display-Driver`/`SudoVDA` + `WDA_EXCLUDEFROMCAPTURE` privacy blank, and Session 0 `VeloxRemoteSvc` (`WTSQueryUserToken` + `CreateProcessAsUser`).
- [ ] **E2 (Manifest & Build Files):** `app.manifest` declares `PerMonitorV2`, `longPathAware`, `asInvoker`, Windows 10/11 GUID; `CMakeLists.txt` and `vcpkg.json` are syntactically valid and reference `include/vx_core.h` cleanly; unpackaged startup calls `MddBootstrapInitialize`.
- [ ] **E3 (Native WinUI 3 UI):** Uses `MicaBackdrop`, `DesktopAcrylicBackdrop`, `SpringScalarNaturalMotionAnimation`/`SpringVector3NaturalMotionAnimation`, `wil::com_ptr` RAII, and zero raw Win32 GDI stubs.

### Gate F — Android Whitepaper Gate (`android-ndk`, `android-ui`)
- [ ] **F1 (Strict MAD Architecture):** Strictly separates `data/`, `domain/` (zero `android.*` imports in `domain/`), and `ui/` with `ViewModel` + `StateFlow` + `collectAsStateWithLifecycle()`.
- [ ] **F2 (Gradle Version Catalog & NDK CMake):** All dependencies defined in `gradle/libs.versions.toml`; `app/src/main/cpp/CMakeLists.txt` links `libvx_ffi.so`, `mediandk`, `android`, `aaudio`, `log`; `scripts/build_rust_android.sh` invokes `cargo-ndk`.
- [ ] **F3 (Real NDK Media Pipeline):** Uses `AMediaCodec` (`low-latency = 1` + vendor hints, zero-copy `ANativeWindow`), `ANativeWindow_setFrameRate` / `WithChangeStrategy` (seamless), `AAudio` (`AAUDIO_PERFORMANCE_MODE_LOW_LATENCY`), `SurfaceView` (NOT `TextureView`), and routes raw touch events straight to `vx_client_feed_touch` + `Choreographer` -> `vx_client_tick_touch_inertia`.
- [ ] **F4 (Manifest, PiP & Adaptive UI):** `AndroidManifest.xml` declares `CHANGE_WIFI_MULTICAST_STATE`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `supportsPictureInPicture="true"`, and `configChanges`; Compose UI uses `WindowSizeClass`, `VeloxMotion` springs, and `PictureInPictureParams` with `setSeamlessResizeEnabled(true)`.
