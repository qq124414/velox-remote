import { VeloxColor } from '../tokens/VeloxTokens';
import { VeloxMotion } from '../motion/VeloxMotion';

export type VeloxSymbolEffectKind = 'none' | 'bounce' | 'replace' | 'scale';

/**
 * Pure HarmonyOS NEXT GPU SymbolGlyph resolver backed by $r('sys.symbol.*').
 */
export function resolveVeloxSymbol(name: string): Resource {
  switch (name) {
    case 'display':
    case 'remote':
      return $r('sys.symbol.display');
    case 'matebook':
    case 'devices':
      return $r('sys.symbol.matebook');
    case 'folder':
    case 'files':
      return $r('sys.symbol.folder');
    case 'settings':
      return $r('sys.symbol.gearshape');
    case 'copy':
      return $r('sys.symbol.plus_square_on_square');
    case 'check':
      return $r('sys.symbol.checkmark');
    case 'checkCircle':
      return $r('sys.symbol.checkmark_circle_fill');
    case 'eye':
      return $r('sys.symbol.eye');
    case 'eyeSlash':
      return $r('sys.symbol.eye_slash');
    case 'refresh':
      return $r('sys.symbol.arrow_clockwise');
    case 'pencil':
      return $r('sys.symbol.pencil_line');
    case 'more':
      return $r('sys.symbol.dot_grid_1x2');
    case 'close':
      return $r('sys.symbol.xmark');
    case 'play':
      return $r('sys.symbol.play_fill');
    case 'mic':
      return $r('sys.symbol.mic');
    case 'micSlash':
      return $r('sys.symbol.mic_slash');
    case 'speaker':
      return $r('sys.symbol.speaker_wave_3_fill');
    case 'speakerSlash':
      return $r('sys.symbol.speaker_slash');
    case 'keyboard':
      return $r('sys.symbol.keyboard');
    case 'gamepad':
      return $r('sys.symbol.gamecontroller');
    case 'touch':
      return $r('sys.symbol.hand_point_up_tap');
    case 'clipboard':
      return $r('sys.symbol.doc_text');
    case 'upload':
      return $r('sys.symbol.arrow_up');
    case 'download':
      return $r('sys.symbol.arrow_down');
    case 'shield':
      return $r('sys.symbol.shield_checkered');
    case 'lock':
      return $r('sys.symbol.lock_shield');
    case 'pin':
      return $r('sys.symbol.pin');
    case 'chevronRight':
      return $r('sys.symbol.chevron_right');
    case 'chevronLeft':
      return $r('sys.symbol.chevron_left');
    case 'alert':
      return $r('sys.symbol.exclamationmark_triangle');
    case 'bolt':
      return $r('sys.symbol.bolt');
    case 'fullscreen':
      return $r('sys.symbol.arrow_up_left_and_arrow_down_right');
    case 'power':
      return $r('sys.symbol.power');
    case 'plus':
      return $r('sys.symbol.plus');
    case 'trash':
      return $r('sys.symbol.trash');
    case 'pause':
      return $r('sys.symbol.pause_fill');
    case 'camera':
      return $r('sys.symbol.camera');
    case 'video':
      return $r('sys.symbol.video');
    case 'videoFill':
      return $r('sys.symbol.video_fill');
    case 'chevronUp':
      return $r('sys.symbol.chevron_up');
    case 'chevronDown':
      return $r('sys.symbol.chevron_down');
    case 'arrowUp':
      return $r('sys.symbol.arrow_up');
    case 'arrowDown':
      return $r('sys.symbol.arrow_down');
    case 'moon':
      return $r('sys.symbol.moon');
    case 'pen':
      return $r('sys.symbol.pencil_waveform');
    case 'gyro':
      return $r('sys.symbol.gyroscope');
    case 'sliders':
      return $r('sys.symbol.slider_horizontal_2');
    case 'doc':
      return $r('sys.symbol.doc_text');
    case 'wake':
      return $r('sys.symbol.bolt_fill');
    default:
      return $r('sys.symbol.display');
  }
}

@Component
export struct VeloxIcon {
  @Prop name: string = 'display';
  @Prop iconSize: number = 18;
  @Prop iconColor: ResourceColor = VeloxColor.iconPrimary;
  @Prop iconWeight: FontWeight = FontWeight.Regular;
  @Prop effectKind: VeloxSymbolEffectKind = 'none';
  @Prop effectTrigger: number = -1;

  private buildEffect(): SymbolEffect {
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
    SymbolGlyph(resolveVeloxSymbol(this.name))
      .fontSize(this.iconSize)
      .fontColor([this.iconColor])
      .fontWeight(this.iconWeight)
      .renderingStrategy(SymbolRenderingStrategy.SINGLE)
      .symbolEffect(this.buildEffect(), this.effectKind === 'none' ? -1 : this.effectTrigger)
  }
}
