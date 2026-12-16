import { curves } from '@kit.ArkUI';
import { vibrator } from '@kit.SensorServiceKit';

/**
 * Velox Remote Official HarmonyOS Spring Physics, Symbol Effects & Numeric Flip Transitions.
 * Built strictly on @kit.ArkUI curves, ClickEffect, TransitionEffect, SymbolEffect, and NumericTextTransition.
 */
export class VeloxMotion {
  static readonly SNAPPY: ICurve = curves.springMotion(0.28, 0.82);
  static readonly DRAWER: ICurve = curves.springMotion(0.38, 0.84);
  static readonly DOCK_SNAP: ICurve = curves.springMotion(0.42, 0.76);
  static readonly INTERACTIVE_DRAG: ICurve = curves.responsiveSpringMotion(0.15, 0.86, 0.25);
  static readonly TELEMETRY_TICK: ICurve = curves.springMotion(0.22, 1.0);

  static readonly snappySpring: ICurve = VeloxMotion.SNAPPY;
  static readonly drawerSpring: ICurve = VeloxMotion.DRAWER;
  static readonly dockSnapSpring: ICurve = VeloxMotion.DOCK_SNAP;
  static readonly interactiveDragSpring: ICurve = VeloxMotion.INTERACTIVE_DRAG;
  static readonly telemetryTickSpring: ICurve = VeloxMotion.TELEMETRY_TICK;

  static readonly HUD_GEOMETRY_ID: string = 'velox_hud_morph';

  private static cachedInlineCardTransition: TransitionEffect | null = null;
  private static cachedExpandRevealTransition: TransitionEffect | null = null;
  private static cachedFloatingPanelTransition: TransitionEffect | null = null;
  private static cachedNumericFlip: NumericTextTransition | null = null;

  static tactileLight(): ClickEffect {
    return {
      level: ClickEffectLevel.LIGHT,
      scale: 0.96
    };
  }

  static tactileFirm(): ClickEffect {
    return {
      level: ClickEffectLevel.MIDDLE,
      scale: 0.94
    };
  }

  static inlineCardTransition(): TransitionEffect {
    if (VeloxMotion.cachedInlineCardTransition === null) {
      VeloxMotion.cachedInlineCardTransition = TransitionEffect.OPACITY
        .combine(TransitionEffect.translate({ y: 8 }))
        .combine(TransitionEffect.scale({ x: 0.97, y: 0.97 }))
        .animation({ curve: VeloxMotion.SNAPPY });
    }
    return VeloxMotion.cachedInlineCardTransition;
  }

  static expandRevealTransition(): TransitionEffect {
    if (VeloxMotion.cachedExpandRevealTransition === null) {
      VeloxMotion.cachedExpandRevealTransition = TransitionEffect.OPACITY
        .combine(TransitionEffect.translate({ y: -6 }))
        .combine(TransitionEffect.scale({ x: 0.98, y: 0.98 }))
        .animation({ curve: VeloxMotion.SNAPPY });
    }
    return VeloxMotion.cachedExpandRevealTransition;
  }

  static floatingPanelTransition(): TransitionEffect {
    if (VeloxMotion.cachedFloatingPanelTransition === null) {
      VeloxMotion.cachedFloatingPanelTransition = TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.94, y: 0.94 }))
        .combine(TransitionEffect.translate({ y: 12 }))
        .animation({ curve: VeloxMotion.DRAWER });
    }
    return VeloxMotion.cachedFloatingPanelTransition;
  }

  static numericFlip(): NumericTextTransition {
    if (VeloxMotion.cachedNumericFlip === null) {
      VeloxMotion.cachedNumericFlip = new NumericTextTransition({
        flipDirection: FlipDirection.DOWN,
        enableBlur: true
      });
    }
    return VeloxMotion.cachedNumericFlip;
  }

  static symbolBounce(): BounceSymbolEffect {
    return new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP);
  }

  static symbolReplace(): ReplaceSymbolEffect {
    return new ReplaceSymbolEffect(EffectScope.WHOLE);
  }

  static symbolScale(): ScaleSymbolEffect {
    return new ScaleSymbolEffect(EffectScope.WHOLE, EffectDirection.UP);
  }

  static hapticTap(): void {
    try {
      void vibrator.startVibration(
        { type: 'time', duration: 10 },
        { id: 0, usage: 'touch' }
      );
    } catch (_err) {
      // Optional haptic motor
    }
  }
}
