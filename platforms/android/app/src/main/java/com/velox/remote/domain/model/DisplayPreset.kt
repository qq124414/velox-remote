package com.velox.remote.domain.model

import kotlin.math.ln

/**
 * Pure Kotlin display presets, touch/input modes, user preferences, runtime diagnostics,
 * combo hotkey definitions, and session events.
 *
 * Strictly zero `android.*` imports (Gate F1).
 */
enum class DisplayPreset(
    val id: String,
    val label: String,
    val width: Int,
    val height: Int,
    val refreshHz: Int,
) {
    NATIVE("native", "Native", 0, 0, 0),
    UHD_120("4k120", "4K@120", 3840, 2160, 120),
    QHD_170("2k170", "2K@170", 2560, 1440, 170),
    FHD_60("1080p60", "1080P@60", 1920, 1080, 60);

    companion object {
        fun fromId(id: String?): DisplayPreset =
            entries.firstOrNull { it.id == id } ?: NATIVE
    }
}

enum class TouchInputMode(val nativeTouchMode: Int, val label: String) {
    TRACKPAD(0, "Trackpad"),
    DIRECT(1, "Direct"),
    VIRTUAL_GAMEPAD(0, "Gamepad"),
}

enum class AppThemeMode(val wireValue: String, val label: String) {
    SYSTEM("system", "System"),
    LIGHT("light", "Light"),
    DARK("dark", "Dark");

    companion object {
        fun fromWire(value: String?): AppThemeMode =
            entries.firstOrNull { it.wireValue == value } ?: SYSTEM
    }
}

enum class PreferredCodec(val wireValue: String, val label: String) {
    AUTO("auto", "Auto (AV1 > HEVC)"),
    HEVC("hevc", "HEVC"),
    AV1("av1", "AV1"),
    H264("h264", "H.264");

    companion object {
        fun fromWire(value: String?): PreferredCodec =
            entries.firstOrNull { it.wireValue == value } ?: AUTO
    }
}

data class DisplayConfiguration(
    val monitorIndex: Int = 0,
    val preset: DisplayPreset = DisplayPreset.NATIVE,
    val nativeWidth: Int = 1920,
    val nativeHeight: Int = 1080,
    val nativeHz: Int = 120,
    val virtualDisplay: Boolean = false,
    val privacyBlank: Boolean = false,
    val yuv444: Boolean = false,
    val hdr: Boolean = false,
) {
    val resolvedWidth: Int
        get() = (if (preset == DisplayPreset.NATIVE) nativeWidth else preset.width).coerceAtLeast(640)

    val resolvedHeight: Int
        get() = (if (preset == DisplayPreset.NATIVE) nativeHeight else preset.height).coerceAtLeast(360)

    val resolvedHz: Int
        get() = (if (preset == DisplayPreset.NATIVE) nativeHz else preset.refreshHz).coerceIn(30, 240)
}

/**
 * Mobile touch physics settings forwarded directly to Rust `vx_client_set_touch_config`.
 * Kotlin stores preferences and converts the UI per-frame retention factor (`0.85..0.98`)
 * to Rust's exponential decay rate lambda (`0.5..20.0` 1/s); zero inertia math runs in Kotlin.
 */
data class TouchPhysicsConfig(
    val sensitivity: Float = 1.0f,
    val scrollSpeed: Float = 1.0f,
    val inertiaDecay: Float = 0.93f,
    val naturalScroll: Boolean = true,
    val tapToClick: Boolean = true,
) {
    fun toRustDecayRate(): Float {
        val clamped = inertiaDecay.coerceIn(0.85f, 0.98f).toDouble()
        return (-60.0 * ln(clamped)).toFloat().coerceIn(0.5f, 20.0f)
    }
}

data class UserPreferences(
    val deviceName: String = "",
    val autoHidePin: Boolean = false,
    val themeMode: AppThemeMode = AppThemeMode.SYSTEM,
    val pinMiniTelemetryByDefault: Boolean = false,
    val hudIdleOpacity: Float = 0.55f,
    val preferredCodec: PreferredCodec = PreferredCodec.AUTO,
    val defaultPreset: DisplayPreset = DisplayPreset.NATIVE,
    val maxBitrateMbps: Int = 120,
    val defaultYuv444: Boolean = false,
    val defaultHdr: Boolean = false,
    val hostListenPort: Int = 47989,
    val relayServerUrl: String = "",
    val preferIpv6Direct: Boolean = true,
    val enableMdnsDiscovery: Boolean = true,
    val autoSwapCmdCtrl: Boolean = true,
    val autoMatchResolution: Boolean = false,
    val autoReconnect: Boolean = true,
    val autoPointerLock: Boolean = true,
    val touchPhysics: TouchPhysicsConfig = TouchPhysicsConfig(),
)

