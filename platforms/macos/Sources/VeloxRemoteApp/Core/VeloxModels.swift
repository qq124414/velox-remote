import CVeloxCore
import Foundation
import SwiftUI
import VeloxMedia

// MARK: - Navigation Tabs (Clean 4-Tab UU远程 Structure)

enum VeloxNavigationTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case remote
    case devices
    case files
    case settings

    var id: String { rawValue }

    func title(using s: VeloxStrings) -> String {
        switch self {
        case .remote: return s.navRemote
        case .devices: return s.navDevices
        case .files: return s.navFiles
        case .settings: return s.navSettings
        }
    }

    var iconName: String {
        switch self {
        case .remote: return "display"
        case .devices: return "macbook.and.iphone"
        case .files: return "folder"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - Connection & Route State

enum VeloxConnectionState: UInt32, Equatable, Sendable {
    case disconnected = 0
    case connecting = 1
    case connectedLan = 2
    case connectedIPv6 = 3
    case connectedP2P = 4
    case connectedRelay = 5

    init(rawState: UInt32) {
        self = VeloxConnectionState(rawValue: rawState) ?? .disconnected
    }

    var isConnected: Bool {
        switch self {
        case .connectedLan, .connectedIPv6, .connectedP2P, .connectedRelay:
            return true
        case .disconnected, .connecting:
            return false
        }
    }

    var isActiveSession: Bool {
        self != .disconnected
    }

    func routeLabel(using s: VeloxStrings) -> String {
        switch self {
        case .disconnected: return s.offline
        case .connecting: return s.connecting
        case .connectedLan: return s.pick("局域网", "LAN")
        case .connectedIPv6: return s.pick("直连", "Direct")
        case .connectedP2P: return s.pick("点对点", "P2P")
        case .connectedRelay: return s.pick("中继", "Relay")
        }
    }

    var badgeTone: VeloxBadgeTone {
        switch self {
        case .disconnected: return .neutral
        case .connecting: return .info
        case .connectedLan: return .success
        case .connectedIPv6: return .info
        case .connectedP2P: return .info
        case .connectedRelay: return .warning
        }
    }
}

enum VeloxRouteKind: String, Codable, Equatable, Sendable {
    case lan
    case ipv6
    case p2p
    case relay

    func label(using s: VeloxStrings) -> String {
        switch self {
        case .lan: return s.pick("局域网", "LAN")
        case .ipv6: return s.pick("直连", "Direct")
        case .p2p: return s.pick("点对点", "P2P")
        case .relay: return s.pick("中继", "Relay")
        }
    }

    var badgeTone: VeloxBadgeTone {
        switch self {
        case .lan: return .success
        case .ipv6: return .info
        case .p2p: return .info
        case .relay: return .warning
        }
    }
}

// MARK: - Discovered Device JSON Model (matches vx_engine_poll_devices_json)

struct VeloxDeviceCapabilities: Codable, Equatable, Sendable {
    let maxWidth: UInt32
    let maxHeight: UInt32
    let maxHz: UInt32
    let hevc: Bool
    let av1: Bool
    let yuv444: Bool
    let hdr: Bool

    enum CodingKeys: String, CodingKey {
        case maxWidth = "max_width"
        case maxHeight = "max_height"
        case maxHz = "max_hz"
        case hevc
        case av1
        case yuv444
        case hdr
    }
}

struct VeloxDiscoveredDevice: Codable, Identifiable, Equatable, Sendable {
    let deviceId: String
    let displayId: String?
    let name: String
    let os: String
    let osCode: UInt32?
    let addresses: [String]
    let port: UInt16?
    let routeHint: VeloxRouteKind
    let online: Bool
    let trusted: Bool
    let capabilities: VeloxDeviceCapabilities
    let macAddrs: [String]?
    let rttMs: Float?
    let lastSeenUnixMs: UInt64?

    var id: String { deviceId }

    var primaryMacAddress: String? {
        macAddrs?.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    var formattedDisplayId: String {
        if let displayId, !displayId.isEmpty {
            return displayId
        }
        return VeloxFormatting.groupedDeviceID(deviceId)
    }

    var primaryAddress: String {
        addresses.first ?? deviceId
    }

    var osDisplayLabel: String {
        switch os.lowercased() {
        case "macos", "darwin": return "macOS"
        case "windows", "win32": return "Windows"
        case "harmonyos", "ohos": return "HarmonyOS"
        case "android": return "Android"
        case "linux": return "Linux"
        default: return os.isEmpty ? "Desktop" : os
        }
    }

    var osSymbolName: String {
        switch os.lowercased() {
        case "macos", "darwin": return "laptopcomputer"
        case "windows", "win32": return "pc"
        case "harmonyos", "ohos": return "ipad.landscape"
        case "android": return "smartphone"
        default: return "desktopcomputer"
        }
    }

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case displayId = "display_id"
        case name
        case os
        case osCode = "os_code"
        case addresses
        case port
        case routeHint = "route_hint"
        case online
        case trusted
        case capabilities
        case macAddrs = "mac_addrs"
        case rttMs = "rtt_ms"
        case lastSeenUnixMs = "last_seen_unix_ms"
    }
}

// MARK: - Rich Remote Monitor Model (matches vx_client_poll_monitors_json)

struct VeloxRemoteMonitor: Codable, Identifiable, Equatable, Hashable, Sendable {
    let index: UInt32
    let monitorId: String
    let name: String
    let width: UInt32
    let height: UInt32
    let hz: UInt32
    let isPrimary: Bool
    let isVirtual: Bool

    var id: UInt32 { index }

    enum CodingKeys: String, CodingKey {
        case index
        case monitorId = "id"
        case name
        case width
        case height
        case hz
        case isPrimary = "is_primary"
        case isVirtual = "is_virtual"
    }

    func displayLabel(using s: VeloxStrings) -> String {
        if !name.isEmpty {
            return name
        }
        if isPrimary {
            return s.hudPrimaryMonitor
        }
        return "\(s.hudMonitorN) \(index + 1)"
    }
}

// MARK: - Bidirectional Remote File Explorer Models (matches vx_fs_poll_listing_json & vx_sync_poll_transfers_json)

struct VeloxFileEntry: Codable, Identifiable, Equatable, Sendable {
    let name: String
    let path: String
    let isDir: Bool
    let sizeBytes: UInt64
    let modifiedUnixMs: UInt64

    var id: String { path }

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case isDir = "is_dir"
        case sizeBytes = "size_bytes"
        case modifiedUnixMs = "modified_unix_ms"
    }
}

struct VeloxRemoteDirListing: Codable, Equatable, Sendable {
    let reqId: UInt64
    let path: String
    let parent: String?
    let entries: [VeloxFileEntry]
    let error: String?

    static let empty = VeloxRemoteDirListing(reqId: 0, path: "", parent: nil, entries: [], error: nil)

    enum CodingKeys: String, CodingKey {
        case reqId = "req_id"
        case path
        case parent
        case entries
        case error
    }
}

enum VeloxTransferDirection: String, Codable, Equatable, Sendable {
    case push
    case pull

    func label(using s: VeloxStrings) -> String {
        switch self {
        case .push: return s.uploadLabel
        case .pull: return s.downloadLabel
        }
    }

    var symbolName: String {
        switch self {
        case .push: return "arrow.up.circle.fill"
        case .pull: return "arrow.down.circle.fill"
        }
    }
}

enum VeloxTransferState: String, Codable, Equatable, Sendable {
    case queued
    case running
    case paused
    case completed
    case cancelled
    case failed

    var isActive: Bool {
        self == .queued || self == .running || self == .paused
    }
}

struct VeloxTransferRecord: Codable, Identifiable, Equatable, Sendable {
    let transferId: UInt64
    let direction: VeloxTransferDirection
    let name: String
    let localPath: String
    let remotePath: String
    let isDir: Bool
    let bytesDone: UInt64
    let totalBytes: UInt64
    let filesDone: UInt64
    let totalFiles: UInt64
    let progress: Float
    let mbps: Float
    let state: VeloxTransferState
    let blake3Hex: String?
    let error: String?

    var id: UInt64 { transferId }

    enum CodingKeys: String, CodingKey {
        case transferId = "transfer_id"
        case direction
        case name
        case localPath = "local_path"
        case remotePath = "remote_path"
        case isDir = "is_dir"
        case bytesDone = "bytes_done"
        case totalBytes = "total_bytes"
        case filesDone = "files_done"
        case totalFiles = "total_files"
        case progress
        case mbps
        case state
        case blake3Hex = "blake3_hex"
        case error
    }
}

// MARK: - Remote Power Actions

enum VeloxPowerAction: UInt32, CaseIterable, Identifiable, Sendable {
    case lock = 1
    case sleep = 2
    case reboot = 3
    case shutdown = 4

    var id: UInt32 { rawValue }

    var requiresConfirmation: Bool {
        self == .reboot || self == .shutdown
    }

    func label(using s: VeloxStrings) -> String {
        switch self {
        case .lock: return s.hudPowerLock
        case .sleep: return s.hudPowerSleep
        case .reboot: return s.hudPowerReboot
        case .shutdown: return s.hudPowerShutdown
        }
    }

    var iconName: String {
        switch self {
        case .lock: return "lock"
        case .sleep: return "moon"
        case .reboot: return "arrow.counterclockwise"
        case .shutdown: return "power"
        }
    }
}

// MARK: - Voice Audio Modes

enum VeloxVoiceMode: String, CaseIterable, Identifiable, Sendable {
    case listenOnly
    case voiceTalk
    case muted

    var id: String { rawValue }

    func label(using s: VeloxStrings) -> String {
        switch self {
        case .listenOnly: return s.hudVoiceListen
        case .voiceTalk: return s.hudVoiceTalk
        case .muted: return s.hudVoiceMute
        }
    }

    var iconName: String {
        switch self {
        case .listenOnly: return "speaker.wave.2"
        case .voiceTalk: return "mic.fill"
        case .muted: return "speaker.slash"
        }
    }
}

// MARK: - Session Event JSON Model (matches vx_engine_poll_events_json)

struct VeloxSessionEvent: Decodable, Sendable {
    let type: String
    let state: UInt32?
    let peerId: String?
    let route: String?
    let filename: String?
    let path: String?
    let bytes: UInt64?
    let blake3Ok: Bool?
    let mbps: Float?
    let code: Int32?
    let message: String?
    let timestampMs: UInt64?

    enum CodingKeys: String, CodingKey {
        case type
        case state
        case peerId = "peer_id"
        case route
        case filename
        case path
        case bytes
        case blake3Ok = "blake3_ok"
        case mbps
        case code
        case message
        case timestampMs = "timestamp_ms"
    }
}

// MARK: - Telemetry Snapshot (1:1 with VxTelemetrySnapshot including P0-P2 fields)

struct VeloxTelemetry: Equatable, Sendable {
    var connectionState: VeloxConnectionState = .disconnected
    var currentFps: Float = 0
    var encodeLatencyMs: Float = 0
    var decodeLatencyMs: Float = 0
    var networkRttMs: Float = 0
    var bitrateMbps: Float = 0
    var packetLossPct: Float = 0
    var fecRecoveredFrames: UInt32 = 0
    var remoteWidth: UInt32 = 0
    var remoteHeight: UInt32 = 0
    var remoteHz: UInt32 = 60
    var activeMonitor: UInt32 = 0
    var monitorCount: UInt32 = 1
    var virtualDisplayOn: Bool = false
    var privacyBlankOn: Bool = false
    var yuv444On: Bool = false
    var hdrOn: Bool = false
    var fileTransferProgress: Float = 0
    var fileTransferMbps: Float = 0
    var hostAudioMuted: Bool = false
    var micPassthroughOn: Bool = false
    var hostCursorCaptured: Bool = false
    var connectedClients: UInt32 = 0
    var reconnecting: Bool = false
    var idleVrrActive: Bool = false

    init() {}

    init(snapshot s: VxTelemetrySnapshot) {
        self.connectionState = VeloxConnectionState(rawState: s.connection_state)
        self.currentFps = s.current_fps
        self.encodeLatencyMs = s.encode_latency_ms
        self.decodeLatencyMs = s.decode_latency_ms
        self.networkRttMs = s.network_rtt_ms
        self.bitrateMbps = s.bitrate_mbps
        self.packetLossPct = s.packet_loss_pct
        self.fecRecoveredFrames = s.fec_recovered_frames
        self.remoteWidth = s.remote_width
        self.remoteHeight = s.remote_height
        self.remoteHz = s.remote_hz
        self.activeMonitor = s.active_monitor
        self.monitorCount = max(1, s.monitor_count)
        self.virtualDisplayOn = s.virtual_display_on
        self.privacyBlankOn = s.privacy_blank_on
        self.yuv444On = s.yuv444_on
        self.hdrOn = s.hdr_on
        self.fileTransferProgress = s.file_transfer_progress
        self.fileTransferMbps = s.file_transfer_mbps
        self.hostAudioMuted = s.host_audio_muted
        self.micPassthroughOn = s.mic_passthrough_on
        self.hostCursorCaptured = s.host_cursor_captured
        self.connectedClients = s.connected_clients
        self.reconnecting = s.reconnecting
        self.idleVrrActive = s.idle_vrr_active
    }

    var fpsHealthColor: Color {
        let target = max(Float(remoteHz), 60.0)
        let ratio = currentFps / target
        if currentFps <= 0.1 {
            return VeloxColors.textSecondary
        }
        if ratio >= 0.90 || idleVrrActive {
            return VeloxColors.success
        } else if ratio >= 0.60 {
            return VeloxColors.warning
        } else {
            return VeloxColors.danger
        }
    }

    var rttHealthColor: Color {
        if networkRttMs < 15 {
            return VeloxColors.success
        } else if networkRttMs <= 45 {
            return VeloxColors.warning
        } else {
            return VeloxColors.danger
        }
    }

    var lossHealthColor: Color {
        if packetLossPct > 3.0 {
            return VeloxColors.danger
        } else if packetLossPct > 1.0 {
            return VeloxColors.warning
        } else {
            return VeloxColors.textSecondary
        }
    }
}

// MARK: - Display Presets & Codecs

enum VeloxDisplayPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case native
    case uhd4k120
    case qhd2k170
    case fhd1080p60

    var id: String { rawValue }

    func shortLabel(using s: VeloxStrings) -> String {
        switch self {
        case .native: return s.presetNative
        case .uhd4k120: return s.preset4k120
        case .qhd2k170: return s.preset2k170
        case .fhd1080p60: return s.preset1080p60
        }
    }

    func fullLabel(using s: VeloxStrings) -> String {
        shortLabel(using: s)
    }

    func dimensions(nativeWidth: UInt32, nativeHeight: UInt32, nativeHz: UInt32) -> (width: UInt32, height: UInt32, hz: UInt32) {
        switch self {
        case .native:
            return (max(1280, nativeWidth), max(720, nativeHeight), max(60, nativeHz))
        case .uhd4k120:
            return (3840, 2160, 120)
        case .qhd2k170:
            return (2560, 1440, 170)
        case .fhd1080p60:
            return (1920, 1080, 60)
        }
    }
}

