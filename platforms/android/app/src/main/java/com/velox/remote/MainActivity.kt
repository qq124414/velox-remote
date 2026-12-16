package com.velox.remote

import android.Manifest
import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.windowsizeclass.ExperimentalMaterial3WindowSizeClassApi
import androidx.compose.material3.windowsizeclass.calculateWindowSizeClass
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.velox.remote.data.VeloxNativeBridge
import com.velox.remote.domain.model.AppThemeMode
import com.velox.remote.domain.model.ComboHotkey
import com.velox.remote.ui.navigation.VeloxNavShell
import com.velox.remote.ui.stream.VxGamepadMasks
import com.velox.remote.ui.theme.VeloxRemoteTheme
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Single-Activity Jetpack Compose entrypoint adhering strictly to Google MAD & Gate F4:
 * - Edge-to-edge rendering (`enableEdgeToEdge()`)
 * - Adaptive `WindowSizeClass` (Compact / Medium / Expanded)
 * - `WifiManager.MulticastLock` managed while Lobby is active for `mdns-sd` LAN discovery
 * - Seamless Picture-in-Picture (`PictureInPictureParams.Builder().setSeamlessResizeEnabled(true)`)
 *   auto-entered on user leave while streaming and hiding HUD overlays cleanly
 * - Hardware keyboard & physical `InputDevice` gamepad routing directly to `vx_core.h`
 */
class MainActivity : ComponentActivity() {

    private lateinit var appContainer: AppContainer

    private var multicastLock: WifiManager.MulticastLock? = null
    private var isActivityResumed: Boolean = false
    private var isLobbyActive: Boolean = true
    private var isStreamingActive: Boolean = false

    private val isInPipModeFlow = MutableStateFlow(false)

    // Physical controller state tracking for hardware gamepads (SOURCE_GAMEPAD / SOURCE_JOYSTICK)
    private var hwPadButtons: Int = 0
    private var hwLx: Float = 0f
    private var hwLy: Float = 0f
    private var hwRx: Float = 0f
    private var hwRy: Float = 0f
    private var hwLt: Float = 0f
    private var hwRt: Float = 0f

    private var pendingMicGrantCallback: (() -> Unit)? = null

