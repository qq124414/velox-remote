import { sensor, vibrator } from '@kit.SensorServiceKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { KeyCode } from '@kit.InputKit';
import {
  veloxCore,
  VxClipboardImageEvent,
  VxGamepadButton,
  VxGyroMode,
  VxImageFormat,
  VxKeyDomain,
  VxKeyModifier,
  VxMouseButton,
  VxPenFlag,
  VxPenPhase,
  VxRumbleEvent
} from '@velox/core_napi';

export type ClipboardPushKind = 'text' | 'image' | 'empty';

/**
 * Hardware Keyboard (VX_KEY_DOMAIN_OHOS), UTF-8 IME Text, Huawei M-Pencil Stylus,
 * Gyroscope Aiming, Game Controller Kit, Vibrator Rumble, and Rich Pasteboard (Text + Image) Bridge.
 * Strictly Layer 2 (@velox/feature_stream): imports ONLY @velox/core_napi and official Huawei Kits.
 */
export class HardwareInputBridge {
  private activeModifiers: number = 0;
  private activeMouseButtons: number = 0;
  private lastSyncedClipboard: string = '';
  private physicalGamepadButtons: number = 0;
  private physLx: number = 0;
  private physLy: number = 0;
  private physRx: number = 0;
  private physRy: number = 0;
  private physLt: number = 0;
  private physRt: number = 0;
  private gamepadListenersRegistered: boolean = false;
  private gyroActive: boolean = false;
  private gyroMode: VxGyroMode = VxGyroMode.OFF;
  private lastGyroTsNs: number = 0;

  /* ==================== Physical Gamepad Bridge (@kit.InputKit) ==================== */

  public startGameControllerKit(): void {
    this.gamepadListenersRegistered = true;
  }

  public stopGameControllerKit(): void {
    if (!this.gamepadListenersRegistered) {
      return;
    }
    this.physicalGamepadButtons = 0;
    this.physLx = 0;
    this.physLy = 0;
    this.physRx = 0;
    this.physRy = 0;
    this.physLt = 0;
    this.physRt = 0;
    this.gamepadListenersRegistered = false;
  }

  private mapGamepadButtonKeyCode(code: number): number {
    if (code === KeyCode.KEYCODE_BUTTON_A) return VxGamepadButton.A;
    if (code === KeyCode.KEYCODE_BUTTON_B) return VxGamepadButton.B;
    if (code === KeyCode.KEYCODE_BUTTON_X) return VxGamepadButton.X;
    if (code === KeyCode.KEYCODE_BUTTON_Y) return VxGamepadButton.Y;
    if (code === KeyCode.KEYCODE_BUTTON_L1) return VxGamepadButton.LEFT_SHOULDER;
    if (code === KeyCode.KEYCODE_BUTTON_R1) return VxGamepadButton.RIGHT_SHOULDER;
    if (code === KeyCode.KEYCODE_BUTTON_SELECT) return VxGamepadButton.BACK;
    if (code === KeyCode.KEYCODE_BUTTON_START) return VxGamepadButton.START;
    if (code === KeyCode.KEYCODE_BUTTON_MODE) return VxGamepadButton.GUIDE;
    if (code === KeyCode.KEYCODE_BUTTON_THUMBL) return VxGamepadButton.LEFT_THUMB;
    if (code === KeyCode.KEYCODE_BUTTON_THUMBR) return VxGamepadButton.RIGHT_THUMB;
    if (code === KeyCode.KEYCODE_DPAD_UP) return VxGamepadButton.DPAD_UP;
    if (code === KeyCode.KEYCODE_DPAD_DOWN) return VxGamepadButton.DPAD_DOWN;
    if (code === KeyCode.KEYCODE_DPAD_LEFT) return VxGamepadButton.DPAD_LEFT;
    if (code === KeyCode.KEYCODE_DPAD_RIGHT) return VxGamepadButton.DPAD_RIGHT;
    return 0;
  }

