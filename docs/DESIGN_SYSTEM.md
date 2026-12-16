# Velox Remote — RokBot Sand Design System & UU远程 Native UI Spec

> **Document Owner:** `spec-lead`  
> **Target Audience:** `macos-ui`, `ohos-arkui`, `win-ui`, `android-ui`, `qa-auditor`  
> **Visual Foundation:** **RokBot "Sand" Adaptive Light/Dark Design Language** (`Theme + Localize + SurfaceKit`) fused with **UU远程's clean, zero-ad remote workstation product hierarchy**  
> **Core Principle:** **Quiet, tactile, architectural native software — zero neon dashboard clichés, zero bilingual label mashups, zero home-screen protocol clutter.**

---

## 1. Visual Philosophy & Anti-Slop Mandate

Every Velox Remote client (macOS, HarmonyOS NEXT, Windows, Android) MUST feel like a calm, precision-crafted first-party native tool—never an artificial cyber-neon dashboard.

### Five Non-Negotiable Rules (Enforced by `qa-auditor`)
1. **System Adaptive Light & Dark by Default:** Default appearance follows the OS (`Follow System`), with a clean `System / Light / Dark` segmented switcher in Settings. Never lock the app to dark-only mode.
2. **Monochrome High-Contrast Authority (RokBot Sand):**
   * Primary CTAs (`远程连接` / `Connect`) are crisp **solid monochrome capsules**: `#141414` fill with `#FFFFFF` text in Light mode; `#F5F5F7` fill with `#141414` text in Dark mode.
   * Restrained `blueAccent` (`#1677FF`) is reserved strictly for active selections, focus highlights, links, and progress bars—never glowing neon borders or full-width neon gradient buttons.
   * Surfaces use calm neutral tones (`#FCFCFC` / `#FFFFFF` in Light; `#141414` / `#1E1E22` in Dark) separated by razor-thin `0.5–0.8pt` hairline borders (`#E5E5EA` / `#303038`) and borderless soft-filled inputs (`#F2F2F7` / `#2C2C32`).
3. **Pure Single-Language Localization (`Localize` / `VXL`):**
   * Follow the user's locale (`zh-Hans` or `en`, overrideable in Settings).
   * **NEVER** render mixed bilingual titles or labels (e.g., dot-joined Chinese + English headers, uppercase English eyebrows beside Chinese titles, or raw English buttons like `Copy` / `Host: Standby` inside a Chinese interface).
   * **NEVER** write preachy marketing or engineering subtitles beneath page headings.
4. **Zero Home-Screen Protocol Clutter (Anti-Badge-Salad):**
   * Never place raw port numbers, protocol acronyms, mDNS service identifiers, raw IPv4/IPv6 addresses, or stacked rainbow status chips on the main Remote Control card or empty states.
   * Each device row or host card may display **at most 1** restrained soft-tinted `StatusBadge` (e.g., `局域网` / `LAN`).
   * All technical network/port/IP/codec/driver/permission readouts live cleanly inside **`设置 -> 网络与权限诊断`** (`Settings -> Diagnostics`).
5. **Genuine Native Liquid Glass & Spring Physics:**
   * Floating streaming HUDs use authentic OS blur/materials tinted with Sand liquid-glass tokens (`#781E2028` dark / `#80FFFFFF` light + hairline `glassBorder`), animated by mathematically identical native spring physics across all 4 platforms.

---

## 2. RokBot Sand Adaptive Color Token System

Exact token values aligned across macOS (`NSColor` dynamic provider), HarmonyOS NEXT (`resources/base/element/color.json` & `resources/dark/element/color.json`), Windows WinUI 3 (`ThemeDictionaries`), and Android Jetpack Compose (`lightColorScheme` / `darkColorScheme`).

| Token Name | Light Mode (`base`) | Dark Mode (`dark`) | Semantic Role & Usage |
| :--- | :--- | :--- | :--- |
| `bgPrimary` | `#FCFCFC` | `#141414` | Root window / page background canvas |
| `bgSecondary` | `#F7F7F7` | `#1E1E1E` | Subtle secondary surfaces & section troughs |
| `bgSidebar` | `#FCFCFC` | `#141414` | Left navigation rail / bottom tab background |
| `bgElevated` | `#FFFFFF` | `#1E1E22` | Elevated surfaces, segment active thumb, popovers |
| `groupedBg` | `#F2F2F7` | `#000000` | Grouped list canvas (Settings / mobile grouped lists) |
| `groupedCard` | `#FFFFFF` | `#1C1C1E` | Grouped settings card fill |
| `cardBg` | `#FFFFFF` | `#1E1E22` | Standard `SandCard` surface (Host card, Connect card, Device card) |
| `cardBorder` | `#E5E5EA` | `#303038` | `0.5–0.8pt` structural hairline border (**zero glow**) |
| `divider` | `#E8E8ED` | `#28282E` | `0.5–0.8pt` internal horizontal/vertical separator |
| `inputBg` | `#F2F2F7` | `#2C2C32` | Borderless soft text fields, icon wells, segment control track |
| `textPrimary` | `#141414` | `#F5F5F7` | Primary headings, Device ID, PIN, active titles |
| `textSecondary` | `#6E6E73` | `#A1A1AA` | Field labels, host metadata, inactive tab icons/labels |
| `textTertiary` | `#8E8E93` | `#71717A` | Input placeholders, disabled states, subtle timestamps |
| `accent` | `#141414` | `#F5F5F7` | **Primary monochrome capsule CTA background** |
| `accentText` | `#FFFFFF` | `#141414` | **Text/icon inside Primary monochrome capsule CTA** |
| `accentSoft` | `#EFEFF4` | `#2C2C32` | Secondary capsule CTA fill, hover fill, subtle pill fill |
| `blueAccent` | `#1677FF` | `#1677FF` | Restrained active highlight, links, focused ring, progress bar |
| `blueTint` | `#141677FF` (`rgba(22,119,255,0.08)`) | `#241677FF` (`rgba(22,119,255,0.14)`) | Soft info badge fill, highlighted icon button fill |
| `success` | `#16A34A` | `#4ADE80` | Online pulse dot, LAN healthy status, verified checkmark |
| `successSoft` | `#E6F6EF` | `#142E21` | Soft fill behind `success` status badge |
| `warning` | `#D97706` | `#FBBF24` | Permission notice accent, moderate RTT/relay warning |
| `warningSoft` | `#FEF3C7` | `#2E220E` | Soft fill behind `warning` status badge |
| `noticeBg` | `#FFFBEB` | `#2A2212` | Understated single-line inline notice banner fill |
| `danger` | `#D93636` | `#FF6B6B` | Disconnect action, error state, Privacy Blank active dot |
| `dangerSoft` | `#FEE2E2` | `#311518` | Soft fill behind `danger` button/badge |
| `overlayScrim` | `#52000000` (`rgba(0,0,0,0.32)`) | `#8C000000` (`rgba(0,0,0,0.55)`) | Modal sheet scrim |
| `glassFloating` | `#80FFFFFF` (`rgba(255,255,255,0.50)`) | `#781E2028` (`rgba(30,32,40,0.47)`) | Liquid glass tint for Streaming Floating Pill & Drawer |
| `glassBorder` | `#16141414` (`rgba(20,20,20,0.09)`) | `#26FCFCFC` (`rgba(252,252,252,0.15)`) | `0.6–0.8pt` specular rim around liquid glass HUD |
| `glassShadow` | `#12000000` (`rgba(0,0,0,0.07)`) | `#33000000` (`rgba(0,0,0,0.20)`) | Soft ambient elevation shadow beneath floating glass |
| `glassChip` | `#4CFFFFFF` (`rgba(255,255,255,0.30)`) | `#421C202B` (`rgba(28,32,43,0.26)`) | Interactive chip surface inside liquid glass HUD |
| `glassChipBorder` | `#7AFFFFFF` (`rgba(255,255,255,0.48)`) | `#3DFFFFFF` (`rgba(255,255,255,0.24)`) | Subtle hairline on HUD glass chips |

