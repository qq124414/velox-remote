import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  resolveFpsHealth,
  resolveLossHealth,
  resolveRttHealth,
  resolveVeloxPalette,
  TelemetryChip,
  VeloxBadgeTone,
  VeloxCircleIconButton,
  VeloxColorPalette,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSegmentControl,
  VeloxSegmentItem,
  VeloxSpacing,
  VeloxStatusBadge,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import {
  createEmptyTelemetrySnapshot,
  veloxCore,
  VX_MONITOR_ALL_COMBINED,
  VxConnectionState,
  VxDisplayConfig,
  VxKeyModifier,
  VxMonitorInfo,
  VxPowerAction,
  VxTelemetrySnapshot,
  VxTouchMode
} from '@velox/core_napi';

export type StreamInputMode = 'trackpad' | 'direct' | 'keymap';
export type VoiceAudioMode = 'listen' | 'talk' | 'mute';

interface DisplayPresetSpec {
  id: string;
  width: number;
  height: number;
  hz: number;
}

const DISPLAY_PRESET_SPECS: DisplayPresetSpec[] = [
  { id: 'native', width: 0, height: 0, hz: 120 },
  { id: '4k120', width: 3840, height: 2160, hz: 120 },
  { id: '2k170', width: 2560, height: 1440, hz: 170 },
  { id: '1080p60', width: 1920, height: 1080, hz: 60 }
];

/**
 * Liquid-Glass Magnetic Edge-Snapping Floating Pill & Grouped 1st-Level Quick Control Drawer
 * (docs/DESIGN_SYSTEM.md §7.3 B).
 * Grouped cleanly into: Header/Telemetry, 画面 (Display + real Monitor names + 多屏同显),
 * 操控 (Trackpad/Direct/Keymap, Soft Keyboard, Keymap Editor, Gyro Assist, Cmd↔Ctrl Swap),
 * and 工具 (Screenshot, Recording w/ live red dot, Voice Talk, Remote Power ▾, Clipboard, Hotkeys, Disconnect).
 */
@Component
export struct FloatingHud {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop peerLabel: string = '';
  @Prop canvasWidthVp: number = 390;
  @Prop canvasHeightVp: number = 844;
  @Prop nativePixelWidth: number = 2560;
  @Prop nativePixelHeight: number = 1440;
  @Prop telemetry: VxTelemetrySnapshot = createEmptyTelemetrySnapshot();
  @Prop monitors: VxMonitorInfo[] = [];
  @Prop isRecording: boolean = false;
  @Prop gyroEnabled: boolean = false;
  @Prop swapCmdCtrl: boolean = true;

  @Link hudExpanded: boolean;
  @Link inputMode: StreamInputMode;
  @Link keymapEditMode: boolean;
  @Link softKeyboardVisible: boolean;
  @Link pinMiniTelemetry: boolean;
  @Prop idleOpacity: number = 0.55;

  onSyncClipboard: () => void = () => {};
  onOpenFiles: () => void = () => {};
  onToggleFullscreen: () => void = () => {};
  onToggleGyro: () => void = () => {};
  onToggleSwapCmdCtrl: () => void = () => {};
  onCaptureScreenshot: () => void = () => {};
  onToggleRecording: () => void = () => {};
  onDisconnect: () => void = () => {};

  @State private pillX: number = 12;
  @State private pillY: number = 72;
  @State private dragStartX: number = 12;
  @State private dragStartY: number = 72;
  @State private isDragging: boolean = false;
  @State private pillOpacity: number = 1.0;

  @State private selectedPresetId: string = 'native';
  @State private activeMonitor: number = 0;
  @State private hdrEnabled: boolean = false;
  @State private virtualDisplayEnabled: boolean = false;
  @State private privacyBlankEnabled: boolean = false;
  @State private voiceMode: VoiceAudioMode = 'listen';
  @State private pendingPowerAction: VxPowerAction | null = null;

  private idleTimerId: number = -1;
  private readonly pillWidthVp: number = 114;
  private readonly pillHeightVp: number = 36;
  private readonly edgeInsetVp: number = 12;

  aboutToAppear(): void {
    this.syncFlagsFromTelemetry();
    this.scheduleIdleFade();
  }

  aboutToDisappear(): void {
    this.clearIdleTimer();
  }

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette('dark', true);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private syncFlagsFromTelemetry(): void {
    this.hdrEnabled = this.telemetry.hdrOn;
    this.virtualDisplayEnabled = this.telemetry.virtualDisplayOn;
    this.privacyBlankEnabled = this.telemetry.privacyBlankOn;
    if (this.telemetry.micPassthroughOn) {
      this.voiceMode = 'talk';
    }
    if (this.telemetry.activeMonitor >= 0) {
      this.activeMonitor = this.telemetry.activeMonitor;
    }
  }