data class RuntimeDiagnostics(
    val nativeLibraryLoaded: Boolean = false,
    val nativeLibraryError: String? = null,
    val activeDecoderName: String = "AMediaCodec (Idle)",
    val decoderMime: String = "",
    val decoderCodecActive: Boolean = false,
    val decoderSurfaceAttached: Boolean = false,
    val lowLatencyDecoderSupported: Boolean = false,
    val vendorLowLatencyActive: Boolean = false,
    val lastDecodeMs: Float = 0f,
    val decodedFrames: Long = 0L,
    val droppedFrames: Long = 0L,
    val hevcSupported: Boolean = false,
    val av1Supported: Boolean = false,
    val displayMaxHz: Int = 60,
    val displaySupportsSeamlessRefresh: Boolean = false,
    val aaudioStatus: String = "Idle",
    val aaudioPerformanceMode: String = "NONE",
    val aaudioSharingMode: String = "SHARED",
    val aaudioFramesPerBurst: Int = 0,
    val aaudioUnderruns: Int = 0,
    val aaudioLowLatencyCapable: Boolean = false,
    val pipSupported: Boolean = false,
    val multicastLockHeld: Boolean = false,
    val micPermissionGranted: Boolean = false,
    val receiveDirPath: String = "",
)

/**
 * Standard HID/VK combo hotkeys matching `include/vx_core.h` modifier bitmasks:
 * `VX_MOD_SHIFT = 1`, `VX_MOD_CTRL = 2`, `VX_MOD_ALT = 4`, `VX_MOD_META = 8`.
 */
data class ComboHotkey(
    val id: String,
    val label: String,
    val keyCodes: IntArray,
    val modifiers: Int,
) {
    companion object {
        const val MOD_SHIFT: Int = 1 shl 0
        const val MOD_CTRL: Int = 1 shl 1
        const val MOD_ALT: Int = 1 shl 2
        const val MOD_META: Int = 1 shl 3

        // Standard Windows VK / cross-platform keycodes understood by host input injectors
        const val VK_TAB: Int = 0x09
        const val VK_ESCAPE: Int = 0x1B
        const val VK_SPACE: Int = 0x20
        const val VK_DELETE: Int = 0x2E
        const val VK_D: Int = 0x44

        val DEFAULT_HOTKEYS: List<ComboHotkey> = listOf(
            ComboHotkey(
                id = "ctrl_alt_del",
                label = "Ctrl+Alt+Del",
                keyCodes = intArrayOf(VK_DELETE),
                modifiers = MOD_CTRL or MOD_ALT,
            ),
            ComboHotkey(
                id = "win_d",
                label = "Win+D",
                keyCodes = intArrayOf(VK_D),
                modifiers = MOD_META,
            ),
            ComboHotkey(
                id = "alt_tab",
                label = "Alt+Tab",
                keyCodes = intArrayOf(VK_TAB),
                modifiers = MOD_ALT,
            ),
            ComboHotkey(
                id = "cmd_space",
                label = "Cmd+Space",
                keyCodes = intArrayOf(VK_SPACE),
                modifiers = MOD_META,
            ),
            ComboHotkey(
                id = "esc",
                label = "Esc",
                keyCodes = intArrayOf(VK_ESCAPE),
                modifiers = 0,
            ),
        )
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is ComboHotkey) return false
        return id == other.id &&
            label == other.label &&
            modifiers == other.modifiers &&
            keyCodes.contentEquals(other.keyCodes)
    }

    override fun hashCode(): Int {
        var result = id.hashCode()
        result = 31 * result + label.hashCode()
        result = 31 * result + keyCodes.contentHashCode()
        result = 31 * result + modifiers
        return result
    }
}

sealed interface VeloxEvent {
    data class ConnectionChanged(
        val state: ConnectionState,
        val peerId: String,
        val route: RouteType,
        val timestampMs: Long,
    ) : VeloxEvent

    data class FileReceived(
        val filename: String,
        val path: String,
        val bytes: Long,
        val blake3Ok: Boolean,
        val mbps: Float,
        val timestampMs: Long,
    ) : VeloxEvent

    data class FileSent(
        val filename: String,
        val bytes: Long,
        val blake3Ok: Boolean,
        val mbps: Float,
        val timestampMs: Long,
    ) : VeloxEvent

    data class ClipboardReceived(
        val text: String,
    ) : VeloxEvent

    data class ClipboardImageReceived(
        val width: Int,
        val height: Int,
    ) : VeloxEvent

    data class ClipboardFilesReceived(
        val paths: List<String>,
    ) : VeloxEvent

    data class RumbleRequested(
        val gamepadId: Int,
        val lowFreq: Float,
        val highFreq: Float,
        val durationMs: Int,
    ) : VeloxEvent

    data class Error(
        val code: Int,
        val message: String,
        val timestampMs: Long = 0L,
    ) : VeloxEvent

    data class Info(
        val message: String,
        val timestampMs: Long = 0L,
    ) : VeloxEvent
}
