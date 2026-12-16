package com.velox.remote.domain.model

/**
 * Pure Kotlin telemetry snapshot mirroring `VxTelemetrySnapshot` in `include/vx_core.h`,
 * with semantic health classification matching `docs/DESIGN_SYSTEM.md` §3.3.
 *
 * Strictly zero `android.*` imports (Gate F1).
 */
enum class ConnectionState(val code: Int, val label: String) {
    DISCONNECTED(0, "Disconnected"),
    CONNECTING(1, "Connecting"),
    CONNECTED_LAN(2, "LAN"),
    CONNECTED_IPV6(3, "IPv6"),
    CONNECTED_P2P(4, "P2P"),
    CONNECTED_RELAY(5, "Relay");

    val isConnected: Boolean
        get() = code >= CONNECTED_LAN.code

    val isActiveOrConnecting: Boolean
        get() = code >= CONNECTING.code

    val routeType: RouteType?
        get() = when (this) {
            CONNECTED_LAN -> RouteType.LAN
            CONNECTED_IPV6 -> RouteType.IPV6
            CONNECTED_P2P -> RouteType.P2P
            CONNECTED_RELAY -> RouteType.RELAY
            else -> null
        }

    companion object {
        fun fromCode(code: Int): ConnectionState =
            entries.firstOrNull { it.code == code } ?: DISCONNECTED
    }
}

enum class MetricHealth {
    GOOD,
    WARN,
    DANGER,
}

data class StreamTelemetry(
    val connectionState: ConnectionState = ConnectionState.DISCONNECTED,
    val currentFps: Float = 0f,
    val encodeLatencyMs: Float = 0f,
    val decodeLatencyMs: Float = 0f,
    val networkRttMs: Float = 0f,
    val bitrateMbps: Float = 0f,
    val packetLossPct: Float = 0f,
    val fecRecoveredFrames: Int = 0,
    val remoteWidth: Int = 0,
    val remoteHeight: Int = 0,
    val remoteHz: Int = 60,
    val activeMonitor: Int = 0,
    val monitorCount: Int = 1,
    val virtualDisplayOn: Boolean = false,
    val privacyBlankOn: Boolean = false,
    val yuv444On: Boolean = false,
    val hdrOn: Boolean = false,
    val fileTransferProgress: Float = 0f,
    val fileTransferMbps: Float = 0f,
    val hostAudioMuted: Boolean = false,
    val micPassthroughOn: Boolean = false,
    val hostCursorCaptured: Boolean = false,
    val connectedClients: Int = 0,
    val reconnecting: Boolean = false,
    val idleVrrActive: Boolean = false,
) {
    val effectiveTargetHz: Int
        get() = remoteHz.coerceAtLeast(30)

    val fpsHealth: MetricHealth
        get() {
            if (!connectionState.isConnected) return MetricHealth.WARN
            val ratio = currentFps / effectiveTargetHz.toFloat()
            return when {
                ratio >= 0.90f -> MetricHealth.GOOD
                ratio >= 0.60f -> MetricHealth.WARN
                else -> MetricHealth.DANGER
            }
        }

    val rttHealth: MetricHealth
        get() = when {
            networkRttMs < 15f -> MetricHealth.GOOD
            networkRttMs <= 45f -> MetricHealth.WARN
            else -> MetricHealth.DANGER
        }

    val lossHealth: MetricHealth
        get() = when {
            packetLossPct <= 1.0f -> MetricHealth.GOOD
            packetLossPct <= 3.0f -> MetricHealth.WARN
            else -> MetricHealth.DANGER
        }

    val matchingDisplayPreset: DisplayPreset
        get() = when {
            remoteWidth == 3840 && remoteHeight == 2160 && remoteHz >= 120 -> DisplayPreset.UHD_120
            remoteWidth == 2560 && remoteHeight == 1440 && remoteHz >= 165 -> DisplayPreset.QHD_170
            remoteWidth == 1920 && remoteHeight == 1080 && remoteHz in 55..65 -> DisplayPreset.FHD_60
            else -> DisplayPreset.NATIVE
        }

    companion object {
        val EMPTY = StreamTelemetry()
    }
}