> **HarmonyOS & Android `#AARRGGBB` Convention:** All 8-digit hex codes above (`#781E2028`, `#241677FF`, `#26FCFCFC`, `#80FFFFFF`) follow `#AARRGGBB` (Alpha first), matching HarmonyOS `color.json` and Android `Color(0xAARRGGBB)` directly. On CSS/SwiftUI/WinUI, convert the leading alpha byte to fractional opacity (e.g., `0x78 / 255 = 0.471`).

---

## 3. RokBot 3-Pillar Architecture (`Theme + Localize + SurfaceKit`)

Before authoring any screen view, each of the 4 UI specialists MUST implement these three clean foundation modules:

| Foundation Module | macOS (`VeloxRemoteApp/Core/`) | HarmonyOS (`commons/design_system/`) | Windows (`src/ui/`) | Android (`ui/` & `res/`) |
| :--- | :--- | :--- | :--- | :--- |
| **1. `Theme`** | `DesignTokens.swift` (`NSColor` dynamic light/dark provider + `VeloxMotion`) | `resources/{base,dark}/element/color.json` + `VeloxTokens.ets` + `VeloxMotion.ets` | `VeloxTheme.xaml` (`Light`/`Dark` `ThemeDictionaries`) + `MotionHelpers.h` | `ui/theme/VeloxTheme.kt` (`Light`/`Dark` `ColorScheme`) + `VeloxMotion.kt` |
| **2. `Localize`** | `VeloxLocalize.swift` (`VXL` pure single-language helper, follows `Locale` or Settings override) | `VeloxLocalize.ets` (`VXL` + `zh-Hans`/`en` resource lookup, mirrors `RokLocalize.ets`) | `VeloxLocalize.h/.cpp` (pure `zh-Hans` / `en` table following Windows locale or Settings) | `res/values/strings.xml` (pure English) + `res/values-zh-rCN/strings.xml` (pure Chinese) |
| **3. `SurfaceKit`** | `VeloxSurfaceKit.swift` | `VeloxSurfaceKit.ets` + `VeloxSegmentControl.ets` | `VeloxSurfaceStyles.xaml` + reusable UserControls | `ui/components/VeloxSurfaceKit.kt` |

### 3.1 Typography Scale & Mandatory `tabular-nums`

| Platform | UI Sans Font | Monospace / Tabular API |
| :--- | :--- | :--- |
| **macOS** | SF Pro (`.system`) | `.monospacedDigit()` (SF Mono for Device ID/PIN optional) |
| **HarmonyOS NEXT** | `HarmonyOS Sans` | `.fontFeature("'tnum' 1")` |
| **Windows** | `Segoe UI Variable` | `Typography.NumeralAlignment="Tabular"` (`Cascadia Mono` for IDs) |
| **Android** | System Sans / Roboto | `fontFeatureSettings = "tnum"` |

| Type Role | Size (pt/dp/vp) | Weight | Usage |
| :--- | :---: | :---: | :--- |
| `display.deviceId` | `28` | Bold (700) | Local 9-digit Device ID (`252 124 737`), `tabular-nums`, tracking `+0.04em` |
| `display.pin` | `22` | SemiBold (600) | Local 6-digit PIN (`724 946` or `••• •••`), `tabular-nums`, tracking `+0.06em` |
| `title.page` | `20–22` | Bold (700) | Single-line page heading (`远程控制` / `Remote Control`) |
| `title.section` | `15` | SemiBold (600) | Card section header (`允许控制本机`, `远程控制设备`), device hostname |
| `body.primary` | `14` | Medium (500) | Inputs, list rows, button labels |
| `body.secondary` | `12.5–13` | Regular (400) | Field labels (`本机设备码`, `验证码`), subtitles, device IDs in lists |
| `caption.badge` | `11–11.5` | SemiBold (600) | Soft `StatusBadge` labels (max 1 per item) |
| `mono.telemetry` | `12` | Medium (500) | Streaming HUD telemetry strip (`tabular-nums`) |

### 3.2 Canonical Single-Language Copy Table (`Localize` / `VXL`)

Every UI string MUST come exclusively from the active locale column—**zero mixing across columns**:

| String Key | Pure Simplified Chinese (`zh-Hans`) | Pure English (`en`) |
| :--- | :--- | :--- |
| `nav.remote` | `远程控制` | `Remote` |
| `nav.devices` | `设备列表` | `Devices` |
| `nav.files` | `文件传输` | `Files` |
| `nav.settings` | `设置` | `Settings` |
| `host.ready` | `被控已就绪` | `Ready for control` |
| `host.paused` | `被控已暂停` | `Host paused` |
| `remote.section.host` | `允许控制本机` | `Allow Remote Control` |
| `remote.deviceId` | `本机设备码` | `Device ID` |
| `remote.verifyPin` | `验证码` | `Verification Code` |
| `remote.copyDone` | `已复制设备码` | `Device ID copied` |
| `remote.pinUpdated` | `已刷新验证码` | `Code refreshed` |
| `remote.permissionMissing` | `需要屏幕录制或辅助功能权限以允许远控` | `Screen Recording or Accessibility permission required` |
| `remote.permissionAction` | `前往授权` | `Grant` |
| `remote.section.connect` | `远程控制设备` | `Connect to a Device` |
| `remote.targetPlaceholder` | `输入伙伴设备码` | `Enter partner device ID` |
| `remote.pinPlaceholder` | `验证码` | `Code` |
| `remote.connectBtn` | `远程连接` | `Connect` |
| `remote.connecting` | `正在连接…` | `Connecting…` |
| `remote.localPreview` | `本机画面测试` | `Local Preview` |
| `devices.section.nearby` | `附近与常用设备` | `Nearby & Saved Devices` |
| `devices.filter.all` | `全部` | `All` |
| `devices.filter.lan` | `局域网` | `Local` |
| `devices.filter.trusted` | `已信任` | `Trusted` |
| `devices.empty.title` | `暂未发现可用设备` | `No devices found` |
| `devices.empty.subtitle` | `确保目标设备已开启远控并处于同一网络` | `Make sure the target device is ready on your network` |
| `devices.badge.lan` | `局域网` | `LAN` |
| `devices.badge.ipv6` | `直连` | `Direct` |
| `devices.badge.p2p` | `点对点` | `P2P` |
| `devices.badge.relay` | `中继` | `Relay` |
| `devices.badge.trusted` | `已信任` | `Trusted` |
| `hud.preset.native` | `自适应` | `Auto` |
| `hud.preset.4k120` | `4K 120` | `4K 120` |
| `hud.preset.2k170` | `2K 170` | `2K 170` |
| `hud.preset.1080p` | `1080P` | `1080P` |
| `hud.trueColor` | `真彩 4:4:4` | `4:4:4 Color` |
| `hud.hdr` | `HDR` | `HDR` |
| `hud.virtualDisplay` | `虚拟屏` | `Virtual Screen` |
| `hud.privacyBlank` | `隐私黑屏` | `Privacy Screen` |
| `hud.monitors` | `显示器` | `Displays` |
| `hud.hostAudio` | `声音` | `Audio` |
| `hud.micPassthrough` | `麦克风` | `Microphone` |
| `hud.mode.trackpad` | `触控板` | `Trackpad` |
| `hud.mode.direct` | `直触` | `Direct` |
| `hud.mode.gamepad` | `手柄` | `Gamepad` |
| `hud.clipboard` | `同步剪贴板` | `Clipboard` |
| `hud.sendFile` | `发送文件` | `Send File` |
| `hud.keyframe` | `刷新画面` | `Refresh` |
| `hud.disconnect` | `断开连接` | `Disconnect` |
| `files.dropTitle` | `拖入文件或点击选择发送` | `Drop files here or click to send` |
| `files.receiveDir` | `接收目录` | `Save Location` |
| `files.verified` | `已校验` | `Verified` |
| `settings.appearance` | `外观` | `Appearance` |
| `settings.language` | `语言` | `Language` |
| `settings.theme.system` | `跟随系统` | `System` |
| `settings.theme.light` | `浅色` | `Light` |
| `settings.theme.dark` | `深色` | `Dark` |
| `settings.diagnostics` | `网络与权限诊断` | `Network & Diagnostics` |

