# Velox Remote — Android Client (Kotlin + Jetpack Compose Material 3 + NDK)

Ultra-low-latency native Android client for **Velox Remote** targeting **Android 10+ (API 29, Target API 35)** with **4K@120Hz / 2K@170Hz**, **HDR10**, hardware 4:2:0 safety negotiation (`supports_yuv444 = false`), zero-copy NDK `AMediaCodec` -> `ANativeWindow` rendering, `AAudio` fast-path audio + voice intercom/mic passthrough, **RokBot Sand** Material 3 adaptive design, and full Phase B bidirectional file explorer, custom virtual keymap editor, CJK/symbol IME, stylus/gyroscope, WOL, and local screenshot/recording support.

---

## 1. Modern Android Development (MAD) Architecture

The app strictly enforces Google's layered MAD architecture (`data` -> `domain` -> `ui`) with Unidirectional Data Flow (UDF):

```text
platforms/android/
├── gradle/libs.versions.toml               # Centralized Gradle Version Catalog (AGP 8.7.3, Kotlin 2.1.0, Compose BOM 2024.12.01)
├── scripts/build_rust_android.sh           # Cross-compiles Rust libvx_ffi.so via cargo-ndk (arm64-v8a & x86_64)
└── app/src/main/
    ├── AndroidManifest.xml                 # MulticastLock, FGS (mediaPlayback|dataSync), PiP, optional stylus/gyro features
    ├── cpp/                                # NDK C++17 Zero-Copy Media Pipeline (AMediaCodec, ANativeWindow, AAudio, 57-fn JNI)
    │   ├── CMakeLists.txt
    │   ├── vx_jni_bridge.cpp
    │   ├── vx_android_decoder.{h,cpp}
    │   └── vx_android_audio.{h,cpp}
    └── java/com/velox/remote/
        ├── VeloxApplication.kt             # Manual DI AppContainer bootstrapping PreferencesStore & VeloxRepository
        ├── MainActivity.kt                 # enableEdgeToEdge(), WindowSizeClass, MulticastLock, Seamless PiP, HW Gamepad/KB (Domain-tagged)
        ├── service/
        │   └── StreamForegroundService.kt  # Typed ForegroundService keeping QUIC stream & BLAKE3 transfers alive
        ├── data/                           # MAD DATA LAYER (Single Source of Truth)
        │   ├── VeloxNativeBridge.kt        # 1:1 57-method JNI bindings + 5 non-blocking native callbacks (text/image/files/rumble/cursor)
        │   ├── VeloxRepository.kt          # StateFlow/SharedFlow source of truth, capabilities/reconnect/keymap/FS/WOL/rich clipboard
        │   └── PreferencesStore.kt         # AndroidX DataStore Preferences persistence (incl. auto-swap Cmd↔Ctrl, auto-match, reconnect, FPS lock)
        ├── domain/                         # MAD DOMAIN LAYER (100% Pure Kotlin — ZERO android.* imports)
        │   ├── model/
        │   │   ├── PeerDevice.kt           # DeviceIdFormatter, PeerDevice (+MACs), RemoteMonitorInfo, RemotePowerAction, RemoteFsEntry/Listing, FileTransferItem
        │   │   ├── StreamTelemetry.kt      # Mapped VxTelemetrySnapshot (+hostCursorCaptured, connectedClients, reconnecting, idleVrrActive)
        │   │   ├── DisplayPreset.kt        # Native/4K@120/2K@170/1080P@60, TouchPhysicsConfig, ComboHotkey, UserPreferences, VeloxEvent
        │   │   └── VirtualKeymap.kt        # KeymapProfile, KeymapWidget, KeymapMacroStep, GyroAimMode, VoiceAudioMode
        │   └── usecase/
        │       ├── ConnectPeerUseCase.kt   # Validates 9-digit Device ID / direct host:port + 6-digit PIN
        │       └── ConfigureDisplayUseCase.kt
        └── ui/                             # MAD UI LAYER (Jetpack Compose Material 3 + ViewModels + collectAsStateWithLifecycle)
            ├── theme/
            │   ├── VeloxTheme.kt           # Adaptive RokBot Sand Light/Dark Material 3 ColorSchemes & tnum typography
            │   └── VeloxMotion.kt          # Unified harmonic spring presets (R = 0.28 / 0.38 / 0.42 / 0.15 / 0.22s)
            ├── components/
            │   ├── VeloxLogoMark.kt        # Exact 1:1 Compose vector renderer for master Velox brand mark
            │   └── VeloxSurfaceKit.kt      # Reusable SandCard, CircleIconButton, PrimaryCapsuleButton, SegmentControl, GlassPill
            ├── navigation/
            │   └── VeloxNavShell.kt        # Adaptive NavigationBar (Compact) / NavigationRail (Medium/Expanded)
            ├── lobby/
            │   ├── LobbyViewModel.kt
            │   ├── LobbyScreen.kt          # Quick Connect Bar, Local Identity Hero Card, Discovered Devices (+WOL / Trust / Files menu)
            │   └── DevicesScreen.kt        # Dedicated Devices tab with peer actions, passcode & WOL fallback dialogs
            ├── stream/
            │   ├── StreamViewModel.kt      # Coordinates monitors, keymaps, gyro, voice mode, recording, power & CJK IME
            │   ├── StreamScreen.kt         # Zero-copy SurfaceView + Choreographer inertia + CJK IME + Stylus + Gyro + Auto Pointer Capture
            │   ├── StreamMediaCapture.kt   # PixelCopy -> MediaStore PNG Screenshot & hardware H.264 MediaCodec/MediaMuxer MP4 Recorder
            │   ├── FloatingHud.kt          # Liquid-Glass pill & grouped drawer (Display/Input/Tools, All Displays, Remote Power w/ confirm)
            │   └── VirtualGamepadOverlay.kt # Data-driven multi-preset Virtual Keymap Overlay & interactive 24dp grid editor (Play/Edit)
            ├── files/
            │   └── FileTransferScreen.kt   # Segmented Local | Remote (Dual-pane on Expanded) Explorer, recursive push/pull & Pause/Resume/Cancel Queue
            └── settings/
                └── SettingsScreen.kt       # Cross-OS input/session switches, touch physics sliders, codec/relay prefs, NDK/AAudio diagnostics
```

