package com.velox.remote.ui.stream

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CallEnd
import androidx.compose.material.icons.rounded.CameraAlt
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.FiberManualRecord
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Mouse
import androidx.compose.material.icons.rounded.PictureInPictureAlt
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.Shield
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material.icons.rounded.VolumeOff
import androidx.compose.material.icons.rounded.VolumeUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.velox.remote.R
import com.velox.remote.domain.model.ComboHotkey
import com.velox.remote.domain.model.DisplayPreset
import com.velox.remote.domain.model.MetricHealth
import com.velox.remote.domain.model.RemoteMonitorInfo
import com.velox.remote.domain.model.RemotePowerAction
import com.velox.remote.domain.model.StreamTelemetry
import com.velox.remote.domain.model.TouchInputMode
import com.velox.remote.domain.model.VoiceAudioMode
import com.velox.remote.ui.components.VeloxBadgeTone
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxGlassPill
import com.velox.remote.ui.components.VeloxSegmentControl
import com.velox.remote.ui.components.VeloxSegmentItem
import com.velox.remote.ui.components.VeloxStatusBadge
import com.velox.remote.ui.theme.VeloxMotion
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Liquid-glass magnetic edge-docking floating pill + flat 1st-level quick control drawer
 * (`docs/DESIGN_SYSTEM.md` §7.3 B).
 *
 * Grouped cleanly into 4 quiet sections:
 *  1. Header & Live `tnum` Telemetry Strip (+ calm auto-reconnecting strip)
 *  2. Display (`画面`): presets, real monitor names + All Displays, 4:4:4, HDR, Virtual Display, Privacy Lock
 *  3. Input (`操控`): Trackpad / Touch / Keymap, Soft Keyboard, Edit Keymap, Gyro Aiming, Smart Cmd/Ctrl, Mouse Lock
 *  4. Tools (`工具`): Screenshot, Record MP4, Voice Talk mode, Remote Power menu (Lock/Sleep/Restart/Shut Down),
 *     Clipboard, Send File, Refresh Frame, Combo Hotkeys, and Disconnect.
 */
