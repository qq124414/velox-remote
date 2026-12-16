import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import CVeloxCore
import Foundation
import Metal
import QuartzCore
import ScreenCaptureKit

/// Rich monitor metadata serialized to `vx_host_set_monitors_json` (matches Rust `MonitorInfo`).
public struct VeloxMonitorDescriptor: Sendable, Equatable, Codable {
    public let index: UInt32
    public let id: String
    public let name: String
    public let width: UInt32
    public let height: UInt32
    public let hz: UInt32
    public let isPrimary: Bool
    public let isVirtual: Bool

    enum CodingKeys: String, CodingKey {
        case index
        case id
        case name
        case width
        case height
        case hz
        case isPrimary = "is_primary"
        case isVirtual = "is_virtual"
    }

    public init(
        index: UInt32,
        id: String,
        name: String,
        width: UInt32,
        height: UInt32,
        hz: UInt32,
        isPrimary: Bool,
        isVirtual: Bool
    ) {
        self.index = index
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.hz = hz
        self.isPrimary = isPrimary
        self.isVirtual = isVirtual
    }
}

/// Configuration for macOS ScreenCaptureKit video + system audio capture.
public struct CaptureStreamConfiguration: Sendable, Equatable {
    public var displayIndex: Int
    public var preferredDisplayID: CGDirectDisplayID
    public var width: Int
    public var height: Int
    public var refreshHz: Int
    public var yuv444: Bool
    public var hdr: Bool
    public var captureAudio: Bool
    /// When `true` (corresponding to `VX_MONITOR_ALL_COMBINED`), composites all active displays into one unified view.
    public var combinedAllMonitors: Bool
    /// Window IDs explicitly excluded from `SCContentFilter` (e.g. Privacy Blank overlay windows).
    public var excludedWindowIDs: Set<CGWindowID>
    /// Active virtual display ID (used to flag `is_virtual: true` in `vx_host_set_monitors_json`).
    public var virtualDisplayID: CGDirectDisplayID

    public init(
        displayIndex: Int = 0,
        preferredDisplayID: CGDirectDisplayID = 0,
        width: Int = 0,
        height: Int = 0,
        refreshHz: Int = 120,
        yuv444: Bool = false,
        hdr: Bool = false,
        captureAudio: Bool = true,
        combinedAllMonitors: Bool = false,
        excludedWindowIDs: Set<CGWindowID> = [],
        virtualDisplayID: CGDirectDisplayID = 0
    ) {
        self.displayIndex = displayIndex
        self.preferredDisplayID = preferredDisplayID
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.yuv444 = yuv444
        self.hdr = hdr
        self.captureAudio = captureAudio
        self.combinedAllMonitors = combinedAllMonitors
        self.excludedWindowIDs = excludedWindowIDs
        self.virtualDisplayID = virtualDisplayID
    }
}

/// Zero-copy GPU-backed frame captured directly by ScreenCaptureKit.
public struct CapturedVideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let presentationTimeStamp: CMTime
    public let duration: CMTime
    public let captureTimestampSeconds: Double
    public let width: Int
    public let height: Int
    public let yuv444: Bool
    public let hdr: Bool
}

public enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case noDisplaysAvailable
    case failedToStart(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "macOS Screen Recording permission is not granted."
        case .noDisplaysAvailable:
            return "No active macOS displays available for ScreenCaptureKit."
        case .failedToStart(let reason):
            return "ScreenCaptureKit failed to start: \(reason)"
        }
    }
}

/// Real zero-copy ScreenCaptureKit capture engine supporting:
/// - NV12 (`420YpCbCr8BiPlanarVideoRange`), 4:4:4 (`444YpCbCr8/10BiPlanarVideoRange`), and HDR10 (`420YpCbCr10BiPlanarVideoRange`)
/// - Up to 170Hz+ frame intervals (`minimumFrameInterval`) and live Idle VRR target FPS throttling
/// - Explicit blackout window exclusion (`SCContentFilter(display:excludingWindows:)`)
/// - Rich monitor metadata (`vx_host_set_monitors_json`) and multi-monitor combined desktop (`VX_MONITOR_ALL_COMBINED`)
/// - Dirty-rect inspection (`SCStreamFrameInfo.dirtyRects` / `.idle`) -> `vx_host_notify_frame_dirty`
/// - Native system audio capture (`capturesAudio = true`, `excludesCurrentProcessAudio = true`).
public final class ScreenCaptureEngine: NSObject, @unchecked Sendable {
    public var onVideoFrame: ((CapturedVideoFrame) -> Void)?
    public var onAudioSampleBuffer: ((CMSampleBuffer) -> Void)?
    public var onMonitorsUpdated: ((_ monitorCount: Int, _ activeIndex: Int, _ displayID: CGDirectDisplayID) -> Void)?
    public var onDesktopBoundsUpdated: ((_ bounds: CGRect, _ isCombined: Bool) -> Void)?
    public var onStreamError: ((Error) -> Void)?

