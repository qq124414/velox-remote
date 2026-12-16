import {
  OnlinePulseDot,
  VeloxBadgeTone,
  VeloxStatusBadge
} from './VeloxSurfaceKit';

export type BadgeTone = VeloxBadgeTone;

/**
 * Semantic status pill backed by VeloxStatusBadge.
 */
@Component
export struct StatusBadge {
  @Prop label: string = '';
  @Prop tone: BadgeTone = 'neutral';
  @Prop showDot: boolean = false;
  @Prop compact: boolean = false;

  build() {
    VeloxStatusBadge({
      label: this.label,
      tone: this.tone,
      showDot: this.showDot,
      compact: this.compact
    })
  }
}

export { OnlinePulseDot };