@Composable
fun FloatingHud(
    peerLabel: String,
    telemetry: StreamTelemetry,
    monitors: List<RemoteMonitorInfo>,
    expanded: Boolean,
    touchMode: TouchInputMode,
    selectedPreset: DisplayPreset,
    voiceMode: VoiceAudioMode,
    autoSwapCmdCtrl: Boolean,
    gyroEnabled: Boolean,
    isRecording: Boolean,
    pinMiniTelemetry: Boolean,
    pointerCaptured: Boolean,
    idleOpacity: Float,
    onToggleExpanded: () -> Unit,
    onCollapse: () -> Unit,
    onEnterPip: () -> Unit,
    onTogglePinTelemetry: () -> Unit,
    onSelectPreset: (DisplayPreset) -> Unit,
    onToggleYuv444: () -> Unit,
    onToggleHdr: () -> Unit,
    onToggleVirtualDisplay: () -> Unit,
    onTogglePrivacyBlank: () -> Unit,
    onSelectMonitor: (Int) -> Unit,
    onToggleHostAudioMute: () -> Unit,
    onSelectVoiceMode: (VoiceAudioMode) -> Unit,
    onSelectTouchMode: (TouchInputMode) -> Unit,
    onOpenKeymapEditor: () -> Unit,
    onToggleGyro: () -> Unit,
    onToggleSwapCmdCtrl: () -> Unit,
    onToggleSoftKeyboard: () -> Unit,
    onTakeScreenshot: () -> Unit,
    onToggleRecording: () -> Unit,
    onSendPowerAction: (RemotePowerAction) -> Unit,
    onSyncClipboard: () -> Unit,
    onPickSendFile: () -> Unit,
    onRequestKeyframe: () -> Unit,
    onTogglePointerCapture: () -> Unit,
    onSendComboHotkey: (ComboHotkey) -> Unit,
    onDisconnect: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()

    var lastInteractionMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var isDimmed by remember { mutableStateOf(false) }

    LaunchedEffect(expanded, lastInteractionMs) {
        if (expanded) {
            isDimmed = false
        } else {
            isDimmed = false
            delay(3_000L)
            isDimmed = true
        }
    }

    val pillAlpha by animateFloatAsState(
        targetValue = if (!expanded && isDimmed) idleOpacity.coerceIn(0.25f, 1f) else 1f,
        animationSpec = VeloxMotion.snappy(),
        label = "hudPillAlpha",
    )

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .safeDrawingPadding(),
    ) {
        val maxWidthPx = with(density) { maxWidth.toPx() }
        val maxHeightPx = with(density) { maxHeight.toPx() }
        val marginPx = with(density) { 12.dp.toPx() }
        val pillWidthPx = with(density) { 118.dp.toPx() }
        val pillHeightPx = with(density) { 38.dp.toPx() }

        val offsetX = remember { Animatable((maxWidthPx - pillWidthPx - marginPx).coerceAtLeast(marginPx)) }
        val offsetY = remember {
            Animatable(
                (maxHeightPx * 0.16f).coerceIn(
                    marginPx,
                    (maxHeightPx - pillHeightPx - marginPx).coerceAtLeast(marginPx),
                ),
            )
        }

        LaunchedEffect(maxWidthPx, maxHeightPx) {
            val minX = marginPx
            val maxX = (maxWidthPx - pillWidthPx - marginPx).coerceAtLeast(minX)
            val minY = marginPx
            val maxY = (maxHeightPx - pillHeightPx - marginPx).coerceAtLeast(minY)
            val snappedX = if (offsetX.value + pillWidthPx / 2f < maxWidthPx / 2f) minX else maxX
            offsetX.snapTo(snappedX.coerceIn(minX, maxX))
            offsetY.snapTo(offsetY.value.coerceIn(minY, maxY))
        }

        // Subtle Reconnecting Banner when auto-reconnect is active (§7.3 B)
        if (telemetry.reconnecting && !expanded) {
            VeloxStatusBadge(
                text = stringResource(R.string.hud_status_reconnecting),
                tone = VeloxBadgeTone.WARNING,
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 12.dp),
            )
        }

        AnimatedVisibility(
            visible = expanded,
            enter = fadeIn(animationSpec = VeloxMotion.drawer()),
            exit = fadeOut(animationSpec = VeloxMotion.drawer()),
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(colors.overlayScrim)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = onCollapse,
                    ),
            )
        }

        AnimatedContent(
            targetState = expanded,
            transitionSpec = {
                (fadeIn(animationSpec = VeloxMotion.drawer()) +
                    scaleIn(initialScale = 0.92f, animationSpec = VeloxMotion.drawer()))
                    .togetherWith(
                        fadeOut(animationSpec = VeloxMotion.snappy()) +
                            scaleOut(targetScale = 0.94f, animationSpec = VeloxMotion.snappy()),
                    )
            },
            label = "hudPillDrawerMorph",
            modifier = Modifier.fillMaxSize(),
        ) { isExpanded ->
            if (!isExpanded) {
                Box(modifier = Modifier.fillMaxSize()) {
                    CollapsedFloatingPill(
                        telemetry = telemetry,
                        isRecording = isRecording,
                        onClick = {
                            lastInteractionMs = System.currentTimeMillis()
                            onToggleExpanded()
                        },
                        modifier = Modifier
                            .offset { IntOffset(offsetX.value.roundToInt(), offsetY.value.roundToInt()) }
                            .alpha(pillAlpha)
                            .pointerInput(maxWidthPx, maxHeightPx) {
                                val velocityTracker = VelocityTracker()
                                detectDragGestures(
                                    onDragStart = {
                                        lastInteractionMs = System.currentTimeMillis()
                                        isDimmed = false
                                        velocityTracker.resetTracking()
                                    },
                                    onDrag = { change, dragAmount ->
                                        change.consume()
                                        lastInteractionMs = System.currentTimeMillis()
                                        velocityTracker.addPosition(
                                            change.uptimeMillis,
                                            change.position,
                                        )
                                        val minX = marginPx
                                        val maxX = (maxWidthPx - pillWidthPx - marginPx).coerceAtLeast(minX)
                                        val minY = marginPx
                                        val maxY = (maxHeightPx - pillHeightPx - marginPx).coerceAtLeast(minY)
                                        scope.launch {
                                            offsetX.snapTo((offsetX.value + dragAmount.x).coerceIn(minX, maxX))
                                            offsetY.snapTo((offsetY.value + dragAmount.y).coerceIn(minY, maxY))
                                        }
                                    },
                                    onDragEnd = {
                                        lastInteractionMs = System.currentTimeMillis()
                                        val velocity = velocityTracker.calculateVelocity()
                                        val minX = marginPx
                                        val maxX = (maxWidthPx - pillWidthPx - marginPx).coerceAtLeast(minX)
                                        val minY = marginPx
                                        val maxY = (maxHeightPx - pillHeightPx - marginPx).coerceAtLeast(minY)
                                        val projectedCenterX =
                                            offsetX.value + pillWidthPx / 2f + velocity.x * 0.08f
                                        val targetX = if (projectedCenterX < maxWidthPx / 2f) minX else maxX
                                        val targetY = (offsetY.value + velocity.y * 0.04f).coerceIn(minY, maxY)
                                        scope.launch {
                                            offsetX.animateTo(
                                                targetValue = targetX,
                                                animationSpec = VeloxMotion.dockSnap(),
                                                initialVelocity = velocity.x,
                                            )
                                        }
                                        scope.launch {
                                            offsetY.animateTo(
                                                targetValue = targetY,
                                                animationSpec = VeloxMotion.dockSnap(),
                                                initialVelocity = velocity.y,
                                            )
                                        }
                                    },
                                )
                            },
                    )
                }
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(12.dp),
                    contentAlignment = Alignment.TopEnd,
                ) {
                    QuickControlDrawer(
                        peerLabel = peerLabel,
                        telemetry = telemetry,
                        monitors = monitors,
                        touchMode = touchMode,
                        selectedPreset = selectedPreset,
                        voiceMode = voiceMode,
                        autoSwapCmdCtrl = autoSwapCmdCtrl,
                        gyroEnabled = gyroEnabled,
                        isRecording = isRecording,
                        pinMiniTelemetry = pinMiniTelemetry,
                        pointerCaptured = pointerCaptured,
                        onCollapse = onCollapse,
                        onEnterPip = onEnterPip,
                        onTogglePinTelemetry = onTogglePinTelemetry,
                        onSelectPreset = onSelectPreset,
                        onToggleYuv444 = onToggleYuv444,
                        onToggleHdr = onToggleHdr,
                        onToggleVirtualDisplay = onToggleVirtualDisplay,
                        onTogglePrivacyBlank = onTogglePrivacyBlank,
                        onSelectMonitor = onSelectMonitor,
                        onToggleHostAudioMute = onToggleHostAudioMute,
                        onSelectVoiceMode = onSelectVoiceMode,
                        onSelectTouchMode = onSelectTouchMode,
                        onOpenKeymapEditor = onOpenKeymapEditor,
                        onToggleGyro = onToggleGyro,
                        onToggleSwapCmdCtrl = onToggleSwapCmdCtrl,
                        onToggleSoftKeyboard = onToggleSoftKeyboard,
                        onTakeScreenshot = onTakeScreenshot,
                        onToggleRecording = onToggleRecording,
                        onSendPowerAction = onSendPowerAction,
                        onSyncClipboard = onSyncClipboard,
                        onPickSendFile = onPickSendFile,
                        onRequestKeyframe = onRequestKeyframe,
                        onTogglePointerCapture = onTogglePointerCapture,
                        onSendComboHotkey = onSendComboHotkey,
                        onDisconnect = onDisconnect,
                    )
                }
            }
        }
    }
}