    private let stateLock = NSLock()
    private let videoQueue = DispatchQueue(
        label: "com.veloxremote.media.sck.video",
        qos: .userInteractive
    )
    private let audioQueue = DispatchQueue(
        label: "com.veloxremote.media.sck.audio",
        qos: .userInteractive
    )

    private var stream: SCStream?
    private var auxiliaryStreams: [CGDirectDisplayID: SCStream] = [:]
    private var streamToDisplayID: [ObjectIdentifier: CGDirectDisplayID] = [:]
    private var latestCombinedFrames: [CGDirectDisplayID: CVPixelBuffer] = [:]
    private var combinedDisplayBounds: [CGDirectDisplayID: CGRect] = [:]
    private var combinedUnionBounds: CGRect = .zero
    private var combinedOutputSize: (width: Int, height: Int) = (0, 0)
    private var combinedPool: CVPixelBufferPool?
    private let ciContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }
        return CIContext(options: [.cacheIntermediates: false])
    }()

    private var activeConfig = CaptureStreamConfiguration()
    private var activeDisplayID: CGDirectDisplayID = CGMainDisplayID()
    private var activeDisplayIndex: Int = 0
    private var activeMonitorCount: Int = 1
    private var activeMonitors: [VeloxMonitorDescriptor] = []
    private var activeYuv444: Bool = false
    private var activeHdr: Bool = false
    private var activeCombinedMode: Bool = false
    private var activeRefreshHz: Int = 120
    private var running: Bool = false
    private var enginePtr: OpaquePointer?

    public override init() {
        super.init()
    }

    public static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Enumerates live macOS display descriptors synchronously via CoreGraphics + AppKit.
    public static func enumerateMonitorDescriptors(
        virtualDisplayID: CGDirectDisplayID = 0
    ) -> [VeloxMonitorDescriptor] {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displayIDs, &count) == .success, count > 0 else {
            return []
        }

        let nameByID = screenLocalizedNamesByDisplayID()
        let mainID = CGMainDisplayID()
        var result: [VeloxMonitorDescriptor] = []
        result.reserveCapacity(Int(count))

        for idx in 0..<Int(count) {
            let did = displayIDs[idx]
            let mode = CGDisplayCopyDisplayMode(did)
            let pw = UInt32(max(320, mode?.pixelWidth ?? CGDisplayPixelsWide(did)))
            let ph = UInt32(max(240, mode?.pixelHeight ?? CGDisplayPixelsHigh(did)))
            let rawHz = mode?.refreshRate ?? 0
            let hz = UInt32(rawHz >= 1.0 ? rawHz.rounded() : 60.0)
            let isVirtual = (virtualDisplayID != 0 && did == virtualDisplayID)
            let fallbackName = isVirtual ? "Velox Virtual Display" : "Display \(idx + 1)"
            let name = nameByID[did] ?? fallbackName
            result.append(
                VeloxMonitorDescriptor(
                    index: UInt32(idx),
                    id: String(did),
                    name: name,
                    width: pw,
                    height: ph,
                    hz: hz,
                    isPrimary: did == mainID,
                    isVirtual: isVirtual
                )
            )
        }
        return result
    }

    public var currentDisplayID: CGDirectDisplayID {
        stateLock.withLock { activeDisplayID }
    }

    public var currentMonitorCount: Int {
        stateLock.withLock { activeMonitorCount }
    }

    public var currentMonitors: [VeloxMonitorDescriptor] {
        stateLock.withLock { activeMonitors }
    }

    public var currentDesktopBounds: CGRect {
        stateLock.withLock {
            if activeCombinedMode && !combinedUnionBounds.isEmpty {
                return combinedUnionBounds
            }
            return CGDisplayBounds(activeDisplayID)
        }
    }

    public var isCombinedModeActive: Bool {
        stateLock.withLock { activeCombinedMode }
    }

    public var isRunning: Bool {
        stateLock.withLock { running }
    }

    public func setEngine(_ engine: OpaquePointer?) {
        stateLock.withLock {
            enginePtr = engine
        }
    }

    /// Reports measured capture+encode latency to `vx_core` telemetry.
    public func reportEncodeLatency(ms: Float) {
        let engine: OpaquePointer? = stateLock.withLock { enginePtr }
        if let engine = engine, ms.isFinite, ms >= 0 {
            vx_host_report_encode_latency(engine, ms)
        }
    }

    /// Pushes current monitor descriptors via `vx_host_set_monitors_json` & `vx_host_set_monitors`.
    public func publishMonitorsMetadata(engine: OpaquePointer? = nil, virtualDisplayID: CGDirectDisplayID = 0) {
        let descriptors = Self.enumerateMonitorDescriptors(virtualDisplayID: virtualDisplayID)
        let targetEngine = engine ?? stateLock.withLock { enginePtr }
        let activeIdx = stateLock.withLock { activeDisplayIndex }
        stateLock.withLock {
            activeMonitors = descriptors
            activeMonitorCount = max(1, descriptors.count)
        }
        Self.pushMonitorsToCore(
            engine: targetEngine,
            descriptors: descriptors,
            activeIndex: activeIdx,
            isCombined: stateLock.withLock { activeCombinedMode }
        )
    }

    public func start(config: CaptureStreamConfiguration, engine: OpaquePointer? = nil) async throws {
        await stop()

        stateLock.withLock {
            enginePtr = engine
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !Self.hasScreenRecordingPermission {
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.failedToStart(error.localizedDescription)
        }

        let displays = content.displays
        guard !displays.isEmpty else {
            throw ScreenCaptureError.noDisplaysAvailable
        }

        let excludedWindows = Self.matchingSCWindows(in: content, windowIDs: config.excludedWindowIDs)
        let descriptors = Self.buildDescriptors(from: displays, virtualDisplayID: config.virtualDisplayID)

        // Multi-monitor combined virtual desktop path (`VX_MONITOR_ALL_COMBINED`).
        if config.combinedAllMonitors && displays.count > 1 {
            try await startCombinedStreams(
                displays: displays,
                descriptors: descriptors,
                excludedWindows: excludedWindows,
                config: config
            )
            return
        }

        let (targetDisplay, resolvedIndex) = resolveTargetDisplay(from: displays, config: config)
        let filter = SCContentFilter(display: targetDisplay, excludingWindows: excludedWindows)
        let (streamConfig, effectiveYuv444, effectiveHdr) = buildStreamConfiguration(
            for: targetDisplay,
            config: config,
            allowYuv444: config.yuv444
        )

        do {
            try await startSingleStream(
                filter: filter,
                streamConfig: streamConfig,
                targetDisplay: targetDisplay,
                descriptors: descriptors,
                resolvedIndex: resolvedIndex,
                config: config,
                effectiveYuv444: effectiveYuv444,
                effectiveHdr: effectiveHdr
            )
        } catch {
            if effectiveYuv444 {
                let (fallbackConfig, _, fallbackHdr) = buildStreamConfiguration(
                    for: targetDisplay,
                    config: config,
                    allowYuv444: false
                )
                try await startSingleStream(
                    filter: filter,
                    streamConfig: fallbackConfig,
                    targetDisplay: targetDisplay,
                    descriptors: descriptors,
                    resolvedIndex: resolvedIndex,
                    config: config,
                    effectiveYuv444: false,
                    effectiveHdr: fallbackHdr
                )
            } else {
                throw ScreenCaptureError.failedToStart(error.localizedDescription)
            }
        }
    }

    /// Reconfigures active stream resolution, refresh rate, monitor, combined view, blackout exclusions, 4:4:4, or HDR dynamically.
    public func reconfigure(_ config: CaptureStreamConfiguration) async throws {
        let (currentStream, currentEngine, isCurrentlyRunning, wasCombined): (SCStream?, OpaquePointer?, Bool, Bool) = stateLock.withLock {
            (stream, enginePtr, running, activeCombinedMode)
        }

        guard isCurrentlyRunning, let currentStream = currentStream else {
            try await start(config: config, engine: currentEngine)
            return
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard !content.displays.isEmpty else {
            throw ScreenCaptureError.noDisplaysAvailable
        }

        let wantsCombined = config.combinedAllMonitors && content.displays.count > 1
        if wantsCombined != wasCombined || wantsCombined {
            try await start(config: config, engine: currentEngine)
            return
        }

        let excludedWindows = Self.matchingSCWindows(in: content, windowIDs: config.excludedWindowIDs)
        let descriptors = Self.buildDescriptors(from: content.displays, virtualDisplayID: config.virtualDisplayID)
        let (targetDisplay, resolvedIndex) = resolveTargetDisplay(from: content.displays, config: config)
        let filter = SCContentFilter(display: targetDisplay, excludingWindows: excludedWindows)
        let (streamConfig, effectiveYuv444, effectiveHdr) = buildStreamConfiguration(
            for: targetDisplay,
            config: config,
            allowYuv444: config.yuv444
        )

        do {
            try await currentStream.updateContentFilter(filter)
            try await currentStream.updateConfiguration(streamConfig)
            commitState(
                displayID: targetDisplay.displayID,
                descriptors: descriptors,
                activeIndex: resolvedIndex,
                config: config,
                effectiveYuv444: effectiveYuv444,
                effectiveHdr: effectiveHdr,
                isCombined: false,
                desktopBounds: CGDisplayBounds(targetDisplay.displayID)
            )
        } catch {
            if effectiveYuv444 {
                let (fallbackConfig, _, fallbackHdr) = buildStreamConfiguration(
                    for: targetDisplay,
                    config: config,
                    allowYuv444: false
                )
                try await currentStream.updateContentFilter(filter)
                try await currentStream.updateConfiguration(fallbackConfig)
                commitState(
                    displayID: targetDisplay.displayID,
                    descriptors: descriptors,
                    activeIndex: resolvedIndex,
                    config: config,
                    effectiveYuv444: false,
                    effectiveHdr: fallbackHdr,
                    isCombined: false,
                    desktopBounds: CGDisplayBounds(targetDisplay.displayID)
                )
            } else {
                try await start(config: config, engine: currentEngine)
            }
        }
    }

    /// Live-updates excluded privacy blackout window IDs on active `SCStream`(s) without tearing down capture.
    public func updateExcludedWindows(_ windowIDs: Set<CGWindowID>) async {
        let (isActive, prevConfig, primaryStream, auxStreams, displayID, isCombined): (
            Bool, CaptureStreamConfiguration, SCStream?, [CGDirectDisplayID: SCStream], CGDirectDisplayID, Bool
        ) = stateLock.withLock {
            activeConfig.excludedWindowIDs = windowIDs
            return (running, activeConfig, stream, auxiliaryStreams, activeDisplayID, activeCombinedMode)
        }

        guard isActive else { return }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return
        }
        let excludedSC = Self.matchingSCWindows(in: content, windowIDs: windowIDs)

        if isCombined {
            for disp in content.displays {
                let filter = SCContentFilter(display: disp, excludingWindows: excludedSC)
                if disp.displayID == displayID, let primary = primaryStream {
                    try? await primary.updateContentFilter(filter)
                } else if let aux = auxStreams[disp.displayID] {
                    try? await aux.updateContentFilter(filter)
                }
            }
        } else if let primary = primaryStream {
            let (targetDisplay, _) = resolveTargetDisplay(from: content.displays, config: prevConfig)
            let filter = SCContentFilter(display: targetDisplay, excludingWindows: excludedSC)
            try? await primary.updateContentFilter(filter)
        }
    }

    /// Dynamically adjusts `minimumFrameInterval` (e.g. Idle VRR 10Hz throttle <-> 120/170Hz wake).
    public func updateTargetFps(_ targetFps: Int) async {
        let clampedHz = max(5, min(240, targetFps))
        let (isActive, currentHz, config, primaryStream, auxStreams, displayID, isCombined, effectiveYuv444): (
            Bool, Int, CaptureStreamConfiguration, SCStream?, [CGDirectDisplayID: SCStream], CGDirectDisplayID, Bool, Bool
        ) = stateLock.withLock {
            (running, activeRefreshHz, activeConfig, stream, auxiliaryStreams, activeDisplayID, activeCombinedMode, activeYuv444)
        }

        guard isActive, clampedHz != currentHz else { return }
        stateLock.withLock {
            activeRefreshHz = clampedHz
        }

        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return
        }

        var nextCfg = config
        nextCfg.refreshHz = clampedHz

        if isCombined {
            for disp in content.displays {
                let isPrimary = disp.displayID == displayID
                let scCfg = buildCombinedPerDisplayConfig(
                    for: disp,
                    refreshHz: clampedHz,
                    captureAudio: isPrimary && config.captureAudio
                )
                if isPrimary, let primary = primaryStream {
                    try? await primary.updateConfiguration(scCfg)
                } else if let aux = auxStreams[disp.displayID] {
                    try? await aux.updateConfiguration(scCfg)
                }
            }
        } else if let primary = primaryStream,
                  let targetDisp = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first {
            let (scCfg, _, _) = buildStreamConfiguration(
                for: targetDisp,
                config: nextCfg,
                allowYuv444: effectiveYuv444
            )
            try? await primary.updateConfiguration(scCfg)
        }
    }

    public func stop() async {
        let (existing, auxList): (SCStream?, [SCStream]) = stateLock.withLock {
            let prev = stream
            let aux = Array(auxiliaryStreams.values)
            stream = nil
            auxiliaryStreams.removeAll()
            streamToDisplayID.removeAll()
            latestCombinedFrames.removeAll()
            combinedDisplayBounds.removeAll()
            combinedUnionBounds = .zero
            combinedPool = nil
            activeCombinedMode = false
            running = false
            return (prev, aux)
        }

        if let existing = existing {
            try? await existing.stopCapture()
        }
        for aux in auxList {
            try? await aux.stopCapture()
        }
    }

    // MARK: - Single & Combined Stream Startup

    private func startSingleStream(
        filter: SCContentFilter,
        streamConfig: SCStreamConfiguration,
        targetDisplay: SCDisplay,
        descriptors: [VeloxMonitorDescriptor],
        resolvedIndex: Int,
        config: CaptureStreamConfiguration,
        effectiveYuv444: Bool,
        effectiveHdr: Bool
    ) async throws {
        let newStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if config.captureAudio {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await newStream.startCapture()

        stateLock.withLock {
            stream = newStream
            auxiliaryStreams.removeAll()
            streamToDisplayID = [ObjectIdentifier(newStream): targetDisplay.displayID]
            activeCombinedMode = false
            activeRefreshHz = max(5, min(240, config.refreshHz))
            running = true
        }

        commitState(
            displayID: targetDisplay.displayID,
            descriptors: descriptors,
            activeIndex: resolvedIndex,
            config: config,
            effectiveYuv444: effectiveYuv444,
            effectiveHdr: effectiveHdr,
            isCombined: false,
            desktopBounds: CGDisplayBounds(targetDisplay.displayID)
        )
    }

    private func startCombinedStreams(
        displays: [SCDisplay],
        descriptors: [VeloxMonitorDescriptor],
        excludedWindows: [SCWindow],
        config: CaptureStreamConfiguration
    ) async throws {
        var unionRect = CGRect.null
        var boundsByID: [CGDirectDisplayID: CGRect] = [:]
        for d in displays {
            let b = CGDisplayBounds(d.displayID)
            boundsByID[d.displayID] = b
            unionRect = unionRect.union(b)
        }
        guard !unionRect.isNull, unionRect.width > 1, unionRect.height > 1 else {
            throw ScreenCaptureError.noDisplaysAvailable
        }

        // Fit combined canvas cleanly into requested output or capped 4K-wide canvas preserving aspect ratio.
        let targetW: Int
        let targetH: Int
        if config.width > 0 && config.height > 0 {
            targetW = max(640, config.width & ~1)
            targetH = max(360, config.height & ~1)
        } else {
            let maxW: CGFloat = 3840.0
            let scale = min(2.0, maxW / unionRect.width)
            targetW = max(640, Int((unionRect.width * scale).rounded()) & ~1)
            targetH = max(360, Int((unionRect.height * scale).rounded()) & ~1)
        }

        let pool = Self.makeCombinedPixelBufferPool(width: targetW, height: targetH, hdr: config.hdr)
        let primaryDisplay = displays.first(where: { CGDisplayIsMain($0.displayID) != 0 }) ?? displays[0]
        let clampedHz = max(30, min(170, config.refreshHz))

        var startedPrimary: SCStream?
        var startedAux: [CGDirectDisplayID: SCStream] = [:]
        var idMap: [ObjectIdentifier: CGDirectDisplayID] = [:]

        do {
            for disp in displays {
                let isPrimary = disp.displayID == primaryDisplay.displayID
                let filter = SCContentFilter(display: disp, excludingWindows: excludedWindows)
                let scCfg = buildCombinedPerDisplayConfig(
                    for: disp,
                    refreshHz: clampedHz,
                    captureAudio: isPrimary && config.captureAudio
                )
                let s = SCStream(filter: filter, configuration: scCfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
                if isPrimary && config.captureAudio {
                    try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
                }
                try await s.startCapture()
                idMap[ObjectIdentifier(s)] = disp.displayID
                if isPrimary {
                    startedPrimary = s
                } else {
                    startedAux[disp.displayID] = s
                }
            }
        } catch {
            if let p = startedPrimary { try? await p.stopCapture() }
            for s in startedAux.values { try? await s.stopCapture() }
            throw ScreenCaptureError.failedToStart(error.localizedDescription)
        }

        stateLock.withLock {
            stream = startedPrimary
            auxiliaryStreams = startedAux
            streamToDisplayID = idMap
            latestCombinedFrames.removeAll()
            combinedDisplayBounds = boundsByID
            combinedUnionBounds = unionRect
            combinedOutputSize = (targetW, targetH)
            combinedPool = pool
            activeCombinedMode = true
            activeRefreshHz = clampedHz
            running = true
        }

        commitState(
            displayID: primaryDisplay.displayID,
            descriptors: descriptors,
            activeIndex: Int(VX_MONITOR_ALL_COMBINED),
            config: config,
            effectiveYuv444: false,
            effectiveHdr: config.hdr,
            isCombined: true,
            desktopBounds: unionRect
        )
    }

    private func buildCombinedPerDisplayConfig(
        for display: SCDisplay,
        refreshHz: Int,
        captureAudio: Bool
    ) -> SCStreamConfiguration {
        let scConfig = SCStreamConfiguration()
        let native = nativePixelDimensions(for: display)
        // Cap per-monitor capture width at 1920 when compositing multiple displays for fast GPU blit.
        let scale = native.width > 1920 ? (1920.0 / Double(native.width)) : 1.0
        scConfig.width = max(320, Int((Double(native.width) * scale).rounded()) & ~1)
        scConfig.height = max(240, Int((Double(native.height) * scale).rounded()) & ~1)
        scConfig.scalesToFit = true
        scConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(5, min(240, refreshHz))))
        scConfig.showsCursor = false
        scConfig.queueDepth = 3
        scConfig.pixelFormat = kCVPixelFormatType_32BGRA
        scConfig.colorSpaceName = CGColorSpace.sRGB
        scConfig.capturesAudio = captureAudio
        scConfig.excludesCurrentProcessAudio = true
        scConfig.sampleRate = 48_000
        scConfig.channelCount = 2
        return scConfig
    }

    private func commitState(
        displayID: CGDirectDisplayID,
        descriptors: [VeloxMonitorDescriptor],
        activeIndex: Int,
        config: CaptureStreamConfiguration,
        effectiveYuv444: Bool,
        effectiveHdr: Bool,
        isCombined: Bool,
        desktopBounds: CGRect
    ) {
        let (engine, monitorCb, boundsCb): (
            OpaquePointer?,
            ((Int, Int, CGDirectDisplayID) -> Void)?,
            ((CGRect, Bool) -> Void)?
        ) = stateLock.withLock {
            activeDisplayID = displayID
            activeMonitorCount = max(1, descriptors.count)
            activeMonitors = descriptors
            activeDisplayIndex = activeIndex
            activeConfig = config
            activeYuv444 = effectiveYuv444
            activeHdr = effectiveHdr
            activeCombinedMode = isCombined
            return (enginePtr, onMonitorsUpdated, onDesktopBoundsUpdated)
        }

        Self.pushMonitorsToCore(
            engine: engine,
            descriptors: descriptors,
            activeIndex: activeIndex,
            isCombined: isCombined
        )
        monitorCb?(descriptors.count, activeIndex, displayID)
        boundsCb?(desktopBounds, isCombined)
    }

    private static func pushMonitorsToCore(
        engine: OpaquePointer?,
        descriptors: [VeloxMonitorDescriptor],
        activeIndex: Int,
        isCombined: Bool
    ) {
        guard let engine = engine else { return }
        let activeU32: UInt32 = isCombined
            ? UInt32(VX_MONITOR_ALL_COMBINED)
            : UInt32(max(0, activeIndex))
        _ = vx_host_set_monitors(engine, UInt32(max(1, descriptors.count)), activeU32)

        if let data = try? JSONEncoder().encode(descriptors),
           let jsonStr = String(data: data, encoding: .utf8) {
            jsonStr.withCString { cStr in
                _ = vx_host_set_monitors_json(engine, cStr)
            }
        }
    }

    private static func buildDescriptors(
        from displays: [SCDisplay],
        virtualDisplayID: CGDirectDisplayID
    ) -> [VeloxMonitorDescriptor] {
        let nameByID = screenLocalizedNamesByDisplayID()
        let mainID = CGMainDisplayID()
        return displays.enumerated().map { idx, disp in
            let mode = CGDisplayCopyDisplayMode(disp.displayID)
            let pw = UInt32(max(320, mode?.pixelWidth ?? disp.width))
            let ph = UInt32(max(240, mode?.pixelHeight ?? disp.height))
            let rawHz = mode?.refreshRate ?? 0
            let hz = UInt32(rawHz >= 1.0 ? rawHz.rounded() : 60.0)
            let isVirtual = (virtualDisplayID != 0 && disp.displayID == virtualDisplayID)
            let fallbackName = isVirtual ? "Velox Virtual Display" : "Display \(idx + 1)"
            return VeloxMonitorDescriptor(
                index: UInt32(idx),
                id: String(disp.displayID),
                name: nameByID[disp.displayID] ?? fallbackName,
                width: pw,
                height: ph,
                hz: hz,
                isPrimary: disp.displayID == mainID,
                isVirtual: isVirtual
            )
        }
    }

    private static func screenLocalizedNamesByDisplayID() -> [CGDirectDisplayID: String] {
        var map: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                map[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }
        return map
    }

    private static func matchingSCWindows(
        in content: SCShareableContent,
        windowIDs: Set<CGWindowID>
    ) -> [SCWindow] {
        guard !windowIDs.isEmpty else { return [] }
        return content.windows.filter { windowIDs.contains($0.windowID) }
    }

    private func resolveTargetDisplay(
        from displays: [SCDisplay],
        config: CaptureStreamConfiguration
    ) -> (SCDisplay, Int) {
        if config.preferredDisplayID != 0,
           let idx = displays.firstIndex(where: { $0.displayID == config.preferredDisplayID }) {
            return (displays[idx], idx)
        }
        let clamped = max(0, min(displays.count - 1, config.displayIndex))
        return (displays[clamped], clamped)
    }

    private func buildStreamConfiguration(
        for display: SCDisplay,
        config: CaptureStreamConfiguration,
        allowYuv444: Bool
    ) -> (SCStreamConfiguration, Bool, Bool) {
        let scConfig = SCStreamConfiguration()

        let nativeSize = nativePixelDimensions(for: display)
        let targetWidth = config.width > 0 ? config.width : nativeSize.width
        let targetHeight = config.height > 0 ? config.height : nativeSize.height

        scConfig.width = max(320, targetWidth & ~1)
        scConfig.height = max(240, targetHeight & ~1)
        scConfig.scalesToFit = true

        let clampedHz = max(5, min(240, config.refreshHz))
        scConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(clampedHz))
        scConfig.showsCursor = false
        scConfig.queueDepth = 3

        scConfig.capturesAudio = config.captureAudio
        scConfig.excludesCurrentProcessAudio = true
        scConfig.sampleRate = 48_000
        scConfig.channelCount = 2

        let effectiveHdr = config.hdr
        let effectiveYuv444 = allowYuv444

        if effectiveHdr && effectiveYuv444 {
            scConfig.pixelFormat = kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
            scConfig.colorSpaceName = CGColorSpace.itur_2100_PQ
            scConfig.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
            if #available(macOS 15.0, *) {
                scConfig.captureDynamicRange = .hdrLocalDisplay
            }
        } else if effectiveHdr {
            scConfig.pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            scConfig.colorSpaceName = CGColorSpace.itur_2100_PQ
            scConfig.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
            if #available(macOS 15.0, *) {
                scConfig.captureDynamicRange = .hdrLocalDisplay
            }
        } else if effectiveYuv444 {
            scConfig.pixelFormat = kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
            scConfig.colorSpaceName = CGColorSpace.itur_709
            scConfig.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        } else {
            scConfig.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            scConfig.colorSpaceName = CGColorSpace.itur_709
            scConfig.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }

        return (scConfig, effectiveYuv444, effectiveHdr)
    }

    private func nativePixelDimensions(for display: SCDisplay) -> (width: Int, height: Int) {
        if let mode = CGDisplayCopyDisplayMode(display.displayID) {
            let pw = mode.pixelWidth
            let ph = mode.pixelHeight
            if pw >= 320 && ph >= 240 {
                return (min(pw, 7680), min(ph, 4320))
            }
        }
        return (max(320, display.width), max(240, display.height))
    }

    private static func makeCombinedPixelBufferPool(
        width: Int,
        height: Int,
        hdr: Bool
    ) -> CVPixelBufferPool? {
        let fmt: OSType = hdr
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: fmt,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        return status == kCVReturnSuccess ? pool : nil
    }

    /// Inspects `SCStreamFrameInfo.dirtyRects` / `.contentRect` to drive Idle VRR (`vx_host_notify_frame_dirty`).
    private static func hasVisualDirtyChange(in attachments: [SCStreamFrameInfo: Any]) -> Bool {
        if let dirtyArray = attachments[.dirtyRects] as? [Any] {
            if dirtyArray.isEmpty {
                return false
            }
            for item in dirtyArray {
                let cfObj = item as CFTypeRef
                if CFGetTypeID(cfObj) == CFDictionaryGetTypeID() {
                    let dict = cfObj as! CFDictionary
                    if let rect = CGRect(dictionaryRepresentation: dict),
                       rect.width > 0.5 && rect.height > 0.5 {
                        return true
                    }
                }
            }
            return false
        }
        if let contentObj = attachments[.contentRect] {
            let cfObj = contentObj as CFTypeRef
            if CFGetTypeID(cfObj) == CFDictionaryGetTypeID() {
                let dict = cfObj as! CFDictionary
                if let rect = CGRect(dictionaryRepresentation: dict) {
                    return rect.width > 0.5 && rect.height > 0.5
                }
            }
        }
        return true
    }

    private func compositeCombinedFrame(
        stream: SCStream,
        pixelBuffer: CVPixelBuffer,
        pts: CMTime,
        duration: CMTime,
        captureTime: Double
    ) {
        let snapshot: (
            isPrimary: Bool,
            frames: [CGDirectDisplayID: CVPixelBuffer],
            bounds: [CGDirectDisplayID: CGRect],
            unionRect: CGRect,
            outSize: (width: Int, height: Int),
            pool: CVPixelBufferPool?,
            hdr: Bool,
            cb: ((CapturedVideoFrame) -> Void)?
        ) = stateLock.withLock {
            let sid = ObjectIdentifier(stream)
            if let did = streamToDisplayID[sid] {
                latestCombinedFrames[did] = pixelBuffer
            }
            let isPrimary = (self.stream === stream)
            return (
                isPrimary,
                latestCombinedFrames,
                combinedDisplayBounds,
                combinedUnionBounds,
                combinedOutputSize,
                combinedPool,
                activeHdr,
                onVideoFrame
            )
        }

        guard snapshot.isPrimary,
              let pool = snapshot.pool,
              snapshot.outSize.width > 0, snapshot.outSize.height > 0,
              snapshot.unionRect.width > 1, snapshot.unionRect.height > 1 else {
            return
        }

        var outBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outBuffer) == kCVReturnSuccess,
              let destBuffer = outBuffer else {
            return
        }

        let outW = CGFloat(snapshot.outSize.width)
        let outH = CGFloat(snapshot.outSize.height)
        let canvasRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        var composed = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: canvasRect)

        let scaleX = outW / snapshot.unionRect.width
        let scaleY = outH / snapshot.unionRect.height

        for (did, buf) in snapshot.frames {
            guard let b = snapshot.bounds[did] else { continue }
            let srcImage = CIImage(cvPixelBuffer: buf)
            let srcExtent = srcImage.extent
            guard srcExtent.width > 1, srcExtent.height > 1 else { continue }

            let dstW = b.width * scaleX
            let dstH = b.height * scaleY
            let dstX = (b.minX - snapshot.unionRect.minX) * scaleX
            // CoreImage origin is bottom-left; CoreGraphics display coordinates are top-left.
            let dstY = outH - ((b.minY - snapshot.unionRect.minY) * scaleY) - dstH

            let sx = dstW / srcExtent.width
            let sy = dstH / srcExtent.height
            let placed = srcImage
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: dstX, y: dstY))
            composed = placed.composited(over: composed)
        }

        let colorSpace = snapshot.hdr
            ? CGColorSpace(name: CGColorSpace.itur_2100_PQ)
            : CGColorSpace(name: CGColorSpace.itur_709)
        ciContext.render(composed, to: destBuffer, bounds: canvasRect, colorSpace: colorSpace)

        let frame = CapturedVideoFrame(
            pixelBuffer: destBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            captureTimestampSeconds: captureTime,
            width: snapshot.outSize.width,
            height: snapshot.outSize.height,
            yuv444: false,
            hdr: snapshot.hdr
        )
        snapshot.cb?(frame)
    }
}

