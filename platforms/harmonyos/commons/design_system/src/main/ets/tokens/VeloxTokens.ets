/**
 * Velox Remote HarmonyOS Native Design Tokens.
 * 100% backed by official HarmonyOS system semantic resources ($r('sys.color.*'), $r('sys.float.*'))
 * and adaptive base/dark app resources so Light/Dark mode transitions are atomic and native.
 * Layer 1 (commons/design_system) — zero upward imports.
 */

export type VeloxThemeMode = 'system' | 'light' | 'dark';

export const APP_STORAGE_THEME_MODE: string = 'veloxThemeMode';

/**
 * Official HarmonyOS semantic color resources — automatically switch between Light & Dark
 * via OS ColorMode, applicationContext.setColorMode(), and WithTheme({ colorMode }).
 */
export class VeloxColor {
  static readonly bgPrimary: Resource = $r('sys.color.background_secondary');
  static readonly bgSecondary: Resource = $r('sys.color.background_primary');
  static readonly bgSidebar: Resource = $r('sys.color.background_secondary');
  static readonly bgElevated: Resource = $r('sys.color.comp_background_list_card');
  static readonly groupedBg: Resource = $r('sys.color.background_secondary');
  static readonly groupedCard: Resource = $r('sys.color.comp_background_list_card');
  static readonly groupedFill: Resource = $r('sys.color.comp_background_secondary');
  static readonly cardBg: Resource = $r('sys.color.comp_background_list_card');
  static readonly cardBorder: Resource = $r('sys.color.comp_divider');
  static readonly inputBg: Resource = $r('sys.color.comp_background_tertiary');
  static readonly divider: Resource = $r('sys.color.comp_divider');
  static readonly textPrimary: Resource = $r('sys.color.font_primary');
  static readonly textSecondary: Resource = $r('sys.color.font_secondary');
  static readonly textTertiary: Resource = $r('sys.color.font_tertiary');
  static readonly textOnPrimary: Resource = $r('sys.color.font_on_primary');
  static readonly iconPrimary: Resource = $r('sys.color.icon_primary');
  static readonly iconSecondary: Resource = $r('sys.color.icon_secondary');
  static readonly iconTertiary: Resource = $r('sys.color.icon_tertiary');
  static readonly iconEmphasize: Resource = $r('sys.color.icon_emphasize');
  static readonly accent: Resource = $r('sys.color.brand');
  static readonly accentText: Resource = $r('sys.color.font_on_primary');
  static readonly accentSoft: Resource = $r('sys.color.comp_background_tertiary');
  static readonly blueAccent: Resource = $r('sys.color.brand');
  static readonly blueTint: Resource = $r('sys.color.comp_emphasize_tertiary');
  static readonly hoverBg: Resource = $r('sys.color.interactive_hover');
  static readonly pressedBg: Resource = $r('sys.color.interactive_pressed');
  static readonly success: Resource = $r('app.color.velox_success');
  static readonly successSoft: Resource = $r('app.color.velox_success_soft');
  static readonly warning: Resource = $r('sys.color.alert');
  static readonly warningSoft: Resource = $r('app.color.velox_warning_soft');
  static readonly danger: Resource = $r('sys.color.warning');
  static readonly dangerSoft: Resource = $r('app.color.velox_danger_soft');
  static readonly overlayScrim: Resource = $r('sys.color.mask_tertiary');
  static readonly glassFloating: Resource = $r('app.color.velox_glass_floating');
  static readonly glassBorder: Resource = $r('app.color.velox_glass_border');
  static readonly glassShadow: Resource = $r('app.color.velox_glass_shadow');
  static readonly glassChip: Resource = $r('app.color.velox_glass_chip');
  static readonly glassChipBorder: Resource = $r('app.color.velox_glass_chip_border');
}

export class VeloxSpacing {
  static readonly XS: number = 4;
  static readonly SM: number = 8;
  static readonly MD: number = 12;
  static readonly LG: number = 16;
  static readonly XL: number = 20;
  static readonly XXL: number = 24;
  static readonly XXXL: number = 32;
}