@Composable
private fun CollapsedFloatingPill(
    telemetry: StreamTelemetry,
    isRecording: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    val dotColor = when {
        isRecording -> colors.danger
        telemetry.reconnecting -> colors.warning
        else -> metricHealthColor(telemetry.fpsHealth)
    }

    VeloxGlassPill(
        onClick = onClick,
        shape = RoundedCornerShape(VeloxRadius.pill),
        modifier = modifier.height(38.dp),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .clip(CircleShape)
                    .background(dotColor),
            )
            AnimatedContent(
                targetState = telemetry.currentFps.roundToInt(),
                transitionSpec = {
                    fadeIn(animationSpec = VeloxMotion.telemetryTick()) togetherWith
                        fadeOut(animationSpec = VeloxMotion.telemetryTick())
                },
                label = "pillFps",
            ) { fps ->
                Text(
                    text = "$fps",
                    style = VeloxTheme.typography.monoTelemetry,
                    color = colors.textPrimary,
                )
            }
            Text(
                text = "·",
                style = VeloxTheme.typography.monoTelemetry,
                color = colors.textTertiary,
            )
            Text(
                text = "${telemetry.networkRttMs.roundToInt()}ms",
                style = VeloxTheme.typography.monoTelemetry,
                color = colors.textSecondary,
            )
            if (telemetry.privacyBlankOn) {
                Icon(
                    imageVector = Icons.Rounded.Shield,
                    contentDescription = stringResource(R.string.hud_display_privacy_lock),
                    tint = colors.danger,
                    modifier = Modifier.size(13.dp),
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun QuickControlDrawer(
    peerLabel: String,
    telemetry: StreamTelemetry,
    monitors: List<RemoteMonitorInfo>,
    touchMode: TouchInputMode,
    selectedPreset: DisplayPreset,
    voiceMode: VoiceAudioMode,
    autoSwapCmdCtrl: Boolean,
    gyroEnabled: Boolean,
    isRecording: Boolean,
    pinMiniTelemetry: Boolean,
    pointerCaptured: Boolean,
    onCollapse: () -> Unit,
    onEnterPip: () -> Unit,
    onTogglePinTelemetry: () -> Unit,
    onSelectPreset: (DisplayPreset) -> Unit,
    onToggleYuv444: () -> Unit,
    onToggleHdr: () -> Unit,
    onToggleVirtualDisplay: () -> Unit,
    onTogglePrivacyBlank: () -> Unit,
    onSelectMonitor: (Int) -> Unit,
    onToggleHostAudioMute: () -> Unit,
    onSelectVoiceMode: (VoiceAudioMode) -> Unit,
    onSelectTouchMode: (TouchInputMode) -> Unit,
    onOpenKeymapEditor: () -> Unit,
    onToggleGyro: () -> Unit,
    onToggleSwapCmdCtrl: () -> Unit,
    onToggleSoftKeyboard: () -> Unit,
    onTakeScreenshot: () -> Unit,
    onToggleRecording: () -> Unit,
    onSendPowerAction: (RemotePowerAction) -> Unit,
    onSyncClipboard: () -> Unit,
    onPickSendFile: () -> Unit,
    onRequestKeyframe: () -> Unit,
    onTogglePointerCapture: () -> Unit,
    onSendComboHotkey: (ComboHotkey) -> Unit,
    onDisconnect: () -> Unit,
) {
    val colors = VeloxTheme.colors
    val route = telemetry.connectionState.routeType

    var powerMenuExpanded by remember { mutableStateOf(false) }
    var pendingConfirmPower by remember { mutableStateOf<RemotePowerAction?>(null) }

    val nativeLabel = stringResource(R.string.hud_preset_native)
    val presetItems = remember(nativeLabel) {
        DisplayPreset.entries.map { preset ->
            VeloxSegmentItem(
                id = preset.id,
                label = if (preset == DisplayPreset.NATIVE) nativeLabel else preset.label,
            )
        }
    }
    val activePresetId = if (selectedPreset != DisplayPreset.NATIVE) {
        selectedPreset.id
    } else {
        telemetry.matchingDisplayPreset.id
    }

    val trackpadLabel = stringResource(R.string.hud_mode_trackpad)
    val directLabel = stringResource(R.string.hud_mode_direct)
    val keymapLabel = stringResource(R.string.hud_input_keymap_mode)
    val touchModeItems = remember(trackpadLabel, directLabel, keymapLabel) {
        listOf(
            VeloxSegmentItem(TouchInputMode.TRACKPAD.name, trackpadLabel),
            VeloxSegmentItem(TouchInputMode.DIRECT.name, directLabel),
            VeloxSegmentItem(TouchInputMode.VIRTUAL_GAMEPAD.name, keymapLabel),
        )
    }

    VeloxGlassPill(
        shape = RoundedCornerShape(VeloxRadius.lg),
        modifier = Modifier
            .widthIn(min = 316.dp, max = 368.dp)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = {},
            ),
    ) {
        Column(
            modifier = Modifier
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // 1. Header & Live Telemetry Strip
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(
                            if (telemetry.connectionState.isConnected) colors.success else colors.warning,
                        ),
                )
                Text(
                    text = peerLabel.ifBlank { stringResource(R.string.hud_remote_host_fallback) },
                    style = VeloxTheme.typography.titleSection,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (route != null) {
                    VeloxStatusBadge(
                        text = route.badgeLabel,
                        tone = VeloxBadgeTone.NEUTRAL,
                        compact = true,
                    )
                }
                VeloxCircleIconButton(
                    icon = Icons.Rounded.PictureInPictureAlt,
                    contentDescription = stringResource(R.string.hud_action_pip),
                    onClick = onEnterPip,
                    size = 32.dp,
                    iconSize = 15.dp,
                    glass = true,
                )
                VeloxCircleIconButton(
                    icon = Icons.Rounded.PushPin,
                    contentDescription = stringResource(R.string.hud_action_pin_telemetry),
                    onClick = onTogglePinTelemetry,
                    highlighted = pinMiniTelemetry,
                    size = 32.dp,
                    iconSize = 15.dp,
                    glass = true,
                )
                VeloxCircleIconButton(
                    icon = Icons.Rounded.Close,
                    contentDescription = stringResource(R.string.hud_action_collapse),
                    onClick = onCollapse,
                    size = 32.dp,
                    iconSize = 15.dp,
                    glass = true,
                )
            }

            if (telemetry.reconnecting) {
                VeloxStatusBadge(
                    text = stringResource(R.string.hud_status_reconnecting),
                    tone = VeloxBadgeTone.WARNING,
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            LiveTelemetryStrip(telemetry = telemetry)

            HorizontalDivider(thickness = 0.6.dp, color = colors.glassBorder)

            // 2. Display Section (`画面`)
            DrawerSectionLabel(stringResource(R.string.hud_section_display))
            VeloxSegmentControl(
                items = presetItems,
                selectedId = activePresetId,
                onSelect = { id -> onSelectPreset(DisplayPreset.fromId(id)) },
                glass = true,
            )

            // Multi-Monitor Bar (real monitor names + All Displays `VX_MONITOR_ALL_COMBINED`)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = stringResource(R.string.hud_monitors_label),
                    style = VeloxTheme.typography.captionBadge,
                    color = colors.textSecondary,
                )
                if (monitors.isNotEmpty()) {
                    monitors.forEach { mon ->
                        val selected = telemetry.activeMonitor == mon.index
                        MonitorPill(
                            label = mon.name.ifBlank { "${mon.index + 1}" },
                            selected = selected,
                            onClick = { onSelectMonitor(mon.index) },
                        )
                    }
                } else {
                    val count = telemetry.monitorCount.coerceIn(1, 6)
                    for (idx in 0 until count) {
                        MonitorPill(
                            label = "${idx + 1}",
                            selected = telemetry.activeMonitor == idx,
                            onClick = { onSelectMonitor(idx) },
                        )
                    }
                }
                if (monitors.size > 1 || telemetry.monitorCount > 1) {
                    MonitorPill(
                        label = stringResource(R.string.hud_display_all_monitors),
                        selected = telemetry.activeMonitor == RemoteMonitorInfo.ALL_COMBINED_INDEX,
                        onClick = { onSelectMonitor(RemoteMonitorInfo.ALL_COMBINED_INDEX) },
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                HudTogglePill(
                    label = stringResource(R.string.hud_toggle_444),
                    active = telemetry.yuv444On,
                    onClick = onToggleYuv444,
                    modifier = Modifier.weight(1f),
                )
                HudTogglePill(
                    label = stringResource(R.string.hud_toggle_hdr),
                    active = telemetry.hdrOn,
                    onClick = onToggleHdr,
                    modifier = Modifier.weight(1f),
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                HudTogglePill(
                    label = stringResource(R.string.hud_display_virtual_extend),
                    icon = Icons.Rounded.DesktopWindows,
                    active = telemetry.virtualDisplayOn,
                    onClick = onToggleVirtualDisplay,
                    modifier = Modifier.weight(1f),
                )
                HudTogglePill(
                    label = stringResource(R.string.hud_display_privacy_lock),
                    icon = Icons.Rounded.VisibilityOff,
                    active = telemetry.privacyBlankOn,
                    dangerWhenActive = true,
                    onClick = onTogglePrivacyBlank,
                    modifier = Modifier.weight(1f),
                )
            }

            HorizontalDivider(thickness = 0.6.dp, color = colors.glassBorder)

            // 3. Input Section (`操控`)
            DrawerSectionLabel(stringResource(R.string.hud_section_input))
            VeloxSegmentControl(
                items = touchModeItems,
                selectedId = touchMode.name,
                onSelect = { id ->
                    val next = TouchInputMode.entries.firstOrNull { it.name == id }
                        ?: TouchInputMode.TRACKPAD
                    onSelectTouchMode(next)
                },
                glass = true,
            )

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                HudActionPill(
                    label = stringResource(R.string.hud_input_soft_keyboard),
                    icon = Icons.Rounded.Keyboard,
                    onClick = onToggleSoftKeyboard,
                )
                HudActionPill(
                    label = stringResource(R.string.keymap_editor_title),
                    icon = Icons.Rounded.Edit,
                    onClick = onOpenKeymapEditor,
                )
                HudTogglePill(
                    label = stringResource(R.string.hud_input_gyro_assist),
                    icon = Icons.Rounded.ScreenRotation,
                    active = gyroEnabled,
                    onClick = onToggleGyro,
                )
                HudTogglePill(
                    label = stringResource(R.string.hud_input_swap_cmd_ctrl),
                    icon = Icons.Rounded.SwapHoriz,
                    active = autoSwapCmdCtrl,
                    onClick = onToggleSwapCmdCtrl,
                )
                HudTogglePill(
                    label = stringResource(
                        if (pointerCaptured) R.string.hud_action_mouse_locked else R.string.hud_action_mouse_lock,
                    ),
                    icon = Icons.Rounded.Mouse,
                    active = pointerCaptured,
                    onClick = onTogglePointerCapture,
                )
            }

            HorizontalDivider(thickness = 0.6.dp, color = colors.glassBorder)

            // 4. Tools Section (`工具`)
            DrawerSectionLabel(stringResource(R.string.hud_section_tools))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                HudActionPill(
                    label = stringResource(R.string.hud_tools_screenshot),
                    icon = Icons.Rounded.CameraAlt,
                    onClick = onTakeScreenshot,
                )
                HudTogglePill(
                    label = stringResource(
                        if (isRecording) R.string.hud_tools_record_stop else R.string.hud_tools_record_start,
                    ),
                    icon = Icons.Rounded.FiberManualRecord,
                    active = isRecording,
                    dangerWhenActive = true,
                    onClick = onToggleRecording,
                )

                val (voiceLabelRes, voiceIcon, voiceActive) = when (voiceMode) {
                    VoiceAudioMode.VOICE_TALK -> Triple(R.string.hud_tools_voice_talk, Icons.Rounded.Mic, true)
                    VoiceAudioMode.LISTEN_ONLY -> Triple(R.string.hud_tools_voice_listen, Icons.Rounded.VolumeUp, false)
                    VoiceAudioMode.MUTED -> Triple(R.string.hud_tools_voice_mute, Icons.Rounded.VolumeOff, false)
                }
                HudTogglePill(
                    label = stringResource(voiceLabelRes),
                    icon = voiceIcon,
                    active = voiceActive,
                    onClick = {
                        val next = when (voiceMode) {
                            VoiceAudioMode.LISTEN_ONLY -> VoiceAudioMode.VOICE_TALK
                            VoiceAudioMode.VOICE_TALK -> VoiceAudioMode.MUTED
                            VoiceAudioMode.MUTED -> VoiceAudioMode.LISTEN_ONLY
                        }
                        onSelectVoiceMode(next)
                    },
                )

                HudTogglePill(
                    label = stringResource(
                        if (telemetry.hostAudioMuted) R.string.hud_host_audio_muted else R.string.hud_host_audio_on,
                    ),
                    icon = if (telemetry.hostAudioMuted) Icons.Rounded.VolumeOff else Icons.Rounded.VolumeUp,
                    active = !telemetry.hostAudioMuted,
                    onClick = onToggleHostAudioMute,
                )

                // Remote Power Popover Menu (destructive Reboot/Shutdown require confirm dialog)
                Box {
                    HudActionPill(
                        label = stringResource(R.string.hud_power_menu),
                        icon = Icons.Rounded.PowerSettingsNew,
                        onClick = { powerMenuExpanded = true },
                    )
                    DropdownMenu(
                        expanded = powerMenuExpanded,
                        onDismissRequest = { powerMenuExpanded = false },
                        containerColor = colors.cardBg,
                    ) {
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.hud_power_lock), color = colors.textPrimary) },
                            onClick = {
                                powerMenuExpanded = false
                                onSendPowerAction(RemotePowerAction.LOCK)
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.hud_power_sleep), color = colors.textPrimary) },
                            onClick = {
                                powerMenuExpanded = false
                                onSendPowerAction(RemotePowerAction.SLEEP)
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.hud_power_reboot), color = colors.warning) },
                            onClick = {
                                powerMenuExpanded = false
                                pendingConfirmPower = RemotePowerAction.REBOOT
                            },
                        )
                        DropdownMenuItem(
                            text = { Text(stringResource(R.string.hud_power_shutdown), color = colors.danger) },
                            onClick = {
                                powerMenuExpanded = false
                                pendingConfirmPower = RemotePowerAction.SHUTDOWN
                            },
                        )
                    }
                }
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                HudActionPill(
                    label = stringResource(R.string.hud_action_clipboard),
                    icon = Icons.Rounded.ContentPaste,
                    onClick = onSyncClipboard,
                )
                HudActionPill(
                    label = stringResource(R.string.hud_action_send_file),
                    icon = Icons.Rounded.FolderOpen,
                    onClick = onPickSendFile,
                )
                HudActionPill(
                    label = stringResource(R.string.hud_action_keyframe),
                    icon = Icons.Rounded.Refresh,
                    onClick = onRequestKeyframe,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                ComboHotkey.DEFAULT_HOTKEYS.forEach { hotkey ->
                    Surface(
                        onClick = { onSendComboHotkey(hotkey) },
                        color = colors.glassChip,
                        shape = RoundedCornerShape(VeloxRadius.sm),
                        border = BorderStroke(0.7.dp, colors.glassChipBorder),
                    ) {
                        Text(
                            text = hotkey.label,
                            style = VeloxTheme.typography.captionBadge,
                            color = colors.textPrimary,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 6.dp),
                        )
                    }
                }
            }

            // Disconnect CTA
            Button(
                onClick = onDisconnect,
                shape = RoundedCornerShape(VeloxRadius.pill),
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.dangerSoft,
                    contentColor = colors.danger,
                ),
                border = BorderStroke(0.8.dp, colors.danger.copy(alpha = 0.40f)),
                contentPadding = PaddingValues(vertical = 10.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Icon(
                    imageVector = Icons.Rounded.CallEnd,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp),
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text(
                    text = stringResource(R.string.hud_action_disconnect),
                    style = VeloxTheme.typography.bodyPrimary,
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }

    // 2-Button Confirmation Dialog for Destructive Reboot / Shut Down (§7.3 B)
    val confirmAction = pendingConfirmPower
    if (confirmAction != null) {
        AlertDialog(
            onDismissRequest = { pendingConfirmPower = null },
            containerColor = colors.cardBg,
            titleContentColor = colors.textPrimary,
            textContentColor = colors.textSecondary,
            title = {
                Text(
                    text = stringResource(R.string.hud_power_confirm_title),
                    style = VeloxTheme.typography.titleSection,
                )
            },
            text = {
                Text(
                    text = stringResource(
                        if (confirmAction == RemotePowerAction.REBOOT) {
                            R.string.hud_power_confirm_reboot
                        } else {
                            R.string.hud_power_confirm_shutdown
                        },
                    ),
                    style = VeloxTheme.typography.bodyPrimary,
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        pendingConfirmPower = null
                        onSendPowerAction(confirmAction)
                    },
                    shape = RoundedCornerShape(VeloxRadius.pill),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.dangerSoft,
                        contentColor = colors.danger,
                    ),
                ) {
                    Text(
                        text = stringResource(
                            if (confirmAction == RemotePowerAction.REBOOT) {
                                R.string.hud_power_reboot
                            } else {
                                R.string.hud_power_shutdown
                            },
                        ),
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingConfirmPower = null }) {
                    Text(stringResource(R.string.common_cancel), color = colors.textSecondary)
                }
            },
        )
    }
}

