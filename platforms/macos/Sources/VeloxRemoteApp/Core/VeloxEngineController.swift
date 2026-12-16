import AppKit
@preconcurrency import CVeloxCore
import Foundation
import Observation
import SwiftUI
import VeloxMedia

/// Sendable boxes for forwarding C FFI handles/callbacks safely across background dispatch queues.
private struct EngineHandleBox: @unchecked Sendable {
    let raw: OpaquePointer
}

private struct HostCallbacksBox: @unchecked Sendable {
    let raw: VxHostCallbacks
}

private struct ClientCallbacksBox: @unchecked Sendable {
    let raw: VxClientCallbacks
}

@Observable
@MainActor
final class VeloxEngineController {
    static let shared = VeloxEngineController()

    // MARK: - Navigation & Session State

    var selectedTab: VeloxNavigationTab = .remote
    var telemetry: VeloxTelemetry = VeloxTelemetry()
    var activePeerName: String = ""
    var activePeerId: String = ""
    var isLoopbackActive: Bool = false
    var isStreamingPresented: Bool = false
    var relativePointerLocked: Bool = false
    var selectedPreset: VeloxDisplayPreset = .native
    var fileTransferTargetDeviceId: String?
    var remoteMonitors: [VeloxRemoteMonitor] = []
    var isRecordingStream: Bool = false
    var voiceMode: VeloxVoiceMode = .listenOnly

    // MARK: - Local Identity & Host State

    var localDeviceId: String = ""
    var localVerifyPin: String = ""
    var localDeviceName: String = Host.current().localizedName ?? "Mac" {
        didSet { persistPreference(localDeviceName, forKey: Keys.deviceName) }
    }
    var hostPort: UInt16 = 47989 {
        didSet { persistPreference(Int(hostPort), forKey: Keys.hostPort) }
    }
    var isHostRunning: Bool = false
    var autoHidePin: Bool = false {
        didSet { persistPreference(autoHidePin, forKey: Keys.autoHidePin) }
    }
    var isPinRevealed: Bool = true
    var copyIdConfirmed: Bool = false
    var pinSpinAngle: Double = 0

    // MARK: - Devices, Remote FS & Async Transfers (100% Real FFI Data)

    var discoveredDevices: [VeloxDiscoveredDevice] = []
    var removedDeviceIds: Set<String> = []
    var receiveDirectoryPath: String
    var remoteListing: VeloxRemoteDirListing = .empty
    var transfers: [VeloxTransferRecord] = []

    var visibleDiscoveredDevices: [VeloxDiscoveredDevice] {
        discoveredDevices.filter { !removedDeviceIds.contains($0.deviceId) }
    }

    var activeTransferCount: Int {
        transfers.filter { $0.state.isActive }.count
    }

    // MARK: - User Preferences (Default: Follow System Light/Dark & OS Locale)

    var themeMode: VeloxThemeMode = .system {
        didSet { persistPreference(themeMode.rawValue, forKey: Keys.themeMode) }
    }
    var languageMode: VeloxLanguageMode = .system {
        didSet { persistPreference(languageMode.rawValue, forKey: Keys.languageMode) }
    }
    var strings: VeloxStrings {
        VeloxStrings(mode: languageMode)
    }

    var pinMiniTelemetryByDefault: Bool = false {
        didSet {
            persistPreference(pinMiniTelemetryByDefault, forKey: Keys.pinMiniTelemetryByDefault)
            pinMiniTelemetryActive = pinMiniTelemetryByDefault
        }
    }
    var pinMiniTelemetryActive: Bool = false
    var hudIdleOpacity: Double = 0.55 {
        didSet { persistPreference(hudIdleOpacity, forKey: Keys.hudIdleOpacity) }
    }
    var preferredCodec: VeloxPreferredCodec = .auto {
        didSet { persistPreference(preferredCodec.rawValue, forKey: Keys.preferredCodec) }
    }
    var defaultDisplayPreset: VeloxDisplayPreset = .native {
        didSet { persistPreference(defaultDisplayPreset.rawValue, forKey: Keys.defaultDisplayPreset) }
    }
    var maxBitrateMbps: Double = 120 {
        didSet { persistPreference(maxBitrateMbps, forKey: Keys.maxBitrateMbps) }
    }
    var defaultYuv444: Bool = false {
        didSet { persistPreference(defaultYuv444, forKey: Keys.defaultYuv444) }
    }
    var defaultHdr: Bool = false {
        didSet { persistPreference(defaultHdr, forKey: Keys.defaultHdr) }
    }
    var autoMatchResolution: Bool = true {
        didSet { persistPreference(autoMatchResolution, forKey: Keys.autoMatchResolution) }
    }
    var viewOnlyMode: Bool = false {
        didSet { persistPreference(viewOnlyMode, forKey: Keys.viewOnlyMode) }
    }
    var smartSwapCmdCtrl: Bool = true {
        didSet { persistPreference(smartSwapCmdCtrl, forKey: Keys.smartSwapCmdCtrl) }
    }
    var autoPointerLockEnabled: Bool = true {
        didSet { persistPreference(autoPointerLockEnabled, forKey: Keys.autoPointerLockEnabled) }
    }
    var hostVoiceSpeakerIntercom: Bool = false {
        didSet { persistPreference(hostVoiceSpeakerIntercom, forKey: Keys.hostVoiceSpeakerIntercom) }
    }
    var relayServerUrl: String = "" {
        didSet { persistPreference(relayServerUrl, forKey: Keys.relayServerUrl) }
    }
    var preferIPv6Direct: Bool = true {
        didSet { persistPreference(preferIPv6Direct, forKey: Keys.preferIPv6Direct) }
    }
    var enableMdnsDiscovery: Bool = true {
        didSet { persistPreference(enableMdnsDiscovery, forKey: Keys.enableMdnsDiscovery) }
    }
    var touchSensitivity: Double = 1.0 {
        didSet { persistPreference(touchSensitivity, forKey: Keys.touchSensitivity) }
    }
    var touchScrollSpeed: Double = 1.0 {
        didSet { persistPreference(touchScrollSpeed, forKey: Keys.touchScrollSpeed) }
    }
    var touchInertiaDecay: Double = 0.94 {
        didSet { persistPreference(touchInertiaDecay, forKey: Keys.touchInertiaDecay) }
    }
    var touchNaturalScroll: Bool = true {
        didSet { persistPreference(touchNaturalScroll, forKey: Keys.touchNaturalScroll) }
    }
    var touchTapToClick: Bool = true {
        didSet { persistPreference(touchTapToClick, forKey: Keys.touchTapToClick) }
    }

    // MARK: - Diagnostics & Notifications

    var diagnostics: VeloxSystemDiagnostics = VeloxSystemDiagnostics()
    var toast: VeloxToastMessage?
    var lastErrorMessage: String?

    // MARK: - Internal Engine & Media Pipelines

    let hostPipeline = VeloxHostMediaPipeline()
    let clientPipeline = VeloxClientMediaPipeline()

