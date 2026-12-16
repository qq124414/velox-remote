import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  formatDeviceIdGrouped,
  formatPinGrouped,
  normalizeDigits,
  OnlinePulseDot,
  resolveVeloxPalette,
  VeloxCircleIconButton,
  VeloxColorPalette,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSpacing,
  VeloxThemeMode,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import { veloxCore, VxLocalIdentity, VxStatus } from '@velox/core_napi';

/**
 * Section 1: Allow Remote Control (允许控制本机) — docs/DESIGN_SYSTEM.md §4.2.
 * Clean SandCard with 0.8vp hairline border, 2-column tabular Device ID & PIN,
 * circular icon actions (copy/eye/refresh/edit), and zero home-screen protocol badges.
 */
@Component
export struct HostHeroCard {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop deviceName: string = 'HarmonyOS';
  @Link hostReady: boolean;
  @Link identity: VxLocalIdentity;
  @Prop autoHidePin: boolean = false;

  onToggleHost: (enabled: boolean) => void = () => {};
  onRefreshPin: () => void = () => {};
  onSetCustomPin: (pin: string) => void = () => {};

  @State private pinMasked: boolean = false;
  @State private copiedId: boolean = false;
  @State private refreshRotation: number = 0;
  @State private editingCustomPin: boolean = false;
  @State private customPinDraft: string = '';

