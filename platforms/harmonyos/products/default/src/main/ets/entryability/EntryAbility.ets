import { AbilityConstant, common, Configuration, ConfigurationConstant, UIAbility, Want, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { fileIo } from '@kit.CoreFileKit';
import { display, window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_DARK,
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
 * Window, Theme ColorMode & Background Task Controller exposed by EntryAbility.
 */
export class EntryWindowController {
  private mainWindow: window.Window | undefined = undefined;
  private abilityContext: common.UIAbilityContext | undefined = undefined;
  private backgroundRunning: boolean = false;
  private immersiveActive: boolean = false;

  public attach(ctx: common.UIAbilityContext, win: window.Window): void {
    this.abilityContext = ctx;
    this.mainWindow = win;
  }

  public detach(): void {
    this.mainWindow = undefined;
    this.abilityContext = undefined;
  }

  public applyThemeMode(mode: VeloxThemeMode): void {
    AppStorage.setOrCreate<VeloxThemeMode>(APP_STORAGE_THEME_MODE, mode);
    if (this.abilityContext) {
      try {
        const appCtx = this.abilityContext.getApplicationContext();
        if (mode === 'dark') {
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
        } else if (mode === 'light') {
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
        } else {
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
        }
      } catch (_err) {
        // Ignore in previewer
      }
    }
    const sysDark: boolean = AppStorage.get<boolean>(APP_STORAGE_SYSTEM_DARK) ?? false;
    const effectiveDark: boolean = mode === 'dark' || (mode === 'system' && sysDark);
    this.updateSystemBarContrast(effectiveDark);
  }

  public updateSystemBarContrast(isDark: boolean): void {
    if (!this.mainWindow) {
      return;
    }
    const contentColor: string = isDark ? '#F5F5F7' : '#141414';
    this.mainWindow.setWindowSystemBarProperties({
      statusBarColor: '#00000000',
      statusBarContentColor: contentColor,
      navigationBarColor: '#00000000',
      navigationBarContentColor: contentColor
    }).catch(() => {});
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
        const mode: VeloxThemeMode = AppStorage.get<VeloxThemeMode>(APP_STORAGE_THEME_MODE) ?? 'system';
        const sysDark: boolean = AppStorage.get<boolean>(APP_STORAGE_SYSTEM_DARK) ?? false;
        this.updateSystemBarContrast(mode === 'dark' || (mode === 'system' && sysDark));
      }
    } catch (err) {
      hilog.warn(HILOG_DOMAIN, HILOG_TAG, 'setStreamingImmersive failed: %{public}s', JSON.stringify(err));
    }
    if (!active) {
      this.stopBackgroundRunningIfIdle();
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
      // API 12+ multi-mode continuous background task matching module.json5 backgroundModes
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
 * HarmonyOS NEXT Stage Model EntryAbility (docs/PLATFORM_WHITEPAPER_SPECS.md §3.3).
 * Follows system Light/Dark appearance & OS locale automatically by default.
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

  private updateAvoidAreas(mainWindow: window.Window): void {
    try {
      const disp: display.Display = display.getDefaultDisplaySync();
      const density: number = disp.densityPixels > 0 ? disp.densityPixels : 3.0;
      const sysArea: window.AvoidArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navArea: window.AvoidArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      AppStorage.setOrCreate<number>(APP_STORAGE_TOP_AVOID_VP, Math.round(sysArea.topRect.height / density));
      AppStorage.setOrCreate<number>(APP_STORAGE_BOTTOM_AVOID_VP, Math.round(navArea.bottomRect.height / density));
    } catch (_err) {
      AppStorage.setOrCreate<number>(APP_STORAGE_TOP_AVOID_VP, 0);
      AppStorage.setOrCreate<number>(APP_STORAGE_BOTTOM_AVOID_VP, 0);
    }
  }

  onCreate(_want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    const isSystemDark: boolean = this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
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

    // Default appearance follows OS (System Light/Dark adaptive — never dark-locked)
    AppStorage.setOrCreate<VeloxThemeMode>(APP_STORAGE_THEME_MODE, 'system');
    AppStorage.setOrCreate<boolean>(APP_STORAGE_SYSTEM_DARK, isSystemDark);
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
    if (newConfig.colorMode !== undefined) {
      const isSystemDark: boolean = newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      AppStorage.setOrCreate<boolean>(APP_STORAGE_SYSTEM_DARK, isSystemDark);
      const mode: VeloxThemeMode = AppStorage.get<VeloxThemeMode>(APP_STORAGE_THEME_MODE) ?? 'system';
      entryWindowController.updateSystemBarContrast(mode === 'dark' || (mode === 'system' && isSystemDark));
    }
    if (newConfig.language && newConfig.language.length > 0) {
      AppStorage.setOrCreate<string>(APP_STORAGE_SYSTEM_LANGUAGE, newConfig.language);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.getMainWindow().then((mainWindow: window.Window) => {
      entryWindowController.attach(this.context, mainWindow);

      mainWindow.setWindowLayoutFullScreen(true).catch(() => {});
      const isDark: boolean = AppStorage.get<boolean>(APP_STORAGE_SYSTEM_DARK) ?? false;
      entryWindowController.updateSystemBarContrast(isDark);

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
