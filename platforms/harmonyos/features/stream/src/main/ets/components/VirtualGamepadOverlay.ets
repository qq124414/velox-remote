import {
  VeloxColor,
  VeloxMotion,
  VeloxRadius,
  VeloxSpacing
} from '@velox/design_system';
import { veloxCore, VxGamepadButton } from '@velox/core_napi';
import { HardwareInputBridge } from '../input/HardwareInputBridge';

/**
 * Ergonomic Dual-Thumbstick + ABXY + D-Pad + Shoulder Overlay.
 * Uses native system colors/radii and spring return physics.
 */
@Component
export struct VirtualGamepadOverlay {
  @Prop overlayOpacityResting: number = 0.42;

  @State private buttonsMask: number = 0;
  @State private leftStickX: number = 0;
  @State private leftStickY: number = 0;
  @State private rightStickX: number = 0;
  @State private rightStickY: number = 0;
  @State private leftTrigger: number = 0;
  @State private rightTrigger: number = 0;

  @State private leftKnobOffsetX: number = 0;
  @State private leftKnobOffsetY: number = 0;
  @State private rightKnobOffsetX: number = 0;
  @State private rightKnobOffsetY: number = 0;
  @State private leftStickActive: boolean = false;
  @State private rightStickActive: boolean = false;

  private readonly stickRadius: number = 46;
  private readonly inputBridge: HardwareInputBridge = new HardwareInputBridge();

  private emitGamepad(): void {
    veloxCore.sendGamepad(
      0,
      this.buttonsMask,
      this.leftStickX,
      this.leftStickY,
      this.rightStickX,
      this.rightStickY,
      this.leftTrigger,
      this.rightTrigger
    );
  }

  private setButtonState(bit: number, pressed: boolean): void {
    const wasPressed: boolean = (this.buttonsMask & bit) !== 0;
    if (pressed === wasPressed) {
      return;
    }
    if (pressed) {
      this.buttonsMask |= bit;
      this.inputBridge.triggerMicroHaptic(12);
    } else {
      this.buttonsMask &= ~bit;
    }
    this.emitGamepad();
  }

  private setTriggerState(isLeft: boolean, pressed: boolean): void {
    if (isLeft) {
      const next: number = pressed ? 1.0 : 0.0;
      if (this.leftTrigger === next) {
        return;
      }
      this.leftTrigger = next;
    } else {
      const next: number = pressed ? 1.0 : 0.0;
      if (this.rightTrigger === next) {
        return;
      }
      this.rightTrigger = next;
    }
    if (pressed) {
      this.inputBridge.triggerMicroHaptic(14);
    }
    this.emitGamepad();
  }

