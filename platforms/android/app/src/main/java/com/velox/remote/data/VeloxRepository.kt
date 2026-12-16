package com.velox.remote.data

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.hardware.display.DisplayManager
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.CombinedVibration
import android.os.Environment
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.view.Display
import android.view.InputDevice
import android.view.Surface
import androidx.core.content.ContextCompat
import com.velox.remote.domain.model.AppThemeMode
import com.velox.remote.domain.model.ConnectionState
import com.velox.remote.domain.model.DeviceIdFormatter
import com.velox.remote.domain.model.DisplayConfiguration
import com.velox.remote.domain.model.DisplayPreset
import com.velox.remote.domain.model.FileTransferItem
import com.velox.remote.domain.model.KeymapMacroStep
import com.velox.remote.domain.model.KeymapProfile
import com.velox.remote.domain.model.KeymapWidget
import com.velox.remote.domain.model.KeymapWidgetKind
import com.velox.remote.domain.model.LocalIdentity
import com.velox.remote.domain.model.PeerCapabilities
import com.velox.remote.domain.model.PeerDevice
import com.velox.remote.domain.model.PeerOs
import com.velox.remote.domain.model.PreferredCodec
import com.velox.remote.domain.model.RemoteFsEntry
import com.velox.remote.domain.model.RemoteFsListing
import com.velox.remote.domain.model.RemoteMonitorInfo
import com.velox.remote.domain.model.RemotePowerAction
import com.velox.remote.domain.model.RouteType
import com.velox.remote.domain.model.RuntimeDiagnostics
import com.velox.remote.domain.model.StreamTelemetry
import com.velox.remote.domain.model.TouchPhysicsConfig
import com.velox.remote.domain.model.TransferControlAction
import com.velox.remote.domain.model.TransferStatus
import com.velox.remote.domain.model.UserPreferences
import com.velox.remote.domain.model.VeloxEvent
import com.velox.remote.domain.usecase.VeloxSessionGateway
import com.velox.remote.service.StreamForegroundService
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.NetworkInterface
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Single Source of Truth (MAD Data Layer) bridging [VeloxNativeBridge], [PreferencesStore],
 * Android system services (Clipboard text/image, VibratorManager, SAF, MediaStore), and
 * [StreamForegroundService].
 */
