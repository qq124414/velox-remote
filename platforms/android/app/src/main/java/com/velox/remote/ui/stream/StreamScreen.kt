package com.velox.remote.ui.stream

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.view.Choreographer
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.inputmethod.InputMethodManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.velox.remote.R
import com.velox.remote.domain.model.GyroAimMode
import com.velox.remote.domain.model.TouchInputMode
import com.velox.remote.domain.model.VoiceAudioMode
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxGlassPill
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme
import kotlin.math.cos
import kotlin.math.sin

/**
 * Zero-copy `SurfaceView` streaming canvas (NEVER `TextureView` — Gate F3):
 * - Binds `SurfaceHolder.Callback` directly to `nativeSetSurface` / synchronous `nativeClearSurface`.
 * - Feeds raw multi-touch `MotionEvent` pointers directly to Rust `vx_client_feed_touch` with
 *   ZERO duplicated touch-inertia math in Kotlin.
 * - Routes `TOOL_TYPE_STYLUS` / `TOOL_TYPE_ERASER` (pressure, tilt, orientation, barrel button)
 *   straight to Rust `vx_client_send_pen`.
 * - Supports hardware mouse `requestPointerCapture()` (`onCapturedPointerEvent`) and hover mouse
 *   events (`onGenericMotionEvent`).
 */
