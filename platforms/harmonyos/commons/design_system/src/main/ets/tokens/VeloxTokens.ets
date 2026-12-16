/**
 * Velox Remote "Sand" Adaptive Light/Dark Color & Typography Tokens.
 * Modeled after RokBot's HarmonyOS NEXT Sand craftsmanship:
 *   - Neutral warm-charcoal Dark (#141414 / #1E1E22 / #303038) & crisp Light (#FCFCFC / #FFFFFF / #E5E5EA)
 *   - Monochrome high-contrast primary capsule CTA (#F5F5F7 on Dark, #141414 on Light)
 *   - Restrained #1677FF interactive focus/blue accent and soft semantic fills
 *   - Zero neon borders or glowing cyber gradients
 * Layer 1 (commons/design_system) — zero upward imports.
 */

export type VeloxThemeMode = 'system' | 'light' | 'dark';

/**
 * Native HarmonyOS resource-backed Sand color tokens.
 * Values live in resources/base/element/color.json (Light) and resources/dark/element/color.json (Dark).
 */
export class VeloxColor {
  static readonly bgPrimary: Resource = $r('app.color.velox_bg_primary');
  static readonly bgSecondary: Resource = $r('app.color.velox_bg_secondary');
  static readonly bgSidebar: Resource = $r('app.color.velox_bg_sidebar');
  static readonly bgElevated: Resource = $r('app.color.velox_bg_elevated');
  static readonly groupedBg: Resource = $r('app.color.velox_grouped_bg');
  static readonly groupedCard: Resource = $r('app.color.velox_grouped_card');
  static readonly groupedFill: Resource = $r('app.color.velox_grouped_fill');
  static readonly cardBg: Resource = $r('app.color.velox_card_bg');
  static readonly cardBorder: Resource = $r('app.color.velox_card_border');
  static readonly inputBg: Resource = $r('app.color.velox_input_bg');
  static readonly divider: Resource = $r('app.color.velox_divider');
  static readonly textPrimary: Resource = $r('app.color.velox_text_primary');
  static readonly textSecondary: Resource = $r('app.color.velox_text_secondary');
  static readonly textTertiary: Resource = $r('app.color.velox_text_tertiary');
  static readonly accent: Resource = $r('app.color.velox_accent');
  static readonly accentText: Resource = $r('app.color.velox_accent_text');
  static readonly accentSoft: Resource = $r('app.color.velox_accent_soft');
  static readonly blueAccent: Resource = $r('app.color.velox_blue_accent');
  static readonly blueTint: Resource = $r('app.color.velox_blue_tint');
  static readonly success: Resource = $r('app.color.velox_success');
  static readonly successSoft: Resource = $r('app.color.velox_success_soft');
  static readonly warning: Resource = $r('app.color.velox_warning');
  static readonly warningSoft: Resource = $r('app.color.velox_warning_soft');
  static readonly danger: Resource = $r('app.color.velox_danger');
  static readonly dangerSoft: Resource = $r('app.color.velox_danger_soft');
  static readonly noticeBg: Resource = $r('app.color.velox_notice_bg');
  static readonly overlayScrim: Resource = $r('app.color.velox_overlay_scrim');
  static readonly glassBg: Resource = $r('app.color.velox_glass_bg');
  static readonly glassFloating: Resource = $r('app.color.velox_glass_floating');
  static readonly glassBorder: Resource = $r('app.color.velox_glass_border');
  static readonly glassShadow: Resource = $r('app.color.velox_glass_shadow');
  static readonly glassChip: Resource = $r('app.color.velox_glass_chip');
  static readonly glassChipBorder: Resource = $r('app.color.velox_glass_chip_border');
}

export interface VeloxColorPalette {
  readonly isDark: boolean;
  readonly bgPrimary: string;
  readonly bgSecondary: string;
  readonly bgSidebar: string;
  readonly bgElevated: string;
  readonly groupedBg: string;
  readonly groupedCard: string;
  readonly groupedFill: string;
  readonly cardBg: string;
  readonly cardBorder: string;
  readonly inputBg: string;
  readonly divider: string;
  readonly textPrimary: string;
  readonly textSecondary: string;
  readonly textTertiary: string;
  readonly accent: string;
  readonly accentText: string;
  readonly accentSoft: string;
  readonly blueAccent: string;
  readonly blueTint: string;
  readonly success: string;
  readonly successSoft: string;
  readonly warning: string;
  readonly warningSoft: string;
  readonly danger: string;
  readonly dangerSoft: string;
  readonly noticeBg: string;
  readonly overlayScrim: string;
  readonly glassBg: string;
  readonly glassFloating: string;
  readonly glassBorder: string;
  readonly glassShadow: string;
  readonly glassChip: string;
  readonly glassChipBorder: string;
}