class VeloxRepository(
    private val context: Context,
    private val preferencesStore: PreferencesStore,
) : VeloxSessionGateway, VeloxNativeBridge.CallbackListener {

    private val repoScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val initialized = AtomicBoolean(false)
    private val bridge = VeloxNativeBridge(callbackListener = this)

    private val _localIdentity = MutableStateFlow(LocalIdentity())
    val localIdentity: StateFlow<LocalIdentity> = _localIdentity.asStateFlow()

    private val _telemetry = MutableStateFlow(StreamTelemetry.EMPTY)
    val telemetry: StateFlow<StreamTelemetry> = _telemetry.asStateFlow()

    private val _devices = MutableStateFlow<List<PeerDevice>>(emptyList())
    val devices: StateFlow<List<PeerDevice>> = _devices.asStateFlow()

    private val _monitors = MutableStateFlow<List<RemoteMonitorInfo>>(emptyList())
    val monitors: StateFlow<List<RemoteMonitorInfo>> = _monitors.asStateFlow()

    private val _remoteListing = MutableStateFlow(RemoteFsListing())
    val remoteListing: StateFlow<RemoteFsListing> = _remoteListing.asStateFlow()

    private val _fileTransfers = MutableStateFlow<List<FileTransferItem>>(emptyList())
    val fileTransfers: StateFlow<List<FileTransferItem>> = _fileTransfers.asStateFlow()

    private val _keymapProfiles = MutableStateFlow<List<KeymapProfile>>(emptyList())
    val keymapProfiles: StateFlow<List<KeymapProfile>> = _keymapProfiles.asStateFlow()

    private val _activeKeymapProfile = MutableStateFlow<KeymapProfile?>(null)
    val activeKeymapProfile: StateFlow<KeymapProfile?> = _activeKeymapProfile.asStateFlow()

    private val _diagnostics = MutableStateFlow(
        RuntimeDiagnostics(
            nativeLibraryLoaded = VeloxNativeBridge.isNativeLoaded,
            nativeLibraryError = VeloxNativeBridge.loadError,
        ),
    )
    val diagnostics: StateFlow<RuntimeDiagnostics> = _diagnostics.asStateFlow()

    private val _activePeerLabel = MutableStateFlow("")
    val activePeerLabel: StateFlow<String> = _activePeerLabel.asStateFlow()

    private val _localAudioMuted = MutableStateFlow(false)
    val localAudioMuted: StateFlow<Boolean> = _localAudioMuted.asStateFlow()

    private val _cursorOverlay = MutableStateFlow(CursorOverlayState())
    val cursorOverlay: StateFlow<CursorOverlayState> = _cursorOverlay.asStateFlow()

    private val _multicastLockHeld = MutableStateFlow(false)
    val multicastLockHeld: StateFlow<Boolean> = _multicastLockHeld.asStateFlow()

    private val _events = MutableSharedFlow<VeloxEvent>(
        replay = 0,
        extraBufferCapacity = 64,
        onBufferOverflow = BufferOverflow.DROP_OLDEST,
    )
    val events: SharedFlow<VeloxEvent> = _events.asSharedFlow()

    val preferences: StateFlow<UserPreferences> = preferencesStore.preferencesFlow
        .stateIn(
            scope = repoScope,
            started = SharingStarted.Eagerly,
            initialValue = UserPreferences(),
        )

    @Volatile
    private var lastSyncedClipboardText: String? = null

    @Volatile
    private var lastClipboardImageHash: Int = 0

    @Volatile
    private var receiveDirectory: File = defaultReceiveDir()

    private var telemetryLoopJob: Job? = null
    private var discoveryLoopJob: Job? = null
    private var fgsActive: Boolean = false
    private var lastConnectedState: Boolean = false

    fun initialize() {
        if (!initialized.compareAndSet(false, true)) return
        repoScope.launch {
            val prefs = preferencesStore.preferencesFlow.first()
            val savedReceiveDir = preferencesStore.receiveDirFlow.first()
            receiveDirectory = savedReceiveDir
                ?.takeIf { it.isNotBlank() }
                ?.let { File(it) }
                ?: defaultReceiveDir()
            runCatching { receiveDirectory.mkdirs() }

            val dataDir = File(context.filesDir, "velox_state").apply { mkdirs() }
            val configJson = JSONObject().apply {
                put("data_dir", dataDir.absolutePath)
                put("device_name", prefs.deviceName)
                put("os_type", "android")
                if (prefs.relayServerUrl.isNotBlank()) {
                    put("relay_addr", prefs.relayServerUrl)
                }
                put("receive_dir", receiveDirectory.absolutePath)
                put("preferred_codec", prefs.preferredCodec.wireValue)
                put("enable_mdns", prefs.enableMdnsDiscovery)
                put("enable_ipv6", prefs.preferIpv6Direct)
                put("enable_os_clipboard", false)
                put("max_bitrate_kbps", prefs.maxBitrateMbps * 1000)
            }.toString()

            val created = bridge.create(configJson)
            if (created) {
                refreshIdentitySnapshot(prefs)
                applyTouchPhysicsToNative(prefs.touchPhysics)
                bridge.setKeymapPolicy(prefs.autoSwapCmdCtrl)
                bridge.setReconnectPolicy(prefs.autoReconnect, DEFAULT_RECONNECT_MAX_MS)
                bridge.setReceiveDir(receiveDirectory.absolutePath)
                refreshKeymapsSync()
            } else {
                _events.tryEmit(
                    VeloxEvent.Error(
                        code = -5,
                        message = VeloxNativeBridge.loadError
                            ?: "Velox native engine could not initialize",
                    ),
                )
            }

            refreshDiagnostics()
            startPollingLoops()
        }
    }

    fun shutdown() {
        telemetryLoopJob?.cancel()
        discoveryLoopJob?.cancel()
        bridge.disconnect()
        bridge.destroy()
        stopForegroundServiceIfRunning()
    }

    fun updateMulticastLockState(held: Boolean) {
        _multicastLockHeld.value = held
        _diagnostics.update { it.copy(multicastLockHeld = held) }
    }

    fun emitInfoEvent(message: String) {
        if (message.isNotBlank()) {
            _events.tryEmit(VeloxEvent.Info(message, System.currentTimeMillis()))
        }
    }

    fun emitErrorEvent(message: String, code: Int = -5) {
        if (message.isNotBlank()) {
            _events.tryEmit(VeloxEvent.Error(code, message, System.currentTimeMillis()))
        }
    }

    // -------------------------------------------------------------------------
    // Identity, Peer Management & Wake-on-LAN
    // -------------------------------------------------------------------------

    suspend fun refreshVerifyPin(): String? = withContext(Dispatchers.IO) {
        val pin = bridge.refreshPin()
        if (!pin.isNullOrBlank()) {
            _localIdentity.update { it.copy(verifyPin = pin) }
            _events.tryEmit(VeloxEvent.Info("Temporary PIN rotated"))
        }
        pin
    }

    suspend fun setCustomVerifyPin(pin: String): Boolean = withContext(Dispatchers.IO) {
        val normalized = DeviceIdFormatter.normalizePin(pin)
        if (normalized.length != DeviceIdFormatter.VERIFY_PIN_LENGTH) return@withContext false
        val rc = bridge.setPin(normalized)
        if (rc == 0) {
            _localIdentity.update { it.copy(verifyPin = normalized) }
            _events.tryEmit(VeloxEvent.Info("Custom PIN saved"))
            true
        } else {
            val err = bridge.getLastError().ifBlank { "Failed to update PIN ($rc)" }
            _events.tryEmit(VeloxEvent.Error(rc, err))
            false
        }
    }

    suspend fun setDeviceTrusted(deviceId: String, trusted: Boolean): Boolean =
        withContext(Dispatchers.IO) {
            val normalized = DeviceIdFormatter.normalizeDeviceId(deviceId)
            val rc = bridge.trustDevice(normalized, trusted)
            if (rc == 0) {
                _devices.update { list ->
                    list.map { peer ->
                        if (peer.deviceId == normalized) peer.copy(trusted = trusted) else peer
                    }
                }
                _events.tryEmit(
                    VeloxEvent.Info(
                        if (trusted) "Device marked as trusted" else "Trust revoked for device",
                    ),
                )
                true
            } else {
                false
            }
        }

    fun removeLocalDeviceFromList(deviceId: String) {
        val normalized = DeviceIdFormatter.normalizeDeviceId(deviceId)
        _devices.update { list -> list.filterNot { it.deviceId == normalized } }
    }

    suspend fun sendWol(
        macAddress: String,
        broadcastAddr: String? = null,
        viaRelayPeerId: String? = null,
    ): Boolean = withContext(Dispatchers.IO) {
        val cleanMac = macAddress.trim()
        if (cleanMac.isEmpty()) return@withContext false
        val rc = bridge.sendWol(cleanMac, broadcastAddr, viaRelayPeerId)
        if (rc != 0) {
            val err = bridge.getLastError().ifBlank { "Wake-on-LAN failed (code $rc)" }
            _events.tryEmit(VeloxEvent.Error(rc, err))
            false
        } else {
            true
        }
    }

    suspend fun sendPowerAction(action: RemotePowerAction): Boolean = withContext(Dispatchers.IO) {
        val rc = bridge.sendPowerAction(action.nativeCode)
        if (rc != 0) {
            val err = bridge.getLastError().ifBlank { "Power command failed (code $rc)" }
            _events.tryEmit(VeloxEvent.Error(rc, err))
            false
        } else {
            true
        }
    }

    // -------------------------------------------------------------------------
    // Session Lifecycle (VeloxSessionGateway)
    // -------------------------------------------------------------------------

    override suspend fun connect(
        peerTarget: String,
        verifyPin: String,
        displayName: String?,
    ): Int = withContext(Dispatchers.IO) {
        if (!bridge.isReady) {
            val msg = VeloxNativeBridge.loadError ?: "Native engine not initialized"
            _events.tryEmit(VeloxEvent.Error(-5, msg))
            return@withContext -5
        }
        val label = displayName?.takeIf { it.isNotBlank() } ?: peerTarget
        _activePeerLabel.value = label
        _telemetry.update { it.copy(connectionState = ConnectionState.CONNECTING) }
        startForegroundService(label)

        applySessionNegotiationPolicies()

        val rc = bridge.connect(peerTarget, verifyPin)
        if (rc != 0) {
            val err = bridge.getLastError().ifBlank { "Unable to reach $label (code $rc)" }
            _telemetry.update { it.copy(connectionState = ConnectionState.DISCONNECTED) }
            stopForegroundServiceIfRunning()
            _events.tryEmit(VeloxEvent.Error(rc, err))
        } else {
            applyTouchPhysicsToNative(preferences.value.touchPhysics)
            refreshKeymapsSync()
        }
        rc
    }

    override suspend fun startLoopback(width: Int, height: Int, refreshHz: Int): Int =
        withContext(Dispatchers.IO) {
            if (!bridge.isReady) {
                val msg = VeloxNativeBridge.loadError ?: "Native engine not initialized"
                _events.tryEmit(VeloxEvent.Error(-5, msg))
                return@withContext -5
            }
            _activePeerLabel.value = "Local Loopback (${width}x${height}@${refreshHz}Hz)"
            _telemetry.update { it.copy(connectionState = ConnectionState.CONNECTING) }
            startForegroundService("Local Loopback")

            applySessionNegotiationPolicies()

            val rc = bridge.startLoopback(width, height, refreshHz)
            if (rc != 0) {
                val err = bridge.getLastError().ifBlank { "Loopback failed (code $rc)" }
                _telemetry.update { it.copy(connectionState = ConnectionState.DISCONNECTED) }
                stopForegroundServiceIfRunning()
                _events.tryEmit(VeloxEvent.Error(rc, err))
            } else {
                applyTouchPhysicsToNative(preferences.value.touchPhysics)
                refreshKeymapsSync()
            }
            rc
        }

    suspend fun toggleHostService(enable: Boolean): Boolean = withContext(Dispatchers.IO) {
        if (!bridge.isReady) return@withContext false
        val port = preferences.value.hostListenPort
        val rc = if (enable) bridge.startHost(port) else bridge.stopHost()
        if (rc == 0) {
            _localIdentity.update { it.copy(hostRunning = enable, listenPort = port) }
            _events.tryEmit(
                VeloxEvent.Info(
                    if (enable) "Host listener active on UDP :$port" else "Host listener stopped",
                ),
            )
            true
        } else {
            val err = bridge.getLastError().ifBlank { "Failed to update host state (code $rc)" }
            _events.tryEmit(VeloxEvent.Error(rc, err))
            false
        }
    }

    override suspend fun disconnect(): Int = withContext(Dispatchers.IO) {
        val rc = bridge.disconnect()
        _telemetry.value = StreamTelemetry.EMPTY
        _monitors.value = emptyList()
        _remoteListing.value = RemoteFsListing()
        _activePeerLabel.value = ""
        _cursorOverlay.value = CursorOverlayState()
        lastConnectedState = false
        stopForegroundServiceIfRunning()
        rc
    }

    override fun configureDisplay(config: DisplayConfiguration): Int {
        // Android AMediaCodec HW surface operates strictly in 4:2:0 (P2-14 defensive clamp)
        val effectiveYuv444 = false
        val rc = bridge.configureDisplay(
            monitorIdx = config.monitorIndex,
            width = config.resolvedWidth,
            height = config.resolvedHeight,
            refreshHz = config.resolvedHz,
            virtualDisplay = config.virtualDisplay,
            privacyBlank = config.privacyBlank,
            yuv444 = effectiveYuv444,
            hdr = config.hdr,
        )
        if (rc == 0) {
            _telemetry.update {
                it.copy(
                    activeMonitor = config.monitorIndex,
                    remoteWidth = config.resolvedWidth,
                    remoteHeight = config.resolvedHeight,
                    remoteHz = config.resolvedHz,
                    virtualDisplayOn = config.virtualDisplay,
                    privacyBlankOn = config.privacyBlank,
                    yuv444On = effectiveYuv444,
                    hdrOn = config.hdr,
                )
            }
        }
        return rc
    }

    fun configureAudio(muteHostSpeakers: Boolean, enableMicPassthrough: Boolean): Int {
        val rc = bridge.configureAudio(muteHostSpeakers, enableMicPassthrough)
        if (rc == 0) {
            _telemetry.update {
                it.copy(
                    hostAudioMuted = muteHostSpeakers,
                    micPassthroughOn = enableMicPassthrough,
                )
            }
        }
        return rc
    }

    fun setLocalAudioMuted(muted: Boolean) {
        _localAudioMuted.value = muted
        bridge.setLocalAudioMuted(muted)
    }

    fun toggleLocalAudioMute() {
        setLocalAudioMuted(!_localAudioMuted.value)
    }

    fun requestKeyframe(): Int = bridge.requestKeyframe()

    // -------------------------------------------------------------------------
    // Surface, Raw Input, Cross-OS Keymap, IME Text, Stylus & Gyroscope
    // -------------------------------------------------------------------------

    fun attachSurface(surface: Surface, targetRefreshHz: Float): Int =
        bridge.setSurface(surface, targetRefreshHz)

    /** Synchronously drains AMediaCodec and detaches ANativeWindow before surfaceDestroyed returns. */
    fun detachSurfaceSync() {
        bridge.clearSurface()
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
    ): Int = bridge.feedTouch(touchMode, pointerId, phase, x, y, viewW, viewH, timestampMs)

    fun tickTouchInertia(timestampMs: Long): Int = bridge.tickTouchInertia(timestampMs)

    fun sendPointer(
        x: Float,
        y: Float,
        buttonMask: Int,
        wheelX: Float,
        wheelY: Float,
        isRelative: Boolean,
    ): Int = bridge.sendPointer(x, y, buttonMask, wheelX, wheelY, isRelative)

    fun sendKeyboard(keyCode: Int, modifiers: Int, pressed: Boolean): Int =
        bridge.sendKeyboard(keyCode, modifiers, pressed)

    fun sendKeyboardEx(
        keyCode: Int,
        modifiers: Int,
        pressed: Boolean,
        keyDomain: Int = VeloxNativeBridge.KEY_DOMAIN_ANDROID,
    ): Int = bridge.sendKeyboardEx(keyDomain, keyCode, modifiers, pressed)

    fun sendText(utf8Text: String): Int {
        if (utf8Text.isEmpty()) return 0
        return bridge.sendText(utf8Text)
    }

    fun sendComboKeys(keyCodes: IntArray, modifiers: Int): Int =
        bridge.sendComboKeys(keyCodes, modifiers)

    fun sendGamepad(
        padId: Int,
        buttons: Int,
        lx: Float,
        ly: Float,
        rx: Float,
        ry: Float,
        lt: Float,
        rt: Float,
    ): Int = bridge.sendGamepad(padId, buttons, lx, ly, rx, ry, lt, rt)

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
    ): Int = bridge.sendPen(normX, normY, pressure, tiltX, tiltY, twist, buttons, phase, isEraser)

    fun feedGyro(
        pitchRate: Float,
        yawRate: Float,
        rollRate: Float,
        dtSec: Float,
        mode: Int,
    ): Int = bridge.feedGyro(pitchRate, yawRate, rollRate, dtSec, mode)

    // -------------------------------------------------------------------------
    // Custom Virtual Keymap Engine (`vx_keymap_*`)
    // -------------------------------------------------------------------------

    fun refreshKeymaps() {
        repoScope.launch { refreshKeymapsSync() }
    }

    private fun refreshKeymapsSync() {
        if (!bridge.isReady) return
        val profiles = parseKeymapProfilesJson(bridge.keymapListProfilesJson())
        if (profiles.isNotEmpty()) {
            _keymapProfiles.value = profiles
        }
        val active = parseKeymapProfileObject(bridge.keymapGetActiveJson())
            ?: profiles.firstOrNull()
        _activeKeymapProfile.value = active
    }

    fun setActiveKeymapProfile(profileId: String) {
        repoScope.launch {
            if (bridge.keymapSetActive(profileId) == 0) {
                refreshKeymapsSync()
            }
        }
    }

    fun saveKeymapProfile(profile: KeymapProfile, onDone: ((Boolean) -> Unit)? = null) {
        repoScope.launch {
            val json = serializeKeymapProfile(profile)
            val rc = bridge.keymapSaveProfileJson(json)
            if (rc == 0) {
                bridge.keymapSetActive(profile.id)
                refreshKeymapsSync()
                onDone?.invoke(true)
            } else {
                val err = bridge.getLastError().ifBlank { "Unable to save keymap ($rc)" }
                _events.tryEmit(VeloxEvent.Error(rc, err))
                onDone?.invoke(false)
            }
        }
    }

    fun deleteOrResetKeymapProfile(profileId: String) {
        repoScope.launch {
            if (bridge.keymapDeleteProfile(profileId) == 0) {
                refreshKeymapsSync()
            }
        }
    }

    fun triggerKeymapWidget(
        widgetId: String,
        pressed: Boolean,
        axisX: Float = 0f,
        axisY: Float = 0f,
    ): Int = bridge.keymapTriggerWidget(widgetId, pressed, axisX, axisY)

    // -------------------------------------------------------------------------
    // Rich Clipboard (Text + PNG Image + Files) & Bidirectional File Explorer
    // -------------------------------------------------------------------------

    fun pushLocalClipboard(): Boolean {
        val cm = context.getSystemService(ClipboardManager::class.java) ?: return false
        val clip = cm.primaryClip?.takeIf { it.itemCount > 0 } ?: return false
        val item = clip.getItemAt(0)

        // Check if clipboard holds an image URI first
        val uri = item.uri
        if (uri != null) {
            val mime = context.contentResolver.getType(uri).orEmpty()
            if (mime.startsWith("image/")) {
                repoScope.launch { pushImageUriToClipboard(uri) }
                return true
            }
        }

        val text = item.coerceToText(context)?.toString()?.takeIf { it.isNotEmpty() }
            ?: return false
        lastSyncedClipboardText = text
        val rc = bridge.pushClipboard(text)
        if (rc == 0) {
            _events.tryEmit(VeloxEvent.Info("Clipboard synced to host"))
            return true
        }
        return false
    }

    private fun pushImageUriToClipboard(uri: Uri) {
        runCatching {
            val bitmap = context.contentResolver.openInputStream(uri)?.use { stream ->
                BitmapFactory.decodeStream(stream)
            } ?: return@runCatching
            val baos = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, baos)
            val pngBytes = baos.toByteArray()
            val w = bitmap.width
            val h = bitmap.height
            bitmap.recycle()
            lastClipboardImageHash = pngBytes.contentHashCode()
            val rc = bridge.pushClipboardImage(
                pngBytes,
                w,
                h,
                VeloxNativeBridge.IMAGE_FORMAT_PNG,
            )
            if (rc == 0) {
                _events.tryEmit(VeloxEvent.Info("Image clipboard synced to host"))
            }
        }
    }

    fun requestRemoteListDir(remotePath: String) {
        repoScope.launch {
            if (!bridge.isReady) return@launch
            bridge.fsRequestListDir(remotePath)
        }
    }

    fun pushLocalPath(localPath: String, remoteSaveDir: String? = null) {
        repoScope.launch {
            if (!bridge.isReady) return@launch
            startForegroundService(_activePeerLabel.value.ifBlank { "File Transfer" })
            val result = bridge.syncPushPath(localPath, remoteSaveDir?.takeIf { it.isNotBlank() })
            if (result < 0L) {
                val err = bridge.getLastError().ifBlank { "Upload failed (code $result)" }
                _events.tryEmit(VeloxEvent.Error(result.toInt(), err))
            } else {
                refreshTransfersNow()
            }
        }
    }

    fun pullRemotePath(remotePath: String, localSaveDir: String? = null) {
        repoScope.launch {
            if (!bridge.isReady) return@launch
            startForegroundService(_activePeerLabel.value.ifBlank { "File Transfer" })
            val destDir = localSaveDir?.takeIf { it.isNotBlank() } ?: receiveDirectory.absolutePath
            runCatching { File(destDir).mkdirs() }
            val result = bridge.syncPullPath(remotePath, destDir)
            if (result < 0L) {
                val err = bridge.getLastError().ifBlank { "Download failed (code $result)" }
                _events.tryEmit(VeloxEvent.Error(result.toInt(), err))
            } else {
                refreshTransfersNow()
            }
        }
    }

    fun controlTransfer(transferId: Long, action: TransferControlAction) {
        repoScope.launch {
            if (!bridge.isReady || transferId <= 0L) return@launch
            bridge.syncControlTransfer(transferId, action.nativeCode)
            refreshTransfersNow()
        }
    }

    fun sendDocumentUri(uri: Uri, remoteSaveDir: String? = null) {
        repoScope.launch {
            val (displayName, sizeBytes) = resolveDocumentMeta(uri)
            val stagedFile = stageDocumentToCache(uri, displayName)
            if (stagedFile == null) {
                _events.tryEmit(VeloxEvent.Error(-4, "Unable to read selected document"))
                return@launch
            }
            startForegroundService(_activePeerLabel.value.ifBlank { "File Transfer" })

            val transferId = bridge.syncPushPath(
                stagedFile.absolutePath,
                remoteSaveDir?.takeIf { it.isNotBlank() },
            )
            if (transferId >= 1L) {
                refreshTransfersNow()
                return@launch
            }

            // Legacy fallback if syncPushPath returned an error
            val fallbackId = UUID.randomUUID().toString()
            val finalSize = if (sizeBytes > 0L) sizeBytes else stagedFile.length()
            val pendingItem = FileTransferItem(
                id = fallbackId,
                filename = displayName,
                path = stagedFile.absolutePath,
                bytes = finalSize,
                isUpload = true,
                progress = 0.01f,
                speedMbps = 0f,
                blake3Verified = false,
                completed = false,
                status = TransferStatus.RUNNING,
                timestampMs = System.currentTimeMillis(),
            )
            _fileTransfers.update { listOf(pendingItem) + it }

            val rc = bridge.sendFile(stagedFile.absolutePath, remoteSaveDir)
            if (rc != 0) {
                val err = bridge.getLastError().ifBlank { "File transfer failed (code $rc)" }
                _fileTransfers.update { items ->
                    items.map {
                        if (it.id == fallbackId) {
                            it.copy(
                                completed = true,
                                status = TransferStatus.FAILED,
                                errorMessage = err,
                            )
                        } else {
                            it
                        }
                    }
                }
                _events.tryEmit(VeloxEvent.Error(rc, err))
            }
        }
    }

    suspend fun updateReceiveDirectory(path: String): Boolean = withContext(Dispatchers.IO) {
        val target = File(path)
        runCatching { target.mkdirs() }
        receiveDirectory = target
        preferencesStore.setReceiveDirPath(target.absolutePath)
        val rc = bridge.setReceiveDir(target.absolutePath)
        _diagnostics.update { it.copy(receiveDirPath = target.absolutePath) }
        rc == 0
    }

    fun getReceiveDirectoryPath(): String = receiveDirectory.absolutePath

    // -------------------------------------------------------------------------
    // Preferences Updates
    // -------------------------------------------------------------------------

    suspend fun updateDeviceName(name: String) {
        preferencesStore.setDeviceName(name)
        _localIdentity.update { it.copy(deviceName = name.trim()) }
    }

    suspend fun updateAutoHidePin(enabled: Boolean) = preferencesStore.setAutoHidePin(enabled)

    suspend fun updateThemeMode(mode: AppThemeMode) = preferencesStore.setThemeMode(mode)

    suspend fun updatePinMiniTelemetry(enabled: Boolean) =
        preferencesStore.setPinMiniTelemetry(enabled)

    suspend fun updateHudIdleOpacity(opacity: Float) =
        preferencesStore.setHudIdleOpacity(opacity)

    suspend fun updatePreferredCodec(codec: PreferredCodec) =
        preferencesStore.setPreferredCodec(codec)

    suspend fun updateDefaultPreset(preset: DisplayPreset) =
        preferencesStore.setDefaultPreset(preset)

    suspend fun updateMaxBitrateMbps(mbps: Int) = preferencesStore.setMaxBitrateMbps(mbps)

    suspend fun updateDefaultYuv444(enabled: Boolean) = preferencesStore.setDefaultYuv444(enabled)

    suspend fun updateDefaultHdr(enabled: Boolean) = preferencesStore.setDefaultHdr(enabled)

    suspend fun updateHostListenPort(port: Int) {
        preferencesStore.setHostListenPort(port)
        _localIdentity.update { it.copy(listenPort = port.coerceIn(1024, 65535)) }
    }

    suspend fun updateRelayServerUrl(url: String) {
        preferencesStore.setRelayServerUrl(url)
        withContext(Dispatchers.IO) {
            bridge.setRelayServer(url.trim().ifEmpty { null })
        }
    }

    suspend fun updatePreferIpv6Direct(enabled: Boolean) =
        preferencesStore.setPreferIpv6Direct(enabled)

    suspend fun updateEnableMdnsDiscovery(enabled: Boolean) =
        preferencesStore.setEnableMdnsDiscovery(enabled)

    suspend fun updateAutoSwapCmdCtrl(enabled: Boolean) {
        preferencesStore.setAutoSwapCmdCtrl(enabled)
        withContext(Dispatchers.IO) {
            bridge.setKeymapPolicy(enabled)
        }
    }

    suspend fun updateAutoMatchResolution(enabled: Boolean) {
        preferencesStore.setAutoMatchResolution(enabled)
        withContext(Dispatchers.IO) {
            applySessionNegotiationPolicies()
        }
    }

    suspend fun updateAutoReconnect(enabled: Boolean) {
        preferencesStore.setAutoReconnect(enabled)
        withContext(Dispatchers.IO) {
            bridge.setReconnectPolicy(enabled, DEFAULT_RECONNECT_MAX_MS)
        }
    }

    suspend fun updateAutoPointerLock(enabled: Boolean) {
        preferencesStore.setAutoPointerLock(enabled)
    }

    suspend fun updateTouchPhysics(config: TouchPhysicsConfig) {
        preferencesStore.setTouchPhysics(config)
        withContext(Dispatchers.IO) {
            applyTouchPhysicsToNative(config)
        }
    }

    fun refreshDiagnostics() {
        repoScope.launch {
            val nativeJson = runCatching { JSONObject(bridge.getDiagnosticsJson()) }
                .getOrElse { JSONObject() }
            val decoderJson = nativeJson.optJSONObject("decoder")
            val audioJson = nativeJson.optJSONObject("audio")

            val codecCaps = queryDeviceCodecCapabilities()
            val (maxHz, seamlessSupported) = queryDisplayCapabilities()
            val pm = context.packageManager
            val micGranted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED
            val pipSupported = pm.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
            val aaudioLowLatency = pm.hasSystemFeature(PackageManager.FEATURE_AUDIO_LOW_LATENCY)

            val decoderMime = decoderJson?.optString("mime").orEmpty()
            val decoderActive = decoderJson?.optBoolean("codec_active", false) ?: false
            val surfaceAttached = decoderJson?.optBoolean("surface_attached", false) ?: false
            val lowLatencyKey = decoderJson?.optBoolean("low_latency_key", false) ?: false
            val vendorLowLatency = decoderJson?.optBoolean("vendor_low_latency", false) ?: false
            val lastDecodeMs = decoderJson?.optDouble("last_decode_ms", 0.0)?.toFloat() ?: 0f
            val decodedFrames = decoderJson?.optLong("decoded_frames", 0L) ?: 0L
            val droppedFrames = decoderJson?.optLong("dropped_frames", 0L) ?: 0L

            val perfMode = audioJson?.optString("playback_performance_mode").orEmpty().ifBlank { "NONE" }
            val sharingMode = audioJson?.optString("playback_sharing_mode").orEmpty().ifBlank { "SHARED" }
            val framesPerBurst = audioJson?.optInt("frames_per_burst", 0) ?: 0
            val underruns = audioJson?.optInt("playback_underruns", 0) ?: 0
            val audioActive = audioJson?.optBoolean("playback_active", false) ?: false

            val nativeDecoderName = when {
                decoderActive && decoderMime.isNotBlank() -> "$decoderMime (${codecCaps.preferredDecoderName})"
                else -> codecCaps.preferredDecoderName
            }
            val nativeAaudioStatus = when {
                audioActive -> "Active · $perfMode / $sharingMode (${framesPerBurst}f burst)"
                aaudioLowLatency -> "AAudio Low-Latency Ready"
                else -> "AAudio Standard Path"
            }

            _diagnostics.value = RuntimeDiagnostics(
                nativeLibraryLoaded = VeloxNativeBridge.isNativeLoaded,
                nativeLibraryError = VeloxNativeBridge.loadError,
                activeDecoderName = nativeDecoderName,
                decoderMime = decoderMime,
                decoderCodecActive = decoderActive,
                decoderSurfaceAttached = surfaceAttached,
                lowLatencyDecoderSupported = lowLatencyKey || codecCaps.lowLatencySupported,
                vendorLowLatencyActive = vendorLowLatency,
                lastDecodeMs = lastDecodeMs,
                decodedFrames = decodedFrames,
                droppedFrames = droppedFrames,
                hevcSupported = codecCaps.hevcSupported,
                av1Supported = codecCaps.av1Supported,
                displayMaxHz = maxHz,
                displaySupportsSeamlessRefresh = seamlessSupported,
                aaudioStatus = nativeAaudioStatus,
                aaudioPerformanceMode = perfMode,
                aaudioSharingMode = sharingMode,
                aaudioFramesPerBurst = framesPerBurst,
                aaudioUnderruns = underruns,
                aaudioLowLatencyCapable = aaudioLowLatency,
                pipSupported = pipSupported,
                multicastLockHeld = _multicastLockHeld.value,
                micPermissionGranted = micGranted,
                receiveDirPath = receiveDirectory.absolutePath,
            )
        }
    }

    // -------------------------------------------------------------------------
    // VeloxNativeBridge.CallbackListener (Non-blocking off Rust threads)
    // -------------------------------------------------------------------------

    override fun onClipboardText(utf8Text: String) {
        if (utf8Text.isEmpty() || utf8Text == lastSyncedClipboardText) return
        lastSyncedClipboardText = utf8Text
        _events.tryEmit(VeloxEvent.ClipboardReceived(utf8Text))
        repoScope.launch(Dispatchers.Main.immediate) {
            runCatching {
                val cm = context.getSystemService(ClipboardManager::class.java)
                cm?.setPrimaryClip(ClipData.newPlainText("Velox Remote", utf8Text))
            }
        }
    }

    override fun onClipboardImage(data: ByteArray, width: Int, height: Int, format: Int) {
        if (data.isEmpty()) return
        val hash = data.contentHashCode()
        if (hash == lastClipboardImageHash) return
        lastClipboardImageHash = hash

        repoScope.launch {
            val pngBytes = when (format) {
                VeloxNativeBridge.IMAGE_FORMAT_PNG -> data
                VeloxNativeBridge.IMAGE_FORMAT_RGBA8 -> {
                    if (width <= 0 || height <= 0 || data.size < width * height * 4) return@launch
                    val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    bmp.copyPixelsFromBuffer(ByteBuffer.wrap(data))
                    val baos = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.PNG, 100, baos)
                    bmp.recycle()
                    baos.toByteArray()
                }
                else -> return@launch
            }

            val uri = insertClipboardImageIntoMediaStore(pngBytes) ?: return@launch
            _events.tryEmit(VeloxEvent.ClipboardImageReceived(width, height))
            withContext(Dispatchers.Main.immediate) {
                runCatching {
                    val cm = context.getSystemService(ClipboardManager::class.java)
                    cm?.setPrimaryClip(
                        ClipData.newUri(context.contentResolver, "Velox Remote Image", uri),
                    )
                }
            }
        }
    }

    override fun onClipboardFiles(pathsJson: String) {
        val paths = runCatching {
            val arr = JSONArray(pathsJson)
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    val p = arr.optString(i)
                    if (p.isNotBlank()) add(p)
                }
            }
        }.getOrDefault(emptyList())
        if (paths.isNotEmpty()) {
            _events.tryEmit(VeloxEvent.ClipboardFilesReceived(paths))
        }
    }

    override fun onRumble(gamepadId: Int, lowFreq: Float, highFreq: Float, durationMs: Int) {
        _events.tryEmit(VeloxEvent.RumbleRequested(gamepadId, lowFreq, highFreq, durationMs))
        triggerDualMotorRumble(lowFreq, highFreq, durationMs)
    }

    override fun onCursorUpdate(state: CursorOverlayState) {
        _cursorOverlay.value = state
    }

    // -------------------------------------------------------------------------
    // Internal Polling, Capabilities & JSON Parsers
    // -------------------------------------------------------------------------

    private fun applySessionNegotiationPolicies() {
        val prefs = preferences.value
        val dm = context.resources.displayMetrics
        val (maxHz, _) = queryDisplayCapabilities()
        val codecCaps = queryDeviceCodecCapabilities()

        // Android HW AMediaCodec outputs 4:2:0 surface buffers — strictly pass supportsYuv444 = false
        bridge.setCapabilities(
            nativeWidth = dm.widthPixels.coerceAtLeast(1280),
            nativeHeight = dm.heightPixels.coerceAtLeast(720),
            nativeHz = maxHz.coerceIn(30, 240),
            supportsYuv444 = false,
            supportsAv1 = codecCaps.av1Supported,
            supportsHdr = prefs.defaultHdr,
            autoMatchResolution = prefs.autoMatchResolution,
            viewOnly = false,
        )
        bridge.setKeymapPolicy(prefs.autoSwapCmdCtrl)
        bridge.setReconnectPolicy(prefs.autoReconnect, DEFAULT_RECONNECT_MAX_MS)
    }

    private fun applyTouchPhysicsToNative(config: TouchPhysicsConfig) {
        bridge.setTouchConfig(
            sensitivity = config.sensitivity,
            scrollSpeed = config.scrollSpeed,
            inertiaDecay = config.toRustDecayRate(),
            naturalScroll = config.naturalScroll,
            tapToClick = config.tapToClick,
        )
    }

    private fun refreshIdentitySnapshot(prefs: UserPreferences) {
        val identityPair = bridge.getLocalIdentity()
        val (ipv4, ipv6) = detectLocalIpAddresses()
        _localIdentity.value = LocalIdentity(
            deviceId = identityPair?.first.orEmpty(),
            verifyPin = identityPair?.second.orEmpty(),
            deviceName = prefs.deviceName,
            hostRunning = false,
            listenPort = prefs.hostListenPort,
            localIpv4 = ipv4,
            localIpv6 = ipv6,
        )
    }

    private fun startPollingLoops() {
        telemetryLoopJob?.cancel()
        telemetryLoopJob = repoScope.launch {
            while (isActive) {
                if (bridge.isReady) {
                    val snapshot = bridge.getTelemetry()
                    if (snapshot != null) {
                        _telemetry.value = snapshot
                        val nowConnected = snapshot.connectionState.isConnected
                        if (nowConnected && !lastConnectedState) {
                            // Freshly connected: request remote filesystem root automatically
                            bridge.fsRequestListDir("")
                        }
                        lastConnectedState = nowConnected
                        syncForegroundServiceState(snapshot)
                    }
                    processEventsJson(bridge.pollEventsJson())
                    refreshTransfersNow()
                    if (_telemetry.value.connectionState.isConnected) {
                        val monList = parseMonitorsJson(bridge.pollMonitorsJson())
                        if (monList.isNotEmpty() || _monitors.value.isNotEmpty()) {
                            _monitors.value = monList
                        }
                        parseRemoteListingJson(bridge.fsPollListingJson())?.let { listing ->
                            if (listing.reqId != _remoteListing.value.reqId ||
                                listing.path != _remoteListing.value.path ||
                                listing.entries != _remoteListing.value.entries
                            ) {
                                _remoteListing.value = listing
                            }
                        }
                    }
                }
                delay(TELEMETRY_POLL_INTERVAL_MS)
            }
        }

        discoveryLoopJob?.cancel()
        discoveryLoopJob = repoScope.launch {
            while (isActive) {
                if (bridge.isReady) {
                    val parsed = parseDevicesJson(bridge.pollDevicesJson())
                    _devices.value = parsed
                }
                delay(DISCOVERY_POLL_INTERVAL_MS)
            }
        }
    }

    private fun refreshTransfersNow() {
        val parsed = parseTransfersJson(bridge.syncPollTransfersJson())
        if (parsed.isNotEmpty()) {
            _fileTransfers.value = parsed
        }
    }

    private fun syncForegroundServiceState(snapshot: StreamTelemetry) {
        val hasTransfer = _fileTransfers.value.any { it.status.isActive }
        val shouldRun = snapshot.connectionState.isActiveOrConnecting || hasTransfer
        if (shouldRun && !fgsActive) {
            startForegroundService(_activePeerLabel.value)
        } else if (!shouldRun && fgsActive) {
            stopForegroundServiceIfRunning()
        }
    }

    private fun startForegroundService(peerName: String) {
        fgsActive = true
        runCatching { StreamForegroundService.start(context, peerName) }
    }

    private fun stopForegroundServiceIfRunning() {
        if (!fgsActive) return
        fgsActive = false
        runCatching { StreamForegroundService.stop(context) }
    }

    private fun insertClipboardImageIntoMediaStore(pngBytes: ByteArray): Uri? {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, "VeloxClip_${System.currentTimeMillis()}.png")
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(
                MediaStore.Images.Media.RELATIVE_PATH,
                "${Environment.DIRECTORY_PICTURES}/VeloxRemote",
            )
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return null
        return try {
            resolver.openOutputStream(uri)?.use { it.write(pngBytes) } ?: return null
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            uri
        } catch (t: Throwable) {
            runCatching { resolver.delete(uri, null, null) }
            null
        }
    }

    private fun parseDevicesJson(rawJson: String): List<PeerDevice> {
        if (rawJson.isBlank() || rawJson == "[]") return emptyList()
        return runCatching {
            val array = JSONArray(rawJson)
            buildList(array.length()) {
                for (i in 0 until array.length()) {
                    val obj = array.optJSONObject(i) ?: continue
                    val capObj = obj.optJSONObject("capabilities")
                    val addrArr = obj.optJSONArray("addresses")
                    val addresses = buildList {
                        if (addrArr != null) {
                            for (a in 0 until addrArr.length()) {
                                val ep = addrArr.optString(a)
                                if (ep.isNotBlank()) add(ep)
                            }
                        }
                    }
                    val macArr = obj.optJSONArray("mac_addrs")
                    val macAddresses = buildList {
                        if (macArr != null) {
                            for (m in 0 until macArr.length()) {
                                val mac = macArr.optString(m)
                                if (mac.isNotBlank()) add(mac)
                            }
                        }
                    }
                    val osRaw = obj.optString("os", "unknown")
                    val deviceId = obj.optString("device_id")
                    add(
                        PeerDevice(
                            deviceId = deviceId,
                            displayId = obj.optString("display_id")
                                .ifBlank { DeviceIdFormatter.formatGrouped(deviceId) },
                            name = obj.optString("name", "Velox Host"),
                            os = PeerOs.fromWire(osRaw),
                            osRaw = osRaw,
                            addresses = addresses,
                            port = obj.optInt("port", 47989),
                            routeHint = RouteType.fromWire(obj.optString("route_hint")),
                            online = obj.optBoolean("online", false),
                            trusted = obj.optBoolean("trusted", false),
                            capabilities = PeerCapabilities(
                                maxWidth = capObj?.optInt("max_width", 3840) ?: 3840,
                                maxHeight = capObj?.optInt("max_height", 2160) ?: 2160,
                                maxHz = capObj?.optInt("max_hz", 120) ?: 120,
                                hevc = capObj?.optBoolean("hevc", true) ?: true,
                                av1 = capObj?.optBoolean("av1", false) ?: false,
                                yuv444 = capObj?.optBoolean("yuv444", false) ?: false,
                                hdr = capObj?.optBoolean("hdr", false) ?: false,
                            ),
                            macAddresses = macAddresses,
                            rttMs = if (obj.has("rtt_ms") && !obj.isNull("rtt_ms")) {
                                obj.optDouble("rtt_ms").toFloat()
                            } else {
                                null
                            },
                            lastSeenUnixMs = obj.optLong("last_seen_unix_ms", 0L),
                        ),
                    )
                }
            }
        }.getOrElse {
            Log.w(TAG, "Failed to parse pollDevicesJson: ${it.message}")
            emptyList()
        }
    }

    private fun parseMonitorsJson(rawJson: String): List<RemoteMonitorInfo> {
        if (rawJson.isBlank() || rawJson == "[]") return emptyList()
        return runCatching {
            val arr = JSONArray(rawJson)
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    add(
                        RemoteMonitorInfo(
                            index = o.optInt("index", i),
                            id = o.optString("id", "$i"),
                            name = o.optString("name", "Display ${i + 1}"),
                            width = o.optInt("width", 1920),
                            height = o.optInt("height", 1080),
                            hz = o.optInt("hz", 60),
                            isPrimary = o.optBoolean("is_primary", i == 0),
                            isVirtual = o.optBoolean("is_virtual", false),
                        ),
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    private fun parseRemoteListingJson(rawJson: String): RemoteFsListing? {
        if (rawJson.isBlank() || rawJson == "{}") return null
        return runCatching {
            val obj = JSONObject(rawJson)
            if (!obj.has("entries") && !obj.has("path") && !obj.has("error")) return null
            val arr = obj.optJSONArray("entries")
            val entries = buildList {
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val e = arr.optJSONObject(i) ?: continue
                        add(
                            RemoteFsEntry(
                                name = e.optString("name"),
                                path = e.optString("path"),
                                isDir = e.optBoolean("is_dir", false),
                                sizeBytes = e.optLong("size_bytes", 0L),
                                modifiedUnixMs = e.optLong("modified_unix_ms", 0L),
                            ),
                        )
                    }
                }
            }
            RemoteFsListing(
                reqId = obj.optLong("req_id", 0L),
                path = obj.optString("path", ""),
                parent = if (obj.isNull("parent")) null else obj.optString("parent").takeIf { it.isNotEmpty() },
                entries = entries,
                error = if (obj.isNull("error")) null else obj.optString("error").takeIf { it.isNotEmpty() },
            )
        }.getOrNull()
    }

    private fun parseTransfersJson(rawJson: String): List<FileTransferItem> {
        if (rawJson.isBlank() || rawJson == "[]") return emptyList()
        return runCatching {
            val arr = JSONArray(rawJson)
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val transferId = o.optLong("transfer_id", 0L)
                    val direction = o.optString("direction", "push")
                    val status = TransferStatus.fromWire(o.optString("state"))
                    val blake3Hex = if (o.isNull("blake3_hex")) null else o.optString("blake3_hex").takeIf { it.isNotBlank() }
                    val error = if (o.isNull("error")) null else o.optString("error").takeIf { it.isNotBlank() }
                    add(
                        FileTransferItem(
                            id = "vx_$transferId",
                            transferId = transferId,
                            filename = o.optString("name", "transfer"),
                            path = o.optString("local_path", ""),
                            remotePath = o.optString("remote_path", ""),
                            isDir = o.optBoolean("is_dir", false),
                            bytes = o.optLong("total_bytes", 0L),
                            bytesDone = o.optLong("bytes_done", 0L),
                            filesDone = o.optLong("files_done", 0L),
                            totalFiles = o.optLong("total_files", 0L),
                            isUpload = direction == "push",
                            progress = o.optDouble("progress", 0.0).toFloat().coerceIn(0f, 1f),
                            speedMbps = o.optDouble("mbps", 0.0).toFloat().coerceAtLeast(0f),
                            blake3Verified = status == TransferStatus.COMPLETED && (blake3Hex != null || error == null),
                            completed = status.isTerminal,
                            status = status,
                            blake3Hex = blake3Hex,
                            errorMessage = error,
                        ),
                    )
                }
            }.sortedByDescending { it.transferId }
        }.getOrDefault(emptyList())
    }

    private fun parseKeymapProfilesJson(rawJson: String): List<KeymapProfile> {
        if (rawJson.isBlank() || rawJson == "[]") return emptyList()
        return runCatching {
            val arr = JSONArray(rawJson)
            buildList(arr.length()) {
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    parseKeymapProfileFromJsonObject(obj)?.let(::add)
                }
            }
        }.getOrDefault(emptyList())
    }

    private fun parseKeymapProfileObject(rawJson: String): KeymapProfile? {
        if (rawJson.isBlank() || rawJson == "{}") return null
        return runCatching {
            parseKeymapProfileFromJsonObject(JSONObject(rawJson))
        }.getOrNull()
    }

    private fun parseKeymapProfileFromJsonObject(obj: JSONObject): KeymapProfile? {
        val id = obj.optString("id")
        if (id.isBlank()) return null
        val widgetsArr = obj.optJSONArray("widgets")
        val widgets = buildList {
            if (widgetsArr != null) {
                for (i in 0 until widgetsArr.length()) {
                    val w = widgetsArr.optJSONObject(i) ?: continue
                    val macroArr = w.optJSONArray("macro_steps")
                    val steps = buildList {
                        if (macroArr != null) {
                            for (m in 0 until macroArr.length()) {
                                val s = macroArr.optJSONObject(m) ?: continue
                                add(
                                    KeymapMacroStep(
                                        keyCode = s.optInt("key_code", 0),
                                        modifiers = s.optInt("modifiers", 0),
                                        delayMs = s.optInt("delay_ms", 0),
                                        isMouse = s.optBoolean("is_mouse", false),
                                    ),
                                )
                            }
                        }
                    }
                    add(
                        KeymapWidget(
                            id = w.optString("id", "w_$i"),
                            label = w.optString("label", "Key"),
                            kind = KeymapWidgetKind.fromWire(w.optString("kind")),
                            normX = w.optDouble("norm_x", 0.5).toFloat().coerceIn(0f, 1f),
                            normY = w.optDouble("norm_y", 0.5).toFloat().coerceIn(0f, 1f),
                            sizeScale = w.optDouble("size_scale", 1.0).toFloat().coerceIn(0.6f, 1.8f),
                            opacity = w.optDouble("opacity", 0.72).toFloat().coerceIn(0.2f, 0.95f),
                            keyCode = w.optInt("key_code", 0),
                            modifiers = w.optInt("modifiers", 0),
                            macroSteps = steps,
                        ),
                    )
                }
            }
        }
        return KeymapProfile(
            id = id,
            name = obj.optString("name", id),
            builtin = obj.optBoolean("builtin", false),
            description = obj.optString("description", ""),
            widgets = widgets,
        )
    }

    private fun serializeKeymapProfile(profile: KeymapProfile): String {
        val widgetsArr = JSONArray()
        profile.widgets.forEach { w ->
            val stepsArr = JSONArray()
            w.macroSteps.forEach { s ->
                stepsArr.put(
                    JSONObject().apply {
                        put("key_code", s.keyCode)
                        put("modifiers", s.modifiers)
                        put("delay_ms", s.delayMs)
                        put("is_mouse", s.isMouse)
                    },
                )
            }
            widgetsArr.put(
                JSONObject().apply {
                    put("id", w.id)
                    put("label", w.label)
                    put("kind", w.kind.wireValue)
                    put("norm_x", w.normX.toDouble())
                    put("norm_y", w.normY.toDouble())
                    put("size_scale", w.sizeScale.toDouble())
                    put("opacity", w.opacity.toDouble())
                    put("key_code", w.keyCode)
                    put("modifiers", w.modifiers)
                    put("macro_steps", stepsArr)
                },
            )
        }
        return JSONObject().apply {
            put("id", profile.id)
            put("name", profile.name)
            put("builtin", profile.builtin)
            put("description", profile.description)
            put("widgets", widgetsArr)
        }.toString()
    }

    private fun processEventsJson(rawJson: String) {
        if (rawJson.isBlank() || rawJson == "[]") return
        runCatching {
            val array = JSONArray(rawJson)
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                when (obj.optString("type")) {
                    "connection_changed" -> {
                        val state = ConnectionState.fromCode(obj.optInt("state", 0))
                        val peerId = obj.optString("peer_id")
                        val route = RouteType.fromWire(obj.optString("route"))
                        val ts = obj.optLong("timestamp_ms", System.currentTimeMillis())
                        _events.tryEmit(VeloxEvent.ConnectionChanged(state, peerId, route, ts))
                    }

                    "file_received" -> {
                        val filename = obj.optString("filename", "received_file")
                        val path = obj.optString("path", "")
                        val bytes = obj.optLong("bytes", 0L)
                        val blake3Ok = obj.optBoolean("blake3_ok", false)
                        val mbps = obj.optDouble("mbps", 0.0).toFloat()
                        val ts = obj.optLong("timestamp_ms", System.currentTimeMillis())
                        _events.tryEmit(
                            VeloxEvent.FileReceived(filename, path, bytes, blake3Ok, mbps, ts),
                        )
                    }

                    "file_sent" -> {
                        val filename = obj.optString("filename", "sent_file")
                        val bytes = obj.optLong("bytes", 0L)
                        val blake3Ok = obj.optBoolean("blake3_ok", true)
                        val mbps = obj.optDouble("mbps", 0.0).toFloat()
                        val ts = obj.optLong("timestamp_ms", System.currentTimeMillis())
                        _events.tryEmit(VeloxEvent.FileSent(filename, bytes, blake3Ok, mbps, ts))
                    }

                    "error" -> {
                        val code = obj.optInt("code", -5)
                        val message = obj.optString("message", "Unknown engine error")
                        val ts = obj.optLong("timestamp_ms", System.currentTimeMillis())
                        _events.tryEmit(VeloxEvent.Error(code, message, ts))
                    }

                    "info" -> {
                        val message = obj.optString("message")
                        val ts = obj.optLong("timestamp_ms", System.currentTimeMillis())
                        if (message.isNotBlank()) {
                            _events.tryEmit(VeloxEvent.Info(message, ts))
                        }
                    }
                }
            }
        }.onFailure {
            Log.w(TAG, "Failed to parse pollEventsJson: ${it.message}")
        }
    }

    private fun triggerDualMotorRumble(lowFreq: Float, highFreq: Float, durationMs: Int) {
        val clampedMs = durationMs.coerceIn(10, 2000).toLong()
        val lowAmp = (lowFreq.coerceIn(0f, 1f) * 255f).toInt()
        val highAmp = (highFreq.coerceIn(0f, 1f) * 255f).toInt()
        val maxAmp = maxOf(lowAmp, highAmp)
        if (maxAmp <= 0) return

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            for (deviceId in InputDevice.getDeviceIds()) {
                val dev = InputDevice.getDevice(deviceId) ?: continue
                val sources = dev.sources
                val isGamepad = (sources and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
                    (sources and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
                if (!isGamepad) continue
                val vm = dev.vibratorManager
                val ids = vm.vibratorIds
                if (ids.isNotEmpty()) {
                    runCatching {
                        if (ids.size >= 2) {
                            val combined = CombinedVibration.startParallel()
                                .addVibrator(
                                    ids[0],
                                    VibrationEffect.createOneShot(
                                        clampedMs,
                                        lowAmp.coerceAtLeast(1),
                                    ),
                                )
                                .addVibrator(
                                    ids[1],
                                    VibrationEffect.createOneShot(
                                        clampedMs,
                                        highAmp.coerceAtLeast(1),
                                    ),
                                )
                                .combine()
                            vm.vibrate(combined)
                        } else {
                            vm.vibrate(
                                CombinedVibration.createParallel(
                                    VibrationEffect.createOneShot(clampedMs, maxAmp),
                                ),
                            )
                        }
                    }
                    return
                }
            }

            val phoneVm = context.getSystemService(VibratorManager::class.java)
            if (phoneVm != null) {
                runCatching {
                    phoneVm.vibrate(
                        CombinedVibration.createParallel(
                            VibrationEffect.createOneShot(clampedMs, maxAmp),
                        ),
                    )
                }
                return
            }
        }

        @Suppress("DEPRECATION")
        val legacyVibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        runCatching {
            legacyVibrator?.vibrate(VibrationEffect.createOneShot(clampedMs, maxAmp))
        }
    }

    private fun resolveDocumentMeta(uri: Uri): Pair<String, Long> {
        var name = "velox_upload_${System.currentTimeMillis()}"
        var size = 0L
        runCatching {
            context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameIdx >= 0) {
                        cursor.getString(nameIdx)?.takeIf { it.isNotBlank() }?.let { name = it }
                    }
                    if (sizeIdx >= 0) {
                        size = cursor.getLong(sizeIdx)
                    }
                }
            }
        }
        return name to size
    }

    private fun stageDocumentToCache(uri: Uri, displayName: String): File? {
        val safeName = displayName.replace(Regex("[^A-Za-z0-9._-]"), "_")
        val outDir = File(context.cacheDir, "velox_uploads").apply { mkdirs() }
        val outFile = File(outDir, safeName)
        return runCatching {
            context.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outFile).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                }
            } ?: return null
            outFile
        }.getOrNull()
    }

    private fun defaultReceiveDir(): File {
        val base = context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: context.filesDir
        return File(base, "VeloxReceived")
    }

    private data class CodecCapabilitiesSummary(
        val preferredDecoderName: String,
        val lowLatencySupported: Boolean,
        val hevcSupported: Boolean,
        val av1Supported: Boolean,
    )

    private fun queryDeviceCodecCapabilities(): CodecCapabilitiesSummary {
        var hevcName: String? = null
        var av1Name: String? = null
        var lowLatency = false

        runCatching {
            val list = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            for (info in list.codecInfos) {
                if (info.isEncoder) continue
                val isHw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    info.isHardwareAccelerated
                } else {
                    !info.name.startsWith("OMX.google.", ignoreCase = true)
                }
                for (type in info.supportedTypes) {
                    val caps = runCatching { info.getCapabilitiesForType(type) }.getOrNull()
                    val supportsLl = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && caps != null) {
                        caps.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)
                    } else {
                        false
                    }
                    if (type.equals("video/hevc", ignoreCase = true) && (hevcName == null || isHw)) {
                        hevcName = info.name
                        if (supportsLl) lowLatency = true
                    }
                    if (type.equals("video/av01", ignoreCase = true) && (av1Name == null || isHw)) {
                        av1Name = info.name
                        if (supportsLl) lowLatency = true
                    }
                }
            }
        }

        val preferred = hevcName ?: av1Name ?: "AMediaCodec (Auto)"
        return CodecCapabilitiesSummary(
            preferredDecoderName = preferred,
            lowLatencySupported = lowLatency,
            hevcSupported = hevcName != null,
            av1Supported = av1Name != null,
        )
    }

    private fun queryDisplayCapabilities(): Pair<Int, Boolean> {
        val dm = context.getSystemService(DisplayManager::class.java)
        val display = dm?.getDisplay(Display.DEFAULT_DISPLAY)
        val maxHz = display?.supportedModes?.maxOfOrNull { it.refreshRate.toInt() }
            ?: display?.refreshRate?.toInt()
            ?: 60
        val seamless = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
        return maxHz to seamless
    }

    private fun detectLocalIpAddresses(): Pair<String, String> {
        var ipv4 = ""
        var ipv6 = ""
        runCatching {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr.isLoopbackAddress) continue
                    when (addr) {
                        is Inet4Address -> if (ipv4.isEmpty()) ipv4 = addr.hostAddress.orEmpty()
                        is Inet6Address -> if (ipv6.isEmpty() && !addr.isLinkLocalAddress) {
                            ipv6 = addr.hostAddress?.substringBefore('%').orEmpty()
                        }
                    }
                }
            }
        }
        return ipv4 to ipv6
    }

    companion object {
        private const val TAG = "VeloxRepository"
        private const val TELEMETRY_POLL_INTERVAL_MS = 250L // 4 Hz
        private const val DISCOVERY_POLL_INTERVAL_MS = 1_000L
        private const val DEFAULT_RECONNECT_MAX_MS = 30_000
    }
}