### 3.3 `SurfaceKit` — 6 Reusable Foundation Primitives (RokBot Standard)

1. **`CircleIconButton`** *(mirrors `RokCircleIconButton`)*:
   * Size: `36pt` (desktop) / `38vp/dp` (mobile), circular (`radius = size / 2`), icon `16–17pt` medium weight.
   * Standard fill: `cardBg` (or `inputBg` inside cards) + `0.8pt` `cardBorder` hairline; highlighted: `blueTint` fill + `blueAccent` icon & `1.0pt` border; glass variant (for Streaming HUD): `glassFloating` fill + native backdrop blur + `0.6pt` `glassBorder` + `glassShadow`.
   * Tactile press scale: `0.96` (`VeloxMotion.snappy`), optional inline spinner (`loading`) or `8pt` live status dot.
   * **Mandatory usage:** Copy Device ID, Show/Hide PIN, Refresh PIN, Edit PIN, More (`⋯`), HUD quick actions, Back button.
2. **`PrimaryCapsuleButton` & `SecondaryCapsuleButton`** *(mirrors `RBThemeStyleButton`)*:
   * Full capsule (`cornerRadius = 9999`), height `40–42pt`, horizontal padding `20pt`, `14–15pt` SemiBold.
   * **Primary:** `accent` fill (`#141414` Light / `#F5F5F7` Dark), `accentText` foreground (`#FFFFFF` Light / `#141414` Dark).
   * **Secondary:** `accentSoft` fill (`#EFEFF4` Light / `#2C2C32` Dark), `textPrimary` foreground, zero heavy outline.
   * **Danger (Disconnect only):** `dangerSoft` fill with `danger` foreground (or solid `danger` with `#FFFFFF` text on final confirm).
3. **`SegmentControl`** *(mirrors `RokSegmentControl` & `RBSegmentControl`)*:
   * Track height `36–38pt`, `11–13pt` continuous corner radius, `3pt` inner padding, `inputBg` fill (or `glassFloating` in HUD).
   * Active thumb: `bgElevated`, `8.5–10pt` continuous corner radius, `0.5pt` `cardBorder`, subtle shadow (`opacity 0.08, radius 3, y 1`). Animates smoothly with `VeloxMotion.snappy`.
4. **`SandCard`** *(mirrors `RBThemeCard`)*:
   * `16pt` continuous corner radius (`kCACornerCurveContinuous` / `.continuous`), `cardBg` fill, `0.8pt` `cardBorder` hairline, `20pt` internal padding (`16pt` on mobile), **zero neon glow or heavy drop shadow**.
5. **`StatusBadge`** *(mirrors `RokStatusBadge`)*:
   * Capsule (`radius = 99`), padding `8pt × 3pt`, `11pt` SemiBold, 6 semantic tones (`neutral`, `accent`, `info`, `success`, `warning`, `danger`) mapping strictly to their Sand foreground + soft fill pairs (`success`/`successSoft`, `blueAccent`/`blueTint`, etc.). **Limit: max 1 badge per card/row.**
6. **`EmptyStateCard`** *(mirrors `RokEmptyStateCard`)*:
   * Centered column inside a `SandCard`: `48pt` circular `inputBg` icon well (`22pt` `textSecondary` icon), `15pt` Bold `textPrimary` title, `13pt` `textSecondary` subtitle, optional `SecondaryCapsuleButton`.

---

## 4. Clean UU远程 Product Hierarchy & Screen Specifications

### 4.1 Adaptive Navigation Shell

```text
DESKTOP (>= 900pt: macOS, Windows, Landscape Tablet)       COMPACT MOBILE (< 600dp/vp: HarmonyOS / Android Phone)
+----------------+--------------------------------------+  +-------------------------------------+
|  Velox         |  远程控制                             |  | 远程控制                ● 被控已就绪  |
|                |                                      |  +-------------------------------------+
|  ● 远程控制     |  [ 允许控制本机          [切换开关] ] |  | [ 远程控制设备                     ] |
|  ○ 设备列表     |  [ 本机设备码        验证码         ] |  | [ 输入伙伴设备码 ] [ 验证码 ]        |
|  ○ 文件传输     |  [ 252 124 737 (📋) 724 946 (👁↻✎) ] |  | [         远程连接 (单色胶囊)       ] |
|  ○ 设置         |                                      |  |                                     |
|                |  [ 远程控制设备                     ] |  | [ 允许控制本机            [开关]    ] |
|                |  [ 输入伙伴设备码  | 验证码 | 远程连接] |  | [ 252 124 737 (📋) · 724 946 (👁↻) ] |
| -------------- |                                      |  |                                     |
| ● 被控已就绪    |  附近设备                            |  | 附近设备                            |
|                |  [ MacStudio · 局域网         [连接] ] |  | [ Gaming-PC · 局域网         [连接] ] |
+----------------+--------------------------------------+  +-------------------------------------+
                                                           |  远程   │  设备   │  文件   │  设置   |
                                                           +-------------------------------------+
```

* **Desktop Sidebar (`200–216pt` width):** `bgSidebar` (`#FCFCFC` / `#141414`), `0.8pt` right hairline `divider`. Four clean single-line navigation items (`远程控制`, `设备列表`, `文件传输`, `设置`); active item uses `accentSoft` pill background (`10pt` radius) and `textPrimary` SemiBold label. Bottom footer contains **only** a minimal `8pt` status dot (`success` or `textTertiary`) + single-line label (`被控已就绪` / `被控已暂停`)—no crowded port/ID widget!
* **Compact Mobile (`< 600dp/vp`):** Clean 4-tab Bottom Bar (`远程`, `设备`, `文件`, `设置`).
* **Medium Foldable/Tablet (`600–899dp/vp`):** Compact `72pt` Navigation Rail.

