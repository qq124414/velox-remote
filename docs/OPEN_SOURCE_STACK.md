# Velox Remote — Zero-Reinvention Open-Source & Official SDK Blueprint

> **Document Owner:** `spec-lead`  
> **Target Audience:** `core-lead`, `macos-media`, `macos-ui`, `ohos-ndk`, `ohos-arkui`, `win-media`, `win-ui`, `android-ndk`, `android-ui`, `qa-auditor`  
> **ABI Reference:** [`include/vx_core.h`](../include/vx_core.h) (Frozen C99 FFI Contract)  
> **Build Host Constraint:** Apple Silicon macOS (`arm64`), `rustc`/`cargo` 1.95.0, **zero `cmake` installed** for Rust builds.

---

## 1. Architectural Mandate: Zero Wheel Reinvention

Velox Remote achieves **4K@120Hz / 2K@170Hz, 4:4:4 True Color, HDR10 / HDR Vivid, sub-15 ms LAN glass-to-glass streaming** across **macOS, HarmonyOS NEXT, Windows, and Android** through a strict two-tier architecture:

1. **Single Headless Rust Core (`libvx_ffi`, exported via `include/vx_core.h`)**: Owns 100% of transport, encryption, QUIC datagrams/streams, mDNS LAN discovery, RFC 5389 STUN, relay fallback, 9-digit Device ID + 6-digit PIN auth, Reed-Solomon FEC, microsecond frame pacing, ABR, PLI recovery, unified input & mobile trackpad/direct-touch gesture physics, BLAKE3 chunked file transfer, clipboard sync, and sliding-window telemetry.
2. **Thin, 100% Native Platform Media & UI Layers**: Every OS uses **only its official vendor hardware media APIs, official native UI frameworks, and battle-tested WHQL-signed open-source drivers**—never cross-platform web wrappers (Electron/Flutter/Qt), never software video codecs in production paths, and never duplicated protocol/FEC/gesture math in Swift, ArkTS, C++, or Kotlin.

```mermaid
flowchart TB
    subgraph Platforms["100% Native Platform Shells (Media + UI Only)"]
        MAC["macOS\nSwiftUI + ScreenCaptureKit +\nVideoToolbox + Metal + AudioToolbox"]
        OHOS["HarmonyOS NEXT\nArkUI + AVCodec OH_VideoDecoder +\nXComponent + OHAudio"]
        WIN["Windows\nWinUI 3 + DXGI DD + NVENC/MF +\nD3D11 Flip + WASAPI + ViGEmBus + VDD"]
        AND["Android\nJetpack Compose M3 + AMediaCodec +\nANativeWindow + AAudio"]
    end

    ABI["Frozen C99 ABI: include/vx_core.h\n(panic-safe FFI boundary: staticlib / cdylib)"]

    subgraph RustCore["Shared Headless Rust Core (Zero-CMake, Pure-Rust / ring)"]
        P["vx-protocol\nzerocopy + postcard + RS-FEC + lz4 + blake3"]
        N["vx-net\nquinn(ring) + socket2 + mdns-sd + STUN + Pacer/ABR"]
        I["vx-input\nPointer/Key/Gamepad + Multi-Touch Inertia Physics"]
        S["vx-sync\nChunked BLAKE3 Files + arboard Clipboard"]
        ST["vx-state\n9-Digit ID / 6-Digit PIN + Telemetry Aggregator"]
        R["vx-relay\nStandalone Signaling + UDP/QUIC Relay Binary"]
    end

    MAC & OHOS & WIN & AND <--> ABI
    ABI <--> P & N & I & S & ST
    N <--> R
```

---

## 2. Benchmark Audit of Reference Open-Source Projects

Every design decision in Velox Remote is grounded in proven production streaming and P2P projects, explicitly adopting what works at scale and correcting known architectural flaws.

