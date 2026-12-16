import { mediaquery } from '@kit.ArkUI';

/**
 * Official Huawei One-Code Multi-Device (一多) Breakpoint System.
 * Adapts layout across HarmonyOS Phone (sm <600vp), Foldable/Portrait Tablet (md 600-840vp),
 * and Landscape Tablet / HarmonyOS PC (lg >=840vp).
 */
export type BreakpointName = 'sm' | 'md' | 'lg';

export const APP_STORAGE_BREAKPOINT: string = 'currentBreakpoint';

export interface BreakpointOptions<T> {
  sm: T;
  md?: T;
  lg?: T;
}

export class BreakpointType<T> {
  private readonly options: BreakpointOptions<T>;

  constructor(options: BreakpointOptions<T>) {
    this.options = options;
  }

  getValue(currentBreakpoint: string): T {
    if (currentBreakpoint === 'lg') {
      if (this.options.lg !== undefined) {
        return this.options.lg;
      }
      if (this.options.md !== undefined) {
        return this.options.md;
      }
      return this.options.sm;
    }
    if (currentBreakpoint === 'md') {
      if (this.options.md !== undefined) {
        return this.options.md;
      }
      return this.options.sm;
    }
    return this.options.sm;
  }
}

export class BreakpointSystem {
  private currentBreakpoint: BreakpointName = 'sm';
  private smListener?: mediaquery.MediaQueryListener;
  private mdListener?: mediaquery.MediaQueryListener;
  private lgListener?: mediaquery.MediaQueryListener;
  private onChange?: (bp: BreakpointName) => void;

  private updateCurrentBreakpoint(breakpoint: BreakpointName): void {
    if (this.currentBreakpoint !== breakpoint) {
      this.currentBreakpoint = breakpoint;
      AppStorage.setOrCreate<string>(APP_STORAGE_BREAKPOINT, this.currentBreakpoint);
      if (this.onChange) {
        this.onChange(this.currentBreakpoint);
      }
    }
  }

  private readonly isSm = (result: mediaquery.MediaQueryResult): void => {
    if (result.matches) {
      this.updateCurrentBreakpoint('sm');
    }
  };

  private readonly isMd = (result: mediaquery.MediaQueryResult): void => {
    if (result.matches) {
      this.updateCurrentBreakpoint('md');
    }
  };

  private readonly isLg = (result: mediaquery.MediaQueryResult): void => {
    if (result.matches) {
      this.updateCurrentBreakpoint('lg');
    }
  };

  public register(onChange?: (bp: BreakpointName) => void): void {
    this.onChange = onChange;
    AppStorage.setOrCreate<string>(APP_STORAGE_BREAKPOINT, this.currentBreakpoint);

    this.smListener = mediaquery.matchMediaSync('(width < 600vp)');
    this.smListener.on('change', this.isSm);
    if (this.smListener.matches) {
      this.updateCurrentBreakpoint('sm');
    }

    this.mdListener = mediaquery.matchMediaSync('(600vp <= width < 840vp)');
    this.mdListener.on('change', this.isMd);
    if (this.mdListener.matches) {
      this.updateCurrentBreakpoint('md');
    }

    this.lgListener = mediaquery.matchMediaSync('(840vp <= width)');
    this.lgListener.on('change', this.isLg);
    if (this.lgListener.matches) {
      this.updateCurrentBreakpoint('lg');
    }
  }

  public unregister(): void {
    if (this.smListener) {
      this.smListener.off('change', this.isSm);
      this.smListener = undefined;
    }
    if (this.mdListener) {
      this.mdListener.off('change', this.isMd);
      this.mdListener = undefined;
    }
    if (this.lgListener) {
      this.lgListener.off('change', this.isLg);
      this.lgListener = undefined;
    }
    this.onChange = undefined;
  }

  public getCurrentBreakpoint(): BreakpointName {
    return this.currentBreakpoint;
  }

  /**
   * Direct window width update helper for EntryAbility onWindowStageCreate / windowSizeChange.
   */
  public updateFromWindowWidthVp(widthVp: number): void {
    if (widthVp >= 840) {
      this.updateCurrentBreakpoint('lg');
    } else if (widthVp >= 600) {
      this.updateCurrentBreakpoint('md');
    } else {
      this.updateCurrentBreakpoint('sm');
    }
  }
}
