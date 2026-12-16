import { SubHeader } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  formatDeviceIdGrouped,
  OnlinePulseDot,
  VeloxBadgeTone,
  VeloxColor,
  VeloxEmptyState,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSpacing,
  VeloxStatusBadge,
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
 * Screen 1: Remote Control (远程控制).
 * Uses official HarmonyOS List + chainAnimation + EdgeEffect.Spring + SubHeader + ListItemGroup(CARD)
 * and 100% native $r('sys.color.*') / $r('sys.float.corner_radius_level*') resources.
 */
@Component
export struct LobbyView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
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

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private getNearbyPreview(): VxDiscoveredDevice[] {
    return this.discoveredDevices.slice(0, 3);
  }

  private resolveTargetForDevice(device: VxDiscoveredDevice): string {
    if (device.device_id.length > 0) {
      return device.device_id;
    }
    if (device.addresses.length > 0) {
      return device.addresses[0];
    }
    return '';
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
  private buildNearbyHeader() {
    SubHeader({
      secondaryTitle: this.t('lobby.nearby_title')
    })
  }

  @Builder
  private buildNearbyRow(device: VxDiscoveredDevice) {
    Row({ space: VeloxSpacing.MD }) {
      Stack({ alignContent: Alignment.Center }) {
        VeloxIcon({
          name: 'matebook',
          iconSize: 18,
          iconColor: VeloxColor.iconPrimary
        })
      }
      .width(38)
      .height(38)
      .borderRadius(VeloxRadius.SM)
      .backgroundColor(VeloxColor.inputBg)
      .clip(true)

      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(device.name.length > 0 ? device.name : this.t('lobby.device_default_name'))
            .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
            .fontWeight(FontWeight.Medium)
            .fontColor(VeloxColor.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          OnlinePulseDot({ online: device.online, dotSize: 7 })
        }

        Text(formatDeviceIdGrouped(device.device_id))
          .fontSize(12)
          .fontColor(VeloxColor.textSecondary)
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
    .padding({ left: VeloxSpacing.MD, right: VeloxSpacing.MD, top: VeloxSpacing.MD, bottom: VeloxSpacing.MD })
    .borderRadius(VeloxRadius.MD)
    .alignItems(VerticalAlign.Center)
    .clickEffect(VeloxMotion.tactileLight())
    .hoverEffect(HoverEffect.Highlight)
  }

  build() {
    List({ space: VeloxSpacing.MD }) {
      if (this.currentBreakpoint === 'sm') {
        ListItem() {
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
        .width('100%')
        .constraintSize({ maxWidth: 960 })

        ListItem() {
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
        }
        .width('100%')
        .constraintSize({ maxWidth: 960 })
      } else {
        ListItem() {
          GridRow({
            columns: { sm: 12, md: 12, lg: 12 },
            gutter: { x: VeloxSpacing.MD, y: VeloxSpacing.MD },
            breakpoints: {
              value: ['600vp', '840vp'],
              reference: BreakpointsReference.WindowSize
            }
          }) {
            GridCol({ span: { sm: 12, md: 12, lg: 6 } }) {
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
            }

            GridCol({ span: { sm: 12, md: 12, lg: 6 } }) {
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
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: 960 })
      }

      ListItem() {
        this.buildNearbyHeader();
      }
      .width('100%')
      .constraintSize({ maxWidth: 960 })

      if (this.getNearbyPreview().length === 0) {
        ListItem() {
          VeloxEmptyState({
            iconName: 'devices',
            title: this.t('lobby.empty_devices_title'),
            subtitle: this.t('lobby.empty_devices_desc')
          })
        }
        .width('100%')
        .constraintSize({ maxWidth: 960 })
      } else {
        ListItemGroup({ style: ListItemGroupStyle.CARD }) {
          ForEach(this.getNearbyPreview(), (dev: VxDiscoveredDevice) => {
            ListItem() {
              this.buildNearbyRow(dev);
            }
          }, (dev: VxDiscoveredDevice) => `${dev.device_id}_${dev.online}_${dev.route_hint}`)
        }
        .width('100%')
        .constraintSize({ maxWidth: 960 })
        .divider({
          strokeWidth: '1px',
          color: VeloxColor.divider,
          startMargin: 60,
          endMargin: 16
        })
      }
    }
    .width('100%')
    .height('100%')
    .alignListItem(ListItemAlign.Center)
    .contentStartOffset(VeloxSpacing.SM)
    .contentEndOffset(VeloxSpacing.XXL)
    .padding({
      left: this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XXL,
      right: this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XXL
    })
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
    .chainAnimation(true)
    .backgroundColor(VeloxColor.bgPrimary)
  }
}
