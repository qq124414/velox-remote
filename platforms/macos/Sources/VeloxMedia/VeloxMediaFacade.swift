import AppKit
import Carbon
import CoreGraphics
import CVeloxCore
import Foundation
import ImageIO
import IOKit.pwr_mgt
import Metal
import MetalKit
import UniformTypeIdentifiers

// MARK: - Shared Display Configuration & Presets

/// High-level display stream configuration mirroring `vx_client_configure_display` / `on_configure_display`.
public struct VeloxDisplayConfig: Sendable, Equatable {
    public var monitorIndex: UInt32
    public var width: UInt32
    public var height: UInt32
    public var refreshHz: UInt32
    public var virtualDisplay: Bool
    public var privacyBlank: Bool
    public var yuv444: Bool
    public var hdr: Bool

    public init(
        monitorIndex: UInt32 = 0,
        width: UInt32 = 0,
        height: UInt32 = 0,
        refreshHz: UInt32 = 120,
        virtualDisplay: Bool = false,
        privacyBlank: Bool = false,
        yuv444: Bool = false,
        hdr: Bool = false
    ) {
        self.monitorIndex = monitorIndex
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.virtualDisplay = virtualDisplay
        self.privacyBlank = privacyBlank
        self.yuv444 = yuv444
        self.hdr = hdr
    }

    public static let native = VeloxDisplayConfig(width: 0, height: 0, refreshHz: 120)
    public static let uhd4K120 = VeloxDisplayConfig(width: 3840, height: 2160, refreshHz: 120)
    public static let qhd2K170 = VeloxDisplayConfig(width: 2560, height: 1440, refreshHz: 170)
    public static let fhd1080P60 = VeloxDisplayConfig(width: 1920, height: 1080, refreshHz: 60)
    public static let combinedAllMonitors = VeloxDisplayConfig(
        monitorIndex: UInt32(VX_MONITOR_ALL_COMBINED),
        width: 0,
        height: 0,
        refreshHz: 60
    )
}

// MARK: - macOS TCC & Hardware Capabilities Diagnostics

/// Live macOS TCC permissions and Apple Silicon hardware media capabilities for Settings Diagnostics.
public struct VeloxMediaDiagnostics: Sendable, Equatable {
    public let screenRecordingGranted: Bool
    public let accessibilityTrusted: Bool
    public let microphoneAuthorized: Bool
    public let virtualDisplaySupported: Bool
    public let hardwareHEVCEncoderAvailable: Bool
    public let hardwareHEVCDecoderAvailable: Bool
    public let hardwareAV1DecoderAvailable: Bool
    public let metalDeviceName: String
    public let supportsEDR: Bool
    public let connectedControllers: [String]
    public let virtualAudioSinkName: String?
    public let monitors: [VeloxMonitorDescriptor]
    public let antiSleepSupported: Bool

    public static func collect() -> VeloxMediaDiagnostics {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        let supportsEDR = NSScreen.screens.contains {
            $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0
        }
        let virtualID = VxVirtualDisplayManager.shared().activeDisplayID
        return VeloxMediaDiagnostics(
            screenRecordingGranted: ScreenCaptureEngine.hasScreenRecordingPermission,
            accessibilityTrusted: HostInputInjector.isAccessibilityTrusted(prompt: false),
            microphoneAuthorized: OpusAudioEngine.isMicrophoneAuthorized,
            virtualDisplaySupported: VxVirtualDisplayManager.shared().isSupported,
            hardwareHEVCEncoderAvailable: VideoToolboxEncoder.isHardwareHEVCEncoderAvailable(),
            hardwareHEVCDecoderAvailable: VideoToolboxDecoder.isHardwareDecodeSupported(for: .hevc),
            hardwareAV1DecoderAvailable: VideoToolboxDecoder.isHardwareDecodeSupported(for: .av1),
            metalDeviceName: mtlDevice?.name ?? "Unavailable",
            supportsEDR: supportsEDR,
            connectedControllers: GameControllerBridge.currentlyConnectedControllerNames,
            virtualAudioSinkName: OpusAudioEngine.detectVirtualAudioSink()?.name,
            monitors: ScreenCaptureEngine.enumerateMonitorDescriptors(virtualDisplayID: virtualID),
            antiSleepSupported: true
        )
    }

    public static func currentPermissions() -> (screenRecording: Bool, accessibility: Bool, microphone: Bool) {
        (
            screenRecording: ScreenCaptureEngine.hasScreenRecordingPermission,
            accessibility: HostInputInjector.isAccessibilityTrusted(prompt: false),
            microphone: OpusAudioEngine.isMicrophoneAuthorized
        )
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        ScreenCaptureEngine.requestScreenRecordingPermission()
    }

    @discardableResult
    public static func requestAccessibilityPermission() -> Bool {
        HostInputInjector.isAccessibilityTrusted(prompt: true)
    }

    public static func requestMicrophonePermission(completion: @escaping @Sendable (Bool) -> Void) {
        OpusAudioEngine.requestMicrophonePermission(completion: completion)
    }
}

// MARK: - Canonical Win32 VK Keycodes for Cross-OS HUD Quick Combos

public enum VeloxComboKeyCodes {
    public static let tab: UInt32 = 0x09
    public static let space: UInt32 = 0x20
    public static let forwardDelete: UInt32 = 0x2E
    public static let escape: UInt32 = 0x1B
    public static let keyD: UInt32 = 0x44
    public static let keyL: UInt32 = 0x4C
    public static let keyQ: UInt32 = 0x51
}

