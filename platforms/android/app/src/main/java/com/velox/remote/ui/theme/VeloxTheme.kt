package com.velox.remote.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import com.velox.remote.domain.model.AppThemeMode

/**
 * Adaptive RokBot "Sand" Light/Dark color token system for Velox Remote.
 *
 * Calm neutral surfaces, 0.8dp hairline borders, high-contrast monochrome primary capsules
 * (`#F5F5F7` on dark / `#141414` on light), restrained `#1677FF` interactive accent, soft
 * semantic badge fills, and liquid-glass floating HUD materials.
 */
@Immutable
data class VeloxSandColors(
    val bgPrimary: Color,
    val bgSecondary: Color,
    val bgSidebar: Color,
    val bgElevated: Color,
    val groupedBg: Color,
    val groupedCard: Color,
    val cardBg: Color,
    val cardBorder: Color,
    val divider: Color,
    val inputBg: Color,
    val textPrimary: Color,
    val textSecondary: Color,
    val textTertiary: Color,
    val accent: Color,
    val accentText: Color,
    val accentSoft: Color,
    val blueAccent: Color,
    val blueTint: Color,
    val success: Color,
    val successSoft: Color,
    val warning: Color,
    val warningSoft: Color,
    val danger: Color,
    val dangerSoft: Color,
    val noticeBg: Color,
    val overlayScrim: Color,
    val glassFloating: Color,
    val glassBorder: Color,
    val glassShadow: Color,
    val glassChip: Color,
    val glassChipBorder: Color,
    val isDark: Boolean,
)

val VeloxSandDarkColors = VeloxSandColors(
    bgPrimary = Color(0xFF141414),
    bgSecondary = Color(0xFF1E1E1E),
    bgSidebar = Color(0xFF141414),
    bgElevated = Color(0xFF1E1E22),
    groupedBg = Color(0xFF000000),
    groupedCard = Color(0xFF1C1C1E),
    cardBg = Color(0xFF1E1E22),
    cardBorder = Color(0xFF303038),
    divider = Color(0xFF28282E),
    inputBg = Color(0xFF2C2C32),
    textPrimary = Color(0xFFF5F5F7),
    textSecondary = Color(0xFFA1A1AA),
    textTertiary = Color(0xFF71717A),
    accent = Color(0xFFF5F5F7),
    accentText = Color(0xFF141414),
    accentSoft = Color(0xFF2C2C32),
    blueAccent = Color(0xFF1677FF),
    blueTint = Color(0x241677FF),
    success = Color(0xFF4ADE80),
    successSoft = Color(0xFF142E21),
    warning = Color(0xFFFBBF24),
    warningSoft = Color(0xFF2E220E),
    danger = Color(0xFFFF6B6B),
    dangerSoft = Color(0xFF311518),
    noticeBg = Color(0xFF2A2212),
    overlayScrim = Color(0x8C000000),
    glassFloating = Color(0x781E2028),
    glassBorder = Color(0x26FCFCFC),
    glassShadow = Color(0x33000000),
    glassChip = Color(0x421C202B),
    glassChipBorder = Color(0x3DFFFFFF),
    isDark = true,
)

val VeloxSandLightColors = VeloxSandColors(
    bgPrimary = Color(0xFFFCFCFC),
    bgSecondary = Color(0xFFF7F7F7),
    bgSidebar = Color(0xFFFCFCFC),
    bgElevated = Color(0xFFFFFFFF),
    groupedBg = Color(0xFFF2F2F7),
    groupedCard = Color(0xFFFFFFFF),
    cardBg = Color(0xFFFFFFFF),
    cardBorder = Color(0xFFE5E5EA),
    divider = Color(0xFFE8E8ED),
    inputBg = Color(0xFFF2F2F7),
    textPrimary = Color(0xFF141414),
    textSecondary = Color(0xFF6E6E73),
    textTertiary = Color(0xFF8E8E93),
    accent = Color(0xFF141414),
    accentText = Color(0xFFFFFFFF),
    accentSoft = Color(0xFFEFEFF4),
    blueAccent = Color(0xFF1677FF),
    blueTint = Color(0x141677FF),
    success = Color(0xFF16A34A),
    successSoft = Color(0xFFE6F6EF),
    warning = Color(0xFFD97706),
    warningSoft = Color(0xFFFEF3C7),
    danger = Color(0xFFD93636),
    dangerSoft = Color(0xFFFEE2E2),
    noticeBg = Color(0xFFFFFBEB),
    overlayScrim = Color(0x52000000),
    glassFloating = Color(0x80FFFFFF),
    glassBorder = Color(0x16141414),
    glassShadow = Color(0x12000000),
    glassChip = Color(0x4CFFFFFF),
    glassChipBorder = Color(0x7AFFFFFF),
    isDark = false,
)

private val VeloxDarkMaterialColorScheme = darkColorScheme(
    primary = Color(0xFFF5F5F7),
    onPrimary = Color(0xFF141414),
    primaryContainer = Color(0xFF2C2C32),
    onPrimaryContainer = Color(0xFFF5F5F7),
    secondary = Color(0xFF1677FF),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0x241677FF),
    onSecondaryContainer = Color(0xFFF5F5F7),
    tertiary = Color(0xFF4ADE80),
    onTertiary = Color(0xFF141414),
    background = Color(0xFF141414),
    onBackground = Color(0xFFF5F5F7),
    surface = Color(0xFF1E1E22),
    onSurface = Color(0xFFF5F5F7),
    surfaceVariant = Color(0xFF2C2C32),
    onSurfaceVariant = Color(0xFFA1A1AA),
    surfaceContainerLowest = Color(0xFF141414),
    surfaceContainerLow = Color(0xFF1C1C1E),
    surfaceContainer = Color(0xFF1E1E22),
    surfaceContainerHigh = Color(0xFF26262C),
    surfaceContainerHighest = Color(0xFF2C2C32),
    outline = Color(0xFF303038),
    outlineVariant = Color(0xFF28282E),
    error = Color(0xFFFF6B6B),
    onError = Color(0xFF141414),
)