  private emitPhysicalGamepad(): void {
    veloxCore.sendGamepad(
      0,
      this.physicalGamepadButtons,
      this.physLx,
      this.physLy,
      this.physRx,
      this.physRy,
      this.physLt,
      this.physRt
    );
  }

  /* ==================== Gyroscope Aiming (@kit.SensorServiceKit) ==================== */

  public startGyroAiming(mode: VxGyroMode = VxGyroMode.MOUSE_REL): boolean {
    this.gyroMode = mode;
    if (this.gyroActive) {
      return true;
    }
    try {
      this.lastGyroTsNs = 0;
      sensor.on(
        sensor.SensorId.GYROSCOPE,
        (data: sensor.GyroscopeResponse) => {
          const tsNs: number = data.timestamp;
          let dtSec: number = 0.008;
          if (this.lastGyroTsNs > 0 && tsNs > this.lastGyroTsNs) {
            dtSec = Math.max(0.001, Math.min(0.05, (tsNs - this.lastGyroTsNs) / 1000000000.0));
          }
          this.lastGyroTsNs = tsNs;
          veloxCore.feedGyro(data.x, data.y, data.z, dtSec, this.gyroMode);
        },
        { interval: 8000000 }
      );
      this.gyroActive = true;
      return true;
    } catch (_err) {
      this.gyroActive = false;
      return false;
    }
  }

  public stopGyroAiming(): void {
    if (!this.gyroActive) {
      return;
    }
    try {
      sensor.off(sensor.SensorId.GYROSCOPE);
    } catch (_err) {
      // Ignore cleanup errors
    }
    this.gyroActive = false;
    this.gyroMode = VxGyroMode.OFF;
    this.lastGyroTsNs = 0;
  }

  /* ==================== Cross-OS Keyboard & UTF-8 IME Text ==================== */

  /**
   * Forwards HarmonyOS physical keyboard events directly via vx_client_send_keyboard_ex
   * using VxKeyDomain.OHOS (canonical USB HID translation + smart Cmd <-> Ctrl inside Rust).
   */
  public handleKeyEvent(event: KeyEvent): boolean {
    const pressed: boolean = event.type === KeyType.Down;
    const code: number = event.keyCode;

    if (this.gamepadListenersRegistered) {
      if (code === KeyCode.KEYCODE_BUTTON_L2) {
        this.physLt = pressed ? 1.0 : 0.0;
        this.emitPhysicalGamepad();
        return true;
      }
      if (code === KeyCode.KEYCODE_BUTTON_R2) {
        this.physRt = pressed ? 1.0 : 0.0;
        this.emitPhysicalGamepad();
        return true;
      }
      const padMask: number = this.mapGamepadButtonKeyCode(code);
      if (padMask !== 0) {
        if (pressed) {
          this.physicalGamepadButtons |= padMask;
        } else {
          this.physicalGamepadButtons &= ~padMask;
        }
        this.emitPhysicalGamepad();
        return true;
      }
    }

    if (code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT) {
      this.activeModifiers = pressed
        ? (this.activeModifiers | VxKeyModifier.SHIFT)
        : (this.activeModifiers & ~VxKeyModifier.SHIFT);
    } else if (code === KeyCode.KEYCODE_CTRL_LEFT || code === KeyCode.KEYCODE_CTRL_RIGHT) {
      this.activeModifiers = pressed
        ? (this.activeModifiers | VxKeyModifier.CTRL)
        : (this.activeModifiers & ~VxKeyModifier.CTRL);
    } else if (code === KeyCode.KEYCODE_ALT_LEFT || code === KeyCode.KEYCODE_ALT_RIGHT) {
      this.activeModifiers = pressed
        ? (this.activeModifiers | VxKeyModifier.ALT)
        : (this.activeModifiers & ~VxKeyModifier.ALT);
    } else if (code === KeyCode.KEYCODE_META_LEFT || code === KeyCode.KEYCODE_META_RIGHT) {
      this.activeModifiers = pressed
        ? (this.activeModifiers | VxKeyModifier.META)
        : (this.activeModifiers & ~VxKeyModifier.META);
    }

    veloxCore.sendKeyboardEx(VxKeyDomain.OHOS, code, this.activeModifiers, pressed);
    return true;
  }

