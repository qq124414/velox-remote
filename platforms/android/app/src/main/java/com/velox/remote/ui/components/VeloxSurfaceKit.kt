package com.velox.remote.ui.components

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.velox.remote.ui.theme.VeloxMotion
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme

/**
 * Reusable RokBot-inspired "Sand" Compose surface primitives:
 * - [VeloxSandCard]: 16dp rounded card with crisp 0.8dp hairline border and zero glow.
 * - [VeloxCircleIconButton]: 36-38dp circular tactile icon button with optional glass surface.
 * - [VeloxPrimaryCapsuleButton] & [VeloxSecondaryCapsuleButton]: high-contrast monochrome pills.
 * - [VeloxSegmentControl]: calm pill segmented switcher matching `RokSegmentControl`.
 * - [VeloxStatusBadge]: restrained soft-tint semantic status badge (max 1 per list item).
 * - [VeloxGlassPill]: liquid glass floating pill/drawer surface for streaming HUD.
 * - [VeloxEmptyStateCard]: calm centered empty-state card.
 * - [VeloxInputField]: borderless `inputBg` rounded input field.
 */

enum class VeloxBadgeTone {
    NEUTRAL,
    ACCENT,
    INFO,
    SUCCESS,
    WARNING,
    DANGER,
}

@Immutable
data class VeloxSegmentItem(
    val id: String,
    val label: String,
)

@Composable
fun VeloxSandCard(
    modifier: Modifier = Modifier,
    cornerRadius: Dp = VeloxRadius.md,
    contentPadding: PaddingValues = PaddingValues(18.dp),
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val colors = VeloxTheme.colors
    val shape = RoundedCornerShape(cornerRadius)
    val border = BorderStroke(0.8.dp, colors.cardBorder)

    if (onClick != null) {
        val interactionSource = remember { MutableInteractionSource() }
        val pressed by interactionSource.collectIsPressedAsState()
        val scale by animateFloatAsState(
            targetValue = if (pressed) 0.988f else 1f,
            animationSpec = VeloxMotion.snappy(),
            label = "sandCardScale",
        )
        Surface(
            onClick = onClick,
            interactionSource = interactionSource,
            color = colors.cardBg,
            shape = shape,
            border = border,
            modifier = modifier
                .fillMaxWidth()
                .scale(scale),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(contentPadding),
                content = content,
            )
        }
    } else {
        Surface(
            color = colors.cardBg,
            shape = shape,
            border = border,
            modifier = modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(contentPadding),
                content = content,
            )
        }
    }
}

@Composable
fun VeloxCircleIconButton(
    icon: ImageVector,
    contentDescription: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    size: Dp = 36.dp,
    iconSize: Dp = 17.dp,
    highlighted: Boolean = false,
    glass: Boolean = false,
    enabled: Boolean = true,
    iconTint: Color? = null,
    iconRotationDegrees: Float = 0f,
) {
    val colors = VeloxTheme.colors
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed && enabled) 0.96f else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "circleIconScale",
    )

    val resolvedTint = iconTint ?: if (highlighted) colors.blueAccent else colors.textPrimary
    val resolvedBg = when {
        highlighted -> colors.blueTint
        glass -> colors.glassFloating
        else -> colors.cardBg
    }
    val resolvedBorder = when {
        highlighted -> colors.blueAccent.copy(alpha = 0.72f)
        glass -> colors.glassBorder
        else -> colors.cardBorder
    }

    Surface(
        onClick = onClick,
        enabled = enabled,
        interactionSource = interactionSource,
        shape = CircleShape,
        color = resolvedBg,
        border = BorderStroke(if (highlighted) 1.dp else 0.8.dp, resolvedBorder),
        shadowElevation = if (glass) 6.dp else 0.dp,
        modifier = modifier
            .size(size)
            .scale(scale),
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = if (enabled) resolvedTint else colors.textTertiary,
                modifier = Modifier
                    .size(iconSize)
                    .rotate(iconRotationDegrees),
            )
        }
    }
}