---

## 2. Key Technical Contracts

- **Zero-Copy Streaming Surface:** `StreamScreen` embeds a native `SurfaceView` (never `TextureView`) via `AndroidView`. `SurfaceHolder.Callback.surfaceCreated` passes the `Surface` straight to `AMediaCodec` (`ANativeWindow_fromSurface` + `ANativeWindow_setFrameRateWithChangeStrategy`), while `surfaceDestroyed` synchronously calls `nativeClearSurface` so `AMediaCodec` drains and detaches before SurfaceFlinger frees the window buffer.
- **Single-Source Touch Physics & Pro Input:** Raw multi-touch `MotionEvent` pointers (`DOWN`/`MOVE`/`UP`/`CANCEL`) are piped directly into Rust `vx_client_feed_touch`, and a display-synced `Choreographer.FrameCallback` ticks `vx_client_tick_touch_inertia`. Hardware keyboards & soft IME route through `vx_client_send_keyboard_ex(VX_KEY_DOMAIN_ANDROID, ...)` (with live `Cmd↔Ctrl` smart swap) and `vx_client_send_text` (full UTF-8 CJK & password symbols). Active stylus (`TOOL_TYPE_STYLUS`/`ERASER`) feeds pressure/tilt via `vx_client_send_pen`, and optional `Sensor.TYPE_GYROSCOPE` feeds `vx_client_feed_gyro`.
- **Capabilities & Auto-Reconnect:** On connect, Android negotiates `vx_client_set_capabilities(..., supportsYuv444 = false, ...)` to prevent hardware `AMediaCodec` 4:4:4 chroma mismatch and registers `vx_client_set_reconnect_policy(true, 30000)`. FPS games automatically lock/release `SurfaceView.requestPointerCapture()` when `telemetry.hostCursorCaptured` toggles.
- **Custom Virtual Keymap & Media Capture:** `VirtualGamepadOverlay` renders and edits Rust-persisted keymap profiles (`xbox_standard`, `fps_shooter`, `moba_arpg`, `desktop_office`, plus user-created custom presets & macro bindings) with a `24dp` grid, drag repositioning, and size/opacity controls. `StreamMediaCapture` captures zero-permission `MediaStore` PNG screenshots and hardware H.264 MP4 recordings directly from the `SurfaceView` via `PixelCopy`.
- **Bidirectional Remote File Explorer & WOL:** `FileTransferScreen` browses local and remote directories (`vx_fs_request_list_dir` / `vx_fs_poll_listing_json`), pushes/pulls single files or entire folders recursively (`vx_sync_push_path` / `vx_sync_pull_path`), and controls live BLAKE3 transfers (`Pause` / `Resume` / `Cancel` via `vx_sync_control_transfer`). Peer cards support Wake-on-LAN (`vx_client_send_wol`) and HUD Remote Power actions (`Lock`, `Sleep`, `Reboot`, `Shutdown`).
- **Seamless Picture-in-Picture (API 31+):** Leaving the app during an active session automatically enters PiP via `PictureInPictureParams.Builder().setSeamlessResizeEnabled(true).setAutoEnterEnabled(true)` and hides `FloatingHud` + `VirtualGamepadOverlay`.
- **LAN mDNS Discovery:** `MainActivity` acquires `WifiManager.MulticastLock` while the Lobby is foregrounded and releases it immediately on pause or stream entry, allowing Rust `mdns-sd` to discover `_velox-remote._udp.local.` hosts reliably on Android Wi-Fi stacks.

---

## 3. Build Instructions

### Prerequisites
- **Android Studio Ladybug (2024.2+)** or JDK 17 + Android SDK Platform **35**, Build-Tools **35**, NDK **r27+**, CMake **3.22.1+**.
- **Rust toolchain** (`rustup target add aarch64-linux-android x86_64-linux-android`) and **`cargo-ndk`** (`cargo install cargo-ndk`).

### Step 1: Cross-Compile Rust Core (`libvx_ffi.so`)

```bash
cd platforms/android
./scripts/build_rust_android.sh
```

This builds `libvx_ffi.so` for both `arm64-v8a` and `x86_64` and copies them into `app/src/main/jniLibs/<abi>/`.

### Step 2: Build & Install Android APK

Open `platforms/android/` in Android Studio or build from the command line:

```bash
cd platforms/android
./gradlew :app:assembleDebug
# Or release APK (R8 enabled with ProGuard JNI keep rules):
./gradlew :app:assembleRelease
```

Install onto a connected Android 10+ device (120Hz/144Hz OLED recommended):

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```