@Composable
private fun MonitorPill(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val colors = VeloxTheme.colors
    Surface(
        onClick = onClick,
        color = if (selected) colors.accent else colors.glassChip,
        shape = RoundedCornerShape(VeloxRadius.pill),
        border = BorderStroke(0.7.dp, if (selected) colors.accent else colors.glassChipBorder),
        modifier = Modifier.height(28.dp),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.padding(horizontal = 10.dp),
        ) {
            Text(
                text = label,
                style = VeloxTheme.typography.captionBadge,
                color = if (selected) colors.accentText else colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun LiveTelemetryStrip(telemetry: StreamTelemetry) {
    val colors = VeloxTheme.colors
    Surface(
        color = colors.glassChip,
        shape = RoundedCornerShape(VeloxRadius.input),
        border = BorderStroke(0.6.dp, colors.glassChipBorder),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 9.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_fps),
                    value = "${telemetry.currentFps.roundToInt()}",
                    valueColor = metricHealthColor(telemetry.fpsHealth),
                )
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_enc),
                    value = String.format(Locale.US, "%.1fms", telemetry.encodeLatencyMs),
                    valueColor = colors.textPrimary,
                )
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_dec),
                    value = String.format(Locale.US, "%.1fms", telemetry.decodeLatencyMs),
                    valueColor = colors.textPrimary,
                )
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_rtt),
                    value = String.format(Locale.US, "%.1fms", telemetry.networkRttMs),
                    valueColor = metricHealthColor(telemetry.rttHealth),
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_bitrate),
                    value = String.format(Locale.US, "%.1f Mbps", telemetry.bitrateMbps),
                    valueColor = colors.textPrimary,
                )
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_loss),
                    value = String.format(Locale.US, "%.1f%%", telemetry.packetLossPct),
                    valueColor = metricHealthColor(telemetry.lossHealth),
                )
                TelemetryDatum(
                    label = stringResource(R.string.hud_metric_fec),
                    value = "${telemetry.fecRecoveredFrames}",
                    valueColor = if (telemetry.fecRecoveredFrames > 0) colors.blueAccent else colors.textSecondary,
                )
            }
        }
    }
}