### 4.2 Screen 1: 远程控制 (Remote Control)
* **Page Header:** Clean single-line `22pt` Bold title (`远程控制`). **No subtitle.**
* **Section 1 — `允许控制本机` (`SandCard`):**
  * Top row: Native OS icon (`20pt`) + Local Device Name (`15pt` SemiBold) + native Toggle Switch (`vx_engine_start_host` / `vx_engine_stop_host`).
  * Horizontal `0.8pt` `divider`.
  * Clean 2-column content row (generous `24pt` gap):
    * **Left (`本机设备码`):** Small `12.5pt` `textSecondary` label above `28pt` Bold `tabular-nums` grouped 9-digit ID (`252 124 737`) paired with one `36pt` `CircleIconButton` (Copy icon -> morphs to `success` checkmark on copy + subtle snackbar/toast).
    * **Right (`验证码`):** Small `12.5pt` `textSecondary` label above `22pt` SemiBold `tabular-nums` 6-digit PIN (`724 946` or `••• •••`) paired with compact `36pt` `CircleIconButton` group: Show/Hide (eye), Refresh (`vx_engine_refresh_verify_pin` with spring spin), Edit (`vx_engine_set_verify_pin` inline popover).
  * **Conditional Permission Notice (ONLY shown when required OS permission is missing):** A single calm `noticeBg` (`#FFFBEB` / `#2A2212`) rounded `12pt` strip at the bottom of the card with a `warning` icon, single-line message (`需要屏幕录制或辅助功能权限以允许远控`), and a crisp `前往授权` text/pill button. Hidden completely once granted.
* **Section 2 — `远程控制设备` (`SandCard`):**
  * Section header: `远程控制设备` (`15pt` SemiBold) + quiet right-aligned ghost/secondary action `本机画面测试` (`vx_engine_start_loopback`) for one-click local pipeline verification.
  * Clean input row (stacked vertically on Compact mobile):
    * Target ID input: borderless `inputBg`, `12pt` radius, `44pt` height, `tabular-nums`, auto-formats 9 digits as `XXX XXX XXX` (also accepts `host:port`), placeholder `输入伙伴设备码`. Focus state applies subtle `1.5pt` `blueAccent` ring.
    * Verification Code input: borderless `inputBg`, `12pt` radius, `44pt` height, `130pt` width on desktop, placeholder `验证码`.
    * Primary CTA: `PrimaryCapsuleButton` (`远程连接`, monochrome `#141414`/`#F5F5F7` fill, morphs to spinner + `正在连接…` while `VX_STATE_CONNECTING`).
* **Nearby Quick List (below Connect card):** Up to 3 online peers from `vx_engine_poll_devices_json()` in ultra-clean single-line rows (OS icon, Hostname, formatted 9-digit ID, 1 soft `StatusBadge`, `SecondaryCapsuleButton` `连接`), or clean `EmptyStateCard` if none.

### 4.3 Screen 2: 设备列表 (Devices)
* Clean header (`设备列表`) + `SegmentControl` (`全部` / `局域网` / `已信任`).
* Responsive `SandCard` grid (`1` col mobile, `2` cols desktop, `minWidth: 280pt`):
  * Top row: `36pt` `inputBg` rounded-square OS icon + Hostname (`15pt` SemiBold) + online dot (`8pt` `success` or `textTertiary`) + **at most 1** soft `StatusBadge` (`局域网` / `直连` / `点对点` / `中继` or `已信任`).
  * Middle row: Formatted 9-digit ID (`13pt` `textSecondary`, `tabular-nums`) + subtle plain text capability hint (`4K · 120Hz` in `12pt` `textTertiary`—NOT colorful badge clutter!).
  * Bottom row: `PrimaryCapsuleButton` (compact `34pt` height, `连接`) + two `34pt` `CircleIconButton`s (File Transfer shortcut, `⋯` overflow menu with Trust/Untrust `vx_engine_trust_device`, Copy ID, Remove).

### 4.4 Screen 3: 远程画面与悬浮控制栏 (Streaming Canvas + Liquid Glass Floating HUD)
* **Video Surface:** Full-bleed `#000000` native zero-copy canvas + independent hardware cursor layer.
* **Collapsed Floating Pill / Ball (Liquid Glass):**
  * `glassFloating` + native backdrop blur + `0.6pt` `glassBorder` + `glassShadow`, full capsule (`36pt` height desktop / `44vp/dp` orb or compact pill mobile).
  * Shows subtle `7pt` `success` dot + `120 FPS · 4ms` (`mono.telemetry`, `tabular-nums`).
  * Fades gently to `0.55` opacity after 3s idle; dragging follows pointer (`VeloxMotion.interactiveDrag`) and snaps magnetically to nearest safe edge (`VeloxMotion.dockSnap`).
* **Expanded Flat 1st-Level Liquid Glass Drawer (`344pt` desktop / `min(92vw, 356dp)` mobile, `18pt` radius, `glassFloating` + `0.8pt` `glassBorder`):**
  1. **Header Row:** Remote Hostname + 1 soft route `StatusBadge` + `CircleIconButton(glass: true)` row (PiP, Fullscreen, Close/Collapse).
  2. **Compact Telemetry Strip:** Clean `glassChip` bar (`10pt` radius) displaying live `VxTelemetrySnapshot` in `mono.telemetry` (`tabular-nums`): `FPS`, `编 Enc ms`, `解 Dec ms`, `延迟 RTT ms`, `Mbps`, `FEC` + pin button to keep mini telemetry badge visible when collapsed.
  3. **Display Presets (`SegmentControl(glass: true)`):** `自适应` | `4K 120` | `2K 170` | `1080P` (`vx_client_configure_display`).
  4. **Quick Toggle Grid (clean 2×2 `glassChip` toggles; active state uses `blueTint` + `blueAccent` or monochrome `accent`):** `真彩 4:4:4`, `HDR`, `虚拟屏`, `隐私黑屏` (uses `dangerSoft`/`danger` when active).
  5. **Multi-Monitor Row** (shown when `monitor_count > 1` or `virtual_display_on`): Horizontal `SegmentControl` (`屏幕 1`, `屏幕 2`, …).
  6. **Audio & Mobile Input Row:** `CircleIconButton` / compact chips for `声音` (mute) & `麦克风` (`is_mic = true`); on mobile/touch, `SegmentControl` for `触控板` (`VX_TOUCH_MODE_TRACKPAD`), `直触` (`VX_TOUCH_MODE_DIRECT`), `手柄` (shows ergonomic translucent dual-stick + ABXY + D-pad + LT/RT overlay feeding `vx_client_send_gamepad`) + keyboard button.
  7. **Utilities & Combo Hotkeys:** `同步剪贴板` (`vx_sync_push_clipboard_text`), `发送文件` (`vx_sync_send_file`), `刷新画面` (`vx_client_request_keyframe`); compact 1-tap `glassChip` row (`Ctrl+Alt+Del`, `Win+D`, `Alt+Tab`, `Cmd+Space`, `Esc` -> `vx_client_send_combo_keys`).
  8. **Footer Action:** Full-width `dangerSoft` / `danger` capsule button (`断开连接` -> `vx_engine_disconnect`).

### 4.5 Screen 4: 文件传输 (File Transfer)
* Clean `SandCard` dropzone (`112pt` height, dashed `cardBorder`, `48pt` circular icon well, `拖入文件或点击选择发送` -> `vx_sync_send_file`).
* Compact Receive Directory row inside `SandCard` (`接收目录` + path + `更改` button -> `vx_sync_set_receive_dir`).
* Active & completed transfer rows inside `SandCard`: Filename, direction icon, thin `4pt` `blueAccent` progress bar (`file_transfer_progress`), `tabular-nums` throughput (`file_transfer_mbps`), and 1 soft `success` `StatusBadge` (`已校验`).