/**
 * Official HarmonyOS system corner radius tokens ($r('sys.float.corner_radius_level*')).
 */
export class VeloxRadius {
  static readonly XS: Resource = $r('sys.float.corner_radius_level3');
  static readonly SM: Resource = $r('sys.float.corner_radius_level5');
  static readonly MD: Resource = $r('sys.float.corner_radius_level8');
  static readonly CARD: Resource = $r('sys.float.corner_radius_level10');
  static readonly INPUT: Resource = $r('sys.float.corner_radius_level10');
  static readonly LG: Resource = $r('sys.float.corner_radius_level12');
  static readonly SHEET: Resource = $r('sys.float.corner_radius_level16');
  static readonly PILL: number = 9999;
}

export class VeloxTypography {
  static readonly TABULAR_NUMS: string = "'tnum' 1";

  static readonly DISPLAY_DEVICE_ID_SIZE: number = 28;
  static readonly DISPLAY_DEVICE_ID_LINE_HEIGHT: number = 34;
  static readonly DISPLAY_DEVICE_ID_LETTER_SPACING: number = 1.4;

  static readonly DISPLAY_PIN_SIZE: number = 22;
  static readonly DISPLAY_PIN_LINE_HEIGHT: number = 28;
  static readonly DISPLAY_PIN_LETTER_SPACING: number = 1.8;

  static readonly TITLE_PAGE_SIZE: Resource = $r('sys.float.Title_M');
  static readonly TITLE_SECTION_SIZE: Resource = $r('sys.float.Subtitle_M');
  static readonly BODY_PRIMARY_SIZE: Resource = $r('sys.float.Body_M');
  static readonly BODY_SECONDARY_SIZE: Resource = $r('sys.float.Body_S');
  static readonly CAPTION_BADGE_SIZE: number = 11;
  static readonly CAPTION_BADGE_LINE_HEIGHT: number = 14;
  static readonly MONO_TELEMETRY_SIZE: number = 12;
  static readonly MONO_TELEMETRY_LINE_HEIGHT: number = 16;
}

export function normalizeDigits(raw: string): string {
  return raw.replace(/[^0-9]/g, '');
}

/**
 * Formats a 9-digit Velox Device ID into grouped "XXX XXX XXX" form.
 */
export function formatDeviceIdGrouped(raw: string): string {
  const digits: string = normalizeDigits(raw).slice(0, 9);
  if (digits.length === 0) {
    return '--- --- ---';
  }
  const groups: string[] = [];
  for (let i: number = 0; i < digits.length; i += 3) {
    groups.push(digits.slice(i, i + 3));
  }
  return groups.join(' ');
}

/**
 * Formats a 6-digit temporary verification PIN into "XXX XXX" form.
 */
export function formatPinGrouped(raw: string, masked: boolean = false): string {
  if (masked) {
    return '••• •••';
  }
  const digits: string = normalizeDigits(raw).slice(0, 6);
  if (digits.length === 0) {
    return '--- ---';
  }
  if (digits.length <= 3) {
    return digits;
  }
  return `${digits.slice(0, 3)} ${digits.slice(3)}`;
}

/**
 * Formats target input: auto-spaces 9-digit Device IDs while preserving IP/host:port inputs verbatim.
 */
export function formatTargetInput(raw: string): string {
  const trimmed: string = raw.trim();
  if (trimmed.length === 0) {
    return '';
  }
  if (/[a-zA-Z.:\[\]]/.test(trimmed)) {
    return trimmed;
  }
  const digits: string = normalizeDigits(trimmed).slice(0, 9);
  const groups: string[] = [];
  for (let i: number = 0; i < digits.length; i += 3) {
    groups.push(digits.slice(i, i + 3));
  }
  return groups.join(' ');
}

export function formatByteSize(bytes: number): string {
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
  }
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}
