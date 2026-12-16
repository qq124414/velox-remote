import { SymbolGlyphModifier } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  BreakpointSystem,
  formatDeviceIdGrouped,
  formatPinGrouped,
  OnlinePulseDot,
  resolveVeloxSymbol,
  VeloxColor,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxLogoMark,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSpacing,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import {
  createEmptyTelemetrySnapshot,
  veloxCore,
  VxConnectionState,
  VxDiscoveredDevice,
  VxLocalIdentity,
  VxSessionEvent,
  VxStatus,
  VxTelemetrySnapshot,
  VxTransferRecord
} from '@velox/core_napi';
import { DevicesView, LobbyView } from '@velox/feature_lobby';
import { StreamView } from '@velox/feature_stream';
import { FileTransferRecord, FileTransferView } from '@velox/feature_files';
import { SettingsView, VeloxUserPreferences } from '@velox/feature_settings';
import {
  APP_STORAGE_BOTTOM_AVOID_VP,
  APP_STORAGE_DEVICE_NAME,
  APP_STORAGE_RECEIVE_DIR,
  APP_STORAGE_TOP_AVOID_VP,
  APP_STORAGE_TRANSFER_ACTIVE,
  entryWindowController
} from '../entryability/EntryAbility';

interface NavTabItem {
  index: number;
  labelKey: string;
  iconName: string;
}

const NAV_TABS: NavTabItem[] = [
  { index: 0, labelKey: 'nav.remote', iconName: 'remote' },
  { index: 1, labelKey: 'nav.devices', iconName: 'devices' },
  { index: 2, labelKey: 'nav.files', iconName: 'files' },
  { index: 3, labelKey: 'nav.settings', iconName: 'settings' }
];

/**
 * Layer 3 Official HarmonyOS Native Product Shell (products/default/src/main/ets/pages/Index.ets).
 *   - sm (<600vp Phone): Official Tabs + BottomTabBarStyle(TabBarSymbol + BounceSymbolEffect)
 *     + BarBlur + Official Navigation(Free large-to-mini scroll title animation)
 *   - md/lg (>=600vp Foldable/Tablet/PC): Official SideBarContainer + Navigation
 *   - Streaming Canvas: Official bindContentCover modal transition + WithTheme(ThemeColorMode.DARK)
 *   - Zero manual color palettes; 100% reactive $r('sys.color.*') Light/Dark switching.
 */
@Entry
@Component
struct Index {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';
  @StorageProp(APP_STORAGE_TOP_AVOID_VP) topAvoidVp: number = 0;
  @StorageProp(APP_STORAGE_BOTTOM_AVOID_VP) bottomAvoidVp: number = 0;
  @StorageProp(APP_STORAGE_RECEIVE_DIR) receiveDir: string = '';
  @StorageProp(APP_STORAGE_DEVICE_NAME) storedDeviceName: string = 'HarmonyOS';

  @State private selectedTab: number = 0;
  @State private showingStreamCanvas: boolean = false;
  @State private hostReady: boolean = false;
  @State private activePeerLabel: string = '';
  @State private connectionState: number = VxConnectionState.DISCONNECTED;
  @State private telemetry: VxTelemetrySnapshot = createEmptyTelemetrySnapshot();
  @State private discoveredDevices: VxDiscoveredDevice[] = [];
  @State private removedDeviceIds: string[] = [];
  @State private transfers: FileTransferRecord[] = [];
  @State private navTriggerCount: number = 0;

  @State private identity: VxLocalIdentity = {
    status: VxStatus.ERR_NOT_CONNECTED,
    deviceId: '',
    displayId: '--- --- ---',
    verifyPin: '',
    displayPin: '--- ---'
  };

  @State private prefs: VeloxUserPreferences = {
    deviceName: 'HarmonyOS',
    autoHidePin: false,
    pinMiniTelemetryDefault: false,
    hudIdleOpacity: 0.55,
    preferredCodec: 'hevc',
    defaultPreset: 'native',
    maxBitrateMbps: 120,
    autoMatchResolution: true,
    swapCmdCtrl: true,
    defaultHdrVivid: true,
    hostPort: 47989,
    relayServer: '',
    preferIpv6: true,
    enableMdns: true,
    touchConfig: {
      sensitivity: 1.2,
      scrollSpeed: 1.0,
      inertiaDecay: 0.93,
      naturalScroll: true,
      tapToClick: true
    }
  };