enum VeloxPreferredCodec: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case hevc
    case av1
    case h264

    var id: String { rawValue }

    func label(using s: VeloxStrings) -> String {
        switch self {
        case .auto: return s.codecAuto
        case .hevc: return "HEVC"
        case .av1: return "AV1"
        case .h264: return "H.264"
        }
    }
}

// MARK: - Combo Hotkeys (1-Tap Streaming HUD Actions)

enum VeloxComboHotkey: String, CaseIterable, Identifiable, Sendable {
    case ctrlAltDel
    case cmdTab
    case altTab
    case winD
    case cmdSpace
    case escape

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ctrlAltDel: return "Ctrl+Alt+Del"
        case .cmdTab: return "Cmd+Tab"
        case .altTab: return "Alt+Tab"
        case .winD: return "Win+D"
        case .cmdSpace: return "Cmd+Space"
        case .escape: return "Esc"
        }
    }

    var keyCodesAndModifiers: (codes: [UInt32], modifiers: UInt32) {
        switch self {
        case .ctrlAltDel:
            return ([VeloxComboKeyCodes.forwardDelete], UInt32(VX_MOD_CTRL | VX_MOD_ALT))
        case .cmdTab:
            return ([VeloxComboKeyCodes.tab], UInt32(VX_MOD_META))
        case .altTab:
            return ([VeloxComboKeyCodes.tab], UInt32(VX_MOD_ALT))
        case .winD:
            return ([VeloxComboKeyCodes.keyD], UInt32(VX_MOD_META))
        case .cmdSpace:
            return ([VeloxComboKeyCodes.space], UInt32(VX_MOD_META))
        case .escape:
            return ([VeloxComboKeyCodes.escape], 0)
        }
    }
}

// MARK: - System Diagnostics Model

struct VeloxSystemDiagnostics: Equatable, Sendable {
    var screenRecordingGranted: Bool = false
    var accessibilityGranted: Bool = false
    var microphoneAuthorized: Bool = false
    var hevcHardwareDecodeSupported: Bool = false
    var hevcHardwareEncodeSupported: Bool = false
    var av1HardwareDecodeSupported: Bool = false
    var virtualDisplaySupported: Bool = false
    var metalDeviceName: String = ""
    var supportsEDR: Bool = false
    var virtualMicDeviceName: String? = nil
    var connectedControllers: [String] = []
    var localIPv4Addresses: [String] = []
    var localIPv6Addresses: [String] = []
}

// MARK: - Toast Notification

struct VeloxToastMessage: Identifiable, Equatable, Sendable {
    let id = UUID()
    let message: String
    let isError: Bool
}
