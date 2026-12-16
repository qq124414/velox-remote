package com.velox.remote.ui.stream

import android.net.Uri
import android.view.Surface
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.velox.remote.data.CursorOverlayState
import com.velox.remote.data.VeloxNativeBridge
import com.velox.remote.data.VeloxRepository
import com.velox.remote.domain.model.ComboHotkey
import com.velox.remote.domain.model.DisplayConfiguration
import com.velox.remote.domain.model.DisplayPreset
import com.velox.remote.domain.model.GyroAimMode
import com.velox.remote.domain.model.KeymapProfile
import com.velox.remote.domain.model.RemoteMonitorInfo
import com.velox.remote.domain.model.RemotePowerAction
import com.velox.remote.domain.model.StreamTelemetry
import com.velox.remote.domain.model.TouchInputMode
import com.velox.remote.domain.model.UserPreferences
import com.velox.remote.domain.model.VoiceAudioMode
import com.velox.remote.domain.usecase.ConfigureDisplayUseCase
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class StreamUiState(
    val hudExpanded: Boolean = false,
    val touchMode: TouchInputMode = TouchInputMode.TRACKPAD,
    val pinMiniTelemetry: Boolean = false,
    val softKeyboardVisible: Boolean = false,
    val pointerCaptured: Boolean = false,
    val selectedPreset: DisplayPreset = DisplayPreset.NATIVE,
    val keymapEditMode: Boolean = false,
    val gyroMode: GyroAimMode = GyroAimMode.OFF,
    val isRecording: Boolean = false,
)