@Composable
fun VeloxPrimaryCapsuleButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    loading: Boolean = false,
    loadingText: String = text,
    enabled: Boolean = true,
    leadingIcon: ImageVector? = null,
    height: Dp = 44.dp,
) {
    val colors = VeloxTheme.colors
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed && enabled) 0.965f else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "primaryCapsuleScale",
    )

    Button(
        onClick = onClick,
        enabled = enabled,
        interactionSource = interactionSource,
        shape = RoundedCornerShape(VeloxRadius.pill),
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.accent,
            contentColor = colors.accentText,
            disabledContainerColor = colors.accentSoft,
            disabledContentColor = colors.textTertiary,
        ),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 0.dp),
        modifier = modifier
            .height(height)
            .scale(scale),
    ) {
        AnimatedContent(
            targetState = loading,
            transitionSpec = { fadeIn() togetherWith fadeOut() },
            label = "primaryCapsuleLoading",
        ) { isBusy ->
            if (isBusy) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    CircularProgressIndicator(
                        color = colors.accentText,
                        strokeWidth = 2.dp,
                        modifier = Modifier.size(15.dp),
                    )
                    Text(
                        text = loadingText,
                        style = VeloxTheme.typography.bodyPrimary,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                    )
                }
            } else {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (leadingIcon != null) {
                        Icon(
                            imageVector = leadingIcon,
                            contentDescription = null,
                            modifier = Modifier.size(17.dp),
                        )
                    }
                    Text(
                        text = text,
                        style = VeloxTheme.typography.bodyPrimary,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@Composable
fun VeloxSecondaryCapsuleButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    height: Dp = 36.dp,
) {
    val colors = VeloxTheme.colors
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.965f else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "secondaryCapsuleScale",
    )

    Surface(
        onClick = onClick,
        interactionSource = interactionSource,
        shape = RoundedCornerShape(VeloxRadius.pill),
        color = colors.accentSoft,
        border = BorderStroke(0.8.dp, colors.cardBorder),
        modifier = modifier
            .height(height)
            .scale(scale),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            if (leadingIcon != null) {
                Icon(
                    imageVector = leadingIcon,
                    contentDescription = null,
                    tint = colors.textSecondary,
                    modifier = Modifier.size(15.dp),
                )
                Spacer(modifier = Modifier.width(6.dp))
            }
            Text(
                text = text,
                style = VeloxTheme.typography.bodySecondary,
                fontWeight = FontWeight.Medium,
                color = colors.textPrimary,
                maxLines = 1,
            )
        }
    }
}

