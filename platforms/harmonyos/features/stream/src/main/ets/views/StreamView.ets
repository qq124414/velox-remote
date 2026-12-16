import { common } from '@kit.AbilityKit';
import { displaySync } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { KeyCode } from '@kit.InputKit';
import {
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  VeloxColor,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSpacing,
  VXL
} from '@velox/design_system';
import {
  createEmptyTelemetrySnapshot,
  VELOX_NATIVE_LIB_NAME,
  VELOX_STREAM_SURFACE_ID,
  veloxCore,
  VxClipboardImageEvent,
  VxCursorUpdate,
  VxGyroMode,
  VxMonitorInfo,
  VxRumbleEvent,
  VxTelemetrySnapshot,
  VxTouchMode,
  VxTouchPhase
} from '@velox/core_napi';
import { ClipboardPushKind, HardwareInputBridge } from '../input/HardwareInputBridge';
import { CaptureResult, ScreenCaptureHelper } from '../capture/ScreenCaptureHelper';
import { FloatingHud, StreamInputMode } from '../components/FloatingHud';
import { VirtualKeymapOverlay } from '../components/VirtualKeymapOverlay';

/**
 * Screen 3: Full-Bleed Zero-Copy XComponent Streaming Canvas.
 * Rendered inside official WithTheme({ colorMode: ThemeColorMode.DARK }) from Index.ets
 * so all system colors, BlurStyles, Sheets, Menus, and Dialogs automatically render in native Dark Mode.
 */
@Component
export struct StreamView {
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop peerLabel: string = '';
  @Prop defaultPinTelemetry: boolean = false;
  @Prop hudIdleOpacity: number = 0.55;
  @Prop autoMatchResolution: boolean = false;
  @Prop defaultSwapCmdCtrl: boolean = true;

  onOpenFiles: () => void = () => {};
  onToggleFullscreen: () => void = () => {};
  onDisconnect: () => void = () => {};

  @State private telemetry: VxTelemetrySnapshot = createEmptyTelemetrySnapshot();
  @State private monitors: VxMonitorInfo[] = [];
  @State private hudExpanded: boolean = false;
  @State private inputMode: StreamInputMode = 'trackpad';
  @State private keymapEditMode: boolean = false;
  @State private softKeyboardVisible: boolean = false;
  @State private pinMiniTelemetry: boolean = false;
  @State private gyroEnabled: boolean = false;
  @State private swapCmdCtrl: boolean = true;
  @State private isRecording: boolean = false;
  @State private imeDraft: string = '';

  @State private canvasWidthVp: number = 390;
  @State private canvasHeightVp: number = 844;

  @State private cursorVisible: boolean = false;
  @State private cursorX: number = 0;
  @State private cursorY: number = 0;
  @State private cursorWidth: number = 24;
  @State private cursorHeight: number = 24;
  @State private cursorPixelMap: image.PixelMap | undefined = undefined;

  private readonly xComponentController: XComponentController = new XComponentController();
  private readonly inputBridge: HardwareInputBridge = new HardwareInputBridge();
  private readonly captureHelper: ScreenCaptureHelper = new ScreenCaptureHelper();
  private readonly cursorCache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private backDisplaySync: displaySync.DisplaySync | undefined = undefined;
  private telemetryTimerId: number = -1;
  private zeroFpsTicks: number = 0;
  private lastCursorShapeHash: string = '';
  private capabilitiesAdvertised: boolean = false;

  aboutToAppear(): void {
    this.pinMiniTelemetry = this.defaultPinTelemetry;
    this.swapCmdCtrl = this.defaultSwapCmdCtrl;

    veloxCore.setNativeTouchForwarding(false);
    veloxCore.setSurfaceTouchMode(VxTouchMode.TRACKPAD);
    veloxCore.setKeymapPolicy(this.swapCmdCtrl);
    veloxCore.setReconnectPolicy(true, 30000);
    this.advertiseCapabilities();

    this.registerEngineCallbacks();
    this.inputBridge.startGameControllerKit();
    this.startDisplaySyncInertiaTicker();
    this.startTelemetryPoller();
    veloxCore.requestKeyframe();
  }

