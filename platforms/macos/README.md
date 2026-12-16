# Velox Remote — macOS Native App (SwiftUI + AppKit + Metal + ScreenCaptureKit)

Native macOS client and host application for **Velox Remote**, targeting **macOS 14.0+ (Sonoma / Sequoia)** on Apple Silicon and Intel Macs.

## Architecture

```text
platforms/macos/
├── Package.swift                             # SwiftPM manifest (CVeloxCore, VeloxMedia, VeloxRemoteApp)
├── Resources/
│   ├── Info.plist                            # TCC UsageDescriptions, CFBundleIconFile/Name (AppIcon), Bonjour (_velox-remote._udp), macOS 14.0+
│   ├── AppIcon.icns                          # Generated from assets/logo/velox-logo.svg via AppKit + iconutil (16..1024px)
│   └── VeloxRemote.entitlements              # Unsandboxed Direct Distribution (CGEventPost / CGVirtualDisplay) + network & audio
├── Scripts/
│   └── package_app.sh                        # Release build -> dist/VeloxRemote.app, DMG, PKG, SHA256SUMS-macos.txt + full verification
└── Sources/
    ├── CVeloxCore/                           # C99/Obj-C bridge exposing include/vx_core.h + CGVirtualDisplay & CGCursorIsVisible SPI
    ├── VeloxMedia/                           # Zero-copy ScreenCaptureKit, VideoToolbox, Metal EDR/HDR + PNG/MP4 capture, Opus, CGEvent, GCController
    └── VeloxRemoteApp/                       # Native SwiftUI + AppKit UI, MenuBarExtra resident host, RokBot Sand adaptive Light/Dark design
        ├── VeloxRemoteApp.swift              # @main App, secondary multi-monitor WindowGroup, NSApplicationDelegate, MenuBarExtra
        ├── Core/
        │   ├── DesignTokens.swift            # RokBot Sand adaptive Light/Dark palette (#FCFCFC/#141414, #1677FF) + VeloxMotion springs
        │   ├── VeloxLocalize.swift           # Pure single-language localization (zh-Hans / en, zero mixed labels)
        │   ├── VeloxModels.swift             # Decodable FFI schemas, Monitors, Remote FS, Transfers, Power Actions, Telemetry, Diagnostics
        │   ├── VeloxDiagnostics.swift        # Live macOS TCC, Hardware Codec, Virtual Audio Sink & LAN/IPv6 probe
        │   ├── VeloxInputTranslator.swift    # Cross-OS CGKeyCode, mouse button & tablet/stylus pressure/tilt translator
        │   └── VeloxEngineController.swift   # @Observable bridge wrapping 65-symbol VxEngine* ABI + VeloxMedia pipelines
        ├── Components/
        │   ├── VeloxLogoMark.swift           # Native SwiftUI Canvas + NSImage brand mark matching assets/logo/velox-*.svg
        │   ├── VeloxSurfaceKit.swift         # SandCard, CircleIconButton, SegmentControl, PrimaryCapsuleButton, StatusBadge, EmptyStateCard
        │   ├── DeviceCardView.swift          # Clean device card + context menu (Wake-on-LAN, Trust, Files, Copy ID, Remove)
        │   └── TelemetryStripView.swift      # .monospacedDigit() + .contentTransition(.numericText()) live metrics
        └── Views/
            ├── MainShellView.swift           # Clean 4-tab Sand left sidebar (Remote, Devices, Files, Settings)
            ├── LobbyView.swift               # Allow Remote Control card + Connect to Device card + Nearby quick list
            ├── DevicesView.swift             # Searchable Device Hub with SegmentControl filter & Wake-on-LAN sheet
            ├── StreamWindowView.swift        # Full-bleed MetalStreamRenderer NSViewRepresentable + secondary monitor window + stylus/keyboard/file drop
            ├── FloatingHudView.swift         # Liquid-glass edge-docked pill + flat drawer (Monitors, Smart Keymap, Screenshot/MP4, Voice, Remote Power)
            ├── FileTransferView.swift        # Dual-pane bidirectional Local/Remote File Manager + recursive folder transfers & collapsible queue
            └── SettingsView.swift            # Appearance/Language, Security, Video, Input, Virtual Mic Intercom, and Permissions Diagnostics
```

## Prerequisites

1. **Rust toolchain** (for building `target/release/libvx_ffi.dylib`):
   ```bash
   cargo build --workspace --release
   ```
2. **Swift 5.10+ / Command Line Tools** (`swift build`). Full Xcode.app is not required because Metal shaders compile cleanly at runtime via `MTLDevice.makeLibrary(source:options:)`.

## Build & Package `.app`, `.dmg`, and `.pkg`

Run the automated packaging script from the repository root:

```bash
bash platforms/macos/Scripts/package_app.sh
```

This script:
1. Verifies (or builds) `target/release/libvx_ffi.dylib` and `target/release/vx-relay`.
2. Rasterizes `assets/logo/velox-logo.svg` into `Resources/AppIcon.icns` (`16×16` through `512×512@2x`) via native AppKit + `iconutil`.
3. Runs `swift build --package-path platforms/macos -c release`.
4. Assembles `dist/VeloxRemote.app/Contents/{MacOS/VeloxRemoteApp,Info.plist,Resources/AppIcon.icns,Frameworks/libvx_ffi.dylib}`.
5. Rewrites `@rpath` cleanly (`@executable_path/../Frameworks`) and validates `Info.plist` via `plutil -lint`.
6. Applies ad-hoc signature (`codesign --force --deep --sign -`) for local testing, or Hardened Runtime + timestamp (`--options runtime --timestamp`) when `CODESIGN_IDENTITY="Developer ID Application: ..."` is set, using `Resources/VeloxRemote.entitlements`.
7. Verifies the bundle (`codesign -dv`, `codesign --verify --deep --strict`, `otool -L`), builds & verifies `dist/VeloxRemote-0.1.0-arm64.dmg` (`hdiutil verify`) and `dist/VeloxRemote-0.1.0-arm64.pkg` (`pkgutil --expand`), and writes `dist/SHA256SUMS-macos.txt`.

## Permissions & Direct Distribution Note

Because macOS host control requires `CGEventPost` input injection and `CGVirtualDisplay` headless screen creation, `VeloxRemote.entitlements` sets `com.apple.security.app-sandbox = false` (Direct Distribution / Developer ID).

Always launch the packaged bundle (`open dist/VeloxRemote.app`) rather than the bare SwiftPM executable so macOS TCC properly attributes **Screen Recording**, **Accessibility**, **Microphone**, and **Local Network** permissions.
