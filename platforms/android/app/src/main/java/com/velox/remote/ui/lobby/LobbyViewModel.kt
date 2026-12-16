package com.velox.remote.ui.lobby

import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import com.velox.remote.data.VeloxRepository
import com.velox.remote.domain.model.DeviceIdFormatter
import com.velox.remote.domain.model.LocalIdentity
import com.velox.remote.domain.model.PeerDevice
import com.velox.remote.domain.model.StreamTelemetry
import com.velox.remote.domain.model.UserPreferences
import com.velox.remote.domain.usecase.ConnectPeerUseCase
import com.velox.remote.domain.usecase.ConnectResult
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class LobbyUiState(
    val targetInput: String = "",
    val pinInput: String = "",
    val pinVisibleOverride: Boolean? = null,
    val pinRefreshSpinCount: Int = 0,
    val idCopiedRecently: Boolean = false,
    val isConnecting: Boolean = false,
    val validationError: String? = null,
    val pendingPinPeer: PeerDevice? = null,
    val pendingPeerPinInput: String = "",
    val pendingWolPeer: PeerDevice? = null,
    val wolMacInput: String = "",
    val showCustomPinDialog: Boolean = false,
    val customPinInput: String = "",
)

class LobbyViewModel(
    private val repository: VeloxRepository,
    private val connectPeerUseCase: ConnectPeerUseCase,
) : ViewModel() {

    val localIdentity: StateFlow<LocalIdentity> = repository.localIdentity
    val devices: StateFlow<List<PeerDevice>> = repository.devices
    val telemetry: StateFlow<StreamTelemetry> = repository.telemetry
    val preferences: StateFlow<UserPreferences> = repository.preferences
    val multicastLockHeld: StateFlow<Boolean> = repository.multicastLockHeld

    private val _uiState = MutableStateFlow(LobbyUiState())
    val uiState: StateFlow<LobbyUiState> = _uiState.asStateFlow()

    fun onTargetChanged(raw: String) {
        val formatted = DeviceIdFormatter.formatTargetInput(raw)
        _uiState.update { it.copy(targetInput = formatted, validationError = null) }
    }

    fun onPinChanged(raw: String) {
        val normalized = DeviceIdFormatter.normalizePin(raw)
        _uiState.update { it.copy(pinInput = normalized, validationError = null) }
    }

    fun onTogglePinVisibility(currentlyVisible: Boolean) {
        _uiState.update { it.copy(pinVisibleOverride = !currentlyVisible) }
    }

    fun onCopyDeviceIdFeedback() {
        viewModelScope.launch {
            _uiState.update { it.copy(idCopiedRecently = true) }
            delay(1_600L)
            _uiState.update { it.copy(idCopiedRecently = false) }
        }
    }

    fun onRefreshPin() {
        _uiState.update { it.copy(pinRefreshSpinCount = it.pinRefreshSpinCount + 1) }
        viewModelScope.launch {
            repository.refreshVerifyPin()
        }
    }

    fun onOpenCustomPinDialog() {
        _uiState.update {
            it.copy(
                showCustomPinDialog = true,
                customPinInput = localIdentity.value.verifyPin,
            )
        }
    }

    fun onDismissCustomPinDialog() {
        _uiState.update { it.copy(showCustomPinDialog = false, customPinInput = "") }
    }

    fun onCustomPinInputChanged(raw: String) {
        _uiState.update { it.copy(customPinInput = DeviceIdFormatter.normalizePin(raw)) }
    }

    fun onSaveCustomPin() {
        val pin = _uiState.value.customPinInput
        if (pin.length != DeviceIdFormatter.VERIFY_PIN_LENGTH) return
        viewModelScope.launch {
            if (repository.setCustomVerifyPin(pin)) {
                _uiState.update { it.copy(showCustomPinDialog = false, customPinInput = "") }
            }
        }
    }

    fun onQuickConnect() {
        if (telemetry.value.connectionState.isActiveOrConnecting || _uiState.value.isConnecting) {
            onCancelConnect()
            return
        }
        val state = _uiState.value
        val normalizedTarget = DeviceIdFormatter.normalizeDeviceId(state.targetInput)
        val matchedTrustedPeer = devices.value.firstOrNull {
            it.deviceId == normalizedTarget && it.trusted
        }
        viewModelScope.launch {
            _uiState.update { it.copy(isConnecting = true, validationError = null) }
            val result = connectPeerUseCase(
                rawTarget = state.targetInput,
                rawPin = state.pinInput,
                peerIsTrusted = matchedTrustedPeer != null,
                peerDisplayName = matchedTrustedPeer?.name,
            )
            handleConnectResult(result)
        }
    }

    fun onCancelConnect() {
        viewModelScope.launch {
            repository.disconnect()
            _uiState.update { it.copy(isConnecting = false) }
        }
    }

    fun onToggleHostReady(enabled: Boolean) {
        viewModelScope.launch {
            repository.toggleHostService(enabled)
        }
    }

    fun onStartLoopback() {
        viewModelScope.launch {
            _uiState.update { it.copy(isConnecting = true, validationError = null) }
            val result = connectPeerUseCase.startLoopback(width = 1920, height = 1080, refreshHz = 60)
            handleConnectResult(result)
        }
    }

    fun onConnectDiscoveredPeer(peer: PeerDevice) {
        if (peer.trusted) {
            viewModelScope.launch {
                _uiState.update { it.copy(isConnecting = true, validationError = null) }
                val result = connectPeerUseCase.connectDiscoveredPeer(peer, rawPin = "")
                handleConnectResult(result)
            }
        } else {
            _uiState.update {
                it.copy(
                    pendingPinPeer = peer,
                    pendingPeerPinInput = "",
                    validationError = null,
                )
            }
        }
    }

    fun onPendingPeerPinChanged(raw: String) {
        _uiState.update {
            it.copy(
                pendingPeerPinInput = DeviceIdFormatter.normalizePin(raw),
                validationError = null,
            )
        }
    }

    fun onDismissPeerPinSheet() {
        _uiState.update { it.copy(pendingPinPeer = null, pendingPeerPinInput = "") }
    }

    fun onConfirmPeerPinConnect() {
        val peer = _uiState.value.pendingPinPeer ?: return
        val pin = _uiState.value.pendingPeerPinInput
        viewModelScope.launch {
            _uiState.update { it.copy(isConnecting = true, validationError = null) }
            val result = connectPeerUseCase.connectDiscoveredPeer(peer, rawPin = pin)
            if (result is ConnectResult.Initiated) {
                _uiState.update { it.copy(pendingPinPeer = null, pendingPeerPinInput = "") }
            }
            handleConnectResult(result)
        }
    }

    fun onToggleTrust(peer: PeerDevice) {
        viewModelScope.launch {
            repository.setDeviceTrusted(peer.deviceId, !peer.trusted)
        }
    }

    fun onRemovePeer(peer: PeerDevice) {
        repository.removeLocalDeviceFromList(peer.deviceId)
    }

    fun onRequestWakePeer(peer: PeerDevice, sentNotice: String) {
        val mac = peer.primaryMacAddress
        if (!mac.isNullOrBlank()) {
            viewModelScope.launch {
                if (repository.sendWol(mac, null, peer.deviceId)) {
                    repository.emitInfoEvent(sentNotice)
                }
            }
        } else {
            _uiState.update { it.copy(pendingWolPeer = peer, wolMacInput = "") }
        }
    }

    fun onWolMacInputChanged(raw: String) {
        _uiState.update { it.copy(wolMacInput = raw.take(24)) }
    }

    fun onDismissWolDialog() {
        _uiState.update { it.copy(pendingWolPeer = null, wolMacInput = "") }
    }

    fun onConfirmWolSend(sentNotice: String) {
        val peer = _uiState.value.pendingWolPeer ?: return
        val mac = _uiState.value.wolMacInput.trim()
        if (mac.isEmpty()) return
        viewModelScope.launch {
            if (repository.sendWol(mac, null, peer.deviceId)) {
                repository.emitInfoEvent(sentNotice)
                _uiState.update { it.copy(pendingWolPeer = null, wolMacInput = "") }
            }
        }
    }

    private fun handleConnectResult(result: ConnectResult) {
        when (result) {
            ConnectResult.Initiated -> {
                _uiState.update { it.copy(isConnecting = false, validationError = null) }
            }

            is ConnectResult.ValidationError -> {
                _uiState.update { it.copy(isConnecting = false, validationError = result.message) }
            }

            is ConnectResult.NativeError -> {
                _uiState.update { it.copy(isConnecting = false, validationError = result.message) }
            }
        }
    }

    class Factory(
        private val repository: VeloxRepository,
        private val connectPeerUseCase: ConnectPeerUseCase,
    ) : ViewModelProvider.Factory {
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            require(modelClass.isAssignableFrom(LobbyViewModel::class.java))
            return LobbyViewModel(repository, connectPeerUseCase) as T
        }
    }
}
