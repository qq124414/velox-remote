import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import CVeloxCore
import Foundation

/// Manages on-demand `CGVirtualDisplay` creation (4K@120Hz / 2K@170Hz HiDPI),
/// Privacy Blackout `NSWindow` (`sharingType = .none`) overlays with windowID tracking
/// for `SCContentFilter(excludingWindows:)`, and local physical keyboard/mouse blocking
/// via `CGEvent.tapCreate` with magic synthetic tag passthrough (`0x56454C58`) and
/// local emergency unlock chord (`Cmd+Opt+Ctrl+P`).
public final class VirtualDisplayManager: @unchecked Sendable {
    /// Magic `CGEventField.eventSourceUserData` tag stamped on Velox remote-injected events ("VELX").
    public static let veloxSyntheticEventUserData: Int64 = 0x56454C58

    /// Invoked whenever the set of active privacy blackout window IDs changes so
    /// `ScreenCaptureEngine` can exclude them explicitly from `SCContentFilter`.
    public var onBlackoutWindowsChanged: ((Set<CGWindowID>) -> Void)?

    /// Invoked on the main queue when a local user presses `Cmd+Opt+Ctrl+P` to break out of privacy lock.
    public var onEmergencyPrivacyUnlock: (() -> Void)?

    private let lock = NSLock()
    private let bridge = VxVirtualDisplayManager.shared()
    private var blackoutWindows: [NSWindow] = []
    private var activeBlackoutWindowIDs: Set<CGWindowID> = []
    private var privacyBlankActive: Bool = false

    // Local physical input lock event tap state (runs on a dedicated background run-loop thread).
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var eventTapRunLoop: CFRunLoop?
    private var eventTapThread: Thread?
    private var localInputLocked: Bool = false

    public init() {}

    deinit {
        teardownAll()
    }

    public var isVirtualDisplaySupported: Bool {
        bridge.isSupported
    }

    public var activeVirtualDisplayID: CGDirectDisplayID {
        bridge.activeDisplayID
    }

    public var isPrivacyBlankEnabled: Bool {
        lock.withLock { privacyBlankActive }
    }

    public var isLocalInputLocked: Bool {
        lock.withLock { localInputLocked }
    }

    public var blackoutWindowIDs: Set<CGWindowID> {
        lock.withLock { activeBlackoutWindowIDs }
    }

    /// Creates or updates a headless macOS virtual display matching client resolution & refresh rate.
    /// Returns the `CGDirectDisplayID` (or `0` if unsupported/failed, allowing graceful fallback).
    @discardableResult
    public func ensureVirtualDisplay(
        name: String = "Velox Virtual Display",
        width: UInt32,
        height: UInt32,
        refreshHz: Double,
        hiDPI: Bool = true
    ) -> CGDirectDisplayID {
        guard bridge.isSupported else {
            return 0
        }
        return bridge.ensureVirtualDisplay(
            withName: name,
            width: width,
            height: height,
            refreshRate: refreshHz,
            hiDPI: hiDPI
        )
    }

    /// Destroys any active virtual display cleanly.
    public func destroyVirtualDisplay() {
        bridge.destroyVirtualDisplay()
    }

    /// Blanks all physical monitors using borderless `NSWindow`s with `sharingType = .none`
    /// (and exposes their `CGWindowID`s so `ScreenCaptureKit` explicitly excludes them),
    /// dims physical backlight if available, and locks local physical mouse/keyboard input
    /// via `CGEvent.tapCreate` (passing remote events tagged with `0x56454C58` and supporting
    /// local emergency unlock chord `Cmd+Opt+Ctrl+P`).
    public func setPrivacyBlankEnabled(_ enabled: Bool, excludeDisplayID: CGDirectDisplayID = 0) {
        lock.withLock {
            privacyBlankActive = enabled
        }

        bridge.setPhysicalDisplayDimmingEnabled(enabled, excludeDisplayID: excludeDisplayID)

        if enabled {
            startLocalInputLockIfPermitted()
        } else {
            stopLocalInputLock()
        }

        let updateWindows = { [weak self] in
            guard let self = self else { return }
            self.applyBlackoutWindowsOnMain(enabled: enabled, excludeDisplayID: excludeDisplayID)
        }

        if Thread.isMainThread {
            updateWindows()
        } else {
            DispatchQueue.main.async(execute: updateWindows)
        }
    }

    /// Disables privacy blackout + local input lock and destroys any active virtual display.
    public func teardownAll() {
        setPrivacyBlankEnabled(false, excludeDisplayID: 0)
        destroyVirtualDisplay()
    }

    // MARK: - Privacy Blackout Windows

