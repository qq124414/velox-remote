package com.velox.remote.domain.model

/**
 * Pure Kotlin models for custom virtual keymap presets, widgets, macros,
 * gyroscope aiming modes, and voice/audio states.
 *
 * Strictly zero `android.*` imports (Gate F1).
 */
enum class KeymapWidgetKind(val wireValue: String) {
    KEY("key"),
    MOUSE_BTN("mouse_btn"),
    WHEEL("wheel"),
    STICK("stick"),
    MACRO("macro"),
    GYRO_TOGGLE("gyro_toggle");

    companion object {
        fun fromWire(value: String?): KeymapWidgetKind =
            entries.firstOrNull { it.wireValue == value?.trim()?.lowercase() } ?: KEY
    }
}

data class KeymapMacroStep(
    val keyCode: Int,
    val modifiers: Int = 0,
    val delayMs: Int = 0,
    val isMouse: Boolean = false,
)

data class KeymapWidget(
    val id: String,
    val label: String,
    val kind: KeymapWidgetKind,
    val normX: Float,
    val normY: Float,
    val sizeScale: Float = 1.0f,
    val opacity: Float = 0.72f,
    val keyCode: Int = 0,
    val modifiers: Int = 0,
    val macroSteps: List<KeymapMacroStep> = emptyList(),
)

data class KeymapProfile(
    val id: String,
    val name: String,
    val builtin: Boolean = false,
    val description: String = "",
    val widgets: List<KeymapWidget> = emptyList(),
) {
    companion object {
        const val ID_XBOX_STANDARD = "xbox_standard"
        const val ID_FPS_SHOOTER = "fps_shooter"
        const val ID_MOBA_ARPG = "moba_arpg"
        const val ID_DESKTOP_OFFICE = "desktop_office"
    }
}

enum class GyroAimMode(val nativeCode: Int) {
    OFF(0),
    MOUSE_REL(1),
    RIGHT_STICK(2);

    companion object {
        fun fromCode(code: Int): GyroAimMode =
            entries.firstOrNull { it.nativeCode == code } ?: OFF
    }
}

enum class VoiceAudioMode {
    LISTEN_ONLY,
    VOICE_TALK,
    MUTED,
}

/**
 * Standard Win32 VK / mouse masks used when authoring custom widgets in the Keymap Editor
 * (mirrors `crates/vx-input/src/virtual_keymap.rs`).
 */
data class KeyBindingOption(
    val label: String,
    val kind: KeymapWidgetKind,
    val keyCode: Int,
    val modifiers: Int = 0,
) {
    companion object {
        val QUICK_BINDINGS: List<KeyBindingOption> = listOf(
            KeyBindingOption("W", KeymapWidgetKind.KEY, 0x57),
            KeyBindingOption("A", KeymapWidgetKind.KEY, 0x41),
            KeyBindingOption("S", KeymapWidgetKind.KEY, 0x53),
            KeyBindingOption("D", KeymapWidgetKind.KEY, 0x44),
            KeyBindingOption("Space", KeymapWidgetKind.KEY, 0x20),
            KeyBindingOption("Shift", KeymapWidgetKind.KEY, 0x10),
            KeyBindingOption("Ctrl", KeymapWidgetKind.KEY, 0x11),
            KeyBindingOption("E", KeymapWidgetKind.KEY, 0x45),
            KeyBindingOption("R", KeymapWidgetKind.KEY, 0x52),
            KeyBindingOption("F", KeymapWidgetKind.KEY, 0x46),
            KeyBindingOption("Q", KeymapWidgetKind.KEY, 0x51),
            KeyBindingOption("Tab", KeymapWidgetKind.KEY, 0x09),
            KeyBindingOption("Esc", KeymapWidgetKind.KEY, 0x1B),
            KeyBindingOption("Enter", KeymapWidgetKind.KEY, 0x0D),
            KeyBindingOption("LMB", KeymapWidgetKind.MOUSE_BTN, 1 shl 0),
            KeyBindingOption("RMB", KeymapWidgetKind.MOUSE_BTN, 1 shl 1),
            KeyBindingOption("Wheel+", KeymapWidgetKind.WHEEL, 1),
            KeyBindingOption("Wheel-", KeymapWidgetKind.WHEEL, 0),
            KeyBindingOption("WASD", KeymapWidgetKind.STICK, 0),
            KeyBindingOption("Gyro", KeymapWidgetKind.GYRO_TOGGLE, 0),
        )
    }
}