  /**
   * Sends a single special HarmonyOS key tap (Backspace, Enter, Tab, Esc, Arrows) via VxKeyDomain.OHOS.
   */
  public sendOhosSpecialKey(ohosKeyCode: number, modifiers: number = 0): void {
    veloxCore.sendKeyboardEx(VxKeyDomain.OHOS, ohosKeyCode, modifiers, true);
    veloxCore.sendKeyboardEx(VxKeyDomain.OHOS, ohosKeyCode, modifiers, false);
  }

  /**
   * Commits full UTF-8 IME text (Chinese phrases, symbols @.!#_, emojis) via vx_client_send_text.
   */
  public commitImeText(utf8Text: string): void {
    if (!utf8Text || utf8Text.length === 0) {
      return;
    }
    veloxCore.sendText(utf8Text);
  }

  /* ==================== Huawei M-Pencil Stylus (vx_client_send_pen) ==================== */

  /**
   * Intercepts Huawei M-Pencil stylus TouchEvents (SourceTool.Pen) and forwards normalized
   * coordinates, pressure, and tilt directly to vx_client_send_pen. Returns true if consumed.
   */
  public handleStylusTouchEvent(event: TouchEvent, viewWidth: number, viewHeight: number): boolean {
    if (event.sourceTool !== SourceTool.Pen || viewWidth <= 0 || viewHeight <= 0) {
      return false;
    }
    const contacts: TouchObject[] = event.changedTouches.length > 0 ? event.changedTouches : event.touches;
    if (contacts.length === 0) {
      return true;
    }
    const pt: TouchObject = contacts[0];
    const normX: number = Math.max(0, Math.min(1, pt.x / viewWidth));
    const normY: number = Math.max(0, Math.min(1, pt.y / viewHeight));
    const pressure: number = Math.max(0, Math.min(1, event.pressure > 0 ? event.pressure : (event.type === TouchType.Up ? 0 : 0.5)));
    const tiltX: number = event.tiltX ?? 0;
    const tiltY: number = event.tiltY ?? 0;

    let phase: VxPenPhase = VxPenPhase.MOVE;
    let buttons: number = VxPenFlag.IN_CONTACT;
    if (event.type === TouchType.Down) {
      phase = VxPenPhase.DOWN;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      phase = VxPenPhase.UP;
      buttons = 0;
    }

    veloxCore.sendPen(normX, normY, pressure, tiltX, tiltY, 0, buttons, phase, false);
    return true;
  }

  /* ==================== Hardware Mouse ==================== */

  public handleMouseEvent(event: MouseEvent, viewWidth: number, viewHeight: number): void {
    if (viewWidth <= 0 || viewHeight <= 0) {
      return;
    }
    const normX: number = Math.max(0, Math.min(1, event.x / viewWidth));
    const normY: number = Math.max(0, Math.min(1, event.y / viewHeight));
    const buttonBit: number = this.mapMouseButton(event.button);

    if (event.action === MouseAction.Press && buttonBit !== 0) {
      this.activeMouseButtons |= buttonBit;
    } else if (event.action === MouseAction.Release && buttonBit !== 0) {
      this.activeMouseButtons &= ~buttonBit;
    }

    veloxCore.sendPointer(normX, normY, this.activeMouseButtons, 0, 0, false);
  }

  /* ==================== Haptics / Rumble ==================== */

  public triggerRumble(event: VxRumbleEvent): void {
    const intensity: number = Math.max(event.lowFreq, event.highFreq);
    if (intensity <= 0.01 || event.durationMs <= 0) {
      try {
        vibrator.stopVibration();
      } catch (_err) {
        // Ignore
      }
      return;
    }
    const clampedDuration: number = Math.max(15, Math.min(2000, Math.round(event.durationMs)));
    try {
      vibrator.startVibration(
        { type: 'time', duration: clampedDuration },
        { id: 0, usage: 'simulateReality' }
      );
    } catch (_err) {
      // Optional motor
    }
  }

