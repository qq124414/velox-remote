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
import { VeloxMotion } from '../motion/VeloxMotion';
import { resolveVeloxSymbol, VeloxIcon } from './VeloxIcon';
export { VeloxSegmentControl, VeloxSegmentItem } from './VeloxSegmentControl';

export type VeloxBadgeTone = 'neutral' | 'accent' | 'info' | 'success' | 'warning' | 'danger';

/**
 * Tactile circular icon button modeled on RokCircleIconButton.
 * 36-38vp circle, GPU SymbolGlyph, 0.8vp hairline border or liquid-glass style, ClickEffectLevel.LIGHT.
 */
@Component
export struct VeloxCircleIconButton {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop iconName: string = 'refresh';
  @Prop buttonSize: number = 36;
  @Prop iconSize: number = 16;
  @Prop iconWeight: FontWeight = FontWeight.Medium;
  @Prop highlighted: boolean = false;
  @Prop danger: boolean = false;
  @Prop glass: boolean = false;
  @Prop forceDark: boolean = false;
  @Prop loading: boolean = false;
  @Prop buttonEnabled: boolean = true;
  @Prop rotationAngle: number = 0;

  onTap: () => void = () => {};

  private getPalette(): VeloxColorPalette {
    if (this.forceDark) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private resolvedIconColor(p: VeloxColorPalette): string {
    if (this.danger) {
      return p.danger;
    }
    if (this.highlighted) {
      return p.blueAccent;
    }
    return p.textPrimary;
  }

  private resolvedBgColor(p: VeloxColorPalette): string {
    if (this.danger) {
      return p.dangerSoft;
    }
    if (this.highlighted) {
      return p.blueTint;
    }
    return this.glass ? p.glassFloating : p.cardBg;
  }

  private resolvedBorderColor(p: VeloxColorPalette): string {
    if (this.danger) {
      return p.danger;
    }
    if (this.highlighted) {
      return p.blueAccent;
    }
    return this.glass ? p.glassBorder : p.cardBorder;
  }

  build() {
    Button({ type: ButtonType.Circle, stateEffect: true }) {
      if (this.loading) {
        LoadingProgress()
          .width(this.iconSize)
          .height(this.iconSize)
          .color(this.highlighted ? this.getPalette().blueAccent : this.getPalette().textSecondary)
      } else {
        SymbolGlyph(resolveVeloxSymbol(this.iconName))
          .fontSize(this.iconSize)
          .fontColor([this.resolvedIconColor(this.getPalette())])
          .fontWeight(this.iconWeight)
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .rotate({ angle: this.rotationAngle })
      }
    }
    .width(this.buttonSize)
    .height(this.buttonSize)
    .backgroundColor(this.resolvedBgColor(this.getPalette()))
    .backgroundBlurStyle(this.glass ? BlurStyle.COMPONENT_ULTRA_THIN : BlurStyle.NONE,
      this.glass ? {
        colorMode: this.getPalette().isDark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
        adaptiveColor: AdaptiveColor.DEFAULT,
        scale: 1.0
      } : undefined)
    .border({
      width: this.highlighted ? 1.0 : (this.glass ? 0.6 : 0.8),
      color: this.resolvedBorderColor(this.getPalette()),
      radius: VeloxRadius.PILL
    })
    .shadow(this.glass ? {
      radius: 16,
      color: this.getPalette().glassShadow,
      offsetX: 0,
      offsetY: 4
    } : undefined)
    .enabled(this.buttonEnabled && !this.loading)
    .opacity(this.buttonEnabled ? 1.0 : 0.45)
    .clickEffect(VeloxMotion.tactileLight())
    .onClick(() => {
      this.onTap();
    })
  }
}

/**
 * Monochrome high-contrast capsule CTA (#141414 in Light, #F5F5F7 in Dark),
 * zero neon gradients, with native LoadingProgress support.
 */
@Component
export struct VeloxPrimaryCapsuleButton {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop label: string = '';
  @Prop loadingLabel: string = '';
  @Prop loading: boolean = false;
  @Prop danger: boolean = false;
  @Prop forceDark: boolean = false;
  @Prop fullWidth: boolean = false;
  @Prop buttonHeight: number = 42;
  @Prop buttonEnabled: boolean = true;

  onTap: () => void = () => {};

  private getPalette(): VeloxColorPalette {
    if (this.forceDark) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: VeloxSpacing.SM }) {
        if (this.loading) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(this.danger ? '#FFFFFF' : this.getPalette().accentText)
        }
        Text(this.loading && this.loadingLabel.length > 0 ? this.loadingLabel : this.label)
          .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.danger ? '#FFFFFF' : this.getPalette().accentText)
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
    }
    .width(this.fullWidth ? '100%' : undefined)
    .height(this.buttonHeight)
    .padding({ left: VeloxSpacing.XL, right: VeloxSpacing.XL })
    .backgroundColor(this.danger ? this.getPalette().danger : this.getPalette().accent)
    .enabled(this.buttonEnabled)
    .opacity(this.buttonEnabled ? 1.0 : 0.48)
    .clickEffect(VeloxMotion.tactileLight())
    .onClick(() => {
      this.onTap();
    })
  }
}

/**
 * Secondary soft capsule button (accentSoft fill, textPrimary foreground, zero heavy outline).
 */
@Component
export struct VeloxSecondaryCapsuleButton {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop label: string = '';
  @Prop forceDark: boolean = false;
  @Prop fullWidth: boolean = false;
  @Prop buttonHeight: number = 34;
  @Prop fontSizeVal: number = 13;
  @Prop danger: boolean = false;