| Reference Project | Primary Strength Audited | What Velox Remote Adopts | What Velox Remote Deliberately Improves / Avoids |
| :--- | :--- | :--- | :--- |
| **`LizardByte/Sunshine`** | Gold-standard low-latency host capture & hardware encode (DXGI DD, ScreenCaptureKit, NVENC/AMF/QSV/VideoToolbox, 4:4:4, HDR10, RS-FEC, hardware cursor separation). | Zero-copy GPU capture-to-encode pipelines, zero B-frames low-latency rate control, RS-FEC shard recovery, hardware cursor shape hashing (`shape_hash`), PLI keyframe recovery. | Replaces legacy RTSP + ENet + 6 static UDP/TCP ports (47984–48010) requiring manual NAT port-forwarding with a single multiplexed **QUIC (`quinn`)** transport supporting datagrams + streams + STUN/relay NAT traversal. |
| **`ClassicOldSong/Apollo`** | Sunshine fork pioneering dynamic per-client virtual displays (`SudoVDA` / IddCx), headless 4K@120Hz/2K@170Hz mode matching, and per-client trust/permissions. | Client-driven dynamic virtual display negotiation (`vx_client_configure_display`), automatic headless resolution/Hz matching, privacy blank screen mode, and trusted peer management (`vx_engine_trust_device`). | Unifies virtual display orchestration across both Windows (`Virtual-Display-Driver` / `SudoVDA`) and macOS (`CGVirtualDisplay`) behind one ABI call. |
| **`moonlight-stream/moonlight-qt`** | Desktop client benchmark for hardware zero-copy decode, sub-frame pacing, HDR tone mapping, and GameController mapping. | Strict zero-copy decode-to-swapchain rendering, microsecond frame pacing, decode latency feedback (`vx_client_report_decode_latency`), and XInput/SDL-compatible gamepad bitmasks (`VX_GAMEPAD_*`). | Rejects Qt (`QWidget`/`QML`) in favor of 100% native **SwiftUI/Metal** (macOS) and **WinUI 3/DirectComposition** (Windows) for genuine OS materials (`ultraThinMaterial`, `Mica`), native physics springs, and minimal binary footprint. |
| **`AlkaidLab/moonlight-harmony`** | Canonical HarmonyOS NEXT native streaming architecture bridging ArkTS UI to C++ NAPI + `OH_VideoDecoder` (with SEI/OBU HDR Vivid parsing), `XComponent` (`OHNativeWindow`), `OHAudio`, and USB DDK/haptics. | Exact HarmonyOS NEXT media stack: `OH_VideoDecoder` (`OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY`), `XComponent` zero-copy `OHNativeWindow`, `OHAudio` `AUDIOSTREAM_LATENCY_MODE_FAST`, HEVC SEI / AV1 Metadata OBU inspection for HDR Vivid, and rumble haptics. | Replaces Moonlight-specific C network/input forks with Velox's shared Rust `libvx_ffi.so`, giving HarmonyOS first-class trackpad inertia physics, file transfer, clipboard sync, and 9-digit Device ID P2P out of the box. |
| **`moonlight-stream/moonlight-android`** | Proven Android NDK low-latency pipeline (`AMediaCodec` vendor low-latency keys, `SurfaceView` refresh-rate matching, `AAudio`, controller rumble). | `AMediaCodec` NDK low-latency configuration + vendor fallback keys, `ANativeWindow_setFrameRate` seamless refresh-rate switching, `AAudio` `PERFORMANCE_MODE_LOW_LATENCY`, and `VibratorManager` dual-motor rumble. | Replaces legacy Java/XML views with **Jetpack Compose Material 3 + MAD architecture (`data`/`domain`/`ui`)**, PiP seamless resize, and moves all touch-trackpad inertia physics into `vx-input` (Rust). |
| **`rustdesk/rustdesk`** | Production Rust remote desktop: 9-digit Device ID + 6-digit PIN UX, rendezvous/relay server, clipboard/file transfer, Windows Session 0 SYSTEM service + UAC secure desktop handling, privacy screen. | 9-digit grouped Device ID + rotatable 6-digit PIN (`vx_engine_get_local_identity`, `vx_engine_refresh_verify_pin`), standalone `vx-relay`, Windows Session 0 `LocalSystem` + `WTSQueryUserToken` worker split for UAC/LogonUI, and BLAKE3 chunked file sync. | Replaces RustDesk's productivity-oriented codec pipeline (30–100 ms latency) with Sunshine-class zero-copy GPU 4K@120Hz/2K@170Hz streaming, and avoids Flutter UI in favor of 100% native platform UIs. |
| **`n0-computer/iroh`** | Next-generation Rust QUIC P2P architecture (`quinn` + `rustls-ring`, simultaneous UDP hole-punching, relay fallback with automatic direct-path upgrade). | Core P2P architectural pattern: single `quinn` endpoint on dual-stack `[::]` UDP socket, mDNS LAN discovery + direct IPv6 + STUN NAT hole-punching + transparent `vx-relay` fallback (`VX_STATE_CONNECTED_LAN` -> `IPV6` -> `P2P` -> `RELAY`). | Embeds `quinn` 0.11 + `socket2` + `mdns-sd` + lightweight RFC 5389 STUN directly instead of pulling `iroh`'s full dependency tree (eliminates `aws-lc-sys`/CMake build risk, avoids heavy node-ticket bloat, and retains direct control over QUIC datagram pacing for video frames). |

---

## 3. Shared Rust Core Stack (`crates/*`) — Zero-CMake Verified

### 3.1 Hard Build Constraints (Enforced by `qa-auditor`)

* **No `cmake` in Rust builds:** Host macOS environment has no `cmake`. Every Cargo dependency across all 7 workspace crates MUST compile cleanly with `cargo build --workspace --release` using pure Rust or `cc` (C compiler only, as used by `ring`).
* **Crypto backend locked to `ring`:** Every TLS/QUIC/certificate crate MUST disable default features and explicitly select `ring`.
* **Forbidden Crates Blacklist (Instant Fail):**
  * `aws-lc-rs`, `aws-lc-sys` (requires `cmake` / NASM)
  * `openssl-sys` (cross-compile & OpenSSL linking fragility across OHOS/Android/Windows)
  * `opus-sys`, `audiopus_sys`, `opus_cmake_sys` (requires `cmake` / `libopus` C build inside Cargo)
  * `ffmpeg-sys-next`, `libvpx-sys`, `webrtc-sys` (massive C/C++ build chains; media encode/decode belongs in platform hardware SDKs)

### 3.2 Adopted Workspace Crates (`Cargo.toml`)