private val VeloxLightMaterialColorScheme = lightColorScheme(
    primary = Color(0xFF141414),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFEFEFF4),
    onPrimaryContainer = Color(0xFF141414),
    secondary = Color(0xFF1677FF),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0x141677FF),
    onSecondaryContainer = Color(0xFF141414),
    tertiary = Color(0xFF16A34A),
    onTertiary = Color(0xFFFFFFFF),
    background = Color(0xFFFCFCFC),
    onBackground = Color(0xFF141414),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF141414),
    surfaceVariant = Color(0xFFF2F2F7),
    onSurfaceVariant = Color(0xFF6E6E73),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFFCFCFC),
    surfaceContainer = Color(0xFFF7F7F7),
    surfaceContainerHigh = Color(0xFFF2F2F7),
    surfaceContainerHighest = Color(0xFFE5E5EA),
    outline = Color(0xFFE5E5EA),
    outlineVariant = Color(0xFFE8E8ED),
    error = Color(0xFFD93636),
    onError = Color(0xFFFFFFFF),
)

/**
 * Typography scale enforcing zero-jitter tabular numerals (`fontFeatureSettings = "tnum"`)
 * across Device IDs, passcodes, and live streaming telemetry.
 */
@Immutable
data class VeloxTypeScale(
    val displayDeviceId: TextStyle = TextStyle(
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.Bold,
        fontSize = 28.sp,
        lineHeight = 34.sp,
        letterSpacing = 0.05.em,
        fontFeatureSettings = "tnum",
    ),
    val displayPin: TextStyle = TextStyle(
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.SemiBold,
        fontSize = 22.sp,
        lineHeight = 28.sp,
        letterSpacing = 0.06.em,
        fontFeatureSettings = "tnum",
    ),
    val titlePage: TextStyle = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Bold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        letterSpacing = (-0.015).em,
    ),
    val titleSection: TextStyle = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 15.sp,
        lineHeight = 20.sp,
    ),
    val bodyPrimary: TextStyle = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 14.sp,
        lineHeight = 20.sp,
    ),
    val bodySecondary: TextStyle = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 13.sp,
        lineHeight = 18.sp,
    ),
    val bodySecondaryTabular: TextStyle = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 13.sp,
        lineHeight = 18.sp,
        fontFeatureSettings = "tnum",
    ),
    val captionBadge: TextStyle = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 11.5.sp,
        lineHeight = 14.sp,
        fontFeatureSettings = "tnum",
    ),
    val monoTelemetry: TextStyle = TextStyle(
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontFeatureSettings = "tnum",
    ),
    val monoInput: TextStyle = TextStyle(
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.Medium,
        fontSize = 15.sp,
        lineHeight = 20.sp,
        letterSpacing = 0.03.em,
        fontFeatureSettings = "tnum",
    ),
)

object VeloxRadius {
    val xs = 6.dp
    val sm = 10.dp
    val input = 12.dp
    val segment = 13.dp
    val md = 16.dp
    val lg = 18.dp
    val pill = 9999.dp
}

private val VeloxMaterialTypography = Typography(
    headlineSmall = VeloxTypeScale().titlePage,
    titleMedium = VeloxTypeScale().titleSection,
    bodyMedium = VeloxTypeScale().bodyPrimary,
    bodySmall = VeloxTypeScale().bodySecondary,
    labelSmall = VeloxTypeScale().captionBadge,
)

private val VeloxMaterialShapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp),
    small = RoundedCornerShape(10.dp),
    medium = RoundedCornerShape(16.dp),
    large = RoundedCornerShape(18.dp),
    extraLarge = RoundedCornerShape(24.dp),
)

val LocalVeloxColors = staticCompositionLocalOf { VeloxSandLightColors }
val LocalVeloxTypography = staticCompositionLocalOf { VeloxTypeScale() }

object VeloxTheme {
    val colors: VeloxSandColors
        @Composable get() = LocalVeloxColors.current

    val typography: VeloxTypeScale
        @Composable get() = LocalVeloxTypography.current
}

@Composable
fun VeloxRemoteTheme(
    themeMode: AppThemeMode = AppThemeMode.SYSTEM,
    content: @Composable () -> Unit,
) {
    val useDark = when (themeMode) {
        AppThemeMode.DARK -> true
        AppThemeMode.LIGHT -> false
        AppThemeMode.SYSTEM -> isSystemInDarkTheme()
    }
    val sandColors = if (useDark) VeloxSandDarkColors else VeloxSandLightColors
    val colorScheme = if (useDark) VeloxDarkMaterialColorScheme else VeloxLightMaterialColorScheme

    CompositionLocalProvider(
        LocalVeloxColors provides sandColors,
        LocalVeloxTypography provides VeloxTypeScale(),
    ) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = VeloxMaterialTypography,
            shapes = VeloxMaterialShapes,
            content = content,
        )
    }
}