  private readonly breakpointSystem: BreakpointSystem = new BreakpointSystem();
  private readonly tabsController: TabsController = new TabsController();
  private readonly navPathStack: NavPathStack = new NavPathStack();
  private pollTimerId: number = -1;
  private downloadSeq: number = 0;

  aboutToAppear(): void {
    this.breakpointSystem.register();
    if (this.storedDeviceName.length > 0) {
      this.prefs.deviceName = this.storedDeviceName;
    }
    this.loadLocalIdentity();
    veloxCore.setTouchConfig(this.prefs.touchConfig);
    veloxCore.setKeymapPolicy(this.prefs.swapCmdCtrl);
    veloxCore.setReconnectPolicy(true, 30000);
    veloxCore.setCapabilities({
      supportsYuv444: false,
      supportsAv1: true,
      supportsHdr: this.prefs.defaultHdrVivid,
      autoMatchResolution: this.prefs.autoMatchResolution,
      viewOnly: false
    });
    this.startEnginePoller();
  }

  aboutToDisappear(): void {
    this.stopEnginePoller();
    this.breakpointSystem.unregister();
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private showToast(message: string, duration: number = 1800): void {
    try {
      this.getUIContext().getPromptAction().showToast({
        message: message,
        duration: duration
      });
    } catch (_err) {
      // Ignore in previewer
    }
  }

  private loadLocalIdentity(): void {
    if (!veloxCore.isInitialized()) {
      return;
    }
    const id: VxLocalIdentity = veloxCore.getLocalIdentity();
    if (id.status === VxStatus.OK) {
      this.identity = id;
    }
  }

  private startEnginePoller(): void {
    this.pollEngineTick();
    this.pollTimerId = setInterval(() => {
      this.pollEngineTick();
    }, 500);
  }

  private stopEnginePoller(): void {
    if (this.pollTimerId !== -1) {
      clearInterval(this.pollTimerId);
      this.pollTimerId = -1;
    }
  }

  private pollEngineTick(): void {
    if (!veloxCore.isInitialized()) {
      return;
    }
    if (this.identity.deviceId.length === 0) {
      this.loadLocalIdentity();
    }

    const polled: VxDiscoveredDevice[] = veloxCore.pollDevices();
    this.discoveredDevices = this.removedDeviceIds.length > 0
      ? polled.filter((d: VxDiscoveredDevice) => !this.removedDeviceIds.includes(d.device_id))
      : polled;

    const snap: VxTelemetrySnapshot = veloxCore.getTelemetry();
    this.telemetry = snap;
    this.connectionState = snap.connectionState;

    const events: VxSessionEvent[] = veloxCore.pollEvents();
    for (let i: number = 0; i < events.length; i++) {
      this.processSessionEvent(events[i]);
    }

    const activeSyncList: VxTransferRecord[] = veloxCore.syncPollTransfers();
    const hasActiveTransfer: boolean =
      activeSyncList.some((r: VxTransferRecord) => r.state === 'running' || r.state === 'queued') ||
      this.transfers.some((item: FileTransferRecord) => item.state === 'transferring');
    AppStorage.setOrCreate<boolean>(APP_STORAGE_TRANSFER_ACTIVE, hasActiveTransfer);
  }

  private processSessionEvent(evt: VxSessionEvent): void {
    if (evt.type === 'connection_changed') {
      const nextState: number = evt.state ?? VxConnectionState.DISCONNECTED;
      this.connectionState = nextState;
      if (nextState >= VxConnectionState.CONNECTED_LAN) {
        if (evt.peer_id && evt.peer_id.length > 0 && this.activePeerLabel.length === 0) {
          this.activePeerLabel = formatDeviceIdGrouped(evt.peer_id);
        }
        this.enterStreamCanvas();
      } else if (nextState === VxConnectionState.DISCONNECTED && this.showingStreamCanvas) {
        this.exitStreamCanvas();
      }
    } else if (evt.type === 'file_received') {
      this.downloadSeq += 1;
      const rec: FileTransferRecord = {
        id: `dl_${evt.timestamp_ms}_${this.downloadSeq}`,
        filename: evt.filename ?? 'received.bin',
        path: evt.path ?? this.receiveDir,
        bytes: evt.bytes ?? 0,
        direction: 'download',
        state: evt.blake3_ok === false ? 'failed' : 'verified',
        progress: 1.0,
        mbps: evt.mbps ?? 0,
        blake3Ok: evt.blake3_ok !== false,
        timestampMs: evt.timestamp_ms
      };
      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.transfers = [rec, ...this.transfers];
      });
      this.showToast(
        rec.blake3Ok ? `${this.t('files.received_ok')}: ${rec.filename}` : `${this.t('files.received_bad')}: ${rec.filename}`,
        2000
      );
    } else if (evt.type === 'file_sent') {
      const sentName: string = evt.filename ?? '';
      let matched: boolean = false;
      const updatedList: FileTransferRecord[] = this.transfers.map((item: FileTransferRecord) => {
        if (!matched && item.direction === 'upload' && item.state === 'transferring' &&
          (sentName.length === 0 || item.filename === sentName)) {
          matched = true;
          return {
            id: item.id,
            filename: item.filename,
            path: item.path,
            bytes: evt.bytes ?? item.bytes,
            direction: 'upload',
            state: evt.blake3_ok === false ? 'failed' : 'verified',
            progress: 1.0,
            mbps: evt.mbps ?? item.mbps,
            blake3Ok: evt.blake3_ok !== false,
            timestampMs: evt.timestamp_ms
          } as FileTransferRecord;
        }
        return item;
      });
      this.transfers = updatedList;
    } else if (evt.type === 'error') {
      this.showToast(
        evt.message && evt.message.length > 0 ? evt.message : this.t('lobby.connect_failed'),
        2000
      );
    }
  }

  private enterStreamCanvas(): void {
    this.showingStreamCanvas = true;
    entryWindowController.setStreamingImmersive(true);
  }

  private exitStreamCanvas(): void {
    this.showingStreamCanvas = false;
    entryWindowController.setStreamingImmersive(false);
  }

  private handleConnect(peerTarget: string, verifyPin: string, peerLabel: string): void {
    this.activePeerLabel = peerLabel;
    this.connectionState = VxConnectionState.CONNECTING;
    veloxCore.setCapabilities({
      supportsYuv444: false,
      supportsAv1: true,
      supportsHdr: this.prefs.defaultHdrVivid,
      autoMatchResolution: this.prefs.autoMatchResolution,
      viewOnly: false
    });
    veloxCore.setReconnectPolicy(true, 30000);
    veloxCore.setKeymapPolicy(this.prefs.swapCmdCtrl);
    const status: number = veloxCore.connect(peerTarget, verifyPin);
    if (status === VxStatus.OK) {
      this.enterStreamCanvas();
    } else {
      this.connectionState = VxConnectionState.DISCONNECTED;
      const err: string = veloxCore.getLastError();
      this.showToast(err.length > 0 ? err : this.t('lobby.connect_failed'), 2000);
    }
  }

  private handleStartLoopback(): void {
    this.activePeerLabel = this.t('lobby.loopback_label');
    this.connectionState = VxConnectionState.CONNECTING;
    const status: number = veloxCore.startLoopback(1920, 1080, 60);
    if (status === VxStatus.OK) {
      this.enterStreamCanvas();
    } else {
      this.connectionState = VxConnectionState.DISCONNECTED;
      const err: string = veloxCore.getLastError();
      this.showToast(err.length > 0 ? err : this.t('lobby.connect_failed'), 2000);
    }
  }

  private handleDisconnect(): void {
    veloxCore.disconnect();
    this.connectionState = VxConnectionState.DISCONNECTED;
    this.activePeerLabel = '';
    this.exitStreamCanvas();
  }

  private handleToggleHost(enabled: boolean): void {
    if (enabled) {
      const status: number = veloxCore.startHost(this.prefs.hostPort);
      if (status === VxStatus.OK) {
        this.hostReady = true;
        this.showToast(this.t('lobby.host_started'), 1500);
      } else {
        this.hostReady = false;
        this.showToast(veloxCore.getLastError() || this.t('lobby.host_start_failed'), 1800);
      }
    } else {
      veloxCore.stopHost();
      this.hostReady = false;
    }
  }

  private switchTab(index: number): void {
    this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.selectedTab = index;
      this.navTriggerCount += 1;
    });
    if (this.currentBreakpoint === 'sm') {
      this.tabsController.changeIndex(index);
    }
  }

  private buildOfficialTabBarStyle(item: NavTabItem): BottomTabBarStyle {
    const iconRes: Resource = resolveVeloxSymbol(item.iconName);
    const symbol: TabBarSymbol = {
      normal: new SymbolGlyphModifier(iconRes)
        .fontColor([VeloxColor.iconSecondary])
        .fontSize(24),
      selected: new SymbolGlyphModifier(iconRes)
        .fontColor([VeloxColor.iconEmphasize])
        .fontSize(24)
        .symbolEffect(VeloxMotion.symbolBounce(), true)
    };
    return BottomTabBarStyle.of(symbol, this.t(item.labelKey))
      .labelStyle({
        unselectedColor: VeloxColor.textSecondary,
        selectedColor: VeloxColor.accent,
        font: { size: 10, weight: FontWeight.Medium }
      });
  }

  @Builder
  private buildNavStatusPill() {
    Row() {
      Row({ space: 6 }) {
        OnlinePulseDot({ online: this.hostReady, dotSize: 7 })
        Text(this.hostReady ? this.t('lobby.host_ready') : this.t('lobby.host_standby'))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.hostReady ? VeloxColor.success : VeloxColor.textSecondary)
          .maxLines(1)
      }
      .height(30)
      .padding({ left: 10, right: 12 })
      .borderRadius(VeloxRadius.PILL)
      .backgroundColor(this.hostReady ? VeloxColor.successSoft : VeloxColor.inputBg)
      .clip(true)
      .alignItems(VerticalAlign.Center)
      .animation({ curve: VeloxMotion.SNAPPY })
    }
    .height(56)
    .padding({ right: VeloxSpacing.LG })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildFeatureContent(tabIndex: number) {
    if (tabIndex === 0) {
      LobbyView({
        deviceName: this.prefs.deviceName,
        autoHidePin: this.prefs.autoHidePin,
        connectionState: this.connectionState,
        discoveredDevices: this.discoveredDevices,
        hostReady: $hostReady,
        identity: $identity,
        onConnectRequested: (target: string, pin: string, label: string) => {
          this.handleConnect(target, pin, label);
        },
        onCancelConnect: () => {
          this.handleDisconnect();
        },
        onLoopbackRequested: () => {
          this.handleStartLoopback();
        },
        onRefreshDevices: () => {
          const polled: VxDiscoveredDevice[] = veloxCore.pollDevices();
          this.discoveredDevices = this.removedDeviceIds.length > 0
            ? polled.filter((d: VxDiscoveredDevice) => !this.removedDeviceIds.includes(d.device_id))
            : polled;
        },
        onRemoveDevice: (deviceId: string) => {
          if (!this.removedDeviceIds.includes(deviceId)) {
            this.removedDeviceIds = [...this.removedDeviceIds, deviceId];
          }
          this.discoveredDevices = this.discoveredDevices.filter(
            (d: VxDiscoveredDevice) => d.device_id !== deviceId
          );
        },
        onToggleHost: (enabled: boolean) => {
          this.handleToggleHost(enabled);
        },
        onRefreshPin: () => {
          const updated: VxLocalIdentity = veloxCore.refreshVerifyPin();
          if (updated.status === VxStatus.OK) {
            this.identity = updated;
          }
        },
        onSetCustomPin: (pin: string) => {
          this.identity = {
            status: VxStatus.OK,
            deviceId: this.identity.deviceId,
            displayId: this.identity.displayId,
            verifyPin: pin,
            displayPin: formatPinGrouped(pin)
          };
        }
      })
    } else if (tabIndex === 1) {
      DevicesView({
        discoveredDevices: this.discoveredDevices,
        onConnectRequested: (target: string, pin: string, label: string) => {
          this.handleConnect(target, pin, label);
        },
        onOpenFilesForPeer: (peerName: string) => {
          if (peerName.length > 0) {
            this.activePeerLabel = peerName;
          }
          this.switchTab(2);
        },
        onRefreshDevices: () => {
          const polled: VxDiscoveredDevice[] = veloxCore.pollDevices();
          this.discoveredDevices = this.removedDeviceIds.length > 0
            ? polled.filter((d: VxDiscoveredDevice) => !this.removedDeviceIds.includes(d.device_id))
            : polled;
        },
        onRemoveDevice: (deviceId: string) => {
          if (!this.removedDeviceIds.includes(deviceId)) {
            this.removedDeviceIds = [...this.removedDeviceIds, deviceId];
          }
          this.discoveredDevices = this.discoveredDevices.filter(
            (d: VxDiscoveredDevice) => d.device_id !== deviceId
          );
        }
      })
    } else if (tabIndex === 2) {
      FileTransferView({
        activePeerLabel: this.activePeerLabel,
        receiveDir: this.receiveDir,
        telemetry: this.telemetry,
        transfers: $transfers,
        onChangeReceiveDir: (newDir: string) => {
          AppStorage.setOrCreate<string>(APP_STORAGE_RECEIVE_DIR, newDir);
        }
      })
    } else {
      SettingsView({
        prefs: $prefs,
        discoveredDevices: this.discoveredDevices,
        onPreferencesUpdated: (nextPrefs: VeloxUserPreferences) => {
          this.prefs = nextPrefs;
        },
        onThemeModeChanged: (mode: VeloxThemeMode) => {
          entryWindowController.applyThemeMode(mode);
        },
        onCustomPinUpdated: (newPin: string) => {
          this.identity = {
            status: VxStatus.OK,
            deviceId: this.identity.deviceId,
            displayId: this.identity.displayId,
            verifyPin: newPin,
            displayPin: formatPinGrouped(newPin)
          };
        },
        onRevokeTrustedDevice: () => {
          this.discoveredDevices = veloxCore.pollDevices();
        }
      })
    }
  }

  @Builder
  private buildReturnToStreamBanner() {
    if (this.connectionState >= VxConnectionState.CONNECTED_LAN && !this.showingStreamCanvas) {
      Row({ space: VeloxSpacing.SM }) {
        OnlinePulseDot({ online: true, dotSize: 7 })
        Text(this.activePeerLabel.length > 0 ? this.activePeerLabel : this.t('lobby.active_stream'))
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .layoutWeight(1)
        VeloxPrimaryCapsuleButton({
          label: this.t('lobby.return_stream'),
          buttonHeight: 32,
          onTap: () => {
            this.enterStreamCanvas();
          }
        })
      }
      .width('100%')
      .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.MD, top: 8, bottom: 8 })
      .borderRadius(VeloxRadius.CARD)
      .backgroundColor(VeloxColor.blueTint)
      .clip(true)
      .transition(VeloxMotion.expandRevealTransition())
    }
  }

  @Builder
  private buildPhoneTabNavigation(tabIndex: number) {
    Column() {
      Navigation() {
        Column() {
          if (this.connectionState >= VxConnectionState.CONNECTED_LAN && !this.showingStreamCanvas) {
            Column() {
              this.buildReturnToStreamBanner();
            }
            .width('100%')
            .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: VeloxSpacing.XS, bottom: VeloxSpacing.XS })
          }
          Column() {
            this.buildFeatureContent(tabIndex);
          }
          .layoutWeight(1)
          .width('100%')
        }
        .width('100%')
        .height('100%')
      }
      .title(this.t(NAV_TABS[tabIndex].labelKey), {
        barStyle: BarStyle.STANDARD,
        backgroundBlurStyle: BlurStyle.COMPONENT_THICK
      })
      .titleMode(NavigationTitleMode.Free)
      .hideBackButton(true)
      .menus(this.buildNavStatusPill())
      .mode(NavigationMode.Stack)
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(VeloxColor.bgPrimary)
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.topAvoidVp })
    .backgroundColor(VeloxColor.bgPrimary)
  }

  @Builder
  private buildPhoneShell() {
    Tabs({ barPosition: BarPosition.End, index: this.selectedTab, controller: this.tabsController }) {
      TabContent() {
        this.buildPhoneTabNavigation(0);
      }
      .tabBar(this.buildOfficialTabBarStyle(NAV_TABS[0]))

      TabContent() {
        this.buildPhoneTabNavigation(1);
      }
      .tabBar(this.buildOfficialTabBarStyle(NAV_TABS[1]))

      TabContent() {
        this.buildPhoneTabNavigation(2);
      }
      .tabBar(this.buildOfficialTabBarStyle(NAV_TABS[2]))

      TabContent() {
        this.buildPhoneTabNavigation(3);
      }
      .tabBar(this.buildOfficialTabBarStyle(NAV_TABS[3]))
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: this.bottomAvoidVp })
    .barOverlap(false)
    .barBackgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .animationMode(AnimationMode.CONTENT_FIRST)
    .animationDuration(260)
    .scrollable(true)
    .divider({ strokeWidth: '1px', color: VeloxColor.divider })
    .backgroundColor(VeloxColor.bgPrimary)
    .onChange((idx: number) => {
      this.selectedTab = idx;
    })
  }

  @Builder
  private buildRailShell() {
    SideBarContainer(SideBarContainerType.Embed) {
      // Official HarmonyOS SideBar Rail (md: 76vp, lg: 220vp)
      Column({ space: 6 }) {
        Row({ space: VeloxSpacing.SM }) {
          VeloxLogoMark({ logoSize: 32 })

          if (this.currentBreakpoint === 'lg') {
            Text(this.t('app.name'))
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(VeloxColor.textPrimary)
          }
        }
        .width('100%')
        .justifyContent(this.currentBreakpoint === 'lg' ? FlexAlign.Start : FlexAlign.Center)
        .padding({
          top: this.topAvoidVp + VeloxSpacing.MD,
          bottom: VeloxSpacing.LG,
          left: this.currentBreakpoint === 'lg' ? VeloxSpacing.SM : 0,
          right: this.currentBreakpoint === 'lg' ? VeloxSpacing.SM : 0
        })

        ForEach(NAV_TABS, (item: NavTabItem) => {
          Row({ space: VeloxSpacing.MD }) {
            VeloxIcon({
              name: item.iconName,
              iconSize: 20,
              iconColor: this.selectedTab === item.index ? VeloxColor.iconEmphasize : VeloxColor.iconSecondary,
              iconWeight: this.selectedTab === item.index ? FontWeight.Medium : FontWeight.Regular,
              effectKind: this.selectedTab === item.index ? 'bounce' : 'none',
              effectTrigger: this.selectedTab === item.index ? this.navTriggerCount : -1
            })

            if (this.currentBreakpoint === 'lg') {
              Text(this.t(item.labelKey))
                .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                .fontWeight(this.selectedTab === item.index ? FontWeight.Medium : FontWeight.Regular)
                .fontColor(this.selectedTab === item.index ? VeloxColor.accent : VeloxColor.textSecondary)
            }
          }
          .width(this.currentBreakpoint === 'lg' ? '100%' : 48)
          .height(44)
          .justifyContent(this.currentBreakpoint === 'lg' ? FlexAlign.Start : FlexAlign.Center)
          .padding({ left: this.currentBreakpoint === 'lg' ? VeloxSpacing.MD : 0 })
          .borderRadius(VeloxRadius.MD)
          .backgroundColor(this.selectedTab === item.index ? VeloxColor.blueTint : Color.Transparent)
          .clip(true)
          .animation({ curve: VeloxMotion.SNAPPY })
          .clickEffect(VeloxMotion.tactileLight())
          .hoverEffect(HoverEffect.Highlight)
          .onClick(() => {
            this.switchTab(item.index);
          })
        }, (item: NavTabItem) => `${item.index}`)

        Blank()

        Divider()
          .color(VeloxColor.divider)
          .strokeWidth('1px')
          .margin({ bottom: VeloxSpacing.SM })

        Row({ space: 8 }) {
          OnlinePulseDot({ online: this.hostReady, dotSize: 8 })
          if (this.currentBreakpoint === 'lg') {
            Text(this.hostReady ? this.t('lobby.host_ready') : this.t('lobby.host_standby'))
              .fontSize(12.5)
              .fontColor(VeloxColor.textSecondary)
              .maxLines(1)
          }
        }
        .width('100%')
        .justifyContent(this.currentBreakpoint === 'lg' ? FlexAlign.Start : FlexAlign.Center)
        .padding({ left: this.currentBreakpoint === 'lg' ? VeloxSpacing.SM : 0, bottom: 4 })
      }
      .width('100%')
      .height('100%')
      .padding({
        left: VeloxSpacing.MD,
        right: VeloxSpacing.MD,
        bottom: this.bottomAvoidVp + VeloxSpacing.LG
      })
      .backgroundColor(VeloxColor.bgSidebar)

      // Main Workspace wrapped in official Navigation with top/bottom safe-area avoidance
      Column() {
        Navigation(this.navPathStack) {
          Column() {
            if (this.connectionState >= VxConnectionState.CONNECTED_LAN && !this.showingStreamCanvas) {
              Column() {
                this.buildReturnToStreamBanner();
              }
              .width('100%')
              .padding({ left: VeloxSpacing.XXL, right: VeloxSpacing.XXL, top: VeloxSpacing.SM })
            }
            Column() {
              this.buildFeatureContent(this.selectedTab);
            }
            .layoutWeight(1)
            .width('100%')
            .transition(TransitionEffect.OPACITY.animation({ curve: VeloxMotion.SNAPPY }))
          }
          .width('100%')
          .height('100%')
        }
        .title(this.t(NAV_TABS[this.selectedTab].labelKey), {
          barStyle: BarStyle.STANDARD,
          backgroundBlurStyle: BlurStyle.COMPONENT_THICK
        })
        .titleMode(NavigationTitleMode.Mini)
        .hideBackButton(true)
        .menus(this.buildNavStatusPill())
        .mode(NavigationMode.Stack)
        .width('100%')
        .layoutWeight(1)
        .backgroundColor(VeloxColor.bgPrimary)
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.topAvoidVp, bottom: this.bottomAvoidVp })
      .backgroundColor(VeloxColor.bgPrimary)
    }
    .showControlButton(false)
    .sideBarWidth(this.currentBreakpoint === 'lg' ? 220 : 76)
    .minSideBarWidth(this.currentBreakpoint === 'lg' ? 200 : 72)
    .maxSideBarWidth(this.currentBreakpoint === 'lg' ? 260 : 84)
    .divider({ strokeWidth: '1px', color: VeloxColor.divider })
    .width('100%')
    .height('100%')
    .backgroundColor(VeloxColor.bgPrimary)
  }

  @Builder
  private buildStreamCover() {
    // Official WithTheme forces native dark colors & dark blur across the entire streaming canvas subtree
    WithTheme({ colorMode: ThemeColorMode.DARK }) {
      StreamView({
        peerLabel: this.activePeerLabel.length > 0 ? this.activePeerLabel : this.t('lobby.device_default_name'),
        defaultPinTelemetry: this.prefs.pinMiniTelemetryDefault,
        hudIdleOpacity: this.prefs.hudIdleOpacity,
        autoMatchResolution: this.prefs.autoMatchResolution,
        defaultSwapCmdCtrl: this.prefs.swapCmdCtrl,
        onOpenFiles: () => {
          this.exitStreamCanvas();
          this.switchTab(2);
        },
        onToggleFullscreen: () => {
          entryWindowController.toggleImmersiveBars();
        },
        onDisconnect: () => {
          this.handleDisconnect();
        }
      })
    }
  }

  build() {
    Stack() {
      if (this.currentBreakpoint === 'sm') {
        this.buildPhoneShell();
      } else {
        this.buildRailShell();
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(VeloxColor.bgPrimary)
    .bindContentCover($$this.showingStreamCanvas, this.buildStreamCover(), {
      modalTransition: ModalTransition.DEFAULT,
      backgroundColor: Color.Black,
      onWillDismiss: (dismissAction: DismissContentCoverAction) => {
        this.handleDisconnect();
        dismissAction.dismiss();
      }
    })
  }
}