| Layer | Crate & Version | Features / Config | Exact Responsibility in Velox Core | Why Not Hand-Roll / Notes |
| :--- | :--- | :--- | :--- | :--- |
| **Async Runtime** | `tokio` `1.43` | `rt-multi-thread`, `net`, `sync`, `time`, `io-util`, `macros`, `fs`, `signal` | Drives QUIC I/O, timers, file streams, relay server, and background FFI worker runtime inside `VxEngine`. | Industry-standard work-stealing runtime with sub-millisecond timer wheel. |
| **QUIC Transport** | `quinn` `0.11` | `default-features = false`, `features = ["runtime-tokio", "rustls-ring"]` | Multiplexed TLS 1.3 transport: **unreliable QUIC datagrams** (video shards, cursor updates, relative mouse, audio) + **reliable QUIC streams** (control, keys, clipboard, chunked files). | Eliminates TCP head-of-line blocking while providing built-in encryption, 0-RTT/1-RTT handshake, congestion info, and connection migration. |
| **TLS & Identity** | `rustls` `0.23`, `rcgen` `0.13` | `default-features = false`, `ring` | Ephemeral/persisted Ed25519/ECDSA self-signed device certificates for QUIC mutual identity & trusted peer pinning. | Pure-Rust TLS 1.3 + `ring` avoids OpenSSL and `aws-lc`. |
| **Socket Tuning** | `socket2` `0.5` | `all` | Dual-stack IPv6/IPv4 (`[::]`, `only_v6(false)`), 8 MB `SO_SNDBUF`/`SO_RCVBUF` UDP kernel buffers to absorb 4K@120Hz I-frame bursts without OS tail-drop. | Standard `std::net::UdpSocket` cannot set socket buffer sizes or dual-stack flags portably. |
| **LAN Discovery** | `mdns-sd` `0.13` | default | Zero-config mDNS-SD advertisement and browsing on `_velox-remote._udp.local.` carrying 9-digit Device ID, OS type, and codec/Hz capabilities. | Pure Rust, zero Avahi/Bonjour C daemon dependency; works identically on macOS, Windows, Android, and HarmonyOS. |
| **Forward Error Correction** | `reed-solomon-erasure` `6.0` | default (SIMD auto-dispatch) | MTU-safe (`<= 1320 B`) video frame sharding (`k` data + `m` parity shards) achieving **0 ms retransmission-free recovery** under 10%+ burst packet loss. | Uses GF($2^8$) SIMD tables (NEON on arm64 / AVX2 on x86_64); >5 GB/s encode/reconstruct throughput. |
| **Wire Framing** | `zerocopy` `0.8` | `derive` | Zero-allocation, endian-safe binary framing for hot-path datagram headers (video shard header, cursor header, audio header). | Prevents UB pointer casts while sustaining >12,000 packets/sec at 4K@120Hz with zero heap copies. |
| **Control Codec** | `postcard` `1.1` + `serde` `1.0` | `alloc`, `use-std` | Compact binary serialization for reliable control messages, display negotiation, telemetry, and file transfer metadata. | 3–5× smaller and faster than JSON on wire; zero schema compiler (`protoc`) needed. |
| **FFI JSON Bridge** | `serde_json` `1.0` | default | Cold-path FFI JSON payloads (`config_json`, `vx_engine_poll_devices_json`, `vx_engine_poll_events_json`). | Self-describing across Swift/ArkTS/C++/Kotlin without ABI breakage on UI metadata additions. |
| **Compression** | `lz4_flex` `0.11` | default | Ultra-fast (>1 GB/s) pure-Rust LZ4 compression for BGRA hardware cursor bitmaps, large clipboard payloads, and compressible file chunks. | Pure Rust, zero C build, negligible latency (<0.1 ms per cursor). |
| **Integrity Hash** | `blake3` `1.5` | default | Per-chunk and whole-file cryptographic integrity verification for `vx-sync` file transfers and cursor shape hashing. | SIMD-accelerated, faster than SHA-256 by 5–10×; zero CMake. |
| **Desktop Clipboard** | `arboard` `3.4` | `default-features = false` (gated to `cfg(any(target_os = "macos", target_os = "windows"))`) | Optional host-side OS clipboard integration on desktop targets (`vx-sync`). Mobile targets bridge via native `Pasteboard Kit` / `ClipboardManager` -> `vx_sync_push_clipboard_text`. | Avoids raw Win32/NSPasteboard boilerplate in Rust core. |
| **Concurrency & Infra** | `parking_lot` `0.12`, `bytes` `1.9`, `tracing` `0.1`, `thiserror` `2.0`, `anyhow` `1.0`, `rand` `0.8` | standard | Fast non-poisoning locks, ref-counted zero-copy packet buffers (`Bytes`), structured logging, and ergonomic error propagation across FFI. | Battle-tested ecosystem standard. |

### 3.3 Evaluation of Candidate Additional Pure-Rust Zero-CMake Crates for `core-lead`

| Candidate Crate | Zero-CMake? | Recommendation | Engineering Rationale |
| :--- | :--- | :--- | :--- |
| **`stun_codec` `0.3`** / **`stun_rs`** | Yes (Pure Rust) | **Optional (Adopt if ICE/RFC 8489 attributes expand)** | For basic RFC 5389 STUN Binding Request + `XOR-MAPPED-ADDRESS` parsing in `vx-net`, a ~90-line `zerocopy` implementation has zero dependency overhead and full unit testability. Adopt `stun_codec` only if `vx-net` expands to authenticated STUN (`MESSAGE-INTEGRITY` / `FINGERPRINT` / TURN). |
| **`if-addrs` `0.13`** | Yes (libc only) | **Recommended for `vx-net`** | Reliably enumerates local LAN IPv4 and global unicast IPv6 interface addresses for mDNS TXT records and dual-stack candidate gathering without spawning OS subprocesses. |
| **`zeroize` `1.8`** | Yes (Pure Rust) | **Recommended for `vx-state`** | Zeroes 6-digit PINs and transient auth tokens from memory on rotation/disconnect. |
| **`enigo` `0.3` / `rdev`** | Mostly (OS frameworks) | **DO NOT adopt in `vx-ffi`** | `libvx_ffi` MUST remain 100% headless and identical across mobile + desktop targets. Host OS input injection belongs in native host layers (`macos-media` `CGEvent`, `win-media` `SendInput` + `ViGEmBus`) invoked via `VxHostCallbacks::on_inject_input`, where UAC/Session 0 and macOS Accessibility permissions are properly managed. |
| **`opus-decoder` / `opus-rs`** | Yes (Pure Rust) | **Do NOT use as primary; keep as fallback option** | All 4 target OSes ship hardware/SIMD-optimized Opus or native SDK support (`AudioToolbox` `kAudioFormatOpus` on macOS, `AMediaCodec` `audio/opus` on Android API 29+, `AVCodec Kit` `OH_AudioCodec` on HarmonyOS NEXT, `vcpkg opus` / MediaFoundation Opus MFT on Windows). Keep `libvx_ffi` codec-agnostic (passes opaque Opus frames via `vx_push_audio_packet` / `on_audio_packet`) so Cargo stays 100% zero-CMake. |

---

## 4. Platform-by-Platform Official SDK & Open-Source Driver Blueprints

### 4.1 macOS (`macos-media` & `macos-ui`) — macOS 14.0+ (Sonoma / Sequoia, Apple Silicon & Intel)

