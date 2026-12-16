import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  formatDeviceIdGrouped,
  normalizeDigits,
  OnlinePulseDot,
  resolveVeloxPalette,
  VeloxBadgeTone,
  VeloxCircleIconButton,
  VeloxColorPalette,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSpacing,
  VeloxStatusBadge,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import { veloxCore, VxDiscoveredDevice, VxStatus } from '@velox/core_napi';

/**
 * Clean Sand Device Card (docs/DESIGN_SYSTEM.md §4.3 & §7.3 A).
 * Card face stays minimal (max 1 soft StatusBadge, plain 4K · 120Hz hint);
 * trailing overflow menu houses Wake-on-LAN (sendWol), Trust/Revoke, Files, Copy ID, and Remove.
 */
@Component
export struct DeviceCard {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop device: VxDiscoveredDevice = {
    device_id: '',
    display_id: '',
    name: '',
    os: 'windows',
    addresses: [],
    port: 47989,
    route_hint: 'lan',
    online: false,
    trusted: false,
    capabilities: {
      max_width: 1920,
      max_height: 1080,
      max_hz: 60,
      hevc: true,
      av1: false,
      yuv444: false,
      hdr: false
    },
    mac_addrs: [],
    last_seen_unix_ms: 0
  };

  onConnectDevice: (device: VxDiscoveredDevice, pin: string) => void = () => {};
  onOpenFiles: (device: VxDiscoveredDevice) => void = () => {};
  onToggleTrust: (deviceId: string, trusted: boolean) => void = () => {};
  onRemoveDevice: (deviceId: string) => void = () => {};

  @State private showPinPrompt: boolean = false;
  @State private pinDraft: string = '';

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private hasMacAddress(): boolean {
    return this.device.mac_addrs !== undefined && this.device.mac_addrs.length > 0;
  }

  private getSingleBadgeLabel(): string {
    if (this.device.trusted) {
      return this.t('lobby.device_trusted');
    }
    const route: string = this.device.route_hint.toLowerCase();
    if (route === 'lan') {
      return this.t('lobby.route_lan');
    }
    if (route === 'ipv6') {
      return this.t('lobby.route_ipv6');
    }
    if (route === 'p2p') {
      return this.t('lobby.route_p2p');
    }
    return this.t('lobby.route_relay');
  }

  private getSingleBadgeTone(): VeloxBadgeTone {
    if (this.device.trusted) {
      return 'info';
    }
    const route: string = this.device.route_hint.toLowerCase();
    if (route === 'lan') {
      return 'success';
    }
    if (route === 'ipv6' || route === 'p2p') {
      return 'info';
    }
    return 'warning';
  }

  private getSubtleCapabilitySummary(): string {
    const w: number = this.device.capabilities.max_width;
    const hz: number = this.device.capabilities.max_hz;
    const res: string = w >= 3840 ? '4K' : (w >= 2560 ? '2K' : '1080P');
    return `${res} · ${hz}Hz`;
  }