class VeloxStreamSurfaceView(
    context: Context,
) : SurfaceView(context), SurfaceHolder.Callback {

    private val pressedKeys = linkedMapOf<Int, Int>()
    private var lastAbsoluteX = 0f
    private var lastAbsoluteY = 0f
    private var lastMouseButtonMask = 0

    var onSurfaceReady: ((android.view.Surface, Float) -> Unit)? = null
    var onSurfaceTeardownSync: (() -> Unit)? = null
    var onRawTouch: ((pointerId: Int, phase: Int, x: Float, y: Float, viewW: Float, viewH: Float, tsMs: Long) -> Unit)? = null
    var onPointerEvent: ((x: Float, y: Float, buttonMask: Int, wheelX: Float, wheelY: Float, isRelative: Boolean) -> Unit)? = null
    var onKeyboardEvent: ((keyCode: Int, modifiers: Int, pressed: Boolean) -> Unit)? = null
    var onPenEvent: ((
        normX: Float,
        normY: Float,
        pressure: Float,
        tiltX: Float,
        tiltY: Float,
        twist: Float,
        buttons: Int,
        phase: Int,
        isEraser: Boolean,
    ) -> Unit)? = null
    var onPointerCaptureChangedCallback: ((Boolean) -> Unit)? = null

    init {
        isFocusable = true
        isFocusableInTouchMode = true
        keepScreenOn = true
        holder.addCallback(this)
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        val hz = display?.refreshRate?.takeIf { it >= 30f } ?: 60f
        onSurfaceReady?.invoke(holder.surface, hz)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        val hz = display?.refreshRate?.takeIf { it >= 30f } ?: 60f
        onSurfaceReady?.invoke(holder.surface, hz)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        // Gate F3: MUST synchronously drain & detach AMediaCodec before returning to SurfaceFlinger!
        onSurfaceTeardownSync?.invoke()
    }

    override fun onPointerCaptureChange(hasCapture: Boolean) {
        super.onPointerCaptureChange(hasCapture)
        onPointerCaptureChangedCallback?.invoke(hasCapture)
        if (!hasCapture) {
            lastMouseButtonMask = 0
            onPointerEvent?.invoke(0f, 0f, 0, 0f, 0f, true)
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            requestFocus()
        }
        if (event.pointerCount > 0 && isStylusTool(event.getToolType(0))) {
            return handleStylusEvent(event, isHover = false)
        }
        if (event.isFromSource(InputDevice.SOURCE_MOUSE)) {
            return handleAbsoluteMouseEvent(event)
        }
        val callback = onRawTouch ?: return false
        val viewW = width.toFloat().coerceAtLeast(1f)
        val viewH = height.toFloat().coerceAtLeast(1f)
        val tsMs = event.eventTime

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                val idx = event.actionIndex
                callback(
                    event.getPointerId(idx),
                    VX_TOUCH_DOWN,
                    event.getX(idx),
                    event.getY(idx),
                    viewW,
                    viewH,
                    tsMs,
                )
            }

            MotionEvent.ACTION_MOVE -> {
                for (i in 0 until event.pointerCount) {
                    callback(
                        event.getPointerId(i),
                        VX_TOUCH_MOVE,
                        event.getX(i),
                        event.getY(i),
                        viewW,
                        viewH,
                        tsMs,
                    )
                }
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> {
                val idx = event.actionIndex
                callback(
                    event.getPointerId(idx),
                    VX_TOUCH_UP,
                    event.getX(idx),
                    event.getY(idx),
                    viewW,
                    viewH,
                    tsMs,
                )
            }

            MotionEvent.ACTION_CANCEL -> {
                for (i in 0 until event.pointerCount) {
                    callback(
                        event.getPointerId(i),
                        VX_TOUCH_CANCEL,
                        event.getX(i),
                        event.getY(i),
                        viewW,
                        viewH,
                        tsMs,
                    )
                }
            }
        }
        return true
    }

    override fun onCapturedPointerEvent(event: MotionEvent): Boolean {
        val callback = onPointerEvent ?: return super.onCapturedPointerEvent(event)
        val mask = mapMouseButtons(event.buttonState)
        val wheelX = event.getAxisValue(MotionEvent.AXIS_HSCROLL)
        val wheelY = event.getAxisValue(MotionEvent.AXIS_VSCROLL)
        lastMouseButtonMask = mask
        callback(event.x, event.y, mask, wheelX, wheelY, true)
        return true
    }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.pointerCount > 0 && isStylusTool(event.getToolType(0))) {
            return handleStylusEvent(event, isHover = true)
        }
        if (event.isFromSource(InputDevice.SOURCE_MOUSE)) {
            return handleAbsoluteMouseEvent(event)
        }
        return super.onGenericMotionEvent(event)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK || event.isSystem) {
            return super.onKeyDown(keyCode, event)
        }
        val callback = onKeyboardEvent ?: return super.onKeyDown(keyCode, event)
        val modifiers = mapModifiers(event.metaState)
        pressedKeys[keyCode] = modifiers
        callback(keyCode, modifiers, true)
        return true
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK || event.isSystem) {
            return super.onKeyUp(keyCode, event)
        }
        val callback = onKeyboardEvent ?: return super.onKeyUp(keyCode, event)
        pressedKeys.remove(keyCode)
        callback(keyCode, mapModifiers(event.metaState), false)
        return true
    }

    override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: android.graphics.Rect?) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        if (!gainFocus) {
            releaseHeldKeys()
            releaseHeldPointerButtons()
        }
    }

    override fun onDetachedFromWindow() {
        releaseHeldKeys()
        releaseHeldPointerButtons()
        super.onDetachedFromWindow()
    }

    private fun releaseHeldKeys() {
        val held = pressedKeys.keys.toList()
        pressedKeys.clear()
        val callback = onKeyboardEvent ?: return
        held.forEach { keyCode -> callback(keyCode, 0, false) }
    }

    private fun releaseHeldPointerButtons() {
        if (lastMouseButtonMask == 0) return
        lastMouseButtonMask = 0
        onPointerEvent?.invoke(lastAbsoluteX, lastAbsoluteY, 0, 0f, 0f, false)
    }

    private fun handleStylusEvent(event: MotionEvent, isHover: Boolean): Boolean {
        val callback = onPenEvent ?: return false
        val w = width.toFloat().coerceAtLeast(1f)
        val h = height.toFloat().coerceAtLeast(1f)
        val idx = 0
        val normX = (event.getX(idx) / w).coerceIn(0f, 1f)
        val normY = (event.getY(idx) / h).coerceIn(0f, 1f)
        val toolType = event.getToolType(idx)
        val isEraser = toolType == MotionEvent.TOOL_TYPE_ERASER

        val phase = when {
            isHover -> VX_PEN_HOVER
            event.actionMasked == MotionEvent.ACTION_DOWN -> VX_PEN_DOWN
            event.actionMasked == MotionEvent.ACTION_MOVE -> VX_PEN_MOVE
            event.actionMasked == MotionEvent.ACTION_UP ||
                event.actionMasked == MotionEvent.ACTION_CANCEL -> VX_PEN_UP
            else -> VX_PEN_MOVE
        }

        val pressure = if (phase == VX_PEN_HOVER || phase == VX_PEN_UP) {
            0f
        } else {
            event.getPressure(idx).coerceIn(0f, 1f)
        }
        val tiltRad = event.getAxisValue(MotionEvent.AXIS_TILT, idx)
        val orientRad = event.getAxisValue(MotionEvent.AXIS_ORIENTATION, idx)
        val tiltX = (sin(orientRad.toDouble()) * tiltRad.toDouble()).toFloat()
        val tiltY = (cos(orientRad.toDouble()) * tiltRad.toDouble()).toFloat()
        val twist = event.getAxisValue(MotionEvent.AXIS_GENERIC_1, idx)

        var flags = 0
        if (isEraser) flags = flags or VX_PEN_FLAG_ERASER
        if (phase == VX_PEN_DOWN || phase == VX_PEN_MOVE) flags = flags or VX_PEN_FLAG_IN_CONTACT
        if ((event.buttonState and MotionEvent.BUTTON_STYLUS_PRIMARY) != 0 ||
            (event.buttonState and MotionEvent.BUTTON_SECONDARY) != 0
        ) {
            flags = flags or VX_PEN_FLAG_BARREL
        }

        callback(normX, normY, pressure, tiltX, tiltY, twist, flags, phase, isEraser)
        return true
    }

    private fun handleAbsoluteMouseEvent(event: MotionEvent): Boolean {
        val callback = onPointerEvent ?: return false
        val w = width.toFloat().coerceAtLeast(1f)
        val h = height.toFloat().coerceAtLeast(1f)
        val normX = (event.x / w).coerceIn(0f, 1f)
        val normY = (event.y / h).coerceIn(0f, 1f)
        val mask = mapMouseButtons(event.buttonState)
        lastAbsoluteX = normX
        lastAbsoluteY = normY
        lastMouseButtonMask = mask
        val wheelX = if (event.actionMasked == MotionEvent.ACTION_SCROLL) {
            event.getAxisValue(MotionEvent.AXIS_HSCROLL)
        } else {
            0f
        }
        val wheelY = if (event.actionMasked == MotionEvent.ACTION_SCROLL) {
            event.getAxisValue(MotionEvent.AXIS_VSCROLL)
        } else {
            0f
        }
        callback(normX, normY, mask, wheelX, wheelY, false)
        return true
    }

    companion object {
        private const val VX_TOUCH_DOWN = 0
        private const val VX_TOUCH_MOVE = 1
        private const val VX_TOUCH_UP = 2
        private const val VX_TOUCH_CANCEL = 3

        private const val VX_PEN_HOVER = 0
        private const val VX_PEN_DOWN = 1
        private const val VX_PEN_MOVE = 2
        private const val VX_PEN_UP = 3
        private const val VX_PEN_FLAG_ERASER = 1 shl 0
        private const val VX_PEN_FLAG_IN_CONTACT = 1 shl 1
        private const val VX_PEN_FLAG_BARREL = 1 shl 2

        private const val VX_MOUSE_BTN_LEFT = 1 shl 0
        private const val VX_MOUSE_BTN_RIGHT = 1 shl 1
        private const val VX_MOUSE_BTN_MIDDLE = 1 shl 2
        private const val VX_MOUSE_BTN_X1 = 1 shl 3
        private const val VX_MOUSE_BTN_X2 = 1 shl 4
        private const val VX_MOD_SHIFT = 1 shl 0
        private const val VX_MOD_CTRL = 1 shl 1
        private const val VX_MOD_ALT = 1 shl 2
        private const val VX_MOD_META = 1 shl 3

        private fun isStylusTool(toolType: Int): Boolean =
            toolType == MotionEvent.TOOL_TYPE_STYLUS || toolType == MotionEvent.TOOL_TYPE_ERASER

        private fun mapModifiers(metaState: Int): Int {
            var modifiers = 0
            if ((metaState and KeyEvent.META_SHIFT_ON) != 0) modifiers = modifiers or VX_MOD_SHIFT
            if ((metaState and KeyEvent.META_CTRL_ON) != 0) modifiers = modifiers or VX_MOD_CTRL
            if ((metaState and KeyEvent.META_ALT_ON) != 0) modifiers = modifiers or VX_MOD_ALT
            if ((metaState and KeyEvent.META_META_ON) != 0) modifiers = modifiers or VX_MOD_META
            return modifiers
        }

        private fun mapMouseButtons(buttonState: Int): Int {
            var mask = 0
            if ((buttonState and MotionEvent.BUTTON_PRIMARY) != 0) mask = mask or VX_MOUSE_BTN_LEFT
            if ((buttonState and MotionEvent.BUTTON_SECONDARY) != 0) mask = mask or VX_MOUSE_BTN_RIGHT
            if ((buttonState and MotionEvent.BUTTON_TERTIARY) != 0) mask = mask or VX_MOUSE_BTN_MIDDLE
            if ((buttonState and MotionEvent.BUTTON_BACK) != 0) mask = mask or VX_MOUSE_BTN_X1
            if ((buttonState and MotionEvent.BUTTON_FORWARD) != 0) mask = mask or VX_MOUSE_BTN_X2
            return mask
        }
    }
}