| Subsystem | Official Apple SDK / Framework | Exact APIs, Keys & Flags | Zero-Copy & Latency Contract |
| :--- | :--- | :--- | :--- |
| **Screen & System Audio Capture** | **ScreenCaptureKit** (`ScreenCaptureKit.framework`) | `SCShareableContent`, `SCContentFilter`, `SCStream`, `SCStreamConfiguration`:<br>• `minimumFrameInterval = CMTime(value: 1, timescale: Int32(hz))`<br>• `showsCursor = false` (separate hardware cursor path)<br>• `capturesAudio = true`, `excludesCurrentProcessAudio = true`, `sampleRate = 48000`, `channelCount = 2`<br>• `queueDepth = 3` (never >4)<br>• `pixelFormat`: `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (HDR10), `kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange` (4:4:4 10-bit), `kCVPixelFormatType_420YpCbCr8BiPlanarFullRange` (SDR) | `SCStreamOutput` delivers `CMSampleBuffer` backed by GPU `IOSurface` (`CVPixelBuffer`) directly into `VTCompressionSessionEncodeFrame` without CPU readback. |
| **Hardware Video Encode** | **VideoToolbox** (`VideoToolbox.framework`) | `VTCompressionSessionCreate` (`kCMVideoCodecType_HEVC`, optional `kCMVideoCodecType_H264` fallback):<br>• `kVTVideoEncoderSpecification_EnableLowLatencyRateControl = kCFBooleanTrue`<br>• `kVTCompressionPropertyKey_RealTime = kCFBooleanTrue`<br>• `kVTCompressionPropertyKey_AllowFrameReordering = kCFBooleanFalse` (0 B-frames)<br>• `kVTCompressionPropertyKey_ExpectedFrameRate = hz`<br>• `kVTCompressionPropertyKey_AverageBitRate` + `kVTCompressionPropertyKey_DataRateLimits`<br>• Profile selection: `kVTProfileLevel_HEVC_Main_AutoLevel`, `kVTProfileLevel_HEVC_Main10_AutoLevel`, `kVTProfileLevel_HEVC_Main444_AutoLevel`, `kVTProfileLevel_HEVC_Main44410_AutoLevel`<br>• Force IDR on `on_request_keyframe`: `kVTEncodeFrameOptionKey_ForceKeyFrame = kCFBooleanTrue` | Annex-B conversion (length-prefixed AVCC/HVCC -> `00 00 00 01` start codes with prepended VPS/SPS/PPS on IDR frames) pushed to `vx_host_push_video_frame`. Report encode duration via `vx_host_report_encode_latency`. |
| **Hardware Video Decode** | **VideoToolbox** (`VideoToolbox.framework`) | `VTDecompressionSessionCreate` (`HEVC`, `AV1` on M3+, `H264`):<br>• `kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder = kCFBooleanTrue`<br>• `kCVPixelBufferMetalCompatibilityKey = kCFBooleanTrue`<br>• Decode flag: `kVTDecodeFrame_1xRealTimePlayback` (avoid `_EnableAsynchronousDecompression` frame reordering buffer buildup) | Output `CVPixelBuffer` (`IOSurface`) passed zero-copy to Metal. Report decode ms via `vx_client_report_decode_latency`. |
| **GPU Rendering & HDR** | **Metal / MetalKit / QuartzCore** | `MTKView` / `CAMetalLayer`:<br>• `CVMetalTextureCacheCreateTextureFromImage` (zero-copy Y/UV or Y/U/V plane sampling)<br>• `wantsExtendedDynamicRangeContent = true` + `pixelFormat = .rgba16Float` / `.bgr10a2Unorm` + `CGColorSpace.itur_2100_PQ` when `VX_FRAME_HDR10` or `VX_FRAME_HDR_VIVID` is set<br>• Fragment shader supports BT.709, BT.2020 PQ, and YUV 4:4:4 full-range matrix without chroma blur<br>• Separate Metal textured quad renders hardware cursor (`on_cursor_update`) at local display refresh rate (ProMotion 120Hz) | Zero CPU texture upload for video frames. Cursor shape textures cached in dictionary keyed by `shape_hash`. |
| **Audio Codec & I/O** | **AudioToolbox** + **AVFoundation** | • `AudioConverterNew` with native **`kAudioFormatOpus`** (48 kHz, 2 ch, 10 ms / 20 ms frames — built into macOS since 10.13, **zero libopus dependency**)<br>• `AVAudioEngine` / `AUAudioUnit` (`kAudioUnitSubType_HALOutput`) for low-latency playback and mic capture (`is_mic = true`) | Pushes encoded Opus to `vx_push_audio_packet` and decodes `on_audio_packet` directly into lock-free PCM ring buffer. |
| **Virtual Display & Privacy Blank** | **CoreGraphics** + **AppKit** | • **`CGVirtualDisplay`** (`CGVirtualDisplayDescriptor`, `CGVirtualDisplayMode`, `CGVirtualDisplaySettings`) dynamically resolved for headless/custom resolution & refresh-rate virtual monitor creation when `virtual_display == true`<br>• **Privacy Blank**: Borderless black `NSWindow` per physical screen with `level = .screenSaver`, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`, `sharingType = .none` (excluded from `ScreenCaptureKit` capture while physically blanking monitor) | Cleanly tears down virtual display & blackout windows on disconnect or `privacy_blank = false`. |
| **Input & Gamepad** | **CoreGraphics (`CGEvent`)** + **GameController** | • Host injection: `CGEvent(mouseEventSource:...)`, `CGEvent(keyboardEventSource:...)`, `CGEvent(scrollWheelEvent2Source:...)`, `CGEventPost(.cghidEventTap)` (requires Accessibility permission `AXIsProcessTrusted`)<br>• Client gamepad: `GCController` (`extendedGamepad`) -> `vx_client_send_gamepad`; rumble via `CoreHaptics` (`CHHapticEngine`) on `on_rumble` | Absolute pointer maps normalized `[0,1]` to active display bounds; relative pointer uses `CGEventField.mouseEventDeltaX/Y` with `CGAssociateMouseAndMouseCursorPosition(0)` in locked FPS mode. |
| **UI & Materials** | **SwiftUI + AppKit** | `SwiftUI` (macOS 14+ `@Observable`), `.ultraThinMaterial`, `.spring(response:, dampingFraction:)`, `.matchedGeometryEffect`, `.contentTransition(.numericText())`, `NSPasteboard` | 100% native macOS HIG look and feel. |

---

### 4.2 HarmonyOS NEXT (`ohos-ndk` & `ohos-arkui`) — API 12+ (HarmonyOS 5.0+)

