# Velox Remote

Shared headless pure-Rust core (`ring`-only, zero CMake dependencies) and frozen 65-symbol C99 ABI ([include/vx_core.h](include/vx_core.h)) powering ultra-low-latency P2P remote control and high-refresh streaming (4K@120Hz / 2K@170Hz) across **macOS**, **Windows**, **HarmonyOS NEXT**, and **Android**.

## Architecture & Core Crates

- **`crates/vx-protocol`**: Zero-copy network-endian wire headers (`zerocopy`), `postcard` length-prefixed control/signaling messages, MTU <= 1320B Reed-Solomon erasure coding (`reed-solomon-erasure`) with multi-block 4K IDR support and PLI loss detection, LZ4 compression (`lz4_flex`), and BLAKE3 integrity helpers (`blake3`).
- **`crates/vx-net`**: `quinn` (0.11, `rustls-ring`) QUIC P2P transport with BBR congestion control, `socket2` dual-stack `[::]` UDP sockets targeting 8 MiB OS buffers, `RelayMuxSocket` (`quinn::AsyncUdpSocket`) multiplexing direct QUIC, live media-socket RFC 5389 STUN probing, simultaneous UDP hole-punching (`FLAG_PUNCH`), and transparent QUIC-over-Relay (`FLAG_DATA` via `vx-relay`), multi-client fan-out with `view_only` spectator isolation, `mdns-sd` `_velox-remote._udp.local.` LAN discovery, microsecond `FramePacer`, dynamic `AbrController` with static-screen Idle VRR (10Hz throttle -> 0ms snap-back), cursor shape-hash cache, automatic PLI recovery, and local + relay-proxied Wake-on-LAN Magic Packets.
- **`crates/vx-input`**: Unified input event model (pointer, keyboard, atomic combo keys, virtual gamepad with radial deadzone, UTF-8 text injection, stylus/pen pressure & tilt, gyroscope aiming), canonical USB HID Page 0x07 cross-OS keymap translation (HID / Win32 VK / macOS CG / Android / HarmonyOS) with smart `Cmd <-> Ctrl` swap, multi-touch trackpad & letterbox-aware direct-touch gesture physics engine (non-linear acceleration, tap-to-click, drag-lock, two-finger right-click, exponential-decay inertia scroll), and custom virtual keymap profile engine (4 built-in presets, JSON persistence, stateful WASD stick, macros).
- **`crates/vx-sync`**: Remote filesystem directory browser (`ListDir`), non-blocking bidirectional single-file & recursive-directory transfer queue (`TransferRegistry`) with pause/resume/cancel, sanitized relative paths, adaptive LZ4 compression, per-chunk + full-file `blake3` verification, atomic `.vxpart` rename, live progress/Mbps telemetry, and echo-safe bidirectional OS clipboard bridge (text, RGBA8/PNG images via pure-Rust `arboard` `image-data`, and file lists with 500ms desktop polling).
- **`crates/vx-state`**: Thread-safe session state, persisted 9-digit Device ID + zeroized rotatable 6-digit PIN + per-host `trust_token` passwordless reconnect, merged LAN + WAN online presence registry, sliding-window telemetry aggregator (FPS, encode/decode ms, RTT, bitrate Mbps, packet loss %, FEC recovered frames, connected clients, cursor capture, reconnect state, Idle VRR), and cold-path JSON serializers.
- **`crates/vx-ffi`**: Complete frozen C99 ABI implementation (`staticlib`, `cdylib`, `rlib`) exporting all **65** `vx_*` symbols in `include/vx_core.h` with strict null-pointer checks, `std::panic::catch_unwind` FFI guards, exponential-backoff auto-reconnect (`300ms -> 3000ms`), and real host, client, and in-process QUIC loopback modes.
- **`crates/vx-relay`**: Runnable signaling, 9-digit device directory with persistent host push streams (`PunchNotify`, `WolBroadcast`), RFC 5389 STUN responder, and zero-copy UDP session relay server binary (`vx-relay`).