### 4.6 Screen 5: 设置 (Settings)
Centered grouped `SandCard` list (`maxWidth: 720pt` on desktop, `groupedBg` / `bgPrimary`):
1. **外观与语言 (`Appearance & Language`):** `SegmentControl` for Appearance (`跟随系统` / `浅色` / `深色`), `SegmentControl` for Language (`跟随系统` / `简体中文` / `English`), Pin Mini Telemetry toggle.
2. **本机与安全 (`Host & Security`):** Device Name, Custom 6-digit PIN (`vx_engine_set_verify_pin`), Auto-hide PIN toggle, Trusted Devices list (`vx_engine_trust_device(..., false)`).
3. **画质与编码 (`Video & Quality`):** Preferred Codec (`自动` / `HEVC` / `AV1` / `H.264`), Default Resolution/Hz Preset, Max Bitrate slider (`10–500 Mbps`), Default 4:4:4 / HDR toggles.
4. **触控与输入 (`Touch & Input`):** Wired to `vx_client_set_touch_config` (Sensitivity, Scroll Speed, Inertia Decay, Natural Scroll, Tap-to-Click).
5. **网络与权限诊断 (`Network & Diagnostics`) — Dedicated Technical Home:**
   * Host listen port (`47989`), Relay server address (`vx_engine_set_relay_server`), LAN IPv4 / IPv6 addresses, LAN discovery toggle.
   * Platform permission & driver rows with clean `StatusBadge` (`已授权`/`未授权` or `已安装`/`未安装`) and action buttons:
     * **macOS:** Screen Recording, Accessibility (`AXIsProcessTrusted`), VideoToolbox HEVC/AV1 hardware status.
     * **HarmonyOS NEXT:** AVCodec Low-Latency & HDR Vivid, OHAudio Fast-Track, Background Running.
     * **Windows:** Session 0 Service (`VeloxRemoteSvc`), GPU Encoder (NVENC / D3D11VA), `ViGEmBus`, Virtual Display Driver.
     * **Android:** `AMediaCodec` Low-Latency decoder, Display max Hz, `AAudio` fast-path, Picture-in-Picture.

---

## 5. Exact Native Physics Animation & Liquid Glass Mapping Table

All four platforms simulate the identical damped harmonic oscillator ($m = 1$, $k = (2\pi/R)^2$, $c = 4\pi\zeta / R$), paired with RokBot's restrained tactile click feedback (`scale = 0.96` light / `0.94` firm):

| Motion Preset | Canonical $(R, \zeta)$ & Derived $k$ | UI Interactions | macOS (SwiftUI) | HarmonyOS NEXT (ArkUI) | Windows (WinUI 3 / Composition) | Android (Jetpack Compose) |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`VeloxMotion.snappy`** | $R = 0.28\text{ s}$<br>$\zeta = 0.82$<br>$k = 503.5$ | `CircleIconButton` press, Copy checkmark morph, PIN spin, `SegmentControl` thumb | `.spring(response: 0.28, dampingFraction: 0.82)` | `curves.springMotion(0.28, 0.82)` + `ClickEffectLevel.LIGHT (scale: 0.96)` | `Period = 280ms`, `DampingRatio = 0.82f` (`SpringScalarNaturalMotionAnimation`) | `spring(dampingRatio = 0.82f, stiffness = 503.5f)` |
| **`VeloxMotion.drawer`** | $R = 0.38\text{ s}$<br>$\zeta = 0.84$<br>$k = 273.4$ | Liquid Glass Floating Pill <-> 1st-Level Drawer morph, Sheet enter/exit | `.spring(response: 0.38, dampingFraction: 0.84)` + `.matchedGeometryEffect(id: "hud", in: ns)` | `curves.springMotion(0.38, 0.84)` + `.geometryTransition("hud")` | `Period = 380ms`, `DampingRatio = 0.84f` (`SpringVector3NaturalMotionAnimation`) | `spring(dampingRatio = 0.84f, stiffness = 273.4f)` + `animateDpAsState` / `SharedTransitionLayout` |
| **`VeloxMotion.dockSnap`** | $R = 0.42\text{ s}$<br>$\zeta = 0.76$<br>$k = 223.8$ | Magnetic edge snap on Floating Pill/Ball release | `.spring(response: 0.42, dampingFraction: 0.76)` | `curves.springMotion(0.42, 0.76)` (auto-inherits drag velocity) | `Period = 420ms`, `DampingRatio = 0.76f` (`InitialVelocity` preserved) | `spring(dampingRatio = 0.76f, stiffness = 223.8f)` (`Animatable.animateTo`) |
| **`VeloxMotion.interactiveDrag`** | $R = 0.15\text{ s}$<br>$\zeta = 0.86$<br>$k = 1754.6$ | Live finger/pointer drag tracking before release | `.interactiveSpring(response: 0.15, dampingFraction: 0.86)` | `curves.responsiveSpringMotion(0.15, 0.86, 0.25)` | `Period = 150ms`, `DampingRatio = 0.86f` | `spring(dampingRatio = 0.86f, stiffness = 1754.6f)` |
| **`VeloxMotion.telemetryTick`** | $R = 0.22\text{ s}$<br>$\zeta = 1.00$<br>$k = 815.7$ | Live FPS / RTT / Mbps counter updates, file transfer progress bar | `.spring(response: 0.22, dampingFraction: 1.0)` + `.contentTransition(.numericText())` | `curves.springMotion(0.22, 1.0)` + `.fontFeature("'tnum' 1")` | `Period = 220ms`, `DampingRatio = 1.0f` (`ScalarNaturalMotionAnimation`) | `spring(dampingRatio = 1.0f, stiffness = 815.7f)` + `AnimatedContent` |

### Platform Material Parity Reference

| Surface | macOS (SwiftUI / AppKit) | HarmonyOS NEXT (ArkUI) | Windows (WinUI 3) | Android (Compose M3) |
| :--- | :--- | :--- | :--- | :--- |
| **Window Canvas** | Adaptive `NSColor` (`#FCFCFC` / `#141414`), system appearance by default | `$r('app.color.vx_bg_primary')` (`base` / `dark` `color.json`) | `MicaBackdrop` over `ThemeDictionaries` (`#FCFCFC` / `#141414`) | `MaterialTheme.colorScheme.background` (`isSystemInDarkTheme()`) |
| **Sand Card** | `cardBg` + `0.8pt` `cardBorder`, `RoundedRectangle(cornerRadius: 16, style: .continuous)` | `cardBg` + `0.8vp` `cardBorder`, `.borderRadius(16)` | `CardBackgroundFill` (`#FFFFFF`/`#1E1E22`) + `1px` `cardBorder`, `CornerRadius="16"` | `Surface(color = cardBg, shape = RoundedCornerShape(16.dp), border = BorderStroke(0.8.dp, cardBorder))` |
| **Streaming HUD Liquid Glass** | `.ultraThinMaterial` + `glassFloating` tint + `0.6pt` `glassBorder` + soft `glassShadow` | `.backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN)` + `glassFloating` + `0.6vp` `glassBorder` | `DesktopAcrylicBackdrop` / `AcrylicBrush` tinted with `glassFloating` + `1px` `glassBorder` | `Surface(color = glassFloating)` + `0.8.dp` `glassBorder` + `shadowElevation = 12.dp` + `PictureInPictureParams.setSeamlessResizeEnabled(true)` |

---

## 6. Unified Brand Icon & 1:1 Cross-Platform Vector Geometry

