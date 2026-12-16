import AppKit
import CoreGraphics
import CVeloxCore
import Foundation

/// Snapshot of the host hardware cursor bitmap and hotspot.
public struct HardwareCursorShape: Sendable {
    public let hash: UInt64
    public let width: UInt32
    public let height: UInt32
    public let hotX: UInt32
    public let hotY: UInt32
    public let bgraBytes: [UInt8]
}

/// Tracks the macOS system cursor position, shape bitmap, and OS visibility (`CGCursorIsVisible`)
/// at high refresh rate, pushing deduplicated updates via `vx_host_push_cursor` and automatic
/// FPS cursor-capture notifications via `vx_host_set_cursor_captured`.
public final class HardwareCursorTracker: @unchecked Sendable {
    public typealias CursorPushHandler = (
        _ normX: Float,
        _ normY: Float,
        _ visible: Bool,
        _ shapeHash: UInt64,
        _ width: UInt32,
        _ height: UInt32,
        _ hotX: UInt32,
        _ hotY: UInt32,
        _ bgraBytes: [UInt8]?
    ) -> Void

    public var onCursorUpdate: CursorPushHandler?
    public var onCursorCapturedChanged: ((Bool) -> Void)?

    private let lock = NSLock()
    private static let pollQueueKey = DispatchSpecificKey<UInt8>()
    private let pollQueue: DispatchQueue = {
        let q = DispatchQueue(label: "com.veloxremote.media.cursor.poll", qos: .userInteractive)
        q.setSpecific(key: pollQueueKey, value: 1)
        return q
    }()

    private var timer: DispatchSourceTimer?
    private var enginePtr: OpaquePointer?
    private var targetDisplayID: CGDirectDisplayID = CGMainDisplayID()
    private var targetDesktopBoundsOverride: CGRect?
    private var running: Bool = false

    private var cachedShape: HardwareCursorShape?
    private var lastSentShapeHash: UInt64 = 0
    private var lastSentX: Float = -1.0
    private var lastSentY: Float = -1.0
    private var lastSentVisible: Bool = false
    private var lastSentCursorCaptured: Bool? = nil
    private var forceShapeUpload: Bool = true
    private var shapeRefreshPending: Bool = false
    private var tickCount: UInt64 = 0

    public init() {}

    deinit {
        stop()
    }

    public var isHostCursorCaptured: Bool {
        lock.withLock { lastSentCursorCaptured ?? false }
    }

    public func setTargetDisplay(_ displayID: CGDirectDisplayID) {
        lock.withLock {
            targetDisplayID = displayID != 0 ? displayID : CGMainDisplayID()
            targetDesktopBoundsOverride = nil
            forceShapeUpload = true
        }
    }

    /// Sets explicit unified desktop bounds (used when `VX_MONITOR_ALL_COMBINED` is active).
    public func setTargetDesktopBounds(_ bounds: CGRect?) {
        lock.withLock {
            targetDesktopBoundsOverride = bounds
            forceShapeUpload = true
        }
    }

    /// Forces the next cursor update to include the full BGRA bitmap (e.g. after client reconnect/PLI).
    public func forceNextShapeUpload() {
        lock.withLock {
            forceShapeUpload = true
            lastSentCursorCaptured = nil
        }
    }

    public func start(
        engine: OpaquePointer? = nil,
        displayID: CGDirectDisplayID = CGMainDisplayID(),
        pollHz: Int = 120
    ) {
        stop()

        lock.withLock {
            enginePtr = engine
            targetDisplayID = displayID != 0 ? displayID : CGMainDisplayID()
            running = true
            forceShapeUpload = true
            lastSentShapeHash = 0
            lastSentX = -1.0
            lastSentY = -1.0
            lastSentCursorCaptured = nil
            tickCount = 0
        }

        scheduleShapeRefreshOnMain()

        let clampedHz = max(30, min(240, pollHz))
        let intervalNs = UInt64(1_000_000_000 / clampedHz)
        let source = DispatchSource.makeTimerSource(queue: pollQueue)
        source.schedule(
            deadline: .now(),
            repeating: .nanoseconds(Int(intervalNs)),
            leeway: .microseconds(500)
        )
        source.setEventHandler { [weak self] in
            self?.pollTick()
        }

        lock.withLock {
            timer = source
        }

        source.resume()
    }

    public func setEngine(_ engine: OpaquePointer?) {
        lock.withLock {
            enginePtr = engine
        }
    }

    public func stop() {
        let existing: DispatchSourceTimer? = lock.withLock {
            running = false
            let prev = timer
            timer = nil
            return prev
        }

        existing?.cancel()
        if DispatchQueue.getSpecific(key: Self.pollQueueKey) == nil {
            pollQueue.sync {}
        }
    }