@Composable
private fun TelemetryDatum(
    label: String,
    value: String,
    valueColor: Color,
) {
    val colors = VeloxTheme.colors
    Column {
        Text(
            text = label,
            style = VeloxTheme.typography.captionBadge,
            color = colors.textTertiary,
        )
        AnimatedContent(
            targetState = value,
            transitionSpec = {
                fadeIn(animationSpec = VeloxMotion.telemetryTick()) togetherWith
                    fadeOut(animationSpec = VeloxMotion.telemetryTick())
            },
            label = "telemetry_$label",
        ) { text ->
            Text(
                text = text,
                style = VeloxTheme.typography.monoTelemetry,
                color = valueColor,
            )
        }
    }
}

@Composable
fun PinnedMiniTelemetryBadge(
    telemetry: StreamTelemetry,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    VeloxGlassPill(
        shape = RoundedCornerShape(VeloxRadius.pill),
        modifier = modifier,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = "${telemetry.currentFps.roundToInt()} FPS",
                style = VeloxTheme.typography.monoTelemetry,
                color = metricHealthColor(telemetry.fpsHealth),
            )
            Text("·", style = VeloxTheme.typography.monoTelemetry, color = colors.textTertiary)
            Text(
                text = String.format(Locale.US, "%.1fms", telemetry.networkRttMs),
                style = VeloxTheme.typography.monoTelemetry,
                color = metricHealthColor(telemetry.rttHealth),
            )
            Text("·", style = VeloxTheme.typography.monoTelemetry, color = colors.textTertiary)
            Text(
                text = String.format(Locale.US, "%.1f Mbps", telemetry.bitrateMbps),
                style = VeloxTheme.typography.monoTelemetry,
                color = colors.textPrimary,
            )
        }
    }
}

