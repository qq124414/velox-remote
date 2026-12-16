import { promptAction } from '@kit.ArkUI';
import {
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  resolveVeloxPalette,
  VeloxCircleIconButton,
  VeloxColorPalette,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxPrimaryCapsuleButton,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSegmentControl,
  VeloxSegmentItem,
  VeloxSpacing,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import {
  veloxCore,
  VxKeymapProfile,
  VxKeymapWidget,
  VxStatus
} from '@velox/core_napi';
import { HardwareInputBridge } from '../input/HardwareInputBridge';

interface KeyBindingOption {
  label: string;
  keyCode: number;
  kind: string;
}

const QUICK_BINDING_OPTIONS: KeyBindingOption[] = [
  { label: 'Space', keyCode: 0x20, kind: 'key' },
  { label: 'Shift', keyCode: 0x10, kind: 'key' },
  { label: 'Ctrl', keyCode: 0x11, kind: 'key' },
  { label: 'E', keyCode: 0x45, kind: 'key' },
  { label: 'F', keyCode: 0x46, kind: 'key' },
  { label: 'R', keyCode: 0x52, kind: 'key' },
  { label: 'Q', keyCode: 0x51, kind: 'key' },
  { label: 'Esc', keyCode: 0x1B, kind: 'key' },
  { label: 'LMB', keyCode: 1, kind: 'mouse_btn' },
  { label: 'RMB', keyCode: 2, kind: 'mouse_btn' },
  { label: 'Wheel+', keyCode: 1, kind: 'wheel' },
  { label: 'WASD', keyCode: 0, kind: 'stick' },
  { label: 'Combo', keyCode: 0x43, kind: 'macro' },
  { label: 'Gyro', keyCode: 0, kind: 'gyro_toggle' }
];

/**
 * Data-Driven Custom Virtual Keymap Overlay & Translucent Sand Grid Editor
 * (docs/DESIGN_SYSTEM.md §7.2).
 * Backed 100% by Rust vx_keymap_* APIs:
 *   - Multi-preset liquid-glass switcher (手柄 / FPS 键鼠 / MOBA / 办公快捷 + 新建方案)
 *   - Play mode dispatches directly to veloxCore.keymapTriggerWidget(...)
 *   - Edit mode provides translucent 24vp grid, drag-to-reposition, size/opacity sliders,
 *     Add Key/Macro sheet, Reset, and Save (veloxCore.keymapSaveProfile).
 */
@Component
export struct VirtualKeymapOverlay {
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop canvasWidthVp: number = 844;
  @Prop canvasHeightVp: number = 390;
  @Link editMode: boolean;

  onToggleGyroFromWidget: () => void = () => {};

  @State private profiles: VxKeymapProfile[] = [];
  @State private activeProfileId: string = 'xbox_standard';
  @State private widgets: VxKeymapWidget[] = [];
  @State private selectedWidgetId: string = '';
  @State private pressedWidgetIds: string[] = [];
  @State private stickOffsets: Record<string, number[]> = {};
  @State private showAddSheet: boolean = false;
  @State private newWidgetLabel: string = 'Space';
  @State private newWidgetKind: string = 'key';
  @State private newWidgetKeyCode: number = 0x20;

  private dragBaseX: number = 0;
  private dragBaseY: number = 0;
  private customSeq: number = 0;
  private readonly inputBridge: HardwareInputBridge = new HardwareInputBridge();
  private readonly gridCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));

  aboutToAppear(): void {
    this.reloadProfiles();
  }

  private getPalette(): VeloxColorPalette {
    return resolveVeloxPalette('dark', true);
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private reloadProfiles(): void {
    const list: VxKeymapProfile[] = veloxCore.keymapListProfiles();
    const active: VxKeymapProfile | null = veloxCore.keymapGetActive();
    this.profiles = list;
    if (active !== null) {
      this.activeProfileId = active.id;
      this.widgets = this.cloneWidgets(active.widgets);
    } else if (list.length > 0) {
      this.activeProfileId = list[0].id;
      this.widgets = this.cloneWidgets(list[0].widgets);
    } else {
      this.widgets = [];
    }
    this.selectedWidgetId = '';
  }

  private cloneWidgets(src: VxKeymapWidget[]): VxKeymapWidget[] {
    const out: VxKeymapWidget[] = [];
    for (let i: number = 0; i < src.length; i++) {
      const w: VxKeymapWidget = src[i];
      out.push({
        id: w.id,
        label: w.label,
        kind: w.kind,
        norm_x: w.norm_x,
        norm_y: w.norm_y,
        size_scale: w.size_scale,
        opacity: w.opacity,
        key_code: w.key_code,
        modifiers: w.modifiers,
        macro_steps: w.macro_steps ? w.macro_steps.slice() : []
      });
    }
    return out;
  }

  private resolvePresetLabel(profile: VxKeymapProfile): string {
    if (profile.id === 'xbox_standard') {
      return this.t('keymap.preset.gamepad');
    }
    if (profile.id === 'fps_shooter') {
      return this.t('keymap.preset.fps');
    }
    if (profile.id === 'moba_arpg') {
      return this.t('keymap.preset.moba');
    }
    if (profile.id === 'desktop_office') {
      return this.t('keymap.preset.office');
    }
    return profile.name;
  }

  private getPresetSegmentItems(): VeloxSegmentItem[] {
    const items: VeloxSegmentItem[] = [];
    for (let i: number = 0; i < this.profiles.length && i < 5; i++) {
      items.push({
        id: this.profiles[i].id,
        label: this.resolvePresetLabel(this.profiles[i])
      });
    }
    return items;
  }

  private selectProfile(profileId: string): void {
    const status: number = veloxCore.keymapSetActive(profileId);
    if (status === VxStatus.OK) {
      this.reloadProfiles();
    }
  }

  private createNewCustomProfile(): void {
    this.customSeq += 1;
    const newId: string = `custom_${Date.now()}_${this.customSeq}`;
    const customProfile: VxKeymapProfile = {
      id: newId,
      name: `${this.t('keymap.editor.new_name')} ${this.customSeq}`,
      builtin: false,
      description: '',
      widgets: this.cloneWidgets(this.widgets)
    };
    const status: number = veloxCore.keymapSaveProfile(customProfile);
    if (status === VxStatus.OK) {
      veloxCore.keymapSetActive(newId);
      this.reloadProfiles();
      animateTo({ curve: VeloxMotion.DRAWER }, () => {
        this.editMode = true;
      });
    }
  }

  private saveActiveProfile(): void {
    const currentMeta: VxKeymapProfile | undefined = this.profiles.find(
      (p: VxKeymapProfile) => p.id === this.activeProfileId
    );
    const updated: VxKeymapProfile = {
      id: this.activeProfileId,
      name: currentMeta ? currentMeta.name : this.activeProfileId,
      builtin: currentMeta ? currentMeta.builtin : false,
      description: currentMeta ? currentMeta.description : '',
      widgets: this.cloneWidgets(this.widgets)
    };
    const status: number = veloxCore.keymapSaveProfile(updated);
    if (status === VxStatus.OK) {
      this.reloadProfiles();
      animateTo({ curve: VeloxMotion.DRAWER }, () => {
        this.editMode = false;
        this.showAddSheet = false;
      });
      promptAction.showToast({ message: this.t('keymap.editor.saved'), duration: 1400 });
    }
  }

  private resetActiveProfile(): void {
    veloxCore.keymapDeleteProfile(this.activeProfileId);
    this.reloadProfiles();
    promptAction.showToast({ message: this.t('keymap.editor.reset_done'), duration: 1400 });
  }

  private getSelectedWidget(): VxKeymapWidget | null {
    for (let i: number = 0; i < this.widgets.length; i++) {
      if (this.widgets[i].id === this.selectedWidgetId) {
        return this.widgets[i];
      }
    }
    return null;
  }

  private updateSelectedWidget(
    normX?: number,
    normY?: number,
    sizeScale?: number,
    opacity?: number
  ): void {
    const next: VxKeymapWidget[] = [];
    for (let i: number = 0; i < this.widgets.length; i++) {
      const w: VxKeymapWidget = this.widgets[i];
      if (w.id === this.selectedWidgetId) {
        next.push({
          id: w.id,
          label: w.label,
          kind: w.kind,
          norm_x: normX !== undefined ? Math.max(0.05, Math.min(0.95, normX)) : w.norm_x,
          norm_y: normY !== undefined ? Math.max(0.08, Math.min(0.92, normY)) : w.norm_y,
          size_scale: sizeScale !== undefined ? Math.max(0.6, Math.min(1.8, sizeScale)) : w.size_scale,
          opacity: opacity !== undefined ? Math.max(0.2, Math.min(0.9, opacity)) : w.opacity,
          key_code: w.key_code,
          modifiers: w.modifiers,
          macro_steps: w.macro_steps
        });
      } else {
        next.push(w);
      }
    }
    this.widgets = next;
  }

  private deleteSelectedWidget(): void {
    if (this.selectedWidgetId.length === 0) {
      return;
    }
    this.widgets = this.widgets.filter((w: VxKeymapWidget) => w.id !== this.selectedWidgetId);
    this.selectedWidgetId = '';
  }

  private addNewWidget(): void {
    this.customSeq += 1;
    const id: string = `w_${Date.now()}_${this.customSeq}`;
    const label: string = this.newWidgetLabel.trim().length > 0 ? this.newWidgetLabel.trim() : 'Key';
    const created: VxKeymapWidget = {
      id: id,
      label: label,
      kind: this.newWidgetKind,
      norm_x: 0.5,
      norm_y: 0.5,
      size_scale: 1.0,
      opacity: 0.72,
      key_code: this.newWidgetKeyCode,
      modifiers: 0,
      macro_steps: this.newWidgetKind === 'macro'
        ? [
            { key_code: this.newWidgetKeyCode, modifiers: 0, delay_ms: 0, is_mouse: false },
            { key_code: 0x20, modifiers: 0, delay_ms: 40, is_mouse: false }
          ]
        : []
    };
    this.widgets = [...this.widgets, created];
    this.selectedWidgetId = id;
    animateTo({ curve: VeloxMotion.SNAPPY }, () => {
      this.showAddSheet = false;
    });
  }

  private isPressed(id: string): boolean {
    return this.pressedWidgetIds.includes(id);
  }

  private setPressed(id: string, pressed: boolean): void {
    if (pressed) {
      if (!this.pressedWidgetIds.includes(id)) {
        this.pressedWidgetIds = [...this.pressedWidgetIds, id];
      }
    } else {
      this.pressedWidgetIds = this.pressedWidgetIds.filter((item: string) => item !== id);
    }
  }

  private handlePlayButtonTouch(w: VxKeymapWidget, evt: TouchEvent): void {
    if (evt.type === TouchType.Down) {
      this.setPressed(w.id, true);
      this.inputBridge.triggerMicroHaptic(10);
      veloxCore.keymapTriggerWidget(w.id, true, 0, 0);
      if (w.kind === 'gyro_toggle') {
        this.onToggleGyroFromWidget();
      }
    } else if (evt.type === TouchType.Up || evt.type === TouchType.Cancel) {
      this.setPressed(w.id, false);
      veloxCore.keymapTriggerWidget(w.id, false, 0, 0);
    }
  }

  private handlePlayStickTouch(w: VxKeymapWidget, radius: number, evt: TouchEvent): void {
    if (evt.touches.length === 0) {
      return;
    }
    const touch: TouchObject = evt.touches[0];
    if (evt.type === TouchType.Up || evt.type === TouchType.Cancel) {
      this.setPressed(w.id, false);
      this.stickOffsets[w.id] = [0, 0];
      veloxCore.keymapTriggerWidget(w.id, false, 0, 0);
      return;
    }
    const center: number = radius;
    let dx: number = touch.x - center;
    let dy: number = touch.y - center;
    const maxR: number = radius * 0.65;
    const dist: number = Math.sqrt(dx * dx + dy * dy);
    if (dist > maxR && dist > 0) {
      dx = (dx / dist) * maxR;
      dy = (dy / dist) * maxR;
    }
    const ax: number = Math.max(-1, Math.min(1, dx / maxR));
    const ay: number = Math.max(-1, Math.min(1, dy / maxR));
    this.setPressed(w.id, true);
    this.stickOffsets[w.id] = [dx, dy];
    veloxCore.keymapTriggerWidget(w.id, true, ax, ay);
  }

  private drawSubtleAlignmentGrid(): void {
    const w: number = this.canvasWidthVp;
    const h: number = this.canvasHeightVp;
    this.gridCtx.clearRect(0, 0, w, h);
    this.gridCtx.fillStyle = 'rgba(255, 255, 255, 0.08)';
    for (let x: number = 24; x < w; x += 24) {
      for (let y: number = 24; y < h; y += 24) {
        this.gridCtx.fillRect(x, y, 2, 2);
      }
    }
  }

  private widgetDiameter(w: VxKeymapWidget): number {
    return Math.round((w.kind === 'stick' ? 112 : 52) * w.size_scale);
  }

  private widgetPosX(w: VxKeymapWidget): number {
    const d: number = this.widgetDiameter(w);
    return Math.max(4, Math.min(this.canvasWidthVp - d - 4, w.norm_x * this.canvasWidthVp - d / 2));
  }

  private widgetPosY(w: VxKeymapWidget): number {
    const d: number = this.widgetDiameter(w);
    return Math.max(4, Math.min(this.canvasHeightVp - d - 4, w.norm_y * this.canvasHeightVp - d / 2));
  }

  private isWidgetSelected(w: VxKeymapWidget): boolean {
    return this.editMode && this.selectedWidgetId === w.id;
  }

  @Builder
  private buildWidgetItem(w: VxKeymapWidget, p: VeloxColorPalette) {
    Stack({ alignContent: Alignment.Center }) {
      if (w.kind === 'stick') {
        Circle({ width: this.widgetDiameter(w), height: this.widgetDiameter(w) })
          .fill(p.glassFloating)
          .stroke(this.isWidgetSelected(w) ? p.blueAccent : p.glassBorder)
          .strokeWidth(this.isWidgetSelected(w) ? 1.5 : 0.8)

        Stack({ alignContent: Alignment.Center }) {
          Text(w.label)
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.isPressed(w.id) ? p.accentText : p.textPrimary)
            .maxLines(1)
        }
        .width(Math.round(this.widgetDiameter(w) * 0.42))
        .height(Math.round(this.widgetDiameter(w) * 0.42))
        .borderRadius(VeloxRadius.PILL)
        .backgroundColor(this.isPressed(w.id) ? p.accent : p.glassChip)
        .border({ width: 0.8, color: p.glassChipBorder, radius: VeloxRadius.PILL })
        .translate({
          x: this.stickOffsets[w.id] ? this.stickOffsets[w.id][0] : 0,
          y: this.stickOffsets[w.id] ? this.stickOffsets[w.id][1] : 0
        })
      } else {
        Text(w.label)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.isPressed(w.id) ? p.accentText : p.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 6, right: 6 })
      }
    }
    .width(this.widgetDiameter(w))
    .height(w.kind === 'stick' ? this.widgetDiameter(w) : Math.round(this.widgetDiameter(w) * 0.88))
    .borderRadius(VeloxRadius.PILL)
    .backgroundColor(w.kind === 'stick' ? Color.Transparent : (this.isPressed(w.id) ? p.accent : p.glassFloating))
    .border(w.kind === 'stick' ? undefined : {
      width: this.isWidgetSelected(w) ? 1.5 : 0.8,
      color: this.isWidgetSelected(w) ? p.blueAccent : p.glassBorder,
      radius: VeloxRadius.PILL
    })
    .opacity(this.editMode ? Math.max(0.75, w.opacity) : (this.isPressed(w.id) ? 0.92 : w.opacity))
    .scale({ x: this.isPressed(w.id) ? 0.96 : 1.0, y: this.isPressed(w.id) ? 0.96 : 1.0 })
    .position({ x: this.widgetPosX(w), y: this.widgetPosY(w) })
    .onTouch((evt: TouchEvent) => {
      if (this.editMode) {
        if (evt.type === TouchType.Down) {
          this.selectedWidgetId = w.id;
        }
        return;
      }
      if (w.kind === 'stick') {
        this.handlePlayStickTouch(w, this.widgetDiameter(w) / 2, evt);
      } else {
        this.handlePlayButtonTouch(w, evt);
      }
    })
    .gesture(
      PanGesture({ fingers: 1, distance: 2 })
        .onActionStart(() => {
          if (!this.editMode) {
            return;
          }
          this.selectedWidgetId = w.id;
          this.dragBaseX = w.norm_x;
          this.dragBaseY = w.norm_y;
        })
        .onActionUpdate((evt: GestureEvent) => {
          if (!this.editMode || this.canvasWidthVp <= 0 || this.canvasHeightVp <= 0) {
            return;
          }
          animateTo({ curve: VeloxMotion.INTERACTIVE_DRAG }, () => {
            this.updateSelectedWidget(
              this.dragBaseX + evt.offsetX / this.canvasWidthVp,
              this.dragBaseY + evt.offsetY / this.canvasHeightVp
            );
          });
        })
    )
  }

  @Builder
  private buildAddWidgetSheet(p: VeloxColorPalette) {
    Column({ space: VeloxSpacing.MD }) {
      Row() {
        Text(this.t('keymap.editor.add'))
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(p.textPrimary)
          .layoutWeight(1)
        VeloxCircleIconButton({
          iconName: 'close',
          buttonSize: 30,
          iconSize: 13,
          glass: true,
          forceDark: true,
          onTap: () => {
            animateTo({ curve: VeloxMotion.SNAPPY }, () => {
              this.showAddSheet = false;
            });
          }
        })
      }
      .width('100%')

      TextInput({ placeholder: this.t('keymap.editor.widget_label'), text: this.newWidgetLabel })
        .height(38)
        .width('100%')
        .fontSize(13.5)
        .fontColor(p.textPrimary)
        .placeholderColor(p.textTertiary)
        .backgroundColor(p.inputBg)
        .borderRadius(10)
        .onChange((val: string) => {
          this.newWidgetLabel = val;
        })

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(QUICK_BINDING_OPTIONS, (opt: KeyBindingOption) => {
          Button(opt.label, { type: ButtonType.Normal, stateEffect: true })
            .height(28)
            .padding({ left: 10, right: 10 })
            .margin({ right: 6, bottom: 6 })
            .borderRadius(VeloxRadius.PILL)
            .fontSize(11.5)
            .fontColor(this.newWidgetLabel === opt.label && this.newWidgetKind === opt.kind
              ? p.blueAccent : p.textPrimary)
            .backgroundColor(this.newWidgetLabel === opt.label && this.newWidgetKind === opt.kind
              ? p.blueTint : p.glassChip)
            .border({
              width: 0.8,
              color: this.newWidgetLabel === opt.label && this.newWidgetKind === opt.kind
                ? p.blueAccent : p.glassChipBorder,
              radius: VeloxRadius.PILL
            })
            .onClick(() => {
              this.newWidgetLabel = opt.label;
              this.newWidgetKind = opt.kind;
              this.newWidgetKeyCode = opt.keyCode;
            })
        }, (opt: KeyBindingOption) => `${opt.kind}_${opt.label}`)
      }
      .width('100%')

      VeloxPrimaryCapsuleButton({
        label: this.t('keymap.editor.confirm_add'),
        forceDark: true,
        fullWidth: true,
        buttonHeight: 38,
        onTap: () => {
          this.addNewWidget();
        }
      })
    }
    .width(Math.min(this.canvasWidthVp * 0.88, 340))
    .padding(VeloxSpacing.LG)
    .borderRadius(VeloxRadius.LG)
    .backgroundColor(p.glassFloating)
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, { colorMode: ThemeColorMode.DARK })
    .border({ width: 0.8, color: p.glassBorder, radius: VeloxRadius.LG })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Edit-Mode Translucent Dim + 24vp Alignment Grid
      if (this.editMode) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0, 0, 0, 0.38)')
          .onClick(() => {
            this.selectedWidgetId = '';
          })

        Canvas(this.gridCtx)
          .width('100%')
          .height('100%')
          .hitTestBehavior(HitTestMode.None)
          .onReady(() => {
            this.drawSubtleAlignmentGrid();
          })
      }

      // Data-driven Virtual Keymap Widgets
      ForEach(this.widgets, (w: VxKeymapWidget) => {
        this.buildWidgetItem(w, this.getPalette());
      }, (w: VxKeymapWidget) => `${w.id}_${w.norm_x.toFixed(3)}_${w.norm_y.toFixed(3)}_${w.size_scale.toFixed(2)}_${w.opacity.toFixed(2)}`)

      // Top-Center Floating Preset Switcher / Edit Action Strip
      Row({ space: 6 }) {
        if (this.editMode) {
          VeloxSecondaryCapsuleButton({
            label: `+ ${this.t('keymap.editor.add')}`,
            forceDark: true,
            buttonHeight: 32,
            fontSizeVal: 12,
            onTap: () => {
              animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                this.showAddSheet = true;
              });
            }
          })

          VeloxSecondaryCapsuleButton({
            label: this.t('keymap.editor.reset'),
            forceDark: true,
            buttonHeight: 32,
            fontSizeVal: 12,
            onTap: () => {
              this.resetActiveProfile();
            }
          })

          VeloxPrimaryCapsuleButton({
            label: this.t('keymap.editor.save'),
            forceDark: true,
            buttonHeight: 32,
            onTap: () => {
              this.saveActiveProfile();
            }
          })
        } else if (this.getPresetSegmentItems().length >= 2) {
          Row() {
            VeloxSegmentControl({
              items: this.getPresetSegmentItems(),
              selectedId: this.activeProfileId,
              glass: true,
              forceDark: true,
              compact: true,
              onSelect: (id: string) => {
                this.selectProfile(id);
              }
            })
          }
          .width(Math.min(this.canvasWidthVp - 120, 320))

          VeloxCircleIconButton({
            iconName: 'plus',
            buttonSize: 32,
            iconSize: 14,
            glass: true,
            forceDark: true,
            onTap: () => {
              this.createNewCustomProfile();
            }
          })

          VeloxCircleIconButton({
            iconName: 'sliders',
            buttonSize: 32,
            iconSize: 14,
            glass: true,
            forceDark: true,
            onTap: () => {
              animateTo({ curve: VeloxMotion.DRAWER }, () => {
                this.editMode = true;
              });
            }
          })
        }
      }
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .borderRadius(VeloxRadius.PILL)
      .backgroundColor(this.getPalette().glassFloating)
      .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, { colorMode: ThemeColorMode.DARK })
      .border({ width: 0.6, color: this.getPalette().glassBorder, radius: VeloxRadius.PILL })
      .position({ x: Math.max(12, (this.canvasWidthVp - Math.min(this.canvasWidthVp - 24, 410)) / 2), y: 14 })

      // Bottom Floating Inspector Bar (when a widget is selected in Edit Mode)
      if (this.editMode && this.getSelectedWidget() !== null) {
        Row({ space: VeloxSpacing.MD }) {
          Text(this.getSelectedWidget()!.label)
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.getPalette().textPrimary)

          Row({ space: 4 }) {
            Text(this.t('keymap.editor.size'))
              .fontSize(11)
              .fontColor(this.getPalette().textSecondary)
            Slider({
              value: this.getSelectedWidget()!.size_scale,
              min: 0.6,
              max: 1.8,
              step: 0.05
            })
              .width(86)
              .selectedColor(this.getPalette().blueAccent)
              .onChange((val: number) => {
                this.updateSelectedWidget(undefined, undefined, val, undefined);
              })
          }
          .alignItems(VerticalAlign.Center)

          Row({ space: 4 }) {
            Text(this.t('keymap.editor.opacity'))
              .fontSize(11)
              .fontColor(this.getPalette().textSecondary)
            Slider({
              value: this.getSelectedWidget()!.opacity,
              min: 0.2,
              max: 0.9,
              step: 0.05
            })
              .width(86)
              .selectedColor(this.getPalette().blueAccent)
              .onChange((val: number) => {
                this.updateSelectedWidget(undefined, undefined, undefined, val);
              })
          }
          .alignItems(VerticalAlign.Center)

          VeloxCircleIconButton({
            iconName: 'trash',
            buttonSize: 32,
            iconSize: 14,
            danger: true,
            forceDark: true,
            onTap: () => {
              this.deleteSelectedWidget();
            }
          })
        }
        .padding({ left: 14, right: 12, top: 6, bottom: 6 })
        .borderRadius(VeloxRadius.PILL)
        .backgroundColor(this.getPalette().glassFloating)
        .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN, { colorMode: ThemeColorMode.DARK })
        .border({ width: 0.8, color: this.getPalette().glassBorder, radius: VeloxRadius.PILL })
        .position({
          x: Math.max(12, (this.canvasWidthVp - Math.min(this.canvasWidthVp - 24, 420)) / 2),
          y: this.canvasHeightVp - 62
        })
      }

      // Centered Add Key / Macro Sheet
      if (this.editMode && this.showAddSheet) {
        Stack({ alignContent: Alignment.Center }) {
          this.buildAddWidgetSheet(this.getPalette());
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(this.editMode ? HitTestMode.Default : HitTestMode.Transparent)
  }
}