All 4 platforms MUST share the **exact same geometric brand mark** authored in [`assets/logo/`](../assets/logo/) — a sculptural two-plane rounded **"V"** with a fused continuous apex (symbolizing two seamlessly linked screens converging with zero latency), crowned at its upper-right terminus by a single **P2P Live Node** circle (`#1677FF`).

### 6.1 Master SVG Assets (`assets/logo/`)

| File | Viewport | Purpose |
| :--- | :---: | :--- |
| [`assets/logo/velox-logo.svg`](../assets/logo/velox-logo.svg) | `1024 × 1024` | Master App Icon with Sand carbon-slate squircle tile + double rim polish (source for macOS `AppIcon.icns`, Windows `velox.ico`, HarmonyOS `startIcon.svg`). |
| [`assets/logo/velox-mark.svg`](../assets/logo/velox-mark.svg) | `1024 × 1024` | Transparent glyph-only mark (source for HarmonyOS `foreground.svg`, in-app `VeloxLogoMark`, splash screens). |
| [`assets/logo/velox-menubar.svg`](../assets/logo/velox-menubar.svg) | `24 × 24` | Monochrome `currentColor` template mark optically scaled for 18–24pt macOS `MenuBarExtra` & Windows system tray. |

### 6.2 Master App Icon Tile & Color Stops (`1024 × 1024`)

* **Squircle Tile:** `<rect width="1024" height="1024" rx="236" fill="url(#velox-tile)"/>`
  * Vertical linear gradient `velox-tile` (`x1="512" y1="0" x2="512" y2="1024"`): `0%` `#22242A` -> `100%` `#141416`
* **Double Rim Polish:**
  * Inner highlight rim: `<rect x="12" y="12" width="1000" height="1000" rx="224" fill="none" stroke="#FFFFFF" stroke-opacity="0.12" stroke-width="6"/>`
  * Outer crisp hairline: `<rect x="2" y="2" width="1020" height="1020" rx="234" fill="none" stroke="#000000" stroke-opacity="0.35" stroke-width="4"/>`
* **Adaptive Mark Palette:**

| Primitive (Draw Order) | App Icon / Dark Surface | Light In-App Surface (`#FCFCFC`/`#FFFFFF`) | MenuBar / Monochrome Template |
| :--- | :--- | :--- | :--- |
| **1. Right Companion Wing (Bottom Layer)** | `#A1A1AA` | `#8E8E93` | `currentColor` (`opacity: 0.55`) |
| **2. Left Primary Wing (Top Layer)** | `#F5F5F7` | `#141414` | `currentColor` (`opacity: 1.00`) |
| **3. P2P Live Node (Upper-Right Crown)** | `#1677FF` | `#1677FF` | `currentColor` (`opacity: 1.00`) |

### 6.3 Exact Pre-Baked Vector Coordinates (Zero `transform` Attributes)

All coordinates are pre-baked with tangent-continuous outward semicircular caps so SwiftUI `Path`, ArkUI SVG/Canvas, WinUI XAML `Path`, and Android `VectorDrawable` render 1:1 identically:

#### A. Master `1024 × 1024` Coordinates (`velox-logo.svg`, `velox-mark.svg`, macOS/Windows/HarmonyOS)
* **Key Centers (`r = 64`):** Top-left `(288, 316)`, Fused Apex `(512, 732)`, Right Wing End `(657.30, 462.16)`, Live Node `(736, 316)` (`gap = 38px`).
* **Right Companion Wing (`#A1A1AA`):**
  ```text
  M 568.35 762.34 L 713.65 492.50 A 64.00 64.00 0 0 0 600.95 431.82 L 455.65 701.66 A 64.00 64.00 0 0 0 568.35 762.34 Z
  ```
* **Left Primary Wing (`#F5F5F7`):**
  ```text
  M 231.65 346.34 L 455.65 762.34 A 64.00 64.00 0 0 0 568.35 701.66 L 344.35 285.66 A 64.00 64.00 0 0 0 231.65 346.34 Z
  ```
* **P2P Live Node (`#1677FF`):**
  * `<circle cx="736" cy="316" r="64" fill="#1677FF"/>`
  * Equivalent `<path>` (for path-only APIs):
    ```text
    M 672.00 316.00 A 64.00 64.00 0 1 0 800.00 316.00 A 64.00 64.00 0 1 0 672.00 316.00 Z
    ```

