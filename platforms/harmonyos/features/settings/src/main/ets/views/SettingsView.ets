import { abilityAccessCtrl, bundleManager, Permissions } from '@kit.AbilityKit';
import { SubHeader } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  formatDeviceIdGrouped,
  normalizeDigits,
  VeloxCircleIconButton,
  VeloxColor,
  VeloxLanguageMode,
  VeloxLocaleManager,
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
 * Screen 5: Settings & Diagnostics (设置).
 * Built strictly with official HarmonyOS List + ListItemGroup(ListItemGroupStyle.CARD) +
 * ListItem(ListItemStyle.CARD) + SubHeader + SegmentButton + Toggle + Slider + chainAnimation(true).
 */
@Component
export struct SettingsView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageLink(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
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
  @State private refreshTrigger: number = 0;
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

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private showToast(message: string, duration: number = 1500): void {
    try {
      this.getUIContext().getPromptAction().showToast({
        message: message,
        duration: duration
      });
    } catch (_err) {
      // Ignore in previewer
    }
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
      { name: 'ohos.permission.MICROPHONE', labelKey: 'settings.perm_mic', granted: false }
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
      this.showToast(this.t('lobby.pin_invalid'), 1600);
      return;
    }
    const status: number = veloxCore.setVerifyPin(digits);
    if (status === VxStatus.OK) {
      this.customPinDraft = '';
      this.onCustomPinUpdated(digits);
      this.showToast(this.t('lobby.pin_updated'), 1500);
    } else {
      this.showToast(veloxCore.getLastError() || this.t('lobby.pin_update_failed'), 1800);
    }
  }

  private applyRelayServer(): void {
    const addr: string = this.relayDraft.trim();
    const status: number = veloxCore.setRelayServer(addr);
    if (status === VxStatus.OK) {
      this.commitPrefs({ relayServer: addr });
      this.showToast(addr.length > 0 ? this.t('settings.relay_updated') : this.t('settings.relay_cleared'), 1600);
    } else {
      this.showToast(veloxCore.getLastError() || this.t('lobby.connect_failed'), 1800);
    }
  }

  private getTrustedDevices(): VxDiscoveredDevice[] {
    return this.discoveredDevices.filter((d: VxDiscoveredDevice) => d.trusted);
  }

  @Builder
  private buildGroupHeader(title: string) {
    SubHeader({
      secondaryTitle: title
    })
      .width('100%')
  }

  @Builder
  private buildDiagnosticsHeader() {
    Row() {
      Column() {
        SubHeader({
          secondaryTitle: this.t('settings.section_diagnostics')
        })
      }
      .layoutWeight(1)

      VeloxCircleIconButton({
        iconName: 'refresh',
        buttonSize: 34,
        iconSize: 15,
        effectKind: 'bounce',
        effectTrigger: this.refreshTrigger,
        onTap: () => {
          this.refreshTrigger += 1;
          this.refreshDiagnostics();
        }
      })
        .margin({ right: VeloxSpacing.MD })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildSwitchRow(
    title: string,
    description: string,
    checked: boolean,
    onChange: (val: boolean) => void
  ) {
    Row({ space: VeloxSpacing.MD }) {
      Column({ space: 4 }) {
        Text(title)
          .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .width('100%')
        Text(description)
          .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
          .lineHeight(18)
          .fontColor(VeloxColor.textSecondary)
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: checked })
        .selectedColor(VeloxColor.blueAccent)
        .flexShrink(0)
        .onChange((isOn: boolean) => {
          onChange(isOn);
        })
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildSliderRow(
    title: string,
    valueText: string,
    value: number,
    min: number,
    max: number,
    step: number,
    onChange: (val: number) => void
  ) {
    Column({ space: 6 }) {
      Row({ space: VeloxSpacing.SM }) {
        Text(title)
          .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .layoutWeight(1)
        Text(valueText)
          .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
          .fontColor(VeloxColor.blueAccent)
          .fontFeature(VeloxTypography.TABULAR_NUMS)
          .flexShrink(0)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Slider({
        value: value,
        min: min,
        max: max,
        step: step,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .selectedColor(VeloxColor.blueAccent)
        .trackColor(VeloxColor.groupedFill)
        .onChange((val: number) => {
          onChange(val);
        })
    }
    .width('100%')
    .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 10 })
  }

  build() {
    List({ space: VeloxSpacing.XS }) {
      // 1. Appearance & Language
      ListItem() {
        this.buildGroupHeader(this.t('settings.section_appearance'));
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })

      ListItemGroup({ style: ListItemGroupStyle.CARD }) {
        ListItem() {
          Column({ space: VeloxSpacing.SM }) {
            Text(this.t('settings.theme_label'))
              .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
              .fontColor(VeloxColor.textSecondary)
              .width('100%')

            VeloxSegmentControl({
              items: this.getThemeItems(),
              selectedId: this.themeMode,
              onSelect: (id: string) => {
                const mode: VeloxThemeMode = id as VeloxThemeMode;
                this.themeMode = mode;
                this.onThemeModeChanged(mode);
              }
            })
          }
          .width('100%')
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 14 })
        }

        ListItem() {
          Column({ space: VeloxSpacing.SM }) {
            Text(this.t('settings.lang_label'))
              .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
              .fontColor(VeloxColor.textSecondary)
              .width('100%')

            VeloxSegmentControl({
              items: this.getLanguageItems(),
              selectedId: this.languageMode,
              onSelect: (id: string) => {
                const lang: VeloxLanguageMode = id as VeloxLanguageMode;
                this.languageMode = lang;
                VeloxLocaleManager.setLanguageMode(lang);
              }
            })
          }
          .width('100%')
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 14 })
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.pin_telemetry'),
            this.t('settings.pin_telemetry_desc'),
            this.prefs.pinMiniTelemetryDefault,
            (val: boolean) => this.commitPrefs({ pinMiniTelemetryDefault: val })
          );
        }

        ListItem() {
          this.buildSliderRow(
            this.t('settings.hud_opacity'),
            `${Math.round(this.prefs.hudIdleOpacity * 100)}%`,
            this.prefs.hudIdleOpacity,
            0.30,
            0.90,
            0.05,
            (val: number) => this.commitPrefs({ hudIdleOpacity: Number(val.toFixed(2)) })
          );
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .divider({ strokeWidth: '1px', color: VeloxColor.divider, startMargin: 16, endMargin: 16 })

      // 2. Identity & Security
      ListItem() {
        this.buildGroupHeader(this.t('settings.section_identity'));
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })

      ListItemGroup({ style: ListItemGroupStyle.CARD }) {
        ListItem() {
          Column({ space: VeloxSpacing.SM }) {
            Text(this.t('settings.device_name_label'))
              .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
              .fontColor(VeloxColor.textSecondary)
              .width('100%')

            TextInput({ placeholder: this.t('settings.device_name_label'), text: this.prefs.deviceName })
              .height(42)
              .width('100%')
              .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
              .fontColor(VeloxColor.textPrimary)
              .placeholderColor(VeloxColor.textTertiary)
              .caretColor(VeloxColor.blueAccent)
              .backgroundColor(VeloxColor.inputBg)
              .borderRadius(VeloxRadius.INPUT)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((val: string) => {
                this.commitPrefs({ deviceName: val });
              })
          }
          .width('100%')
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 14 })
        }

        ListItem() {
          Column({ space: VeloxSpacing.SM }) {
            Text(this.t('settings.custom_pin_label'))
              .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
              .fontColor(VeloxColor.textSecondary)
              .width('100%')

            Row({ space: VeloxSpacing.SM }) {
              TextInput({ placeholder: this.t('settings.custom_pin_placeholder'), text: this.customPinDraft })
                .type(InputType.Number)
                .maxLength(6)
                .height(42)
                .layoutWeight(1)
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontColor(VeloxColor.textPrimary)
                .placeholderColor(VeloxColor.textTertiary)
                .caretColor(VeloxColor.blueAccent)
                .backgroundColor(VeloxColor.inputBg)
                .borderRadius(VeloxRadius.INPUT)
                .cancelButton({ style: CancelButtonStyle.INPUT })
                .fontFeature(VeloxTypography.TABULAR_NUMS)
                .onChange((val: string) => {
                  this.customPinDraft = normalizeDigits(val).slice(0, 6);
                })

              VeloxPrimaryCapsuleButton({
                label: this.t('settings.update_pin'),
                buttonHeight: 42,
                onTap: () => {
                  this.applyCustomPin();
                }
              })
                .flexShrink(0)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 14 })
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.auto_hide_pin'),
            this.t('settings.auto_hide_pin_desc'),
            this.prefs.autoHidePin,
            (val: boolean) => this.commitPrefs({ autoHidePin: val })
          );
        }

        if (this.getTrustedDevices().length > 0) {
          ForEach(this.getTrustedDevices(), (dev: VxDiscoveredDevice) => {
            ListItem() {
              Row({ space: VeloxSpacing.SM }) {
                Column({ space: 2 }) {
                  Text(dev.name.length > 0 ? dev.name : dev.display_id)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(VeloxColor.textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(formatDeviceIdGrouped(dev.device_id))
                    .fontSize(12)
                    .fontColor(VeloxColor.textSecondary)
                    .fontFeature(VeloxTypography.TABULAR_NUMS)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                VeloxSecondaryCapsuleButton({
                  label: this.t('settings.revoke'),
                  danger: true,
                  buttonHeight: 32,
                  fontSizeVal: 12,
                  onTap: () => {
                    veloxCore.trustDevice(dev.device_id, false);
                    this.onRevokeTrustedDevice(dev.device_id);
                  }
                })
                  .flexShrink(0)
              }
              .width('100%')
              .constraintSize({ minHeight: 54 })
              .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 12, bottom: 12 })
              .alignItems(VerticalAlign.Center)
            }
          }, (dev: VxDiscoveredDevice) => dev.device_id)
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .divider({ strokeWidth: '1px', color: VeloxColor.divider, startMargin: 16, endMargin: 16 })

      // 3. Video & Decoding
      ListItem() {
        this.buildGroupHeader(this.t('settings.section_video'));
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })

      ListItemGroup({ style: ListItemGroupStyle.CARD }) {
        ListItem() {
          Column({ space: VeloxSpacing.SM }) {
            Text(this.t('settings.codec_label'))
              .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
              .fontColor(VeloxColor.textSecondary)
              .width('100%')

            VeloxSegmentControl({
              items: this.getCodecItems(),
              selectedId: this.prefs.preferredCodec,
              onSelect: (id: string) => {
                this.commitPrefs({ preferredCodec: id });
              }
            })
          }
          .width('100%')
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 14 })
        }

        ListItem() {
          this.buildSliderRow(
            this.t('settings.max_bitrate'),
            `${Math.round(this.prefs.maxBitrateMbps)} Mbps`,
            this.prefs.maxBitrateMbps,
            10,
            500,
            10,
            (val: number) => this.commitPrefs({ maxBitrateMbps: Math.round(val) })
          );
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.auto_match_res'),
            this.t('settings.auto_match_res_desc'),
            this.prefs.autoMatchResolution,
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
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.swap_cmd_ctrl'),
            this.t('settings.swap_cmd_ctrl_desc'),
            this.prefs.swapCmdCtrl,
            (val: boolean) => {
              this.commitPrefs({ swapCmdCtrl: val });
              veloxCore.setKeymapPolicy(val);
            }
          );
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.prefer_hdr'),
            this.t('settings.prefer_hdr_desc'),
            this.prefs.defaultHdrVivid,
            (val: boolean) => this.commitPrefs({ defaultHdrVivid: val })
          );
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .divider({ strokeWidth: '1px', color: VeloxColor.divider, startMargin: 16, endMargin: 16 })

      // 4. Touch & Gestures
      ListItem() {
        this.buildGroupHeader(this.t('settings.section_touch'));
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })

      ListItemGroup({ style: ListItemGroupStyle.CARD }) {
        ListItem() {
          this.buildSliderRow(
            this.t('settings.pointer_sensitivity'),
            `${this.prefs.touchConfig.sensitivity.toFixed(2)}x`,
            this.prefs.touchConfig.sensitivity,
            0.5,
            3.0,
            0.05,
            (val: number) => this.commitTouchConfig({
              sensitivity: Number(val.toFixed(2)),
              scrollSpeed: this.prefs.touchConfig.scrollSpeed,
              inertiaDecay: this.prefs.touchConfig.inertiaDecay,
              naturalScroll: this.prefs.touchConfig.naturalScroll,
              tapToClick: this.prefs.touchConfig.tapToClick
            })
          );
        }

        ListItem() {
          this.buildSliderRow(
            this.t('settings.scroll_speed'),
            `${this.prefs.touchConfig.scrollSpeed.toFixed(2)}x`,
            this.prefs.touchConfig.scrollSpeed,
            0.5,
            3.0,
            0.05,
            (val: number) => this.commitTouchConfig({
              sensitivity: this.prefs.touchConfig.sensitivity,
              scrollSpeed: Number(val.toFixed(2)),
              inertiaDecay: this.prefs.touchConfig.inertiaDecay,
              naturalScroll: this.prefs.touchConfig.naturalScroll,
              tapToClick: this.prefs.touchConfig.tapToClick
            })
          );
        }

        ListItem() {
          this.buildSliderRow(
            this.t('settings.inertia_decay'),
            `${this.prefs.touchConfig.inertiaDecay.toFixed(2)}`,
            this.prefs.touchConfig.inertiaDecay,
            0.85,
            0.98,
            0.01,
            (val: number) => this.commitTouchConfig({
              sensitivity: this.prefs.touchConfig.sensitivity,
              scrollSpeed: this.prefs.touchConfig.scrollSpeed,
              inertiaDecay: Number(val.toFixed(2)),
              naturalScroll: this.prefs.touchConfig.naturalScroll,
              tapToClick: this.prefs.touchConfig.tapToClick
            })
          );
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.natural_scroll'),
            this.t('settings.natural_scroll_desc'),
            this.prefs.touchConfig.naturalScroll,
            (val: boolean) => this.commitTouchConfig({
              sensitivity: this.prefs.touchConfig.sensitivity,
              scrollSpeed: this.prefs.touchConfig.scrollSpeed,
              inertiaDecay: this.prefs.touchConfig.inertiaDecay,
              naturalScroll: val,
              tapToClick: this.prefs.touchConfig.tapToClick
            })
          );
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.tap_to_click'),
            this.t('settings.tap_to_click_desc'),
            this.prefs.touchConfig.tapToClick,
            (val: boolean) => this.commitTouchConfig({
              sensitivity: this.prefs.touchConfig.sensitivity,
              scrollSpeed: this.prefs.touchConfig.scrollSpeed,
              inertiaDecay: this.prefs.touchConfig.inertiaDecay,
              naturalScroll: this.prefs.touchConfig.naturalScroll,
              tapToClick: val
            })
          );
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .divider({ strokeWidth: '1px', color: VeloxColor.divider, startMargin: 16, endMargin: 16 })

      // 5. Network & Diagnostics
      ListItem() {
        this.buildDiagnosticsHeader();
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })

      ListItemGroup({ style: ListItemGroupStyle.CARD }) {
        ListItem() {
          Row({ space: VeloxSpacing.SM }) {
            TextInput({ placeholder: this.t('settings.relay_placeholder'), text: this.relayDraft })
              .height(42)
              .layoutWeight(1)
              .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
              .fontColor(VeloxColor.textPrimary)
              .placeholderColor(VeloxColor.textTertiary)
              .caretColor(VeloxColor.blueAccent)
              .backgroundColor(VeloxColor.inputBg)
              .borderRadius(VeloxRadius.INPUT)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .fontFeature(VeloxTypography.TABULAR_NUMS)
              .onChange((val: string) => {
                this.relayDraft = val;
              })

            VeloxPrimaryCapsuleButton({
              label: this.t('settings.apply'),
              buttonHeight: 42,
              onTap: () => {
                this.applyRelayServer();
              }
            })
              .flexShrink(0)
          }
          .width('100%')
          .padding(VeloxSpacing.LG)
          .alignItems(VerticalAlign.Center)
        }

        ListItem() {
          Row({ space: VeloxSpacing.SM }) {
            Text(this.t('settings.diag_port'))
              .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
              .fontColor(VeloxColor.textPrimary)
              .layoutWeight(1)
            Text(`UDP :${this.prefs.hostPort}`)
              .fontSize(13)
              .fontColor(VeloxColor.textSecondary)
              .fontFeature(VeloxTypography.TABULAR_NUMS)
              .flexShrink(0)
          }
          .width('100%')
          .constraintSize({ minHeight: 48 })
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 14, bottom: 14 })
          .alignItems(VerticalAlign.Center)
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.prefer_ipv6'),
            this.t('settings.prefer_ipv6_desc'),
            this.prefs.preferIpv6,
            (val: boolean) => this.commitPrefs({ preferIpv6: val })
          );
        }

        ListItem() {
          this.buildSwitchRow(
            this.t('settings.enable_mdns'),
            this.t('settings.enable_mdns_desc'),
            this.prefs.enableMdns,
            (val: boolean) => this.commitPrefs({ enableMdns: val })
          );
        }

        ListItem() {
          Row({ space: VeloxSpacing.SM }) {
            Column({ space: 2 }) {
              Text(this.t('settings.diag_decoder'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(VeloxColor.textPrimary)
              Text(`${this.diagnostics.decoderCodec} · ${this.diagnostics.decoderColorSpace} · ${this.diagnostics.lastDecodeLatencyMs.toFixed(1)}ms`)
                .fontSize(12)
                .lineHeight(17)
                .fontColor(VeloxColor.textSecondary)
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
              .flexShrink(0)
          }
          .width('100%')
          .constraintSize({ minHeight: 54 })
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center)
        }

        ListItem() {
          Row({ space: VeloxSpacing.SM }) {
            Column({ space: 2 }) {
              Text(this.t('settings.diag_surface'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(VeloxColor.textPrimary)
              Text(`${this.diagnostics.surfaceWidth}×${this.diagnostics.surfaceHeight} · ${this.diagnostics.decoderHdrMode}`)
                .fontSize(12)
                .lineHeight(17)
                .fontColor(VeloxColor.textSecondary)
                .fontFeature(VeloxTypography.TABULAR_NUMS)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            VeloxStatusBadge({
              label: this.diagnostics.surfaceReady ? this.t('settings.diag_ready') : this.t('settings.diag_idle'),
              tone: this.diagnostics.surfaceReady ? 'success' : 'neutral',
              compact: true
            })
              .flexShrink(0)
          }
          .width('100%')
          .constraintSize({ minHeight: 54 })
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center)
        }

        ListItem() {
          Row({ space: VeloxSpacing.SM }) {
            Column({ space: 2 }) {
              Text(this.t('settings.diag_audio'))
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(VeloxColor.textPrimary)
              Text(`${this.diagnostics.audioSampleRate} Hz · ${this.diagnostics.audioChannels}ch`)
                .fontSize(12)
                .lineHeight(17)
                .fontColor(VeloxColor.textSecondary)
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
              .flexShrink(0)
          }
          .width('100%')
          .constraintSize({ minHeight: 54 })
          .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center)
        }

        ForEach(this.permissionStatuses, (perm: PermissionCheckItem) => {
          ListItem() {
            Row({ space: VeloxSpacing.SM }) {
              Text(this.t(perm.labelKey))
                .fontSize(14)
                .fontColor(VeloxColor.textPrimary)
                .layoutWeight(1)

              VeloxStatusBadge({
                label: perm.granted ? this.t('settings.perm_granted') : this.t('settings.perm_runtime'),
                tone: perm.granted ? 'success' : 'neutral',
                compact: true
              })
                .flexShrink(0)
            }
            .width('100%')
            .constraintSize({ minHeight: 48 })
            .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 12, bottom: 12 })
            .alignItems(VerticalAlign.Center)
          }
        }, (perm: PermissionCheckItem) => `${perm.name}_${perm.granted}`)
      }
      .width('100%')
      .constraintSize({ maxWidth: 760 })
      .divider({ strokeWidth: '1px', color: VeloxColor.divider, startMargin: 16, endMargin: 16 })
    }
    .width('100%')
    .height('100%')
    .alignListItem(ListItemAlign.Center)
    .padding({
      left: this.currentBreakpoint === 'sm' ? VeloxSpacing.XS : VeloxSpacing.XL,
      right: this.currentBreakpoint === 'sm' ? VeloxSpacing.XS : VeloxSpacing.XL
    })
    .contentStartOffset(VeloxSpacing.XS)
    .contentEndOffset(VeloxSpacing.XXL)
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .chainAnimation(true)
    .backgroundColor(VeloxColor.groupedBg)
  }
}
