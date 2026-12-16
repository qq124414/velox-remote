import {
  VeloxColor,
  VeloxRadius,
  VeloxSpacing,
  VeloxTypography
} from '../tokens/VeloxTokens';
import { VeloxMotion } from '../motion/VeloxMotion';

export type TelemetryHealth = 'good' | 'warn' | 'bad' | 'info' | 'neutral';

export function resolveFpsHealth(currentFps: number, targetHz: number): TelemetryHealth {
  const safeTarget: number = targetHz > 0 ? targetHz : 60;
  const ratio: number = currentFps / safeTarget;
  if (ratio >= 0.90) {
    return 'good';
  }
  if (ratio >= 0.60) {
    return 'warn';
  }
  return 'bad';
}

export function resolveRttHealth(rttMs: number): TelemetryHealth {
  if (rttMs < 15) {
    return 'good';
  }
  if (rttMs <= 45) {
    return 'warn';
  }
  return 'bad';
}

export function resolveLossHealth(lossPct: number): TelemetryHealth {
  if (lossPct > 3.0) {
    return 'bad';
  }
  if (lossPct > 1.0) {
    return 'warn';
  }
  return 'good';
}

/**
 * Tabular-numeral streaming telemetry cell with official NumericTextTransition support for integer metrics.
 */
@Component
export struct TelemetryChip {
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop health: TelemetryHealth = 'neutral';
  @Prop numericFlip: boolean = false;

  private getValueColor(): ResourceColor {
    switch (this.health) {
      case 'good':
        return VeloxColor.success;
      case 'warn':
        return VeloxColor.warning;
      case 'bad':
        return VeloxColor.danger;
      case 'info':
        return VeloxColor.blueAccent;
      default:
        return VeloxColor.textPrimary;
    }
  }

  build() {
    Column({ space: 2 }) {
      Text(this.label)
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(VeloxColor.textTertiary)
        .maxLines(1)
      Text(this.value)
        .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
        .fontWeight(FontWeight.Medium)
        .lineHeight(VeloxTypography.MONO_TELEMETRY_LINE_HEIGHT)
        .fontColor(this.getValueColor())
        .fontFeature(VeloxTypography.TABULAR_NUMS)
        .contentTransition(this.numericFlip ? VeloxMotion.numericFlip() : undefined)
        .maxLines(1)
    }
    .padding({
      left: VeloxSpacing.SM,
      right: VeloxSpacing.SM,
      top: 5,
      bottom: 5
    })
    .borderRadius(VeloxRadius.SM)
    .backgroundColor(VeloxColor.glassChip)
    .border({
      width: 0.6,
      color: VeloxColor.glassChipBorder,
      radius: VeloxRadius.SM
    })
    .clip(true)
    .alignItems(HorizontalAlign.Start)
  }
}
