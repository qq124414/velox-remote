import { AbilityConstant, common, Configuration, ConfigurationConstant, UIAbility, Want, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { fileIo } from '@kit.CoreFileKit';
import { display, window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  APP_STORAGE_THEME_MODE,
  VeloxLanguageMode,
  VeloxLocaleManager,
  VeloxThemeMode
} from '@velox/design_system';
import { veloxCore, VxEngineConfig } from '@velox/core_napi';

const HILOG_DOMAIN: number = 0x0000;
const HILOG_TAG: string = 'VeloxEntryAbility';

export const APP_STORAGE_TOP_AVOID_VP: string = 'veloxTopAvoidVp';
export const APP_STORAGE_BOTTOM_AVOID_VP: string = 'veloxBottomAvoidVp';
export const APP_STORAGE_STREAMING_ACTIVE: string = 'veloxStreamingActive';
export const APP_STORAGE_TRANSFER_ACTIVE: string = 'veloxFileTransferActive';
export const APP_STORAGE_RECEIVE_DIR: string = 'veloxReceiveDir';
export const APP_STORAGE_DEVICE_NAME: string = 'veloxDeviceName';

/**
 * Window, Native ColorMode & Background Task Controller exposed by EntryAbility.
 * Delegates Light/Dark resource resolution 100% to HarmonyOS ApplicationContext.setColorMode()
 * and system semantic resources ($r('sys.color.*')).
 */
export class EntryWindowController {
  private mainWindow: window.Window | undefined = undefined;
  private abilityContext: common.UIAbilityContext | undefined = undefined;
  private backgroundRunning: boolean = false;
  private immersiveActive: boolean = false;
  private effectiveDark: boolean = false;

  public attach(ctx: common.UIAbilityContext, win: window.Window, initialDark: boolean): void {
    this.abilityContext = ctx;
    this.mainWindow = win;
    this.effectiveDark = initialDark;
    this.updateSystemBarContrast(initialDark);
  }

  public detach(): void {
    this.mainWindow = undefined;
    this.abilityContext = undefined;
  }

  public syncEffectiveColorMode(colorMode: ConfigurationConstant.ColorMode | undefined): void {
    if (colorMode === undefined) {
      return;
    }
    this.effectiveDark = colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    if (!this.immersiveActive) {
      this.updateSystemBarContrast(this.effectiveDark);
    }
  }

  public applyThemeMode(mode: VeloxThemeMode): void {
    AppStorage.setOrCreate<VeloxThemeMode>(APP_STORAGE_THEME_MODE, mode);
    if (!this.abilityContext) {
      return;
    }
    try {
      const appCtx = this.abilityContext.getApplicationContext();
      if (mode === 'dark') {
        appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
        this.effectiveDark = true;
      } else if (mode === 'light') {
        appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
        this.effectiveDark = false;
      } else {
        appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
        this.effectiveDark =
          this.abilityContext.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      }
      if (!this.immersiveActive) {
        this.updateSystemBarContrast(this.effectiveDark);
      }
    } catch (_err) {
      // Ignore in previewer
    }
  }

  public updateSystemBarContrast(isDark: boolean): void {
    if (!this.mainWindow) {
      return;
    }
    const contentColor: string = isDark ? '#FFFFFF' : '#182431';
    this.mainWindow.setWindowSystemBarProperties({
      statusBarColor: '#00000000',
      statusBarContentColor: contentColor,
      navigationBarColor: '#00000000',
      navigationBarContentColor: contentColor
    }).catch(() => {});
    try {
      this.mainWindow.setWindowBackgroundColor(isDark ? '#000000' : '#F1F3F5');
    } catch (_err) {
      // Optional on some window modes
    }
  }

  public setStreamingImmersive(active: boolean): void {
    this.immersiveActive = active;
    AppStorage.setOrCreate<boolean>(APP_STORAGE_STREAMING_ACTIVE, active);
    if (!this.mainWindow) {
      return;
    }
    try {
      this.mainWindow.setWindowKeepScreenOn(active);
      this.mainWindow.setWindowSystemBarEnable(active ? [] : ['status', 'navigation']);
      this.mainWindow.setWindowLayoutFullScreen(true);
      if (active) {
        this.updateSystemBarContrast(true);
      } else {
        this.updateSystemBarContrast(this.effectiveDark);
        this.refreshAvoidAreas();
      }
    } catch (err) {
      hilog.warn(HILOG_DOMAIN, HILOG_TAG, 'setStreamingImmersive failed: %{public}s', JSON.stringify(err));
    }
    if (!active) {
      this.stopBackgroundRunningIfIdle();
    }
  }

  public refreshAvoidAreas(): void {
    if (!this.mainWindow) {
      return;
    }
    try {
      const disp: display.Display = display.getDefaultDisplaySync();
      const density: number = disp.densityPixels > 0 ? disp.densityPixels : 3.0;
      const sysArea: window.AvoidArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutoutArea: window.AvoidArea = this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const navArea: window.AvoidArea =
        this.mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const topPx: number = Math.max(sysArea.topRect.height, cutoutArea.topRect.height);
      const bottomPx: number = navArea.bottomRect.height;
      let topVp: number = Math.ceil(topPx / density);
      let bottomVp: number = Math.ceil(bottomPx / density);
      try {
        const uiCtx = this.mainWindow.getUIContext();
        topVp = Math.ceil(uiCtx.px2vp(topPx));
        bottomVp = Math.ceil(uiCtx.px2vp(bottomPx));
      } catch (_uiErr) {
        // Fallback to display density before UIContext is ready
      }
      AppStorage.setOrCreate<number>(APP_STORAGE_TOP_AVOID_VP, topVp);
      AppStorage.setOrCreate<number>(APP_STORAGE_BOTTOM_AVOID_VP, bottomVp);
    } catch (_err) {
      // Keep last known avoid areas
    }
  }

  public toggleImmersiveBars(): void {
    if (!this.mainWindow) {
      return;
    }
    this.immersiveActive = !this.immersiveActive;
    try {
      this.mainWindow.setWindowSystemBarEnable(this.immersiveActive ? [] : ['status', 'navigation']);
    } catch (_err) {
      // Ignore on desktop floating windows
    }
  }

  public startBackgroundRunningIfNeeded(): void {
    if (this.backgroundRunning || !this.abilityContext) {
      return;
    }
    const streaming: boolean = AppStorage.get<boolean>(APP_STORAGE_STREAMING_ACTIVE) ?? false;
    const transferring: boolean = AppStorage.get<boolean>(APP_STORAGE_TRANSFER_ACTIVE) ?? false;
    if (!streaming && !transferring) {
      return;
    }

    const wantAgentInfo: wantAgent.WantAgentInfo = {
      wants: [
        {
          bundleName: this.abilityContext.abilityInfo.bundleName,
          abilityName: this.abilityContext.abilityInfo.name
        }
      ],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };

    wantAgent.getWantAgent(wantAgentInfo).then((agent) => {
      if (!this.abilityContext) {
        return;
      }
      const bgModes: string[] = [];
      if (streaming) {
        bgModes.push('audioPlayback');
      }
      if (transferring || streaming) {
        bgModes.push('dataTransfer');
      }
      backgroundTaskManager.startBackgroundRunning(this.abilityContext, bgModes, agent).then(() => {
        this.backgroundRunning = true;
        hilog.info(HILOG_DOMAIN, HILOG_TAG, 'Continuous background task started: %{public}s', bgModes.join(','));
      }).catch((err: Error) => {
        hilog.warn(HILOG_DOMAIN, HILOG_TAG, 'startBackgroundRunning error: %{public}s', err.message);
      });
    }).catch((err: Error) => {
      hilog.warn(HILOG_DOMAIN, HILOG_TAG, 'getWantAgent error: %{public}s', err.message);
    });
  }

  public stopBackgroundRunningIfIdle(force: boolean = false): void {
    if (!this.backgroundRunning || !this.abilityContext) {
      return;
    }
    const streaming: boolean = AppStorage.get<boolean>(APP_STORAGE_STREAMING_ACTIVE) ?? false;
    const transferring: boolean = AppStorage.get<boolean>(APP_STORAGE_TRANSFER_ACTIVE) ?? false;
    if (!force && (streaming || transferring)) {
      return;
    }
    backgroundTaskManager.stopBackgroundRunning(this.abilityContext).then(() => {
      this.backgroundRunning = false;
      hilog.info(HILOG_DOMAIN, HILOG_TAG, 'Continuous background task stopped');
    }).catch((err: Error) => {
      hilog.warn(HILOG_DOMAIN, HILOG_TAG, 'stopBackgroundRunning error: %{public}s', err.message);
    });
  }
}

export const entryWindowController: EntryWindowController = new EntryWindowController();

/**
 * HarmonyOS NEXT Stage Model EntryAbility.
 * Follows system Light/Dark appearance via native ColorMode & $r('sys.color.*').
 */
export default class EntryAbility extends UIAbility {
  private updateBreakpointFromPx(widthPx: number): void {
    try {
      const disp: display.Display = display.getDefaultDisplaySync();
      const density: number = disp.densityPixels > 0 ? disp.densityPixels : 3.0;
      const widthVp: number = widthPx / density;
      const bp: string = widthVp >= 840 ? 'lg' : widthVp >= 600 ? 'md' : 'sm';
      AppStorage.setOrCreate<string>(APP_STORAGE_BREAKPOINT, bp);
    } catch (_err) {
      AppStorage.setOrCreate<string>(APP_STORAGE_BREAKPOINT, 'sm');
    }
  }

  private updateAvoidAreas(_mainWindow: window.Window): void {
    entryWindowController.refreshAvoidAreas();
  }

  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (_err) {
      // Ignore in previewer
    }
    const sysLang: string = this.context.config.language && this.context.config.language.length > 0
      ? this.context.config.language
      : VeloxLocaleManager.detectSystemLanguage();
    const marketName: string = deviceInfo.marketName && deviceInfo.marketName.length > 0
      ? deviceInfo.marketName
      : 'HarmonyOS';
    const dataDir: string = this.context.filesDir;
    const receiveDir: string = `${this.context.filesDir}/downloads`;
    try {
      if (!fileIo.accessSync(receiveDir)) {
        fileIo.mkdirSync(receiveDir);
      }
    } catch (_err) {
      // Directory already exists
    }

    AppStorage.setOrCreate<VeloxThemeMode>(APP_STORAGE_THEME_MODE, 'system');
    AppStorage.setOrCreate<VeloxLanguageMode>(APP_STORAGE_LANGUAGE_MODE, 'system');
    AppStorage.setOrCreate<string>(APP_STORAGE_SYSTEM_LANGUAGE, sysLang);
    AppStorage.setOrCreate<boolean>(APP_STORAGE_STREAMING_ACTIVE, false);
    AppStorage.setOrCreate<boolean>(APP_STORAGE_TRANSFER_ACTIVE, false);
    AppStorage.setOrCreate<string>(APP_STORAGE_RECEIVE_DIR, receiveDir);
    AppStorage.setOrCreate<string>(APP_STORAGE_DEVICE_NAME, marketName);

    const cfg: VxEngineConfig = {
      device_name: marketName,
      os_type: 'harmonyos',
      data_dir: dataDir,
      receive_dir: receiveDir,
      preferred_codec: 'hevc',
      enable_mdns: true,
      enable_ipv6: true,
      enable_os_clipboard: false,
      max_bitrate_kbps: 120000
    };
    const initStatus: number = veloxCore.createEngine(cfg);
    hilog.info(HILOG_DOMAIN, HILOG_TAG, 'Velox core initialized (status=%{public}d)', initStatus);
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    entryWindowController.syncEffectiveColorMode(newConfig.colorMode);
    if (newConfig.language && newConfig.language.length > 0) {
      AppStorage.setOrCreate<string>(APP_STORAGE_SYSTEM_LANGUAGE, newConfig.language);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow().then((mainWindow: window.Window) => {
      const initialDark: boolean = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      mainWindow.setWindowLayoutFullScreen(true).catch(() => {});
      entryWindowController.attach(this.context, mainWindow, initialDark);

      const props: window.WindowProperties = mainWindow.getWindowProperties();
      this.updateBreakpointFromPx(props.windowRect.width);
      this.updateAvoidAreas(mainWindow);

      mainWindow.on('windowSizeChange', (size: window.Size) => {
        this.updateBreakpointFromPx(size.width);
        this.updateAvoidAreas(mainWindow);
      });
      mainWindow.on('avoidAreaChange', () => {
        this.updateAvoidAreas(mainWindow);
      });
    }).catch((err: Error) => {
      hilog.error(HILOG_DOMAIN, HILOG_TAG, 'Failed to obtain main window: %{public}s', err.message);
    });

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(HILOG_DOMAIN, HILOG_TAG, 'Failed to load pages/Index: %{public}s', JSON.stringify(err));
      } else {
        entryWindowController.refreshAvoidAreas();
      }
    });
  }

  onForeground(): void {
    entryWindowController.stopBackgroundRunningIfIdle(false);
  }

  onBackground(): void {
    entryWindowController.startBackgroundRunningIfNeeded();
  }

  onWindowStageDestroy(): void {
    entryWindowController.setStreamingImmersive(false);
    entryWindowController.detach();
  }

  onDestroy(): void {
    entryWindowController.stopBackgroundRunningIfIdle(true);
    veloxCore.disconnect();
    veloxCore.destroyEngine();
    hilog.info(HILOG_DOMAIN, HILOG_TAG, 'Velox EntryAbility destroyed cleanly');
  }
}