| Subsystem | Official HarmonyOS Kit | Exact Native / ArkTS APIs & Keys | Zero-Copy & Latency Contract |
| :--- | :--- | :--- | :--- |
| **Hardware Video Decode + HDR Vivid** | **AVCodec Kit** (`libnative_media_vdec.so`, `libnative_media_core.so`) | `OH_VideoDecoder_CreateByMime` (`OH_AVCODEC_MIMETYPE_VIDEO_HEVC`, `OH_AVCODEC_MIMETYPE_VIDEO_AV1`, `OH_AVCODEC_MIMETYPE_VIDEO_AVC`):<br>• `OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1)`<br>• `OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH / HEIGHT / FRAME_RATE)`<br>• **Surface Zero-Copy**: `OH_VideoDecoder_SetSurface(vdec, nativeWindow)`<br>• **HDR10 / HDR Vivid**: Parse HEVC SEI (CUVA/ITU-T T.35) or AV1 Metadata OBU; configure `OH_MD_KEY_PROFILE = HEVC_PROFILE_MAIN_10`, `OH_MD_KEY_COLOR_PRIMARIES = COLOR_PRIMARY_BT2020`, `OH_MD_KEY_TRANSFER_CHARACTERISTICS = TRANSFER_CHARACTERISTIC_PQ` (or `HLG`), `OH_MD_KEY_MATRIX_COEFFICIENTS = MATRIX_COEFFICIENT_BT2020_CL/NCL`<br>• Render immediately on `OnNewOutputBuffer`: `OH_VideoDecoder_RenderOutputBuffer(vdec, index)` | Zero-copy hardware decode straight into `OHNativeWindow` surface buffer. Never copy decoded YUV to CPU RAM. Report decode ms via `vx_client_report_decode_latency`. |
| **Native Render Surface** | **ArkGraphics 2D / XComponent** (`libace_ndk.so`, `libnative_window.so`) | • ArkUI `XComponent({ id: 'vx_stream_surface', type: XComponentType.SURFACE, libraryname: 'vx_ohos_bridge' })`<br>• C++ `OH_NativeXComponent_RegisterCallback` (`OnSurfaceCreated`, `OnSurfaceChanged`, `OnSurfaceDestroyed`) -> `OHNativeWindow*`<br>• Configure HDR Vivid / wide gamut color space via `OH_NativeWindow_SetColorSpace` (`OH_COLORSPACE_BT2020_PQ_LIMIT` / `OH_COLORSPACE_DISPLAY_P3`) & dynamic frame rate via `OH_NativeWindow_NativeWindowHandleOpt` (`SET_DESIRED_PRESENT_TIMESTAMP` / `SET_FRAME_RATE`) | Surface lifecycle safely pauses/reconfigures `OH_VideoDecoder` on `OnSurfaceDestroyed` / `OnSurfaceCreated` without crashing on foldable screen unfold/rotation. |
| **Ultra-Low-Latency Audio** | **Audio Kit (`OHAudio`)** (`libohaudio.so`) + **AVCodec Kit** (`OH_AudioCodec`) | • `OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER)`<br>• `OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_FAST)`<br>• `OH_AudioStreamBuilder_SetSamplingRate(builder, 48000)`, `ChannelCount(2)`, `SampleFormat(AUDIOSTREAM_SAMPLE_FORMAT_S16LE)`, `RendererInfo(AUDIOSTREAM_USAGE_GAME)`<br>• Callback-driven PCM pull from lock-free ring buffer filled by `OH_AudioCodec` (`OH_AVCODEC_MIMETYPE_AUDIO_OPUS`)<br>• Mic passthrough: `AUDIOSTREAM_TYPE_CAPTURER` + `AUDIOSTREAM_LATENCY_MODE_FAST` -> Opus encode -> `vx_push_audio_packet(..., is_mic=true)` | `AUDIOSTREAM_LATENCY_MODE_FAST` activates hardware fast-track mixer path (<15 ms audio output latency). |
| **Touch, Gamepad & Haptics** | **ArkUI** + **Game Controller Kit** + **Sensor Service Kit** | • Raw multi-touch events (`onTouch`) forwarded directly to NAPI -> `vx_client_feed_touch` (plus 120Hz `displaySync` frame callback calling `vx_client_tick_touch_inertia`)<br>• Hardware controllers: `@kit.GameControllerKit` (`gameController`) -> `vx_client_send_gamepad`<br>• Rumble (`on_rumble`): `@kit.SensorServiceKit` `vibrator.startVibration({ type: 'time', duration: durationMs }, { usage: 'simulateReality' })` (or transient intensity modulation) | Zero gesture math re-implemented in ArkTS; all inertia & coordinate mapping executed in `vx-input`. |
| **Clipboard, Files & Background** | **Basic Services Kit** + **Core File Kit** + **Background Tasks Kit** | • `@kit.BasicServicesKit` `pasteboard.getSystemPasteboard()` synced with `vx_sync_push_clipboard_text` / `on_clipboard_text`<br>• `@kit.CoreFileKit` `picker.DocumentViewPicker` -> `vx_sync_send_file`<br>• `@kit.BackgroundTasksKit` `backgroundTaskManager.startBackgroundRunning` (`AUDIO_PLAYBACK` / `DATA_TRANSFER`) during active stream | Keeps QUIC session alive briefly during app switch or split-screen multitasking. |
| **UI & Motion** | **ArkUI (Stage Model)** | `@kit.ArkUI` (`curves.springMotion`, `curves.responsiveSpringMotion`, `animateTo`, `geometryTransition`, `.backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN)`, `Navigation`, `BreakpointSystem`) | Native HarmonyOS NEXT visual hierarchy and physical gesture continuity. |

---

### 4.3 Windows (`win-media` & `win-ui`) — Windows 10 21H2+ / Windows 11 (x64 & ARM64)