// MARK: - Rich Clipboard Bridge (`NSPasteboard` <-> `vx_sync_push_clipboard_*`)

/// Bridges macOS `NSPasteboard` rich content (PNG/TIFF images, file URLs, UTF-8 text)
/// bidirectionally with `vx_core` clipboard callbacks & push functions.
public enum VeloxClipboardBridge {
    /// Applies a received PNG (`VX_IMAGE_FORMAT_PNG`) or RGBA8 (`VX_IMAGE_FORMAT_RGBA8`) image
    /// directly onto `NSPasteboard.general` on the main thread.
    public static func applyImageToSystemPasteboard(
        data: Data,
        width: UInt32,
        height: UInt32,
        format: UInt32
    ) {
        guard !data.isEmpty else { return }

        let pngData: Data?
        if format == UInt32(VX_IMAGE_FORMAT_PNG) {
            pngData = data
        } else if format == UInt32(VX_IMAGE_FORMAT_RGBA8), width > 0, height > 0 {
            pngData = encodeRGBA8ToPNG(data: data, width: Int(width), height: Int(height))
        } else {
            pngData = nil
        }

        guard let finalPng = pngData, let nsImage = NSImage(data: finalPng) else { return }
        let tiffData = nsImage.tiffRepresentation

        let writeWork = {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(finalPng, forType: .png)
            if let tiff = tiffData {
                pb.setData(tiff, forType: .tiff)
            }
        }
        if Thread.isMainThread {
            writeWork()
        } else {
            DispatchQueue.main.async(execute: writeWork)
        }
    }

    /// Writes received local file paths onto `NSPasteboard.general` as file URLs (only existing paths).
    public static func applyFilePathsToSystemPasteboard(paths: [String]) {
        let urls = paths
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) as NSURL }
        guard !urls.isEmpty else { return }

        let writeWork = {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls)
        }
        if Thread.isMainThread {
            writeWork()
        } else {
            DispatchQueue.main.async(execute: writeWork)
        }
    }

    /// Reads the current macOS `NSPasteboard.general` (files -> image -> text priority)
    /// and pushes it into `vx_core` (`vx_sync_push_clipboard_files`, `_image`, or `_text`).
    @discardableResult
    public static func pushSystemPasteboard(to engine: OpaquePointer) -> Bool {
        let pb = NSPasteboard.general

        // 1. File URLs
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            let paths = fileURLs.map(\.path)
            if let jsonData = try? JSONEncoder().encode(paths),
               let jsonStr = String(data: jsonData, encoding: .utf8) {
                let rc = jsonStr.withCString { vx_sync_push_clipboard_files(engine, $0) }
                if rc == VX_OK { return true }
            }
        }

        // 2. PNG / TIFF Image
        if let pngData = pb.data(forType: .png), !pngData.isEmpty,
           let rep = NSBitmapImageRep(data: pngData) {
            let w = UInt32(max(1, rep.pixelsWide))
            let h = UInt32(max(1, rep.pixelsHigh))
            let rc: Int32 = pngData.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return VX_ERR_INVALID_ARG }
                return vx_sync_push_clipboard_image(engine, base, rawBuf.count, w, h, UInt32(VX_IMAGE_FORMAT_PNG))
            }
            if rc == VX_OK { return true }
        } else if let tiffData = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiffData),
                  let pngData = rep.representation(using: .png, properties: [:]) {
            let w = UInt32(max(1, rep.pixelsWide))
            let h = UInt32(max(1, rep.pixelsHigh))
            let rc: Int32 = pngData.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return VX_ERR_INVALID_ARG }
                return vx_sync_push_clipboard_image(engine, base, rawBuf.count, w, h, UInt32(VX_IMAGE_FORMAT_PNG))
            }
            if rc == VX_OK { return true }
        }

        // 3. UTF-8 Text
        if let text = pb.string(forType: .string), !text.isEmpty {
            let rc = text.withCString { vx_sync_push_clipboard_text(engine, $0) }
            return rc == VX_OK
        }

        return false
    }

    public static func parsePathsJSON(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths
    }

    private static func encodeRGBA8ToPNG(data: Data, width: Int, height: Int) -> Data? {
        let expectedBytes = width * height * 4
        guard data.count >= expectedBytes else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return outData as Data
    }
}

// MARK: - Host Anti-Sleep (`IOPMAssertion`) Controller

private final class HostAntiSleepController {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var active: Bool = false

    deinit {
        release()
    }

    var isActive: Bool {
        lock.withLock { active }
    }

    func acquire() {
        lock.withLock {
            guard !active else { return }
            var id: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Velox Remote active streaming session" as CFString,
                &id
            )
            if status == kIOReturnSuccess {
                assertionID = id
                active = true
            }
        }
    }

    func release() {
        lock.withLock {
            guard active else { return }
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            active = false
        }
    }
}

// MARK: - Host Media Pipeline Facade

private final class HostCallbackBox: @unchecked Sendable {
    weak var pipeline: VeloxHostMediaPipeline?
}