    private val micPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        appContainer.repository.refreshDiagnostics()
        if (granted) {
            pendingMicGrantCallback?.invoke()
        }
        pendingMicGrantCallback = null
    }

    private val notificationPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { /* Notification permission is optional for FGS functionality */ }

    @OptIn(ExperimentalMaterial3WindowSizeClassApi::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        appContainer = (application as VeloxApplication).appContainer

        requestNotificationPermissionIfNeeded()

        setContent {
            val prefs by appContainer.repository.preferences.collectAsStateWithLifecycle()
            val telemetry by appContainer.repository.telemetry.collectAsStateWithLifecycle()
            val inPipMode by isInPipModeFlow.collectAsStateWithLifecycle()
            val windowSizeClass = calculateWindowSizeClass(this)

            val systemDark = isSystemInDarkTheme()
            val resolvedDark = when (prefs.themeMode) {
                AppThemeMode.DARK -> true
                AppThemeMode.LIGHT -> false
                AppThemeMode.SYSTEM -> systemDark
            }

            LaunchedEffect(resolvedDark) {
                enableEdgeToEdge(
                    statusBarStyle = if (resolvedDark) {
                        SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(
                            android.graphics.Color.TRANSPARENT,
                            android.graphics.Color.TRANSPARENT,
                        )
                    },
                    navigationBarStyle = if (resolvedDark) {
                        SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(
                            android.graphics.Color.TRANSPARENT,
                            android.graphics.Color.TRANSPARENT,
                        )
                    },
                )
            }

            // Keep Android 12+ auto-PiP params synchronized with stream aspect ratio
            LaunchedEffect(
                telemetry.connectionState,
                telemetry.remoteWidth,
                telemetry.remoteHeight,
            ) {
                val active = telemetry.connectionState.isActiveOrConnecting
                updatePipParams(
                    remoteWidth = telemetry.remoteWidth,
                    remoteHeight = telemetry.remoteHeight,
                    autoEnter = active,
                )
            }

            VeloxRemoteTheme(themeMode = prefs.themeMode) {
                VeloxNavShell(
                    appContainer = appContainer,
                    windowSizeClass = windowSizeClass,
                    isInPictureInPictureMode = inPipMode,
                    onStreamingActiveChanged = { streaming ->
                        isStreamingActive = streaming
                        updateImmersiveMode(streaming)
                        syncMulticastLock()
                    },
                    onLobbyActiveChanged = { lobbyActive ->
                        isLobbyActive = lobbyActive
                        syncMulticastLock()
                    },
                    onEnterPip = { enterPipNow() },
                    onRequestMicPermission = { onGranted ->
                        requestMicPermission(onGranted)
                    },
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        isActivityResumed = true
        syncMulticastLock()
        updateImmersiveMode(isStreamingActive)
    }

    override fun onPause() {
        isActivityResumed = false
        releaseMulticastLock()
        super.onPause()
    }

    override fun onDestroy() {
        releaseMulticastLock()
        super.onDestroy()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (isStreamingActive && !isInPictureInPictureMode) {
            enterPipNow()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        isInPipModeFlow.value = isInPictureInPictureMode
        if (!isInPictureInPictureMode && isStreamingActive) {
            updateImmersiveMode(true)
        }
    }

    // -------------------------------------------------------------------------
    // Hardware Keyboard & Physical Gamepad Forwarding (Active Stream)
    // -------------------------------------------------------------------------

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (isStreamingActive && !isInPictureInPictureMode) {
            if (isGamepadSource(event.source) && handleGamepadKeyEvent(event)) {
                return true
            }
            if (event.device != null &&
                event.device.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC &&
                !isSystemNavigationKey(event.keyCode)
            ) {
                val modifiers = mapKeyModifiers(event.metaState)
                when (event.action) {
                    KeyEvent.ACTION_DOWN -> {
                        appContainer.repository.sendKeyboardEx(
                            keyCode = event.keyCode,
                            modifiers = modifiers,
                            pressed = true,
                            keyDomain = VeloxNativeBridge.KEY_DOMAIN_ANDROID,
                        )
                        return true
                    }
                    KeyEvent.ACTION_UP -> {
                        appContainer.repository.sendKeyboardEx(
                            keyCode = event.keyCode,
                            modifiers = modifiers,
                            pressed = false,
                            keyDomain = VeloxNativeBridge.KEY_DOMAIN_ANDROID,
                        )
                        return true
                    }
                }
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (isStreamingActive && !isInPictureInPictureMode && isGamepadSource(event.source)) {
            if (event.action == MotionEvent.ACTION_MOVE) {
                hwLx = event.getAxisValue(MotionEvent.AXIS_X)
                hwLy = event.getAxisValue(MotionEvent.AXIS_Y)
                hwRx = event.getAxisValue(MotionEvent.AXIS_Z).takeIf { it != 0f }
                    ?: event.getAxisValue(MotionEvent.AXIS_RX)
                hwRy = event.getAxisValue(MotionEvent.AXIS_RZ).takeIf { it != 0f }
                    ?: event.getAxisValue(MotionEvent.AXIS_RY)
                hwLt = maxOf(
                    event.getAxisValue(MotionEvent.AXIS_LTRIGGER),
                    event.getAxisValue(MotionEvent.AXIS_BRAKE),
                ).coerceIn(0f, 1f)
                hwRt = maxOf(
                    event.getAxisValue(MotionEvent.AXIS_RTRIGGER),
                    event.getAxisValue(MotionEvent.AXIS_GAS),
                ).coerceIn(0f, 1f)

                val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
                val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
                var nextButtons = hwPadButtons and (
                    VxGamepadMasks.DPAD_LEFT or
                        VxGamepadMasks.DPAD_RIGHT or
                        VxGamepadMasks.DPAD_UP or
                        VxGamepadMasks.DPAD_DOWN
                    ).inv()
                if (hatX < -0.5f) nextButtons = nextButtons or VxGamepadMasks.DPAD_LEFT
                if (hatX > 0.5f) nextButtons = nextButtons or VxGamepadMasks.DPAD_RIGHT
                if (hatY < -0.5f) nextButtons = nextButtons or VxGamepadMasks.DPAD_UP
                if (hatY > 0.5f) nextButtons = nextButtons or VxGamepadMasks.DPAD_DOWN
                hwPadButtons = nextButtons

                appContainer.repository.sendGamepad(
                    padId = 0,
                    buttons = hwPadButtons,
                    lx = hwLx,
                    ly = hwLy,
                    rx = hwRx,
                    ry = hwRy,
                    lt = hwLt,
                    rt = hwRt,
                )
                return true
            }
        }
        return super.dispatchGenericMotionEvent(event)
    }

    private fun handleGamepadKeyEvent(event: KeyEvent): Boolean {
        val mask = when (event.keyCode) {
            KeyEvent.KEYCODE_BUTTON_A -> VxGamepadMasks.A
            KeyEvent.KEYCODE_BUTTON_B -> VxGamepadMasks.B
            KeyEvent.KEYCODE_BUTTON_X -> VxGamepadMasks.X
            KeyEvent.KEYCODE_BUTTON_Y -> VxGamepadMasks.Y
            KeyEvent.KEYCODE_BUTTON_L1 -> VxGamepadMasks.LEFT_SHOULDER
            KeyEvent.KEYCODE_BUTTON_R1 -> VxGamepadMasks.RIGHT_SHOULDER
            KeyEvent.KEYCODE_BUTTON_THUMBL -> VxGamepadMasks.LEFT_THUMB
            KeyEvent.KEYCODE_BUTTON_THUMBR -> VxGamepadMasks.RIGHT_THUMB
            KeyEvent.KEYCODE_BUTTON_START -> VxGamepadMasks.START
            KeyEvent.KEYCODE_BUTTON_SELECT -> VxGamepadMasks.BACK
            KeyEvent.KEYCODE_BUTTON_MODE -> VxGamepadMasks.GUIDE
            KeyEvent.KEYCODE_DPAD_UP -> VxGamepadMasks.DPAD_UP
            KeyEvent.KEYCODE_DPAD_DOWN -> VxGamepadMasks.DPAD_DOWN
            KeyEvent.KEYCODE_DPAD_LEFT -> VxGamepadMasks.DPAD_LEFT
            KeyEvent.KEYCODE_DPAD_RIGHT -> VxGamepadMasks.DPAD_RIGHT
            else -> 0
        }
        if (mask == 0) return false
        val pressed = event.action == KeyEvent.ACTION_DOWN
        if (event.action != KeyEvent.ACTION_DOWN && event.action != KeyEvent.ACTION_UP) return false
        hwPadButtons = if (pressed) hwPadButtons or mask else hwPadButtons and mask.inv()
        appContainer.repository.sendGamepad(
            padId = 0,
            buttons = hwPadButtons,
            lx = hwLx,
            ly = hwLy,
            rx = hwRx,
            ry = hwRy,
            lt = hwLt,
            rt = hwRt,
        )
        return true
    }

    // -------------------------------------------------------------------------
    // Picture-in-Picture, MulticastLock & System Bars
    // -------------------------------------------------------------------------

    private fun enterPipNow() {
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return
        val telemetry = appContainer.repository.telemetry.value
        val params = buildPipParams(
            remoteWidth = telemetry.remoteWidth,
            remoteHeight = telemetry.remoteHeight,
            autoEnter = true,
        )
        runCatching { enterPictureInPictureMode(params) }
    }

    private fun updatePipParams(remoteWidth: Int, remoteHeight: Int, autoEnter: Boolean) {
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            runCatching {
                setPictureInPictureParams(buildPipParams(remoteWidth, remoteHeight, autoEnter))
            }
        }
    }

    private fun buildPipParams(
        remoteWidth: Int,
        remoteHeight: Int,
        autoEnter: Boolean,
    ): PictureInPictureParams {
        val w = remoteWidth.takeIf { it > 0 } ?: 16
        val h = remoteHeight.takeIf { it > 0 } ?: 9
        // Android PiP enforces aspect ratios between 1:2.39 and 2.39:1
        val ratio = (w.toFloat() / h.toFloat()).coerceIn(0.45f, 2.35f)
        val clampedRational = Rational((ratio * 1000f).toInt(), 1000)

        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(clampedRational)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setSeamlessResizeEnabled(true)
            builder.setAutoEnterEnabled(autoEnter)
        }
        return builder.build()
    }

    private fun syncMulticastLock() {
        val mdnsEnabled = appContainer.repository.preferences.value.enableMdnsDiscovery
        val shouldHold = isActivityResumed && isLobbyActive && !isStreamingActive && mdnsEnabled
        if (shouldHold) {
            acquireMulticastLock()
        } else {
            releaseMulticastLock()
        }
    }

    private fun acquireMulticastLock() {
        runCatching {
            val lock = multicastLock ?: run {
                val wifiManager = applicationContext.getSystemService(WifiManager::class.java)
                wifiManager?.createMulticastLock("velox_mdns_lock")?.apply {
                    setReferenceCounted(false)
                }.also { multicastLock = it }
            }
            if (lock != null && !lock.isHeld) {
                lock.acquire()
            }
            appContainer.repository.updateMulticastLockState(lock?.isHeld == true)
        }
    }

    private fun releaseMulticastLock() {
        runCatching {
            val lock = multicastLock
            if (lock != null && lock.isHeld) {
                lock.release()
            }
            appContainer.repository.updateMulticastLockState(false)
        }
    }

    private fun updateImmersiveMode(immersive: Boolean) {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        if (immersive) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    private fun requestMicPermission(onGranted: () -> Unit) {
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            onGranted()
        } else {
            pendingMicGrantCallback = onGranted
            micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
    }

    companion object {
        private fun isGamepadSource(source: Int): Boolean =
            (source and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
                (source and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK

        private fun isSystemNavigationKey(keyCode: Int): Boolean =
            keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
                keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
                keyCode == KeyEvent.KEYCODE_VOLUME_MUTE ||
                keyCode == KeyEvent.KEYCODE_POWER ||
                keyCode == KeyEvent.KEYCODE_BACK

        private fun mapKeyModifiers(metaState: Int): Int {
            var mods = 0
            if ((metaState and KeyEvent.META_SHIFT_ON) != 0) mods = mods or ComboHotkey.MOD_SHIFT
            if ((metaState and KeyEvent.META_CTRL_ON) != 0) mods = mods or ComboHotkey.MOD_CTRL
            if ((metaState and KeyEvent.META_ALT_ON) != 0) mods = mods or ComboHotkey.MOD_ALT
            if ((metaState and KeyEvent.META_META_ON) != 0) mods = mods or ComboHotkey.MOD_META
            return mods
        }
    }
}