| Subsystem | Official SDK / Signed Open-Source Driver | Exact APIs, Keys & Flags | Zero-Copy & Latency Contract |
| :--- | :--- | :--- | :--- |
| **Desktop Capture & Cursor Separation** | **DXGI Desktop Duplication** (`dxgi1_5.lib`, `d3d11.lib`) | `IDXGIOutput5::DuplicateOutput1` (preferred for HDR10 `DXGI_FORMAT_R10G10B10A2_UNORM` / `R16G16B16A16_FLOAT`, fallback `IDXGIOutput1::DuplicateOutput`):<br>• `AcquireNextFrame` -> GPU `ID3D11Texture2D` stays in VRAM<br>• Hardware cursor extracted from `DXGI_OUTDUPL_FRAME_INFO::PointerPosition` & `GetFramePointerShape` -> hashed (`blake3`/FNV64) -> `vx_host_push_cursor`<br>• Recover cleanly on `DXGI_ERROR_ACCESS_LOST` (resolution change, fullscreen exclusive game, UAC / Secure Desktop switch) | Zero CPU framebuffer readback. Optional fallback to `Windows.Graphics.Capture` only if hybrid GPU restricts DXGI output duplication. |
| **Hardware Video Encode** | **NVENC SDK** (Primary on NVIDIA) + **MediaFoundation D3D11VA** (Universal AMD/Intel/NVIDIA Fallback) | • **NVENC**: `NvEncOpenEncodeSessionEx(NV_ENC_DEVICE_TYPE_DIRECTX)` accepting `ID3D11Texture2D` directly, `NV_ENC_TUNING_INFO_ULTRA_LOW_LATENCY`, `NV_ENC_PRESET_P1`–`P4`, `frameIntervalP = 1` (0 B-frames), `enableIntraRefresh = 1`, HEVC Main / Main10 / Main444 (`chromaFormatIDC = 3`) & AV1 (`NV_ENC_CODEC_AV1_GUID`)<br>• **MediaFoundation D3D11VA**: `IMFDXGIDeviceManager`, `CODECAPI_AVLowLatencyMode = TRUE`, `MFT_LOW_LATENCY = TRUE`, `CODECAPI_AVEncMPVGOPSize`, `CODECAPI_AVEncCommonMeanBitRate`, `CODECAPI_AVEncVideoForceKeyFrame` on `on_request_keyframe` | D3D11 shared texture directly fed from DXGI DD into NVENC/MF MFT on the same GPU adapter. |
| **Hardware Video Decode & Flip-Model Render** | **MediaFoundation D3D11VA** + **Direct3D 11 / DXGI 1.5 (`IDXGISwapChain3`)** | • D3D11VA decoder (`MFT_LOW_LATENCY = TRUE`, `CODECAPI_AVLowLatencyMode = TRUE`) decodes directly to `ID3D11Texture2D` (`NV12`/`P010`/`AYUV`/`Y410`)<br>• SwapChain: `DXGI_SWAP_EFFECT_FLIP_DISCARD`, `BufferCount = 2` (or `3` for VRR), `DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING` (checked via `IDXGIFactory5::CheckFeatureSupport(DXGI_FEATURE_PRESENT_ALLOW_TEARING)`), `Present(0, DXGI_PRESENT_ALLOW_TEARING)` for ultra-low-latency VRR / unlocked presentation<br>• HDR10: `IDXGISwapChain3::SetColorSpace1(DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020)`<br>• Hosted in WinUI 3 via `SwapChainPanel` (`ISwapChainPanelNative`) or dedicated child HWND for tearing-capable Flip-Model | Zero CPU copy decode -> HLSL YUV-to-RGB shader (BT.709 / BT.2020 PQ / YUV 4:4:4) + hardware cursor sprite quad -> Flip-Model present. |
| **Low-Latency Audio** | **WASAPI** (`mmdevapi`, `AudioClient`) + **Opus** (`vcpkg` `opus` or Windows 10+ MF Opus MFT) | • `IAudioClient3::InitializeSharedAudioStream` using `GetSharedModeEnginePeriod` minimal buffer (2–10 ms)<br>• Host capture: `AUDCLNT_STREAMFLAGS_LOOPBACK` (captures system audio even when physical speakers are muted via endpoint volume or virtual audio sink)<br>• Client render: `IAudioRenderClient`, mic capture: `IAudioCaptureClient` | Lock-free ring buffer between WASAPI event-driven audio thread and `vx_push_audio_packet` / `on_audio_packet`. |
| **Virtual Gamepad Driver (WHQL-Signed)** | **ViGEmBus** (`nefarius/ViGEmBus`) + `vigemclient` (already in `vcpkg.json`) | `vigem_alloc()` -> `vigem_connect()` -> `vigem_target_x360_alloc()` -> `vigem_target_x360_update()` on `VX_INPUT_GAMEPAD`; register `vigem_target_x360_register_notification` to forward motor rumble (`LargeMotor`/`SmallMotor`) -> `vx_host_send_rumble` | Kernel-mode Xbox 360 / DS4 emulation recognized natively by DirectInput/XInput games; gracefully degrades if driver not installed (surfaced in Settings diagnostics). |
| **Virtual Display & Privacy Screen (WHQL-Signed)** | **Virtual-Display-Driver** (`VirtualDrivers/Virtual-Display-Driver`) / **SudoVDA** (`ClassicOldSong/VirtualDisplayDriver`, IddCx) | • Dynamically attaches a virtual display matching client's `width x height @ refresh_hz` + HDR10 when `virtual_display == true`, using Win32 `DisplayConfig` (`QueryDisplayConfig` / `SetDisplayConfig`)<br>• **Privacy Blank**: Switches active topology to Virtual Display only (turning off physical monitors via `SetDisplayConfig`) OR creates a `WS_EX_TOPMOST` blackout window marked with `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)` on physical displays | Enables true headless 4K@120Hz / 2K@170Hz streaming and instant physical screen privacy blanking without hardware HDMI dummy plugs. |
| **Session 0 Service & UAC / Input** | **Win32 Service Control Manager + WTS APIs + `SendInput`** | • `VeloxRemoteSvc` runs in **Session 0** as `LocalSystem`<br>• Detects active interactive session via `WTSGetActiveConsoleSessionId()`, spawns per-session capture/input worker via `WTSQueryUserToken` -> `DuplicateTokenEx` -> `CreateProcessAsUser` targeting `winsta0\default` (and switches desktop handle via `OpenInputDesktop` / `SetThreadDesktop` for UAC/Ctrl+Alt+Del Secure Desktop)<br>• Mouse/keyboard injection via `SendInput` (`MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK`, `KEYEVENTF_SCANCODE`) | Solves Session 0 isolation cleanly without forcing the client WinUI 3 GUI to run elevated. |
| **UI & Motion** | **WinUI 3 / Windows App SDK 1.6+** (`cppwinrt`, `wil`, `nlohmann-json`) | `MicaBackdrop`, `DesktopAcrylicBackdrop`, `Microsoft.UI.Composition` `SpringScalarNaturalMotionAnimation` / `SpringVector3NaturalMotionAnimation`, `PerMonitorV2` `app.manifest` | Native Windows 11 Fluent geometry and hardware-composited animations. |

---

### 4.4 Android (`android-ndk` & `android-ui`) — Android 10+ (API 29+, Target API 35)

