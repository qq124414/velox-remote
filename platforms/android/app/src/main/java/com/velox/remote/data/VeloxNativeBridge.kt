package com.velox.remote.data

import android.util.Log
import android.view.Surface
import com.velox.remote.domain.model.ConnectionState
import com.velox.remote.domain.model.StreamTelemetry

/**
 * Snapshot of remote hardware cursor state delivered asynchronously by `onNativeCursorUpdate`.
 */
data class CursorOverlayState(
    val normX: Float = 0.5f,
    val normY: Float = 0.5f,
    val visible: Boolean = false,
    val shapeHash: Long = 0L,
    val width: Int = 0,
    val height: Int = 0,
    val hotX: Int = 0,
    val hotY: Int = 0,
    val bgra: ByteArray? = null,
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is CursorOverlayState) return false
        return normX == other.normX &&
            normY == other.normY &&
            visible == other.visible &&
            shapeHash == other.shapeHash &&
            width == other.width &&
            height == other.height &&
            hotX == other.hotX &&
            hotY == other.hotY &&
            bgra.contentEquals(other.bgra)
    }

    override fun hashCode(): Int {
        var result = normX.hashCode()
        result = 31 * result + normY.hashCode()
        result = 31 * result + visible.hashCode()
        result = 31 * result + shapeHash.hashCode()
        result = 31 * result + width
        result = 31 * result + height
        result = 31 * result + hotX
        result = 31 * result + hotY
        result = 31 * result + (bgra?.contentHashCode() ?: 0)
        return result
    }
}

/**
 * Exact 1:1 JNI bridge aligned with `app/src/main/cpp/vx_jni_bridge.cpp`
 * (57 `native*` methods + 5 async native->JVM callbacks).
 *
 * Native libraries are loaded strictly in dependency order:
 *   1. `libvx_ffi.so` (Rust core `include/vx_core.h`)
 *   2. `libvelox_android.so` (NDK C++ `AMediaCodec` + `ANativeWindow` + `AAudio` + JNI bridge)
 *
 * Kept from R8 obfuscation via `app/proguard-rules.pro`.
 */
