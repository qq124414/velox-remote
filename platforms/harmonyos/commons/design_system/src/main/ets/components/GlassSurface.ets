import {
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_THEME_MODE,
  resolveVeloxPalette,
  VeloxColorPalette,
  VeloxRadius,
  VeloxSpacing,
  VeloxThemeMode
} from '../tokens/VeloxTokens';

/**
 * Liquid-Glass Surface using official ArkUI BlurStyle.COMPONENT_ULTRA_THIN
 * with RokBot Sand glassFloating (#781E2028 / #80FFFFFF) and glassBorder (#26FCFCFC / #16141414).
 */
@Component
export struct GlassSurface {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop cornerRadius: number = VeloxRadius.LG;
  @Prop surfacePadding: number = VeloxSpacing.LG;
  @Prop borderColorOverride: string = '';
  @Prop borderWidthVal: number = 0.8;
  @Prop forceDarkGlass: boolean = true;
  @Prop shadowRadius: number = 22;

  @BuilderParam content: () => void = this.emptyBuilder;

  @Builder
  private emptyBuilder(): void {
  }

  private getPalette(): VeloxColorPalette {
    if (this.forceDarkGlass) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Column() {
      this.content();
    }
    .padding(this.surfacePadding)
    .borderRadius(this.cornerRadius)
    .backgroundColor(this.getPalette().glassFloating)
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, {
      colorMode: this.getPalette().isDark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT,
      adaptiveColor: AdaptiveColor.DEFAULT,
      scale: 1.0
    })
    .border({
      width: this.borderWidthVal,
      color: this.borderColorOverride.length > 0 ? this.borderColorOverride : this.getPalette().glassBorder,
      radius: this.cornerRadius
    })
    .shadow({
      radius: this.shadowRadius,
      color: this.getPalette().glassShadow,
      offsetX: 0,
      offsetY: 8
    })
    .clip(true)
  }
}