  onTap: () => void = () => {};

  private getPalette(): VeloxColorPalette {
    if (this.forceDark) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Button(this.label, { type: ButtonType.Capsule, stateEffect: true })
      .width(this.fullWidth ? '100%' : undefined)
      .height(this.buttonHeight)
      .padding({ left: 16, right: 16 })
      .fontSize(this.fontSizeVal)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.danger ? this.getPalette().danger : this.getPalette().textPrimary)
      .backgroundColor(this.danger ? this.getPalette().dangerSoft : this.getPalette().accentSoft)
      .clickEffect(VeloxMotion.tactileLight())
      .onClick(() => {
        this.onTap();
      })
  }
}

/**
 * Clean Sand Card container: 16vp radius, 0.8vp hairline cardBorder, zero neon glow.
 */
@Component
export struct VeloxSandCard {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop cardPadding: number = VeloxSpacing.LG;
  @Prop cornerRadius: number = VeloxRadius.CARD;
  @Prop useGroupedCard: boolean = false;

  @BuilderParam content: () => void = this.emptyContent;

  @Builder
  private emptyContent(): void {
  }

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Column() {
      this.content();
    }
    .width('100%')
    .padding(this.cardPadding)
    .borderRadius(this.cornerRadius)
    .backgroundColor(this.useGroupedCard ? this.getPalette().groupedCard : this.getPalette().cardBg)
    .border({
      width: 0.8,
      color: this.getPalette().cardBorder,
      radius: this.cornerRadius
    })
  }
}

/**
 * Restrained semantic status pill modeled on RokStatusBadge.
 */
@Component
export struct VeloxStatusBadge {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop label: string = '';
  @Prop tone: VeloxBadgeTone = 'neutral';
  @Prop showDot: boolean = false;
  @Prop compact: boolean = false;
  @Prop forceDark: boolean = false;

  private getPalette(): VeloxColorPalette {
    if (this.forceDark) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private getForeground(p: VeloxColorPalette): string {
    switch (this.tone) {
      case 'accent':
        return p.accentText;
      case 'info':
        return p.blueAccent;
      case 'success':
        return p.success;
      case 'warning':
        return p.warning;
      case 'danger':
        return p.danger;
      default:
        return p.textSecondary;
    }
  }

  private getBackground(p: VeloxColorPalette): string {
    switch (this.tone) {
      case 'accent':
        return p.accent;
      case 'info':
        return p.blueTint;
      case 'success':
        return p.successSoft;
      case 'warning':
        return p.warningSoft;
      case 'danger':
        return p.dangerSoft;
      default:
        return p.inputBg;
    }
  }

  build() {
    Row({ space: 4 }) {
      if (this.showDot) {
        Circle({ width: 6, height: 6 })
          .fill(this.getForeground(this.getPalette()))
      }
      Text(this.label)
        .fontSize(this.compact ? 11 : 11.5)
        .fontWeight(FontWeight.Medium)
        .lineHeight(VeloxTypography.CAPTION_BADGE_LINE_HEIGHT)
        .fontColor(this.getForeground(this.getPalette()))
        .fontFeature(VeloxTypography.TABULAR_NUMS)
        .maxLines(1)
    }
    .padding({
      left: this.compact ? 7 : 9,
      right: this.compact ? 7 : 9,
      top: this.compact ? 2.5 : 3.5,
      bottom: this.compact ? 2.5 : 3.5
    })
    .borderRadius(VeloxRadius.PILL)
    .backgroundColor(this.getBackground(this.getPalette()))
    .alignItems(VerticalAlign.Center)
  }
}

/**
 * Clean centered empty-state card modeled on RokEmptyStateCard.
 */
@Component
export struct VeloxEmptyState {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop iconName: string = 'devices';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop actionLabel: string = '';

  onAction: () => void = () => {};

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Column({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        VeloxIcon({
          name: this.iconName,
          iconSize: 22,
          iconColor: this.getPalette().textSecondary
        })
      }
      .width(46)
      .height(46)
      .borderRadius(23)
      .backgroundColor(this.getPalette().inputBg)

      if (this.title.length > 0) {
        Text(this.title)
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.getPalette().textPrimary)
          .textAlign(TextAlign.Center)
      }

      if (this.subtitle.length > 0) {
        Text(this.subtitle)
          .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
          .lineHeight(19)
          .fontColor(this.getPalette().textSecondary)
          .textAlign(TextAlign.Center)
      }

      if (this.actionLabel.length > 0) {
        VeloxPrimaryCapsuleButton({
          label: this.actionLabel,
          buttonHeight: 36,
          onTap: () => {
            this.onAction();
          }
        })
          .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 20, right: 20, top: 24, bottom: 24 })
    .backgroundColor(this.getPalette().cardBg)
    .borderRadius(VeloxRadius.CARD)
    .border({ width: 0.8, color: this.getPalette().cardBorder, radius: VeloxRadius.CARD })
    .transition(VeloxMotion.inlineCardTransition())
  }
}

/**
 * Calm status indicator dot (green when online, muted neutral when offline).
 */
@Component
export struct OnlinePulseDot {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop online: boolean = false;
  @Prop dotSize: number = 8;

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Circle({ width: this.dotSize, height: this.dotSize })
      .fill(this.online ? this.getPalette().success : this.getPalette().textTertiary)
  }
}
