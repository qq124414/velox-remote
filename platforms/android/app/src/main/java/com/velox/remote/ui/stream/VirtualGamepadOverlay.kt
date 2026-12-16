package com.velox.remote.ui.stream

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.velox.remote.R
import com.velox.remote.domain.model.KeyBindingOption
import com.velox.remote.domain.model.KeymapProfile
import com.velox.remote.domain.model.KeymapWidget
import com.velox.remote.domain.model.KeymapWidgetKind
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxGlassPill
import com.velox.remote.ui.components.VeloxInputField
import com.velox.remote.ui.components.VeloxPrimaryCapsuleButton
import com.velox.remote.ui.components.VeloxSecondaryCapsuleButton
import com.velox.remote.ui.components.VeloxSegmentControl
import com.velox.remote.ui.components.VeloxSegmentItem
import com.velox.remote.ui.theme.VeloxMotion
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme
import java.util.Locale
import java.util.UUID
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * Standard XInput/SDL gamepad button bitmasks matching `include/vx_core.h`.
 */
object VxGamepadMasks {
    const val DPAD_UP: Int = 1 shl 0
    const val DPAD_DOWN: Int = 1 shl 1
    const val DPAD_LEFT: Int = 1 shl 2
    const val DPAD_RIGHT: Int = 1 shl 3
    const val START: Int = 1 shl 4
    const val BACK: Int = 1 shl 5
    const val LEFT_THUMB: Int = 1 shl 6
    const val RIGHT_THUMB: Int = 1 shl 7
    const val LEFT_SHOULDER: Int = 1 shl 8
    const val RIGHT_SHOULDER: Int = 1 shl 9
    const val GUIDE: Int = 1 shl 10
    const val A: Int = 1 shl 12
    const val B: Int = 1 shl 13
    const val X: Int = 1 shl 14
    const val Y: Int = 1 shl 15
}

