import { pasteboard } from '@kit.BasicServicesKit';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  formatDeviceIdGrouped,
  formatPinGrouped,
  normalizeDigits,
  OnlinePulseDot,
  VeloxCircleIconButton,
  VeloxColor,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSpacing,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import { veloxCore, VxLocalIdentity, VxStatus } from '@velox/core_napi';

/**
 * Section 1: Allow Remote Control (允许控制本机).
 * Uses native HarmonyOS 20vp card radius, system semantic colors, Replace/Bounce SymbolEffects,
 * and native Toggle Switch.
 */
@Component
export struct HostHeroCard {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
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
  @State private copyTrigger: number = 0;
  @State private eyeTrigger: number = 0;
  @State private refreshTrigger: number = 0;
  @State private editingCustomPin: boolean = false;
  @State private customPinDraft: string = '';

  aboutToAppear(): void {
    this.pinMasked = this.autoHidePin;
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private showToast(message: string, duration: number = 1500): void {
    try {
      this.getUIContext().getPromptAction().showToast({
        message: message,
        duration: duration
      });
    } catch (_err) {
      // Ignore in previewer
    }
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

      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.copiedId = true;
        this.copyTrigger += 1;
      });
      setTimeout(() => {
        this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
          this.copiedId = false;
          this.copyTrigger += 1;
        });
      }, 1800);

      this.showToast(this.t('lobby.copied_id'), 1500);
    } catch (_err) {
      this.showToast(this.t('lobby.copy_failed'), 1500);
    }
  }

  private handleRefreshPin(): void {
    this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.refreshTrigger += 1;
    });
    this.onRefreshPin();
    this.showToast(this.t('lobby.pin_updated'), 1400);
  }

  private handleApplyCustomPin(): void {
    const digits: string = normalizeDigits(this.customPinDraft);
    if (digits.length !== 6) {
      this.showToast(this.t('lobby.pin_invalid'), 1600);
      return;
    }
    const status: number = veloxCore.setVerifyPin(digits);
    if (status === VxStatus.OK) {
      this.onSetCustomPin(digits);
      this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
        this.editingCustomPin = false;
        this.customPinDraft = '';
      });
      this.showToast(this.t('lobby.pin_updated'), 1500);
    } else {
      const err: string = veloxCore.getLastError();
      this.showToast(err.length > 0 ? err : this.t('lobby.pin_update_failed'), 1800);
    }
  }

  @Builder
  private buildDeviceIdColumn() {
    Column({ space: 6 }) {
      Text(this.t('lobby.device_id'))
        .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
        .fontColor(VeloxColor.textSecondary)

      Row({ space: VeloxSpacing.MD }) {
        Text(formatDeviceIdGrouped(this.identity.deviceId))
          .fontSize(this.currentBreakpoint === 'sm' ? 24 : VeloxTypography.DISPLAY_DEVICE_ID_SIZE)
          .minFontSize(18)
          .maxFontSize(this.currentBreakpoint === 'sm' ? 24 : VeloxTypography.DISPLAY_DEVICE_ID_SIZE)
          .maxLines(1)
          .fontWeight(FontWeight.Bold)
          .lineHeight(VeloxTypography.DISPLAY_DEVICE_ID_LINE_HEIGHT)
          .letterSpacing(VeloxTypography.DISPLAY_DEVICE_ID_LETTER_SPACING)
          .fontColor(VeloxColor.textPrimary)
          .fontFeature(VeloxTypography.TABULAR_NUMS)
          .layoutWeight(1)

        VeloxCircleIconButton({
          iconName: this.copiedId ? 'check' : 'copy',
          buttonSize: 38,
          iconSize: 16,
          highlighted: this.copiedId,
          effectKind: 'replace',
          effectTrigger: this.copyTrigger,
          onTap: () => {
            this.copyDeviceIdToPasteboard();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildPinColumn() {
    Column({ space: 6 }) {
      Text(this.t('lobby.verify_pin'))
        .fontSize(VeloxTypography.BODY_SECONDARY_SIZE)
        .fontColor(VeloxColor.textSecondary)

      Row({ space: VeloxSpacing.SM }) {
        Text(formatPinGrouped(this.identity.verifyPin, this.pinMasked))
          .fontSize(VeloxTypography.DISPLAY_PIN_SIZE)
          .minFontSize(16)
          .maxFontSize(VeloxTypography.DISPLAY_PIN_SIZE)
          .maxLines(1)
          .fontWeight(FontWeight.Medium)
          .lineHeight(VeloxTypography.DISPLAY_PIN_LINE_HEIGHT)
          .letterSpacing(VeloxTypography.DISPLAY_PIN_LETTER_SPACING)
          .fontColor(VeloxColor.textPrimary)
          .fontFeature(VeloxTypography.TABULAR_NUMS)
          .layoutWeight(1)

        VeloxCircleIconButton({
          iconName: this.pinMasked ? 'eye' : 'eyeSlash',
          buttonSize: 38,
          iconSize: 16,
          effectKind: 'replace',
          effectTrigger: this.eyeTrigger,
          onTap: () => {
            this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
              this.pinMasked = !this.pinMasked;
              this.eyeTrigger += 1;
            });
          }
        })

        VeloxCircleIconButton({
          iconName: 'refresh',
          buttonSize: 38,
          iconSize: 16,
          effectKind: 'bounce',
          effectTrigger: this.refreshTrigger,
          onTap: () => {
            this.handleRefreshPin();
          }
        })

        VeloxCircleIconButton({
          iconName: 'pencil',
          buttonSize: 38,
          iconSize: 15,
          highlighted: this.editingCustomPin,
          onTap: () => {
            this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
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
            .height(40)
            .layoutWeight(1)
            .fontSize(14)
            .fontColor(VeloxColor.textPrimary)
            .placeholderColor(VeloxColor.textTertiary)
            .caretColor(VeloxColor.blueAccent)
            .backgroundColor(VeloxColor.inputBg)
            .borderRadius(VeloxRadius.INPUT)
            .cancelButton({ style: CancelButtonStyle.INPUT })
            .fontFeature(VeloxTypography.TABULAR_NUMS)
            .onChange((val: string) => {
              this.customPinDraft = normalizeDigits(val).slice(0, 6);
            })
            .onSubmit(() => {
              this.handleApplyCustomPin();
            })

          VeloxPrimaryCapsuleButton({
            label: this.t('lobby.save'),
            buttonHeight: 40,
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
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: VeloxSpacing.LG }) {
      // Header Row: OS glyph + Allow Control + Device Name + Official Toggle Switch
      Row({ space: VeloxSpacing.MD }) {
        Stack({ alignContent: Alignment.Center }) {
          VeloxIcon({
            name: 'matebook',
            iconSize: 20,
            iconColor: VeloxColor.iconPrimary
          })
        }
        .width(40)
        .height(40)
        .borderRadius(VeloxRadius.SM)
        .backgroundColor(VeloxColor.inputBg)
        .clip(true)

        Column({ space: 2 }) {
          Text(this.t('lobby.allow_control'))
            .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
            .fontWeight(FontWeight.Medium)
            .fontColor(VeloxColor.textPrimary)

          Row({ space: 6 }) {
            OnlinePulseDot({ online: this.hostReady, dotSize: 7 })
            Text(`${this.deviceName} · ${this.hostReady ? this.t('lobby.host_ready') : this.t('lobby.host_standby')}`)
              .fontSize(12)
              .fontColor(VeloxColor.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.hostReady })
          .selectedColor(VeloxColor.blueAccent)
          .onChange((isOn: boolean) => {
            this.onToggleHost(isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color(VeloxColor.divider)
        .strokeWidth('1px')

      if (this.currentBreakpoint === 'sm') {
        Column({ space: VeloxSpacing.LG }) {
          this.buildDeviceIdColumn();
          this.buildPinColumn();
        }
        .width('100%')
      } else {
        Row({ space: VeloxSpacing.XXL }) {
          Column() {
            this.buildDeviceIdColumn();
          }
          .layoutWeight(1)

          Divider()
            .vertical(true)
            .height(56)
            .color(VeloxColor.divider)
            .strokeWidth('1px')

          Column() {
            this.buildPinColumn();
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
    .backgroundColor(VeloxColor.cardBg)
    .clip(true)
  }
}