  private clearIdleTimer(): void {
    if (this.idleTimerId !== -1) {
      clearTimeout(this.idleTimerId);
      this.idleTimerId = -1;
    }
  }

  private wakePillAndRescheduleFade(): void {
    this.clearIdleTimer();
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.pillOpacity = 1.0;
    });
    this.scheduleIdleFade();
  }

  private scheduleIdleFade(): void {
    this.clearIdleTimer();
    this.idleTimerId = setTimeout(() => {
      if (!this.hudExpanded && !this.isDragging) {
        animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.pillOpacity = this.idleOpacity;
        });
      }
    }, 3000);
  }

  private snapPillToNearestEdge(velocityX: number): void {
    const safeMaxX: number = Math.max(this.edgeInsetVp, this.canvasWidthVp - this.pillWidthVp - this.edgeInsetVp);
    const safeMaxY: number = Math.max(48, this.canvasHeightVp - this.pillHeightVp - 48);
    const projectedX: number = this.pillX + velocityX * 0.12;
    const clampedY: number = Math.max(48, Math.min(safeMaxY, this.pillY));

    let targetX: number;
    if (this.currentBreakpoint !== 'sm' &&
      Math.abs(projectedX + this.pillWidthVp / 2 - this.canvasWidthVp / 2) < 90 &&
      clampedY < 96) {
      targetX = (this.canvasWidthVp - this.pillWidthVp) / 2;
    } else if (projectedX + this.pillWidthVp / 2 < this.canvasWidthVp / 2) {
      targetX = this.edgeInsetVp;
    } else {
      targetX = safeMaxX;
    }

    animateTo({ curve: VeloxMotion.DOCK_SNAP }, () => {
      this.pillX = targetX;
      this.pillY = clampedY;
    });
  }

  private toggleDrawer(expand: boolean): void {
    this.wakePillAndRescheduleFade();
    if (expand) {
      this.syncFlagsFromTelemetry();
    }
    animateTo({ curve: VeloxMotion.drawerSpring }, () => {
      this.hudExpanded = expand;
      this.pendingPowerAction = null;
    });
  }

  private getRouteLabel(state: number): string {
    switch (state) {
      case VxConnectionState.CONNECTED_LAN:
        return this.t('lobby.route_lan');
      case VxConnectionState.CONNECTED_IPV6:
        return this.t('lobby.route_ipv6');
      case VxConnectionState.CONNECTED_P2P:
        return this.t('lobby.route_p2p');
      case VxConnectionState.CONNECTED_RELAY:
        return this.t('lobby.route_relay');
      default:
        return this.t('stream.connected');
    }
  }

  private getRouteTone(state: number): VeloxBadgeTone {
    if (state === VxConnectionState.CONNECTED_LAN) {
      return 'success';
    }
    if (state === VxConnectionState.CONNECTED_IPV6 || state === VxConnectionState.CONNECTED_P2P) {
      return 'info';
    }
    return 'warning';
  }

  private getPresetItems(): VeloxSegmentItem[] {
    return [
      { id: 'native', label: this.t('stream.preset_native') },
      { id: '4k120', label: '4K 120' },
      { id: '2k170', label: '2K 170' },
      { id: '1080p60', label: '1080P' }
    ];
  }

  private getInputModeItems(): VeloxSegmentItem[] {
    return [
      { id: 'trackpad', label: this.t('stream.mode_trackpad') },
      { id: 'direct', label: this.t('stream.mode_direct') },
      { id: 'keymap', label: this.t('hud.input.keymapMode') }
    ];
  }

  private getMonitorItems(): VeloxSegmentItem[] {
    const items: VeloxSegmentItem[] = [];
    if (this.monitors.length > 0) {
      for (let i: number = 0; i < this.monitors.length && i < 4; i++) {
        const m: VxMonitorInfo = this.monitors[i];
        const shortName: string = m.name && m.name.length > 0 ? m.name.slice(0, 10) : `${this.t('stream.monitors')} ${m.index + 1}`;
        items.push({ id: `${m.index}`, label: shortName });
      }
      if (this.monitors.length > 1) {
        items.push({ id: `${VX_MONITOR_ALL_COMBINED}`, label: this.t('hud.display.allMonitors') });
      }
      return items;
    }
    const count: number = Math.max(1, Math.min(4, this.telemetry.monitorCount));
    const prefix: string = this.t('stream.monitors');
    for (let i: number = 0; i < count; i++) {
      items.push({ id: `${i}`, label: `${prefix} ${i + 1}` });
    }
    if (count > 1) {
      items.push({ id: `${VX_MONITOR_ALL_COMBINED}`, label: this.t('hud.display.allMonitors') });
    }
    return items;
  }

  private applyDisplayConfig(
    presetId?: string,
    monitorOverride?: number,
    hdrOverride?: boolean,
    virtualDisplayOverride?: boolean,
    privacyBlankOverride?: boolean
  ): void {
    const nextPresetId: string = presetId ?? this.selectedPresetId;
    const nextMonitor: number = monitorOverride ?? this.activeMonitor;
    const nextHdr: boolean = hdrOverride ?? this.hdrEnabled;
    const nextVirtual: boolean = virtualDisplayOverride ?? this.virtualDisplayEnabled;
    const nextPrivacy: boolean = privacyBlankOverride ?? this.privacyBlankEnabled;

    const spec: DisplayPresetSpec = DISPLAY_PRESET_SPECS.find((item: DisplayPresetSpec) => item.id === nextPresetId)
      ?? DISPLAY_PRESET_SPECS[0];

    const width: number = spec.width > 0 ? spec.width : Math.max(1280, Math.round(this.nativePixelWidth));
    const height: number = spec.height > 0 ? spec.height : Math.max(720, Math.round(this.nativePixelHeight));
    const hz: number = spec.hz;

    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.selectedPresetId = nextPresetId;
      this.activeMonitor = nextMonitor;
      this.hdrEnabled = nextHdr;
      this.virtualDisplayEnabled = nextVirtual;
      this.privacyBlankEnabled = nextPrivacy;
    });

    const cfg: VxDisplayConfig = {
      monitorIdx: nextMonitor,
      width: width,
      height: height,
      refreshHz: hz,
      virtualDisplay: nextVirtual,
      privacyBlank: nextPrivacy,
      yuv444: false,
      hdr: nextHdr
    };
    veloxCore.configureDisplay(cfg);
  }

  private async cycleVoiceMode(): Promise<void> {
    if (this.voiceMode === 'listen') {
      const granted: boolean = await this.requestMicrophonePermission();
      if (!granted) {
        promptAction.showToast({ message: this.t('stream.mic_perm_needed'), duration: 1800 });
        return;
      }
      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.voiceMode = 'talk';
      });
      veloxCore.setLocalAudioMuted(false);
      veloxCore.configureAudio(false, true);
    } else if (this.voiceMode === 'talk') {
      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.voiceMode = 'mute';
      });
      veloxCore.setLocalAudioMuted(true);
      veloxCore.configureAudio(true, false);
    } else {
      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.voiceMode = 'listen';
      });
      veloxCore.setLocalAudioMuted(false);
      veloxCore.configureAudio(false, false);
    }
  }

  private getVoiceLabel(): string {
    if (this.voiceMode === 'talk') {
      return this.t('hud.tools.voiceTalk');
    }
    if (this.voiceMode === 'mute') {
      return this.t('hud.tools.voiceMute');
    }
    return this.t('hud.tools.voiceListen');
  }

  private async requestMicrophonePermission(): Promise<boolean> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const permissions: Permissions[] = ['ohos.permission.MICROPHONE'];
      const result = await atManager.requestPermissionsFromUser(ctx, permissions);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (_err) {
      return false;
    }
  }

  private switchInputMode(mode: StreamInputMode): void {
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.inputMode = mode;
      if (mode !== 'keymap') {
        this.keymapEditMode = false;
      }
    });
    if (mode === 'trackpad') {
      veloxCore.setSurfaceTouchMode(VxTouchMode.TRACKPAD);
    } else if (mode === 'direct') {
      veloxCore.setSurfaceTouchMode(VxTouchMode.DIRECT);
    }
  }

  private triggerPowerAction(action: VxPowerAction): void {
    if (action === VxPowerAction.REBOOT || action === VxPowerAction.SHUTDOWN) {
      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.pendingPowerAction = action;
      });
      return;
    }
    veloxCore.sendPowerAction(action);
    promptAction.showToast({ message: this.t('hud.power.sent'), duration: 1400 });
  }

  private confirmPendingPowerAction(): void {
    if (this.pendingPowerAction !== null) {
      veloxCore.sendPowerAction(this.pendingPowerAction);
      promptAction.showToast({ message: this.t('hud.power.sent'), duration: 1400 });
    }
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.pendingPowerAction = null;
    });
  }

  private sendCombo(label: string, keyCodes: number[], modifiers: number): void {
    veloxCore.sendComboKeys(keyCodes, modifiers);
    promptAction.showToast({ message: `${this.t('stream.hotkey_sent')}: ${label}`, duration: 1100 });
  }

  @Builder
  private buildPowerMenu() {
    Menu() {
      MenuItem({ content: this.t('hud.power.lock') })
        .onClick(() => this.triggerPowerAction(VxPowerAction.LOCK))
      MenuItem({ content: this.t('hud.power.sleep') })
        .onClick(() => this.triggerPowerAction(VxPowerAction.SLEEP))
      MenuItem({ content: this.t('hud.power.reboot') })
        .onClick(() => this.triggerPowerAction(VxPowerAction.REBOOT))
      MenuItem({ content: this.t('hud.power.shutdown') })
        .contentFontColor(this.getPalette().danger)
        .onClick(() => this.triggerPowerAction(VxPowerAction.SHUTDOWN))
    }
  }

  @Builder
  private buildSectionLabel(title: string) {
    Text(title)
      .fontSize(11)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.getPalette().textSecondary)
      .width('100%')
  }

  @Builder
  private buildGlassToggleChip(
    label: string,
    active: boolean,
    isDanger: boolean,
    onTap: () => void
  ) {
    Button(label, { type: ButtonType.Normal, stateEffect: true })
      .height(34)
      .layoutWeight(1)
      .borderRadius(VeloxRadius.SM)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(active
        ? (isDanger ? this.getPalette().danger : this.getPalette().blueAccent)
        : this.getPalette().textPrimary)
      .backgroundColor(active
        ? (isDanger ? this.getPalette().dangerSoft : this.getPalette().blueTint)
        : this.getPalette().glassChip)
      .border({
        width: active ? 1.0 : 0.6,
        color: active
          ? (isDanger ? this.getPalette().danger : this.getPalette().blueAccent)
          : this.getPalette().glassChipBorder,
        radius: VeloxRadius.SM
      })
      .clickEffect(VeloxMotion.tactileLight())
      .onClick(() => onTap())
  }

  @Builder
  private buildToolChip(
    iconName: string,
    label: string,
    active: boolean,
    showDangerDot: boolean,
    onTap: () => void
  ) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 5 }) {
        if (showDangerDot) {
          Circle({ width: 7, height: 7 })
            .fill(this.getPalette().danger)
        } else {
          VeloxIcon({
            name: iconName,
            iconSize: 13,
            iconColor: active ? this.getPalette().blueAccent : this.getPalette().textPrimary
          })
        }
        Text(label)
          .fontSize(11.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(showDangerDot
            ? this.getPalette().danger
            : (active ? this.getPalette().blueAccent : this.getPalette().textPrimary))
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
    }
    .height(32)
    .layoutWeight(1)
    .borderRadius(VeloxRadius.SM)
    .backgroundColor(showDangerDot
      ? this.getPalette().dangerSoft
      : (active ? this.getPalette().blueTint : this.getPalette().glassChip))
    .border({
      width: (active || showDangerDot) ? 1.0 : 0.6,
      color: showDangerDot
        ? this.getPalette().danger
        : (active ? this.getPalette().blueAccent : this.getPalette().glassChipBorder),
      radius: VeloxRadius.SM
    })
    .clickEffect(VeloxMotion.tactileLight())
    .onClick(() => onTap())
  }

  @Builder
  private buildCollapsedPill() {
    Row({ space: 6 }) {
      Circle({ width: 7, height: 7 })
        .fill(this.isRecording || this.privacyBlankEnabled
          ? this.getPalette().danger
          : (this.telemetry.reconnecting ? this.getPalette().warning : this.getPalette().success))

      Text(`${Math.round(this.telemetry.currentFps)} FPS`)
        .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.getPalette().textPrimary)
        .fontFeature(VeloxTypography.TABULAR_NUMS)

      Text('·')
        .fontSize(12)
        .fontColor(this.getPalette().textTertiary)

      Text(`${Math.round(this.telemetry.networkRttMs)}ms`)
        .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.telemetry.networkRttMs < 15
          ? this.getPalette().success
          : this.telemetry.networkRttMs <= 45
            ? this.getPalette().warning
            : this.getPalette().danger)
        .fontFeature(VeloxTypography.TABULAR_NUMS)
    }
    .height(this.pillHeightVp)
    .constraintSize({ minWidth: this.pillWidthVp })
    .padding({ left: 12, right: 12 })
    .borderRadius(VeloxRadius.PILL)
    .backgroundColor(this.getPalette().glassFloating)
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, {
      colorMode: ThemeColorMode.DARK,
      adaptiveColor: AdaptiveColor.DEFAULT,
      scale: 1.0
    })
    .border({
      width: 0.6,
      color: this.privacyBlankEnabled || this.isRecording ? this.getPalette().danger : this.getPalette().glassBorder,
      radius: VeloxRadius.PILL
    })
    .shadow({
      radius: 18,
      color: this.getPalette().glassShadow,
      offsetX: 0,
      offsetY: 6
    })
    .opacity(this.pillOpacity)
    .geometryTransition(VeloxMotion.HUD_GEOMETRY_ID)
    .position({ x: this.pillX, y: this.pillY })
    .clickEffect(VeloxMotion.tactileLight())
    .onClick(() => {
      this.toggleDrawer(true);
    })
    .gesture(
      PanGesture({ fingers: 1, distance: 4 })
        .onActionStart(() => {
          this.isDragging = true;
          this.dragStartX = this.pillX;
          this.dragStartY = this.pillY;
          this.wakePillAndRescheduleFade();
        })
        .onActionUpdate((evt: GestureEvent) => {
          animateTo({ curve: VeloxMotion.INTERACTIVE_DRAG }, () => {
            this.pillX = Math.max(4, Math.min(this.canvasWidthVp - this.pillWidthVp - 4, this.dragStartX + evt.offsetX));
            this.pillY = Math.max(36, Math.min(this.canvasHeightVp - this.pillHeightVp - 24, this.dragStartY + evt.offsetY));
          });
        })
        .onActionEnd((evt: GestureEvent) => {
          this.isDragging = false;
          this.snapPillToNearestEdge(evt.velocityX);
          this.scheduleIdleFade();
        })
    )
  }

  @Builder
  private buildExpandedDrawer() {
    Column({ space: VeloxSpacing.MD }) {
      // 1. Header & Telemetry Strip
      Row({ space: VeloxSpacing.SM }) {
        Text(this.peerLabel.length > 0 ? this.peerLabel : this.t('lobby.device_default_name'))
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.getPalette().textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        VeloxStatusBadge({
          label: this.getRouteLabel(this.telemetry.connectionState),
          tone: this.getRouteTone(this.telemetry.connectionState),
          compact: true,
          forceDark: true
        })

        VeloxCircleIconButton({
          iconName: 'pin',
          buttonSize: 30,
          iconSize: 13,
          glass: true,
          forceDark: true,
          highlighted: this.pinMiniTelemetry,
          onTap: () => {
            animateTo({ curve: VeloxMotion.SNAPPY }, () => {
              this.pinMiniTelemetry = !this.pinMiniTelemetry;
            });
          }
        })

        VeloxCircleIconButton({
          iconName: 'fullscreen',
          buttonSize: 30,
          iconSize: 13,
          glass: true,
          forceDark: true,
          onTap: () => this.onToggleFullscreen()
        })

        VeloxCircleIconButton({
          iconName: 'close',
          buttonSize: 30,
          iconSize: 13,
          glass: true,
          forceDark: true,
          onTap: () => this.toggleDrawer(false)
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.telemetry.reconnecting) {
        Row({ space: 6 }) {
          LoadingProgress().width(14).height(14).color(this.getPalette().warning)
          Text(this.t('hud.status.reconnecting'))
            .fontSize(12)
            .fontColor(this.getPalette().warning)
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .borderRadius(10)
        .backgroundColor(this.getPalette().warningSoft)
      }

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
        TelemetryChip({
          label: this.t('stream.telemetry_fps'),
          value: `${Math.round(this.telemetry.currentFps)}`,
          health: resolveFpsHealth(this.telemetry.currentFps, this.telemetry.remoteHz)
        }).margin({ bottom: 6 })
        TelemetryChip({
          label: this.t('stream.telemetry_enc'),
          value: `${this.telemetry.encodeLatencyMs.toFixed(1)}ms`,
          health: 'neutral'
        }).margin({ bottom: 6 })
        TelemetryChip({
          label: this.t('stream.telemetry_dec'),
          value: `${this.telemetry.decodeLatencyMs.toFixed(1)}ms`,
          health: 'neutral'
        }).margin({ bottom: 6 })
        TelemetryChip({
          label: this.t('stream.telemetry_rtt'),
          value: `${this.telemetry.networkRttMs.toFixed(1)}ms`,
          health: resolveRttHealth(this.telemetry.networkRttMs)
        }).margin({ bottom: 6 })
        TelemetryChip({
          label: this.t('stream.telemetry_bitrate'),
          value: `${this.telemetry.bitrateMbps.toFixed(1)}`,
          health: 'info'
        }).margin({ bottom: 6 })
        TelemetryChip({
          label: this.t('stream.telemetry_loss'),
          value: `${this.telemetry.packetLossPct.toFixed(1)}%`,
          health: resolveLossHealth(this.telemetry.packetLossPct)
        }).margin({ bottom: 6 })
        TelemetryChip({
          label: this.t('stream.telemetry_fec'),
          value: `${this.telemetry.fecRecoveredFrames}`,
          health: this.telemetry.fecRecoveredFrames > 0 ? 'info' : 'neutral'
        }).margin({ bottom: 6 })
      }
      .width('100%')

      Divider().color(this.getPalette().glassBorder).strokeWidth(0.6)

      // 2. 画面 (Display)
      this.buildSectionLabel(this.t('hud.section.display'));

      VeloxSegmentControl({
        items: this.getPresetItems(),
        selectedId: this.selectedPresetId,
        glass: true,
        forceDark: true,
        compact: true,
        onSelect: (id: string) => this.applyDisplayConfig(id)
      })

      if (this.getMonitorItems().length > 1) {
        VeloxSegmentControl({
          items: this.getMonitorItems(),
          selectedId: `${this.activeMonitor}`,
          glass: true,
          forceDark: true,
          compact: true,
          onSelect: (id: string) => this.applyDisplayConfig(undefined, Number(id))
        })
      }

      Row({ space: 6 }) {
        this.buildGlassToggleChip(
          this.t('stream.hdr_vivid'),
          this.hdrEnabled,
          false,
          () => this.applyDisplayConfig(undefined, undefined, !this.hdrEnabled)
        );
        this.buildGlassToggleChip(
          this.t('hud.display.virtualExtend'),
          this.virtualDisplayEnabled,
          false,
          () => this.applyDisplayConfig(undefined, undefined, undefined, !this.virtualDisplayEnabled)
        );
        this.buildGlassToggleChip(
          this.t('hud.display.privacyLock'),
          this.privacyBlankEnabled,
          true,
          () => this.applyDisplayConfig(undefined, undefined, undefined, undefined, !this.privacyBlankEnabled)
        );
      }
      .width('100%')

      Divider().color(this.getPalette().glassBorder).strokeWidth(0.6)

      // 3. 操控 (Input)
      this.buildSectionLabel(this.t('hud.section.input'));

      VeloxSegmentControl({
        items: this.getInputModeItems(),
        selectedId: this.inputMode,
        glass: true,
        forceDark: true,
        compact: true,
        onSelect: (id: string) => this.switchInputMode(id as StreamInputMode)
      })

      Row({ space: 6 }) {
        this.buildToolChip('keyboard', this.t('hud.input.softKeyboard'), this.softKeyboardVisible, false, () => {
          this.toggleDrawer(false);
          animateTo({ curve: VeloxMotion.SNAPPY }, () => {
            this.softKeyboardVisible = true;
          });
        });
        this.buildToolChip('sliders', this.t('keymap.editor.title'), this.keymapEditMode, false, () => {
          this.switchInputMode('keymap');
          this.toggleDrawer(false);
          animateTo({ curve: VeloxMotion.DRAWER }, () => {
            this.keymapEditMode = true;
          });
        });
      }
      .width('100%')

      Row({ space: 6 }) {
        this.buildToolChip('gyro', this.t('hud.input.gyroAssist'), this.gyroEnabled, false, () => {
          this.onToggleGyro();
        });
        this.buildGlassToggleChip(
          this.t('hud.input.swapCmdCtrl'),
          this.swapCmdCtrl,
          false,
          () => this.onToggleSwapCmdCtrl()
        );
      }
      .width('100%')

      Divider().color(this.getPalette().glassBorder).strokeWidth(0.6)

      // 4. 工具 (Tools)
      this.buildSectionLabel(this.t('hud.section.tools'));

      Row({ space: 6 }) {
        this.buildToolChip('camera', this.t('hud.tools.screenshot'), false, false, () => {
          this.toggleDrawer(false);
          this.onCaptureScreenshot();
        });
        this.buildToolChip(
          this.isRecording ? 'videoFill' : 'video',
          this.isRecording ? this.t('hud.tools.recordStop') : this.t('hud.tools.recordStart'),
          false,
          this.isRecording,
          () => this.onToggleRecording()
        );
        this.buildToolChip(
          this.voiceMode === 'talk' ? 'mic' : (this.voiceMode === 'mute' ? 'speakerSlash' : 'speaker'),
          this.getVoiceLabel(),
          this.voiceMode === 'talk',
          false,
          () => {
            this.cycleVoiceMode();
          }
        );
      }
      .width('100%')

      Row({ space: 6 }) {
        this.buildToolChip('clipboard', this.t('stream.clipboard'), false, false, () => this.onSyncClipboard());
        this.buildToolChip('folder', this.t('stream.send_file'), false, false, () => {
          this.toggleDrawer(false);
          this.onOpenFiles();
        });
        this.buildToolChip('refresh', this.t('stream.keyframe'), false, false, () => {
          veloxCore.requestKeyframe();
          promptAction.showToast({ message: this.t('stream.keyframe_sent'), duration: 1200 });
        });
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 4 }) {
            VeloxIcon({ name: 'power', iconSize: 13, iconColor: this.getPalette().textPrimary })
            Text(this.t('hud.power.menu'))
              .fontSize(11.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.getPalette().textPrimary)
              .maxLines(1)
          }
          .alignItems(VerticalAlign.Center)
        }
        .height(32)
        .padding({ left: 9, right: 9 })
        .borderRadius(VeloxRadius.SM)
        .backgroundColor(this.getPalette().glassChip)
        .border({ width: 0.6, color: this.getPalette().glassChipBorder, radius: VeloxRadius.SM })
        .clickEffect(VeloxMotion.tactileLight())
        .bindMenu(this.buildPowerMenu())
      }
      .width('100%')

      // Destructive Power Confirmation Strip (for Reboot / Shutdown)
      if (this.pendingPowerAction !== null) {
        Column({ space: 8 }) {
          Text(this.pendingPowerAction === VxPowerAction.REBOOT
            ? this.t('hud.power.confirm_reboot')
            : this.t('hud.power.confirm_shutdown'))
            .fontSize(12)
            .fontColor(this.getPalette().textPrimary)
          Row({ space: 8 }) {
            VeloxSecondaryCapsuleButton({
              label: this.t('files.queue.cancel'),
              forceDark: true,
              buttonHeight: 30,
              fontSizeVal: 12,
              onTap: () => {
                animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                  this.pendingPowerAction = null;
                });
              }
            })
            VeloxSecondaryCapsuleButton({
              label: this.pendingPowerAction === VxPowerAction.REBOOT
                ? this.t('hud.power.reboot')
                : this.t('hud.power.shutdown'),
              danger: true,
              forceDark: true,
              buttonHeight: 30,
              fontSizeVal: 12,
              onTap: () => this.confirmPendingPowerAction()
            })
          }
        }
        .width('100%')
        .padding(10)
        .borderRadius(VeloxRadius.SM)
        .backgroundColor(this.getPalette().dangerSoft)
      }

      Flex({ wrap: FlexWrap.Wrap }) {
        Button('Ctrl+Alt+Del', { type: ButtonType.Normal, stateEffect: true })
          .height(26)
          .padding({ left: 8, right: 8 })
          .margin({ right: 6, bottom: 6 })
          .borderRadius(VeloxRadius.XS)
          .fontSize(11)
          .fontColor(this.getPalette().textSecondary)
          .backgroundColor(this.getPalette().glassChip)
          .border({ width: 0.5, color: this.getPalette().glassChipBorder, radius: VeloxRadius.XS })
          .clickEffect(VeloxMotion.tactileLight())
          .onClick(() => this.sendCombo('Ctrl+Alt+Del', [0x2E], VxKeyModifier.CTRL | VxKeyModifier.ALT))

        Button('Win+D', { type: ButtonType.Normal, stateEffect: true })
          .height(26)
          .padding({ left: 8, right: 8 })
          .margin({ right: 6, bottom: 6 })
          .borderRadius(VeloxRadius.XS)
          .fontSize(11)
          .fontColor(this.getPalette().textSecondary)
          .backgroundColor(this.getPalette().glassChip)
          .border({ width: 0.5, color: this.getPalette().glassChipBorder, radius: VeloxRadius.XS })
          .clickEffect(VeloxMotion.tactileLight())
          .onClick(() => this.sendCombo('Win+D', [0x44], VxKeyModifier.META))

        Button('Alt+Tab', { type: ButtonType.Normal, stateEffect: true })
          .height(26)
          .padding({ left: 8, right: 8 })
          .margin({ right: 6, bottom: 6 })
          .borderRadius(VeloxRadius.XS)
          .fontSize(11)
          .fontColor(this.getPalette().textSecondary)
          .backgroundColor(this.getPalette().glassChip)
          .border({ width: 0.5, color: this.getPalette().glassChipBorder, radius: VeloxRadius.XS })
          .clickEffect(VeloxMotion.tactileLight())
          .onClick(() => this.sendCombo('Alt+Tab', [0x09], VxKeyModifier.ALT))

        Button('Cmd+Space', { type: ButtonType.Normal, stateEffect: true })
          .height(26)
          .padding({ left: 8, right: 8 })
          .margin({ right: 6, bottom: 6 })
          .borderRadius(VeloxRadius.XS)
          .fontSize(11)
          .fontColor(this.getPalette().textSecondary)
          .backgroundColor(this.getPalette().glassChip)
          .border({ width: 0.5, color: this.getPalette().glassChipBorder, radius: VeloxRadius.XS })
          .clickEffect(VeloxMotion.tactileLight())
          .onClick(() => this.sendCombo('Cmd+Space', [0x20], VxKeyModifier.META))

        Button('Esc', { type: ButtonType.Normal, stateEffect: true })
          .height(26)
          .padding({ left: 8, right: 8 })
          .margin({ bottom: 6 })
          .borderRadius(VeloxRadius.XS)
          .fontSize(11)
          .fontColor(this.getPalette().textSecondary)
          .backgroundColor(this.getPalette().glassChip)
          .border({ width: 0.5, color: this.getPalette().glassChipBorder, radius: VeloxRadius.XS })
          .clickEffect(VeloxMotion.tactileLight())
          .onClick(() => this.sendCombo('Esc', [0x1B], 0))
      }
      .width('100%')

      // Footer Disconnect CTA
      VeloxSecondaryCapsuleButton({
        label: this.t('stream.disconnect'),
        danger: true,
        forceDark: true,
        fullWidth: true,
        buttonHeight: 38,
        onTap: () => {
          this.toggleDrawer(false);
          this.onDisconnect();
        }
      })
    }
    .width(this.currentBreakpoint === 'sm' ? Math.min(this.canvasWidthVp * 0.92, 360) : 348)
    .padding(VeloxSpacing.LG)
    .borderRadius(VeloxRadius.LG)
    .backgroundColor(this.getPalette().glassFloating)
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, {
      colorMode: ThemeColorMode.DARK,
      adaptiveColor: AdaptiveColor.DEFAULT,
      scale: 1.0
    })
    .border({
      width: 0.8,
      color: this.getPalette().glassBorder,
      radius: VeloxRadius.LG
    })
    .shadow({
      radius: 26,
      color: this.getPalette().glassShadow,
      offsetX: 0,
      offsetY: 10
    })
    .geometryTransition(VeloxMotion.HUD_GEOMETRY_ID)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Subtle Sand Reconnecting Pill when auto-reconnecting in collapsed state
      if (this.telemetry.reconnecting && !this.hudExpanded) {
        Row({ space: 6 }) {
          LoadingProgress().width(12).height(12).color(this.getPalette().warning)
          Text(this.t('hud.status.reconnecting'))
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.getPalette().warning)
        }
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .borderRadius(VeloxRadius.PILL)
        .backgroundColor(this.getPalette().warningSoft)
        .border({ width: 0.6, color: this.getPalette().warning, radius: VeloxRadius.PILL })
        .position({ x: Math.max(12, (this.canvasWidthVp - 180) / 2), y: 14 })
        .hitTestBehavior(HitTestMode.None)
      }

      // Optional Pinned Non-Interactive Mini Telemetry Badge
      if (this.pinMiniTelemetry && !this.hudExpanded) {
        Row({ space: 6 }) {
          Text(`${Math.round(this.telemetry.currentFps)} FPS`)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.getPalette().success)
            .fontFeature(VeloxTypography.TABULAR_NUMS)
          Text('·')
            .fontSize(11)
            .fontColor(this.getPalette().textTertiary)
          Text(`${this.telemetry.networkRttMs.toFixed(1)}ms`)
            .fontSize(11)
            .fontColor(this.getPalette().textPrimary)
            .fontFeature(VeloxTypography.TABULAR_NUMS)
          Text('·')
            .fontSize(11)
            .fontColor(this.getPalette().textTertiary)
          Text(`${this.telemetry.bitrateMbps.toFixed(1)} Mbps`)
            .fontSize(11)
            .fontColor(this.getPalette().textSecondary)
            .fontFeature(VeloxTypography.TABULAR_NUMS)
        }
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .borderRadius(VeloxRadius.PILL)
        .backgroundColor(this.getPalette().glassFloating)
        .border({ width: 0.6, color: this.getPalette().glassBorder, radius: VeloxRadius.PILL })
        .position({ x: 14, y: 14 })
        .hitTestBehavior(HitTestMode.None)
      }

      if (this.hudExpanded) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('rgba(0, 0, 0, 0.28)')
            .onClick(() => {
              this.toggleDrawer(false);
            })

          Scroll() {
            this.buildExpandedDrawer();
          }
          .scrollBar(BarState.Off)
          .constraintSize({ maxHeight: Math.max(280, this.canvasHeightVp - 40) })
        }
        .width('100%')
        .height('100%')
      } else {
        this.buildCollapsedPill();
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
