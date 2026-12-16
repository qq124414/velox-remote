package com.velox.remote.domain.usecase

import com.velox.remote.domain.model.DeviceIdFormatter
import com.velox.remote.domain.model.DisplayConfiguration
import com.velox.remote.domain.model.PeerDevice

/**
 * Pure Kotlin repository gateway contract implemented by `data/VeloxRepository.kt`.
 * Enables clean dependency inversion so `domain/` has zero `android.*` or `data.*` imports.
 */
interface VeloxSessionGateway {
    suspend fun connect(peerTarget: String, verifyPin: String, displayName: String? = null): Int
    suspend fun startLoopback(width: Int, height: Int, refreshHz: Int): Int
    suspend fun disconnect(): Int
    fun configureDisplay(config: DisplayConfiguration): Int
}

sealed interface ConnectResult {
    data object Initiated : ConnectResult
    data class ValidationError(val message: String) : ConnectResult
    data class NativeError(val code: Int, val message: String) : ConnectResult
}

/**
 * Validates either a 9-digit Velox Device ID (`XXX XXX XXX`) or a direct `host:port` / `[ipv6]:port`
 * endpoint plus a 6-digit verification PIN (optional when connecting to a trusted peer), then
 * initiates the session through [VeloxSessionGateway].
 */
class ConnectPeerUseCase(
    private val gateway: VeloxSessionGateway,
) {
    suspend operator fun invoke(
        rawTarget: String,
        rawPin: String,
        peerIsTrusted: Boolean = false,
        peerDisplayName: String? = null,
    ): ConnectResult {
        val trimmedTarget = rawTarget.trim()
        if (trimmedTarget.isEmpty()) {
            return ConnectResult.ValidationError("Enter a 9-digit Device ID or host:port")
        }

        val normalizedTarget = when {
            DeviceIdFormatter.isValidDeviceId(trimmedTarget) ->
                DeviceIdFormatter.normalizeDeviceId(trimmedTarget)
            DeviceIdFormatter.isDirectHostTarget(trimmedTarget) ->
                trimmedTarget
            else -> return ConnectResult.ValidationError(
                "Invalid target: enter a 9-digit Device ID (e.g. 384 920 156) or host:port",
            )
        }

        val trimmedPin = rawPin.trim()
        val normalizedPin = when {
            trimmedPin.isEmpty() && peerIsTrusted -> ""
            DeviceIdFormatter.isValidPin(trimmedPin) -> DeviceIdFormatter.normalizePin(trimmedPin)
            else -> return ConnectResult.ValidationError(
                "Enter a valid 6-digit temporary PIN",
            )
        }

        val rc = gateway.connect(
            peerTarget = normalizedTarget,
            verifyPin = normalizedPin,
            displayName = peerDisplayName ?: normalizedTarget,
        )
        return if (rc == 0) {
            ConnectResult.Initiated
        } else {
            ConnectResult.NativeError(rc, mapNativeError(rc))
        }
    }

    suspend fun connectDiscoveredPeer(
        peer: PeerDevice,
        rawPin: String = "",
    ): ConnectResult {
        val target = peer.deviceId.ifBlank { peer.primaryAddress }
        return invoke(
            rawTarget = target,
            rawPin = rawPin,
            peerIsTrusted = peer.trusted,
            peerDisplayName = peer.name,
        )
    }

    suspend fun startLoopback(width: Int = 1920, height: Int = 1080, refreshHz: Int = 60): ConnectResult {
        val rc = gateway.startLoopback(
            width = width.coerceAtLeast(640),
            height = height.coerceAtLeast(360),
            refreshHz = refreshHz.coerceIn(30, 240),
        )
        return if (rc == 0) {
            ConnectResult.Initiated
        } else {
            ConnectResult.NativeError(rc, mapNativeError(rc))
        }
    }

    companion object {
        fun mapNativeError(code: Int): String = when (code) {
            -1 -> "Invalid connection arguments"
            -2 -> "Not connected to remote peer"
            -3 -> "Verification PIN rejected by host"
            -4 -> "Network I/O error while reaching peer"
            -5 -> "Internal Velox engine error"
            -6 -> "Buffer too small"
            -99 -> "Core engine safety guard triggered"
            else -> "Connection failed (code $code)"
        }
    }
}
