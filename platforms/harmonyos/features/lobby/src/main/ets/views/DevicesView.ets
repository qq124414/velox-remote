import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  resolveVeloxPalette,
  VeloxCircleIconButton,
  VeloxColorPalette,
  VeloxEmptyState,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxSegmentControl,
  VeloxSegmentItem,
  VeloxSpacing,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import { veloxCore, VxDiscoveredDevice, VxStatus } from '@velox/core_napi';
import { DeviceCard } from '../components/DeviceCard';

/**
 * Screen 2: Devices (设备列表) — docs/DESIGN_SYSTEM.md §4.3.
 * Clean header + SegmentControl (All / Local / Trusted) + responsive SandCard grid.
 * Strictly Layer 2 (@velox/feature_lobby).
 */
@Component
export struct DevicesView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop discoveredDevices: VxDiscoveredDevice[] = [];

  onConnectRequested: (peerTarget: string, verifyPin: string, peerLabel: string) => void = () => {};
  onOpenFilesForPeer: (peerName: string) => void = () => {};
  onRefreshDevices: () => void = () => {};
  onRemoveDevice: (deviceId: string) => void = () => {};

  @State private selectedFilter: string = 'all';
  @State private refreshSpin: number = 0;

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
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
    if (device.addresses.length > 0) {
      return device.addresses[0];
    }
    return device.device_id;
  }

  private handleDeviceTrustToggle(deviceId: string, trusted: boolean): void {
    const status: number = veloxCore.trustDevice(deviceId, trusted);
    if (status === VxStatus.OK) {
      promptAction.showToast({
        message: trusted ? this.t('lobby.device_trust_added') : this.t('lobby.device_trust_removed'),
        duration: 1500
      });
      this.onRefreshDevices();
    }
  }

  build() {
    Scroll() {
      Column({ space: VeloxSpacing.LG }) {
        // Header Row + Circular Refresh Button
        Row() {
          Text(this.t('lobby.devices_title'))
            .fontSize(VeloxTypography.TITLE_PAGE_SIZE)
            .fontWeight(FontWeight.Bold)
            .lineHeight(VeloxTypography.TITLE_PAGE_LINE_HEIGHT)
            .fontColor(this.getPalette().textPrimary)
            .layoutWeight(1)

          VeloxCircleIconButton({
            iconName: 'refresh',
            buttonSize: 36,
            iconSize: 16,
            rotationAngle: this.refreshSpin,
            onTap: () => {
              animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                this.refreshSpin += 360;
              });
              this.onRefreshDevices();
            }
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // Pill SegmentControl Filter
        Row() {
          VeloxSegmentControl({
            items: this.getFilterItems(),
            selectedId: this.selectedFilter,
            onSelect: (id: string) => {
              this.selectedFilter = id;
            }
          })
        }
        .width(this.currentBreakpoint === 'sm' ? '100%' : 320)
        .alignSelf(ItemAlign.Start)

        if (this.getFilteredDevices().length === 0) {
          VeloxEmptyState({
            iconName: 'devices',
            title: this.t('lobby.empty_devices_title'),
            subtitle: this.t('lobby.empty_devices_desc'),
            actionLabel: this.t('lobby.refresh_devices'),
            onAction: () => {
              this.onRefreshDevices();
            }
          })
        } else {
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