@Composable
private fun DrawerSectionLabel(text: String) {
    Text(
        text = text,
        style = VeloxTheme.typography.captionBadge,
        color = VeloxTheme.colors.textSecondary,
    )
}

@Composable
private fun HudTogglePill(
    label: String,
    active: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    dangerWhenActive: Boolean = false,
) {
    val colors = VeloxTheme.colors
    val activeBg = if (dangerWhenActive) colors.dangerSoft else colors.blueTint
    val activeFg = if (dangerWhenActive) colors.danger else colors.blueAccent
    val activeBorder = if (dangerWhenActive) {
        colors.danger.copy(alpha = 0.55f)
    } else {
        colors.blueAccent.copy(alpha = 0.55f)
    }

    Surface(
        onClick = onClick,
        color = if (active) activeBg else colors.glassChip,
        shape = RoundedCornerShape(VeloxRadius.sm),
        border = BorderStroke(0.7.dp, if (active) activeBorder else colors.glassChipBorder),
        modifier = modifier.height(34.dp),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.Center,
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = if (active) activeFg else colors.textSecondary,
                    modifier = Modifier.size(14.dp),
                )
                Spacer(modifier = Modifier.width(5.dp))
            }
            Text(
                text = label,
                style = VeloxTheme.typography.captionBadge,
                color = if (active) activeFg else colors.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun HudActionPill(
    label: String,
    icon: ImageVector,
    onClick: () -> Unit,
) {
    val colors = VeloxTheme.colors
    Surface(
        onClick = onClick,
        color = colors.glassChip,
        shape = RoundedCornerShape(VeloxRadius.sm),
        border = BorderStroke(0.7.dp, colors.glassChipBorder),
        modifier = Modifier.height(34.dp),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = colors.textPrimary,
                modifier = Modifier.size(14.dp),
            )
            Text(
                text = label,
                style = VeloxTheme.typography.captionBadge,
                color = colors.textPrimary,
            )
        }
    }
}

@Composable
private fun metricHealthColor(health: MetricHealth): Color = when (health) {
    MetricHealth.GOOD -> VeloxTheme.colors.success
    MetricHealth.WARN -> VeloxTheme.colors.warning
    MetricHealth.DANGER -> VeloxTheme.colors.danger
}