export const VELOX_SAND_DARK: VeloxColorPalette = {
  isDark: true,
  bgPrimary: '#141414',
  bgSecondary: '#1E1E1E',
  bgSidebar: '#141414',
  bgElevated: '#1E1E22',
  groupedBg: '#000000',
  groupedCard: '#1C1C1E',
  groupedFill: '#2C2C2E',
  cardBg: '#1E1E22',
  cardBorder: '#303038',
  inputBg: '#2C2C32',
  divider: '#28282E',
  textPrimary: '#F5F5F7',
  textSecondary: '#A1A1AA',
  textTertiary: '#71717A',
  accent: '#F5F5F7',
  accentText: '#141414',
  accentSoft: '#2C2C32',
  blueAccent: '#1677FF',
  blueTint: '#241677FF',
  success: '#4ADE80',
  successSoft: '#142E21',
  warning: '#FBBF24',
  warningSoft: '#2E220E',
  danger: '#FF6B6B',
  dangerSoft: '#311518',
  noticeBg: '#2A2212',
  overlayScrim: '#8C000000',
  glassBg: '#2C2C2E',
  glassFloating: '#781E2028',
  glassBorder: '#26FCFCFC',
  glassShadow: '#33000000',
  glassChip: '#421C202B',
  glassChipBorder: '#3DFFFFFF'
};

export const VELOX_SAND_LIGHT: VeloxColorPalette = {
  isDark: false,
  bgPrimary: '#FCFCFC',
  bgSecondary: '#F7F7F7',
  bgSidebar: '#FCFCFC',
  bgElevated: '#FFFFFF',
  groupedBg: '#F2F2F7',
  groupedCard: '#FFFFFF',
  groupedFill: '#E5E5EA',
  cardBg: '#FFFFFF',
  cardBorder: '#E5E5EA',
  inputBg: '#F2F2F7',
  divider: '#E8E8ED',
  textPrimary: '#141414',
  textSecondary: '#6E6E73',
  textTertiary: '#8E8E93',
  accent: '#141414',
  accentText: '#FFFFFF',
  accentSoft: '#EFEFF4',
  blueAccent: '#1677FF',
  blueTint: '#141677FF',
  success: '#16A34A',
  successSoft: '#E6F6EF',
  warning: '#D97706',
  warningSoft: '#FEF3C7',
  danger: '#D93636',
  dangerSoft: '#FEE2E2',
  noticeBg: '#FFFBEB',
  overlayScrim: '#52000000',
  glassBg: '#FFFFFF',
  glassFloating: '#80FFFFFF',
  glassBorder: '#16141414',
  glassShadow: '#12000000',
  glassChip: '#4CFFFFFF',
  glassChipBorder: '#7AFFFFFF'
};

export const APP_STORAGE_THEME_MODE: string = 'veloxThemeMode';
export const APP_STORAGE_SYSTEM_DARK: string = 'veloxSystemIsDark';

export function resolveVeloxPalette(themeMode: VeloxThemeMode, systemIsDark: boolean = false): VeloxColorPalette {
  if (themeMode === 'dark') {
    return VELOX_SAND_DARK;
  }
  if (themeMode === 'light') {
    return VELOX_SAND_LIGHT;
  }
  return systemIsDark ? VELOX_SAND_DARK : VELOX_SAND_LIGHT;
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

export class VeloxRadius {
  static readonly XS: number = 6;
  static readonly SM: number = 10;
  static readonly MD: number = 14;
  static readonly CARD: number = 16;
  static readonly LG: number = 18;
  static readonly PILL: number = 9999;
}

export class VeloxTypography {
  static readonly TABULAR_NUMS: string = "'tnum' 1";

  static readonly DISPLAY_DEVICE_ID_SIZE: number = 28;
  static readonly DISPLAY_DEVICE_ID_LINE_HEIGHT: number = 34;
  static readonly DISPLAY_DEVICE_ID_LETTER_SPACING: number = 1.6;

  static readonly DISPLAY_PIN_SIZE: number = 22;
  static readonly DISPLAY_PIN_LINE_HEIGHT: number = 28;
  static readonly DISPLAY_PIN_LETTER_SPACING: number = 2.0;

  static readonly TITLE_PAGE_SIZE: number = 22;
  static readonly TITLE_PAGE_LINE_HEIGHT: number = 28;

  static readonly TITLE_SECTION_SIZE: number = 15;
  static readonly TITLE_SECTION_LINE_HEIGHT: number = 20;

  static readonly BODY_PRIMARY_SIZE: number = 14;
  static readonly BODY_PRIMARY_LINE_HEIGHT: number = 20;

  static readonly BODY_SECONDARY_SIZE: number = 12.5;
  static readonly BODY_SECONDARY_LINE_HEIGHT: number = 18;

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