/**
 * Screen 2: Full-Bleed OLED Streaming Canvas with:
 * - Zero-copy `SurfaceView` + Choreographer VSync inertia tick
 * - Full UTF-8 CJK/symbol IME commit via `vx_client_send_text` + Android keycodes via `vx_client_send_keyboard_ex`
 * - Stylus pressure/tilt (`vx_client_send_pen`), Gyroscope aiming (`Sensor.TYPE_GYROSCOPE` -> `vx_client_feed_gyro`)
 * - Auto FPS pointer capture (`telemetry.hostCursorCaptured`)
 * - Local `PixelCopy` PNG Screenshot & `MediaCodec`/`MediaMuxer` MP4 Recording
 * - Data-driven Custom Virtual Keymap Overlay & Editor + Liquid Glass Floating HUD (auto-hidden in PiP)
 */
@Composable
fun StreamScreen(
    viewModel: StreamViewModel,
    isInPictureInPictureMode: Boolean,
    onEnterPip: () -> Unit,
    onRequestMicPermission: (onGranted: () -> Unit) -> Unit,
    modifier: Modifier = Modifier,
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val telemetry by viewModel.telemetry.collectAsStateWithLifecycle()
    val remoteCursor by viewModel.cursorOverlay.collectAsStateWithLifecycle()
    val monitors by viewModel.monitors.collectAsStateWithLifecycle()
    val keymapProfiles by viewModel.keymapProfiles.collectAsStateWithLifecycle()
    val activeKeymapProfile by viewModel.activeKeymapProfile.collectAsStateWithLifecycle()
    val peerLabel by viewModel.activePeerLabel.collectAsStateWithLifecycle()
    val localAudioMuted by viewModel.localAudioMuted.collectAsStateWithLifecycle()
    val preferences by viewModel.preferences.collectAsStateWithLifecycle()

    val context = LocalContext.current
    val hostView = LocalView.current
    var surfaceViewRef by remember { mutableStateOf<VeloxStreamSurfaceView?>(null) }
    val recorder = remember(context) { StreamLocalRecorder(context.applicationContext) }

    val screenshotSavedMsg = stringResource(R.string.hud_tools_screenshot_saved)
    val screenshotFailedMsg = stringResource(R.string.hud_tools_screenshot_failed)
    val recordSavedMsg = stringResource(R.string.hud_tools_record_saved)
    val recordFailedMsg = stringResource(R.string.hud_tools_record_failed)
    val keymapSavedMsg = stringResource(R.string.keymap_editor_saved)
    val powerSentMsg = stringResource(R.string.hud_power_sent)

    val sendFileLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            viewModel.sendFileUri(uri)
        }
    }

    val nativeWidth = context.resources.displayMetrics.widthPixels.coerceAtLeast(1280)
    val nativeHeight = context.resources.displayMetrics.heightPixels.coerceAtLeast(720)
    val nativeHz = hostView.display?.refreshRate?.toInt()?.coerceIn(30, 240) ?: 120

    // Display VSync Choreographer driving Rust vx_client_tick_touch_inertia (zero Kotlin inertia math!)
    DisposableEffect(Unit) {
        val choreographer = Choreographer.getInstance()
        val frameCallback = object : Choreographer.FrameCallback {
            override fun doFrame(frameTimeNanos: Long) {
                viewModel.tickTouchInertia(frameTimeNanos / 1_000_000L)
                choreographer.postFrameCallback(this)
            }
        }
        choreographer.postFrameCallback(frameCallback)
        onDispose {
            choreographer.removeFrameCallback(frameCallback)
            if (recorder.isRecording) {
                recorder.stop { viewModel.setRecordingActive(false) }
            }
        }
    }

    // Auto FPS Mouse Pointer Capture synced with `telemetry.hostCursorCaptured` (P2-13)
    LaunchedEffect(telemetry.hostCursorCaptured, preferences.autoPointerLock, surfaceViewRef) {
        if (!preferences.autoPointerLock) return@LaunchedEffect
        val view = surfaceViewRef ?: return@LaunchedEffect
        if (telemetry.hostCursorCaptured && !view.hasPointerCapture()) {
            view.requestFocus()
            view.requestPointerCapture()
        } else if (!telemetry.hostCursorCaptured && view.hasPointerCapture()) {
            view.releasePointerCapture()
        }
    }

    // Mobile Gyroscope Aiming (`Sensor.TYPE_GYROSCOPE` -> `vx_client_feed_gyro`, P2-16)
    DisposableEffect(uiState.gyroMode, isInPictureInPictureMode) {
        val enabled = uiState.gyroMode != GyroAimMode.OFF && !isInPictureInPictureMode
        if (!enabled) {
            onDispose { }
        } else {
            val sensorManager = context.getSystemService(SensorManager::class.java)
            val gyro = sensorManager?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            var lastNs = 0L
            val listener = object : SensorEventListener {
                override fun onSensorChanged(event: SensorEvent) {
                    val nowNs = event.timestamp
                    if (lastNs != 0L) {
                        val dtSec = ((nowNs - lastNs) / 1_000_000_000f).coerceIn(0.001f, 0.1f)
                        viewModel.feedGyro(
                            pitchRate = event.values[0],
                            yawRate = event.values[1],
                            rollRate = event.values[2],
                            dtSec = dtSec,
                        )
                    }
                    lastNs = nowNs
                }

                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
            }
            if (gyro != null) {
                sensorManager.registerListener(listener, gyro, SensorManager.SENSOR_DELAY_GAME)
            }
            onDispose {
                sensorManager?.unregisterListener(listener)
            }
        }
    }

    // Back gesture exits edit mode / IME / HUD cleanly
    BackHandler(enabled = !isInPictureInPictureMode) {
        when {
            uiState.keymapEditMode -> viewModel.setKeymapEditMode(false)
            uiState.softKeyboardVisible -> viewModel.setSoftKeyboardVisible(false)
            uiState.hudExpanded -> viewModel.setHudExpanded(false)
            else -> viewModel.setHudExpanded(true)
        }
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(Color.Black),
    ) {
        // Zero-copy SurfaceView video canvas
        AndroidView(
            factory = { ctx ->
                VeloxStreamSurfaceView(ctx).also { view ->
                    view.post { view.requestFocus() }
                    view.onSurfaceReady = { surface, hz -> viewModel.attachSurface(surface, hz) }
                    view.onSurfaceTeardownSync = { viewModel.detachSurfaceSync() }
                    view.onRawTouch = { pointerId, phase, x, y, vw, vh, ts ->
                        viewModel.feedRawTouch(pointerId, phase, x, y, vw, vh, ts)
                    }
                    view.onPointerEvent = { x, y, mask, wx, wy, rel ->
                        viewModel.sendPointer(x, y, mask, wx, wy, rel)
                    }
                    view.onKeyboardEvent = { keyCode, modifiers, pressed ->
                        viewModel.sendKeyboardEx(keyCode, modifiers, pressed)
                    }
                    view.onPenEvent = { nx, ny, pressure, tx, ty, twist, buttons, phase, isEraser ->
                        viewModel.sendPen(nx, ny, pressure, tx, ty, twist, buttons, phase, isEraser)
                    }
                    view.onPointerCaptureChangedCallback = { captured ->
                        viewModel.setPointerCaptured(captured)
                    }
                    surfaceViewRef = view
                }
            },
            update = { view ->
                surfaceViewRef = view
            },
            modifier = Modifier.fillMaxSize(),
        )

        RemoteCursorOverlay(
            cursor = remoteCursor,
            remoteWidth = telemetry.remoteWidth,
            remoteHeight = telemetry.remoteHeight,
            modifier = Modifier.fillMaxSize(),
        )

        // Auto-hide all overlays when in Picture-in-Picture mode (Gate F4)
        if (!isInPictureInPictureMode) {
            if (uiState.pinMiniTelemetry && !uiState.hudExpanded && !uiState.keymapEditMode) {
                PinnedMiniTelemetryBadge(
                    telemetry = telemetry,
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .safeDrawingPadding()
                        .padding(start = 12.dp, top = 12.dp),
                )
            }

            if (uiState.touchMode == TouchInputMode.VIRTUAL_GAMEPAD || uiState.keymapEditMode) {
                VirtualGamepadOverlay(
                    profiles = keymapProfiles,
                    activeProfile = activeKeymapProfile,
                    editMode = uiState.keymapEditMode,
                    onSelectProfile = viewModel::selectKeymapProfile,
                    onToggleEditMode = viewModel::setKeymapEditMode,
                    onSaveProfile = { profile ->
                        viewModel.saveKeymapProfile(profile, keymapSavedMsg)
                    },
                    onResetOrDeleteProfile = viewModel::resetOrDeleteKeymapProfile,
                    onTriggerWidget = viewModel::triggerKeymapWidget,
                    onToggleGyroFromWidget = viewModel::toggleGyroMode,
                    onGamepadStateChanged = viewModel::sendGamepad,
                )
            }

            // Full UTF-8 CJK + Password Symbol IME Bar (`vx_client_send_text` + `sendKeyboardEx`)
            if (uiState.softKeyboardVisible) {
                UnicodeImeInputBar(
                    onCommitText = viewModel::sendText,
                    onBackspace = {
                        viewModel.sendKeyboardEx(KeyEvent.KEYCODE_DEL, 0, true)
                        viewModel.sendKeyboardEx(KeyEvent.KEYCODE_DEL, 0, false)
                    },
                    onEnter = {
                        viewModel.sendKeyboardEx(KeyEvent.KEYCODE_ENTER, 0, true)
                        viewModel.sendKeyboardEx(KeyEvent.KEYCODE_ENTER, 0, false)
                    },
                    onClose = { viewModel.setSoftKeyboardVisible(false) },
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .safeDrawingPadding()
                        .imePadding()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                )
            }

            if (!uiState.keymapEditMode) {
                val voiceMode = when {
                    localAudioMuted -> VoiceAudioMode.MUTED
                    telemetry.micPassthroughOn -> VoiceAudioMode.VOICE_TALK
                    else -> VoiceAudioMode.LISTEN_ONLY
                }
                FloatingHud(
                    peerLabel = peerLabel,
                    telemetry = telemetry,
                    monitors = monitors,
                    expanded = uiState.hudExpanded,
                    touchMode = uiState.touchMode,
                    selectedPreset = uiState.selectedPreset,
                    voiceMode = voiceMode,
                    autoSwapCmdCtrl = preferences.autoSwapCmdCtrl,
                    gyroEnabled = uiState.gyroMode != GyroAimMode.OFF,
                    isRecording = uiState.isRecording,
                    pinMiniTelemetry = uiState.pinMiniTelemetry,
                    pointerCaptured = uiState.pointerCaptured,
                    idleOpacity = preferences.hudIdleOpacity,
                    onToggleExpanded = viewModel::toggleHudExpanded,
                    onCollapse = { viewModel.setHudExpanded(false) },
                    onEnterPip = {
                        viewModel.setHudExpanded(false)
                        onEnterPip()
                    },
                    onTogglePinTelemetry = viewModel::togglePinMiniTelemetry,
                    onSelectPreset = { preset ->
                        viewModel.applyDisplayPreset(preset, nativeWidth, nativeHeight, nativeHz)
                    },
                    onToggleYuv444 = { viewModel.toggleYuv444(nativeWidth, nativeHeight, nativeHz) },
                    onToggleHdr = { viewModel.toggleHdr(nativeWidth, nativeHeight, nativeHz) },
                    onToggleVirtualDisplay = {
                        viewModel.toggleVirtualDisplay(nativeWidth, nativeHeight, nativeHz)
                    },
                    onTogglePrivacyBlank = {
                        viewModel.togglePrivacyBlank(nativeWidth, nativeHeight, nativeHz)
                    },
                    onSelectMonitor = { idx ->
                        viewModel.selectMonitor(idx, nativeWidth, nativeHeight, nativeHz)
                    },
                    onToggleHostAudioMute = viewModel::toggleHostAudioMute,
                    onSelectVoiceMode = { mode ->
                        if (mode == VoiceAudioMode.VOICE_TALK) {
                            onRequestMicPermission {
                                viewModel.applyVoiceMode(VoiceAudioMode.VOICE_TALK)
                            }
                        } else {
                            viewModel.applyVoiceMode(mode)
                        }
                    },
                    onSelectTouchMode = viewModel::setTouchMode,
                    onOpenKeymapEditor = { viewModel.setKeymapEditMode(true) },
                    onToggleGyro = viewModel::toggleGyroMode,
                    onToggleSwapCmdCtrl = viewModel::toggleSwapCmdCtrl,
                    onToggleSoftKeyboard = {
                        val next = !uiState.softKeyboardVisible
                        viewModel.setSoftKeyboardVisible(next)
                        if (next) viewModel.setHudExpanded(false)
                    },
                    onTakeScreenshot = {
                        val view = surfaceViewRef
                        if (view == null) {
                            viewModel.notifyError(screenshotFailedMsg)
                        } else {
                            viewModel.setHudExpanded(false)
                            StreamScreenshotHelper.captureSurfaceToGallery(context, view) { ok ->
                                if (ok) {
                                    viewModel.notifyInfo(screenshotSavedMsg)
                                } else {
                                    viewModel.notifyError(screenshotFailedMsg)
                                }
                            }
                        }
                    },
                    onToggleRecording = {
                        if (recorder.isRecording) {
                            recorder.stop { saved ->
                                viewModel.setRecordingActive(false)
                                if (saved) {
                                    viewModel.notifyInfo(recordSavedMsg)
                                } else {
                                    viewModel.notifyError(recordFailedMsg)
                                }
                            }
                        } else {
                            val view = surfaceViewRef
                            val started = view != null && recorder.start(view)
                            viewModel.setRecordingActive(started)
                            if (!started) {
                                viewModel.notifyError(recordFailedMsg)
                            }
                        }
                    },
                    onSendPowerAction = { action ->
                        viewModel.sendPowerAction(action, powerSentMsg)
                    },
                    onSyncClipboard = viewModel::syncClipboardToHost,
                    onPickSendFile = { sendFileLauncher.launch(arrayOf("*/*")) },
                    onRequestKeyframe = viewModel::requestKeyframe,
                    onTogglePointerCapture = {
                        val view = surfaceViewRef ?: return@FloatingHud
                        if (view.hasPointerCapture()) {
                            view.releasePointerCapture()
                        } else {
                            view.requestFocus()
                            view.requestPointerCapture()
                        }
                    },
                    onSendComboHotkey = viewModel::sendComboHotkey,
                    onDisconnect = viewModel::disconnect,
                )
            }
        }
    }
}