## Cross-Platform Feature Matrix (P0 + P1 + P2 Complete)

| Capability | Shared Rust Core | macOS (arm64) | Windows (x64) | HarmonyOS NEXT | Android |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **9-Digit ID + 6-Digit PIN + Passwordless Trust** | `vx-state` / `vx-net` | Host + Client | Host + Client | Client | Client |
| **LAN mDNS + IPv6 + STUN Hole-Punch + QUIC-over-Relay** | `RelayMuxSocket` + `vx-relay` | Full | Full | Full | Full |
| **Auto-Reconnect & WAN Online Presence** | Exponential backoff + heartbeat | Full | Full | Full | Full |
| **4K@120Hz / 2K@170Hz HEVC/AV1/HDR + RS-FEC + Idle VRR** | `vx-protocol` + `AbrController` | VideoToolbox + Metal + 4:4:4 | NVENC/AMF/QSV + D3D11 + 4:4:4 | OH_AVCodec (4:2:0 guarded) | AMediaCodec (4:2:0 guarded) |
| **Cross-OS Keymap (`Cmd <-> Ctrl`) & UTF-8 CJK/Symbol IME** | `vx-input` (`vx_client_send_keyboard_ex`, `vx_client_send_text`) | CGKeyCode + Unicode CGEvent | Win32 VK + `KEYEVENTF_UNICODE` | OHOS KeyCode + IME Commit | Android KeyEvent + IME Commit |
| **Host Anti-Sleep & Per-Session Auto-Teardown** | `on_client_disconnected(0)` | `IOPMAssertion` | `SetThreadExecutionState` | N/A (Client) | N/A (Client) |
| **Bidirectional Opus Audio + Isolated Mute + Virtual Mic** | `vx-net` datagrams | CoreAudio + BlackHole/Loopback | WASAPI Process-Tree Loopback + VB-Cable | OHAudio | AAudio / Oboe |
| **Bidirectional Remote File Explorer & Recursive Folder Transfer** | `vx-sync` (`ListDir`, push/pull, pause/resume/cancel) | Dual-Pane Browser | Dual-Pane Browser | Adaptive Mobile/Tablet Browser | Segmented Mobile Browser |
| **Rich Clipboard Sync (Text + PNG/RGBA8 Image + Files)** | `vx-sync` + 500ms watcher | `NSPasteboard` | Win32 `CF_DIB`/`PNG`/`CF_HDROP` | `pasteboard` PixelMap | `ClipboardManager` Image/Text |
| **Virtual Display, Privacy Blank & Local Physical Input Lock** | `ControlMessage::DisplayConfig` | `CGVirtualDisplay` + `excludingWindows` + `CGEventTap` (`0x56454C58`) | IDD VDD exact DXGI switch + `BlockInput`/LL-hooks | Remote Trigger | Remote Trigger |
| **Multi-Monitor Metadata, Combined View & Secondary Window** | `MonitorInfo` + `VX_MONITOR_ALL_COMBINED` | Full + Secondary Window | Full + Secondary Window | Full Switcher + Combined | Full Switcher + Combined |
| **Wake-on-LAN (Local + Relay) & Remote Power Actions** | `vx_net_send_wol`, `vx_client_send_power_action` | Host Exec + Client Trigger | Host Exec + Client Trigger | Client Trigger | Client Trigger |
| **Custom Virtual Keymap Editor & 4 Game/Office Presets** | `VirtualKeymapManager` (`vx_keymap_*`) | Shared Core ABI | Shared Core ABI | Full Drag/Scale/Macro Editor | Full Drag/Scale/Macro Editor |
| **Auto FPS Cursor Capture, Stylus Pressure/Tilt & Gyro Aim** | `vx-input` + `host_cursor_captured` | `CGCursorIsVisible` + Tablet `NSEvent` | `GetCursorInfo` + `PT_PEN` Windows Ink | M-Pencil + `SensorServiceKit` Gyro | Stylus `MotionEvent` + `TYPE_GYROSCOPE` |
| **Local PNG Screenshot & Hardware MP4 Recording** | Media Layer | Metal PNG + `AVAssetWriter` MP4 | WIC PNG + `IMFSinkWriter` MP4 | `ImageKit` PNG + `AVRecorder` | `PixelCopy` PNG + `MediaStore` Video |
| **Multi-Client Fan-Out & View-Only Spectator Isolation** | `QuicHost` multi-peer | Full Host + Client | Full Host + Client | Client `view_only` | Client `view_only` |

