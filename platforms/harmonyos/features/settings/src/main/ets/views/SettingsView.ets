import { abilityAccessCtrl, bundleManager, Permissions } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  formatDeviceIdGrouped,
  normalizeDigits,
  resolveVeloxPalette,
  VeloxCircleIconButton,
  VeloxColorPalette,
  VeloxLanguageMode,
  VeloxLocaleManager,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSegmentControl,
  VeloxSegmentItem,
  VeloxSpacing,
  VeloxStatusBadge,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import {
  veloxCore,
  VxDiscoveredDevice,
  VxNativeDiagnostics,
  VxStatus,
  VxTouchConfig
} from '@velox/core_napi';

export interface VeloxUserPreferences {
  deviceName: string;
  autoHidePin: boolean;
  pinMiniTelemetryDefault: boolean;
  hudIdleOpacity: number;
  preferredCodec: string;
  defaultPreset: string;
  maxBitrateMbps: number;
  autoMatchResolution: boolean;
  swapCmdCtrl: boolean;
  defaultHdrVivid: boolean;
  hostPort: number;
  relayServer: string;
  preferIpv6: boolean;
  enableMdns: boolean;
  touchConfig: VxTouchConfig;
}

export interface VeloxPreferencesPatch {
  deviceName?: string;
  autoHidePin?: boolean;
  pinMiniTelemetryDefault?: boolean;
  hudIdleOpacity?: number;
  preferredCodec?: string;
  defaultPreset?: string;
  maxBitrateMbps?: number;
  autoMatchResolution?: boolean;
  swapCmdCtrl?: boolean;
  defaultHdrVivid?: boolean;
  hostPort?: number;
  relayServer?: string;
  preferIpv6?: boolean;
  enableMdns?: boolean;
  touchConfig?: VxTouchConfig;
}

interface PermissionCheckItem {
  name: string;
  labelKey: string;
  granted: boolean;
}

/**
 * Screen 5: Settings & Network/Hardware Diagnostics (设置) — docs/DESIGN_SYSTEM.md §4.6.
 * Centered grouped SandCard layout (maxWidth 720vp):
 *   1. Appearance & Language (System/Light/Dark + System/中文/English SegmentControls)
 *   2. Identity & Security (Device Name, Custom PIN, Auto-hide, Trusted Devices)
 *   3. Video & Decoding (Codec SegmentControl, Bitrate, 4:4:4, HDR)
 *   4. Touch & Gestures (Live vx_client_set_touch_config sliders)
 *   5. Network & Diagnostics (Dedicated technical home for Port, Relay, AVCodec, XComponent, OHAudio, Permissions)
 * Strictly Layer 2 (@velox/feature_settings): imports ONLY @velox/design_system & @velox/core_napi.
 */