| Subsystem | Official Android SDK / Jetpack / NDK | Exact APIs, Keys & Flags | Zero-Copy & Latency Contract |
| :--- | :--- | :--- | :--- |
| **Hardware Video Decode** | **Android NDK `AMediaCodec`** (`libmediandk.so`, `<media/NdkMediaCodec.h>`) | `AMediaCodec_createDecoderByType("video/hevc" / "video/av01" / "video/avc")`:<br>• API 30+: `AMediaFormat_setInt32(fmt, "low-latency", 1)` (`AMEDIAFORMAT_KEY_LOW_LATENCY`)<br>• SoC low-latency vendor hints (best-effort): `"vendor.qti-ext-dec-low-latency.enable" = 1` (Qualcomm), `"vendor.rtc-ext-dec-low-latency.enable" = 1`, `"vendor.low-latency.enable" = 1` (MediaTek/Exynos)<br>• `AMEDIAFORMAT_KEY_PRIORITY = 0` (realtime), `AMEDIAFORMAT_KEY_OPERATING_RATE = 32767` (max clock)<br>• Zero-copy output: `AMediaCodec_configure(codec, fmt, nativeWindow, nullptr, 0)`<br>• `AMediaCodec_releaseOutputBuffer(codec, idx, true)` immediately (never delay queued frames) | Zero-copy hardware decode straight to `SurfaceView`'s `ANativeWindow`. Report decode ms via `vx_client_report_decode_latency`. |
| **High-Refresh Display Pacing** | **Android NDK `ANativeWindow`** (`libandroid.so`, `<android/native_window.h>`) | • `ANativeWindow_fromSurface(env, surface)` from Compose `AndroidView { SurfaceView }` (never `TextureView` for 120Hz+ low-latency streaming—`SurfaceView` bypasses Compose/HWUI composition buffer queue!)<br>• API 31+: `ANativeWindow_setFrameRateWithChangeStrategy(win, targetHz, ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE, ANATIVEWINDOW_CHANGE_FRAME_RATE_ONLY_IF_SEAMLESS)`<br>• API 30 fallback: `ANativeWindow_setFrameRate(win, targetHz, ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE)` | Eliminates 1–2 frames of SurfaceFlinger latency vs. `TextureView` and locks display to 120Hz/144Hz/170Hz seamlessly. |
| **Ultra-Low-Latency Audio** | **Android NDK `AAudio`** (`libaaudio.so`, `<aaudio/AAudio.h>`) + `AMediaCodec` (`audio/opus`) | • `AAudioStreamBuilder_setDirection(AAUDIO_DIRECTION_OUTPUT)`<br>• `AAudioStreamBuilder_setPerformanceMode(AAUDIO_PERFORMANCE_MODE_LOW_LATENCY)`<br>• `AAudioStreamBuilder_setSharingMode(AAUDIO_SHARING_MODE_EXCLUSIVE)` (OS auto-falls back to `SHARED` if unavailable)<br>• `AAUDIO_FORMAT_PCM_I16` / `FLOAT`, 48 kHz stereo, `AAUDIO_USAGE_GAME`, data callback pulling from lock-free ring buffer<br>• Mic capture: `AAUDIO_DIRECTION_INPUT` + `AAUDIO_PERFORMANCE_MODE_LOW_LATENCY`<br>• Opus decode/encode via native `AMediaCodec` `"audio/opus"` (built-in since API 29) | Hardware MMAP / FastMixer path (<15 ms audio output latency) with zero third-party audio engine overhead. |
| **Input, Gamepad & Rumble** | **Android `InputDevice` / `MotionEvent` / `VibratorManager`** | • `SurfaceView` `onTouchEvent` forwards every pointer (`ACTION_DOWN`, `ACTION_POINTER_DOWN`, `ACTION_MOVE`, `ACTION_UP`, `ACTION_POINTER_UP`, `ACTION_CANCEL`) -> JNI -> `vx_client_feed_touch`; `Choreographer.FrameCallback` ticks `vx_client_tick_touch_inertia` at display VSync<br>• Gamepad `KeyEvent` / `MotionEvent` (`SOURCE_GAMEPAD` / `SOURCE_JOYSTICK`) -> `vx_client_send_gamepad`<br>• Rumble (`on_rumble`): API 31+ `InputDevice.vibratorManager` (`CombinedVibration.createParallel`) or phone `VibratorManager` | Zero duplicated gesture/inertia physics in Kotlin. |
| **UI, Adaptive Layouts & PiP** | **Jetpack Compose + Material 3 + AndroidX** | • `androidx.compose:compose-bom`, `androidx.compose.material3`, `material3-window-size-class` (Phone / Foldable / Tablet responsive rails)<br>• `androidx.lifecycle:lifecycle-runtime-compose` (`collectAsStateWithLifecycle`), `lifecycle-viewmodel-compose`, `androidx.navigation:navigation-compose`<br>• `PictureInPictureParams.Builder().setAspectRatio(...).setSeamlessResizeEnabled(true).setAutoEnterEnabled(true)` | True Android MAD architecture (`data` / `domain` / `ui`) with seamless PiP resizing. |
| **Rust Cross-Compilation** | **`cargo-ndk`** + **NDK CMake** | `cargo ndk -t arm64-v8a -t x86_64 -o platforms/android/app/src/main/jniLibs build -p vx-ffi --release` linked by `app/src/main/cpp/CMakeLists.txt` against `libvx_ffi.so` | Automated ABI-aligned `.so` packaging into Gradle `jniLibs`. |

---

## 5. Cross-Check Against `include/vx_core.h` & ABI Recommendations for `core-lead`

### 5.1 Complete Symbol Ownership & Call Matrix