    private func pollTick() {
        let state: (
            isRunning: Bool,
            displayID: CGDirectDisplayID,
            boundsOverride: CGRect?,
            needShapeRefresh: Bool
        ) = lock.withLock {
            guard running else {
                return (false, 0, nil, false)
            }
            let currentTick = tickCount
            tickCount &+= 1
            let refresh = !shapeRefreshPending && (currentTick % 4 == 0 || cachedShape == nil)
            if refresh {
                shapeRefreshPending = true
            }
            return (true, targetDisplayID, targetDesktopBoundsOverride, refresh)
        }

        guard state.isRunning else { return }

        if state.needShapeRefresh {
            scheduleShapeRefreshOnMain()
        }

        // Detect FPS/game cursor capture automatically via CoreGraphics `CGCursorIsVisible()` bridge.
        let osCursorVisible = VxIsSystemCursorVisible()
        let cursorCaptured = !osCursorVisible

        let captureTransition: (changed: Bool, engine: OpaquePointer?, cb: ((Bool) -> Void)?) = lock.withLock {
            if lastSentCursorCaptured != cursorCaptured {
                lastSentCursorCaptured = cursorCaptured
                return (true, enginePtr, onCursorCapturedChanged)
            }
            return (false, nil, nil)
        }

        if captureTransition.changed {
            if let engine = captureTransition.engine {
                _ = vx_host_set_cursor_captured(engine, cursorCaptured)
            }
            captureTransition.cb?(cursorCaptured)
        }

        guard let location = CGEvent(source: nil)?.location else {
            return
        }

        let bounds = state.boundsOverride ?? CGDisplayBounds(state.displayID)
        guard bounds.width > 1.0 && bounds.height > 1.0 else {
            return
        }

        let inside = bounds.contains(location)
        let visible = inside && osCursorVisible
        let normX = Float(max(0.0, min(1.0, (location.x - bounds.minX) / bounds.width)))
        let normY = Float(max(0.0, min(1.0, (location.y - bounds.minY) / bounds.height)))

        let pushWork: (
            shouldPush: Bool,
            shape: HardwareCursorShape?,
            shapeChanged: Bool,
            engine: OpaquePointer?,
            handler: CursorPushHandler?
        ) = lock.withLock {
            let shape = cachedShape
            let shapeHash = shape?.hash ?? 0
            let posChanged = abs(normX - lastSentX) > 0.00025 || abs(normY - lastSentY) > 0.00025
            let visChanged = visible != lastSentVisible
            let shapeChanged = shapeHash != 0 && (shapeHash != lastSentShapeHash || forceShapeUpload)

            if !posChanged && !visChanged && !shapeChanged {
                return (false, nil, false, nil, nil)
            }

            lastSentX = normX
            lastSentY = normY
            lastSentVisible = visible
            if shapeChanged {
                lastSentShapeHash = shapeHash
                forceShapeUpload = false
            }

            return (true, shape, shapeChanged, enginePtr, onCursorUpdate)
        }

        guard pushWork.shouldPush else { return }

        let shapeHash = pushWork.shape?.hash ?? 0
        let width = pushWork.shape?.width ?? 0
        let height = pushWork.shape?.height ?? 0
        let hotX = pushWork.shape?.hotX ?? 0
        let hotY = pushWork.shape?.hotY ?? 0
        let bgraToSend: [UInt8]? = pushWork.shapeChanged ? pushWork.shape?.bgraBytes : nil

        if let engine = pushWork.engine {
            if let bytes = bgraToSend, !bytes.isEmpty {
                bytes.withUnsafeBufferPointer { buf in
                    _ = vx_host_push_cursor(
                        engine,
                        normX,
                        normY,
                        visible,
                        shapeHash,
                        width,
                        height,
                        hotX,
                        hotY,
                        buf.baseAddress,
                        buf.count
                    )
                }
            } else {
                _ = vx_host_push_cursor(
                    engine,
                    normX,
                    normY,
                    visible,
                    shapeHash,
                    width,
                    height,
                    hotX,
                    hotY,
                    nil,
                    0
                )
            }
        }

        pushWork.handler?(normX, normY, visible, shapeHash, width, height, hotX, hotY, bgraToSend)
    }

    private func scheduleShapeRefreshOnMain() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let captured = Self.captureCurrentSystemCursorShape()
            self.lock.withLock {
                if let captured = captured {
                    self.cachedShape = captured
                }
                self.shapeRefreshPending = false
            }
        }
    }

    /// Captures the active system `NSCursor` into a premultiplied BGRA8 bitmap and 64-bit FNV-1a shape hash.
    private static func captureCurrentSystemCursorShape() -> HardwareCursorShape? {
        let cursor = NSCursor.currentSystem ?? NSCursor.arrow
        let image = cursor.image
        let pointSize = image.size
        guard pointSize.width > 0 && pointSize.height > 0 else {
            return nil
        }

        let scale: CGFloat = (pointSize.width <= 64 && pointSize.height <= 64) ? 2.0 : 1.0
        let width = max(1, min(128, Int((pointSize.width * scale).rounded())))
        let height = max(1, min(128, Int((pointSize.height * scale).rounded())))

        let bytesPerRow = width * 4
        var bgra = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        var proposedRect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            return nil
        }

        let drawn: Bool = bgra.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard drawn else {
            return nil
        }

        let hotX = UInt32(max(0, min(width - 1, Int((cursor.hotSpot.x * CGFloat(width) / pointSize.width).rounded()))))
        let hotY = UInt32(max(0, min(height - 1, Int((cursor.hotSpot.y * CGFloat(height) / pointSize.height).rounded()))))
        let hash = fnv1a64(width: UInt32(width), height: UInt32(height), hotX: hotX, hotY: hotY, bytes: bgra)

        return HardwareCursorShape(
            hash: hash,
            width: UInt32(width),
            height: UInt32(height),
            hotX: hotX,
            hotY: hotY,
            bgraBytes: bgra
        )
    }

    private static func fnv1a64(
        width: UInt32,
        height: UInt32,
        hotX: UInt32,
        hotY: UInt32,
        bytes: [UInt8]
    ) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3

        func mix(_ value: UInt32) {
            var v = value
            for _ in 0..<4 {
                h ^= UInt64(v & 0xFF)
                h = h &* prime
                v >>= 8
            }
        }

        mix(width)
        mix(height)
        mix(hotX)
        mix(hotY)

        for byte in bytes {
            h ^= UInt64(byte)
            h = h &* prime
        }
        return h == 0 ? 1 : h
    }
}