class VeloxNativeBridge(
    private val callbackListener: CallbackListener? = null,
) {
    interface CallbackListener {
        fun onClipboardText(utf8Text: String)
        fun onClipboardImage(data: ByteArray, width: Int, height: Int, format: Int)
        fun onClipboardFiles(pathsJson: String)
        fun onRumble(gamepadId: Int, lowFreq: Float, highFreq: Float, durationMs: Int)
        fun onCursorUpdate(state: CursorOverlayState)
    }

    @Volatile
    private var engineHandle: Long = 0L

    private val telemetryLock = Any()
    private val telemetryInts = IntArray(TELEMETRY_INT_COUNT)
    private val telemetryFloats = FloatArray(TELEMETRY_FLOAT_COUNT)
    private val telemetryBools = BooleanArray(TELEMETRY_BOOL_COUNT)

    val isReady: Boolean
        get() = isNativeLoaded && engineHandle != 0L

    fun create(configJson: String): Boolean {
        if (!isNativeLoaded) return false
        if (engineHandle != 0L) return true
        val handle = nativeCreate(configJson)
        engineHandle = handle
        return handle != 0L
    }

    fun destroy() {
        val handle = engineHandle
        engineHandle = 0L
        if (isNativeLoaded && handle != 0L) {
            nativeDestroy(handle)
        }
    }

    fun getLocalIdentity(): Pair<String, String>? {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return null
        val pair = nativeGetLocalIdentity(handle) ?: return null
        if (pair.size < 2) return null
        return pair[0] to pair[1]
    }

    fun refreshPin(): String? {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return null
        return nativeRefreshPin(handle)
    }

    fun setPin(customPin: String?): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetPin(handle, customPin)
    }

    fun trustDevice(deviceId: String, trusted: Boolean): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeTrustDevice(handle, deviceId, trusted)
    }

    fun setRelayServer(relayAddr: String?): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetRelayServer(handle, relayAddr)
    }

    fun pollDevicesJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "[]"
        return nativePollDevicesJson(handle)
    }

    fun pollEventsJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "[]"
        return nativePollEventsJson(handle)
    }

    fun getLastError(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return loadError.orEmpty()
        return nativeGetLastError(handle)
    }

    fun connect(peerTarget: String, verifyPin: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeConnect(handle, peerTarget, verifyPin)
    }

    fun startLoopback(width: Int, height: Int, refreshHz: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeStartLoopback(handle, width, height, refreshHz)
    }

    fun startHost(port: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeStartHost(handle, port)
    }

    fun stopHost(): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeStopHost(handle)
    }

    fun disconnect(): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeDisconnect(handle)
    }

    fun setSurface(surface: Surface, targetRefreshHz: Float): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetSurface(handle, surface, targetRefreshHz)
    }

    /**
     * MUST be called synchronously from `SurfaceHolder.Callback.surfaceDestroyed`
     * so `AMediaCodec` drains and detaches from `ANativeWindow` before SurfaceFlinger frees it.
     */
    fun clearSurface() {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return
        nativeClearSurface(handle)
    }

    fun sendPointer(
        x: Float,
        y: Float,
        buttonMask: Int,
        wheelX: Float,
        wheelY: Float,
        isRelative: Boolean,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendPointer(handle, x, y, buttonMask, wheelX, wheelY, isRelative)
    }

    fun sendKeyboard(keyCode: Int, modifiers: Int, pressed: Boolean): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendKeyboard(handle, keyCode, modifiers, pressed)
    }

    fun sendKeyboardEx(keyDomain: Int, keyCode: Int, modifiers: Int, pressed: Boolean): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendKeyboardEx(handle, keyDomain, keyCode, modifiers, pressed)
    }

    fun setKeymapPolicy(autoSwapCmdCtrl: Boolean): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetKeymapPolicy(handle, autoSwapCmdCtrl)
    }

    fun sendText(utf8Text: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendText(handle, utf8Text)
    }

    fun sendComboKeys(keyCodes: IntArray, modifiers: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendComboKeys(handle, keyCodes, modifiers)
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
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendGamepad(handle, padId, buttons, lx, ly, rx, ry, lt, rt)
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
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendPen(
            handle,
            normX,
            normY,
            pressure,
            tiltX,
            tiltY,
            twist,
            buttons,
            phase,
            isEraser,
        )
    }

    fun feedGyro(
        pitchRate: Float,
        yawRate: Float,
        rollRate: Float,
        dtSec: Float,
        mode: Int,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeFeedGyro(handle, pitchRate, yawRate, rollRate, dtSec, mode)
    }

    fun feedTouch(
        touchMode: Int,
        pointerId: Int,
        phase: Int,
        x: Float,
        y: Float,
        viewW: Float,
        viewH: Float,
        timestampMs: Long,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeFeedTouch(handle, touchMode, pointerId, phase, x, y, viewW, viewH, timestampMs)
    }

    fun tickTouchInertia(timestampMs: Long): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeTickTouchInertia(handle, timestampMs)
    }

    fun setTouchConfig(
        sensitivity: Float,
        scrollSpeed: Float,
        inertiaDecay: Float,
        naturalScroll: Boolean,
        tapToClick: Boolean,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetTouchConfig(
            handle,
            sensitivity,
            scrollSpeed,
            inertiaDecay,
            naturalScroll,
            tapToClick,
        )
    }

    fun configureDisplay(
        monitorIdx: Int,
        width: Int,
        height: Int,
        refreshHz: Int,
        virtualDisplay: Boolean,
        privacyBlank: Boolean,
        yuv444: Boolean,
        hdr: Boolean,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeConfigureDisplay(
            handle,
            monitorIdx,
            width,
            height,
            refreshHz,
            virtualDisplay,
            privacyBlank,
            yuv444,
            hdr,
        )
    }

    fun configureAudio(muteHostSpeakers: Boolean, enableMicPassthrough: Boolean): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeConfigureAudio(handle, muteHostSpeakers, enableMicPassthrough)
    }

    fun setLocalAudioMuted(muted: Boolean) {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return
        nativeSetLocalAudioMuted(handle, muted)
    }

    fun requestKeyframe(): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeRequestKeyframe(handle)
    }

    fun setCapabilities(
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
        supportsYuv444: Boolean,
        supportsAv1: Boolean,
        supportsHdr: Boolean,
        autoMatchResolution: Boolean,
        viewOnly: Boolean,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetCapabilities(
            handle,
            nativeWidth,
            nativeHeight,
            nativeHz,
            supportsYuv444,
            supportsAv1,
            supportsHdr,
            autoMatchResolution,
            viewOnly,
        )
    }

    fun setReconnectPolicy(enabled: Boolean, maxDurationMs: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetReconnectPolicy(handle, enabled, maxDurationMs)
    }

    fun pollMonitorsJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "[]"
        return nativePollMonitorsJson(handle)
    }

    fun sendWol(macAddress: String, broadcastAddr: String?, viaRelayPeerId: String?): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendWol(handle, macAddress, broadcastAddr, viaRelayPeerId)
    }

    fun sendPowerAction(powerAction: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendPowerAction(handle, powerAction)
    }

    fun keymapListProfilesJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "[]"
        return nativeKeymapListProfilesJson(handle)
    }

    fun keymapGetActiveJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "{}"
        return nativeKeymapGetActiveJson(handle)
    }

    fun keymapSetActive(profileId: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeKeymapSetActive(handle, profileId)
    }

    fun keymapSaveProfileJson(profileJson: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeKeymapSaveProfileJson(handle, profileJson)
    }

    fun keymapDeleteProfile(profileId: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeKeymapDeleteProfile(handle, profileId)
    }

    fun keymapTriggerWidget(
        widgetId: String,
        pressed: Boolean,
        axisX: Float,
        axisY: Float,
    ): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeKeymapTriggerWidget(handle, widgetId, pressed, axisX, axisY)
    }

    fun pushClipboard(utf8Text: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativePushClipboard(handle, utf8Text)
    }

    fun pushClipboardImage(data: ByteArray, width: Int, height: Int, format: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativePushClipboardImage(handle, data, width, height, format)
    }

    fun pushClipboardFiles(remotePathsJson: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativePushClipboardFiles(handle, remotePathsJson)
    }

    fun fsRequestListDir(remotePath: String?): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeFsRequestListDir(handle, remotePath)
    }

    fun fsPollListingJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "{}"
        return nativeFsPollListingJson(handle)
    }

    fun sendFile(filePath: String, saveDir: String? = null): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSendFile(handle, filePath, saveDir)
    }

    fun syncPushPath(localPath: String, remoteSaveDir: String?): Long {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY.toLong()
        return nativeSyncPushPath(handle, localPath, remoteSaveDir)
    }

    fun syncPullPath(remotePath: String, localSaveDir: String?): Long {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY.toLong()
        return nativeSyncPullPath(handle, remotePath, localSaveDir)
    }

    fun syncControlTransfer(transferId: Long, action: Int): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSyncControlTransfer(handle, transferId, action)
    }

    fun syncPollTransfersJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "[]"
        return nativeSyncPollTransfersJson(handle)
    }

    fun setReceiveDir(saveDir: String): Int {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return ERR_NOT_READY
        return nativeSetReceiveDir(handle, saveDir)
    }

    fun getTelemetry(): StreamTelemetry? {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return null
        synchronized(telemetryLock) {
            val rc = nativeGetTelemetry(handle, telemetryInts, telemetryFloats, telemetryBools)
            if (rc != 0) return null
            return StreamTelemetry(
                connectionState = ConnectionState.fromCode(telemetryInts[0]),
                fecRecoveredFrames = telemetryInts[1],
                remoteWidth = telemetryInts[2],
                remoteHeight = telemetryInts[3],
                remoteHz = telemetryInts[4],
                activeMonitor = telemetryInts[5],
                monitorCount = telemetryInts[6].coerceAtLeast(1),
                connectedClients = telemetryInts[7],
                currentFps = telemetryFloats[0],
                encodeLatencyMs = telemetryFloats[1],
                decodeLatencyMs = telemetryFloats[2],
                networkRttMs = telemetryFloats[3],
                bitrateMbps = telemetryFloats[4],
                packetLossPct = telemetryFloats[5],
                fileTransferProgress = telemetryFloats[6],
                fileTransferMbps = telemetryFloats[7],
                virtualDisplayOn = telemetryBools[0],
                privacyBlankOn = telemetryBools[1],
                yuv444On = telemetryBools[2],
                hdrOn = telemetryBools[3],
                hostAudioMuted = telemetryBools[4],
                micPassthroughOn = telemetryBools[5],
                hostCursorCaptured = telemetryBools[6],
                reconnecting = telemetryBools[7],
                idleVrrActive = telemetryBools[8],
            )
        }
    }

    fun getDiagnosticsJson(): String {
        val handle = engineHandle
        if (!isNativeLoaded || handle == 0L) return "{}"
        return nativeGetDiagnosticsJson(handle)
    }

    // -------------------------------------------------------------------------
    // Native -> JVM callback entrypoints (invoked asynchronously by vx_jni_bridge.cpp)
    // Exact signatures preserved via app/proguard-rules.pro
    // -------------------------------------------------------------------------

    @Suppress("unused")
    fun onNativeClipboardText(utf8Text: String) {
        callbackListener?.onClipboardText(utf8Text)
    }

    @Suppress("unused")
    fun onNativeClipboardImage(data: ByteArray, width: Int, height: Int, format: Int) {
        callbackListener?.onClipboardImage(data, width, height, format)
    }

    @Suppress("unused")
    fun onNativeClipboardFiles(pathsJson: String) {
        callbackListener?.onClipboardFiles(pathsJson)
    }

    @Suppress("unused")
    fun onNativeRumble(gamepadId: Int, lowFreq: Float, highFreq: Float, durationMs: Int) {
        callbackListener?.onRumble(gamepadId, lowFreq, highFreq, durationMs)
    }

    @Suppress("unused")
    fun onNativeCursorUpdate(
        normX: Float,
        normY: Float,
        visible: Boolean,
        shapeHash: Long,
        width: Int,
        height: Int,
        hotX: Int,
        hotY: Int,
        bgra: ByteArray?,
    ) {
        callbackListener?.onCursorUpdate(
            CursorOverlayState(
                normX = normX,
                normY = normY,
                visible = visible,
                shapeHash = shapeHash,
                width = width,
                height = height,
                hotX = hotX,
                hotY = hotY,
                bgra = bgra,
            ),
        )
    }

    // -------------------------------------------------------------------------
    // JNI external method declarations (57/57 exact 1:1 with vx_jni_bridge.cpp)
    // -------------------------------------------------------------------------

    external fun nativeCreate(configJson: String): Long
    external fun nativeDestroy(handle: Long)
    external fun nativeGetLocalIdentity(handle: Long): Array<String>?
    external fun nativeRefreshPin(handle: Long): String?
    external fun nativeSetPin(handle: Long, customPin: String?): Int
    external fun nativeTrustDevice(handle: Long, deviceId: String, trusted: Boolean): Int
    external fun nativeSetRelayServer(handle: Long, relayAddr: String?): Int
    external fun nativePollDevicesJson(handle: Long): String
    external fun nativePollEventsJson(handle: Long): String
    external fun nativeGetLastError(handle: Long): String
    external fun nativeConnect(handle: Long, peerTarget: String, verifyPin: String): Int
    external fun nativeStartLoopback(handle: Long, width: Int, height: Int, refreshHz: Int): Int
    external fun nativeStartHost(handle: Long, port: Int): Int
    external fun nativeStopHost(handle: Long): Int
    external fun nativeDisconnect(handle: Long): Int
    external fun nativeSetSurface(handle: Long, surface: Surface, targetRefreshHz: Float): Int
    external fun nativeClearSurface(handle: Long)
    external fun nativeSendPointer(
        handle: Long,
        x: Float,
        y: Float,
        buttonMask: Int,
        wheelX: Float,
        wheelY: Float,
        isRelative: Boolean,
    ): Int
    external fun nativeSendKeyboard(
        handle: Long,
        keyCode: Int,
        modifiers: Int,
        pressed: Boolean,
    ): Int
    external fun nativeSendKeyboardEx(
        handle: Long,
        keyDomain: Int,
        keyCode: Int,
        modifiers: Int,
        pressed: Boolean,
    ): Int
    external fun nativeSetKeymapPolicy(handle: Long, autoSwapCmdCtrl: Boolean): Int
    external fun nativeSendText(handle: Long, utf8Text: String): Int
    external fun nativeSendComboKeys(handle: Long, keyCodes: IntArray, modifiers: Int): Int
    external fun nativeSendGamepad(
        handle: Long,
        padId: Int,
        buttons: Int,
        lx: Float,
        ly: Float,
        rx: Float,
        ry: Float,
        lt: Float,
        rt: Float,
    ): Int
    external fun nativeSendPen(
        handle: Long,
        normX: Float,
        normY: Float,
        pressure: Float,
        tiltX: Float,
        tiltY: Float,
        twist: Float,
        buttons: Int,
        phase: Int,
        isEraser: Boolean,
    ): Int
    external fun nativeFeedGyro(
        handle: Long,
        pitchRate: Float,
        yawRate: Float,
        rollRate: Float,
        dtSec: Float,
        mode: Int,
    ): Int
    external fun nativeFeedTouch(
        handle: Long,
        touchMode: Int,
        pointerId: Int,
        phase: Int,
        x: Float,
        y: Float,
        viewW: Float,
        viewH: Float,
        timestampMs: Long,
    ): Int
    external fun nativeTickTouchInertia(handle: Long, timestampMs: Long): Int
    external fun nativeSetTouchConfig(
        handle: Long,
        sensitivity: Float,
        scrollSpeed: Float,
        inertiaDecay: Float,
        naturalScroll: Boolean,
        tapToClick: Boolean,
    ): Int
    external fun nativeConfigureDisplay(
        handle: Long,
        monitorIdx: Int,
        width: Int,
        height: Int,
        refreshHz: Int,
        virtualDisplay: Boolean,
        privacyBlank: Boolean,
        yuv444: Boolean,
        hdr: Boolean,
    ): Int
    external fun nativeConfigureAudio(
        handle: Long,
        muteHostSpeakers: Boolean,
        enableMicPassthrough: Boolean,
    ): Int
    external fun nativeSetLocalAudioMuted(handle: Long, muted: Boolean)
    external fun nativeRequestKeyframe(handle: Long): Int
    external fun nativeSetCapabilities(
        handle: Long,
        nativeWidth: Int,
        nativeHeight: Int,
        nativeHz: Int,
        supportsYuv444: Boolean,
        supportsAv1: Boolean,
        supportsHdr: Boolean,
        autoMatchResolution: Boolean,
        viewOnly: Boolean,
    ): Int
    external fun nativeSetReconnectPolicy(handle: Long, enabled: Boolean, maxDurationMs: Int): Int
    external fun nativePollMonitorsJson(handle: Long): String
    external fun nativeSendWol(
        handle: Long,
        macAddress: String,
        broadcastAddr: String?,
        viaRelayPeerId: String?,
    ): Int
    external fun nativeSendPowerAction(handle: Long, powerAction: Int): Int
    external fun nativeKeymapListProfilesJson(handle: Long): String
    external fun nativeKeymapGetActiveJson(handle: Long): String
    external fun nativeKeymapSetActive(handle: Long, profileId: String): Int
    external fun nativeKeymapSaveProfileJson(handle: Long, profileJson: String): Int
    external fun nativeKeymapDeleteProfile(handle: Long, profileId: String): Int
    external fun nativeKeymapTriggerWidget(
        handle: Long,
        widgetId: String,
        pressed: Boolean,
        axisX: Float,
        axisY: Float,
    ): Int
    external fun nativePushClipboard(handle: Long, utf8Text: String): Int
    external fun nativePushClipboardImage(
        handle: Long,
        data: ByteArray,
        width: Int,
        height: Int,
        format: Int,
    ): Int
    external fun nativePushClipboardFiles(handle: Long, remotePathsJson: String): Int
    external fun nativeFsRequestListDir(handle: Long, remotePath: String?): Int
    external fun nativeFsPollListingJson(handle: Long): String
    external fun nativeSendFile(handle: Long, filePath: String, saveDir: String?): Int
    external fun nativeSyncPushPath(handle: Long, localPath: String, remoteSaveDir: String?): Long
    external fun nativeSyncPullPath(handle: Long, remotePath: String, localSaveDir: String?): Long
    external fun nativeSyncControlTransfer(handle: Long, transferId: Long, action: Int): Int
    external fun nativeSyncPollTransfersJson(handle: Long): String
    external fun nativeSetReceiveDir(handle: Long, saveDir: String): Int
    external fun nativeGetTelemetry(
        handle: Long,
        outInts: IntArray,
        outFloats: FloatArray,
        outBools: BooleanArray,
    ): Int
    external fun nativeGetDiagnosticsJson(handle: Long): String

    companion object {
        private const val TAG = "VeloxNativeBridge"
        private const val ERR_NOT_READY = -5
        private const val TELEMETRY_INT_COUNT = 8
        private const val TELEMETRY_FLOAT_COUNT = 8
        private const val TELEMETRY_BOOL_COUNT = 9

        const val KEY_DOMAIN_HID = 0
        const val KEY_DOMAIN_WIN_VK = 1
        const val KEY_DOMAIN_MACOS_CG = 2
        const val KEY_DOMAIN_ANDROID = 3
        const val KEY_DOMAIN_OHOS = 4

        const val IMAGE_FORMAT_RGBA8 = 0
        const val IMAGE_FORMAT_PNG = 1

        val isNativeLoaded: Boolean
        val loadError: String?

        init {
            var loaded = false
            var error: String? = null
            try {
                System.loadLibrary("vx_ffi")
                System.loadLibrary("velox_android")
                loaded = true
            } catch (t: UnsatisfiedLinkError) {
                error = t.message ?: "Failed to load libvx_ffi.so / libvelox_android.so"
                Log.e(TAG, "Native library load failed: $error", t)
            }
            isNativeLoaded = loaded
            loadError = error
        }
    }
}