| `include/vx_core.h` Symbol Group | Caller(s) | Provider / Handler | Notes |
| :--- | :--- | :--- | :--- |
| `vx_engine_create`, `vx_engine_destroy`, `vx_engine_get_last_error`, `vx_string_free` | All 4 UI shells (`macos-ui`, `ohos-arkui`, `win-ui`, `android-ui`) | `vx-ffi` | Must wrap all calls with `catch_unwind` -> `VX_ERR_PANIC (-99)`. |
| `vx_engine_get_local_identity`, `vx_engine_refresh_verify_pin`, `vx_engine_set_verify_pin`, `vx_engine_trust_device`, `vx_engine_set_relay_server` | All 4 Lobby & Settings UIs | `vx-state` / `vx-ffi` | Drives the 9-digit Device ID + 6-digit PIN Hero Card and Trusted Devices. |
| `vx_engine_poll_devices_json`, `vx_engine_poll_events_json` | All 4 UI ViewModels (500 ms poll or reactive event pump) | `vx-net` (`mdns-sd`) / `vx-state` | Drives Discovered LAN/IPv6/Saved Device Cards and connection/file toast events. |
| `vx_engine_start_host`, `vx_engine_stop_host`, `vx_engine_connect`, `vx_engine_start_loopback`, `vx_engine_disconnect` | All 4 UI shells + media bridges | `vx-net` / `vx-ffi` | Loopback mode enables instant single-machine E2E QA verification. |
| `vx_host_push_video_frame`, `vx_host_push_cursor`, `vx_host_set_monitors`, `vx_host_send_rumble`, `vx_host_report_encode_latency` | Host media pipelines (`macos-media`, `win-media`) | `vx-protocol` / `vx-net` | Annex-B NALUs (`VX_CODEC_HEVC`/`AV1`/`H264`, `VX_FRAME_KEYFRAME`/`YUV444`/`HDR10`/`HDR_VIVID`). |
| `vx_push_audio_packet` | Host (`is_mic = false`) & Client (`is_mic = true`) audio engines | `vx-net` | Bidirectional 48 kHz Opus packets. |
| `vx_client_send_pointer`, `vx_client_send_keyboard`, `vx_client_send_combo_keys`, `vx_client_send_gamepad` | All 4 Client Streaming UIs & Gamepad controllers | `vx-input` / `vx-net` | Combo keys power 1-tap `Ctrl+Alt+Del`, `Win+D`, `Alt+Tab`, `Cmd+Space` HUD chips. |
| `vx_client_feed_touch`, `vx_client_tick_touch_inertia`, `vx_client_set_touch_config` | Mobile clients (`ohos-arkui`, `android-ui`) + touchscreen Windows/macOS | `vx-input` | Single source of truth for trackpad acceleration, 2-finger inertia scroll, and letterbox direct-touch. |
| `vx_client_configure_display`, `vx_client_request_keyframe` | All 4 Streaming HUD drawers | `vx-net` -> `VxHostCallbacks` | Controls resolution/Hz (`4K@120`/`2K@170`), monitor index, `virtual_display`, `privacy_blank`, `yuv444`, `hdr`. |
| `vx_sync_push_clipboard_text`, `vx_sync_send_file`, `vx_sync_set_receive_dir` | All 4 File Transfer & Streaming UIs | `vx-sync` | Chunked BLAKE3-verified QUIC stream file transfer & bidirectional UTF-8 clipboard. |
| `vx_client_report_decode_latency`, `vx_engine_get_telemetry` | All 4 Media decoders & Streaming HUD telemetry strips | `vx-state` | Populates `VxTelemetrySnapshot` (FPS, encode/decode ms, RTT, Mbps, loss %, FEC recovered, display flags, file progress). |

### 5.2 Actionable ABI & JSON Contract Recommendations for `core-lead`

Cross-checking the current `include/vx_core.h` (lines 1–214) against all Phase 2 requirements reveals **two small, high-value ABI improvements** and **three standardized JSON schemas** that should be locked before Phase 2 starts:

1. **CRITICAL GAP — Client-to-Host Microphone Callback in `VxHostCallbacks`:**
   * `vx_push_audio_packet(..., bool is_mic)` and `VxClientCallbacks::on_audio_packet` already exist, **but `VxHostCallbacks` (lines 137–146) currently lacks `on_audio_packet`**. Without it, a macOS/Windows host cannot receive client microphone passthrough (`is_mic == true`).
   * **Recommendation:** Add to `VxHostCallbacks`:
     ```c
     void (*on_audio_packet)(void* ctx, const uint8_t* opus_ptr, size_t opus_len,
                             uint32_t sample_rate, uint16_t channels, uint64_t pts_us, bool is_mic);
     ```
2. **HIGH-VALUE ADDITION — Host Physical Speaker Mute Control (`on_configure_audio` / `vx_client_configure_audio`):**
   * UU远程's Privacy & Audio drawer lets the client mute the **host's physical speakers** independently of muting local client playback (so people near the remote PC cannot hear audio while the client still hears it).
   * **Recommendation:** Either add `vx_client_configure_audio(VxEngine* engine, bool mute_host_speakers, bool enable_mic_passthrough)` + matching `VxHostCallbacks::on_configure_audio(void* ctx, bool mute_host_speakers, bool enable_mic_passthrough)` and `bool host_audio_muted` / `bool mic_passthrough_on` in `VxTelemetrySnapshot`, OR note client-local mute if ABI is strictly frozen.
3. **Standardized Cold-Path JSON Contracts (Zero Ambiguity Across All 4 UIs):**
   * **`config_json` (`vx_engine_create`)**:
     ```json
     {
       "device_name": "MacBook Pro",
       "os_type": "macos",
       "data_dir": "/path/to/app/support",
       "relay_addr": "relay.velox.local:47990",
       "max_bitrate_kbps": 120000,
       "preferred_codec": "hevc",
       "enable_mdns": true,
       "enable_ipv6": true
     }
     ```
   * **`vx_engine_poll_devices_json()` output array**:
     ```json
     [
       {
         "device_id": "384920156",
         "name": "Gaming-Rig-RTX4090",
         "os": "windows",
         "addresses": ["192.168.1.42:47989", "[240e::1]:47989"],
         "route_hint": "lan",
         "online": true,
         "trusted": true,
         "capabilities": {
           "max_width": 3840,
           "max_height": 2160,
           "max_hz": 120,
           "hevc": true,
           "av1": true,
           "yuv444": true,
           "hdr": true
         }
       }
     ]
     ```
   * **`vx_engine_poll_events_json()` output array** (drained on poll):
     ```json
     [
       { "type": "connection_changed", "state": 2, "peer_id": "384920156", "route": "lan" },
       { "type": "file_received", "filename": "design.fig", "path": "/Downloads/design.fig", "bytes": 14280192, "blake3_ok": true },
       { "type": "error", "code": -3, "message": "Invalid 6-digit verification PIN" }
     ]
     ```