/// Complete macOS Host Media Coordinator wiring all 12 `VxHostCallbacks`:
/// - `vx_host_set_os_info(engine, VX_OS_MACOS)` + `IOPMAssertion` anti-sleep while clients are connected
/// - `ScreenCaptureEngine` (NV12/4:4:4/HDR10, Idle VRR dirty-rects, rich monitor JSON, `VX_MONITOR_ALL_COMBINED`, blackout `excludingWindows`)
/// - `VideoToolboxEncoder` (`vx_host_push_video_frame` + `vx_host_report_encode_latency`)
/// - `HardwareCursorTracker` (`CGCursorIsVisible` -> `vx_host_set_cursor_captured` + `vx_host_push_cursor`)
/// - `OpusAudioEngine` (`vx_push_audio_packet`, CoreAudio speaker mute, virtual mic loopback routing / opt-in Voice Intercom)
/// - `VirtualDisplayManager` (`CGVirtualDisplay` + `sharingType = .none` + `CGEvent.tapCreate` local input lock w/ `Cmd+Opt+Ctrl+P`)
/// - `HostInputInjector` (`CGEventPost` magic-tagged `0x56454C58`, `on_inject_text` Unicode, `VX_INPUT_PEN` pressure/tilt, `on_power_action`)
/// - Rich clipboard sync (`on_clipboard_image` / `on_clipboard_files` <-> `NSPasteboard`)
/// - Per-session teardown on `on_client_disconnected(remaining_clients == 0)`.
public final class VeloxHostMediaPipeline: @unchecked Sendable {
    public let captureEngine = ScreenCaptureEngine()
    public let virtualDisplayManager = VirtualDisplayManager()
    public let cursorTracker = HardwareCursorTracker()
    public let encoder: VideoToolboxEncoder
    public let audioEngine: OpusAudioEngine
    public let inputInjector = HostInputInjector()

    public var onClipboardReceived: ((String) -> Void)?
    public var onClipboardImageReceived: ((_ data: Data, _ width: UInt32, _ height: UInt32, _ format: UInt32) -> Void)?
    public var onClipboardFilesReceived: (([String]) -> Void)?
    public var onDisplayConfigApplied: ((VeloxDisplayConfig) -> Void)?
    public var onMonitorsChanged: ((_ monitorCount: Int, _ activeMonitor: Int) -> Void)?
    public var onClientDisconnected: ((_ remainingClients: UInt32) -> Void)?
    public var onPowerActionResult: ((_ action: UInt32, _ success: Bool, _ detail: String) -> Void)?
    public var onEmergencyPrivacyUnlock: (() -> Void)?
    public var onNeedsCaptureStart: (() -> Void)?
    public var onError: ((String) -> Void)?

    /// Automatically writes incoming clipboard images & file URLs to `NSPasteboard.general`.
    public var autoSyncRichClipboardToPasteboard: Bool = true

    private let lock = NSLock()
    private let configQueue = DispatchQueue(label: "com.veloxremote.media.host.config", qos: .userInitiated)
    private let callbackBox = HostCallbackBox()
    private let antiSleep = HostAntiSleepController()

    private var enginePtr: OpaquePointer?
    private var currentConfig = VeloxDisplayConfig.native
    private var running: Bool = false
    private var activeTask: Task<Void, Never>?

    public init(engine: OpaquePointer? = nil) {
        self.enginePtr = engine
        self.encoder = VideoToolboxEncoder(engine: engine)
        self.audioEngine = OpusAudioEngine(engine: engine)
        self.callbackBox.pipeline = self
        if let engine = engine {
            _ = vx_host_set_os_info(engine, UInt32(VX_OS_MACOS))
        }
        wireInternalComponents()
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.withLock { running }
    }

    public var isAntiSleepActive: Bool {
        antiSleep.isActive
    }

    public var isLocalInputLocked: Bool {
        virtualDisplayManager.isLocalInputLocked
    }

    public var isVoiceIntercomSpeakerModeEnabled: Bool {
        audioEngine.isVoiceIntercomSpeakerModeEnabled
    }

    public var virtualMicSinkName: String? {
        audioEngine.virtualMicSinkName
    }

    public var monitorCount: Int {
        captureEngine.currentMonitorCount
    }

    public var monitors: [VeloxMonitorDescriptor] {
        captureEngine.currentMonitors
    }

    public var activeDisplayConfig: VeloxDisplayConfig {
        lock.withLock { currentConfig }
    }

    public func setVoiceIntercomSpeakerMode(_ enabled: Bool) {
        audioEngine.setVoiceIntercomSpeakerMode(enabled)
    }

    public func attachEngine(_ engine: OpaquePointer?) {
        lock.withLock {
            enginePtr = engine
        }
        captureEngine.setEngine(engine)
        cursorTracker.setEngine(engine)
        encoder.setEngine(engine)
        audioEngine.setEngine(engine)
        if let engine = engine {
            _ = vx_host_set_os_info(engine, UInt32(VX_OS_MACOS))
        }
    }

    /// Synchronizes `IOPMAssertion` anti-sleep directly with live `connected_clients` telemetry.
    public func syncAntiSleepForConnectedClients(_ connectedClients: UInt32) {
        if connectedClients > 0 {
            antiSleep.acquire()
        } else {
            antiSleep.release()
        }
    }