  public triggerMicroHaptic(durationMs: number = 12): void {
    try {
      vibrator.startVibration(
        { type: 'time', duration: durationMs },
        { id: 0, usage: 'touch' }
      );
    } catch (_err) {
      // Optional motor
    }
  }

  /* ==================== Rich Clipboard Sync (Text + Image PixelMap) ==================== */

  public applyRemoteClipboard(text: string): void {
    if (!text || text === this.lastSyncedClipboard) {
      return;
    }
    this.lastSyncedClipboard = text;
    try {
      const data: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN,
        text
      );
      pasteboard.getSystemPasteboard().setDataSync(data);
    } catch (_err) {
      // Pasteboard unavailable in background
    }
  }

  /**
   * Decodes an incoming remote clipboard image (RGBA8 or PNG) into a PixelMap
   * and writes it to the HarmonyOS System Pasteboard (MIMETYPE_PIXELMAP).
   */
  public async applyRemoteClipboardImage(evt: VxClipboardImageEvent): Promise<boolean> {
    if (!evt.data || evt.data.byteLength === 0) {
      return false;
    }
    try {
      let pixelMap: image.PixelMap;
      if (evt.format === VxImageFormat.PNG) {
        const src: image.ImageSource = image.createImageSource(evt.data);
        pixelMap = await src.createPixelMap();
        await src.release();
      } else {
        const opts: image.InitializationOptions = {
          size: { width: Math.max(1, evt.width), height: Math.max(1, evt.height) },
          pixelFormat: image.PixelMapFormat.RGBA_8888,
          alphaType: image.AlphaType.UNPREMUL,
          editable: false
        };
        pixelMap = await image.createPixelMap(evt.data, opts);
      }
      const pasteData: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_PIXELMAP,
        pixelMap
      );
      await pasteboard.getSystemPasteboard().setData(pasteData);
      return true;
    } catch (_err) {
      return false;
    }
  }

  /**
   * Reads local HarmonyOS System Pasteboard (Image PixelMap or Plain Text) and pushes to host.
   */
  public async pushLocalClipboardToHost(): Promise<ClipboardPushKind> {
    try {
      const sysBoard: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      const data: pasteboard.PasteData = await sysBoard.getData();
      if (data.hasType(pasteboard.MIMETYPE_PIXELMAP)) {
        const pm: image.PixelMap = data.getPrimaryPixelMap();
        if (pm) {
          const info: image.ImageInfo = await pm.getImageInfo();
          const packer: image.ImagePacker = image.createImagePacker();
          try {
            const pngBuffer: ArrayBuffer = await packer.packing(pm, {
              format: 'image/png',
              quality: 92
            });
            veloxCore.pushClipboardImage(
              pngBuffer,
              info.size.width,
              info.size.height,
              VxImageFormat.PNG
            );
            return 'image';
          } finally {
            await packer.release();
            await pm.release();
          }
        }
      }
      const text: string = data.getPrimaryText();
      if (text && text.length > 0) {
        this.lastSyncedClipboard = text;
        veloxCore.pushClipboardText(text);
        return 'text';
      }
      return 'empty';
    } catch (_err) {
      return 'empty';
    }
  }

  private mapMouseButton(btn: MouseButton): number {
    switch (btn) {
      case MouseButton.Left:
        return VxMouseButton.LEFT;
      case MouseButton.Right:
        return VxMouseButton.RIGHT;
      case MouseButton.Middle:
        return VxMouseButton.MIDDLE;
      case MouseButton.Back:
        return VxMouseButton.X1;
      case MouseButton.Forward:
        return VxMouseButton.X2;
      default:
        return 0;
    }
  }
}