## Build & Test (Rust Core)

```bash
cargo test --workspace --release
cargo build --workspace --release
```

Outputs:
- `target/release/libvx_ffi.a`
- `target/release/libvx_ffi.dylib`
- `target/release/vx-relay`

Run the relay/STUN/directory server:

```bash
./target/release/vx-relay --control [::]:47990 --udp [::]:47991
```

## Packaging Installers (macOS, Windows, Android)

All distributable installers output into `dist/` with SHA-256 verification checksums.

### Unified Local Packager

Run the host-aware orchestrator to package every target supported on your current machine (and print exact prerequisites for any missing toolchains):

```bash
bash scripts/package_all.sh
```

Supports `--only <macos|android|windows>`, `--skip-macos`, `--skip-android`, `--skip-windows`, and `--test`.

### Per-Platform Commands & Artifacts

| Platform | Command | Outputs in `dist/` | Host Prerequisites |
| :--- | :--- | :--- | :--- |
| **macOS (arm64)** | `bash platforms/macos/Scripts/package_app.sh` | `VeloxRemote-0.1.0-arm64.dmg`<br>`VeloxRemote-0.1.0-arm64.pkg`<br>`SHA256SUMS-macos.txt` | Apple Silicon macOS, Xcode CLT (`swift`, `codesign`, `hdiutil`, `pkgbuild`, `productbuild`), Rust |
| **Windows (x64)** | `platforms\windows\scripts\build_windows.ps1 -Package` | `VeloxRemote-Setup-0.1.0-x64.exe`<br>`VeloxRemote-0.1.0-win64-portable.zip`<br>`SHA256SUMS-windows.txt` | Windows 10/11 x64, VS 2022 + Windows App SDK 1.6+, CMake, vcpkg (`VCPKG_ROOT`), Inno Setup 6 (`ISCC.exe`), Rust |
| **Android (arm64)** | `bash platforms/android/scripts/package_apk.sh` | `VeloxRemote-0.1.0-arm64.apk`<br>`SHA256SUMS-android.txt` | JDK 17, Android SDK (API 35) + NDK 27 + CMake 3.22.1, Gradle 8.11.1, Rust (`aarch64-linux-android`, `x86_64-linux-android`), `cargo-ndk` |

### Automated CI & Release Pipeline (GitHub Actions)

[`.github/workflows/build-installers.yml`](.github/workflows/build-installers.yml) builds all non-HarmonyOS platform clients in parallel on every push/PR to `main`, tag pushes (`v*`), or manual `workflow_dispatch`:
- `package-macos` (`macos-latest`) -> `.dmg` + `.pkg`
- `package-windows` (`windows-2022`) -> Inno Setup `.exe` + portable `.zip`
- `package-android` (`ubuntu-latest`) -> signed release `.apk`
- `checksums` -> downloads all platform artifacts and publishes unified `SHA256SUMS.txt`
- `release` -> automatically publishes a GitHub Release with all installers attached when pushing a `v*` tag

Optional GitHub Actions secrets for production signing:
- macOS: `MACOS_CODESIGN_IDENTITY` (defaults to `-` ad-hoc signing when unset)
- Android: `VELOX_KEYSTORE_BASE64`, `VELOX_KEYSTORE_PASSWORD`, `VELOX_KEY_ALIAS`, `VELOX_KEY_PASSWORD` (defaults to local/dev keystore fallback when unset)