    /// Returns a panic-safe, strictly non-blocking `VxHostCallbacks` struct wiring all 12 host callbacks.
    public func makeHostCallbacks() -> VxHostCallbacks {
        let ctxPtr = Unmanaged.passUnretained(callbackBox).toOpaque()
        return VxHostCallbacks(
            user_ctx: ctxPtr,
            on_request_keyframe: { ctx in
                guard let ctx = ctx else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.markClientActiveIfConnected()
                box.pipeline?.requestKeyframe()
            },
            on_target_bitrate: { ctx, targetKbps, targetFps in
                guard let ctx = ctx else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.markClientActiveIfConnected()
                box.pipeline?.updateTargetBitrate(kbps: targetKbps, fps: targetFps)
            },
            on_configure_display: { ctx, monitorIdx, width, height, refreshHz, virtualDisplay, privacyBlank, yuv444, hdr in
                guard let ctx = ctx else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.markClientActiveIfConnected()
                let next = VeloxDisplayConfig(
                    monitorIndex: monitorIdx,
                    width: width,
                    height: height,
                    refreshHz: refreshHz > 0 ? refreshHz : 120,
                    virtualDisplay: virtualDisplay,
                    privacyBlank: privacyBlank,
                    yuv444: yuv444,
                    hdr: hdr
                )
                box.pipeline?.reconfigureDisplay(next)
            },
            on_inject_input: { ctx, eventPtr in
                guard let ctx = ctx, let eventPtr = eventPtr else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.markClientActiveIfConnected()
                box.pipeline?.inputInjector.inject(eventPtr.pointee)
            },
            on_clipboard_text: { ctx, utf8Ptr in
                guard let ctx = ctx, let utf8Ptr = utf8Ptr else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let text = String(cString: utf8Ptr)
                DispatchQueue.main.async {
                    box.pipeline?.onClipboardReceived?(text)
                }
            },
            on_audio_packet: { ctx, opusPtr, opusLen, sampleRate, channels, ptsUs, isMic in
                guard let ctx = ctx, let opusPtr = opusPtr, opusLen > 0, isMic else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.handleIncomingClientMicPacket(
                    pointer: opusPtr,
                    length: Int(opusLen),
                    sampleRate: sampleRate,
                    channels: channels,
                    ptsUs: ptsUs
                )
            },
            on_configure_audio: { ctx, muteHostSpeakers, enableMicPassthrough in
                guard let ctx = ctx else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.reconfigureAudio(
                    muteHostSpeakers: muteHostSpeakers,
                    enableMicPassthrough: enableMicPassthrough
                )
            },
            on_inject_text: { ctx, utf8Ptr in
                guard let ctx = ctx, let utf8Ptr = utf8Ptr else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let text = String(cString: utf8Ptr)
                box.pipeline?.inputInjector.injectText(text)
            },
            on_clipboard_image: { ctx, dataPtr, dataLen, width, height, format in
                guard let ctx = ctx, let dataPtr = dataPtr, dataLen > 0 else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let copied = Data(bytes: dataPtr, count: Int(dataLen))
                box.pipeline?.handleIncomingClipboardImage(
                    data: copied,
                    width: width,
                    height: height,
                    format: format
                )
            },
            on_clipboard_files: { ctx, pathsJsonPtr in
                guard let ctx = ctx, let pathsJsonPtr = pathsJsonPtr else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let json = String(cString: pathsJsonPtr)
                box.pipeline?.handleIncomingClipboardFiles(json: json)
            },
            on_client_disconnected: { ctx, remainingClients in
                guard let ctx = ctx else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.handleClientDisconnected(remainingClients: remainingClients)
            },
            on_power_action: { ctx, powerAction in
                guard let ctx = ctx else { return }
                let box = Unmanaged<HostCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.inputInjector.executePowerAction(powerAction)
            }
        )
    }

    /// Starts macOS ScreenCaptureKit + VideoToolbox + Cursor + System Audio capture pipeline.
    public func start(config: VeloxDisplayConfig = .native) async throws {
        let engine: OpaquePointer? = lock.withLock {
            currentConfig = config
            running = true
            return enginePtr
        }

        if let engine = engine {
            _ = vx_host_set_os_info(engine, UInt32(VX_OS_MACOS))
            var snap = VxTelemetrySnapshot()
            if vx_engine_get_telemetry(engine, &snap) == VX_OK && snap.connected_clients > 0 {
                antiSleep.acquire()
            }
        }

        let preferredDisplayID = applyVirtualAndPrivacyDisplayConfig(config)
        let isCombined = (config.monitorIndex == UInt32(VX_MONITOR_ALL_COMBINED))
        let captureConfig = CaptureStreamConfiguration(
            displayIndex: isCombined ? 0 : Int(config.monitorIndex),
            preferredDisplayID: isCombined ? 0 : preferredDisplayID,
            width: Int(config.width),
            height: Int(config.height),
            refreshHz: Int(max(5, min(240, config.refreshHz))),
            yuv444: config.yuv444,
            hdr: config.hdr,
            captureAudio: true,
            combinedAllMonitors: isCombined,
            excludedWindowIDs: virtualDisplayManager.blackoutWindowIDs,
            virtualDisplayID: virtualDisplayManager.activeVirtualDisplayID
        )

        do {
            try await captureEngine.start(config: captureConfig, engine: engine)
        } catch {
            lock.withLock {
                running = false
            }
            antiSleep.release()
            virtualDisplayManager.teardownAll()
            throw error
        }

        let targetID = captureEngine.currentDisplayID
        let bounds = captureEngine.currentDesktopBounds
        if isCombined {
            inputInjector.setTargetDesktopBounds(bounds)
            cursorTracker.setTargetDesktopBounds(bounds)
        } else {
            inputInjector.setTargetDisplay(targetID)
            cursorTracker.setTargetDisplay(targetID)
        }

        cursorTracker.start(
            engine: engine,
            displayID: targetID,
            pollHz: Int(max(60, min(170, config.refreshHz)))
        )

        let appliedCb = onDisplayConfigApplied
        DispatchQueue.main.async {
            appliedCb?(config)
        }
    }

