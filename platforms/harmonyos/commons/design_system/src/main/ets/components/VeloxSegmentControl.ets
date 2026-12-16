import {
  APP_STORAGE_SYSTEM_DARK,
  APP_STORAGE_THEME_MODE,
  resolveVeloxPalette,
  VeloxColorPalette,
  VeloxThemeMode,
  VeloxTypography
} from '../tokens/VeloxTokens';
import { VeloxMotion } from '../motion/VeloxMotion';

export interface VeloxSegmentItem {
  id: string;
  label: string;
}

/**
 * Clean pill segmented control modeled on RokSegmentControl (docs/DESIGN_SYSTEM.md §3.3).
 * Track: inputBg (or glassFloating in Streaming HUD); active thumb: bgElevated + 0.5vp hairline.
 */
@Component
export struct VeloxSegmentControl {
  @StorageProp(APP_STORAGE_THEME_MODE) themeMode: VeloxThemeMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_DARK) systemIsDark: boolean = false;

  @Prop items: VeloxSegmentItem[] = [];
  @Prop selectedId: string = '';
  @Prop glass: boolean = false;
  @Prop forceDark: boolean = false;
  @Prop compact: boolean = false;

  onSelect: (id: string) => void = () => {};

  private getPalette(): VeloxColorPalette {
    if (this.forceDark) {
      return resolveVeloxPalette('dark', true);
    }
    return resolveVeloxPalette(this.themeMode, this.systemIsDark);
  }

  build() {
    Row({ space: 3 }) {
      ForEach(this.items, (item: VeloxSegmentItem) => {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(item.label)
            .fontSize(this.compact ? 11.5 : 13)
            .fontWeight(this.selectedId === item.id ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(this.selectedId === item.id
              ? this.getPalette().textPrimary
              : this.getPalette().textSecondary)
            .fontFeature(VeloxTypography.TABULAR_NUMS)
            .maxLines(1)
        }
          .height(this.compact ? 28 : 32)
          .layoutWeight(1)
          .borderRadius(this.compact ? 8.5 : 10)
          .backgroundColor(this.selectedId === item.id
            ? this.getPalette().bgElevated
            : Color.Transparent)
          .border(this.selectedId === item.id ? {
            width: 0.5,
            color: this.glass ? this.getPalette().glassBorder : this.getPalette().cardBorder,
            radius: this.compact ? 8.5 : 10
          } : undefined)
          .shadow(this.selectedId === item.id ? {
            radius: 3,
            color: this.getPalette().isDark ? 'rgba(0, 0, 0, 0.22)' : 'rgba(0, 0, 0, 0.08)',
            offsetX: 0,
            offsetY: 1
          } : undefined)
          .clickEffect(VeloxMotion.tactileLight())
          .onClick(() => {
            if (item.id !== this.selectedId) {
              animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                this.onSelect(item.id);
              });
            }
          })
      }, (item: VeloxSegmentItem) => `${item.id}_${item.label}`)
    }
    .width('100%')
    .padding(3)
    .borderRadius(this.compact ? 11 : 13)
    .backgroundColor(this.glass ? this.getPalette().glassFloating : this.getPalette().inputBg)
    .border(this.glass ? {
      width: 0.6,
      color: this.getPalette().glassBorder,
      radius: this.compact ? 11 : 13
    } : undefined)
  }
}
