package com.velox.remote.domain.model

/**
 * Pure Kotlin formatting and validation helpers for Velox 9-digit Device IDs,
 * 6-digit temporary verification PINs, and direct host:port / [ipv6]:port endpoints.
 *
 * Strictly zero `android.*` imports (Gate F1).
 */
object DeviceIdFormatter {

    const val DEVICE_ID_LENGTH: Int = 9
    const val VERIFY_PIN_LENGTH: Int = 6

    fun normalizeDigits(raw: String, maxLength: Int = DEVICE_ID_LENGTH): String {
        val sb = StringBuilder(maxLength)
        for (ch in raw) {
            if (ch in '0'..'9') {
                sb.append(ch)
                if (sb.length >= maxLength) break
            }
        }
        return sb.toString()
    }

    fun normalizeDeviceId(raw: String): String = normalizeDigits(raw, DEVICE_ID_LENGTH)

    fun normalizePin(raw: String): String = normalizeDigits(raw, VERIFY_PIN_LENGTH)

    /** Formats digits in UU远程 canonical 3-3-3 groups: `384 920 156`. */
    fun formatGrouped(raw: String): String {
        val digits = normalizeDeviceId(raw)
        if (digits.isEmpty()) return ""
        val sb = StringBuilder(digits.length + 2)
        for (i in digits.indices) {
            if (i > 0 && i % 3 == 0) sb.append(' ')
            sb.append(digits[i])
        }
        return sb.toString()
    }

    /** Formats 6-digit PIN in 3-3 groups: `482 915`. */
    fun formatPinGrouped(raw: String): String {
        val digits = normalizePin(raw)
        if (digits.isEmpty()) return ""
        return if (digits.length <= 3) {
            digits
        } else {
            "${digits.substring(0, 3)} ${digits.substring(3)}"
        }
    }

    fun isValidDeviceId(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        var digitCount = 0
        for (ch in trimmed) {
            when {
                ch in '0'..'9' -> digitCount++
                ch == ' ' || ch == '-' -> Unit
                else -> return false
            }
        }
        return digitCount == DEVICE_ID_LENGTH
    }

    fun isValidPin(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        var digitCount = 0
        for (ch in trimmed) {
            when {
                ch in '0'..'9' -> digitCount++
                ch == ' ' || ch == '-' -> Unit
                else -> return false
            }
        }
        return digitCount == VERIFY_PIN_LENGTH
    }

    /**
     * Detects direct host endpoints (`192.168.1.10:47989`, `[fe80::1]:47989`, `pc.local:47989`,
     * or bare IPv4/hostname without spaces).
     */
    fun isDirectHostTarget(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() }) return false
        if (trimmed.startsWith("[") && trimmed.contains("]:")) return true
        if (trimmed.contains('.') || trimmed.contains(':')) return true
        return false
    }

    /** Formats smartly as `XXX XXX XXX` when typing digits only, otherwise leaves direct host untouched. */
    fun formatTargetInput(raw: String): String {
        val trimmed = raw.trimStart()
        val onlyDigitsOrSpaces = trimmed.isNotEmpty() && trimmed.all { it in '0'..'9' || it == ' ' }
        return if (onlyDigitsOrSpaces) formatGrouped(trimmed) else raw
    }
}

enum class RouteType(val badgeLabel: String) {
    LAN("LAN"),
    IPV6("IPv6"),
    P2P("P2P"),
    RELAY("Relay");

    companion object {
        fun fromWire(value: String?): RouteType = when (value?.trim()?.lowercase()) {
            "lan" -> LAN
            "ipv6" -> IPV6
            "p2p" -> P2P
            "relay" -> RELAY
            else -> LAN
        }
    }
}

enum class PeerOs(val displayLabel: String) {
    MACOS("macOS"),
    WINDOWS("Windows"),
    HARMONYOS("HarmonyOS"),
    ANDROID("Android"),
    LINUX("Linux"),
    UNKNOWN("Remote Host");

    companion object {
        fun fromWire(value: String?): PeerOs {
            val lower = value?.trim()?.lowercase() ?: return UNKNOWN
            return when {
                lower.contains("mac") || lower.contains("darwin") || lower.contains("apple") -> MACOS
                lower.contains("win") -> WINDOWS
                lower.contains("harmony") || lower.contains("ohos") -> HARMONYOS
                lower.contains("android") -> ANDROID
                lower.contains("linux") -> LINUX
                else -> UNKNOWN
            }
        }
    }
}

data class PeerCapabilities(
    val maxWidth: Int = 3840,
    val maxHeight: Int = 2160,
    val maxHz: Int = 120,
    val hevc: Boolean = true,
    val av1: Boolean = false,
    val yuv444: Boolean = false,
    val hdr: Boolean = false,
) {
    val highHzBadgeLabel: String?
        get() = when {
            maxWidth >= 3840 && maxHz >= 120 -> "4K${maxHz}"
            maxWidth >= 2560 && maxHz >= 144 -> "2K${maxHz}"
            maxHz >= 120 -> "${maxHz}Hz"
            else -> null
        }
}