  private copyPeerId(): void {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN,
        normalizeDigits(this.device.device_id)
      );
      pasteboard.getSystemPasteboard().setDataSync(data);
      promptAction.showToast({ message: this.t('lobby.copied_id'), duration: 1500 });
    } catch (_err) {
      promptAction.showToast({ message: this.t('lobby.copy_failed'), duration: 1500 });
    }
  }

  private handleWakeDevice(): void {
    if (!this.hasMacAddress() || !this.device.mac_addrs) {
      promptAction.showToast({ message: this.t('device.menu.wolNoMac'), duration: 1800 });
      return;
    }
    const primaryMac: string = this.device.mac_addrs[0];
    const status: number = veloxCore.sendWol(primaryMac, '', this.device.device_id);
    if (status === VxStatus.OK) {
      promptAction.showToast({ message: this.t('device.menu.wolSent'), duration: 1600 });
    } else {
      const err: string = veloxCore.getLastError();
      promptAction.showToast({ message: err.length > 0 ? err : this.t('lobby.connect_failed'), duration: 1800 });
    }
  }

  private handleConnectTap(): void {
    if (this.device.trusted) {
      this.onConnectDevice(this.device, '');
      return;
    }
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.showPinPrompt = !this.showPinPrompt;
    });
  }

  @Builder
  private buildMoreMenu() {
    Menu() {
      if (this.hasMacAddress()) {
        MenuItem({ content: this.t('device.menu.wol') })
          .onClick(() => {
            this.handleWakeDevice();
          })
      }
      MenuItem({ content: this.device.trusted ? this.t('device.menu.untrust') : this.t('device.menu.trust') })
        .onClick(() => {
          this.onToggleTrust(this.device.device_id, !this.device.trusted);
        })
      MenuItem({ content: this.t('lobby.device_send_file') })
        .onClick(() => {
          this.onOpenFiles(this.device);
        })
      MenuItem({ content: this.t('lobby.device_copy_id') })
        .onClick(() => {
          this.copyPeerId();
        })
      MenuItem({ content: this.t('device.menu.remove') })
        .contentFontColor(this.getPalette().danger)
        .onClick(() => {
          if (this.device.trusted) {
            veloxCore.trustDevice(this.device.device_id, false);
          }
          this.onRemoveDevice(this.device.device_id);
          promptAction.showToast({ message: this.t('device.menu.removed'), duration: 1400 });
        })
    }
  }

  build() {
    Column({ space: VeloxSpacing.MD }) {
      // Top Row: 36vp OS icon + Hostname + Online dot + max 1 soft StatusBadge
      Row({ space: VeloxSpacing.MD }) {
        Stack({ alignContent: Alignment.Center }) {
          VeloxIcon({
            name: 'matebook',
            iconSize: 18,
            iconColor: this.getPalette().textPrimary
          })
        }
        .width(36)
        .height(36)
        .borderRadius(10)
        .backgroundColor(this.getPalette().inputBg)

        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(this.device.name.length > 0 ? this.device.name : this.t('lobby.device_default_name'))
              .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)

            OnlinePulseDot({ online: this.device.online, dotSize: 8 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row({ space: VeloxSpacing.SM }) {
            Text(formatDeviceIdGrouped(this.device.device_id))
              .fontSize(13)
              .fontColor(this.getPalette().textSecondary)
              .fontFeature(VeloxTypography.TABULAR_NUMS)

            Text(this.getSubtleCapabilitySummary())
              .fontSize(12)
              .fontColor(this.getPalette().textTertiary)
              .fontFeature(VeloxTypography.TABULAR_NUMS)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        VeloxStatusBadge({
          label: this.getSingleBadgeLabel(),
          tone: this.getSingleBadgeTone(),
          compact: true
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.showPinPrompt) {
        Row({ space: VeloxSpacing.SM }) {
          TextInput({ placeholder: this.t('lobby.pin_placeholder'), text: this.pinDraft })
            .type(InputType.Number)
            .maxLength(6)
            .height(36)
            .layoutWeight(1)
            .fontSize(13)
            .fontColor(this.getPalette().textPrimary)
            .placeholderColor(this.getPalette().textTertiary)
            .backgroundColor(this.getPalette().inputBg)
            .borderRadius(10)
            .fontFeature(VeloxTypography.TABULAR_NUMS)
            .onChange((val: string) => {
              this.pinDraft = normalizeDigits(val).slice(0, 6);
            })
            .onSubmit(() => {
              if (this.pinDraft.length === 6) {
                this.onConnectDevice(this.device, this.pinDraft);
                this.showPinPrompt = false;
              }
            })

          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.device_connect'),
            buttonHeight: 36,
            onTap: () => {
              this.onConnectDevice(this.device, this.pinDraft);
              this.showPinPrompt = false;
            }
          })
        }
        .width('100%')
        .transition(VeloxMotion.expandRevealTransition())
      }

      // Bottom Row: Compact PrimaryCapsuleButton + 2 CircleIconButtons (Files, More)
      Row({ space: VeloxSpacing.SM }) {
        Column() {
          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.device_connect'),
            fullWidth: true,
            buttonHeight: 36,
            buttonEnabled: this.device.online,
            onTap: () => {
              this.handleConnectTap();
            }
          })
        }
        .layoutWeight(1)

        VeloxCircleIconButton({
          iconName: 'folder',
          buttonSize: 36,
          iconSize: 16,
          onTap: () => {
            this.onOpenFiles(this.device);
          }
        })

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          VeloxIcon({
            name: 'more',
            iconSize: 16,
            iconColor: this.getPalette().textPrimary
          })
        }
        .width(36)
        .height(36)
        .backgroundColor(this.getPalette().cardBg)
        .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.PILL })
        .clickEffect(VeloxMotion.tactileLight())
        .bindMenu(this.buildMoreMenu())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(VeloxSpacing.LG)
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(this.getPalette().cardBg)
    .border({
      width: 0.8,
      color: this.getPalette().cardBorder,
      radius: VeloxRadius.CARD
    })
    .clickEffect(VeloxMotion.tactileLight())
  }
}
