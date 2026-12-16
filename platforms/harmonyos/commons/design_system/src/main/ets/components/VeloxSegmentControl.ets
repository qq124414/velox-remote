import {
  BorderRadiusMode,
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import { VeloxColor } from '../tokens/VeloxTokens';

export interface VeloxSegmentItem {
  id: string;
  label: string;
}

/**
 * Official HarmonyOS ArkUI SegmentButton adapter.
 * Uses native sliding spring indicator, official continuous capsule corners,
 * automatic Light/Dark system colors, and optional glass blur.
 */
@Component
export struct VeloxSegmentControl {
  @Prop @Watch('syncFromProps') items: VeloxSegmentItem[] = [];
  @Prop @Watch('syncFromProps') selectedId: string = '';
  @Prop glass: boolean = false;
  @Prop compact: boolean = false;

  onSelect: (id: string) => void = () => {};

  @State private tabOptions: SegmentButtonOptions = SegmentButtonOptions.tab({
    buttons: [{ text: 'A' }, { text: 'B' }]
  });
  @State private selectedIndexes: number[] = [0];

  aboutToAppear(): void {
    this.syncFromProps();
  }

  private buildButtonTuple(list: VeloxSegmentItem[]): ItemRestriction<SegmentButtonTextItem> {
    const safe: VeloxSegmentItem[] = list.slice(0, 5);
    if (safe.length === 2) {
      return [{ text: safe[0].label }, { text: safe[1].label }];
    }
    if (safe.length === 3) {
      return [{ text: safe[0].label }, { text: safe[1].label }, { text: safe[2].label }];
    }
    if (safe.length === 4) {
      return [
        { text: safe[0].label },
        { text: safe[1].label },
        { text: safe[2].label },
        { text: safe[3].label }
      ];
    }
    if (safe.length >= 5) {
      return [
        { text: safe[0].label },
        { text: safe[1].label },
        { text: safe[2].label },
        { text: safe[3].label },
        { text: safe[4].label }
      ];
    }
    return [{ text: safe.length > 0 ? safe[0].label : '' }, { text: '' }];
  }

  private syncFromProps(): void {
    const safe: VeloxSegmentItem[] = this.items.slice(0, 5);
    if (safe.length < 2) {
      return;
    }
    const buttons: ItemRestriction<SegmentButtonTextItem> = this.buildButtonTuple(safe);
    this.tabOptions = SegmentButtonOptions.tab({
      buttons: buttons,
      fontSize: this.compact ? 12 : 14,
      selectedFontSize: this.compact ? 12 : 14,
      fontWeight: FontWeight.Regular,
      selectedFontWeight: FontWeight.Medium,
      fontColor: VeloxColor.textSecondary,
      selectedFontColor: VeloxColor.textPrimary,
      backgroundColor: this.glass ? VeloxColor.glassFloating : VeloxColor.inputBg,
      selectedBackgroundColor: this.glass ? VeloxColor.glassChip : VeloxColor.bgElevated,
      backgroundBlurStyle: this.glass ? BlurStyle.COMPONENT_ULTRA_THIN : BlurStyle.NONE,
      buttonPadding: this.compact ? { top: 4, bottom: 4, left: 6, right: 6 } : { top: 8, bottom: 8, left: 10, right: 10 },
      borderRadiusMode: BorderRadiusMode.DEFAULT
    });

    const foundIdx: number = safe.findIndex((it: VeloxSegmentItem) => it.id === this.selectedId);
    const targetIdx: number = foundIdx >= 0 ? foundIdx : 0;
    if (this.selectedIndexes.length !== 1 || this.selectedIndexes[0] !== targetIdx) {
      this.selectedIndexes = [targetIdx];
    }
  }

  build() {
    if (this.items.length >= 2) {
      SegmentButton({
        options: this.tabOptions,
        selectedIndexes: $selectedIndexes,
        enableStateAnimation: true,
        onItemClicked: (index: number) => {
          const safe: VeloxSegmentItem[] = this.items.slice(0, 5);
          if (index >= 0 && index < safe.length && safe[index].id !== this.selectedId) {
            this.onSelect(safe[index].id);
          }
        }
      })
        .width('100%')
    }
  }
}
