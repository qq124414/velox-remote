# Velox Remote — HarmonyOS NEXT (API 12+ / 5.0.0) Native Client

100% native **HarmonyOS NEXT Stage Model** application built strictly on Huawei's official **3-Layer Multi-Device Architecture** (`commons` → `features` → `products/default`), bridging **ArkUI** to zero-copy C++ NDK hardware media kits (**AVCodec Kit**, **XComponent / OHNativeWindow**, **OHAudio**) and Velox Remote's shared zero-CMake Rust core (`libvx_ffi.so`).

---

## Architecture Overview (Strict 3-Layer Acyclic Layout)

```text
platforms/harmonyos/
├── AppScope/                         # Bundle identity (com.velox.remote, minAPIVersion: 12), layered app icon
├── build-profile.json5               # HarmonyOS 5.0.0(12), useNormalizedOHMUrl: true, 7 registered modules
├── hvigor/hvigor-config.json5        # modelVersion: "5.0.0"
├── hvigorfile.ts                     # appTasks
├── oh-package.json5                  # Root workspace package
├── scripts/build_rust_ohos.sh        # Cross-compiles crates/vx-ffi -> libvx_ffi.so (arm64-v8a / x86_64)
├── commons/                          # LAYER 1 (Static HARs — zero upward imports)
│   ├── vx_core_napi/                 # @velox/core_napi: C++ NDK zero-copy bridge + thread-safe N-API facade
│   └── design_system/                # @velox/design_system: UU远程 tokens, VeloxMotion springs, BreakpointSystem
├── features/                         # LAYER 2 (Static HARs — imports commons/* only, zero sibling imports)
│   ├── lobby/                        # @velox/feature_lobby
│   ├── stream/                       # @velox/feature_stream
│   ├── files/                        # @velox/feature_files
│   └── settings/                     # @velox/feature_settings
└── products/                         # LAYER 3 (Entry HAP — composes features + commons)
    └── default/                      # EntryAbility, permissions, backgroundModes, adaptive navigation shell
```

### Native C++ NDK Media Pipeline (`commons/vx_core_napi`)

| File | Official HarmonyOS NEXT Kit | Responsibility |
| :--- | :--- | :--- |
| `vx_xcomponent_surface.{h,cpp}` | `OH_NativeXComponent` + `OHNativeWindow` (`libace_ndk.z.so`, `libnative_window.so`) | Registers `OnSurfaceCreated`/`OnSurfaceChanged`/`OnSurfaceDestroyed`/`DispatchTouchEvent`, retains `OHNativeWindow*`, configures SDR/HDR PQ color space + HDR Vivid dynamic metadata, and forwards raw touches directly to `vx_client_feed_touch` (zero duplicated gesture math). |
| `vx_avcodec_decoder.{h,cpp}` | **AVCodec Kit** `OH_VideoDecoder` (`libnative_media_vdec.so`, `libnative_media_core.so`) | Hardware zero-copy HEVC/AV1/H.264 decoder with `OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY = 1`, HEVC SEI / AV1 Metadata OBU CUVA HDR Vivid parsing, `OH_VideoDecoder_SetSurface`, immediate `OH_VideoDecoder_RenderOutputBuffer`, and real decode latency reporting via `vx_client_report_decode_latency`. |
| `vx_ohaudio_engine.{h,cpp}` | **Audio Kit** `OHAudio` (`libohaudio.so`) + `OH_AudioCodec` (`libnative_media_acodec.so`) | `AUDIOSTREAM_LATENCY_MODE_FAST` lock-free SPSC ring renderer (`AUDIOSTREAM_USAGE_GAME`) + Opus decoder, and `AUDIOSTREAM_LATENCY_MODE_FAST` mic capturer + Opus encoder forwarding directly to `vx_push_audio_packet(..., is_mic = true)`. |
| `vx_napi_module.cpp` | **N-API** (`libace_napi.z.so`) | Full C99 `include/vx_core.h` bindings; video & audio stay 100% in C++, while Rust Tokio callbacks (`on_clipboard_text`, `on_rumble`, `on_cursor_update`) cross to ArkTS strictly via `napi_create_threadsafe_function` / `napi_call_threadsafe_function`. |

---

## Prerequisites

1. **DevEco Studio 5.0.0+** with **HarmonyOS NEXT API 12 (5.0.0)** SDK & Native NDK (`llvm`, `sysroot`, `cmake`).
2. **Rust toolchain** (`1.80+`) with OHOS target:
   ```bash
   rustup target add aarch64-unknown-linux-ohos
   # Optional for x86_64 emulator:
   rustup target add x86_64-unknown-linux-ohos
   ```
3. Set `OHOS_NDK_HOME` to your HarmonyOS Native SDK directory:
   ```bash
   export OHOS_NDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
   ```

---

## Build Steps

### 1. Cross-Compile Rust Core (`libvx_ffi.so`)

```bash
chmod +x platforms/harmonyos/scripts/build_rust_ohos.sh
./platforms/harmonyos/scripts/build_rust_ohos.sh arm64
# Or build both arm64-v8a and x86_64:
./platforms/harmonyos/scripts/build_rust_ohos.sh all
```

This builds `crates/vx-ffi` (zero-CMake, `ring`-only TLS/QUIC) and places stripped `libvx_ffi.so` binaries into:
- `platforms/harmonyos/commons/vx_core_napi/src/main/libs/arm64-v8a/libvx_ffi.so`
- `platforms/harmonyos/commons/vx_core_napi/src/main/libs/x86_64/libvx_ffi.so`

### 2. Build & Run in DevEco Studio

1. Open `platforms/harmonyos` in **DevEco Studio 5.0+**.
2. Wait for `ohpm` and `hvigor` sync to resolve all 7 local workspace modules.
3. Configure automatic signing under **File → Project Structure → Signing Configs** for physical HarmonyOS NEXT devices.
4. Click **Build → Build Hap(s)/APP(s) → Build Hap(s)** or run directly on a HarmonyOS NEXT phone, foldable, tablet, or 2-in-1 device.
5. Or build via CLI with Hvigor:
   ```bash
   cd platforms/harmonyos
   ohpm install --all
   hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
   ```