    /// Dynamically updates capture resolution, Hz, monitor / combined view, virtual display, privacy blank, 4:4:4, or HDR.
    public func reconfigureDisplay(_ config: VeloxDisplayConfig) {
        let (isActive, prevTask): (Bool, Task<Void, Never>?) = lock.withLock {
            currentConfig = config
            return (running, activeTask)
        }

        guard isActive else { return }

        let task = Task { [weak self] in
            await prevTask?.value
            guard let self = self, self.isRunning else { return }

            let isCombined = (config.monitorIndex == UInt32(VX_MONITOR_ALL_COMBINED))
            let preferredDisplayID = self.applyVirtualAndPrivacyDisplayConfig(config)
            if config.virtualDisplay && preferredDisplayID != 0 {
                // Allow CoreGraphics ~80ms to register newly created virtual display in SCShareableContent.
                try? await Task.sleep(nanoseconds: 80_000_000)
            }

            let captureConfig = CaptureStreamConfiguration(
                displayIndex: isCombined ? 0 : Int(config.monitorIndex),
                preferredDisplayID: isCombined ? 0 : preferredDisplayID,
                width: Int(config.width),
                height: Int(config.height),
                refreshHz: Int(max(5, min(240, config.refreshHz))),
                yuv444: config.yuv444,
                hdr: config.hdr,
                captureAudio: true,
                combinedAllMonitors: isCombined,
                excludedWindowIDs: self.virtualDisplayManager.blackoutWindowIDs,
                virtualDisplayID: self.virtualDisplayManager.activeVirtualDisplayID
            )

            do {
                try await self.captureEngine.reconfigure(captureConfig)
                let activeID = self.captureEngine.currentDisplayID
                let bounds = self.captureEngine.currentDesktopBounds
                if self.captureEngine.isCombinedModeActive {
                    self.inputInjector.setTargetDesktopBounds(bounds)
                    self.cursorTracker.setTargetDesktopBounds(bounds)
                } else {
                    self.inputInjector.setTargetDisplay(activeID)
                    self.cursorTracker.setTargetDisplay(activeID)
                }
                self.encoder.requestKeyframe()
                self.cursorTracker.forceNextShapeUpload()

                let cb = self.onDisplayConfigApplied
                DispatchQueue.main.async {
                    cb?(config)
                }
            } catch {
                let errCb = self.onError
                let msg = error.localizedDescription
                DispatchQueue.main.async {
                    errCb?(msg)
                }
            }
        }

        lock.withLock {
            activeTask = task
        }
    }

    public func reconfigureAudio(muteHostSpeakers: Bool, enableMicPassthrough: Bool) {
        configQueue.async { [weak self] in
            guard let self = self else { return }
            self.audioEngine.setHostSpeakersMuted(muteHostSpeakers)
            if enableMicPassthrough {
                self.audioEngine.startHostMicOutput()
            } else {
                self.audioEngine.stopHostMicOutput()
            }
        }
    }

    public func requestKeyframe() {
        if !isRunning {
            let cb = onNeedsCaptureStart
            DispatchQueue.main.async {
                cb?()
            }
        }
        encoder.requestKeyframe()
        cursorTracker.forceNextShapeUpload()
    }

    public func updateTargetBitrate(kbps: UInt32, fps: UInt32) {
        encoder.updateRateControl(bitrateKbps: kbps, fps: fps)
        if fps > 0 {
            let clamped = Int(max(5, min(240, fps)))
            Task { [weak self] in
                await self?.captureEngine.updateTargetFps(clamped)
            }
        }
    }

    public func stop() {
        let task: Task<Void, Never>? = lock.withLock {
            running = false
            let prev = activeTask
            activeTask = nil
            return prev
        }

        task?.cancel()
        antiSleep.release()
        cursorTracker.stop()
        audioEngine.stopAll()
        encoder.invalidate()
        virtualDisplayManager.teardownAll()

        let capture = captureEngine
        Task {
            await capture.stop()
        }
    }

    /// Synchronously detaches the `VxEngine*` pointer and drains all media worker queues
    /// so `vx_engine_destroy` can be called immediately afterwards with zero use-after-free risk.
    public func shutdownBeforeEngineDestroy() {
        attachEngine(nil)
        stop()
    }

    // MARK: - Internal Wiring & Per-Session Lifecycle

    private func markClientActiveIfConnected() {
        let engine = lock.withLock { enginePtr }
        if let engine = engine {
            var snap = VxTelemetrySnapshot()
            if vx_engine_get_telemetry(engine, &snap) == VX_OK && snap.connected_clients > 0 {
                antiSleep.acquire()
                return
            }
        }
        if isRunning {
            antiSleep.acquire()
        }
    }