    private var enginePtr: OpaquePointer?
    private var isBootstrapped = false
    private var isClientSessionActive = false
    private var hostRunningBeforeLoopback = false
    private var lastHostCursorCaptured = false
    private var pollingTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?
    private var lastSyncedClipboardChangeCount: Int = NSPasteboard.general.changeCount
    private let ffiQueue = DispatchQueue(label: "com.veloxremote.macos.ffi", qos: .userInitiated)
    private let jsonDecoder = JSONDecoder()

    private enum Keys {
        static let deviceName = "velox.deviceName"
        static let hostPort = "velox.hostPort"
        static let autoHidePin = "velox.autoHidePin"
        static let themeMode = "velox.themeMode"
        static let languageMode = "velox.languageMode"
        static let pinMiniTelemetryByDefault = "velox.pinMiniTelemetryByDefault"
        static let hudIdleOpacity = "velox.hudIdleOpacity"
        static let preferredCodec = "velox.preferredCodec"
        static let defaultDisplayPreset = "velox.defaultDisplayPreset"
        static let maxBitrateMbps = "velox.maxBitrateMbps"
        static let defaultYuv444 = "velox.defaultYuv444"
        static let defaultHdr = "velox.defaultHdr"
        static let autoMatchResolution = "velox.autoMatchResolution"
        static let viewOnlyMode = "velox.viewOnlyMode"
        static let smartSwapCmdCtrl = "velox.smartSwapCmdCtrl"
        static let autoPointerLockEnabled = "velox.autoPointerLockEnabled"
        static let hostVoiceSpeakerIntercom = "velox.hostVoiceSpeakerIntercom"
        static let relayServerUrl = "velox.relayServerUrl"
        static let preferIPv6Direct = "velox.preferIPv6Direct"
        static let enableMdnsDiscovery = "velox.enableMdnsDiscovery"
        static let receiveDir = "velox.receiveDir"
        static let removedDeviceIds = "velox.removedDeviceIds"
        static let touchSensitivity = "velox.touchSensitivity"
        static let touchScrollSpeed = "velox.touchScrollSpeed"
        static let touchInertiaDecay = "velox.touchInertiaDecay"
        static let touchNaturalScroll = "velox.touchNaturalScroll"
        static let touchTapToClick = "velox.touchTapToClick"
    }

    // MARK: - Initialization & Lifecycle

    private init() {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let defaultReceive = downloads.appendingPathComponent("VeloxRemote", isDirectory: true).path
        let defaults = UserDefaults.standard
        self.receiveDirectoryPath = defaults.string(forKey: Keys.receiveDir) ?? defaultReceive

        loadPersistedPreferences()
        wireMediaPipelineCallbacks()
    }

    func bootstrapIfNeeded() {
        guard !isBootstrapped else { return }
        isBootstrapped = true

        ensureDirectoryExists(at: appSupportDirectoryPath())
        ensureDirectoryExists(at: receiveDirectoryPath)

        createEngine()
        refreshDiagnostics()
        startPollingLoops()
    }

    func shutdown() {
        pollingTask?.cancel()
        pollingTask = nil
        toastTask?.cancel()
        copyResetTask?.cancel()

        if isRecordingStream {
            isRecordingStream = false
        }

        hostPipeline.shutdownBeforeEngineDestroy()
        clientPipeline.shutdownBeforeEngineDestroy()

        if let ptr = enginePtr {
            enginePtr = nil
            vx_engine_destroy(ptr)
        }
        isHostRunning = false
        isStreamingPresented = false
        isLoopbackActive = false
    }

    private func createEngine() {
        let configPayload: [String: Any] = [
            "data_dir": appSupportDirectoryPath(),
            "device_name": localDeviceName,
            "os_type": "macos",
            "relay_addr": relayServerUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            "receive_dir": receiveDirectoryPath,
            "preferred_codec": preferredCodec.rawValue,
            "enable_mdns": enableMdnsDiscovery,
            "enable_ipv6": preferIPv6Direct,
            "enable_os_clipboard": false,
            "max_bitrate_kbps": UInt32(max(10, min(500, Int(maxBitrateMbps)))) * 1000,
        ]

        let jsonStr: String
        if let data = try? JSONSerialization.data(withJSONObject: configPayload),
           let encoded = String(data: data, encoding: .utf8)
        {
            jsonStr = encoded
        } else {
            jsonStr = "{}"
        }

        let created: OpaquePointer? = jsonStr.withCString { cStr in
            vx_engine_create(cStr)
        }

        guard let ptr = created else {
            let msg = strings.pick("核心引擎初始化失败", "Failed to initialize core engine")
            lastErrorMessage = msg
            showToast(msg, isError: true)
            return
        }

        enginePtr = ptr
        hostPipeline.attachEngine(ptr)
        clientPipeline.attachEngine(ptr)

        _ = vx_host_set_os_info(ptr, UInt32(VX_OS_MACOS))
        refreshLocalIdentity()
        applyTouchConfig()
        applyKeymapPolicy()
        applyHostVoiceIntercomPolicy()
        _ = vx_client_set_reconnect_policy(ptr, true, 30_000)

        _ = receiveDirectoryPath.withCString { dirPtr in
            vx_sync_set_receive_dir(ptr, dirPtr)
        }
    }

