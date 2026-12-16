import { pasteboard } from '@kit.BasicServicesKit';
import {
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  formatDeviceIdGrouped,
  normalizeDigits,
  OnlinePulseDot,
  VeloxBadgeTone,
  VeloxCircleIconButton,
  VeloxColor,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSpacing,
  VeloxStatusBadge,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import { veloxCore, VxDiscoveredDevice, VxStatus } from '@velox/core_napi';

/**
 * Native HarmonyOS Device Card with 20vp system radius, adaptive colors,
 * spring PIN prompt transition, native Menu, ClickEffect, and HoverEffect.
 */
@Component
export struct DeviceCard {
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
      this.showToast(this.t('lobby.copied_id'), 1500);
    } catch (_err) {
      this.showToast(this.t('lobby.copy_failed'), 1500);
    }
  }

  private handleWakeDevice(): void {
    if (!this.hasMacAddress() || !this.device.mac_addrs) {
      this.showToast(this.t('device.menu.wolNoMac'), 1800);
      return;
    }
    const primaryMac: string = this.device.mac_addrs[0];
    const status: number = veloxCore.sendWol(primaryMac, '', this.device.device_id);
    if (status === VxStatus.OK) {
      this.showToast(this.t('device.menu.wolSent'), 1600);
    } else {
      const err: string = veloxCore.getLastError();
      this.showToast(err.length > 0 ? err : this.t('lobby.connect_failed'), 1800);
    }
  }

  private handleConnectTap(): void {
    if (this.device.trusted) {
      this.onConnectDevice(this.device, '');
      return;
    }
    this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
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
        .contentFontColor(VeloxColor.danger)
        .onClick(() => {
          if (this.device.trusted) {
            veloxCore.trustDevice(this.device.device_id, false);
          }
          this.onRemoveDevice(this.device.device_id);
          this.showToast(this.t('device.menu.removed'), 1400);
        })
    }
  }

  build() {
    Column({ space: VeloxSpacing.MD }) {
      Row({ space: VeloxSpacing.MD }) {
        Stack({ alignContent: Alignment.Center }) {
          VeloxIcon({
            name: 'matebook',
            iconSize: 20,
            iconColor: VeloxColor.iconPrimary
          })
        }
        .width(40)
        .height(40)
        .borderRadius(VeloxRadius.SM)
        .backgroundColor(VeloxColor.inputBg)
        .clip(true)

        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(this.device.name.length > 0 ? this.device.name : this.t('lobby.device_default_name'))
              .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
              .fontWeight(FontWeight.Medium)
              .fontColor(VeloxColor.textPrimary)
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
              .fontColor(VeloxColor.textSecondary)
              .fontFeature(VeloxTypography.TABULAR_NUMS)

            Text(this.getSubtleCapabilitySummary())
              .fontSize(12)
              .fontColor(VeloxColor.textTertiary)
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
            .height(38)
            .layoutWeight(1)
            .fontSize(13.5)
            .fontColor(VeloxColor.textPrimary)
            .placeholderColor(VeloxColor.textTertiary)
            .caretColor(VeloxColor.blueAccent)
            .backgroundColor(VeloxColor.inputBg)
            .borderRadius(VeloxRadius.INPUT)
            .cancelButton({ style: CancelButtonStyle.INPUT })
            .fontFeature(VeloxTypography.TABULAR_NUMS)
            .onChange((val: string) => {
              this.pinDraft = normalizeDigits(val).slice(0, 6);
            })
            .onSubmit(() => {
              if (this.pinDraft.length === 6) {
                this.onConnectDevice(this.device, this.pinDraft);
                this.showPinPrompt = false;
              } else {
                this.showToast(this.t('lobby.pin_invalid'), 1600);
              }
            })

          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.device_connect'),
            buttonHeight: 38,
            onTap: () => {
              if (this.pinDraft.length !== 6) {
                this.showToast(this.t('lobby.pin_invalid'), 1600);
                return;
              }
              this.onConnectDevice(this.device, this.pinDraft);
              this.showPinPrompt = false;
            }
          })
        }
        .width('100%')
        .transition(VeloxMotion.expandRevealTransition())
      }

      Row({ space: VeloxSpacing.SM }) {
        Column() {
          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.device_connect'),
            fullWidth: true,
            buttonHeight: 38,
            buttonEnabled: this.device.online,
            onTap: () => {
              this.handleConnectTap();
            }
          })
        }
        .layoutWeight(1)

        VeloxCircleIconButton({
          iconName: 'folder',
          buttonSize: 38,
          iconSize: 16,
          onTap: () => {
            this.onOpenFiles(this.device);
          }
        })

        Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.NORMAL, stateEffect: true }) {
          VeloxIcon({
            name: 'more',
            iconSize: 16,
            iconColor: VeloxColor.iconPrimary
          })
        }
        .width(38)
        .height(38)
        .backgroundColor(VeloxColor.inputBg)
        .clickEffect(VeloxMotion.tactileLight())
        .hoverEffect(HoverEffect.Highlight)
        .bindMenu(this.buildMoreMenu())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(VeloxSpacing.LG)
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(VeloxColor.cardBg)
    .clip(true)
    .transition(VeloxMotion.inlineCardTransition())
    .clickEffect(VeloxMotion.tactileLight())
    .hoverEffect(HoverEffect.Highlight)
  }
}