data class PeerDevice(
    val deviceId: String,
    val displayId: String,
    val name: String,
    val os: PeerOs,
    val osRaw: String,
    val addresses: List<String>,
    val port: Int,
    val routeHint: RouteType,
    val online: Boolean,
    val trusted: Boolean,
    val capabilities: PeerCapabilities,
    val macAddresses: List<String> = emptyList(),
    val rttMs: Float? = null,
    val lastSeenUnixMs: Long = 0L,
) {
    val primaryAddress: String
        get() = addresses.firstOrNull().orEmpty()

    val primaryMacAddress: String?
        get() = macAddresses.firstOrNull { it.isNotBlank() }

    val formattedId: String
        get() = displayId.ifBlank { DeviceIdFormatter.formatGrouped(deviceId) }
}

data class RemoteMonitorInfo(
    val index: Int,
    val id: String,
    val name: String,
    val width: Int,
    val height: Int,
    val hz: Int,
    val isPrimary: Boolean,
    val isVirtual: Boolean,
) {
    companion object {
        const val ALL_COMBINED_INDEX: Int = -1 // 0xFFFFFFFFu in C99 vx_core.h
    }
}

enum class RemotePowerAction(val nativeCode: Int) {
    LOCK(1),
    SLEEP(2),
    REBOOT(3),
    SHUTDOWN(4),
}

enum class TransferStatus(val wireValue: String) {
    QUEUED("queued"),
    RUNNING("running"),
    PAUSED("paused"),
    COMPLETED("completed"),
    CANCELLED("cancelled"),
    FAILED("failed");

    val isTerminal: Boolean
        get() = this == COMPLETED || this == CANCELLED || this == FAILED

    val isActive: Boolean
        get() = this == QUEUED || this == RUNNING || this == PAUSED

    companion object {
        fun fromWire(value: String?): TransferStatus =
            entries.firstOrNull { it.wireValue == value?.trim()?.lowercase() } ?: QUEUED
    }
}

enum class TransferControlAction(val nativeCode: Int) {
    PAUSE(1),
    RESUME(2),
    CANCEL(3),
}

data class RemoteFsEntry(
    val name: String,
    val path: String,
    val isDir: Boolean,
    val sizeBytes: Long,
    val modifiedUnixMs: Long,
) {
    val formattedSize: String
        get() = if (isDir) "" else FileTransferItem.formatByteSize(sizeBytes)
}

data class RemoteFsListing(
    val reqId: Long = 0L,
    val path: String = "",
    val parent: String? = null,
    val entries: List<RemoteFsEntry> = emptyList(),
    val error: String? = null,
)

data class LocalIdentity(
    val deviceId: String = "",
    val verifyPin: String = "",
    val deviceName: String = "Android Device",
    val hostRunning: Boolean = false,
    val listenPort: Int = 47989,
    val localIpv4: String = "",
    val localIpv6: String = "",
) {
    val formattedDeviceId: String
        get() = if (deviceId.isBlank()) "--- --- ---" else DeviceIdFormatter.formatGrouped(deviceId)

    val formattedPin: String
        get() = if (verifyPin.isBlank()) "--- ---" else DeviceIdFormatter.formatPinGrouped(verifyPin)
}

data class FileTransferItem(
    val id: String,
    val transferId: Long = 0L,
    val filename: String,
    val path: String,
    val remotePath: String = "",
    val isDir: Boolean = false,
    val bytes: Long,
    val bytesDone: Long = 0L,
    val filesDone: Long = 0L,
    val totalFiles: Long = 0L,
    val isUpload: Boolean,
    val progress: Float,
    val speedMbps: Float,
    val blake3Verified: Boolean,
    val completed: Boolean,
    val status: TransferStatus = if (completed) TransferStatus.COMPLETED else TransferStatus.RUNNING,
    val blake3Hex: String? = null,
    val errorMessage: String? = null,
    val timestampMs: Long = 0L,
) {
    val formattedSize: String
        get() = formatByteSize(bytes)

    companion object {
        fun formatByteSize(bytes: Long): String {
            if (bytes <= 0L) return "0 B"
            val kb = 1024.0
            val mb = kb * 1024.0
            val gb = mb * 1024.0
            return when {
                bytes >= gb -> formatOneDecimal(bytes / gb) + " GB"
                bytes >= mb -> formatOneDecimal(bytes / mb) + " MB"
                bytes >= kb -> formatOneDecimal(bytes / kb) + " KB"
                else -> "$bytes B"
            }
        }

        private fun formatOneDecimal(value: Double): String {
            val scaled = kotlin.math.round(value * 10.0).toLong()
            return "${scaled / 10}.${kotlin.math.abs(scaled % 10)}"
        }
    }
}
