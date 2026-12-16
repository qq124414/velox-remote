import {
  OnlinePulseDot,
  VeloxBadgeTone,
  VeloxStatusBadge
} from './VeloxSurfaceKit';

export type BadgeTone = VeloxBadgeTone;

/**
 * Semantic status pill backed by VeloxStatusBadge (RokBot Sand soft fills).
 */
@Component
export struct StatusBadge {
  @Prop label: string = '';
  @Prop tone: BadgeTone = 'neutral';
  @Prop showDot: boolean = false;
  @Prop compact: boolean = false;
  @Prop forceDark: boolean = false;

  build() {
    VeloxStatusBadge({
      label: this.label,
      tone: this.tone,
      showDot: this.showDot,
      compact: this.compact,
      forceDark: this.forceDark
    })
  }
}

export { OnlinePulseDot };