    private func wireMediaPipelineCallbacks() {
        // Controller applies incoming rich clipboard items on MainActor and updates
        // `lastSyncedClipboardChangeCount` synchronously to prevent echo loops.
        hostPipeline.autoSyncRichClipboardToPasteboard = false
        clientPipeline.autoSyncRichClipboardToPasteboard = false

        hostPipeline.onClipboardReceived = { [weak self] text in
            Task { @MainActor in
                self?.applyIncomingRemoteClipboard(text)
            }
        }
        hostPipeline.onClipboardImageReceived = { [weak self] data, width, height, format in
            Task { @MainActor in
                self?.applyIncomingRemoteClipboardImage(data: data, width: width, height: height, format: format)
            }
        }
        hostPipeline.onClipboardFilesReceived = { [weak self] paths in
            Task { @MainActor in
                self?.applyIncomingRemoteClipboardFiles(paths)
            }
        }
        hostPipeline.onEmergencyPrivacyUnlock = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.telemetry.privacyBlankOn = false
                self.showToast(self.strings.pick("已退出隐私黑屏", "Privacy blank unlocked"))
            }
        }
        hostPipeline.onPowerActionResult = { [weak self] _, success, detail in
            Task { @MainActor in
                guard let self else { return }
                if !success && !detail.isEmpty {
                    self.showToast(detail, isError: true)
                }
            }
        }
        hostPipeline.onError = { [weak self] message in
            Task { @MainActor in
                self?.lastErrorMessage = message
                self?.showToast(message, isError: true)
            }
        }

        clientPipeline.onClipboardReceived = { [weak self] text in
            Task { @MainActor in
                self?.applyIncomingRemoteClipboard(text)
            }
        }
        clientPipeline.onClipboardImageReceived = { [weak self] data, width, height, format in
            Task { @MainActor in
                self?.applyIncomingRemoteClipboardImage(data: data, width: width, height: height, format: format)
            }
        }
        clientPipeline.onClipboardFilesReceived = { [weak self] paths in
            Task { @MainActor in
                self?.applyIncomingRemoteClipboardFiles(paths)
            }
        }
        clientPipeline.onControllersChanged = { [weak self] names in
            Task { @MainActor in
                self?.diagnostics.connectedControllers = names
            }
        }
    }

    // MARK: - Polling Loops (4 Hz Telemetry, Events, Transfers & FS; 2 Hz Devices & Monitors)

    private func startPollingLoops() {
        pollingTask?.cancel()
        pollingTask = Task { @MainActor [weak self] in
            var tick: UInt64 = 0
            while !Task.isCancelled {
                guard let self else { break }
                self.pollTelemetryOnce()
                self.pollEventsOnce()
                self.pollTransfersOnce()
                if self.telemetry.connectionState.isConnected {
                    self.pollRemoteListingOnce()
                }
                if tick % 2 == 0 {
                    self.pollDevicesOnce()
                    if self.telemetry.connectionState.isConnected {
                        self.pollMonitorsOnce()
                    }
                }
                if tick % 2 == 0 {
                    self.checkLocalClipboardForAutoSync()
                }
                if tick % 8 == 0 && (
                    !self.diagnostics.accessibilityGranted
                        || !self.diagnostics.screenRecordingGranted
                        || !self.diagnostics.microphoneAuthorized
                ) {
                    self.refreshPermissionDiagnostics()
                }
                tick &+= 1
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func pollTelemetryOnce() {
        guard let ptr = enginePtr else { return }
        var snap = VxTelemetrySnapshot()
        if vx_engine_get_telemetry(ptr, &snap) == VX_OK {
            let next = VeloxTelemetry(snapshot: snap)
            telemetry = next

            if isHostRunning {
                hostPipeline.syncAntiSleepForConnectedClients(next.connectedClients)
            }

            // Auto-enter/exit FPS relative pointer lock when remote host cursor capture state changes
            if next.hostCursorCaptured != lastHostCursorCaptured {
                lastHostCursorCaptured = next.hostCursorCaptured
                if autoPointerLockEnabled && isStreamingPresented && !viewOnlyMode {
                    withAnimation(VeloxMotion.snappy) {
                        relativePointerLocked = next.hostCursorCaptured
                    }
                }
            }
        }
    }

    private func pollDevicesOnce() {
        guard let ptr = enginePtr else { return }
        guard let rawJsonPtr = vx_engine_poll_devices_json(ptr) else { return }
        defer { vx_string_free(rawJsonPtr) }

        let jsonStr = String(cString: rawJsonPtr)
        guard let data = jsonStr.data(using: .utf8),
              let devices = try? jsonDecoder.decode([VeloxDiscoveredDevice].self, from: data)
        else {
            return
        }

        if devices != discoveredDevices {
            discoveredDevices = devices
        }
    }

    private func pollMonitorsOnce() {
        guard let ptr = enginePtr else { return }
        guard let rawJsonPtr = vx_client_poll_monitors_json(ptr) else { return }
        defer { vx_string_free(rawJsonPtr) }

        let jsonStr = String(cString: rawJsonPtr)
        guard let data = jsonStr.data(using: .utf8),
              let monitors = try? jsonDecoder.decode([VeloxRemoteMonitor].self, from: data)
        else {
            return
        }

        if monitors != remoteMonitors {
            remoteMonitors = monitors
        }
    }

    private func pollRemoteListingOnce() {
        guard let ptr = enginePtr else { return }
        guard let rawJsonPtr = vx_fs_poll_listing_json(ptr) else { return }
        defer { vx_string_free(rawJsonPtr) }

        let jsonStr = String(cString: rawJsonPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        guard jsonStr.count > 2,
              let data = jsonStr.data(using: .utf8),
              let listing = try? jsonDecoder.decode(VeloxRemoteDirListing.self, from: data)
        else {
            return
        }

        if listing != remoteListing {
            remoteListing = listing
        }
    }

    private func pollTransfersOnce() {
        guard let ptr = enginePtr else { return }
        guard let rawJsonPtr = vx_sync_poll_transfers_json(ptr) else { return }
        defer { vx_string_free(rawJsonPtr) }

        let jsonStr = String(cString: rawJsonPtr)
        guard let data = jsonStr.data(using: .utf8),
              let list = try? jsonDecoder.decode([VeloxTransferRecord].self, from: data)
        else {
            return
        }

        let sorted = list.sorted { $0.transferId > $1.transferId }
        if sorted != transfers {
            transfers = sorted
        }
    }

    private func pollEventsOnce() {
        guard let ptr = enginePtr else { return }
        guard let rawJsonPtr = vx_engine_poll_events_json(ptr) else { return }
        defer { vx_string_free(rawJsonPtr) }

        let jsonStr = String(cString: rawJsonPtr)
        guard let data = jsonStr.data(using: .utf8),
              let events = try? jsonDecoder.decode([VeloxSessionEvent].self, from: data),
              !events.isEmpty
        else {
            return
        }

        for event in events {
            handleSessionEvent(event)
        }
    }

    private func handleSessionEvent(_ event: VeloxSessionEvent) {
        let s = strings
        switch event.type {
        case "connection_changed":
            let state = VeloxConnectionState(rawState: event.state ?? 0)
            guard isClientSessionActive || isLoopbackActive else {
                // Ignore any stray connection_changed event when no outgoing client session was initiated.
                break
            }
            if let peer = event.peerId, !peer.isEmpty {
                activePeerId = peer
            }
            if state.isConnected {
                if activePeerName.isEmpty {
                    activePeerName = activePeerId.isEmpty
                        ? s.pick("远程设备", "Remote Device")
                        : VeloxFormatting.groupedDeviceID(activePeerId)
                }
                isStreamingPresented = true
                pinMiniTelemetryActive = pinMiniTelemetryByDefault
                pollMonitorsOnce()
            } else if state == .disconnected && isStreamingPresented && !isLoopbackActive && !telemetry.reconnecting {
                isClientSessionActive = false
                isStreamingPresented = false
                relativePointerLocked = false
                lastHostCursorCaptured = false
                remoteMonitors = []
                remoteListing = .empty
                clientPipeline.stop()
                showToast(s.pick("连接已断开", "Session disconnected"))
            }

        case "file_received":
            let filename = event.filename ?? "file"
            let blake3Ok = event.blake3Ok ?? true
            showToast(
                blake3Ok
                    ? s.pick("已接收 \(filename)", "Received \(filename)")
                    : s.pick("文件校验失败：\(filename)", "Verification failed: \(filename)"),
                isError: !blake3Ok
            )

        case "file_sent":
            let filename = event.filename ?? "file"
            showToast(s.pick("已发送 \(filename)", "Sent \(filename)"))

        case "error":
            let msg = event.message ?? fetchLastEngineError() ?? s.pick("连接异常", "Connection error")
            lastErrorMessage = msg
            showToast(msg, isError: true)

        case "info":
            if let msg = event.message, !msg.isEmpty {
                showToast(msg)
            }

        default:
            break
        }
    }

    // MARK: - Local Identity & Passcode Controls

    func refreshLocalIdentity() {
        guard let ptr = enginePtr else { return }
        var idBuf = [CChar](repeating: 0, count: 64)
        var pinBuf = [CChar](repeating: 0, count: 64)
        let rc = vx_engine_get_local_identity(ptr, &idBuf, idBuf.count, &pinBuf, pinBuf.count)
        if rc == VX_OK {
            localDeviceId = String(cString: idBuf)
            localVerifyPin = String(cString: pinBuf)
        }
    }

    func refreshVerifyPin() {
        guard let ptr = enginePtr else { return }
        var pinBuf = [CChar](repeating: 0, count: 64)
        let rc = vx_engine_refresh_verify_pin(ptr, &pinBuf, pinBuf.count)
        if rc == VX_OK {
            localVerifyPin = String(cString: pinBuf)
            withAnimation(VeloxMotion.snappy) {
                pinSpinAngle += 360
            }
            showToast(strings.passcodeRefreshed)
        } else {
            showToast(fetchLastEngineError() ?? strings.pick("验证码刷新失败", "Failed to refresh passcode"), isError: true)
        }
    }

    @discardableResult
    func setCustomVerifyPin(_ pin: String) -> Bool {
        guard let ptr = enginePtr else { return false }
        let digits = pin.filter(\.isNumber)
        guard digits.count == 6 else {
            showToast(strings.pick("请输入 6 位数字验证码", "Passcode must be 6 digits"), isError: true)
            return false
        }
        let rc = digits.withCString { cStr in
            vx_engine_set_verify_pin(ptr, cStr)
        }
        if rc == VX_OK {
            localVerifyPin = digits
            showToast(strings.passcodeUpdated)
            return true
        } else {
            showToast(fetchLastEngineError() ?? strings.pick("验证码设置失败", "Invalid passcode"), isError: true)
            return false
        }
    }

    func copyLocalDeviceId() {
        copyText(localDeviceId.filter(\.isNumber), label: strings.deviceCodeCopied)
        withAnimation(VeloxMotion.snappy) {
            copyIdConfirmed = true
        }
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(VeloxMotion.snappy) {
                copyIdConfirmed = false
            }
        }
    }

    func copyLocalPin() {
        copyText(localVerifyPin, label: strings.passcodeCopied)
    }

    func copyText(_ value: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        lastSyncedClipboardChangeCount = pb.changeCount
        showToast(label)
    }

    func trustDevice(deviceId: String, trusted: Bool) {
        guard let ptr = enginePtr else { return }
        let rc = deviceId.withCString { idPtr in
            vx_engine_trust_device(ptr, idPtr, trusted)
        }
        if rc == VX_OK {
            pollDevicesOnce()
            showToast(
                trusted
                    ? strings.pick("已设为免密信任设备", "Device trusted")
                    : strings.pick("已取消信任", "Trust removed")
            )
        } else {
            showToast(fetchLastEngineError() ?? strings.pick("操作失败", "Failed to update trust"), isError: true)
        }
    }

    func removeDevice(deviceId: String) {
        if let ptr = enginePtr {
            _ = deviceId.withCString { idPtr in
                vx_engine_trust_device(ptr, idPtr, false)
            }
        }
        removedDeviceIds.insert(deviceId)
        persistPreference(Array(removedDeviceIds), forKey: Keys.removedDeviceIds)
        showToast(strings.deviceRemovedToast)
    }

    func sendWakeOnLan(macAddress: String, viaRelayPeerId: String?) {
        guard let ptr = enginePtr else { return }
        let handle = EngineHandleBox(raw: ptr)
        let mac = macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let peerId = viaRelayPeerId?.trimmingCharacters(in: .whitespacesAndNewlines)

        ffiQueue.async { [weak self] in
            let rc: Int32 = mac.withCString { macPtr in
                if let peerId, !peerId.isEmpty {
                    return peerId.withCString { peerPtr in
                        vx_net_send_wol(handle.raw, macPtr, nil, peerPtr)
                    }
                } else {
                    return vx_net_send_wol(handle.raw, macPtr, nil, nil)
                }
            }
            Task { @MainActor in
                guard let self else { return }
                if rc == VX_OK {
                    self.showToast(self.strings.wakeSignalSent)
                } else {
                    let msg = self.fetchLastEngineError() ?? self.strings.pick("远程开机发送失败", "Failed to send wake signal")
                    self.showToast(msg, isError: true)
                }
            }
        }
    }

    // MARK: - Host Lifecycle

    func toggleHost() {
        if isHostRunning {
            stopHost()
        } else {
            startHost()
        }
    }

    func startHost() {
        bootstrapIfNeeded()
        guard let ptr = enginePtr else { return }
        let handle = EngineHandleBox(raw: ptr)
        let port = hostPort
        hostPipeline.onNeedsCaptureStart = { [weak self] in
            guard let self, self.isHostRunning, !self.hostPipeline.isRunning else { return }
            if ScreenCaptureEngine.hasScreenRecordingPermission {
                self.startHostCaptureIfPermitted(config: self.makeInitialHostDisplayConfig())
            }
        }
        let hostCallbacks = HostCallbacksBox(raw: hostPipeline.makeHostCallbacks())

        _ = vx_host_set_os_info(ptr, UInt32(VX_OS_MACOS))
        applyHostVoiceIntercomPolicy()

        ffiQueue.async { [weak self] in
            let rc = vx_engine_start_host(handle.raw, port, hostCallbacks.raw)
            Task { @MainActor in
                guard let self else { return }
                if rc == VX_OK {
                    self.isHostRunning = true
                    self.lastErrorMessage = nil
                    self.showToast(self.strings.hostReady)
                    self.startHostCaptureIfPermitted(config: self.makeInitialHostDisplayConfig())
                } else {
                    let msg = self.fetchLastEngineError() ?? self.strings.pick("启动失败", "Failed to enable remote access")
                    self.lastErrorMessage = msg
                    self.isHostRunning = false
                    self.showToast(msg, isError: true)
                }
            }
        }
    }

    func stopHost() {
        guard let ptr = enginePtr else { return }
        hostPipeline.stop()
        let handle = EngineHandleBox(raw: ptr)
        ffiQueue.async { [weak self] in
            _ = vx_engine_stop_host(handle.raw)
            Task { @MainActor in
                guard let self else { return }
                self.isHostRunning = false
                self.showToast(self.strings.hostPaused)
            }
        }
    }

    private func startHostCaptureIfPermitted(config: VeloxDisplayConfig) {
        Task {
            do {
                try await hostPipeline.start(config: config)
            } catch {
                await MainActor.run {
                    self.refreshDiagnostics()
                    self.lastErrorMessage = error.localizedDescription
                    self.showToast(error.localizedDescription, isError: true)
                }
            }
        }
    }

    private func makeInitialHostDisplayConfig() -> VeloxDisplayConfig {
        let dims = defaultDisplayPreset.dimensions(nativeWidth: 0, nativeHeight: 0, nativeHz: 120)
        return VeloxDisplayConfig(
            monitorIndex: 0,
            width: defaultDisplayPreset == .native ? 0 : dims.width,
            height: defaultDisplayPreset == .native ? 0 : dims.height,
            refreshHz: dims.hz,
            virtualDisplay: false,
            privacyBlank: false,
            yuv444: defaultYuv444,
            hdr: defaultHdr
        )
    }

    // MARK: - Client Connection, Capabilities, Auto-Reconnect & Local Preview

    func connectToDevice(_ device: VeloxDiscoveredDevice, pin: String) {
        connect(target: device.deviceId, pin: pin, peerName: device.name)
    }

    func connect(target: String, pin: String, peerName: String) {
        bootstrapIfNeeded()
        guard let ptr = enginePtr else { return }
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else { return }

        lastErrorMessage = nil
        activePeerName = peerName
        activePeerId = trimmedTarget
        isClientSessionActive = true
        isLoopbackActive = false
        lastHostCursorCaptured = false
        remoteMonitors = []
        remoteListing = .empty
        telemetry.connectionState = .connecting
        selectedPreset = defaultDisplayPreset
        voiceMode = .listenOnly

        let nativeDims = currentNativeDisplayDimensions()
        _ = vx_client_set_capabilities(
            ptr,
            nativeDims.width,
            nativeDims.height,
            nativeDims.hz,
            true,
            diagnostics.av1HardwareDecodeSupported,
            diagnostics.supportsEDR,
            autoMatchResolution,
            viewOnlyMode
        )
        _ = vx_client_set_reconnect_policy(ptr, true, 30_000)
        applyKeymapPolicy()

        let handle = EngineHandleBox(raw: ptr)
        let clientCallbacks = ClientCallbacksBox(raw: clientPipeline.makeClientCallbacks())
        let sanitizedPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)

        ffiQueue.async { [weak self] in
            let rc: Int32 = trimmedTarget.withCString { targetPtr in
                sanitizedPin.withCString { pinPtr in
                    vx_engine_connect(handle.raw, targetPtr, pinPtr, clientCallbacks.raw)
                }
            }

            Task { @MainActor in
                guard let self else { return }
                if rc == VX_OK {
                    self.clientPipeline.start()
                    self.pinMiniTelemetryActive = self.pinMiniTelemetryByDefault
                    self.isStreamingPresented = true
                    if self.defaultDisplayPreset != .native {
                        self.applyDisplayPreset(self.defaultDisplayPreset)
                    }
                    self.pollMonitorsOnce()
                    self.showToast(self.strings.pick("已连接到 \(peerName)", "Connected to \(peerName)"))
                    // Ensure first IDR keyframe paints promptly after MetalStreamView mounts
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        if let self, self.isStreamingPresented {
                            self.requestKeyframe()
                        }
                        try? await Task.sleep(nanoseconds: 750_000_000)
                        if let self, self.isStreamingPresented, self.telemetry.currentFps < 1.0 {
                            self.requestKeyframe()
                        }
                    }
                } else {
                    self.isClientSessionActive = false
                    self.telemetry.connectionState = .disconnected
                    let msg = self.fetchLastEngineError() ?? self.strings.pick("连接失败", "Connection failed")
                    self.lastErrorMessage = msg
                    self.showToast(msg, isError: true)
                }
            }
        }
    }

    func startLoopback(preset: VeloxDisplayPreset = .uhd4k120) {
        bootstrapIfNeeded()
        guard let ptr = enginePtr else { return }

        let nativeDims = currentNativeDisplayDimensions()
        let dims = preset.dimensions(
            nativeWidth: nativeDims.width,
            nativeHeight: nativeDims.height,
            nativeHz: nativeDims.hz
        )

        hostRunningBeforeLoopback = isHostRunning
        lastErrorMessage = nil
        activePeerName = strings.localPreview
        activePeerId = localDeviceId
        selectedPreset = preset
        isClientSessionActive = true
        isLoopbackActive = true
        lastHostCursorCaptured = false
        remoteMonitors = []
        telemetry.connectionState = .connecting
        voiceMode = .listenOnly

        _ = vx_host_set_os_info(ptr, UInt32(VX_OS_MACOS))
        _ = vx_client_set_capabilities(
            ptr,
            dims.width,
            dims.height,
            dims.hz,
            true,
            diagnostics.av1HardwareDecodeSupported,
            diagnostics.supportsEDR,
            false,
            viewOnlyMode
        )
        applyKeymapPolicy()

        let handle = EngineHandleBox(raw: ptr)
        let hostCallbacks = HostCallbacksBox(raw: hostPipeline.makeHostCallbacks())
        let clientCallbacks = ClientCallbacksBox(raw: clientPipeline.makeClientCallbacks())

        ffiQueue.async { [weak self] in
            let rc = vx_engine_start_loopback(
                handle.raw,
                dims.width,
                dims.height,
                dims.hz,
                hostCallbacks.raw,
                clientCallbacks.raw
            )

            Task { @MainActor in
                guard let self else { return }
                if rc == VX_OK {
                    self.clientPipeline.start()
                    self.pinMiniTelemetryActive = self.pinMiniTelemetryByDefault
                    self.isStreamingPresented = true

                    let captureConfig = VeloxDisplayConfig(
                        monitorIndex: 0,
                        width: dims.width,
                        height: dims.height,
                        refreshHz: dims.hz,
                        virtualDisplay: false,
                        privacyBlank: false,
                        yuv444: self.defaultYuv444,
                        hdr: self.defaultHdr
                    )
                    self.startHostCaptureIfPermitted(config: captureConfig)
                } else {
                    self.isLoopbackActive = false
                    self.telemetry.connectionState = .disconnected
                    let msg = self.fetchLastEngineError() ?? self.strings.pick("无法启动画面预览", "Failed to start local preview")
                    self.lastErrorMessage = msg
                    self.showToast(msg, isError: true)
                }
            }
        }
    }

    /// Fixed Phase B disconnect(): disconnecting a client session NEVER stops local `isHostRunning` / `hostPipeline`.
    func disconnect() {
        guard let ptr = enginePtr else { return }
        let wasLoopback = isLoopbackActive
        let shouldPreserveHost = wasLoopback ? hostRunningBeforeLoopback : isHostRunning

        relativePointerLocked = false
        lastHostCursorCaptured = false
        isClientSessionActive = false
        isStreamingPresented = false
        isLoopbackActive = false
        remoteMonitors = []
        remoteListing = .empty

        if isRecordingStream {
            isRecordingStream = false
        }

        clientPipeline.stop()
        if wasLoopback && !shouldPreserveHost {
            hostPipeline.stop()
            isHostRunning = false
        }

        let handle = EngineHandleBox(raw: ptr)
        let port = hostPort
        let restoreHostCallbacks = shouldPreserveHost ? HostCallbacksBox(raw: hostPipeline.makeHostCallbacks()) : nil

        ffiQueue.async { [weak self] in
            _ = vx_engine_disconnect(handle.raw)
            // Keep local host listener continuously alive if Host Mode was enabled.
            if let hostCb = restoreHostCallbacks {
                _ = vx_engine_start_host(handle.raw, port, hostCb.raw)
            }
            Task { @MainActor in
                guard let self else { return }
                self.telemetry = VeloxTelemetry()
                if shouldPreserveHost {
                    self.isHostRunning = true
                }
                self.showToast(self.strings.pick("连接已断开", "Session disconnected"))
            }
        }
    }

    // MARK: - Streaming HUD Controls (§7.3.B)

    func applyDisplayPreset(_ preset: VeloxDisplayPreset) {
        selectedPreset = preset
        let nativeDims = currentNativeDisplayDimensions()
        let dims = preset.dimensions(
            nativeWidth: nativeDims.width,
            nativeHeight: nativeDims.height,
            nativeHz: nativeDims.hz
        )
        sendDisplayConfiguration(
            monitorIdx: telemetry.activeMonitor,
            width: dims.width,
            height: dims.height,
            refreshHz: dims.hz,
            virtualDisplay: telemetry.virtualDisplayOn,
            privacyBlank: telemetry.privacyBlankOn,
            yuv444: telemetry.yuv444On,
            hdr: telemetry.hdrOn
        )
    }

    func toggleYuv444() {
        let next = !telemetry.yuv444On
        telemetry.yuv444On = next
        sendCurrentDisplayConfiguration(yuv444: next)
    }

    func toggleHdr() {
        let next = !telemetry.hdrOn
        telemetry.hdrOn = next
        sendCurrentDisplayConfiguration(hdr: next)
    }

    func toggleVirtualDisplay() {
        let next = !telemetry.virtualDisplayOn
        telemetry.virtualDisplayOn = next
        sendCurrentDisplayConfiguration(virtualDisplay: next)
    }

    func togglePrivacyBlank() {
        let next = !telemetry.privacyBlankOn
        telemetry.privacyBlankOn = next
        sendCurrentDisplayConfiguration(privacyBlank: next)
    }

    func selectMonitor(_ monitorIdx: UInt32) {
        telemetry.activeMonitor = monitorIdx
        sendCurrentDisplayConfiguration(monitorIdx: monitorIdx)
    }

    private func sendCurrentDisplayConfiguration(
        monitorIdx: UInt32? = nil,
        virtualDisplay: Bool? = nil,
        privacyBlank: Bool? = nil,
        yuv444: Bool? = nil,
        hdr: Bool? = nil
    ) {
        let nativeDims = currentNativeDisplayDimensions()
        let dims = selectedPreset.dimensions(
            nativeWidth: nativeDims.width,
            nativeHeight: nativeDims.height,
            nativeHz: nativeDims.hz
        )
        let w = telemetry.remoteWidth > 0 ? telemetry.remoteWidth : dims.width
        let h = telemetry.remoteHeight > 0 ? telemetry.remoteHeight : dims.height
        let hz = telemetry.remoteHz > 0 ? telemetry.remoteHz : dims.hz

        sendDisplayConfiguration(
            monitorIdx: monitorIdx ?? telemetry.activeMonitor,
            width: w,
            height: h,
            refreshHz: hz,
            virtualDisplay: virtualDisplay ?? telemetry.virtualDisplayOn,
            privacyBlank: privacyBlank ?? telemetry.privacyBlankOn,
            yuv444: yuv444 ?? telemetry.yuv444On,
            hdr: hdr ?? telemetry.hdrOn
        )
    }

    private func sendDisplayConfiguration(
        monitorIdx: UInt32,
        width: UInt32,
        height: UInt32,
        refreshHz: UInt32,
        virtualDisplay: Bool,
        privacyBlank: Bool,
        yuv444: Bool,
        hdr: Bool
    ) {
        guard let ptr = enginePtr else { return }
        _ = vx_client_configure_display(
            ptr,
            monitorIdx,
            width,
            height,
            refreshHz,
            virtualDisplay,
            privacyBlank,
            yuv444,
            hdr
        )
    }

    func setVoiceMode(_ mode: VeloxVoiceMode) {
        voiceMode = mode
        guard let ptr = enginePtr else { return }
        switch mode {
        case .listenOnly:
            clientPipeline.setLocalAudioMuted(false)
            clientPipeline.setMicPassthroughEnabled(false)
            telemetry.hostAudioMuted = false
            telemetry.micPassthroughOn = false
            _ = vx_client_configure_audio(ptr, false, false)
        case .voiceTalk:
            if !diagnostics.microphoneAuthorized {
                requestMicrophonePermission()
            }
            clientPipeline.setLocalAudioMuted(false)
            clientPipeline.setMicPassthroughEnabled(true)
            telemetry.hostAudioMuted = false
            telemetry.micPassthroughOn = true
            _ = vx_client_configure_audio(ptr, false, true)
        case .muted:
            clientPipeline.setLocalAudioMuted(true)
            clientPipeline.setMicPassthroughEnabled(false)
            telemetry.hostAudioMuted = true
            telemetry.micPassthroughOn = false
            _ = vx_client_configure_audio(ptr, true, false)
        }
        showToast(mode.label(using: strings))
    }

    func toggleSmartSwapCmdCtrl() {
        smartSwapCmdCtrl.toggle()
        applyKeymapPolicy()
    }

    func applyKeymapPolicy() {
        guard let ptr = enginePtr else { return }
        _ = vx_client_set_keymap_policy(ptr, smartSwapCmdCtrl)
    }

    func applyHostVoiceIntercomPolicy() {
        hostPipeline.setVoiceIntercomSpeakerMode(hostVoiceSpeakerIntercom)
    }

    func captureStreamScreenshot() {
        do {
            let savedURL = try clientPipeline.captureScreenshotPNG()
            showToast("\(strings.hudScreenshotSaved) · \(savedURL.lastPathComponent)")
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription
                ?? strings.pick("当前尚无可用画面帧", "No decoded video frame available yet")
            showToast(msg, isError: true)
        }
    }

    func toggleStreamRecording() {
        if isRecordingStream || clientPipeline.isRecording {
            isRecordingStream = false
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let savedURL = try await self.clientPipeline.stopRecording()
                    self.showToast("\(self.strings.hudRecordingSaved) · \(savedURL.lastPathComponent)")
                } catch {
                    let msg = (error as? LocalizedError)?.errorDescription
                        ?? self.strings.pick("录屏保存失败", "Failed to save recording")
                    self.showToast(msg, isError: true)
                }
            }
        } else {
            do {
                _ = try clientPipeline.startRecording()
                isRecordingStream = true
                showToast(strings.hudRecordStart)
            } catch {
                isRecordingStream = false
                let msg = (error as? LocalizedError)?.errorDescription
                    ?? strings.pick("无法启动录屏", "Failed to start recording")
                showToast(msg, isError: true)
            }
        }
    }

    func sendRemotePowerAction(_ action: VeloxPowerAction) {
        guard let ptr = enginePtr else { return }
        let rc = vx_client_send_power_action(ptr, action.rawValue)
        if rc == VX_OK {
            showToast(strings.hudPowerSent)
        } else {
            showToast(fetchLastEngineError() ?? strings.pick("电源指令发送失败", "Failed to send power action"), isError: true)
        }
    }

    func requestKeyframe() {
        guard let ptr = enginePtr else { return }
        _ = vx_client_request_keyframe(ptr)
        showToast(strings.pick("已刷新画面", "Frame refreshed"))
    }

    func sendComboHotkey(_ combo: VeloxComboHotkey) {
        guard let ptr = enginePtr else { return }
        let (codes, mods) = combo.keyCodesAndModifiers
        codes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            _ = vx_client_send_combo_keys(ptr, base, buf.count, mods)
        }
        showToast(strings.pick("已发送 \(combo.label)", "Sent \(combo.label)"))
    }

    // MARK: - Pointer, Cross-OS Keyboard & Stylus Pen Forwarding

    func sendPointer(
        x: Float,
        y: Float,
        buttonMask: UInt32,
        wheelX: Float,
        wheelY: Float,
        isRelative: Bool
    ) {
        guard let ptr = enginePtr, !viewOnlyMode else { return }
        _ = vx_client_send_pointer(ptr, x, y, buttonMask, wheelX, wheelY, isRelative)
    }

    func sendKeyboard(keyCode: UInt32, modifiers: UInt32, pressed: Bool) {
        guard let ptr = enginePtr, !viewOnlyMode else { return }
        _ = vx_client_send_keyboard_ex(ptr, UInt32(VX_KEY_DOMAIN_MACOS_CG), keyCode, modifiers, pressed)
    }

    func sendPen(
        normX: Float,
        normY: Float,
        pressure: Float,
        tiltX: Float,
        tiltY: Float,
        twist: Float,
        buttons: UInt32,
        phase: UInt32,
        isEraser: Bool
    ) {
        guard let ptr = enginePtr, !viewOnlyMode else { return }
        _ = vx_client_send_pen(
            ptr,
            normX,
            normY,
            pressure,
            tiltX,
            tiltY,
            twist,
            buttons,
            phase,
            isEraser
        )
    }

    // MARK: - Rich Clipboard Sync (Text + PNG Image + File URLs)

    func syncLocalClipboardToRemote() {
        guard let ptr = enginePtr else { return }
        let pb = NSPasteboard.general
        lastSyncedClipboardChangeCount = pb.changeCount

        if pushPasteboardContents(pb, to: ptr) {
            showToast(strings.pick("已同步剪贴板", "Clipboard synced"))
        } else {
            showToast(fetchLastEngineError() ?? strings.pick("本地剪贴板为空", "Clipboard is empty"))
        }
    }

    private func checkLocalClipboardForAutoSync() {
        guard isStreamingPresented, let ptr = enginePtr else { return }
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastSyncedClipboardChangeCount else { return }
        lastSyncedClipboardChangeCount = currentCount
        _ = pushPasteboardContents(pb, to: ptr)
    }

    private func pushPasteboardContents(_ pb: NSPasteboard, to ptr: OpaquePointer) -> Bool {
        _ = pb
        return VeloxClipboardBridge.pushSystemPasteboard(to: ptr)
    }

    private func applyIncomingRemoteClipboard(_ text: String) {
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastSyncedClipboardChangeCount = pb.changeCount
    }

    private func applyIncomingRemoteClipboardImage(
        data: Data,
        width: UInt32,
        height: UInt32,
        format: UInt32
    ) {
        guard !data.isEmpty else { return }
        VeloxClipboardBridge.applyImageToSystemPasteboard(
            data: data,
            width: width,
            height: height,
            format: format
        )
        lastSyncedClipboardChangeCount = NSPasteboard.general.changeCount
    }

    private func applyIncomingRemoteClipboardFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        VeloxClipboardBridge.applyFilePathsToSystemPasteboard(paths: paths)
        lastSyncedClipboardChangeCount = NSPasteboard.general.changeCount
    }

    // MARK: - Bidirectional Remote File Explorer & Async Folder Transfers (§7.1)

    func requestRemoteDirectory(_ remotePath: String) {
        guard let ptr = enginePtr else { return }
        let handle = EngineHandleBox(raw: ptr)
        ffiQueue.async {
            _ = remotePath.withCString { pathPtr in
                vx_fs_request_list_dir(handle.raw, pathPtr)
            }
        }
    }

    func pushLocalPath(_ localPath: String, remoteSaveDir: String = "") {
        guard let ptr = enginePtr else { return }
        let handle = EngineHandleBox(raw: ptr)
        let targetDir = remoteSaveDir

        ffiQueue.async { [weak self] in
            var transferId: UInt64 = 0
            let rc: Int32 = localPath.withCString { localPtr in
                if targetDir.isEmpty {
                    return vx_sync_push_path(handle.raw, localPtr, nil, &transferId)
                } else {
                    return targetDir.withCString { remotePtr in
                        vx_sync_push_path(handle.raw, localPtr, remotePtr, &transferId)
                    }
                }
            }
            Task { @MainActor in
                guard let self else { return }
                if rc == VX_OK {
                    self.pollTransfersOnce()
                } else {
                    let msg = self.fetchLastEngineError() ?? self.strings.pick("上传启动失败", "Upload failed")
                    self.showToast(msg, isError: true)
                }
            }
        }
    }

    func pullRemotePath(_ remotePath: String) {
        guard let ptr = enginePtr else { return }
        ensureDirectoryExists(at: receiveDirectoryPath)
        let handle = EngineHandleBox(raw: ptr)
        let saveDir = receiveDirectoryPath

        ffiQueue.async { [weak self] in
            var transferId: UInt64 = 0
            let rc: Int32 = remotePath.withCString { remotePtr in
                saveDir.withCString { localDirPtr in
                    vx_sync_pull_path(handle.raw, remotePtr, localDirPtr, &transferId)
                }
            }
            Task { @MainActor in
                guard let self else { return }
                if rc == VX_OK {
                    self.pollTransfersOnce()
                } else {
                    let msg = self.fetchLastEngineError() ?? self.strings.pick("下载启动失败", "Download failed")
                    self.showToast(msg, isError: true)
                }
            }
        }
    }

    func controlTransfer(id transferId: UInt64, action: UInt32) {
        guard let ptr = enginePtr else { return }
        _ = vx_sync_control_transfer(ptr, transferId, action)
        pollTransfersOnce()
    }

    func pickAndSendFiles(remoteSaveDir: String = "") {
        let panel = NSOpenPanel()
        panel.title = strings.chooseFilesButton
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            for url in panel.urls {
                pushLocalPath(url.path, remoteSaveDir: remoteSaveDir)
            }
        }
    }

    func sendFiles(urls: [URL]) {
        for url in urls {
            pushLocalPath(url.path, remoteSaveDir: remoteListing.path)
        }
    }

    func chooseReceiveDirectory() {
        let panel = NSOpenPanel()
        panel.title = strings.receiveFolderLabel
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url {
            receiveDirectoryPath = url.path
            persistPreference(receiveDirectoryPath, forKey: Keys.receiveDir)
            if let ptr = enginePtr {
                _ = receiveDirectoryPath.withCString { dirPtr in
                    vx_sync_set_receive_dir(ptr, dirPtr)
                }
            }
            showToast(strings.pick("接收目录已更新", "Receive folder updated"))
        }
    }

    func openReceiveDirectory() {
        ensureDirectoryExists(at: receiveDirectoryPath)
        NSWorkspace.shared.open(URL(fileURLWithPath: receiveDirectoryPath))
    }

    // MARK: - Relay, Touch Physics & Diagnostics

    func applyRelayServer(_ addr: String) {
        let trimmed = addr.trimmingCharacters(in: .whitespacesAndNewlines)
        relayServerUrl = trimmed
        guard let ptr = enginePtr else { return }
        let rc = trimmed.withCString { cStr in
            vx_engine_set_relay_server(ptr, cStr)
        }
        if rc == VX_OK {
            showToast(trimmed.isEmpty ? strings.pick("已清除中继地址", "Relay server cleared") : strings.pick("中继地址已保存", "Relay server saved"))
        } else {
            showToast(fetchLastEngineError() ?? strings.pick("保存失败", "Failed to save relay"), isError: true)
        }
    }

    func applyTouchConfig() {
        guard let ptr = enginePtr else { return }
        _ = vx_client_set_touch_config(
            ptr,
            Float(touchSensitivity),
            Float(touchScrollSpeed),
            Float(touchInertiaDecay),
            touchNaturalScroll,
            touchTapToClick
        )
    }

    func refreshDiagnostics() {
        diagnostics = VeloxDiagnosticsProbe.runLiveDiagnostics()
    }

    func refreshPermissionDiagnostics() {
        var updated = diagnostics
        VeloxDiagnosticsProbe.refreshPermissionFlags(into: &updated)
        if updated != diagnostics {
            diagnostics = updated
        }
    }

    func openScreenRecordingSettings() {
        VeloxDiagnosticsProbe.openScreenRecordingPreferences()
    }

    func openAccessibilitySettings() {
        VeloxDiagnosticsProbe.openAccessibilityPreferences()
    }

    func requestAccessibilityPrompt() {
        // Trigger system TCC registration prompt first, then navigate straight to Privacy & Security -> Accessibility.
        let trusted = VeloxDiagnosticsProbe.promptAccessibilityTrust()
        refreshPermissionDiagnostics()
        if !trusted {
            VeloxDiagnosticsProbe.openAccessibilityPreferences()
        }
    }

    func requestMicrophonePermission() {
        VeloxDiagnosticsProbe.requestMicrophonePermission { [weak self] granted in
            Task { @MainActor in
                self?.refreshDiagnostics()
                if !granted {
                    VeloxDiagnosticsProbe.openMicrophonePreferences()
                }
            }
        }
    }

    // MARK: - Helpers

    func showToast(_ message: String, isError: Bool = false) {
        withAnimation(VeloxMotion.snappy) {
            toast = VeloxToastMessage(message: message, isError: isError)
        }
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(VeloxMotion.snappy) {
                toast = nil
            }
        }
    }

    private func fetchLastEngineError() -> String? {
        guard let ptr = enginePtr else { return nil }
        var buf = [CChar](repeating: 0, count: 512)
        if vx_engine_get_last_error(ptr, &buf, buf.count) == VX_OK {
            let text = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return nil
    }

    private func currentNativeDisplayDimensions() -> (width: UInt32, height: UInt32, hz: UInt32) {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2.0
        let size = screen?.frame.size ?? CGSize(width: 1920, height: 1080)
        let w = UInt32(max(1280, Int((size.width * scale).rounded())))
        let h = UInt32(max(720, Int((size.height * scale).rounded())))
        let hz = UInt32(max(60, min(240, screen?.maximumFramesPerSecond ?? 120)))
        return (w, h, hz)
    }

    private func appSupportDirectoryPath() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("VeloxRemote", isDirectory: true).path
    }

    private func ensureDirectoryExists(at path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    private func loadPersistedPreferences() {
        let d = UserDefaults.standard
        if let name = d.string(forKey: Keys.deviceName), !name.isEmpty {
            localDeviceName = name
        }
        let savedPort = d.integer(forKey: Keys.hostPort)
        if savedPort > 0 && savedPort <= Int(UInt16.max) {
            hostPort = UInt16(savedPort)
        }
        autoHidePin = d.bool(forKey: Keys.autoHidePin)
        isPinRevealed = !autoHidePin

        if let rawTheme = d.string(forKey: Keys.themeMode), let mode = VeloxThemeMode(rawValue: rawTheme) {
            themeMode = mode
        }
        if let rawLang = d.string(forKey: Keys.languageMode), let lang = VeloxLanguageMode(rawValue: rawLang) {
            languageMode = lang
        }
        pinMiniTelemetryByDefault = d.bool(forKey: Keys.pinMiniTelemetryByDefault)
        pinMiniTelemetryActive = pinMiniTelemetryByDefault
        if d.object(forKey: Keys.hudIdleOpacity) != nil {
            hudIdleOpacity = min(max(d.double(forKey: Keys.hudIdleOpacity), 0.25), 0.95)
        }
        if let rawCodec = d.string(forKey: Keys.preferredCodec), let codec = VeloxPreferredCodec(rawValue: rawCodec) {
            preferredCodec = codec
        }
        if let rawPreset = d.string(forKey: Keys.defaultDisplayPreset), let preset = VeloxDisplayPreset(rawValue: rawPreset) {
            defaultDisplayPreset = preset
        }
        if d.object(forKey: Keys.maxBitrateMbps) != nil {
            maxBitrateMbps = min(max(d.double(forKey: Keys.maxBitrateMbps), 10), 500)
        }
        defaultYuv444 = d.bool(forKey: Keys.defaultYuv444)
        defaultHdr = d.bool(forKey: Keys.defaultHdr)
        if d.object(forKey: Keys.autoMatchResolution) != nil {
            autoMatchResolution = d.bool(forKey: Keys.autoMatchResolution)
        }
        viewOnlyMode = d.bool(forKey: Keys.viewOnlyMode)
        if d.object(forKey: Keys.smartSwapCmdCtrl) != nil {
            smartSwapCmdCtrl = d.bool(forKey: Keys.smartSwapCmdCtrl)
        }
        if d.object(forKey: Keys.autoPointerLockEnabled) != nil {
            autoPointerLockEnabled = d.bool(forKey: Keys.autoPointerLockEnabled)
        }
        hostVoiceSpeakerIntercom = d.bool(forKey: Keys.hostVoiceSpeakerIntercom)
        relayServerUrl = d.string(forKey: Keys.relayServerUrl) ?? ""
        if let removed = d.stringArray(forKey: Keys.removedDeviceIds) {
            removedDeviceIds = Set(removed)
        }
        if d.object(forKey: Keys.preferIPv6Direct) != nil {
            preferIPv6Direct = d.bool(forKey: Keys.preferIPv6Direct)
        }
        if d.object(forKey: Keys.enableMdnsDiscovery) != nil {
            enableMdnsDiscovery = d.bool(forKey: Keys.enableMdnsDiscovery)
        }
        if d.object(forKey: Keys.touchSensitivity) != nil {
            touchSensitivity = min(max(d.double(forKey: Keys.touchSensitivity), 0.5), 3.0)
        }
        if d.object(forKey: Keys.touchScrollSpeed) != nil {
            touchScrollSpeed = min(max(d.double(forKey: Keys.touchScrollSpeed), 0.5), 3.0)
        }
        if d.object(forKey: Keys.touchInertiaDecay) != nil {
            touchInertiaDecay = min(max(d.double(forKey: Keys.touchInertiaDecay), 0.85), 0.98)
        }
        if d.object(forKey: Keys.touchNaturalScroll) != nil {
            touchNaturalScroll = d.bool(forKey: Keys.touchNaturalScroll)
        }
        if d.object(forKey: Keys.touchTapToClick) != nil {
            touchTapToClick = d.bool(forKey: Keys.touchTapToClick)
        }
    }

    private func persistPreference(_ value: Any, forKey key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