    private func handleClientDisconnected(remainingClients: UInt32) {
        let cb = onClientDisconnected
        DispatchQueue.main.async {
            cb?(remainingClients)
        }

        guard remainingClients == 0 else { return }

        // Per-session automatic cleanup when the last client disconnects:
        // release anti-sleep, restore physical speakers, disable privacy blank & input lock,
        // and tear down temporary virtual display cleanly.
        antiSleep.release()

        configQueue.async { [weak self] in
            guard let self = self else { return }
            self.audioEngine.setHostSpeakersMuted(false)
            self.audioEngine.stopHostMicOutput()

            let needsDisplayRestore: Bool = self.lock.withLock {
                let prev = self.currentConfig
                let changed = prev.virtualDisplay || prev.privacyBlank ||
                    prev.monitorIndex == UInt32(VX_MONITOR_ALL_COMBINED)
                if changed {
                    self.currentConfig.virtualDisplay = false
                    self.currentConfig.privacyBlank = false
                    if self.currentConfig.monitorIndex == UInt32(VX_MONITOR_ALL_COMBINED) {
                        self.currentConfig.monitorIndex = 0
                    }
                }
                return changed
            }

            self.virtualDisplayManager.teardownAll()

            if needsDisplayRestore && self.isRunning {
                let restored = self.lock.withLock { self.currentConfig }
                self.reconfigureDisplay(restored)
            }
        }
    }

    private func handleIncomingClipboardImage(
        data: Data,
        width: UInt32,
        height: UInt32,
        format: UInt32
    ) {
        if autoSyncRichClipboardToPasteboard {
            VeloxClipboardBridge.applyImageToSystemPasteboard(
                data: data,
                width: width,
                height: height,
                format: format
            )
        }
        let cb = onClipboardImageReceived
        DispatchQueue.main.async {
            cb?(data, width, height, format)
        }
    }

    private func handleIncomingClipboardFiles(json: String) {
        let paths = VeloxClipboardBridge.parsePathsJSON(json)
        if autoSyncRichClipboardToPasteboard && !paths.isEmpty {
            VeloxClipboardBridge.applyFilePathsToSystemPasteboard(paths: paths)
        }
        let cb = onClipboardFilesReceived
        DispatchQueue.main.async {
            cb?(paths)
        }
    }

    private func wireInternalComponents() {
        captureEngine.onVideoFrame = { [weak self] frame in
            self?.encoder.encode(frame: frame)
        }
        captureEngine.onAudioSampleBuffer = { [weak self] sampleBuffer in
            self?.audioEngine.ingestHostSystemAudio(sampleBuffer: sampleBuffer)
        }
        captureEngine.onMonitorsUpdated = { [weak self] count, activeIdx, displayID in
            if self?.captureEngine.isCombinedModeActive != true {
                self?.inputInjector.setTargetDisplay(displayID)
                self?.cursorTracker.setTargetDisplay(displayID)
            }
            let cb = self?.onMonitorsChanged
            DispatchQueue.main.async {
                cb?(count, activeIdx)
            }
        }
        captureEngine.onDesktopBoundsUpdated = { [weak self] bounds, isCombined in
            if isCombined {
                self?.inputInjector.setTargetDesktopBounds(bounds)
                self?.cursorTracker.setTargetDesktopBounds(bounds)
            } else {
                self?.inputInjector.setTargetDesktopBounds(nil)
                self?.cursorTracker.setTargetDesktopBounds(nil)
            }
        }
        captureEngine.onStreamError = { [weak self] error in
            let cb = self?.onError
            let msg = error.localizedDescription
            DispatchQueue.main.async {
                cb?(msg)
            }
        }
        virtualDisplayManager.onBlackoutWindowsChanged = { [weak self] windowIDs in
            guard let self = self else { return }
            Task {
                await self.captureEngine.updateExcludedWindows(windowIDs)
            }
        }
        virtualDisplayManager.onEmergencyPrivacyUnlock = { [weak self] in
            guard let self = self else { return }
            self.lock.withLock {
                self.currentConfig.privacyBlank = false
            }
            self.onEmergencyPrivacyUnlock?()
        }
        inputInjector.onPowerActionResult = { [weak self] action, success, detail in
            self?.onPowerActionResult?(action, success, detail)
        }
    }

    private func applyVirtualAndPrivacyDisplayConfig(_ config: VeloxDisplayConfig) -> CGDirectDisplayID {
        var virtualID: CGDirectDisplayID = 0
        if config.virtualDisplay {
            let targetW = config.width > 0 ? config.width : 2560
            let targetH = config.height > 0 ? config.height : 1440
            let targetHz = Double(max(30, min(240, config.refreshHz)))
            virtualID = virtualDisplayManager.ensureVirtualDisplay(
                width: targetW,
                height: targetH,
                refreshHz: targetHz,
                hiDPI: true
            )
        } else if virtualDisplayManager.activeVirtualDisplayID != 0 {
            virtualDisplayManager.destroyVirtualDisplay()
        }

        virtualDisplayManager.setPrivacyBlankEnabled(config.privacyBlank, excludeDisplayID: virtualID)
        return virtualID
    }