@Composable
fun VeloxSegmentControl(
    items: List<VeloxSegmentItem>,
    selectedId: String,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
    glass: Boolean = false,
) {
    if (items.isEmpty()) return
    val colors = VeloxTheme.colors
    val trackColor = if (glass) colors.glassFloating else colors.inputBg
    val trackBorder = if (glass) colors.glassBorder else colors.cardBorder

    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(VeloxRadius.segment))
            .background(trackColor)
            .border(0.8.dp, trackBorder, RoundedCornerShape(VeloxRadius.segment))
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        items.forEach { item ->
            val selected = item.id == selectedId
            val segShape = RoundedCornerShape(10.dp)
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(34.dp)
                    .clip(segShape)
                    .background(if (selected) colors.bgElevated else Color.Transparent)
                    .then(
                        if (selected) {
                            Modifier.border(0.6.dp, colors.cardBorder, segShape)
                        } else {
                            Modifier
                        },
                    )
                    .clickable {
                        if (!selected) onSelect(item.id)
                    }
                    .padding(horizontal = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = item.label,
                    style = VeloxTheme.typography.bodySecondary,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (selected) colors.textPrimary else colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
fun VeloxStatusBadge(
    text: String,
    tone: VeloxBadgeTone = VeloxBadgeTone.NEUTRAL,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    compact: Boolean = false,
) {
    val colors = VeloxTheme.colors
    val fg = when (tone) {
        VeloxBadgeTone.ACCENT -> colors.accentText
        VeloxBadgeTone.INFO -> colors.blueAccent
        VeloxBadgeTone.SUCCESS -> colors.success
        VeloxBadgeTone.WARNING -> colors.warning
        VeloxBadgeTone.DANGER -> colors.danger
        VeloxBadgeTone.NEUTRAL -> colors.textSecondary
    }
    val bg = when (tone) {
        VeloxBadgeTone.ACCENT -> colors.accent
        VeloxBadgeTone.INFO -> colors.blueTint
        VeloxBadgeTone.SUCCESS -> colors.successSoft
        VeloxBadgeTone.WARNING -> colors.warningSoft
        VeloxBadgeTone.DANGER -> colors.dangerSoft
        VeloxBadgeTone.NEUTRAL -> colors.inputBg
    }

    Row(
        modifier = modifier
            .clip(RoundedCornerShape(VeloxRadius.pill))
            .background(bg)
            .padding(
                horizontal = if (compact) 7.dp else 9.dp,
                vertical = if (compact) 2.dp else 3.5.dp,
            ),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (leadingIcon != null) {
            Icon(
                imageVector = leadingIcon,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(if (compact) 11.dp else 12.dp),
            )
        }
        Text(
            text = text,
            style = VeloxTheme.typography.captionBadge,
            color = fg,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
fun VeloxGlassPill(
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(VeloxRadius.pill),
    onClick: (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    val colors = VeloxTheme.colors
    val border = BorderStroke(0.8.dp, colors.glassBorder)
    if (onClick != null) {
        Surface(
            onClick = onClick,
            color = colors.glassFloating,
            shape = shape,
            border = border,
            shadowElevation = 10.dp,
            modifier = modifier,
            content = content,
        )
    } else {
        Surface(
            color = colors.glassFloating,
            shape = shape,
            border = border,
            shadowElevation = 10.dp,
            modifier = modifier,
            content = content,
        )
    }
}

@Composable
fun VeloxEmptyStateCard(
    icon: ImageVector,
    title: String,
    subtitle: String,
    modifier: Modifier = Modifier,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
) {
    val colors = VeloxTheme.colors
    VeloxSandCard(
        modifier = modifier,
        cornerRadius = VeloxRadius.lg,
        contentPadding = PaddingValues(horizontal = 24.dp, vertical = 28.dp),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .background(colors.inputBg),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = colors.textSecondary,
                    modifier = Modifier.size(22.dp),
                )
            }
            Text(
                text = title,
                style = VeloxTheme.typography.titleSection,
                color = colors.textPrimary,
                textAlign = TextAlign.Center,
            )
            Text(
                text = subtitle,
                style = VeloxTheme.typography.bodySecondary,
                color = colors.textSecondary,
                textAlign = TextAlign.Center,
            )
            if (!actionLabel.isNullOrBlank() && onAction != null) {
                Spacer(modifier = Modifier.height(2.dp))
                VeloxPrimaryCapsuleButton(
                    text = actionLabel,
                    onClick = onAction,
                    height = 38.dp,
                )
            }
        }
    }
}

@Composable
fun VeloxInputField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    textStyle: TextStyle = VeloxTheme.typography.bodyPrimary,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
) {
    val colors = VeloxTheme.colors
    val shape = RoundedCornerShape(VeloxRadius.input)
    var focused by remember { mutableStateOf(false) }

    TextField(
        value = value,
        onValueChange = onValueChange,
        singleLine = true,
        placeholder = {
            Text(
                text = placeholder,
                style = VeloxTheme.typography.bodyPrimary,
                color = colors.textTertiary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        textStyle = textStyle.copy(color = colors.textPrimary),
        keyboardOptions = keyboardOptions,
        keyboardActions = keyboardActions,
        shape = shape,
        colors = TextFieldDefaults.colors(
            focusedContainerColor = colors.inputBg,
            unfocusedContainerColor = colors.inputBg,
            disabledContainerColor = colors.inputBg,
            focusedIndicatorColor = Color.Transparent,
            unfocusedIndicatorColor = Color.Transparent,
            disabledIndicatorColor = Color.Transparent,
            cursorColor = colors.blueAccent,
            focusedTextColor = colors.textPrimary,
            unfocusedTextColor = colors.textPrimary,
        ),
        modifier = modifier
            .clip(shape)
            .border(
                width = if (focused) 1.5.dp else 0.dp,
                color = if (focused) colors.blueAccent else Color.Transparent,
                shape = shape,
            )
            .onFocusChanged { focused = it.isFocused },
    )
}