/**
 * Composition-aware UTF-8 IME input bar supporting full CJK input methods and arbitrary
 * password symbols (`@.!#_-/$%^&*()` etc.) forwarded directly to Rust `vx_client_send_text`.
 *
 * Uses a leading zero-width sentinel (`\u200B`) so Backspace always fires cleanly even when
 * the visible buffer is empty.
 */
@Composable
private fun UnicodeImeInputBar(
    onCommitText: (String) -> Unit,
    onBackspace: () -> Unit,
    onEnter: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    val context = LocalContext.current
    val view = LocalView.current
    val focusRequester = remember { FocusRequester() }

    val sentinel = "\u200B"
    var fieldValue by remember {
        mutableStateOf(TextFieldValue(text = sentinel, selection = TextRange(1)))
    }

    LaunchedEffect(Unit) {
        runCatching { focusRequester.requestFocus() }
        val imm = context.getSystemService(InputMethodManager::class.java)
        imm?.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
    }

    DisposableEffect(Unit) {
        onDispose {
            val imm = context.getSystemService(InputMethodManager::class.java)
            imm?.hideSoftInputFromWindow(view.windowToken, 0)
        }
    }

    VeloxGlassPill(
        shape = RoundedCornerShape(VeloxRadius.lg),
        modifier = modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(modifier = Modifier.weight(1f)) {
                if (fieldValue.text == sentinel) {
                    Text(
                        text = stringResource(R.string.hud_ime_placeholder),
                        style = VeloxTheme.typography.bodyPrimary,
                        color = colors.textTertiary,
                    )
                }
                BasicTextField(
                    value = fieldValue,
                    onValueChange = { next ->
                        // Wait until active CJK IME composition finishes before committing
                        if (next.composition != null) {
                            fieldValue = next
                            return@BasicTextField
                        }
                        val nextText = next.text
                        if (nextText.isEmpty()) {
                            // User pressed Backspace past sentinel
                            onBackspace()
                            fieldValue = TextFieldValue(sentinel, TextRange(1))
                        } else {
                            val committed = nextText.replace(sentinel, "")
                            if (committed.isNotEmpty()) {
                                if (committed.contains('\n')) {
                                    val parts = committed.split('\n')
                                    parts.forEachIndexed { idx, part ->
                                        if (part.isNotEmpty()) onCommitText(part)
                                        if (idx < parts.lastIndex) onEnter()
                                    }
                                } else {
                                    onCommitText(committed)
                                }
                            }
                            fieldValue = TextFieldValue(sentinel, TextRange(1))
                        }
                    },
                    textStyle = VeloxTheme.typography.bodyPrimary.copy(color = colors.textPrimary),
                    cursorBrush = SolidColor(colors.blueAccent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { onEnter() }),
                    modifier = Modifier
                        .fillMaxWidth()
                        .focusRequester(focusRequester),
                )
            }
            VeloxCircleIconButton(
                icon = Icons.Rounded.Close,
                contentDescription = stringResource(R.string.hud_action_collapse),
                onClick = onClose,
                size = 32.dp,
                iconSize = 15.dp,
                glass = true,
            )
        }
    }
}