class StreamViewModel(
    private val repository: VeloxRepository,
    private val configureDisplayUseCase: ConfigureDisplayUseCase,
) : ViewModel() {

    val telemetry: StateFlow<StreamTelemetry> = repository.telemetry
    val monitors: StateFlow<List<RemoteMonitorInfo>> = repository.monitors
    val keymapProfiles: StateFlow<List<KeymapProfile>> = repository.keymapProfiles
    val activeKeymapProfile: StateFlow<KeymapProfile?> = repository.activeKeymapProfile
    val activePeerLabel: StateFlow<String> = repository.activePeerLabel
    val localAudioMuted: StateFlow<Boolean> = repository.localAudioMuted
    val cursorOverlay: StateFlow<CursorOverlayState> = repository.cursorOverlay
    val preferences: StateFlow<UserPreferences> = repository.preferences

    private val _uiState = MutableStateFlow(
        StreamUiState(
            pinMiniTelemetry = repository.preferences.value.pinMiniTelemetryByDefault,
            selectedPreset = repository.preferences.value.defaultPreset,
        ),
    )
    val uiState: StateFlow<StreamUiState> = _uiState.asStateFlow()

    fun setHudExpanded(expanded: Boolean) {
        _uiState.update { it.copy(hudExpanded = expanded) }
    }

    fun toggleHudExpanded() {
        _uiState.update { it.copy(hudExpanded = !it.hudExpanded) }
    }

    fun togglePinMiniTelemetry() {
        _uiState.update { it.copy(pinMiniTelemetry = !it.pinMiniTelemetry) }
    }

    fun setTouchMode(mode: TouchInputMode) {
        _uiState.update {
            it.copy(
                touchMode = mode,
                keymapEditMode = if (mode != TouchInputMode.VIRTUAL_GAMEPAD) false else it.keymapEditMode,
            )
        }
        if (mode == TouchInputMode.VIRTUAL_GAMEPAD) {
            repository.refreshKeymaps()
        }
    }

    fun setKeymapEditMode(editing: Boolean) {
        _uiState.update {
            it.copy(
                keymapEditMode = editing,
                touchMode = if (editing) TouchInputMode.VIRTUAL_GAMEPAD else it.touchMode,
                hudExpanded = if (editing) false else it.hudExpanded,
            )
        }
        if (editing) {
            repository.refreshKeymaps()
        }
    }

    fun selectKeymapProfile(profileId: String) {
        repository.setActiveKeymapProfile(profileId)
    }

    fun saveKeymapProfile(profile: KeymapProfile, savedNotice: String) {
        repository.saveKeymapProfile(profile) { ok ->
            if (ok) {
                repository.emitInfoEvent(savedNotice)
                _uiState.update { it.copy(keymapEditMode = false) }
            }
        }
    }

    fun resetOrDeleteKeymapProfile(profileId: String) {
        repository.deleteOrResetKeymapProfile(profileId)
    }

    fun triggerKeymapWidget(
        widgetId: String,
        pressed: Boolean,
        axisX: Float = 0f,
        axisY: Float = 0f,
    ) {
        repository.triggerKeymapWidget(widgetId, pressed, axisX, axisY)
    }

    fun toggleGyroMode() {
        _uiState.update { state ->
            val next = when (state.gyroMode) {
                GyroAimMode.OFF -> GyroAimMode.MOUSE_REL
                GyroAimMode.MOUSE_REL -> GyroAimMode.OFF
                GyroAimMode.RIGHT_STICK -> GyroAimMode.OFF
            }
            state.copy(gyroMode = next)
        }
    }

    fun setSoftKeyboardVisible(visible: Boolean) {
        _uiState.update { it.copy(softKeyboardVisible = visible) }
    }

    fun setPointerCaptured(captured: Boolean) {
        _uiState.update { it.copy(pointerCaptured = captured) }
    }

    fun setRecordingActive(active: Boolean) {
        _uiState.update { it.copy(isRecording = active) }
    }

    fun attachSurface(surface: Surface, targetRefreshHz: Float) {
        val hz = telemetry.value.remoteHz.takeIf { it in 30..240 }?.toFloat() ?: targetRefreshHz
        repository.attachSurface(surface, hz)
    }

    fun detachSurfaceSync() {
        repository.detachSurfaceSync()
    }

    fun feedRawTouch(
        pointerId: Int,
        phase: Int,
        x: Float,
        y: Float,
        viewW: Float,
        viewH: Float,
        timestampMs: Long,
    ) {
        val state = _uiState.value
        if (state.touchMode == TouchInputMode.VIRTUAL_GAMEPAD || state.keymapEditMode) return
        repository.feedTouch(
            touchMode = state.touchMode.nativeTouchMode,
            pointerId = pointerId,
            phase = phase,
            x = x,
            y = y,
            viewW = viewW,
            viewH = viewH,
            timestampMs = timestampMs,
        )
    }

    fun tickTouchInertia(timestampMs: Long) {
        repository.tickTouchInertia(timestampMs)
    }

    fun sendPointer(
        x: Float,
        y: Float,
        buttonMask: Int,
        wheelX: Float,
        wheelY: Float,
        isRelative: Boolean,
    ) {
        repository.sendPointer(x, y, buttonMask, wheelX, wheelY, isRelative)
    }

    fun sendKeyboardEx(androidKeyCode: Int, modifiers: Int, pressed: Boolean) {
        repository.sendKeyboardEx(
            keyCode = androidKeyCode,
            modifiers = modifiers,
            pressed = pressed,
            keyDomain = VeloxNativeBridge.KEY_DOMAIN_ANDROID,
        )
    }

    fun sendText(utf8Text: String) {
        repository.sendText(utf8Text)
    }

    fun sendComboHotkey(hotkey: ComboHotkey) {
        repository.sendComboKeys(hotkey.keyCodes, hotkey.modifiers)
    }

    fun sendGamepad(
        padId: Int,
        buttons: Int,
        lx: Float,
        ly: Float,
        rx: Float,
        ry: Float,
        lt: Float,
        rt: Float,
    ) {
        repository.sendGamepad(padId, buttons, lx, ly, rx, ry, lt, rt)
    }

    fun sendPen(
        normX: Float,
        normY: Float,
        pressure: Float,
        tiltX: Float,
        tiltY: Float,
        twist: Float,
        buttons: Int,
        phase: Int,
        isEraser: Boolean,
    ) {
        repository.sendPen(
            normX = normX,
            normY = normY,
            pressure = pressure,
            tiltX = tiltX,
            tiltY = tiltY,
            twist = twist,
            buttons = buttons,
            phase = phase,
            isEraser = isEraser,
        )
    }

    fun feedGyro(pitchRate: Float, yawRate: Float, rollRate: Float, dtSec: Float) {
        val mode = _uiState.value.gyroMode
        if (mode == GyroAimMode.OFF) return
        repository.feedGyro(pitchRate, yawRate, rollRate, dtSec, mode.nativeCode)
    }

    fun applyDisplayPreset(
        preset: DisplayPreset,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
    ) {
        _uiState.update { it.copy(selectedPreset = preset) }
        configureDisplayUseCase.applyPreset(
            current = telemetry.value,
            preset = preset,
            nativeWidth = nativeWidth,
            nativeHeight = nativeHeight,
            nativeHz = nativeHz,
        )
    }

    fun toggleYuv444(nativeWidth: Int, nativeHeight: Int, nativeHz: Int) {
        configureDisplayUseCase.toggleYuv444(telemetry.value, nativeWidth, nativeHeight, nativeHz)
    }

    fun toggleHdr(nativeWidth: Int, nativeHeight: Int, nativeHz: Int) {
        configureDisplayUseCase.toggleHdr(telemetry.value, nativeWidth, nativeHeight, nativeHz)
    }

    fun toggleVirtualDisplay(nativeWidth: Int, nativeHeight: Int, nativeHz: Int) {
        configureDisplayUseCase.toggleVirtualDisplay(
            telemetry.value,
            nativeWidth,
            nativeHeight,
            nativeHz,
        )
    }

    fun togglePrivacyBlank(nativeWidth: Int, nativeHeight: Int, nativeHz: Int) {
        configureDisplayUseCase.togglePrivacyBlank(
            telemetry.value,
            nativeWidth,
            nativeHeight,
            nativeHz,
        )
    }

    fun selectMonitor(monitorIndex: Int, nativeWidth: Int, nativeHeight: Int, nativeHz: Int) {
        if (monitorIndex == RemoteMonitorInfo.ALL_COMBINED_INDEX) {
            val current = telemetry.value
            val w = if (current.remoteWidth >= 640) current.remoteWidth else nativeWidth
            val h = if (current.remoteHeight >= 360) current.remoteHeight else nativeHeight
            val hz = if (current.remoteHz in 30..240) current.remoteHz else nativeHz
            repository.configureDisplay(
                DisplayConfiguration(
                    monitorIndex = RemoteMonitorInfo.ALL_COMBINED_INDEX,
                    preset = DisplayPreset.NATIVE,
                    nativeWidth = w,
                    nativeHeight = h,
                    nativeHz = hz,
                    virtualDisplay = current.virtualDisplayOn,
                    privacyBlank = current.privacyBlankOn,
                    yuv444 = false,
                    hdr = current.hdrOn,
                ),
            )
            return
        }
        configureDisplayUseCase.selectMonitor(
            current = telemetry.value,
            monitorIndex = monitorIndex,
            nativeWidth = nativeWidth,
            nativeHeight = nativeHeight,
            nativeHz = nativeHz,
        )
    }

    fun currentVoiceMode(): VoiceAudioMode {
        val muted = localAudioMuted.value
        val micOn = telemetry.value.micPassthroughOn
        return when {
            muted -> VoiceAudioMode.MUTED
            micOn -> VoiceAudioMode.VOICE_TALK
            else -> VoiceAudioMode.LISTEN_ONLY
        }
    }

    fun applyVoiceMode(mode: VoiceAudioMode) {
        val current = telemetry.value
        when (mode) {
            VoiceAudioMode.LISTEN_ONLY -> {
                repository.setLocalAudioMuted(false)
                repository.configureAudio(
                    muteHostSpeakers = current.hostAudioMuted,
                    enableMicPassthrough = false,
                )
            }
            VoiceAudioMode.VOICE_TALK -> {
                repository.setLocalAudioMuted(false)
                repository.configureAudio(
                    muteHostSpeakers = current.hostAudioMuted,
                    enableMicPassthrough = true,
                )
            }
            VoiceAudioMode.MUTED -> {
                repository.setLocalAudioMuted(true)
                repository.configureAudio(
                    muteHostSpeakers = current.hostAudioMuted,
                    enableMicPassthrough = false,
                )
            }
        }
    }

    fun toggleHostAudioMute() {
        val current = telemetry.value
        repository.configureAudio(
            muteHostSpeakers = !current.hostAudioMuted,
            enableMicPassthrough = current.micPassthroughOn,
        )
    }

    fun toggleSwapCmdCtrl() {
        viewModelScope.launch {
            repository.updateAutoSwapCmdCtrl(!preferences.value.autoSwapCmdCtrl)
        }
    }

    fun sendPowerAction(action: RemotePowerAction, sentNotice: String) {
        viewModelScope.launch {
            if (repository.sendPowerAction(action)) {
                repository.emitInfoEvent(sentNotice)
            }
        }
    }

    fun requestKeyframe() {
        repository.requestKeyframe()
    }

    fun syncClipboardToHost() {
        repository.pushLocalClipboard()
    }

    fun sendFileUri(uri: Uri) {
        repository.sendDocumentUri(uri)
    }

    fun notifyInfo(message: String) {
        repository.emitInfoEvent(message)
    }

    fun notifyError(message: String) {
        repository.emitErrorEvent(message)
    }

    fun disconnect() {
        _uiState.update {
            it.copy(
                hudExpanded = false,
                softKeyboardVisible = false,
                keymapEditMode = false,
                gyroMode = GyroAimMode.OFF,
            )
        }
        viewModelScope.launch {
            repository.disconnect()
        }
    }

    class Factory(
        private val repository: VeloxRepository,
        private val configureDisplayUseCase: ConfigureDisplayUseCase,
    ) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            require(modelClass.isAssignableFrom(StreamViewModel::class.java))
            return StreamViewModel(repository, configureDisplayUseCase) as T
        }
    }
}
