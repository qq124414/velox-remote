import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  BreakpointSystem,
  formatDeviceIdGrouped,
  formatPinGrouped,
  OnlinePulseDot,
  resolveVeloxPalette,
  VeloxColorPalette,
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
 * Layer 3 Adaptive Product Shell (products/default/src/main/ets/pages/Index.ets).
 * Composes all 4 Layer-2 feature HARs in RokBot Sand Light/Dark style + clean UU hierarchy:
 *   - sm (<600vp Phone): Clean 4-tab Bottom Bar (Remote, Devices, Files, Settings)
 *   - md (600-840vp Foldable / Portrait Tablet): Compact 72vp Left Rail
 *   - lg (>=840vp Landscape Tablet / HarmonyOS PC): 208vp Left Sidebar with minimal status footer
 */
@Entry
@Component
struct Index {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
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

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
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
      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.transfers = [rec, ...this.transfers];
      });
      promptAction.showToast({
        message: rec.blake3Ok ? `${this.t('files.received_ok')}: ${rec.filename}` : `${this.t('files.received_bad')}: ${rec.filename}`,
        duration: 2000
      });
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
      promptAction.showToast({
        message: evt.message && evt.message.length > 0 ? evt.message : this.t('lobby.connect_failed'),
        duration: 2000
      });
    }
  }

  private enterStreamCanvas(): void {
    animateTo({ curve: VeloxMotion.DRAWER }, () => {
      this.showingStreamCanvas = true;
    });
    entryWindowController.setStreamingImmersive(true);
  }

  private exitStreamCanvas(): void {
    animateTo({ curve: VeloxMotion.DRAWER }, () => {
      this.showingStreamCanvas = false;
    });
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
      promptAction.showToast({
        message: err.length > 0 ? err : this.t('lobby.connect_failed'),
        duration: 2000
      });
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
      promptAction.showToast({
        message: err.length > 0 ? err : this.t('lobby.connect_failed'),
        duration: 2000
      });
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
        promptAction.showToast({ message: this.t('lobby.host_started'), duration: 1500 });
      } else {
        this.hostReady = false;
        promptAction.showToast({ message: veloxCore.getLastError() || this.t('lobby.host_start_failed'), duration: 1800 });
      }
    } else {
      veloxCore.stopHost();
      this.hostReady = false;
    }
  }

  private switchTab(index: number): void {
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.selectedTab = index;
    });
    if (this.currentBreakpoint === 'sm') {
      this.tabsController.changeIndex(index);
    }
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
  private buildReturnToStreamBanner(p: VeloxColorPalette) {
    if (this.connectionState >= VxConnectionState.CONNECTED_LAN && !this.showingStreamCanvas) {
      Row({ space: VeloxSpacing.SM }) {
        OnlinePulseDot({ online: true, dotSize: 7 })
        Text(this.activePeerLabel.length > 0 ? this.activePeerLabel : this.t('lobby.active_stream'))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(p.textPrimary)
          .layoutWeight(1)
        VeloxPrimaryCapsuleButton({
          label: this.t('lobby.return_stream'),
          buttonHeight: 30,
          onTap: () => {
            this.enterStreamCanvas();
          }
        })
      }
      .width('100%')
      .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, top: 8, bottom: 8 })
      .backgroundColor(p.blueTint)
      .border({ width: { bottom: 0.8 }, color: p.divider })
    }
  }

  @Builder
  private buildPhoneTabItem(item: NavTabItem, p: VeloxColorPalette) {
    Column({ space: 4 }) {
      VeloxIcon({
        name: item.iconName,
        iconSize: 20,
        iconColor: this.selectedTab === item.index ? p.textPrimary : p.textTertiary,
        iconWeight: this.selectedTab === item.index ? FontWeight.Medium : FontWeight.Regular
      })
      Text(this.t(item.labelKey))
        .fontSize(10.5)
        .fontWeight(this.selectedTab === item.index ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.selectedTab === item.index ? p.textPrimary : p.textTertiary)
    }
    .width('100%')
    .height(54)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  private buildPhoneShell(p: VeloxColorPalette) {
    Column() {
      // Clean Single-Line Mobile Top Bar (DESIGN_SYSTEM.md §4.1)
      Row({ space: VeloxSpacing.SM }) {
        VeloxLogoMark({ logoSize: 26 })

        Text(this.t(NAV_TABS[this.selectedTab].labelKey))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(p.textPrimary)

        Blank()

        Row({ space: 6 }) {
          OnlinePulseDot({ online: this.hostReady, dotSize: 7 })
          Text(this.hostReady ? this.t('lobby.host_ready') : this.t('lobby.host_standby'))
            .fontSize(12)
            .fontColor(p.textSecondary)
        }
      }
      .width('100%')
      .padding({
        left: VeloxSpacing.LG,
        right: VeloxSpacing.LG,
        top: this.topAvoidVp + 10,
        bottom: 10
      })
      .backgroundColor(p.bgSidebar)
      .border({ width: { bottom: 0.8 }, color: p.divider })

      this.buildReturnToStreamBanner(p);

      Tabs({ barPosition: BarPosition.End, index: this.selectedTab, controller: this.tabsController }) {
        TabContent() {
          this.buildFeatureContent(0);
        }
        .tabBar(this.buildPhoneTabItem(NAV_TABS[0], p))

        TabContent() {
          this.buildFeatureContent(1);
        }
        .tabBar(this.buildPhoneTabItem(NAV_TABS[1], p))

        TabContent() {
          this.buildFeatureContent(2);
        }
        .tabBar(this.buildPhoneTabItem(NAV_TABS[2], p))

        TabContent() {
          this.buildFeatureContent(3);
        }
        .tabBar(this.buildPhoneTabItem(NAV_TABS[3], p))
      }
      .layoutWeight(1)
      .barHeight(60 + this.bottomAvoidVp)
      .barBackgroundColor(p.bgSidebar)
      .scrollable(false)
      .onChange((idx: number) => {
        this.selectedTab = idx;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(p.bgPrimary)
  }

  @Builder
  private buildRailShell(p: VeloxColorPalette) {
    // Official ArkUI Navigation container with clean Sand Sidebar (md: 72vp, lg: 208vp)
    Navigation(this.navPathStack) {
      Row() {
        Column({ space: 6 }) {
          // Minimal Brand Header
          Row({ space: VeloxSpacing.SM }) {
            VeloxLogoMark({ logoSize: 32 })

            if (this.currentBreakpoint === 'lg') {
              Text(this.t('app.name'))
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(p.textPrimary)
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

          // 4 Clean Single-Line Nav Items
          ForEach(NAV_TABS, (item: NavTabItem) => {
            Row({ space: VeloxSpacing.MD }) {
              VeloxIcon({
                name: item.iconName,
                iconSize: 18,
                iconColor: this.selectedTab === item.index ? p.textPrimary : p.textSecondary,
                iconWeight: this.selectedTab === item.index ? FontWeight.Medium : FontWeight.Regular
              })

              if (this.currentBreakpoint === 'lg') {
                Text(this.t(item.labelKey))
                  .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
                  .fontWeight(this.selectedTab === item.index ? FontWeight.Medium : FontWeight.Regular)
                  .fontColor(this.selectedTab === item.index ? p.textPrimary : p.textSecondary)
              }
            }
            .width(this.currentBreakpoint === 'lg' ? '100%' : 46)
            .height(40)
            .justifyContent(this.currentBreakpoint === 'lg' ? FlexAlign.Start : FlexAlign.Center)
            .padding({ left: this.currentBreakpoint === 'lg' ? VeloxSpacing.MD : 0 })
            .borderRadius(VeloxRadius.SM)
            .backgroundColor(this.selectedTab === item.index ? p.accentSoft : Color.Transparent)
            .clickEffect(VeloxMotion.tactileLight())
            .onClick(() => {
              this.switchTab(item.index);
            })
          }, (item: NavTabItem) => `${item.index}`)

          Blank()

          // Minimal Bottom Status Dot + Single-Line Label (DESIGN_SYSTEM.md §4.1)
          Divider()
            .color(p.divider)
            .strokeWidth(0.8)
            .margin({ bottom: VeloxSpacing.SM })

          Row({ space: 8 }) {
            OnlinePulseDot({ online: this.hostReady, dotSize: 8 })
            if (this.currentBreakpoint === 'lg') {
              Text(this.hostReady ? this.t('lobby.host_ready') : this.t('lobby.host_standby'))
                .fontSize(12.5)
                .fontColor(p.textSecondary)
                .maxLines(1)
            }
          }
          .width('100%')
          .justifyContent(this.currentBreakpoint === 'lg' ? FlexAlign.Start : FlexAlign.Center)
          .padding({ left: this.currentBreakpoint === 'lg' ? VeloxSpacing.SM : 0, bottom: 4 })
        }
        .width(this.currentBreakpoint === 'lg' ? 208 : 72)
        .height('100%')
        .padding({
          left: VeloxSpacing.MD,
          right: VeloxSpacing.MD,
          bottom: this.bottomAvoidVp + VeloxSpacing.LG
        })
        .backgroundColor(p.bgSidebar)
        .border({ width: { right: 0.8 }, color: p.divider })

        // Main Workspace
        Column() {
          this.buildReturnToStreamBanner(p);
          Column() {
            this.buildFeatureContent(this.selectedTab);
          }
          .layoutWeight(1)
          .width('100%')
          .padding({ top: this.topAvoidVp })
        }
        .layoutWeight(1)
        .height('100%')
        .backgroundColor(p.bgPrimary)
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .hideToolBar(true)
    .mode(NavigationMode.Stack)
    .width('100%')
    .height('100%')
    .backgroundColor(p.bgPrimary)
  }

  build() {
    Stack() {
      if (this.showingStreamCanvas) {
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
      } else if (this.currentBreakpoint === 'sm') {
        this.buildPhoneShell(this.getPalette());
      } else {
        this.buildRailShell(this.getPalette());
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.showingStreamCanvas ? '#000000' : this.getPalette().bgPrimary)
  }
}