extension ScreenCaptureEngine: SCStreamOutput {
    public func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        switch outputType {
        case .screen:
            guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer,
                createIfNecessary: false
            ) as? [[SCStreamFrameInfo: Any]],
                  let attachments = attachmentsArray.first,
                  let statusRaw = attachments[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw) else {
                return
            }

            let engine: OpaquePointer? = stateLock.withLock { enginePtr }

            if status == .idle {
                if let engine = engine {
                    _ = vx_host_notify_frame_dirty(engine, false)
                }
                return
            }

            guard status == .complete,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return
            }

            let hasDirty = Self.hasVisualDirtyChange(in: attachments)
            if let engine = engine {
                _ = vx_host_notify_frame_dirty(engine, hasDirty)
            }

            let captureTime = CACurrentMediaTime()
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let duration = CMSampleBufferGetDuration(sampleBuffer)

            let (isCombined, cb, yuv444, hdr): (Bool, ((CapturedVideoFrame) -> Void)?, Bool, Bool) = stateLock.withLock {
                (activeCombinedMode, onVideoFrame, activeYuv444, activeHdr)
            }

            if isCombined {
                compositeCombinedFrame(
                    stream: stream,
                    pixelBuffer: pixelBuffer,
                    pts: pts,
                    duration: duration,
                    captureTime: captureTime
                )
                return
            }

            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)

            let frame = CapturedVideoFrame(
                pixelBuffer: pixelBuffer,
                presentationTimeStamp: pts,
                duration: duration,
                captureTimestampSeconds: captureTime,
                width: width,
                height: height,
                yuv444: yuv444,
                hdr: hdr
            )
            cb?(frame)

        case .audio:
            let cb = stateLock.withLock { onAudioSampleBuffer }
            cb?(sampleBuffer)

        default:
            break
        }
    }
}

extension ScreenCaptureEngine: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let cb: ((Error) -> Void)? = stateLock.withLock {
            if self.stream === stream {
                self.running = false
            }
            return onStreamError
        }
        cb?(error)
    }
}