#### B. Android `108 × 108` Adaptive Icon Safe-Zone Coordinates (`ic_launcher_foreground.xml` & `<monochrome>`)
Optically centered at `(54, 54)` with max outer radius `30.80dp <= 33dp` (strictly inside Android's `66dp` circular safe zone; zero clipping on circle, squircle, rounded-square, or teardrop masks):
* **Right Companion Wing (`#A1A1AA`, or `#000000` alpha `0.55` in `<monochrome>`):**
  ```text
  M 58.69 73.86 L 70.80 51.38 A 5.33 5.33 0 0 0 61.41 46.32 L 49.31 68.80 A 5.33 5.33 0 0 0 58.69 73.86 Z
  ```
* **Left Primary Wing (`#F5F5F7`, or `#000000` in `<monochrome>`):**
  ```text
  M 30.64 39.20 L 49.31 73.86 A 5.33 5.33 0 0 0 58.69 68.80 L 40.03 34.14 A 5.33 5.33 0 0 0 30.64 39.20 Z
  ```
* **P2P Live Node (`#1677FF`, or `#000000` in `<monochrome>`):**
  ```text
  M 67.33 36.67 A 5.33 5.33 0 1 0 77.99 36.67 A 5.33 5.33 0 1 0 67.33 36.67 Z
  ```
* **Adaptive Background (`ic_launcher_background.xml`, `108 × 108`):** Full-bleed vertical gradient `#22242A` (`y=0`) -> `#141416` (`y=108`) across `M 0,0 H 108 V 108 H 0 Z`.

#### C. MenuBar / System Tray `24 × 24` Template Coordinates (`velox-menubar.svg`)
Optically centered at `(12, 12)` spanning `18.5 × 17.76` (`~2.75px` optical margin, `r = 2.06`):
* **Right Companion Wing (`fill="currentColor" fill-opacity="0.55"`):**
  ```text
  M 13.81 19.66 L 18.48 10.99 A 2.06 2.06 0 0 0 14.86 9.04 L 10.19 17.71 A 2.06 2.06 0 0 0 13.81 19.66 Z
  ```
* **Left Primary Wing (`fill="currentColor"`):**
  ```text
  M 3.00 6.29 L 10.19 19.66 A 2.06 2.06 0 0 0 13.81 17.71 L 6.62 4.34 A 2.06 2.06 0 0 0 3.00 6.29 Z
  ```
* **P2P Live Node (`fill="currentColor"`):** `<circle cx="19.19" cy="5.32" r="2.06" fill="currentColor"/>`

### 6.4 Per-Platform Brand Icon Integration Checklist
* **macOS (`macos-ui`):** Rasterize `assets/logo/velox-logo.svg` via AppKit `NSImage` -> `AppIcon.iconset` (`16..1024px`) -> `/usr/bin/iconutil -c icns` into `Resources/AppIcon.icns`, set `CFBundleIconFile = AppIcon`, and build `VeloxLogoMark.swift` + `MenuBarExtra` template icon from the exact coordinates above.
* **HarmonyOS NEXT (`ohos-arkui`):** Sync `AppScope/resources/base/media/{background.svg,foreground.svg}`, `products/default/src/main/resources/base/media/startIcon.svg`, `commons/design_system/.../velox_logo.svg`, and `VeloxLogoMark.ets`.
* **Windows (`win-ui`):** Build multi-frame `platforms/windows/assets/velox.ico` (`16, 32, 48, 64, 128, 256` PNG frames) from `assets/logo/velox-logo.svg`, wire into `VeloxRemote.rc` / `VeloxRemoteUI.vcxproj` / `VeloxRemote.iss` (`SetupIconFile` & `UninstallDisplayIcon`), and render the exact XAML `Path` in `MainWindow.xaml`.
* **Android (`android-ui`):** Sync `ic_launcher_background.xml`, `ic_launcher_foreground.xml`, `<monochrome>` layer in `mipmap-anydpi-v26/ic_launcher*.xml`, `ic_velox_logo.xml`, and Compose `VeloxLogoMark` using Section 6.3.B coordinates.

---

## 7. Extended Feature UX Specification (Strictly RokBot Sand — Zero AI Slop)

All Phase B UI extensions MUST reuse the exact RokBot Sand palette (§2), `SurfaceKit` primitives (§3.3), and pure single-language localization rules (§1). Adding capability MUST NEVER increase visual density or introduce neon effects, rainbow badge stacks, or protocol jargon on user-facing surfaces.

### 7.1 Bidirectional Remote File Manager (`文件传输` Tab Upgrade)

Replaces the simple upload dropzone with a calm, native two-way file browser while keeping drag-and-drop seamless:

* **Adaptive Pane Layout:**
  * **Desktop (`>= 900pt`, macOS & Windows):** Side-by-side dual-pane `SandCard` layout (**`本机文件`** | **`远程文件`**) separated by a `16pt` gutter; supports dragging files/folders between panes or directly from Finder/Explorer.
  * **Mobile / Compact (`< 900dp/vp`, HarmonyOS & Android):** Single full-width `SandCard` switched by a top `VeloxSegmentControl` (**`本机`** | **`远程`**).
* **Pane Anatomy (Zero Clutter):**
  1. **Breadcrumb Bar:** Soft `inputBg` strip (`36pt` height, `10pt` radius) with clickable horizontally scrollable path segments, left `32pt` `CircleIconButton` (Parent directory `↑` / Roots), and right `32pt` `CircleIconButton` (Refresh -> `vx_fs_request_list_dir`).
  2. **Hairline File & Folder List:** Clean rows (`44pt` height, `0.8pt` `divider`, zero alternating zebra stripes):
     * Leading `20pt` native glyph (`blueAccent` for folders, `textSecondary` for files).
     * Primary single-line name (`14pt` Medium `textPrimary`, middle-ellipsis for long filenames).
     * Quiet trailing metadata (`size · date` in `12pt` `textTertiary`, `tabular-nums`).
     * Single right-aligned `32–34pt` `CircleIconButton`:
       * **Local Pane:** Upload (`↑`) -> `vx_sync_push_path` (supports single files & recursive folders).
       * **Remote Pane:** Download (`↓`) -> `vx_sync_pull_path` (supports single files & recursive folders into configured receive directory).
     * Clicking/tapping any folder row navigates in smoothly; when not connected, the Remote pane renders a clean `EmptyStateCard` (`连接设备后可浏览远程文件` / `Connect to a device to browse remote files`).
* **Compact Transfer Queue Drawer (`vx_sync_poll_transfers_json`):**
  * Anchored subtly at the bottom of the File Transfer page (`SandCard`, collapsed height `48pt` showing active count + aggregate `tabular-nums` throughput; expands via `VeloxMotion.drawer` to max `220pt`).
  * Each task row displays direction glyph (`↑`/`↓`), file/folder name, thin `3pt` `blueAccent` progress bar, `tabular-nums` speed, and compact `30pt` `CircleIconButton` controls: **Pause / Resume** (`vx_sync_control_transfer`) and **Cancel** (`×`). Completed rows display a single soft `success` `StatusBadge` (`已校验`).

### 7.2 Mobile Custom Virtual Keymap Editor (`自定义按键编辑` — HarmonyOS & Android)

Gives HarmonyOS NEXT and Android players full custom key/macro control with calm liquid-glass geometry instead of garish neon game overlays:

* **Floating Preset Switcher (Play & Edit Entry):**
  * Top-center compact liquid-glass pill (`glassFloating` + `0.6pt` `glassBorder`): `VeloxSegmentControl(glass: true)` switching active core profiles (`vx_keymap_list_profiles_json` / `vx_keymap_set_active`): **`手柄`** (`xbox_standard`) | **`FPS 键鼠`** (`fps_shooter`) | **`MOBA`** (`moba_arpg`) | **`办公快捷`** (`desktop_office`), flanked by a `34pt` `CircleIconButton(glass: true)` (`+` / Edit) to create or edit profiles.
* **Edit-Mode Translucent Grid Canvas:**
  * Dims video canvas subtly (`overlayScrim` at `0.38`) with an understated `24dp/vp` alignment dot/line grid (`#FFFFFF` at `6%` opacity).
  * Every virtual widget (`Key`, `MouseBtn`, `Wheel`, `Stick`, `Macro`, `GyroToggle`) renders as a crisp **Sand Frosted Pill or Circle** (`glassFloating` fill, `0.8dp` `glassBorder`, clean `13pt` SemiBold label). Selected widget uses a single restrained `1.5dp` `blueAccent` border—**zero outer glow**.
  * **Direct Manipulation:** Drag anywhere to update `(norm_x, norm_y)` (`VeloxMotion.interactiveDrag`); pinch or adjust the compact floating bottom inspector bar for **大小 (`0.6x – 1.8x`)**, **透明度 (`20% – 90%`)**, and **删除** (`CircleIconButton` with `danger` icon).
  * **Top Compact Action Strip:** **`+ 添加按键/宏`** (opens clean Sand sheet to choose Key / Mouse / Wheel / Virtual Stick / Multi-Step Macro / Gyro Toggle and assign keycode/label), secondary **`重置`**, and monochrome `PrimaryCapsuleButton` **`保存`** (`vx_keymap_save_profile_json`).
  * **Play Mode Dispatch:** Every widget press/move calls `vx_keymap_trigger_widget` directly with subtle `0.96` tactile press scale and soft haptic tap.

### 7.3 Restrained Device Card & Streaming HUD Additions (Anti-Clutter Layout)

#### A. Device Card Context Menu (`⋯` `CircleIconButton`)
Keep the Device Card face completely minimal (OS icon, Hostname, formatted 9-digit ID, online dot, max 1 soft `StatusBadge`, monochrome `连接` button). Place all secondary peer actions strictly inside the trailing **`⋯` `CircleIconButton` menu**:
1. **`远程开机`** (`Wake Device` -> `vx_net_send_wol`, visible when saved peer has a recorded MAC address)
2. **`免密信任`** / **`取消信任`** (`Trust Device` / `Revoke Trust` -> `vx_engine_trust_device`)
3. **`文件传输`** (`Browse Files` -> switches to File Transfer remote pane)
4. **`复制设备码`** (`Copy Device ID`)
5. *(Hairline divider)* **`移除设备`** (`Remove Device`, `danger` foreground)

#### B. Streaming Floating Pill Drawer — Grouped Liquid Glass Rows
Keep the expanded Floating Drawer (`348pt` desktop / `min(92vw, 360dp)` mobile, `glassFloating` + native blur + `0.8pt` `glassBorder`) strictly flat (no nested pages) and neatly grouped into 4 quiet sections separated by `0.6pt` `glassBorder` hairlines:

1. **Header & Live Telemetry Strip:**
   * Hostname + 1 soft route `StatusBadge` + `CircleIconButton(glass: true)` row (PiP, Fullscreen, Collapse).
   * Single-line `glassChip` telemetry bar (`FPS · 编 ms · 解 ms · 延迟 ms · Mbps · FEC` in `mono.telemetry`, `tabular-nums`, with pin icon). When auto-reconnecting, show a single calm `warningSoft` inline strip (`正在重新连接…`) instead of jarring modal popups.
2. **画面 (`Display`):**
   * `VeloxSegmentControl(glass: true)`: **`自适应`** | **`4K 120`** | **`2K 170`** | **`1080P`**
   * **Multi-Monitor Bar** (from `vx_client_poll_monitors_json`): Monitor pills (`屏幕 1`, `屏幕 2`, …) + **`多屏同显`** (`VX_MONITOR_ALL_COMBINED`) + desktop-only `CircleIconButton` (**`副屏窗口`** to open an independent window on Monitor 2).
   * Clean 2×2 `glassChip` toggles: **`真彩 4:4:4`**, **`HDR`**, **`虚拟扩展屏`**, **`防窥锁屏`** (`dangerSoft`/`danger` when active).
3. **操控 (`Input`):**
   * **Desktop (macOS & Windows):** Compact `glassChip` toggles for **`Cmd↔Ctrl 智能映射`** (`vx_client_set_keymap_policy`) and **`自动游戏鼠标锁定`** (auto-syncs with `host_cursor_captured`).
   * **Mobile (HarmonyOS & Android):** `VeloxSegmentControl(glass: true)` (**`触控板`** | **`直触`** | **`按键方案`**) + compact `CircleIconButton(glass: true)` row for **`软键盘输入`** (native IME -> `vx_client_send_text` for CJK/Unicode), **`自定义按键编辑`**, and **`体感辅助`** (`vx_client_feed_gyro` toggle).
4. **工具 (`Tools`):**
   * Single tidy row of `glassChip` / `CircleIconButton(glass: true)` actions:
     * **`截图`** (captures current frame to Photos/Desktop + brief snackbar)
     * **`录屏`** (toggles local MP4 recording; shows `7pt` `danger` live dot while recording)
     * **`语音对讲`** (cycles or segments audio mode: `仅收听` / `语音对讲` / `静音`)
     * **`远程电源 ▾`** (opens a neat native popover menu so destructive power commands are never accidentally tapped: **`锁屏`** `LOCK`, **`休眠`** `SLEEP`, **`重启`** `REBOOT`, **`关机`** `SHUTDOWN` -> `vx_client_send_power_action`; `重启`/`关机` require a crisp 2-button confirm sheet)
   * Compact Utility & Combo Hotkey row: **`同步剪贴板`** (text + image), **`刷新画面`**, and 1-tap combo chips (`Ctrl+Alt+Del`, `Win+D`, `Alt+Tab`, `Cmd+Space`, `Esc`).
   * Bottom full-width **`断开连接`** danger capsule (`vx_engine_disconnect`).

### 7.4 Extended Pure Single-Language Localization Keys (`Localize` / `VXL`)

| String Key | Pure Simplified Chinese (`zh-Hans`) | Pure English (`en`) |
| :--- | :--- | :--- |
| `files.pane.local` | `本机文件` | `Local Files` |
| `files.pane.remote` | `远程文件` | `Remote Files` |
| `files.pane.localShort` | `本机` | `Local` |
| `files.pane.remoteShort` | `远程` | `Remote` |
| `files.action.upload` | `上传` | `Upload` |
| `files.action.download` | `下载` | `Download` |
| `files.action.parent` | `上一级` | `Up` |
| `files.queue.title` | `传输队列` | `Transfers` |
| `files.queue.pause` | `暂停` | `Pause` |
| `files.queue.resume` | `继续` | `Resume` |
| `files.queue.cancel` | `取消` | `Cancel` |
| `files.remoteEmpty.title` | `未连接远程设备` | `No Remote Connection` |
| `files.remoteEmpty.subtitle` | `连接设备后可浏览并双向传输文件与文件夹` | `Connect to a device to browse and transfer files` |
| `keymap.preset.gamepad` | `手柄` | `Gamepad` |
| `keymap.preset.fps` | `FPS 键鼠` | `FPS` |
| `keymap.preset.moba` | `MOBA` | `MOBA` |
| `keymap.preset.office` | `办公快捷` | `Office` |
| `keymap.preset.new` | `新建方案` | `New Preset` |
| `keymap.editor.title` | `自定义按键编辑` | `Edit Keymap` |
| `keymap.editor.add` | `添加按键/宏` | `Add Key / Macro` |
| `keymap.editor.size` | `大小` | `Size` |
| `keymap.editor.opacity` | `透明度` | `Opacity` |
| `keymap.editor.reset` | `重置` | `Reset` |
| `keymap.editor.save` | `保存` | `Save` |
| `device.menu.wol` | `远程开机` | `Wake Device` |
| `device.menu.wolSent` | `已发送远程开机指令` | `Wake signal sent` |
| `device.menu.trust` | `免密信任` | `Trust Device` |
| `device.menu.untrust` | `取消信任` | `Revoke Trust` |
| `device.menu.remove` | `移除设备` | `Remove Device` |
| `hud.section.display` | `画面` | `Display` |
| `hud.section.input` | `操控` | `Input` |
| `hud.section.tools` | `工具` | `Tools` |
| `hud.display.allMonitors` | `多屏同显` | `All Displays` |
| `hud.display.secondWindow` | `副屏窗口` | `Pop Out Display` |
| `hud.display.virtualExtend` | `虚拟扩展屏` | `Virtual Display` |
| `hud.display.privacyLock` | `防窥锁屏` | `Privacy Lock` |
| `hud.input.swapCmdCtrl` | `Cmd↔Ctrl 智能映射` | `Smart Cmd/Ctrl Swap` |
| `hud.input.softKeyboard` | `软键盘输入` | `Keyboard Input` |
| `hud.input.autoMouseLock` | `自动游戏鼠标锁定` | `Auto Pointer Lock` |
| `hud.input.gyroAssist` | `体感辅助` | `Gyro Aiming` |
| `hud.input.keymapMode` | `按键方案` | `Keymap` |
| `hud.tools.screenshot` | `截图` | `Screenshot` |
| `hud.tools.screenshotSaved` | `截图已保存` | `Screenshot saved` |
| `hud.tools.recordStart` | `录屏` | `Record` |
| `hud.tools.recordStop` | `停止录屏` | `Stop Recording` |
| `hud.tools.voiceTalk` | `语音对讲` | `Voice Talk` |
| `hud.tools.voiceListen` | `仅收听` | `Listen Only` |
| `hud.tools.voiceMute` | `静音` | `Muted` |
| `hud.power.menu` | `远程电源` | `Remote Power` |
| `hud.power.lock` | `锁屏` | `Lock Screen` |
| `hud.power.sleep` | `休眠` | `Sleep` |
| `hud.power.reboot` | `重启` | `Restart` |
| `hud.power.shutdown` | `关机` | `Shut Down` |
| `hud.status.reconnecting` | `网络波动，正在重新连接…` | `Reconnecting…` |