/**
 * Data-driven Custom Virtual Keymap Overlay & Interactive Drag/Resize/Opacity Editor
 * backed by Rust `vx_keymap_*` (`docs/DESIGN_SYSTEM.md` §7.2):
 *
 * - Floating liquid-glass preset bar (`手柄` / `FPS 键鼠` / `MOBA` / `办公快捷` + custom presets).
 * - Play mode: renders ergonomic Xbox dual-stick overlay for `xbox_standard` OR data-driven
 *   frosted Sand widgets (`Key`, `MouseBtn`, `Wheel`, `Stick`, `Macro`, `GyroToggle`) triggering
 *   `vx_keymap_trigger_widget` directly.
 * - Edit mode: `24dp` subtle grid canvas, drag-to-move `(norm_x, norm_y)`, `1.5dp` `blueAccent`
 *   selection stroke (zero glow), Size (`0.6x–1.8x`) & Opacity (`20%–90%`) inspector sliders,
 *   `+ Add Key / Macro` sheet, `+ New Preset` creator, `Reset`, and monochrome `Save`.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun VirtualGamepadOverlay(
    profiles: List<KeymapProfile>,
    activeProfile: KeymapProfile?,
    editMode: Boolean,
    onSelectProfile: (String) -> Unit,
    onToggleEditMode: (Boolean) -> Unit,
    onSaveProfile: (KeymapProfile) -> Unit,
    onResetOrDeleteProfile: (String) -> Unit,
    onTriggerWidget: (widgetId: String, pressed: Boolean, axisX: Float, axisY: Float) -> Unit,
    onToggleGyroFromWidget: () -> Unit,
    onGamepadStateChanged: (
        padId: Int,
        buttons: Int,
        lx: Float,
        ly: Float,
        rx: Float,
        ry: Float,
        lt: Float,
        rt: Float,
    ) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    val density = LocalDensity.current

    var draftProfile by remember(activeProfile, editMode) {
        mutableStateOf(
            activeProfile ?: KeymapProfile(
                id = KeymapProfile.ID_XBOX_STANDARD,
                name = "Gamepad",
                builtin = true,
            ),
        )
    }
    var selectedWidgetId by remember(editMode, draftProfile.id) {
        mutableStateOf<String?>(null)
    }
    var showAddWidgetDialog by remember { mutableStateOf(false) }
    var showNewPresetDialog by remember { mutableStateOf(false) }
    var newPresetNameDraft by remember { mutableStateOf("") }

    LaunchedEffect(activeProfile) {
        if (!editMode && activeProfile != null) {
            draftProfile = activeProfile
        }
    }

    val gamepadLabel = stringResource(R.string.keymap_preset_gamepad)
    val fpsLabel = stringResource(R.string.keymap_preset_fps)
    val mobaLabel = stringResource(R.string.keymap_preset_moba)
    val officeLabel = stringResource(R.string.keymap_preset_office)

    val displayProfiles = remember(profiles, activeProfile) {
        if (profiles.isNotEmpty()) {
            profiles
        } else {
            listOf(
                activeProfile ?: KeymapProfile(
                    id = KeymapProfile.ID_XBOX_STANDARD,
                    name = gamepadLabel,
                    builtin = true,
                ),
            )
        }
    }

    val segmentItems = remember(displayProfiles, gamepadLabel, fpsLabel, mobaLabel, officeLabel) {
        displayProfiles.take(4).map { profile ->
            val localizedLabel = when (profile.id) {
                KeymapProfile.ID_XBOX_STANDARD -> gamepadLabel
                KeymapProfile.ID_FPS_SHOOTER -> fpsLabel
                KeymapProfile.ID_MOBA_ARPG -> mobaLabel
                KeymapProfile.ID_DESKTOP_OFFICE -> officeLabel
                else -> profile.name
            }
            VeloxSegmentItem(id = profile.id, label = localizedLabel)
        }
    }

    val activeId = activeProfile?.id ?: draftProfile.id

    Box(modifier = modifier.fillMaxSize()) {
        // Edit-Mode Dimmed Translucent Grid Canvas (§7.2)
        if (editMode) {
            Canvas(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.38f)),
            ) {
                val stepPx = 24.dp.toPx()
                val gridColor = Color.White.copy(alpha = 0.06f)
                var x = stepPx
                while (x < size.width) {
                    drawLine(gridColor, Offset(x, 0f), Offset(x, size.height), strokeWidth = 1f)
                    x += stepPx
                }
                var y = stepPx
                while (y < size.height) {
                    drawLine(gridColor, Offset(0f, y), Offset(size.width, y), strokeWidth = 1f)
                    y += stepPx
                }
            }
        }

        // Play / Edit Widgets Surface
        val renderXboxGamepad = !editMode &&
            activeId == KeymapProfile.ID_XBOX_STANDARD &&
            draftProfile.widgets.isEmpty()

        if (renderXboxGamepad) {
            XboxDualStickLayer(onGamepadStateChanged = onGamepadStateChanged)
        } else {
            BoxWithConstraints(
                modifier = Modifier
                    .fillMaxSize()
                    .safeDrawingPadding(),
            ) {
                val areaW = with(density) { maxWidth.toPx().coerceAtLeast(1f) }
                val areaH = with(density) { maxHeight.toPx().coerceAtLeast(1f) }

                draftProfile.widgets.forEach { widget ->
                    val baseDp = when (widget.kind) {
                        KeymapWidgetKind.STICK -> 108.dp
                        KeymapWidgetKind.MACRO -> 64.dp
                        else -> 54.dp
                    }
                    val scaledSize = (baseDp * widget.sizeScale.coerceIn(0.6f, 1.8f))
                    val sizePx = with(density) { scaledSize.toPx() }
                    val offsetX = (widget.normX * areaW - sizePx / 2f).coerceIn(0f, (areaW - sizePx).coerceAtLeast(0f))
                    val offsetY = (widget.normY * areaH - sizePx / 2f).coerceIn(0f, (areaH - sizePx).coerceAtLeast(0f))

                    KeymapWidgetView(
                        widget = widget,
                        sizeDp = scaledSize,
                        editMode = editMode,
                        selected = editMode && selectedWidgetId == widget.id,
                        onSelect = { selectedWidgetId = widget.id },
                        onDragDelta = { dx, dy ->
                            val nx = ((widget.normX * areaW + dx) / areaW).coerceIn(0.04f, 0.96f)
                            val ny = ((widget.normY * areaH + dy) / areaH).coerceIn(0.06f, 0.94f)
                            draftProfile = draftProfile.copy(
                                widgets = draftProfile.widgets.map {
                                    if (it.id == widget.id) it.copy(normX = nx, normY = ny) else it
                                },
                            )
                        },
                        onTrigger = { pressed, ax, ay ->
                            onTriggerWidget(widget.id, pressed, ax, ay)
                            if (widget.kind == KeymapWidgetKind.GYRO_TOGGLE && pressed) {
                                onToggleGyroFromWidget()
                            }
                        },
                        modifier = Modifier.offset {
                            IntOffset(offsetX.roundToInt(), offsetY.roundToInt())
                        },
                    )
                }
            }
        }

        // Top Bar: Preset Switcher (Play Mode) OR Action Strip (Edit Mode)
        Box(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .safeDrawingPadding()
                .padding(top = 10.dp, start = 12.dp, end = 12.dp),
        ) {
            if (!editMode) {
                VeloxGlassPill(shape = RoundedCornerShape(VeloxRadius.pill)) {
                    Row(
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        VeloxSegmentControl(
                            items = segmentItems,
                            selectedId = activeId,
                            onSelect = onSelectProfile,
                            glass = true,
                            modifier = Modifier.widthIn(min = 210.dp, max = 320.dp),
                        )
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Add,
                            contentDescription = stringResource(R.string.keymap_preset_new),
                            onClick = {
                                newPresetNameDraft = ""
                                showNewPresetDialog = true
                            },
                            size = 34.dp,
                            iconSize = 16.dp,
                            glass = true,
                        )
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Edit,
                            contentDescription = stringResource(R.string.keymap_editor_title),
                            onClick = { onToggleEditMode(true) },
                            size = 34.dp,
                            iconSize = 15.dp,
                            glass = true,
                        )
                    }
                }
            } else {
                VeloxGlassPill(shape = RoundedCornerShape(VeloxRadius.pill)) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        VeloxSecondaryCapsuleButton(
                            text = stringResource(R.string.keymap_editor_add),
                            leadingIcon = Icons.Rounded.Add,
                            onClick = { showAddWidgetDialog = true },
                            height = 34.dp,
                        )
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Refresh,
                            contentDescription = stringResource(R.string.keymap_editor_reset),
                            onClick = {
                                onResetOrDeleteProfile(draftProfile.id)
                                selectedWidgetId = null
                            },
                            size = 34.dp,
                            iconSize = 16.dp,
                            glass = true,
                        )
                        VeloxPrimaryCapsuleButton(
                            text = stringResource(R.string.keymap_editor_save),
                            onClick = { onSaveProfile(draftProfile) },
                            height = 34.dp,
                        )
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Close,
                            contentDescription = stringResource(R.string.common_cancel),
                            onClick = { onToggleEditMode(false) },
                            size = 34.dp,
                            iconSize = 16.dp,
                            glass = true,
                        )
                    }
                }
            }
        }

        // Bottom Floating Inspector Bar when a widget is selected in Edit Mode (§7.2)
        val selectedWidget = if (editMode) {
            draftProfile.widgets.firstOrNull { it.id == selectedWidgetId }
        } else {
            null
        }
        if (selectedWidget != null) {
            VeloxGlassPill(
                shape = RoundedCornerShape(VeloxRadius.lg),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .safeDrawingPadding()
                    .padding(horizontal = 16.dp, vertical = 14.dp)
                    .widthIn(max = 460.dp),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = stringResource(R.string.keymap_editor_size),
                                style = VeloxTheme.typography.captionBadge,
                                color = colors.textSecondary,
                            )
                            Text(
                                text = String.format(Locale.US, "%.1fx", selectedWidget.sizeScale),
                                style = VeloxTheme.typography.monoTelemetry,
                                color = colors.textPrimary,
                            )
                        }
                        Slider(
                            value = selectedWidget.sizeScale,
                            onValueChange = { nextScale ->
                                draftProfile = draftProfile.copy(
                                    widgets = draftProfile.widgets.map {
                                        if (it.id == selectedWidget.id) it.copy(sizeScale = nextScale) else it
                                    },
                                )
                            },
                            valueRange = 0.6f..1.8f,
                            colors = SliderDefaults.colors(
                                thumbColor = colors.accent,
                                activeTrackColor = colors.blueAccent,
                                inactiveTrackColor = colors.glassChip,
                            ),
                        )
                    }

                    Column(modifier = Modifier.weight(1f)) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = stringResource(R.string.keymap_editor_opacity),
                                style = VeloxTheme.typography.captionBadge,
                                color = colors.textSecondary,
                            )
                            Text(
                                text = "${(selectedWidget.opacity * 100f).roundToInt()}%",
                                style = VeloxTheme.typography.monoTelemetry,
                                color = colors.textPrimary,
                            )
                        }
                        Slider(
                            value = selectedWidget.opacity,
                            onValueChange = { nextOpacity ->
                                draftProfile = draftProfile.copy(
                                    widgets = draftProfile.widgets.map {
                                        if (it.id == selectedWidget.id) it.copy(opacity = nextOpacity) else it
                                    },
                                )
                            },
                            valueRange = 0.2f..0.9f,
                            colors = SliderDefaults.colors(
                                thumbColor = colors.accent,
                                activeTrackColor = colors.blueAccent,
                                inactiveTrackColor = colors.glassChip,
                            ),
                        )
                    }

                    VeloxCircleIconButton(
                        icon = Icons.Rounded.DeleteOutline,
                        contentDescription = stringResource(R.string.keymap_editor_delete),
                        onClick = {
                            draftProfile = draftProfile.copy(
                                widgets = draftProfile.widgets.filterNot { it.id == selectedWidget.id },
                            )
                            selectedWidgetId = null
                        },
                        iconTint = colors.danger,
                        size = 38.dp,
                        glass = true,
                    )
                }
            }
        }
    }

    // Add Key / Macro Dialog
    if (showAddWidgetDialog) {
        var customLabel by remember { mutableStateOf("") }
        var pickedOption by remember { mutableStateOf(KeyBindingOption.QUICK_BINDINGS.first()) }
        AlertDialog(
            onDismissRequest = { showAddWidgetDialog = false },
            containerColor = colors.cardBg,
            titleContentColor = colors.textPrimary,
            textContentColor = colors.textSecondary,
            title = {
                Text(
                    text = stringResource(R.string.keymap_editor_add),
                    style = VeloxTheme.typography.titleSection,
                )
            },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    VeloxInputField(
                        value = customLabel,
                        onValueChange = { customLabel = it.take(10) },
                        placeholder = stringResource(R.string.keymap_editor_label_hint),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        KeyBindingOption.QUICK_BINDINGS.forEach { opt ->
                            val selected = opt == pickedOption
                            Surface(
                                onClick = {
                                    pickedOption = opt
                                    if (customLabel.isBlank()) customLabel = opt.label
                                },
                                color = if (selected) colors.blueTint else colors.inputBg,
                                shape = RoundedCornerShape(VeloxRadius.sm),
                                border = BorderStroke(
                                    width = if (selected) 1.dp else 0.8.dp,
                                    color = if (selected) colors.blueAccent else colors.cardBorder,
                                ),
                            ) {
                                Text(
                                    text = opt.label,
                                    style = VeloxTheme.typography.captionBadge,
                                    color = if (selected) colors.blueAccent else colors.textPrimary,
                                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = {
                VeloxPrimaryCapsuleButton(
                    text = stringResource(R.string.keymap_editor_add),
                    onClick = {
                        val newWidget = KeymapWidget(
                            id = "w_${UUID.randomUUID().toString().take(8)}",
                            label = customLabel.trim().ifEmpty { pickedOption.label },
                            kind = pickedOption.kind,
                            normX = 0.5f,
                            normY = 0.5f,
                            sizeScale = 1.0f,
                            opacity = 0.72f,
                            keyCode = pickedOption.keyCode,
                            modifiers = pickedOption.modifiers,
                        )
                        draftProfile = draftProfile.copy(widgets = draftProfile.widgets + newWidget)
                        selectedWidgetId = newWidget.id
                        showAddWidgetDialog = false
                    },
                    height = 38.dp,
                )
            },
            dismissButton = {
                TextButton(onClick = { showAddWidgetDialog = false }) {
                    Text(stringResource(R.string.common_cancel), color = colors.textSecondary)
                }
            },
        )
    }

    // Create New Keymap Preset Dialog
    if (showNewPresetDialog) {
        AlertDialog(
            onDismissRequest = { showNewPresetDialog = false },
            containerColor = colors.cardBg,
            titleContentColor = colors.textPrimary,
            textContentColor = colors.textSecondary,
            title = {
                Text(
                    text = stringResource(R.string.keymap_preset_new),
                    style = VeloxTheme.typography.titleSection,
                )
            },
            text = {
                VeloxInputField(
                    value = newPresetNameDraft,
                    onValueChange = { newPresetNameDraft = it.take(24) },
                    placeholder = stringResource(R.string.keymap_editor_preset_name_hint),
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                VeloxPrimaryCapsuleButton(
                    text = stringResource(R.string.common_save),
                    enabled = newPresetNameDraft.trim().isNotEmpty(),
                    onClick = {
                        val name = newPresetNameDraft.trim()
                        val custom = KeymapProfile(
                            id = "custom_${System.currentTimeMillis()}",
                            name = name,
                            builtin = false,
                            widgets = draftProfile.widgets,
                        )
                        draftProfile = custom
                        showNewPresetDialog = false
                        onSaveProfile(custom)
                        onToggleEditMode(true)
                    },
                    height = 38.dp,
                )
            },
            dismissButton = {
                TextButton(onClick = { showNewPresetDialog = false }) {
                    Text(stringResource(R.string.common_cancel), color = colors.textSecondary)
                }
            },
        )
    }
}

@Composable
private fun KeymapWidgetView(
    widget: KeymapWidget,
    sizeDp: Dp,
    editMode: Boolean,
    selected: Boolean,
    onSelect: () -> Unit,
    onDragDelta: (Float, Float) -> Unit,
    onTrigger: (pressed: Boolean, axisX: Float, axisY: Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    val haptic = LocalHapticFeedback.current
    var pressed by remember { mutableStateOf(false) }
    var stickX by remember { mutableFloatStateOf(0f) }
    var stickY by remember { mutableFloatStateOf(0f) }

    val scale by animateFloatAsState(
        targetValue = if (pressed && !editMode) 0.96f else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "keymapWidgetScale",
    )

    val shape = if (widget.kind == KeymapWidgetKind.MACRO) {
        RoundedCornerShape(VeloxRadius.pill)
    } else {
        CircleShape
    }

    val borderColor = when {
        selected -> colors.blueAccent
        pressed -> colors.blueAccent.copy(alpha = 0.85f)
        else -> colors.glassBorder
    }
    val borderWidth = if (selected) 1.5.dp else 0.8.dp

    if (widget.kind == KeymapWidgetKind.STICK) {
        Box(
            modifier = modifier
                .size(sizeDp)
                .alpha(if (editMode) 0.92f else widget.opacity)
                .then(
                    if (editMode) {
                        Modifier.pointerInput(widget.id) {
                            detectDragGestures(
                                onDragStart = { onSelect() },
                                onDrag = { change, dragAmount ->
                                    change.consume()
                                    onDragDelta(dragAmount.x, dragAmount.y)
                                },
                            )
                        }
                    } else {
                        Modifier.pointerInput(widget.id) {
                            awaitEachGesture {
                                val down = awaitFirstDown(requireUnconsumed = false)
                                pressed = true
                                val radius = (this.size.width * 0.42f).coerceAtLeast(1f)
                                val center = Offset(this.size.width / 2f, this.size.height / 2f)

                                fun update(pos: Offset) {
                                    val dx = pos.x - center.x
                                    val dy = pos.y - center.y
                                    val dist = hypot(dx, dy)
                                    val clamped = dist.coerceAtMost(radius)
                                    val nx = if (dist > 0.001f) (dx / dist) * (clamped / radius) else 0f
                                    val ny = if (dist > 0.001f) (dy / dist) * (clamped / radius) else 0f
                                    stickX = nx
                                    stickY = ny
                                    onTrigger(true, nx.coerceIn(-1f, 1f), ny.coerceIn(-1f, 1f))
                                }

                                update(down.position)
                                val pid = down.id
                                while (true) {
                                    val ev = awaitPointerEvent()
                                    val ch = ev.changes.firstOrNull { it.id == pid } ?: break
                                    if (!ch.pressed) {
                                        ch.consume()
                                        break
                                    }
                                    ch.consume()
                                    update(ch.position)
                                }
                                pressed = false
                                stickX = 0f
                                stickY = 0f
                                onTrigger(false, 0f, 0f)
                            }
                        }
                    },
                ),
            contentAlignment = Alignment.Center,
        ) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val outerR = this.size.minDimension / 2f - 2.dp.toPx()
                val thumbR = outerR * 0.40f
                val center = Offset(this.size.width / 2f, this.size.height / 2f)
                val travel = outerR - thumbR * 0.6f
                val knob = Offset(center.x + stickX * travel, center.y + stickY * travel)

                drawCircle(color = colors.glassFloating, radius = outerR, center = center)
                drawCircle(
                    color = borderColor,
                    radius = outerR,
                    center = center,
                    style = Stroke(width = borderWidth.toPx()),
                )
                drawCircle(
                    color = if (pressed) colors.accent.copy(alpha = 0.72f) else colors.inputBg,
                    radius = thumbR,
                    center = knob,
                )
            }
            Text(
                text = widget.label,
                fontSize = 12.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        return
    }

    Box(
        modifier = modifier
            .size(width = if (widget.kind == KeymapWidgetKind.MACRO) sizeDp * 1.45f else sizeDp, height = sizeDp)
            .scale(scale)
            .alpha(if (editMode) 0.94f else if (pressed) 0.92f else widget.opacity)
            .clip(shape)
            .background(if (pressed && !editMode) colors.blueTint else colors.glassFloating)
            .border(borderWidth, borderColor, shape)
            .then(
                if (editMode) {
                    Modifier.pointerInput(widget.id) {
                        detectDragGestures(
                            onDragStart = { onSelect() },
                            onDrag = { change, dragAmount ->
                                change.consume()
                                onDragDelta(dragAmount.x, dragAmount.y)
                            },
                        )
                    }
                } else {
                    Modifier.pointerInput(widget.id) {
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            down.consume()
                            pressed = true
                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            onTrigger(true, 0f, 0f)
                            waitForUpOrCancellation()
                            pressed = false
                            onTrigger(false, 0f, 0f)
                        }
                    }
                },
            ),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = widget.label,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (pressed && !editMode) colors.blueAccent else colors.textPrimary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 6.dp),
        )
    }
}

@Composable
private fun XboxDualStickLayer(
    onGamepadStateChanged: (
        padId: Int,
        buttons: Int,
        lx: Float,
        ly: Float,
        rx: Float,
        ry: Float,
        lt: Float,
        rt: Float,
    ) -> Unit,
) {
    val colors = VeloxTheme.colors
    var buttons by remember { mutableIntStateOf(0) }
    var lx by remember { mutableFloatStateOf(0f) }
    var ly by remember { mutableFloatStateOf(0f) }
    var rx by remember { mutableFloatStateOf(0f) }
    var ry by remember { mutableFloatStateOf(0f) }
    var lt by remember { mutableFloatStateOf(0f) }
    var rt by remember { mutableFloatStateOf(0f) }

    fun emitState() {
        onGamepadStateChanged(0, buttons, lx, ly, rx, ry, lt, rt)
    }

    fun setButton(mask: Int, pressed: Boolean) {
        val next = if (pressed) buttons or mask else buttons and mask.inv()
        if (next != buttons) {
            buttons = next
            emitState()
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            onGamepadStateChanged(0, 0, 0f, 0f, 0f, 0f, 0f, 0f)
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .padding(horizontal = 16.dp, vertical = 56.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.TopCenter),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                GamepadPillButton("LT", 64.dp, 36.dp, colors.textPrimary) { pressed ->
                    lt = if (pressed) 1f else 0f
                    emitState()
                }
                GamepadPillButton("LB", 60.dp, 36.dp, colors.textPrimary) {
                    setButton(VxGamepadMasks.LEFT_SHOULDER, it)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                GamepadPillButton("BACK", 56.dp, 28.dp, colors.textSecondary) {
                    setButton(VxGamepadMasks.BACK, it)
                }
                GamepadPillButton("GUIDE", 60.dp, 28.dp, colors.blueAccent) {
                    setButton(VxGamepadMasks.GUIDE, it)
                }
                GamepadPillButton("START", 60.dp, 28.dp, colors.textSecondary) {
                    setButton(VxGamepadMasks.START, it)
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                GamepadPillButton("RB", 60.dp, 36.dp, colors.textPrimary) {
                    setButton(VxGamepadMasks.RIGHT_SHOULDER, it)
                }
                GamepadPillButton("RT", 64.dp, 36.dp, colors.textPrimary) { pressed ->
                    rt = if (pressed) 1f else 0f
                    emitState()
                }
            }
        }

        Row(
            modifier = Modifier.align(Alignment.BottomStart),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                VirtualAnalogStick("L", 112.dp) { nx, ny ->
                    lx = nx
                    ly = ny
                    emitState()
                }
                GamepadPillButton("L3", 48.dp, 26.dp, colors.textSecondary) {
                    setButton(VxGamepadMasks.LEFT_THUMB, it)
                }
            }
            VirtualDpad { mask, pressed -> setButton(mask, pressed) }
        }

        Row(
            modifier = Modifier.align(Alignment.BottomEnd),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                VirtualAnalogStick("R", 102.dp) { nx, ny ->
                    rx = nx
                    ry = ny
                    emitState()
                }
                GamepadPillButton("R3", 48.dp, 26.dp, colors.textSecondary) {
                    setButton(VxGamepadMasks.RIGHT_THUMB, it)
                }
            }
            VirtualAbxyDiamond { mask, pressed -> setButton(mask, pressed) }
        }
    }
}

@Composable
private fun VirtualAnalogStick(
    label: String,
    size: Dp,
    onAxisChanged: (Float, Float) -> Unit,
) {
    val colors = VeloxTheme.colors
    var knobX by remember { mutableFloatStateOf(0f) }
    var knobY by remember { mutableFloatStateOf(0f) }
    var active by remember { mutableStateOf(false) }

    val opacity by animateFloatAsState(
        targetValue = if (active) 0.82f else 0.42f,
        animationSpec = VeloxMotion.snappy(),
        label = "stickAlpha",
    )

    Box(
        modifier = Modifier
            .size(size)
            .alpha(opacity)
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    active = true
                    val radius = (this.size.width.coerceAtMost(this.size.height) * 0.42f)
                        .coerceAtLeast(1f)
                    val center = Offset(this.size.width / 2f, this.size.height / 2f)

                    fun update(pos: Offset) {
                        val dx = pos.x - center.x
                        val dy = pos.y - center.y
                        val dist = hypot(dx, dy)
                        val clampedDist = dist.coerceAtMost(radius)
                        val nx = if (dist > 0.001f) (dx / dist) * (clampedDist / radius) else 0f
                        val ny = if (dist > 0.001f) (dy / dist) * (clampedDist / radius) else 0f
                        knobX = nx
                        knobY = ny
                        onAxisChanged(nx.coerceIn(-1f, 1f), ny.coerceIn(-1f, 1f))
                    }

                    update(down.position)
                    val pointerId = down.id
                    while (true) {
                        val event = awaitPointerEvent()
                        val change = event.changes.firstOrNull { it.id == pointerId } ?: break
                        if (!change.pressed) {
                            change.consume()
                            break
                        }
                        change.consume()
                        update(change.position)
                    }
                    active = false
                    knobX = 0f
                    knobY = 0f
                    onAxisChanged(0f, 0f)
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val outerR = this.size.minDimension / 2f - 2.dp.toPx()
            val thumbR = outerR * 0.42f
            val center = Offset(this.size.width / 2f, this.size.height / 2f)
            val travel = outerR - thumbR * 0.6f
            val knobCenter = Offset(center.x + knobX * travel, center.y + knobY * travel)

            drawCircle(color = colors.glassFloating, radius = outerR, center = center)
            drawCircle(
                color = if (active) colors.blueAccent else colors.glassBorder,
                radius = outerR,
                center = center,
                style = Stroke(width = 1.2.dp.toPx()),
            )
            drawCircle(
                color = if (active) colors.accent.copy(alpha = 0.72f) else colors.inputBg,
                radius = thumbR,
                center = knobCenter,
            )
        }
        Text(
            text = label,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = if (active) colors.accentText else colors.textPrimary,
        )
    }
}

@Composable
private fun VirtualDpad(onDirectionChanged: (Int, Boolean) -> Unit) {
    val colors = VeloxTheme.colors
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        GamepadCircleButton("▲", 38.dp, colors.textPrimary) { onDirectionChanged(VxGamepadMasks.DPAD_UP, it) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            GamepadCircleButton("◀", 38.dp, colors.textPrimary) { onDirectionChanged(VxGamepadMasks.DPAD_LEFT, it) }
            Spacer(modifier = Modifier.width(34.dp))
            GamepadCircleButton("▶", 38.dp, colors.textPrimary) { onDirectionChanged(VxGamepadMasks.DPAD_RIGHT, it) }
        }
        GamepadCircleButton("▼", 38.dp, colors.textPrimary) { onDirectionChanged(VxGamepadMasks.DPAD_DOWN, it) }
    }
}

@Composable
private fun VirtualAbxyDiamond(onButtonChanged: (Int, Boolean) -> Unit) {
    val colors = VeloxTheme.colors
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        GamepadCircleButton("Y", 44.dp, colors.warning) { onButtonChanged(VxGamepadMasks.Y, it) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            GamepadCircleButton("X", 44.dp, colors.blueAccent) { onButtonChanged(VxGamepadMasks.X, it) }
            Spacer(modifier = Modifier.width(38.dp))
            GamepadCircleButton("B", 44.dp, colors.danger) { onButtonChanged(VxGamepadMasks.B, it) }
        }
        GamepadCircleButton("A", 44.dp, colors.success) { onButtonChanged(VxGamepadMasks.A, it) }
    }
}

@Composable
private fun GamepadCircleButton(
    label: String,
    size: Dp,
    accentColor: Color,
    onPressedChanged: (Boolean) -> Unit,
) {
    val colors = VeloxTheme.colors
    val haptic = LocalHapticFeedback.current
    var pressed by remember { mutableStateOf(false) }

    val opacity by animateFloatAsState(
        targetValue = if (pressed) 0.80f else 0.42f,
        animationSpec = VeloxMotion.snappy(),
        label = "btnAlpha",
    )
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.96f else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "btnScale",
    )

    Box(
        modifier = Modifier
            .size(size)
            .scale(scale)
            .alpha(opacity)
            .clip(CircleShape)
            .background(if (pressed) accentColor.copy(alpha = 0.36f) else colors.glassFloating)
            .border(1.dp, if (pressed) accentColor else colors.glassBorder, CircleShape)
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    down.consume()
                    pressed = true
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    onPressedChanged(true)
                    waitForUpOrCancellation()
                    pressed = false
                    onPressedChanged(false)
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Text(text = label, fontSize = 14.sp, fontWeight = FontWeight.Bold, color = accentColor)
    }
}

@Composable
private fun GamepadPillButton(
    label: String,
    width: Dp,
    height: Dp,
    accentColor: Color,
    onPressedChanged: (Boolean) -> Unit,
) {
    val colors = VeloxTheme.colors
    val haptic = LocalHapticFeedback.current
    var pressed by remember { mutableStateOf(false) }

    val opacity by animateFloatAsState(
        targetValue = if (pressed) 0.80f else 0.42f,
        animationSpec = VeloxMotion.snappy(),
        label = "pillBtnAlpha",
    )
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.96f else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "pillBtnScale",
    )

    Box(
        modifier = Modifier
            .width(width)
            .height(height)
            .scale(scale)
            .alpha(opacity)
            .clip(RoundedCornerShape(10.dp))
            .background(if (pressed) accentColor.copy(alpha = 0.32f) else colors.glassFloating)
            .border(0.8.dp, if (pressed) accentColor else colors.glassBorder, RoundedCornerShape(10.dp))
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    down.consume()
                    pressed = true
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    onPressedChanged(true)
                    waitForUpOrCancellation()
                    pressed = false
                    onPressedChanged(false)
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        Text(text = label, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = accentColor)
    }
}
