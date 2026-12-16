import {
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_THEME_MODE,
  resolveVeloxPalette,
  VeloxColorPalette,
  VeloxRadius,
  VeloxSpacing,
  VeloxThemeMode,
  VeloxTypography
} from '../tokens/VeloxTokens';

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
 * Tabular-numeral streaming telemetry cell with restrained Sand semantic colors.
 * Uses fontFeature("'tnum' 1") for zero horizontal jitter at 120Hz+.
 */
@Component
export struct TelemetryChip {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop label: string = '';
  @Prop value: string = '';
  @Prop health: TelemetryHealth = 'neutral';
  @Prop forceDark: boolean = true;

  private getPalette(): VeloxColorPalette {
    if (this.forceDark) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private getValueColor(p: VeloxColorPalette): string {
    switch (this.health) {
      case 'good':
        return p.success;
      case 'warn':
        return p.warning;
      case 'bad':
        return p.danger;
      case 'info':
        return p.blueAccent;
      default:
        return p.textPrimary;
    }
  }

  build() {
    Column({ space: 2 }) {
      Text(this.label)
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.getPalette().textTertiary)
        .maxLines(1)
      Text(this.value)
        .fontSize(VeloxTypography.MONO_TELEMETRY_SIZE)
        .fontWeight(FontWeight.Medium)
        .lineHeight(VeloxTypography.MONO_TELEMETRY_LINE_HEIGHT)
        .fontColor(this.getValueColor(this.getPalette()))
        .fontFeature(VeloxTypography.TABULAR_NUMS)
        .maxLines(1)
    }
    .padding({
      left: VeloxSpacing.SM,
      right: VeloxSpacing.SM,
      top: 5,
      bottom: 5
    })
    .borderRadius(VeloxRadius.SM)
    .backgroundColor(this.getPalette().isDark ? 'rgba(255, 255, 255, 0.06)' : 'rgba(20, 20, 20, 0.04)')
    .border({
      width: 0.6,
      color: this.getPalette().glassBorder,
      radius: VeloxRadius.SM
    })
    .alignItems(HorizontalAlign.Start)
  }
}