    private func applyBlackoutWindowsOnMain(enabled: Bool, excludeDisplayID: CGDirectDisplayID) {
        assert(Thread.isMainThread)

        let existing: [NSWindow] = lock.withLock {
            let prev = blackoutWindows
            blackoutWindows.removeAll()
            activeBlackoutWindowIDs.removeAll()
            return prev
        }

        for window in existing {
            window.orderOut(nil)
            window.close()
        }

        guard enabled else {
            let cb = lock.withLock { onBlackoutWindowsChanged }
            cb?([])
            return
        }

        let virtualID = bridge.activeDisplayID
        var created: [NSWindow] = []
        var windowIDs: Set<CGWindowID> = []

        for screen in NSScreen.screens {
            let screenID = Self.displayID(for: screen)
            if screenID != 0 && (screenID == excludeDisplayID || screenID == virtualID) {
                continue
            }

            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .stationary,
                .ignoresCycle
            ]
            // Excludes blackout window from cross-process capture; windowID is also excluded in SCContentFilter.
            window.sharingType = .none
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            created.append(window)
            if window.windowNumber > 0 {
                windowIDs.insert(CGWindowID(window.windowNumber))
            }
        }

        let cb: ((Set<CGWindowID>) -> Void)? = lock.withLock {
            blackoutWindows = created
            activeBlackoutWindowIDs = windowIDs
            return onBlackoutWindowsChanged
        }
        cb?(windowIDs)
    }

    // MARK: - Local Physical Input Lock (`CGEvent.tapCreate`)

    private func startLocalInputLockIfPermitted() {
        let alreadyActive = lock.withLock { eventTap != nil }
        if alreadyActive { return }

        guard AXIsProcessTrusted() else {
            lock.withLock { localInputLocked = false }
            return
        }

        var mask: CGEventMask = 0
        let blockedTypes: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .mouseMoved, .scrollWheel
        ]
        for evType in blockedTypes {
            mask |= (1 << evType.rawValue)
        }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo = userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let manager = Unmanaged<VirtualDisplayManager>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                manager.reenableEventTapIfActive()
                return Unmanaged.passUnretained(event)
            }

            // Allow all synthetic remote events stamped by `HostInputInjector`.
            if event.getIntegerValueField(.eventSourceUserData) == VirtualDisplayManager.veloxSyntheticEventUserData {
                return Unmanaged.passUnretained(event)
            }

            // Local emergency unlock failsafe chord: Cmd+Opt+Ctrl+P
            if type == .keyDown {
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let flags = event.flags
                let emergencyMods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl]
                if keyCode == Int64(kVK_ANSI_P) && flags.contains(emergencyMods) {
                    manager.triggerEmergencyUnlock()
                    return nil
                }
            }

            // Block local physical mouse & keyboard while privacy screen is active.
            return nil
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            lock.withLock { localInputLocked = false }
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CGEvent.tapEnable(tap: tap, enable: true)

        let readySem = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let rl = CFRunLoopGetCurrent()
            if let source = source {
                CFRunLoopAddSource(rl, source, .commonModes)
            }
            self?.lock.withLock {
                self?.eventTapRunLoop = rl
            }
            readySem.signal()
            CFRunLoopRun()
            if let source = source {
                CFRunLoopRemoveSource(rl, source, .commonModes)
            }
        }
        thread.name = "com.veloxremote.privacy.inputlock"
        thread.qualityOfService = .userInteractive

        lock.withLock {
            eventTap = tap
            eventTapSource = source
            eventTapThread = thread
            localInputLocked = true
        }

        thread.start()
        _ = readySem.wait(timeout: .now() + 0.5)
    }

    private func stopLocalInputLock() {
        let (tap, source, rl): (CFMachPort?, CFRunLoopSource?, CFRunLoop?) = lock.withLock {
            let t = eventTap
            let s = eventTapSource
            let r = eventTapRunLoop
            eventTap = nil
            eventTapSource = nil
            eventTapRunLoop = nil
            eventTapThread = nil
            localInputLocked = false
            return (t, s, r)
        }

        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = source {
            CFRunLoopSourceInvalidate(source)
        }
        if let rl = rl {
            CFRunLoopStop(rl)
        }
    }

    private func reenableEventTapIfActive() {
        let tap: CFMachPort? = lock.withLock {
            localInputLocked ? eventTap : nil
        }
        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func triggerEmergencyUnlock() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.setPrivacyBlankEnabled(false, excludeDisplayID: 0)
            let cb = self.lock.withLock { self.onEmergencyPrivacyUnlock }
            cb?()
        }
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0
        }
        return CGDirectDisplayID(number.uint32Value)
    }
}