    private func handleIncomingClientMicPacket(
        pointer: UnsafePointer<UInt8>,
        length: Int,
        sampleRate: UInt32,
        channels: UInt16,
        ptsUs: UInt64
    ) {
        audioEngine.startHostMicOutput()
        audioEngine.receiveOpusPacket(
            pointer: pointer,
            length: length,
            sampleRate: sampleRate,
            channels: channels,
            ptsUs: ptsUs,
            isMic: true
        )
    }
}

// MARK: - Client Media Pipeline Facade

private final class ClientCallbackBox: @unchecked Sendable {
    weak var pipeline: VeloxClientMediaPipeline?
}

/// Complete macOS Client Media Coordinator wiring all 7 `VxClientCallbacks`:
/// - `on_video_frame` -> `VideoToolboxDecoder` (reporting decode latency) -> zero-copy `MetalStreamRenderer`
/// - `on_cursor_update` -> `MetalStreamRenderer` hardware cursor quad overlay
/// - `on_audio_packet` -> `OpusAudioEngine` (`AudioToolbox` Opus -> `AVAudioEngine` + MP4 recorder audio tap)
/// - Client mic passthrough -> `vx_push_audio_packet(..., is_mic: true)`
/// - `GameControllerBridge` (`GCController` -> `vx_client_send_gamepad` + `on_rumble` -> `CoreHaptics`)
/// - Rich clipboard sync (`on_clipboard_text`, `on_clipboard_image`, `on_clipboard_files` <-> `NSPasteboard`)
/// - Local one-tap PNG screenshot & hardware `AVAssetWriter` MP4 stream recording.
public final class VeloxClientMediaPipeline: @unchecked Sendable {
    public let renderer: MetalStreamRenderer?
    public let decoder: VideoToolboxDecoder
    public let audioEngine: OpusAudioEngine
    public let gamepadBridge: GameControllerBridge

    public var onClipboardReceived: ((String) -> Void)?
    public var onClipboardImageReceived: ((_ data: Data, _ width: UInt32, _ height: UInt32, _ format: UInt32) -> Void)?
    public var onClipboardFilesReceived: (([String]) -> Void)?
    public var onVideoFormatChanged: ((_ width: UInt32, _ height: UInt32, _ isYuv444: Bool, _ isHdr: Bool) -> Void)?
    public var onControllersChanged: (([String]) -> Void)?

    /// Automatically writes received clipboard images onto `NSPasteboard.general`.
    public var autoSyncRichClipboardToPasteboard: Bool = true

    private let lock = NSLock()
    private let callbackBox = ClientCallbackBox()
    private var enginePtr: OpaquePointer?

    public init(engine: OpaquePointer? = nil) {
        self.enginePtr = engine
        self.renderer = MetalStreamRenderer()
        self.decoder = VideoToolboxDecoder(engine: engine)
        self.audioEngine = OpusAudioEngine(engine: engine)
        self.gamepadBridge = GameControllerBridge(engine: engine)
        self.callbackBox.pipeline = self
        if let engine = engine {
            _ = vx_host_set_os_info(engine, UInt32(VX_OS_MACOS))
        }
        wireInternalComponents()
    }

    deinit {
        stop()
    }

    public func attachEngine(_ engine: OpaquePointer?) {
        lock.withLock {
            enginePtr = engine
        }
        decoder.setEngine(engine)
        audioEngine.setEngine(engine)
        gamepadBridge.setEngine(engine)
        if let engine = engine {
            _ = vx_host_set_os_info(engine, UInt32(VX_OS_MACOS))
        }
    }

    /// Creates a pre-configured `VeloxMetalStreamView` bound to this pipeline's zero-copy `MetalStreamRenderer`.
    public func makeMetalView(frame: NSRect = .zero) -> VeloxMetalStreamView {
        VeloxMetalStreamView(frame: frame, renderer: renderer)
    }

    /// Captures a one-tap lossless PNG screenshot of the live remote stream (`~/Pictures/VeloxRemote/`).
    public func captureScreenshotPNG(to url: URL? = nil) throws -> URL {
        guard let renderer = renderer else {
            throw StreamCaptureOutputError.noVideoFrameAvailable
        }
        return try renderer.captureScreenshotPNG(to: url)
    }

    /// Returns raw lossless PNG bytes of the latest decoded frame.
    public func captureScreenshotPNGData() -> Data? {
        renderer?.captureScreenshotPNGData()
    }

    public var isRecording: Bool {
        renderer?.isRecording ?? false
    }

    public var activeRecordingURL: URL? {
        renderer?.activeRecordingURL
    }

    public var recordingDurationSeconds: TimeInterval {
        renderer?.recordingDurationSeconds ?? 0
    }

    /// Starts hardware `AVAssetWriter` MP4 local stream recording (`~/Movies/VeloxRemote/`).
    public func startRecording(to url: URL? = nil) throws -> URL {
        guard let renderer = renderer else {
            throw StreamCaptureOutputError.writerFailed("Metal renderer unavailable")
        }
        return try renderer.startRecording(to: url)
    }

    /// Stops and finalizes the active MP4 stream recording.
    public func stopRecording() async throws -> URL {
        guard let renderer = renderer else {
            throw StreamCaptureOutputError.notRecording
        }
        return try await renderer.stopRecording()
    }

