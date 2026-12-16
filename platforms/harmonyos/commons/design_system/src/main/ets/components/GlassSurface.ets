import {
  VeloxColor,
  VeloxRadius,
  VeloxSpacing
} from '../tokens/VeloxTokens';

/**
 * Native HarmonyOS BlurStyle glass surface that automatically adapts to Light/Dark ColorMode
 * and WithTheme scopes.
 */
@Component
export struct GlassSurface {
  @Prop cornerRadius: Length = VeloxRadius.LG;
  @Prop surfacePadding: number = VeloxSpacing.LG;
  @Prop borderColorOverride: ResourceColor = VeloxColor.glassBorder;
  @Prop borderWidthVal: number = 0.6;
  @Prop shadowRadius: number = 22;

  @BuilderParam content: () => void = this.emptyBuilder;

  @Builder
  private emptyBuilder(): void {
  }

  build() {
    Column() {
      this.content();
    }
    .padding(this.surfacePadding)
    .borderRadius(this.cornerRadius)
    .backgroundColor(VeloxColor.glassFloating)
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, {
      colorMode: ThemeColorMode.SYSTEM,
      adaptiveColor: AdaptiveColor.DEFAULT,
      scale: 1.0
    })
    .border({
      width: this.borderWidthVal,
      color: this.borderColorOverride,
      radius: this.cornerRadius
    })
    .shadow({
      radius: this.shadowRadius,
      color: VeloxColor.glassShadow,
      offsetX: 0,
      offsetY: 8
    })
    .clip(true)
  }
}