  private handleStickTouch(isLeft: boolean, evt: TouchEvent): void {
    if (evt.touches.length === 0) {
      return;
    }
    const touch: TouchObject = evt.touches[0];
    if (evt.type === TouchType.Up || evt.type === TouchType.Cancel) {
      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        if (isLeft) {
          this.leftStickActive = false;
          this.leftKnobOffsetX = 0;
          this.leftKnobOffsetY = 0;
          this.leftStickX = 0;
          this.leftStickY = 0;
        } else {
          this.rightStickActive = false;
          this.rightKnobOffsetX = 0;
          this.rightKnobOffsetY = 0;
          this.rightStickX = 0;
          this.rightStickY = 0;
        }
      });
      this.emitGamepad();
      return;
    }

    const center: number = this.stickRadius + 14;
    let dx: number = touch.x - center;
    let dy: number = touch.y - center;
    const dist: number = Math.sqrt(dx * dx + dy * dy);
    if (dist > this.stickRadius) {
      const scale: number = this.stickRadius / dist;
      dx *= scale;
      dy *= scale;
    }

    const normX: number = Math.max(-1, Math.min(1, dx / this.stickRadius));
    const normY: number = Math.max(-1, Math.min(1, dy / this.stickRadius));

    if (isLeft) {
      this.leftStickActive = true;
      this.leftKnobOffsetX = dx;
      this.leftKnobOffsetY = dy;
      this.leftStickX = normX;
      this.leftStickY = normY;
    } else {
      this.rightStickActive = true;
      this.rightKnobOffsetX = dx;
      this.rightKnobOffsetY = dy;
      this.rightStickX = normX;
      this.rightStickY = normY;
    }
    this.emitGamepad();
  }

  @Builder
  private buildFaceButton(label: string, bit: number, accentColor: ResourceColor, size: number = 46) {
    Stack({ alignContent: Alignment.Center }) {
      Text(label)
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor((this.buttonsMask & bit) !== 0 ? VeloxColor.textOnPrimary : VeloxColor.textPrimary)
    }
    .width(size)
    .height(size)
    .borderRadius(VeloxRadius.PILL)
    .backgroundColor((this.buttonsMask & bit) !== 0 ? accentColor : VeloxColor.glassFloating)
    .border({
      width: 1.2,
      color: (this.buttonsMask & bit) !== 0 ? Color.White : VeloxColor.glassBorder,
      radius: VeloxRadius.PILL
    })
    .clip(true)
    .scale({ x: (this.buttonsMask & bit) !== 0 ? 0.94 : 1.0, y: (this.buttonsMask & bit) !== 0 ? 0.94 : 1.0 })
    .animation({ curve: VeloxMotion.SNAPPY })
    .opacity((this.buttonsMask & bit) !== 0 ? 0.88 : this.overlayOpacityResting + 0.14)
    .onTouch((evt: TouchEvent) => {
      if (evt.type === TouchType.Down) {
        this.setButtonState(bit, true);
      } else if (evt.type === TouchType.Up || evt.type === TouchType.Cancel) {
        this.setButtonState(bit, false);
      }
    })
  }

  @Builder
  private buildShoulderButton(label: string, pressed: boolean, onChange: (isPressed: boolean) => void) {
    Stack({ alignContent: Alignment.Center }) {
      Text(label)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(pressed ? VeloxColor.textOnPrimary : VeloxColor.textPrimary)
    }
    .width(64)
    .height(34)
    .borderRadius(VeloxRadius.MD)
    .backgroundColor(pressed ? VeloxColor.accent : VeloxColor.glassFloating)
    .border({
      width: 0.8,
      color: pressed ? VeloxColor.accent : VeloxColor.glassBorder,
      radius: VeloxRadius.MD
    })
    .clip(true)
    .scale({ x: pressed ? 0.94 : 1.0, y: pressed ? 0.94 : 1.0 })
    .animation({ curve: VeloxMotion.SNAPPY })
    .opacity(pressed ? 0.88 : this.overlayOpacityResting + 0.12)
    .onTouch((evt: TouchEvent) => {
      if (evt.type === TouchType.Down) {
        onChange(true);
      } else if (evt.type === TouchType.Up || evt.type === TouchType.Cancel) {
        onChange(false);
      }
    })
  }

  @Builder
  private buildAnalogStick(isLeft: boolean) {
    Stack({ alignContent: Alignment.Center }) {
      Circle({ width: (this.stickRadius + 14) * 2, height: (this.stickRadius + 14) * 2 })
        .fill(VeloxColor.glassFloating)
        .stroke((isLeft ? this.leftStickActive : this.rightStickActive)
          ? VeloxColor.blueAccent
          : VeloxColor.glassBorder)
        .strokeWidth(1.2)

      Stack({ alignContent: Alignment.Center }) {
        Text(isLeft ? 'L' : 'R')
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor((isLeft ? this.leftStickActive : this.rightStickActive)
            ? VeloxColor.textOnPrimary
            : VeloxColor.textPrimary)
      }
      .width(44)
      .height(44)
      .borderRadius(VeloxRadius.PILL)
      .backgroundColor((isLeft ? this.leftStickActive : this.rightStickActive)
        ? VeloxColor.accent
        : VeloxColor.glassChip)
      .border({
        width: 1.0,
        color: VeloxColor.glassChipBorder,
        radius: VeloxRadius.PILL
      })
      .clip(true)
      .translate({
        x: isLeft ? this.leftKnobOffsetX : this.rightKnobOffsetX,
        y: isLeft ? this.leftKnobOffsetY : this.rightKnobOffsetY
      })
    }
    .width((this.stickRadius + 14) * 2)
    .height((this.stickRadius + 14) * 2)
    .opacity((isLeft ? this.leftStickActive : this.rightStickActive) ? 0.86 : this.overlayOpacityResting + 0.14)
    .onTouch((evt: TouchEvent) => {
      this.handleStickTouch(isLeft, evt);
    })
  }

  @Builder
  private buildDpadButton(label: string, bit: number) {
    Stack({ alignContent: Alignment.Center }) {
      Text(label)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor((this.buttonsMask & bit) !== 0 ? VeloxColor.textOnPrimary : VeloxColor.textPrimary)
    }
    .width(36)
    .height(36)
    .borderRadius(VeloxRadius.SM)
    .backgroundColor((this.buttonsMask & bit) !== 0 ? VeloxColor.accent : VeloxColor.glassFloating)
    .border({
      width: 0.8,
      color: VeloxColor.glassBorder,
      radius: VeloxRadius.SM
    })
    .clip(true)
    .scale({ x: (this.buttonsMask & bit) !== 0 ? 0.94 : 1.0, y: (this.buttonsMask & bit) !== 0 ? 0.94 : 1.0 })
    .animation({ curve: VeloxMotion.SNAPPY })
    .opacity((this.buttonsMask & bit) !== 0 ? 0.88 : this.overlayOpacityResting + 0.1)
    .onTouch((evt: TouchEvent) => {
      if (evt.type === TouchType.Down) {
        this.setButtonState(bit, true);
      } else if (evt.type === TouchType.Up || evt.type === TouchType.Cancel) {
        this.setButtonState(bit, false);
      }
    })
  }

  build() {
    Column() {
      Row() {
        Row({ space: VeloxSpacing.SM }) {
          this.buildShoulderButton('LT', this.leftTrigger > 0.5, (p: boolean) => this.setTriggerState(true, p));
          this.buildShoulderButton('LB', (this.buttonsMask & VxGamepadButton.LEFT_SHOULDER) !== 0,
            (p: boolean) => this.setButtonState(VxGamepadButton.LEFT_SHOULDER, p));
        }

        Blank()

        Row({ space: VeloxSpacing.SM }) {
          this.buildShoulderButton('Back', (this.buttonsMask & VxGamepadButton.BACK) !== 0,
            (p: boolean) => this.setButtonState(VxGamepadButton.BACK, p));
          this.buildShoulderButton('Guide', (this.buttonsMask & VxGamepadButton.GUIDE) !== 0,
            (p: boolean) => this.setButtonState(VxGamepadButton.GUIDE, p));
          this.buildShoulderButton('Start', (this.buttonsMask & VxGamepadButton.START) !== 0,
            (p: boolean) => this.setButtonState(VxGamepadButton.START, p));
        }

        Blank()

        Row({ space: VeloxSpacing.SM }) {
          this.buildShoulderButton('RB', (this.buttonsMask & VxGamepadButton.RIGHT_SHOULDER) !== 0,
            (p: boolean) => this.setButtonState(VxGamepadButton.RIGHT_SHOULDER, p));
          this.buildShoulderButton('RT', this.rightTrigger > 0.5, (p: boolean) => this.setTriggerState(false, p));
        }
      }
      .width('100%')
      .padding({ left: 24, right: 24, top: 52 })

      Blank()

      Row() {
        Row({ space: VeloxSpacing.LG }) {
          this.buildAnalogStick(true);

          Column({ space: 4 }) {
            this.buildDpadButton('▲', VxGamepadButton.DPAD_UP);
            Row({ space: 36 }) {
              this.buildDpadButton('◀', VxGamepadButton.DPAD_LEFT);
              this.buildDpadButton('▶', VxGamepadButton.DPAD_RIGHT);
            }
            this.buildDpadButton('▼', VxGamepadButton.DPAD_DOWN);
          }
          .alignItems(HorizontalAlign.Center)
        }
        .alignItems(VerticalAlign.Bottom)

        Blank()

        Row({ space: VeloxSpacing.LG }) {
          this.buildAnalogStick(false);

          Column({ space: 4 }) {
            this.buildFaceButton('Y', VxGamepadButton.Y, VeloxColor.warning);
            Row({ space: 42 }) {
              this.buildFaceButton('X', VxGamepadButton.X, VeloxColor.blueAccent);
              this.buildFaceButton('B', VxGamepadButton.B, VeloxColor.danger);
            }
            this.buildFaceButton('A', VxGamepadButton.A, VeloxColor.success);
          }
          .alignItems(HorizontalAlign.Center)
        }
        .alignItems(VerticalAlign.Bottom)
      }
      .width('100%')
      .padding({ left: 24, right: 24, bottom: 26 })
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
