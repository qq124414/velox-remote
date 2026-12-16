import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  VeloxCircleIconButton,
  VeloxColor,
  VeloxEmptyState,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxSegmentControl,
  VeloxSegmentItem,
  VeloxSpacing,
  VXL
} from '@velox/design_system';
import { veloxCore, VxDiscoveredDevice, VxStatus } from '@velox/core_napi';
import { DeviceCard } from '../components/DeviceCard';

/**
 * Screen 2: Devices (设备列表).
 * Uses official ArkUI SegmentButton filter, List + chainAnimation, BounceSymbolEffect refresh,
 * and responsive GridRow layout.
 */
@Component
export struct DevicesView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop discoveredDevices: VxDiscoveredDevice[] = [];

  onConnectRequested: (peerTarget: string, verifyPin: string, peerLabel: string) => void = () => {};
  onOpenFilesForPeer: (peerName: string) => void = () => {};
  onRefreshDevices: () => void = () => {};
  onRemoveDevice: (deviceId: string) => void = () => {};

  @State private selectedFilter: string = 'all';
  @State private refreshTrigger: number = 0;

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

  private getFilterItems(): VeloxSegmentItem[] {
    return [
      { id: 'all', label: this.t('lobby.filter_all') },
      { id: 'lan', label: this.t('lobby.filter_lan') },
      { id: 'trusted', label: this.t('lobby.filter_trusted') }
    ];
  }

  private getFilteredDevices(): VxDiscoveredDevice[] {
    if (this.selectedFilter === 'lan') {
      return this.discoveredDevices.filter((d: VxDiscoveredDevice) => d.route_hint.toLowerCase() === 'lan');
    }
    if (this.selectedFilter === 'trusted') {
      return this.discoveredDevices.filter((d: VxDiscoveredDevice) => d.trusted);
    }
    return this.discoveredDevices;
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

  private handleDeviceTrustToggle(deviceId: string, trusted: boolean): void {
    const status: number = veloxCore.trustDevice(deviceId, trusted);
    if (status === VxStatus.OK) {
      this.showToast(trusted ? this.t('lobby.device_trust_added') : this.t('lobby.device_trust_removed'), 1500);
      this.onRefreshDevices();
    }
  }

  build() {
    List({ space: VeloxSpacing.MD }) {
      // Filter bar + Refresh icon button
      ListItem() {
        Row({ space: VeloxSpacing.MD }) {
          Column() {
            VeloxSegmentControl({
              items: this.getFilterItems(),
              selectedId: this.selectedFilter,
              onSelect: (id: string) => {
                this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                  this.selectedFilter = id;
                });
              }
            })
          }
          .layoutWeight(1)
          .constraintSize({ maxWidth: 360 })

          VeloxCircleIconButton({
            iconName: 'refresh',
            buttonSize: 38,
            iconSize: 16,
            effectKind: 'bounce',
            effectTrigger: this.refreshTrigger,
            onTap: () => {
              this.refreshTrigger += 1;
              this.onRefreshDevices();
            }
          })
            .flexShrink(0)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .constraintSize({ maxWidth: 960 })

      if (this.getFilteredDevices().length === 0) {
        ListItem() {
          VeloxEmptyState({
            iconName: 'devices',
            title: this.t('lobby.empty_devices_title'),
            subtitle: this.t('lobby.empty_devices_desc'),
            actionLabel: this.t('lobby.refresh_devices'),
            onAction: () => {
              this.refreshTrigger += 1;
              this.onRefreshDevices();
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
            ForEach(this.getFilteredDevices(), (device: VxDiscoveredDevice) => {
              GridCol({ span: { sm: 12, md: 6, lg: 6 } }) {
                DeviceCard({
                  device: device,
                  onConnectDevice: (peer: VxDiscoveredDevice, pin: string) => {
                    this.onConnectRequested(
                      this.resolveTargetForDevice(peer),
                      pin,
                      peer.name.length > 0 ? peer.name : peer.display_id
                    );
                  },
                  onOpenFiles: (peer: VxDiscoveredDevice) => {
                    this.onOpenFilesForPeer(peer.name.length > 0 ? peer.name : peer.display_id);
                  },
                  onToggleTrust: (deviceId: string, trusted: boolean) => {
                    this.handleDeviceTrustToggle(deviceId, trusted);
                  },
                  onRemoveDevice: (deviceId: string) => {
                    this.onRemoveDevice(deviceId);
                  }
                })
              }
            }, (device: VxDiscoveredDevice) => `${device.device_id}_${device.online}_${device.trusted}_${device.route_hint}`)
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: 960 })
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