  aboutToDisappear(): void {
    this.stopTelemetryPoller();
    this.stopDisplaySyncInertiaTicker();
    this.inputBridge.stopGyroAiming();
    this.inputBridge.stopGameControllerKit();
    void this.captureHelper.cleanupRecorder();
    veloxCore.setCallbacks({
      onClipboardText: undefined,
      onClipboardImage: undefined,
      onClipboardFiles: undefined,
      onRumble: undefined,
      onCursorUpdate: undefined
    });
    this.releaseCursorCache();
  }

  private advertiseCapabilities(): void {
    veloxCore.setCapabilities({
      nativeWidth: Math.round(vp2px(this.canvasWidthVp)),
      nativeHeight: Math.round(vp2px(this.canvasHeightVp)),
      nativeHz: 120,
      supportsYuv444: false,
      supportsAv1: true,
      supportsHdr: true,
      autoMatchResolution: this.autoMatchResolution,
      viewOnly: false
    });
    this.capabilitiesAdvertised = true;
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

  private registerEngineCallbacks(): void {
    veloxCore.setCallbacks({
      onClipboardText: (text: string) => {
        this.inputBridge.applyRemoteClipboard(text);
      },
      onClipboardImage: (img: VxClipboardImageEvent) => {
        this.inputBridge.applyRemoteClipboardImage(img).then((ok: boolean) => {
          if (ok) {
            this.showToast(this.t('hud.clipboard.imageReceived'), 1400);
          }
        });
      },
      onClipboardFiles: (paths: string[]) => {
        if (paths.length > 0) {
          this.inputBridge.applyRemoteClipboard(paths.join('\n'));
        }
      },
      onRumble: (event: VxRumbleEvent) => {
        this.inputBridge.triggerRumble(event);
      },
      onCursorUpdate: (cursor: VxCursorUpdate) => {
        this.handleCursorUpdate(cursor);
      }
    });
  }

  private handleCursorUpdate(cursor: VxCursorUpdate): void {
    this.cursorVisible = cursor.visible;
    this.cursorX = Math.max(0, cursor.normX * this.canvasWidthVp - cursor.hotX);
    this.cursorY = Math.max(0, cursor.normY * this.canvasHeightVp - cursor.hotY);
    if (cursor.width > 0 && cursor.height > 0) {
      this.cursorWidth = cursor.width;
      this.cursorHeight = cursor.height;
    }

    if (cursor.shapeHash.length > 0 && cursor.shapeHash === this.lastCursorShapeHash) {
      return;
    }
    this.lastCursorShapeHash = cursor.shapeHash;

    const cached: image.PixelMap | undefined = this.cursorCache.get(cursor.shapeHash);
    if (cached !== undefined) {
      this.cursorPixelMap = cached;
      return;
    }

    if (cursor.hasBitmap && cursor.bgraBuffer && cursor.width > 0 && cursor.height > 0) {
      const opts: image.InitializationOptions = {
        size: { width: cursor.width, height: cursor.height },
        pixelFormat: image.PixelMapFormat.BGRA_8888,
        alphaType: image.AlphaType.UNPREMUL,
        editable: false
      };
      image.createPixelMap(cursor.bgraBuffer, opts).then((pm: image.PixelMap) => {
        if (this.cursorCache.size >= 32) {
          this.releaseCursorCache();
        }
        this.cursorCache.set(cursor.shapeHash, pm);
        this.cursorPixelMap = pm;
      }).catch(() => {
        // Pointer dot fallback
      });
    }
  }

  private releaseCursorCache(): void {
    this.cursorCache.forEach((pm: image.PixelMap) => {
      try {
        pm.release();
      } catch (_err) {
        // Ignore
      }
    });
    this.cursorCache.clear();
    this.cursorPixelMap = undefined;
  }

  private startDisplaySyncInertiaTicker(): void {
    try {
      const ds: displaySync.DisplaySync = displaySync.create();
      ds.setExpectedFrameRateRange({ expected: 120, min: 60, max: 120 });
      ds.on('frame', (frameInfo: displaySync.IntervalInfo) => {
        const tsMs: number = Math.floor(frameInfo.timestamp / 1000000);
        veloxCore.tickTouchInertia(tsMs);
      });
      ds.start();
      this.backDisplaySync = ds;
    } catch (_err) {
      // Safe fallback
    }
  }

  private stopDisplaySyncInertiaTicker(): void {
    if (this.backDisplaySync !== undefined) {
      try {
        this.backDisplaySync.stop();
        this.backDisplaySync.off('frame');
      } catch (_err) {
        // Ignore
      }
      this.backDisplaySync = undefined;
    }
  }

  private startTelemetryPoller(): void {
    this.telemetry = veloxCore.getTelemetry();
    this.monitors = veloxCore.pollMonitors();
    this.zeroFpsTicks = 0;
    this.telemetryTimerId = setInterval(() => {
      const snap: VxTelemetrySnapshot = veloxCore.getTelemetry();
      const mons: VxMonitorInfo[] = veloxCore.pollMonitors();
      if (snap.currentFps < 0.5) {
        this.zeroFpsTicks += 1;
        // Periodically request an IDR keyframe until the first frame decodes onto XComponent.
        if (this.zeroFpsTicks === 1 || this.zeroFpsTicks % 3 === 0) {
          veloxCore.requestKeyframe();
        }
      } else {
        this.zeroFpsTicks = 0;
      }
      this.getUIContext().animateTo({ curve: VeloxMotion.TELEMETRY_TICK }, () => {
        this.telemetry = snap;
      });
      if (mons.length > 0) {
        this.monitors = mons;
      }
    }, 250);
  }

  private stopTelemetryPoller(): void {
    if (this.telemetryTimerId !== -1) {
      clearInterval(this.telemetryTimerId);
      this.telemetryTimerId = -1;
    }
  }

  private mapTouchPhase(type: TouchType): VxTouchPhase {
    switch (type) {
      case TouchType.Down:
        return VxTouchPhase.DOWN;
      case TouchType.Move:
        return VxTouchPhase.MOVE;
      case TouchType.Up:
        return VxTouchPhase.UP;
      default:
        return VxTouchPhase.CANCEL;
    }
  }

  private handleCanvasTouch(event: TouchEvent): void {
    if (this.inputBridge.handleStylusTouchEvent(event, this.canvasWidthVp, this.canvasHeightVp)) {
      return;
    }
    if (this.inputMode === 'keymap' && this.keymapEditMode) {
      return;
    }
    const mode: VxTouchMode = this.inputMode === 'direct' ? VxTouchMode.DIRECT : VxTouchMode.TRACKPAD;
    const phase: VxTouchPhase = this.mapTouchPhase(event.type);
    const tsMs: number = Math.floor(event.timestamp / 1000000);

    const contacts: TouchObject[] = event.changedTouches.length > 0 ? event.changedTouches : event.touches;
    for (let i: number = 0; i < contacts.length; i++) {
      const pt: TouchObject = contacts[i];
      veloxCore.feedTouch(mode, pt.id, phase, pt.x, pt.y, this.canvasWidthVp, this.canvasHeightVp, tsMs);
    }
  }

  private toggleGyroAiming(): void {
    if (this.gyroEnabled) {
      this.inputBridge.stopGyroAiming();
      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.gyroEnabled = false;
      });
    } else {
      const started: boolean = this.inputBridge.startGyroAiming(VxGyroMode.MOUSE_REL);
      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.gyroEnabled = started;
      });
    }
  }

  private toggleSwapCmdCtrl(): void {
    const next: boolean = !this.swapCmdCtrl;
    this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.swapCmdCtrl = next;
    });
    veloxCore.setKeymapPolicy(next);
  }

  private async handleCaptureScreenshot(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    const surfaceId: string = this.xComponentController.getXComponentSurfaceId() || VELOX_STREAM_SURFACE_ID;
    const res: CaptureResult = await this.captureHelper.captureSurfaceScreenshot(ctx, surfaceId);
    this.showToast(res.ok ? this.t('hud.tools.screenshotSaved') : this.t('hud.tools.screenshotFailed'), 1600);
  }

  private async handleToggleRecording(): Promise<void> {
    if (this.isRecording) {
      const res: CaptureResult = await this.captureHelper.stopRecording();
      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.isRecording = false;
      });
      if (res.ok) {
        this.showToast(this.t('hud.tools.recordSaved'), 1600);
      }
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const w: number = this.telemetry.remoteWidth > 0 ? this.telemetry.remoteWidth : 1920;
    const h: number = this.telemetry.remoteHeight > 0 ? this.telemetry.remoteHeight : 1080;
    const fps: number = this.telemetry.remoteHz > 0 ? this.telemetry.remoteHz : 60;
    const res: CaptureResult = await this.captureHelper.startRecording(ctx, w, h, fps);
    this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.isRecording = res.ok;
    });
    this.showToast(res.ok ? this.t('hud.tools.recordStarted') : this.t('hud.tools.recordUnavailable'), 1600);
  }

  private submitImeDraft(sendEnterAfter: boolean = false): void {
    if (this.imeDraft.length > 0) {
      this.inputBridge.commitImeText(this.imeDraft);
      this.imeDraft = '';
    }
    if (sendEnterAfter) {
      this.inputBridge.sendOhosSpecialKey(KeyCode.KEYCODE_ENTER);
    }
  }

  @Builder
  private buildSpecialKeyChip(label: string, onTap: () => void) {
    Button(label, { type: ButtonType.Capsule, buttonStyle: ButtonStyleMode.NORMAL, controlSize: ControlSize.SMALL, stateEffect: true })
      .height(30)
      .padding({ left: 12, right: 12 })
      .fontSize(12)
      .fontColor(VeloxColor.textPrimary)
      .backgroundColor(VeloxColor.glassChip)
      .clickEffect(VeloxMotion.tactileLight())
      .onClick(() => onTap())
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 1. Full-Bleed Zero-Copy Hardware Video Surface
      XComponent({
        id: VELOX_STREAM_SURFACE_ID,
        type: XComponentType.SURFACE,
        libraryname: VELOX_NATIVE_LIB_NAME,
        controller: this.xComponentController
      })
        .width('100%')
        .height('100%')
        .backgroundColor(Color.Black)
        .onTouch((evt: TouchEvent) => {
          this.handleCanvasTouch(evt);
        })
        .onMouse((evt: MouseEvent) => {
          this.inputBridge.handleMouseEvent(evt, this.canvasWidthVp, this.canvasHeightVp);
        })

      // 2. Separated Hardware Cursor Layer
      if (this.cursorVisible) {
        if (this.cursorPixelMap !== undefined) {
          Image(this.cursorPixelMap)
            .width(this.cursorWidth)
            .height(this.cursorHeight)
            .position({ x: this.cursorX, y: this.cursorY })
            .hitTestBehavior(HitTestMode.None)
        } else {
          Circle({ width: 12, height: 12 })
            .fill(Color.White)
            .stroke(Color.Black)
            .strokeWidth(1.5)
            .position({ x: this.cursorX, y: this.cursorY })
            .hitTestBehavior(HitTestMode.None)
        }
      }

      // 3. Data-Driven Custom Virtual Keymap Overlay
      if (this.inputMode === 'keymap' && !this.hudExpanded) {
        VirtualKeymapOverlay({
          canvasWidthVp: this.canvasWidthVp,
          canvasHeightVp: this.canvasHeightVp,
          editMode: $keymapEditMode,
          onToggleGyroFromWidget: () => {
            this.toggleGyroAiming();
          }
        })
      }

      // 4. Full UTF-8 CJK / Password-Symbol IME Soft Keyboard Bar
      if (this.softKeyboardVisible) {
        Column({ space: 8 }) {
          Row({ space: VeloxSpacing.SM }) {
            TextInput({ placeholder: this.t('stream.kb_placeholder'), text: this.imeDraft })
              .height(40)
              .layoutWeight(1)
              .fontSize(13.5)
              .fontColor(VeloxColor.textPrimary)
              .placeholderColor(VeloxColor.textTertiary)
              .caretColor(VeloxColor.blueAccent)
              .backgroundColor(VeloxColor.inputBg)
              .borderRadius(VeloxRadius.INPUT)
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .onChange((val: string) => {
                this.imeDraft = val;
              })
              .onSubmit(() => {
                this.submitImeDraft(true);
              })

            VeloxPrimaryCapsuleButton({
              label: this.t('hud.input.sendTextBtn'),
              buttonHeight: 40,
              onTap: () => {
                this.submitImeDraft(false);
              }
            })

            VeloxSecondaryCapsuleButton({
              label: this.t('stream.done'),
              buttonHeight: 40,
              onTap: () => {
                this.submitImeDraft(false);
                this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                  this.softKeyboardVisible = false;
                });
              }
            })
          }
          .width('100%')

          Row({ space: 6 }) {
            this.buildSpecialKeyChip('⌫', () => this.inputBridge.sendOhosSpecialKey(KeyCode.KEYCODE_DEL));
            this.buildSpecialKeyChip('Tab', () => this.inputBridge.sendOhosSpecialKey(KeyCode.KEYCODE_TAB));
            this.buildSpecialKeyChip('Esc', () => this.inputBridge.sendOhosSpecialKey(KeyCode.KEYCODE_ESCAPE));
            this.buildSpecialKeyChip('Enter', () => this.submitImeDraft(true));
          }
          .width('100%')
        }
        .width('92%')
        .constraintSize({ maxWidth: 480 })
        .padding(VeloxSpacing.MD)
        .borderRadius(VeloxRadius.CARD)
        .backgroundColor(VeloxColor.glassFloating)
        .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, { colorMode: ThemeColorMode.DARK })
        .border({ width: 0.6, color: VeloxColor.glassBorder, radius: VeloxRadius.CARD })
        .clip(true)
        .transition(VeloxMotion.floatingPanelTransition())
        .position({
          x: Math.max(12, (this.canvasWidthVp - Math.min(this.canvasWidthVp * 0.92, 480)) / 2),
          y: this.canvasHeightVp - 114
        })
      }

      // 5. Liquid-Glass Floating Pill & Grouped 1st-Level Quick Control Drawer
      FloatingHud({
        peerLabel: this.peerLabel,
        canvasWidthVp: this.canvasWidthVp,
        canvasHeightVp: this.canvasHeightVp,
        nativePixelWidth: vp2px(this.canvasWidthVp),
        nativePixelHeight: vp2px(this.canvasHeightVp),
        telemetry: this.telemetry,
        monitors: this.monitors,
        isRecording: this.isRecording,
        gyroEnabled: this.gyroEnabled,
        swapCmdCtrl: this.swapCmdCtrl,
        hudExpanded: $hudExpanded,
        inputMode: $inputMode,
        keymapEditMode: $keymapEditMode,
        softKeyboardVisible: $softKeyboardVisible,
        pinMiniTelemetry: $pinMiniTelemetry,
        idleOpacity: this.hudIdleOpacity,
        onSyncClipboard: () => {
          this.inputBridge.pushLocalClipboardToHost().then((kind: ClipboardPushKind) => {
            const msg: string = kind === 'image'
              ? this.t('hud.clipboard.imageSent')
              : (kind === 'text' ? this.t('stream.clipboard_sent') : this.t('stream.clipboard_empty'));
            this.showToast(msg, 1500);
          });
        },
        onOpenFiles: () => this.onOpenFiles(),
        onToggleFullscreen: () => this.onToggleFullscreen(),
        onToggleGyro: () => this.toggleGyroAiming(),
        onToggleSwapCmdCtrl: () => this.toggleSwapCmdCtrl(),
        onCaptureScreenshot: () => {
          void this.handleCaptureScreenshot();
        },
        onToggleRecording: () => {
          void this.handleToggleRecording();
        },
        onDisconnect: () => this.onDisconnect()
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
    .focusable(true)
    .defaultFocus(true)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w: number = Number(newVal.width);
      const h: number = Number(newVal.height);
      if (w > 0 && h > 0) {
        const changed: boolean = Math.abs(w - this.canvasWidthVp) > 2 || Math.abs(h - this.canvasHeightVp) > 2;
        this.canvasWidthVp = w;
        this.canvasHeightVp = h;
        if (changed || !this.capabilitiesAdvertised) {
          this.advertiseCapabilities();
        }
      }
    })
    .onKeyEvent((evt: KeyEvent) => {
      if (evt.keyCode === KeyCode.KEYCODE_ESCAPE && this.hudExpanded && evt.type === KeyType.Down) {
        this.getUIContext().animateTo({ curve: VeloxMotion.drawerSpring }, () => {
          this.hudExpanded = false;
        });
        return;
      }
      this.inputBridge.handleKeyEvent(evt);
    })
  }
}