    /// Returns a panic-safe, strictly non-blocking `VxClientCallbacks` struct wiring all 7 client callbacks.
    public func makeClientCallbacks() -> VxClientCallbacks {
        let ctxPtr = Unmanaged.passUnretained(callbackBox).toOpaque()
        return VxClientCallbacks(
            user_ctx: ctxPtr,
            on_video_frame: { ctx, nalPtr, nalLen, width, height, ptsUs, flags in
                guard let ctx = ctx, let nalPtr = nalPtr, nalLen > 0 else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.decoder.submitAnnexBFrame(
                    pointer: nalPtr,
                    length: Int(nalLen),
                    width: width,
                    height: height,
                    ptsUs: ptsUs,
                    flags: flags
                )
            },
            on_cursor_update: { ctx, normX, normY, visible, shapeHash, width, height, hotX, hotY, bgraPtr, bgraLen in
                guard let ctx = ctx else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.renderer?.updateCursor(
                    normX: normX,
                    normY: normY,
                    visible: visible,
                    shapeHash: shapeHash,
                    width: width,
                    height: height,
                    hotX: hotX,
                    hotY: hotY,
                    bgraPointer: bgraPtr,
                    bgraLength: Int(bgraLen)
                )
            },
            on_audio_packet: { ctx, opusPtr, opusLen, sampleRate, channels, ptsUs, isMic in
                guard let ctx = ctx, let opusPtr = opusPtr, opusLen > 0 else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.audioEngine.receiveOpusPacket(
                    pointer: opusPtr,
                    length: Int(opusLen),
                    sampleRate: sampleRate,
                    channels: channels,
                    ptsUs: ptsUs,
                    isMic: isMic
                )
            },
            on_clipboard_text: { ctx, utf8Ptr in
                guard let ctx = ctx, let utf8Ptr = utf8Ptr else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let text = String(cString: utf8Ptr)
                DispatchQueue.main.async {
                    box.pipeline?.onClipboardReceived?(text)
                }
            },
            on_rumble: { ctx, gamepadId, lowFreq, highFreq, durationMs in
                guard let ctx = ctx else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                box.pipeline?.gamepadBridge.triggerRumble(
                    gamepadId: gamepadId,
                    lowFreq: lowFreq,
                    highFreq: highFreq,
                    durationMs: durationMs
                )
            },
            on_clipboard_image: { ctx, dataPtr, dataLen, width, height, format in
                guard let ctx = ctx, let dataPtr = dataPtr, dataLen > 0 else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let copied = Data(bytes: dataPtr, count: Int(dataLen))
                box.pipeline?.handleIncomingClipboardImage(
                    data: copied,
                    width: width,
                    height: height,
                    format: format
                )
            },
            on_clipboard_files: { ctx, pathsJsonPtr in
                guard let ctx = ctx, let pathsJsonPtr = pathsJsonPtr else { return }
                let box = Unmanaged<ClientCallbackBox>.fromOpaque(ctx).takeUnretainedValue()
                let json = String(cString: pathsJsonPtr)
                box.pipeline?.handleIncomingClipboardFiles(json: json)
            }
        )
    }

    public func start() {
        audioEngine.startPlayback()
        gamepadBridge.start(engine: currentEngine())
    }

    public func stop() {
        if let activeRenderer = renderer, activeRenderer.isRecording {
            Task {
                _ = try? await activeRenderer.stopRecording()
            }
        }
        gamepadBridge.stop()
        audioEngine.stopAll()
        decoder.reset()
        renderer?.reset()
    }

    /// Synchronously detaches the `VxEngine*` pointer and drains all media worker queues
    /// so `vx_engine_destroy` can be called immediately afterwards with zero use-after-free risk.
    public func shutdownBeforeEngineDestroy() {
        attachEngine(nil)
        stop()
    }

    public func setLocalAudioMuted(_ muted: Bool) {
        audioEngine.setLocalPlaybackMuted(muted)
    }

    public func setMicPassthroughEnabled(_ enabled: Bool) {
        audioEngine.setMicPassthroughEnabled(enabled)
    }

    private func currentEngine() -> OpaquePointer? {
        lock.withLock { enginePtr }
    }

    private func handleIncomingClipboardImage(
        data: Data,
        width: UInt32,
        height: UInt32,
        format: UInt32
    ) {
        if autoSyncRichClipboardToPasteboard {
            VeloxClipboardBridge.applyImageToSystemPasteboard(
                data: data,
                width: width,
                height: height,
                format: format
            )
        }
        let cb = onClipboardImageReceived
        DispatchQueue.main.async {
            cb?(data, width, height, format)
        }
    }

    private func handleIncomingClipboardFiles(json: String) {
        let paths = VeloxClipboardBridge.parsePathsJSON(json)
        let cb = onClipboardFilesReceived
        DispatchQueue.main.async {
            cb?(paths)
        }
    }

    private func wireInternalComponents() {
        decoder.onDecodedFrame = { [weak self] decoded in
            self?.renderer?.submitDecodedFrame(decoded)
        }
        audioEngine.onDecodedPlaybackPCM = { [weak self] pcmPtr, floatCount in
            self?.renderer?.appendRecordingAudioPCM(pcmPtr, floatCount: floatCount)
        }
        renderer?.onVideoFormatChanged = { [weak self] w, h, yuv444, hdr in
            self?.onVideoFormatChanged?(w, h, yuv444, hdr)
        }
        gamepadBridge.onControllersChanged = { [weak self] names in
            DispatchQueue.main.async {
                self?.onControllersChanged?(names)
            }
        }
    }
}