@Component
export struct SettingsView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageLink(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
  @StorageLink(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Link prefs: VeloxUserPreferences;
  @Prop discoveredDevices: VxDiscoveredDevice[] = [];

  onPreferencesUpdated: (nextPrefs: VeloxUserPreferences) => void = () => {};
  onThemeModeChanged: (mode: VeloxThemeMode) => void = () => {};
  onCustomPinUpdated: (newPin: string) => void = () => {};
  onRevokeTrustedDevice: (deviceId: string) => void = () => {};

  @State private customPinDraft: string = '';
  @State private relayDraft: string = '';
  @State private refreshSpin: number = 0;
  @State private diagnostics: VxNativeDiagnostics = {
    engineInitialized: false,
    surfaceReady: false,
    surfaceId: '',
    surfaceWidth: 0,
    surfaceHeight: 0,
    decoderActive: false,
    decoderCodec: 'HEVC / AV1',
    decoderLowLatency: true,
    decoderHdrMode: 'HDR Vivid',
    decoderColorSpace: 'BT.2020 PQ',
    decodedFrames: 0,
    lastDecodeLatencyMs: 0,
    yuv444ClampedCount: 0,
    audioRendererActive: false,
    audioFastMode: true,
    audioCapturerActive: false,
    audioSampleRate: 48000,
    audioChannels: 2,
    audioUnderruns: 0
  };
  @State private permissionStatuses: PermissionCheckItem[] = [];

  aboutToAppear(): void {
    this.relayDraft = this.prefs.relayServer;
    this.refreshDiagnostics();
  }

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private getThemeItems(): VeloxSegmentItem[] {
    return [
      { id: 'system', label: this.t('settings.theme_system') },
      { id: 'light', label: this.t('settings.theme_light') },
      { id: 'dark', label: this.t('settings.theme_dark') }
    ];
  }

  private getLanguageItems(): VeloxSegmentItem[] {
    return [
      { id: 'system', label: this.t('settings.lang_system') },
      { id: 'zh', label: this.t('settings.lang_zh') },
      { id: 'en', label: this.t('settings.lang_en') }
    ];
  }

  private getCodecItems(): VeloxSegmentItem[] {
    return [
      { id: 'auto', label: this.t('settings.codec_auto') },
      { id: 'hevc', label: 'HEVC' },
      { id: 'av1', label: 'AV1' },
      { id: 'h264', label: 'H.264' }
    ];
  }

  private refreshDiagnostics(): void {
    try {
      this.diagnostics = veloxCore.getNativeDiagnostics();
    } catch (_err) {
      // Keep last known diagnostic snapshot
    }
    this.checkHarmonyPermissions();
  }

  private checkHarmonyPermissions(): void {
    const items: PermissionCheckItem[] = [
      { name: 'ohos.permission.INTERNET', labelKey: 'settings.perm_network', granted: false },
      { name: 'ohos.permission.KEEP_BACKGROUND_RUNNING', labelKey: 'settings.perm_background', granted: false },
      { name: 'ohos.permission.MICROPHONE', labelKey: 'settings.perm_mic', granted: false },
      { name: 'ohos.permission.READ_PASTEBOARD', labelKey: 'settings.perm_pasteboard', granted: false }
    ];

    try {
      const bundleFlags: number = bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION;
      const bundleInfo: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(bundleFlags);
      const tokenId: number = bundleInfo.appInfo.accessTokenId;
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();

      for (let i: number = 0; i < items.length; i++) {
        const perm: Permissions = items[i].name as Permissions;
        const status: abilityAccessCtrl.GrantStatus = atManager.checkAccessTokenSync(tokenId, perm);
        items[i].granted = status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
      }
    } catch (_err) {
      // Previewer fallback
    }
    this.permissionStatuses = items;
  }

  private commitTouchConfig(nextTouch: VxTouchConfig): void {
    const updated: VeloxUserPreferences = {
      deviceName: this.prefs.deviceName,
      autoHidePin: this.prefs.autoHidePin,
      pinMiniTelemetryDefault: this.prefs.pinMiniTelemetryDefault,
      hudIdleOpacity: this.prefs.hudIdleOpacity,
      preferredCodec: this.prefs.preferredCodec,
      defaultPreset: this.prefs.defaultPreset,
      maxBitrateMbps: this.prefs.maxBitrateMbps,
      autoMatchResolution: this.prefs.autoMatchResolution,
      swapCmdCtrl: this.prefs.swapCmdCtrl,
      defaultHdrVivid: this.prefs.defaultHdrVivid,
      hostPort: this.prefs.hostPort,
      relayServer: this.prefs.relayServer,
      preferIpv6: this.prefs.preferIpv6,
      enableMdns: this.prefs.enableMdns,
      touchConfig: nextTouch
    };
    this.prefs = updated;
    veloxCore.setTouchConfig(nextTouch);
    this.onPreferencesUpdated(updated);
  }

  private commitPrefs(patch: VeloxPreferencesPatch): void {
    const updated: VeloxUserPreferences = {
      deviceName: patch.deviceName ?? this.prefs.deviceName,
      autoHidePin: patch.autoHidePin ?? this.prefs.autoHidePin,
      pinMiniTelemetryDefault: patch.pinMiniTelemetryDefault ?? this.prefs.pinMiniTelemetryDefault,
      hudIdleOpacity: patch.hudIdleOpacity ?? this.prefs.hudIdleOpacity,
      preferredCodec: patch.preferredCodec ?? this.prefs.preferredCodec,
      defaultPreset: patch.defaultPreset ?? this.prefs.defaultPreset,
      maxBitrateMbps: patch.maxBitrateMbps ?? this.prefs.maxBitrateMbps,
      autoMatchResolution: patch.autoMatchResolution ?? this.prefs.autoMatchResolution,
      swapCmdCtrl: patch.swapCmdCtrl ?? this.prefs.swapCmdCtrl,
      defaultHdrVivid: patch.defaultHdrVivid ?? this.prefs.defaultHdrVivid,
      hostPort: patch.hostPort ?? this.prefs.hostPort,
      relayServer: patch.relayServer ?? this.prefs.relayServer,
      preferIpv6: patch.preferIpv6 ?? this.prefs.preferIpv6,
      enableMdns: patch.enableMdns ?? this.prefs.enableMdns,
      touchConfig: patch.touchConfig ?? this.prefs.touchConfig
    };
    this.prefs = updated;
    this.onPreferencesUpdated(updated);
  }

  private applyCustomPin(): void {
    const digits: string = normalizeDigits(this.customPinDraft);
    if (digits.length !== 6) {
      promptAction.showToast({ message: this.t('lobby.pin_invalid'), duration: 1600 });
      return;
    }
    const status: number = veloxCore.setVerifyPin(digits);
    if (status === VxStatus.OK) {
      this.customPinDraft = '';
      this.onCustomPinUpdated(digits);
      promptAction.showToast({ message: this.t('lobby.pin_updated'), duration: 1500 });
    } else {
      promptAction.showToast({ message: veloxCore.getLastError() || this.t('lobby.pin_update_failed'), duration: 1800 });
    }
  }

  private applyRelayServer(): void {
    const addr: string = this.relayDraft.trim();
    const status: number = veloxCore.setRelayServer(addr);
    if (status === VxStatus.OK) {
      this.commitPrefs({ relayServer: addr });
      promptAction.showToast({
        message: addr.length > 0 ? this.t('settings.relay_updated') : this.t('settings.relay_cleared'),
        duration: 1600
      });
    } else {
      promptAction.showToast({ message: veloxCore.getLastError() || this.t('lobby.connect_failed'), duration: 1800 });
    }
  }

  private getTrustedDevices(): VxDiscoveredDevice[] {
    return this.discoveredDevices.filter((d: VxDiscoveredDevice) => d.trusted);
  }

  @Builder
  private buildSectionTitle(title: string, p: VeloxColorPalette) {
    Text(title)
      .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
      .fontWeight(FontWeight.Medium)
      .fontColor(p.textPrimary)
      .width('100%')
  }

  @Builder
  private buildSwitchRow(
    title: string,
    description: string,
    checked: boolean,
    p: VeloxColorPalette,
    onChange: (val: boolean) => void
  ) {
    Row({ space: VeloxSpacing.MD }) {
      Column({ space: 2 }) {
        Text(title)
          .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(p.textPrimary)
        Text(description)
          .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
          .fontColor(p.textSecondary)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: checked })
        .selectedColor(p.blueAccent)
        .switchPointColor('#FFFFFF')
        .onChange((isOn: boolean) => {
          onChange(isOn);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Scroll() {
      Column({ space: VeloxSpacing.LG }) {
        // Clean Single-Line Page Heading
        Text(this.t('settings.title'))
          .fontSize(VeloxTypography.TITLE_PAGE_SIZE)
          .fontWeight(FontWeight.Bold)
          .lineHeight(VeloxTypography.TITLE_PAGE_LINE_HEIGHT)
          .fontColor(this.getPalette().textPrimary)
          .width('100%')

        // 1. Appearance & Language
        Column({ space: VeloxSpacing.MD }) {
          this.buildSectionTitle(this.t('settings.section_appearance'), this.getPalette());

          VeloxSegmentControl({
            items: this.getThemeItems(),
            selectedId: this.themeMode,
            onSelect: (id: string) => {
              const mode: VeloxThemeMode = id as VeloxThemeMode;
              this.themeMode = mode;
              this.onThemeModeChanged(mode);
            }
          })

          VeloxSegmentControl({
            items: this.getLanguageItems(),
            selectedId: this.languageMode,
            onSelect: (id: string) => {
              const lang: VeloxLanguageMode = id as VeloxLanguageMode;
              this.languageMode = lang;
              VeloxLocaleManager.setLanguageMode(lang);
            }
          })

          Divider().color(this.getPalette().divider).strokeWidth(0.8)

          this.buildSwitchRow(
            this.t('settings.pin_telemetry'),
            this.t('settings.pin_telemetry_desc'),
            this.prefs.pinMiniTelemetryDefault,
            this.getPalette(),
            (val: boolean) => this.commitPrefs({ pinMiniTelemetryDefault: val })
          );

          Column({ space: 4 }) {
            Row() {
              Text(this.t('settings.hud_opacity'))
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontColor(this.getPalette().textPrimary)
              Blank()
              Text(`${Math.round(this.prefs.hudIdleOpacity * 100)}%`)
                .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
                .fontColor(this.getPalette().blueAccent)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .width('100%')

            Slider({
              value: this.prefs.hudIdleOpacity,
              min: 0.30,
              max: 0.90,
              step: 0.05,
              style: SliderStyle.OutSet
            })
              .selectedColor(this.getPalette().blueAccent)
              .trackColor(this.getPalette().inputBg)
              .onChange((val: number) => {
                this.commitPrefs({ hudIdleOpacity: Number(val.toFixed(2)) });
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(VeloxSpacing.LG)
        .borderRadius(VeloxRadius.CARD)
        .backgroundColor(this.getPalette().groupedCard)
        .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.CARD })

        // 2. Identity & Security
        Column({ space: VeloxSpacing.MD }) {
          this.buildSectionTitle(this.t('settings.section_identity'), this.getPalette());

          TextInput({ placeholder: this.t('settings.device_name_label'), text: this.prefs.deviceName })
            .height(40)
            .width('100%')
            .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
            .fontColor(this.getPalette().textPrimary)
            .placeholderColor(this.getPalette().textTertiary)
            .backgroundColor(this.getPalette().inputBg)
            .borderRadius(10)
            .onChange((val: string) => {
              this.commitPrefs({ deviceName: val });
            })

          Row({ space: VeloxSpacing.SM }) {
            TextInput({ placeholder: this.t('settings.custom_pin_placeholder'), text: this.customPinDraft })
              .type(InputType.Number)
              .maxLength(6)
              .height(40)
              .layoutWeight(1)
              .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
              .fontColor(this.getPalette().textPrimary)
              .placeholderColor(this.getPalette().textTertiary)
              .backgroundColor(this.getPalette().inputBg)
              .borderRadius(10)
              .fontFeature(VeloxTypography.TABULAR_NUMS)
              .onChange((val: string) => {
                this.customPinDraft = normalizeDigits(val).slice(0, 6);
              })

            VeloxPrimaryCapsuleButton({
              label: this.t('settings.update_pin'),
              buttonHeight: 40,
              onTap: () => {
                this.applyCustomPin();
              }
            })
          }
          .width('100%')

          this.buildSwitchRow(
            this.t('settings.auto_hide_pin'),
            this.t('settings.auto_hide_pin_desc'),
            this.prefs.autoHidePin,
            this.getPalette(),
            (val: boolean) => this.commitPrefs({ autoHidePin: val })
          );

          if (this.getTrustedDevices().length > 0) {
            Divider().color(this.getPalette().divider).strokeWidth(0.8)
            Text(this.t('settings.trusted_devices'))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().textSecondary)
              .width('100%')

            ForEach(this.getTrustedDevices(), (dev: VxDiscoveredDevice) => {
              Row({ space: VeloxSpacing.SM }) {
                Column({ space: 2 }) {
                  Text(dev.name.length > 0 ? dev.name : dev.display_id)
                    .fontSize(13.5)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.getPalette().textPrimary)
                  Text(formatDeviceIdGrouped(dev.device_id))
                    .fontSize(12)
                    .fontColor(this.getPalette().textSecondary)
                    .fontFeature(VeloxTypography.TABULAR_NUMS)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                VeloxSecondaryCapsuleButton({
                  label: this.t('settings.revoke'),
                  danger: true,
                  buttonHeight: 30,
                  fontSizeVal: 12,
                  onTap: () => {
                    veloxCore.trustDevice(dev.device_id, false);
                    this.onRevokeTrustedDevice(dev.device_id);
                  }
                })
              }
              .width('100%')
            }, (dev: VxDiscoveredDevice) => dev.device_id)
          }
        }
        .width('100%')
        .padding(VeloxSpacing.LG)
        .borderRadius(VeloxRadius.CARD)
        .backgroundColor(this.getPalette().groupedCard)
        .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.CARD })

        // 3. Video & Decoding
        Column({ space: VeloxSpacing.MD }) {
          this.buildSectionTitle(this.t('settings.section_video'), this.getPalette());

          VeloxSegmentControl({
            items: this.getCodecItems(),
            selectedId: this.prefs.preferredCodec,
            onSelect: (id: string) => {
              this.commitPrefs({ preferredCodec: id });
            }
          })

          Column({ space: 4 }) {
            Row() {
              Text(this.t('settings.max_bitrate'))
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontColor(this.getPalette().textPrimary)
              Blank()
              Text(`${Math.round(this.prefs.maxBitrateMbps)} Mbps`)
                .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
                .fontColor(this.getPalette().blueAccent)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .width('100%')

            Slider({
              value: this.prefs.maxBitrateMbps,
              min: 10,
              max: 500,
              step: 10,
              style: SliderStyle.OutSet
            })
              .selectedColor(this.getPalette().blueAccent)
              .trackColor(this.getPalette().inputBg)
              .onChange((val: number) => {
                this.commitPrefs({ maxBitrateMbps: Math.round(val) });
              })
          }
          .width('100%')

          this.buildSwitchRow(
            this.t('settings.auto_match_res'),
            this.t('settings.auto_match_res_desc'),
            this.prefs.autoMatchResolution,
            this.getPalette(),
            (val: boolean) => {
              this.commitPrefs({ autoMatchResolution: val });
              veloxCore.setCapabilities({
                supportsYuv444: false,
                supportsAv1: true,
                supportsHdr: this.prefs.defaultHdrVivid,
                autoMatchResolution: val,
                viewOnly: false
              });
            }
          );

          this.buildSwitchRow(
            this.t('settings.swap_cmd_ctrl'),
            this.t('settings.swap_cmd_ctrl_desc'),
            this.prefs.swapCmdCtrl,
            this.getPalette(),
            (val: boolean) => {
              this.commitPrefs({ swapCmdCtrl: val });
              veloxCore.setKeymapPolicy(val);
            }
          );

          this.buildSwitchRow(
            this.t('settings.prefer_hdr'),
            this.t('settings.prefer_hdr_desc'),
            this.prefs.defaultHdrVivid,
            this.getPalette(),
            (val: boolean) => this.commitPrefs({ defaultHdrVivid: val })
          );
        }
        .width('100%')
        .padding(VeloxSpacing.LG)
        .borderRadius(VeloxRadius.CARD)
        .backgroundColor(this.getPalette().groupedCard)
        .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.CARD })

        // 4. Touch & Gestures (wired live to vx_client_set_touch_config)
        Column({ space: VeloxSpacing.MD }) {
          this.buildSectionTitle(this.t('settings.section_touch'), this.getPalette());

          Column({ space: 4 }) {
            Row() {
              Text(this.t('settings.pointer_sensitivity'))
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontColor(this.getPalette().textPrimary)
              Blank()
              Text(`${this.prefs.touchConfig.sensitivity.toFixed(2)}x`)
                .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
                .fontColor(this.getPalette().blueAccent)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .width('100%')

            Slider({
              value: this.prefs.touchConfig.sensitivity,
              min: 0.5,
              max: 3.0,
              step: 0.05,
              style: SliderStyle.OutSet
            })
              .selectedColor(this.getPalette().blueAccent)
              .trackColor(this.getPalette().inputBg)
              .onChange((val: number) => {
                this.commitTouchConfig({
                  sensitivity: Number(val.toFixed(2)),
                  scrollSpeed: this.prefs.touchConfig.scrollSpeed,
                  inertiaDecay: this.prefs.touchConfig.inertiaDecay,
                  naturalScroll: this.prefs.touchConfig.naturalScroll,
                  tapToClick: this.prefs.touchConfig.tapToClick
                });
              })
          }
          .width('100%')

          Column({ space: 4 }) {
            Row() {
              Text(this.t('settings.scroll_speed'))
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontColor(this.getPalette().textPrimary)
              Blank()
              Text(`${this.prefs.touchConfig.scrollSpeed.toFixed(2)}x`)
                .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
                .fontColor(this.getPalette().blueAccent)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .width('100%')

            Slider({
              value: this.prefs.touchConfig.scrollSpeed,
              min: 0.5,
              max: 3.0,
              step: 0.05,
              style: SliderStyle.OutSet
            })
              .selectedColor(this.getPalette().blueAccent)
              .trackColor(this.getPalette().inputBg)
              .onChange((val: number) => {
                this.commitTouchConfig({
                  sensitivity: this.prefs.touchConfig.sensitivity,
                  scrollSpeed: Number(val.toFixed(2)),
                  inertiaDecay: this.prefs.touchConfig.inertiaDecay,
                  naturalScroll: this.prefs.touchConfig.naturalScroll,
                  tapToClick: this.prefs.touchConfig.tapToClick
                });
              })
          }
          .width('100%')

          Column({ space: 4 }) {
            Row() {
              Text(this.t('settings.inertia_decay'))
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontColor(this.getPalette().textPrimary)
              Blank()
              Text(`${this.prefs.touchConfig.inertiaDecay.toFixed(2)}`)
                .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
                .fontColor(this.getPalette().blueAccent)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .width('100%')

            Slider({
              value: this.prefs.touchConfig.inertiaDecay,
              min: 0.85,
              max: 0.98,
              step: 0.01,
              style: SliderStyle.OutSet
            })
              .selectedColor(this.getPalette().blueAccent)
              .trackColor(this.getPalette().inputBg)
              .onChange((val: number) => {
                this.commitTouchConfig({
                  sensitivity: this.prefs.touchConfig.sensitivity,
                  scrollSpeed: this.prefs.touchConfig.scrollSpeed,
                  inertiaDecay: Number(val.toFixed(2)),
                  naturalScroll: this.prefs.touchConfig.naturalScroll,
                  tapToClick: this.prefs.touchConfig.tapToClick
                });
              })
          }
          .width('100%')

          this.buildSwitchRow(
            this.t('settings.natural_scroll'),
            this.t('settings.natural_scroll_desc'),
            this.prefs.touchConfig.naturalScroll,
            this.getPalette(),
            (val: boolean) => this.commitTouchConfig({
              sensitivity: this.prefs.touchConfig.sensitivity,
              scrollSpeed: this.prefs.touchConfig.scrollSpeed,
              inertiaDecay: this.prefs.touchConfig.inertiaDecay,
              naturalScroll: val,
              tapToClick: this.prefs.touchConfig.tapToClick
            })
          );

          this.buildSwitchRow(
            this.t('settings.tap_to_click'),
            this.t('settings.tap_to_click_desc'),
            this.prefs.touchConfig.tapToClick,
            this.getPalette(),
            (val: boolean) => this.commitTouchConfig({
              sensitivity: this.prefs.touchConfig.sensitivity,
              scrollSpeed: this.prefs.touchConfig.scrollSpeed,
              inertiaDecay: this.prefs.touchConfig.inertiaDecay,
              naturalScroll: this.prefs.touchConfig.naturalScroll,
              tapToClick: val
            })
          );
        }
        .width('100%')
        .padding(VeloxSpacing.LG)
        .borderRadius(VeloxRadius.CARD)
        .backgroundColor(this.getPalette().groupedCard)
        .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.CARD })

        // 5. Network & Diagnostics (Dedicated Technical Home)
        Column({ space: VeloxSpacing.MD }) {
          Row() {
            Text(this.t('settings.section_diagnostics'))
              .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().textPrimary)
              .layoutWeight(1)

            VeloxCircleIconButton({
              iconName: 'refresh',
              buttonSize: 34,
              iconSize: 15,
              rotationAngle: this.refreshSpin,
              onTap: () => {
                animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                  this.refreshSpin += 360;
                });
                this.refreshDiagnostics();
              }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row({ space: VeloxSpacing.SM }) {
            TextInput({ placeholder: this.t('settings.relay_placeholder'), text: this.relayDraft })
              .height(40)
              .layoutWeight(1)
              .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
              .fontColor(this.getPalette().textPrimary)
              .placeholderColor(this.getPalette().textTertiary)
              .backgroundColor(this.getPalette().inputBg)
              .borderRadius(10)
              .fontFeature(VeloxTypography.TABULAR_NUMS)
              .onChange((val: string) => {
                this.relayDraft = val;
              })

            VeloxPrimaryCapsuleButton({
              label: this.t('settings.apply'),
              buttonHeight: 40,
              onTap: () => {
                this.applyRelayServer();
              }
            })
          }
          .width('100%')

          Row() {
            Text(this.t('settings.diag_port'))
              .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
              .fontColor(this.getPalette().textPrimary)
              .layoutWeight(1)
            Text(`UDP :${this.prefs.hostPort}`)
              .fontSize(13)
              .fontColor(this.getPalette().textSecondary)
              .fontFeature(VeloxTypography.TABULAR_NUMS)
          }
          .width('100%')

          this.buildSwitchRow(
            this.t('settings.prefer_ipv6'),
            this.t('settings.prefer_ipv6_desc'),
            this.prefs.preferIpv6,
            this.getPalette(),
            (val: boolean) => this.commitPrefs({ preferIpv6: val })
          );

          this.buildSwitchRow(
            this.t('settings.enable_mdns'),
            this.t('settings.enable_mdns_desc'),
            this.prefs.enableMdns,
            this.getPalette(),
            (val: boolean) => this.commitPrefs({ enableMdns: val })
          );

          Divider().color(this.getPalette().divider).strokeWidth(0.8)

          // AVCodec Kit Row
          Row({ space: VeloxSpacing.SM }) {
            Column({ space: 2 }) {
              Text(this.t('settings.diag_decoder'))
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.getPalette().textPrimary)
              Text(`${this.diagnostics.decoderCodec} · ${this.diagnostics.decoderColorSpace} · ${this.diagnostics.lastDecodeLatencyMs.toFixed(1)}ms`)
                .fontSize(12)
                .fontColor(this.getPalette().textSecondary)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            VeloxStatusBadge({
              label: this.diagnostics.decoderLowLatency
                ? this.t('settings.diag_low_latency')
                : this.t('settings.diag_standard'),
              tone: this.diagnostics.decoderLowLatency ? 'success' : 'neutral',
              compact: true
            })
          }
          .width('100%')

          // XComponent Surface Row
          Row({ space: VeloxSpacing.SM }) {
            Column({ space: 2 }) {
              Text(this.t('settings.diag_surface'))
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.getPalette().textPrimary)
              Text(`${this.diagnostics.surfaceWidth}×${this.diagnostics.surfaceHeight} · ${this.diagnostics.decoderHdrMode}`)
                .fontSize(12)
                .fontColor(this.getPalette().textSecondary)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            VeloxStatusBadge({
              label: this.diagnostics.surfaceReady ? this.t('settings.diag_ready') : this.t('settings.diag_idle'),
              tone: this.diagnostics.surfaceReady ? 'success' : 'neutral',
              compact: true
            })
          }
          .width('100%')

          // OHAudio Fast-Track Row
          Row({ space: VeloxSpacing.SM }) {
            Column({ space: 2 }) {
              Text(this.t('settings.diag_audio'))
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.getPalette().textPrimary)
              Text(`${this.diagnostics.audioSampleRate} Hz · ${this.diagnostics.audioChannels}ch`)
                .fontSize(12)
                .fontColor(this.getPalette().textSecondary)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            VeloxStatusBadge({
              label: this.diagnostics.audioFastMode
                ? this.t('settings.diag_fast_path')
                : this.t('settings.diag_normal'),
              tone: this.diagnostics.audioFastMode ? 'success' : 'warning',
              compact: true
            })
          }
          .width('100%')

          Divider().color(this.getPalette().divider).strokeWidth(0.8)

          // Permissions Checklist
          ForEach(this.permissionStatuses, (perm: PermissionCheckItem) => {
            Row() {
              Text(this.t(perm.labelKey))
                .fontSize(13.5)
                .fontColor(this.getPalette().textPrimary)
                .layoutWeight(1)

              VeloxStatusBadge({
                label: perm.granted ? this.t('settings.perm_granted') : this.t('settings.perm_runtime'),
                tone: perm.granted ? 'success' : 'neutral',
                compact: true
              })
            }
            .width('100%')
          }, (perm: PermissionCheckItem) => `${perm.name}_${perm.granted}`)
        }
        .width('100%')
        .padding(VeloxSpacing.LG)
        .borderRadius(VeloxRadius.CARD)
        .backgroundColor(this.getPalette().groupedCard)
        .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.CARD })
      }
      .width('100%')
      .constraintSize({ maxWidth: 720 })
      .padding({
        left: this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XXL,
        right: this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XXL,
        top: VeloxSpacing.LG,
        bottom: VeloxSpacing.XXXL
      })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(this.getPalette().groupedBg)
  }
}
