import {
  VeloxColor,
  VeloxRadius,
  VeloxSpacing,
  VeloxTypography
} from '../tokens/VeloxTokens';
import { VeloxMotion } from '../motion/VeloxMotion';
import { resolveVeloxSymbol, VeloxIcon, VeloxSymbolEffectKind } from './VeloxIcon';
export { VeloxSegmentControl, VeloxSegmentItem } from './VeloxSegmentControl';

export type VeloxBadgeTone = 'neutral' | 'accent' | 'info' | 'success' | 'warning' | 'danger';

/**
 * Native HarmonyOS circular icon button backed by ButtonType.Circle, ButtonStyleMode,
 * ButtonRole, SymbolEffect, ClickEffect, and HoverEffect.
 */
@Component
export struct VeloxCircleIconButton {
  @Prop iconName: string = 'refresh';
  @Prop buttonSize: number = 36;
  @Prop iconSize: number = 16;
  @Prop iconWeight: FontWeight = FontWeight.Medium;
  @Prop highlighted: boolean = false;
  @Prop danger: boolean = false;
  @Prop glass: boolean = false;
  @Prop loading: boolean = false;
  @Prop buttonEnabled: boolean = true;
  @Prop effectKind: VeloxSymbolEffectKind = 'none';
  @Prop effectTrigger: number = -1;

  onTap: () => void = () => {};

  private resolvedIconColor(): ResourceColor {
    if (this.danger) {
      return VeloxColor.danger;
    }
    if (this.highlighted) {
      return VeloxColor.blueAccent;
    }
    return VeloxColor.iconPrimary;
  }

  private resolvedBgColor(): ResourceColor {
    if (this.danger) {
      return VeloxColor.dangerSoft;
    }
    if (this.highlighted) {
      return VeloxColor.blueTint;
    }
    return this.glass ? VeloxColor.glassFloating : VeloxColor.inputBg;
  }

  private buildSymbolEffect(): SymbolEffect {
    if (this.effectKind === 'bounce') {
      return VeloxMotion.symbolBounce();
    }
    if (this.effectKind === 'replace') {
      return VeloxMotion.symbolReplace();
    }
    if (this.effectKind === 'scale') {
      return VeloxMotion.symbolScale();
    }
    return new SymbolEffect();
  }

  build() {
    Button({
      type: ButtonType.Circle,
      buttonStyle: ButtonStyleMode.NORMAL,
      role: this.danger ? ButtonRole.ERROR : ButtonRole.NORMAL,
      stateEffect: true
    }) {
      if (this.loading) {
        LoadingProgress()
          .width(this.iconSize)
          .height(this.iconSize)
          .color(this.highlighted ? VeloxColor.blueAccent : VeloxColor.iconSecondary)
      } else {
        SymbolGlyph(resolveVeloxSymbol(this.iconName))
          .fontSize(this.iconSize)
          .fontColor([this.resolvedIconColor()])
          .fontWeight(this.iconWeight)
          .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          .symbolEffect(this.buildSymbolEffect(), this.effectKind === 'none' ? -1 : this.effectTrigger)
      }
    }
    .width(this.buttonSize)
    .height(this.buttonSize)
    .backgroundColor(this.resolvedBgColor())
    .backgroundBlurStyle(
      this.glass ? BlurStyle.COMPONENT_ULTRA_THIN : BlurStyle.NONE,
      this.glass ? { colorMode: ThemeColorMode.SYSTEM, adaptiveColor: AdaptiveColor.DEFAULT, scale: 1.0 } : undefined
    )
    .border(this.glass ? { width: 0.6, color: VeloxColor.glassBorder, radius: VeloxRadius.PILL } : undefined)
    .enabled(this.buttonEnabled && !this.loading)
    .opacity(this.buttonEnabled ? 1.0 : 0.45)
    .clickEffect(VeloxMotion.tactileLight())
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => {
      this.onTap();
    })
  }
}

/**
 * Native HarmonyOS emphasized capsule CTA using official ButtonStyleMode.EMPHASIZED & ButtonRole.
 */
@Component
export struct VeloxPrimaryCapsuleButton {
  @Prop label: string = '';
  @Prop loadingLabel: string = '';
  @Prop loading: boolean = false;
  @Prop danger: boolean = false;
  @Prop fullWidth: boolean = false;
  @Prop buttonHeight: number = 44;
  @Prop buttonEnabled: boolean = true;

  onTap: () => void = () => {};

  build() {
    Button({
      type: ButtonType.Capsule,
      buttonStyle: ButtonStyleMode.EMPHASIZED,
      role: this.danger ? ButtonRole.ERROR : ButtonRole.NORMAL,
      controlSize: this.buttonHeight <= 36 ? ControlSize.SMALL : ControlSize.NORMAL,
      stateEffect: true
    }) {
      Row({ space: VeloxSpacing.SM }) {
        if (this.loading) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(VeloxColor.textOnPrimary)
        }
        Text(this.loading && this.loadingLabel.length > 0 ? this.loadingLabel : this.label)
          .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textOnPrimary)
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
    }
    .width(this.fullWidth ? '100%' : undefined)
    .height(this.buttonHeight)
    .padding({ left: VeloxSpacing.XL, right: VeloxSpacing.XL })
    .enabled(this.buttonEnabled)
    .opacity(this.buttonEnabled ? 1.0 : 0.48)
    .clickEffect(VeloxMotion.tactileLight())
    .hoverEffect(HoverEffect.Scale)
    .onClick(() => {
      this.onTap();
    })
  }
}

/**
 * Native HarmonyOS secondary capsule button using official ButtonStyleMode.NORMAL & ButtonRole.
 */