  aboutToAppear(): void {
    this.pinMasked = this.autoHidePin;
  }

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private copyDeviceIdToPasteboard(): void {
    const rawDigits: string = normalizeDigits(this.identity.deviceId);
    if (rawDigits.length === 0) {
      return;
    }
    try {
      const pasteData: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN,
        rawDigits
      );
      pasteboard.getSystemPasteboard().setDataSync(pasteData);

      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.copiedId = true;
      });
      setTimeout(() => {
        animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.copiedId = false;
        });
      }, 1800);

      promptAction.showToast({
        message: this.t('lobby.copied_id'),
        duration: 1500
      });
    } catch (_err) {
      promptAction.showToast({
        message: this.t('lobby.copy_failed'),
        duration: 1500
      });
    }
  }

  private handleRefreshPin(): void {
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.refreshRotation += 360;
    });
    this.onRefreshPin();
    promptAction.showToast({
      message: this.t('lobby.pin_updated'),
      duration: 1400
    });
  }

  private handleApplyCustomPin(): void {
    const digits: string = normalizeDigits(this.customPinDraft);
    if (digits.length !== 6) {
      promptAction.showToast({
        message: this.t('lobby.pin_invalid'),
        duration: 1600
      });
      return;
    }
    const status: number = veloxCore.setVerifyPin(digits);
    if (status === VxStatus.OK) {
      this.onSetCustomPin(digits);
      animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.editingCustomPin = false;
        this.customPinDraft = '';
      });
      promptAction.showToast({
        message: this.t('lobby.pin_updated'),
        duration: 1500
      });
    } else {
      const err: string = veloxCore.getLastError();
      promptAction.showToast({
        message: err.length > 0 ? err : this.t('lobby.pin_update_failed'),
        duration: 1800
      });
    }
  }

  @Builder
  private buildDeviceIdColumn(p: VeloxColorPalette) {
    Column({ space: 6 }) {
      Text(this.t('lobby.device_id'))
        .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
        .fontColor(p.textSecondary)

      Row({ space: VeloxSpacing.MD }) {
        Text(formatDeviceIdGrouped(this.identity.deviceId))
          .fontSize(this.currentBreakpoint === 'sm' ? 24 : VeloxTypography.DISPLAY_DEVICE_ID_SIZE)
          .fontWeight(FontWeight.Bold)
          .lineHeight(VeloxTypography.DISPLAY_DEVICE_ID_LINE_HEIGHT)
          .letterSpacing(VeloxTypography.DISPLAY_DEVICE_ID_LETTER_SPACING)
          .fontColor(p.textPrimary)
          .fontFeature(VeloxTypography.TABULAR_NUMS)

        VeloxCircleIconButton({
          iconName: this.copiedId ? 'check' : 'copy',
          buttonSize: 36,
          iconSize: 16,
          highlighted: this.copiedId,
          onTap: () => {
            this.copyDeviceIdToPasteboard();
          }
        })
      }
      .alignItems(VerticalAlign.Center)
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildPinColumn(p: VeloxColorPalette) {
    Column({ space: 6 }) {
      Text(this.t('lobby.verify_pin'))
        .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
        .fontColor(p.textSecondary)

      Row({ space: VeloxSpacing.SM }) {
        Text(formatPinGrouped(this.identity.verifyPin, this.pinMasked))
          .fontSize(VeloxTypography.DISPLAY_PIN_SIZE)
          .fontWeight(FontWeight.Medium)
          .lineHeight(VeloxTypography.DISPLAY_PIN_LINE_HEIGHT)
          .letterSpacing(VeloxTypography.DISPLAY_PIN_LETTER_SPACING)
          .fontColor(p.textPrimary)
          .fontFeature(VeloxTypography.TABULAR_NUMS)
          .layoutWeight(1)

        VeloxCircleIconButton({
          iconName: this.pinMasked ? 'eye' : 'eyeSlash',
          buttonSize: 36,
          iconSize: 16,
          onTap: () => {
            animateTo({ curve: VeloxMotion.SNAPPY }, () => {
              this.pinMasked = !this.pinMasked;
            });
          }
        })

        VeloxCircleIconButton({
          iconName: 'refresh',
          buttonSize: 36,
          iconSize: 16,
          rotationAngle: this.refreshRotation,
          onTap: () => {
            this.handleRefreshPin();
          }
        })

        VeloxCircleIconButton({
          iconName: 'pencil',
          buttonSize: 36,
          iconSize: 15,
          highlighted: this.editingCustomPin,
          onTap: () => {
            animateTo({ curve: VeloxMotion.SNAPPY }, () => {
              this.editingCustomPin = !this.editingCustomPin;
              this.customPinDraft = '';
            });
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.editingCustomPin) {
        Row({ space: VeloxSpacing.SM }) {
          TextInput({ placeholder: this.t('lobby.pin_edit_placeholder'), text: this.customPinDraft })
            .type(InputType.Number)
            .maxLength(6)
            .height(38)
            .layoutWeight(1)
            .fontSize(13.5)
            .fontColor(p.textPrimary)
            .placeholderColor(p.textTertiary)
            .backgroundColor(p.inputBg)
            .borderRadius(10)
            .fontFeature(VeloxTypography.TABULAR_NUMS)
            .onChange((val: string) => {
              this.customPinDraft = normalizeDigits(val).slice(0, 6);
            })
            .onSubmit(() => {
              this.handleApplyCustomPin();
            })

          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.save'),
            buttonHeight: 38,
            onTap: () => {
              this.handleApplyCustomPin();
            }
          })
        }
        .width('100%')
        .margin({ top: VeloxSpacing.XS })
        .transition(VeloxMotion.expandRevealTransition())
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: VeloxSpacing.LG }) {
      // Header Row: OS glyph + Allow Control + Device Name + native Toggle Switch
      Row({ space: VeloxSpacing.MD }) {
        Stack({ alignContent: Alignment.Center }) {
          VeloxIcon({
            name: 'matebook',
            iconSize: 18,
            iconColor: this.getPalette().textPrimary
          })
        }
        .width(36)
        .height(36)
        .borderRadius(10)
        .backgroundColor(this.getPalette().inputBg)

        Column({ space: 2 }) {
          Text(this.t('lobby.allow_control'))
            .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.getPalette().textPrimary)

          Row({ space: 6 }) {
            OnlinePulseDot({ online: this.hostReady, dotSize: 7 })
            Text(`${this.deviceName} · ${this.hostReady ? this.t('lobby.host_ready') : this.t('lobby.host_standby')}`)
              .fontSize(12)
              .fontColor(this.getPalette().textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.hostReady })
          .selectedColor(this.getPalette().blueAccent)
          .switchPointColor('#FFFFFF')
          .onChange((isOn: boolean) => {
            this.onToggleHost(isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color(this.getPalette().divider)
        .strokeWidth(0.8)

      // Two-column Device Code & PIN
      if (this.currentBreakpoint === 'sm') {
        Column({ space: VeloxSpacing.LG }) {
          this.buildDeviceIdColumn(this.getPalette());
          this.buildPinColumn(this.getPalette());
        }
        .width('100%')
      } else {
        Row({ space: VeloxSpacing.XXL }) {
          Column() {
            this.buildDeviceIdColumn(this.getPalette());
          }
          .layoutWeight(1)

          Divider()
            .vertical(true)
            .height(56)
            .color(this.getPalette().divider)
            .strokeWidth(0.8)

          Column() {
            this.buildPinColumn(this.getPalette());
          }
          .layoutWeight(1)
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
