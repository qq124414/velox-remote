import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  formatTargetInput,
  normalizeDigits,
  resolveVeloxPalette,
  VeloxColorPalette,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSpacing,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';

/**
 * Section 2: Connect to a Device (远程控制设备) — docs/DESIGN_SYSTEM.md §4.2.
 * Borderless soft inputBg wells, subtle 1.5vp blueAccent focus ring,
 * monochrome high-contrast PrimaryCapsuleButton, and quiet Local Preview pill.
 */
@Component
export struct QuickConnectBar {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Link targetText: string;
  @Link pinText: string;
  @Prop isConnecting: boolean = false;

  onConnect: (target: string, pin: string) => void = () => {};
  onCancelConnect: () => void = () => {};
  onStartLoopback: () => void = () => {};

  @State private targetFocused: boolean = false;
  @State private pinFocused: boolean = false;

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private submitConnect(): void {
    if (this.isConnecting) {
      this.onCancelConnect();
      return;
    }
    const rawTarget: string = this.targetText.trim();
    if (rawTarget.length === 0) {
      return;
    }
    const normalizedTarget: string = /[a-zA-Z.:\[\]]/.test(rawTarget)
      ? rawTarget
      : normalizeDigits(rawTarget);
    const normalizedPin: string = normalizeDigits(this.pinText).slice(0, 6);
    this.onConnect(normalizedTarget, normalizedPin);
  }

  @Builder
  private buildTargetInput(p: VeloxColorPalette) {
    TextInput({
      placeholder: this.t('lobby.target_placeholder'),
      text: this.targetText
    })
      .height(44)
      .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
      .fontWeight(FontWeight.Medium)
      .fontColor(p.textPrimary)
      .placeholderColor(p.textTertiary)
      .backgroundColor(p.inputBg)
      .borderRadius(12)
      .border({
        width: this.targetFocused ? 1.5 : 0,
        color: this.targetFocused ? p.blueAccent : Color.Transparent,
        radius: 12
      })
      .fontFeature(VeloxTypography.TABULAR_NUMS)
      .onFocus(() => {
        animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.targetFocused = true;
        });
      })
      .onBlur(() => {
        animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.targetFocused = false;
        });
      })
      .onChange((val: string) => {
        this.targetText = formatTargetInput(val);
      })
      .onSubmit(() => {
        this.submitConnect();
      })
  }

  @Builder
  private buildPinInput(p: VeloxColorPalette) {
    TextInput({
      placeholder: this.t('lobby.pin_placeholder'),
      text: this.pinText
    })
      .type(InputType.Number)
      .maxLength(7)
      .height(44)
      .fontSize(VeloxTypography.BODY_PRIMARY_SIZE)
      .fontWeight(FontWeight.Medium)
      .fontColor(p.textPrimary)
      .placeholderColor(p.textTertiary)
      .backgroundColor(p.inputBg)
      .borderRadius(12)
      .border({
        width: this.pinFocused ? 1.5 : 0,
        color: this.pinFocused ? p.blueAccent : Color.Transparent,
        radius: 12
      })
      .fontFeature(VeloxTypography.TABULAR_NUMS)
      .onFocus(() => {
        animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.pinFocused = true;
        });
      })
      .onBlur(() => {
        animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.pinFocused = false;
        });
      })
      .onChange((val: string) => {
        this.pinText = normalizeDigits(val).slice(0, 6);
      })
      .onSubmit(() => {
        this.submitConnect();
      })
  }

  build() {
    Column({ space: VeloxSpacing.MD }) {
      Row() {
        Text(this.t('lobby.connect_section'))
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.getPalette().textPrimary)
          .layoutWeight(1)

        VeloxSecondaryCapsuleButton({
          label: this.t('lobby.loopback_btn'),
          buttonHeight: 30,
          fontSizeVal: 12,
          onTap: () => {
            this.onStartLoopback();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.currentBreakpoint === 'sm') {
        Column({ space: VeloxSpacing.SM }) {
          this.buildTargetInput(this.getPalette());
          this.buildPinInput(this.getPalette());
          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.connect_btn'),
            loadingLabel: this.t('lobby.connecting_btn'),
            loading: this.isConnecting,
            fullWidth: true,
            buttonHeight: 44,
            onTap: () => {
              this.submitConnect();
            }
          })
            .margin({ top: 4 })
        }
        .width('100%')
      } else {
        Row({ space: VeloxSpacing.SM }) {
          Column() {
            this.buildTargetInput(this.getPalette());
          }
          .layoutWeight(5)

          Column() {
            this.buildPinInput(this.getPalette());
          }
          .width(136)

          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.connect_btn'),
            loadingLabel: this.t('lobby.connecting_btn'),
            loading: this.isConnecting,
            buttonHeight: 44,
            onTap: () => {
              this.submitConnect();
            }
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .padding(this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XL)
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(this.getPalette().cardBg)
    .border({
      width: 0.8,
      color: this.getPalette().cardBorder,
      radius: VeloxRadius.CARD
    })
  }
}