@Component
export struct VeloxSecondaryCapsuleButton {
  @Prop label: string = '';
  @Prop fullWidth: boolean = false;
  @Prop buttonHeight: number = 34;
  @Prop fontSizeVal: number = 13;
  @Prop danger: boolean = false;

  onTap: () => void = () => {};

  build() {
    Button(this.label, {
      type: ButtonType.Capsule,
      buttonStyle: ButtonStyleMode.NORMAL,
      role: this.danger ? ButtonRole.ERROR : ButtonRole.NORMAL,
      controlSize: this.buttonHeight <= 34 ? ControlSize.SMALL : ControlSize.NORMAL,
      stateEffect: true
    })
      .width(this.fullWidth ? '100%' : undefined)
      .height(this.buttonHeight)
      .padding({ left: 16, right: 16 })
      .fontSize(this.fontSizeVal)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.danger ? VeloxColor.danger : VeloxColor.textPrimary)
      .backgroundColor(this.danger ? VeloxColor.dangerSoft : VeloxColor.accentSoft)
      .clickEffect(VeloxMotion.tactileLight())
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => {
        this.onTap();
      })
  }
}

/**
 * Official HarmonyOS card container: $r('sys.float.corner_radius_level10') (20vp) continuous card radius,
 * $r('sys.color.comp_background_list_card') adaptive surface, and strict clip(true).
 */
@Component
export struct VeloxSandCard {
  @Prop cardPadding: number = VeloxSpacing.LG;
  @Prop cornerRadius: Length = VeloxRadius.CARD;

  @BuilderParam content: () => void = this.emptyContent;

  @Builder
  private emptyContent(): void {
  }

  build() {
    Column() {
      this.content();
    }
    .width('100%')
    .padding(this.cardPadding)
    .borderRadius(this.cornerRadius)
    .backgroundColor(VeloxColor.cardBg)
    .clip(true)
  }
}

/**
 * Semantic status pill backed by native HarmonyOS adaptive semantic color resources.
 */
@Component
export struct VeloxStatusBadge {
  @Prop label: string = '';
  @Prop tone: VeloxBadgeTone = 'neutral';
  @Prop showDot: boolean = false;
  @Prop compact: boolean = false;

  private getForeground(): ResourceColor {
    switch (this.tone) {
      case 'accent':
        return VeloxColor.textOnPrimary;
      case 'info':
        return VeloxColor.blueAccent;
      case 'success':
        return VeloxColor.success;
      case 'warning':
        return VeloxColor.warning;
      case 'danger':
        return VeloxColor.danger;
      default:
        return VeloxColor.textSecondary;
    }
  }

  private getBackground(): ResourceColor {
    switch (this.tone) {
      case 'accent':
        return VeloxColor.accent;
      case 'info':
        return VeloxColor.blueTint;
      case 'success':
        return VeloxColor.successSoft;
      case 'warning':
        return VeloxColor.warningSoft;
      case 'danger':
        return VeloxColor.dangerSoft;
      default:
        return VeloxColor.inputBg;
    }
  }

  build() {
    Row({ space: 4 }) {
      if (this.showDot) {
        Circle({ width: 6, height: 6 })
          .fill(this.getForeground())
      }
      Text(this.label)
        .fontSize(this.compact ? 11 : 12)
        .fontWeight(FontWeight.Medium)
        .lineHeight(VeloxTypography.CAPTION_BADGE_LINE_HEIGHT)
        .fontColor(this.getForeground())
        .fontFeature(VeloxTypography.TABULAR_NUMS)
        .maxLines(1)
    }
    .padding({
      left: this.compact ? 8 : 10,
      right: this.compact ? 8 : 10,
      top: this.compact ? 3 : 4,
      bottom: this.compact ? 3 : 4
    })
    .borderRadius(VeloxRadius.PILL)
    .backgroundColor(this.getBackground())
    .clip(true)
    .alignItems(VerticalAlign.Center)
  }
}

/**
 * Clean centered empty-state card with official system card radius, clip, and spring entry transition.
 */
@Component
export struct VeloxEmptyState {
  @Prop iconName: string = 'devices';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop actionLabel: string = '';

  onAction: () => void = () => {};

  build() {
    Column({ space: 10 }) {
      Stack({ alignContent: Alignment.Center }) {
        VeloxIcon({
          name: this.iconName,
          iconSize: 22,
          iconColor: VeloxColor.iconSecondary
        })
      }
      .width(48)
      .height(48)
      .borderRadius(VeloxRadius.PILL)
      .backgroundColor(VeloxColor.inputBg)
      .clip(true)

      if (this.title.length > 0) {
        Text(this.title)
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .textAlign(TextAlign.Center)
      }

      if (this.subtitle.length > 0) {
        Text(this.subtitle)
          .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
          .lineHeight(19)
          .fontColor(VeloxColor.textSecondary)
          .textAlign(TextAlign.Center)
      }

      if (this.actionLabel.length > 0) {
        VeloxPrimaryCapsuleButton({
          label: this.actionLabel,
          buttonHeight: 38,
          onTap: () => {
            this.onAction();
          }
        })
          .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 20, right: 20, top: 28, bottom: 28 })
    .backgroundColor(VeloxColor.cardBg)
    .borderRadius(VeloxRadius.CARD)
    .clip(true)
    .transition(VeloxMotion.inlineCardTransition())
  }
}

/**
 * Calm status indicator dot backed by native adaptive semantic resources.
 */
@Component
export struct OnlinePulseDot {
  @Prop online: boolean = false;
  @Prop dotSize: number = 8;

  build() {
    Circle({ width: this.dotSize, height: this.dotSize })
      .fill(this.online ? VeloxColor.success : VeloxColor.textTertiary)
      .animation({ curve: VeloxMotion.SNAPPY })
  }
}
