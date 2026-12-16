import { curves } from '@kit.ArkUI';
import { vibrator } from '@kit.SensorServiceKit';

/**
 * Velox Remote Canonical Native Spring Physics & Tactile Helpers for HarmonyOS NEXT.
 * Harmonic oscillator parameters matching docs/DESIGN_SYSTEM.md:
 *   SNAPPY:           R = 0.28s, zeta = 0.82
 *   DRAWER:           R = 0.38s, zeta = 0.84
 *   DOCK_SNAP:        R = 0.42s, zeta = 0.76
 *   INTERACTIVE_DRAG: R = 0.15s, zeta = 0.86, overlap = 0.25
 *   TELEMETRY_TICK:   R = 0.22s, zeta = 1.00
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
        .combine(TransitionEffect.translate({ y: 6 }))
        .combine(TransitionEffect.scale({ x: 0.98, y: 0.98 }))
        .animation({ curve: curves.springMotion(0.24, 0.90) });
    }
    return VeloxMotion.cachedInlineCardTransition;
  }

  static expandRevealTransition(): TransitionEffect {
    if (VeloxMotion.cachedExpandRevealTransition === null) {
      VeloxMotion.cachedExpandRevealTransition = TransitionEffect.OPACITY
        .combine(TransitionEffect.translate({ y: -4 }))
        .animation({ curve: curves.springMotion(0.24, 0.90) });
    }
    return VeloxMotion.cachedExpandRevealTransition;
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
