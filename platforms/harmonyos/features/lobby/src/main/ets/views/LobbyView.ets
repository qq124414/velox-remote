import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  formatDeviceIdGrouped,
  OnlinePulseDot,
  resolveVeloxPalette,
  VeloxBadgeTone,
  VeloxColorPalette,
  VeloxEmptyState,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSpacing,
  VeloxStatusBadge,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import {
  VxConnectionState,
  VxDiscoveredDevice,
  VxLocalIdentity
} from '@velox/core_napi';
import { HostHeroCard } from '../components/HostHeroCard';
import { QuickConnectBar } from '../components/QuickConnectBar';

/**
 * Screen 1: Remote Control (远程控制) — docs/DESIGN_SYSTEM.md §4.2.
 * Clean single-line title (no subtitle), Allow Remote Control card, Connect card,
 * and clean Nearby quick list (max 3 rows, max 1 badge per row).
 * Strictly Layer 2 (@velox/feature_lobby): imports ONLY @velox/design_system & @velox/core_napi.
 */
@Component
export struct LobbyView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop deviceName: string = 'HarmonyOS';
  @Prop autoHidePin: boolean = false;
  @Prop connectionState: number = VxConnectionState.DISCONNECTED;
  @Prop discoveredDevices: VxDiscoveredDevice[] = [];
  @Link hostReady: boolean;
  @Link identity: VxLocalIdentity;

  onConnectRequested: (peerTarget: string, verifyPin: string, peerLabel: string) => void = () => {};
  onCancelConnect: () => void = () => {};
  onLoopbackRequested: () => void = () => {};
  onRefreshDevices: () => void = () => {};
  onRemoveDevice: (deviceId: string) => void = () => {};
  onToggleHost: (enabled: boolean) => void = () => {};
  onRefreshPin: () => void = () => {};
  onSetCustomPin: (pin: string) => void = () => {};

  @State private quickTarget: string = '';
  @State private quickPin: string = '';

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private getNearbyPreview(): VxDiscoveredDevice[] {
    return this.discoveredDevices.slice(0, 3);
  }

  private resolveTargetForDevice(device: VxDiscoveredDevice): string {
    if (device.addresses.length > 0) {
      return device.addresses[0];
    }
    return device.device_id;
  }

  private getRouteLabel(routeHint: string): string {
    const r: string = routeHint.toLowerCase();
    if (r === 'lan') {
      return this.t('lobby.route_lan');
    }
    if (r === 'ipv6') {
      return this.t('lobby.route_ipv6');
    }
    if (r === 'p2p') {
      return this.t('lobby.route_p2p');
    }
    return this.t('lobby.route_relay');
  }

  private getRouteTone(routeHint: string): VeloxBadgeTone {
    const r: string = routeHint.toLowerCase();
    if (r === 'lan') {
      return 'success';
    }
    if (r === 'ipv6' || r === 'p2p') {
      return 'info';
    }
    return 'warning';
  }

  @Builder
  private buildNearbyRow(device: VxDiscoveredDevice, p: VeloxColorPalette) {
    Row({ space: VeloxSpacing.MD }) {
      Stack({ alignContent: Alignment.Center }) {
        VeloxIcon({
          name: 'matebook',
          iconSize: 17,
          iconColor: p.textPrimary
        })
      }
      .width(34)
      .height(34)
      .borderRadius(9)
      .backgroundColor(p.inputBg)

      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(device.name.length > 0 ? device.name : this.t('lobby.device_default_name'))
            .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
            .fontWeight(FontWeight.Medium)
            .fontColor(p.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          OnlinePulseDot({ online: device.online, dotSize: 7 })
        }

        Text(formatDeviceIdGrouped(device.device_id))
          .fontSize(12)
          .fontColor(p.textSecondary)
          .fontFeature(VeloxTypography.TABULAR_NUMS)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      VeloxStatusBadge({
        label: this.getRouteLabel(device.route_hint),
        tone: this.getRouteTone(device.route_hint),
        compact: true
      })

      VeloxSecondaryCapsuleButton({
        label: this.t('lobby.device_connect'),
        buttonHeight: 32,
        fontSizeVal: 12.5,
        onTap: () => {
          if (device.trusted) {
            this.onConnectRequested(
              this.resolveTargetForDevice(device),
              '',
              device.name.length > 0 ? device.name : device.display_id
            );
          } else {
            this.quickTarget = formatDeviceIdGrouped(device.device_id);
          }
        }
      })
    }
    .width('100%')
    .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: VeloxSpacing.MD, bottom: VeloxSpacing.MD })
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(p.cardBg)
    .border({ width: 0.8, color: p.cardBorder, radius: VeloxRadius.CARD })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Scroll() {
      Column({ space: VeloxSpacing.LG }) {
        // Clean Single-Line Page Heading (no preachy subtitle)
        if (this.currentBreakpoint !== 'sm') {
          Text(this.t('lobby.title'))
            .fontSize(VeloxTypography.TITLE_PAGE_SIZE)
            .fontWeight(FontWeight.Bold)
            .lineHeight(VeloxTypography.TITLE_PAGE_LINE_HEIGHT)
            .fontColor(this.getPalette().textPrimary)
            .width('100%')
        }

        if (this.currentBreakpoint === 'sm') {
          // Mobile order per DESIGN_SYSTEM.md §4.1: Connect card first, Host card below
          QuickConnectBar({
            targetText: $quickTarget,
            pinText: $quickPin,
            isConnecting: this.connectionState === VxConnectionState.CONNECTING,
            onConnect: (target: string, pin: string) => {
              this.onConnectRequested(target, pin, target);
            },
            onCancelConnect: () => {
              this.onCancelConnect();
            },
            onStartLoopback: () => {
              this.onLoopbackRequested();
            }
          })

          HostHeroCard({
            deviceName: this.deviceName,
            hostReady: $hostReady,
            identity: $identity,
            autoHidePin: this.autoHidePin,
            onToggleHost: (enabled: boolean) => {
              this.onToggleHost(enabled);
            },
            onRefreshPin: () => {
              this.onRefreshPin();
            },
            onSetCustomPin: (pin: string) => {
              this.onSetCustomPin(pin);
            }
          })
        } else {
          // Desktop/Tablet order per DESIGN_SYSTEM.md §4.1: Allow Control card first, Connect card below
          HostHeroCard({
            deviceName: this.deviceName,
            hostReady: $hostReady,
            identity: $identity,
            autoHidePin: this.autoHidePin,
            onToggleHost: (enabled: boolean) => {
              this.onToggleHost(enabled);
            },
            onRefreshPin: () => {
              this.onRefreshPin();
            },
            onSetCustomPin: (pin: string) => {
              this.onSetCustomPin(pin);
            }
          })

          QuickConnectBar({
            targetText: $quickTarget,
            pinText: $quickPin,
            isConnecting: this.connectionState === VxConnectionState.CONNECTING,
            onConnect: (target: string, pin: string) => {
              this.onConnectRequested(target, pin, target);
            },
            onCancelConnect: () => {
              this.onCancelConnect();
            },
            onStartLoopback: () => {
              this.onLoopbackRequested();
            }
          })
        }

        // Nearby Quick List
        Text(this.t('lobby.nearby_title'))
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.getPalette().textPrimary)
          .width('100%')
          .margin({ top: VeloxSpacing.XS })

        if (this.getNearbyPreview().length === 0) {
          VeloxEmptyState({
            iconName: 'devices',
            title: this.t('lobby.empty_devices_title'),
            subtitle: this.t('lobby.empty_devices_desc')
          })
        } else {
          Column({ space: VeloxSpacing.SM }) {
            ForEach(this.getNearbyPreview(), (dev: VxDiscoveredDevice) => {
              this.buildNearbyRow(dev, this.getPalette());
            }, (dev: VxDiscoveredDevice) => `${dev.device_id}_${dev.online}_${dev.route_hint}`)
          }
          .width('100%')
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 920 })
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
    .backgroundColor(this.getPalette().bgPrimary)
  }
}
