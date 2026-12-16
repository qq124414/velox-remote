import ApplicationServices
import Carbon
import CoreGraphics
import CVeloxCore
import Darwin
import Foundation
import QuartzCore

/// Injects incoming `VxInputEvent` pointer, mouse button, scroll, keyboard, Unicode text,
/// stylus/pen pressure & tilt, combo key events, and remote host power actions into macOS.
/// Stamps every synthetic `CGEvent` with magic `eventSourceUserData = 0x56454C58` ("VELX")
/// so the Privacy Blank local physical input lock (`CGEvent.tapCreate`) passes remote input cleanly.
public final class HostInputInjector: @unchecked Sendable {
    public static let veloxMagicUserData: Int64 = VirtualDisplayManager.veloxSyntheticEventUserData

    private let injectQueue = DispatchQueue(
        label: "com.veloxremote.media.input.inject",
        qos: .userInteractive
    )
    private let powerQueue = DispatchQueue(
        label: "com.veloxremote.media.host.power",
        qos: .userInitiated
    )
    private let lock = NSLock()

    private var targetDisplayID: CGDirectDisplayID = CGMainDisplayID()
    private var targetDesktopBoundsOverride: CGRect?
    private var eventSource: CGEventSource?
    private var heldButtonMask: UInt32 = 0
    private var lastPointerLocation: CGPoint = .zero
    private var lastClickTime: Double = 0
    private var lastClickButton: UInt32 = 0
    private var lastClickLocation: CGPoint = .zero
    private var clickCount: Int64 = 1
    private var penInProximity: Bool = false
    private var penIsEraser: Bool = false
    private var penInContact: Bool = false
    private var loggedUntrustedWarning: Bool = false

    public var onGamepadInputReceived: ((VxInputEvent) -> Void)?
    public var onPowerActionResult: ((_ action: UInt32, _ success: Bool, _ detail: String) -> Void)?

    public init() {
        self.eventSource = CGEventSource(stateID: .hidSystemState)
        if let loc = CGEvent(source: nil)?.location {
            self.lastPointerLocation = loc
        }
    }

    /// Returns whether macOS Accessibility permission is granted for `CGEventPost`.
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if !prompt {
            return AXIsProcessTrusted()
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func setTargetDisplay(_ displayID: CGDirectDisplayID) {
        lock.withLock {
            targetDisplayID = displayID != 0 ? displayID : CGMainDisplayID()
            targetDesktopBoundsOverride = nil
        }
    }

    /// Sets explicit unified desktop bounds (used when `VX_MONITOR_ALL_COMBINED` is active).
    public func setTargetDesktopBounds(_ bounds: CGRect?) {
        lock.withLock {
            targetDesktopBoundsOverride = bounds
        }
    }

    /// Non-blocking entry point safe to call directly from Rust `VxHostCallbacks::on_inject_input`.
    public func inject(_ event: VxInputEvent) {
        let copy = event
        injectQueue.async { [weak self] in
            self?.injectOnQueue(copy)
        }
    }

    /// Non-blocking Unicode text injection (`on_inject_text`) via `CGEventKeyboardSetUnicodeString`
    /// supporting full CJK, emoji, and punctuation safely across UTF-16 surrogate pairs.
    public func injectText(_ utf8Text: String) {
        guard !utf8Text.isEmpty else { return }
        injectQueue.async { [weak self] in
            guard let self = self, self.ensureTrusted() else { return }
            self.injectUnicodeStringOnQueue(utf8Text)
        }
    }

    /// Helper to inject an atomic key chord (e.g. Cmd+Tab, Cmd+Space, Ctrl+Alt+Del).
    public func injectComboKeys(keyCodes: [UInt16], modifiers: UInt32) {
        injectQueue.async { [weak self] in
            guard let self = self, self.ensureTrusted() else { return }
            let flags = Self.cgFlags(from: modifiers)
            for code in keyCodes {
                self.postKeyEvent(virtualKey: code, keyDown: true, flags: flags)
            }
            for code in keyCodes.reversed() {
                self.postKeyEvent(virtualKey: code, keyDown: false, flags: flags)
            }
        }
    }

    /// Executes remote host power control actions (`VX_POWER_LOCK`, `SLEEP`, `REBOOT`, `SHUTDOWN`)
    /// asynchronously off the Rust FFI callback thread with graceful diagnostic reporting.
    public func executePowerAction(_ action: UInt32) {
        powerQueue.async { [weak self] in
            let result = Self.performPowerActionSync(action)
            let cb = self?.onPowerActionResult
            DispatchQueue.main.async {
                cb?(action, result.success, result.detail)
            }
        }
    }

    // MARK: - Event Dispatch

    private func ensureTrusted() -> Bool {
        if AXIsProcessTrusted() {
            loggedUntrustedWarning = false
            return true
        }
        if !loggedUntrustedWarning {
            loggedUntrustedWarning = true
        }
        return false
    }

    private func activeBounds() -> CGRect {
        let (did, overrideRect) = lock.withLock { (targetDisplayID, targetDesktopBoundsOverride) }
        return overrideRect ?? CGDisplayBounds(did)
    }

    private func stampAndPost(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.veloxMagicUserData)
        event.post(tap: .cghidEventTap)
    }

    private func injectOnQueue(_ event: VxInputEvent) {
        if event.kind == UInt32(VX_INPUT_GAMEPAD) {
            onGamepadInputReceived?(event)
            return
        }

        guard ensureTrusted() else {
            return
        }

        let bounds = activeBounds()

        switch event.kind {
        case UInt32(VX_INPUT_POINTER_ABS):
            handlePointerAbs(normX: event.x, normY: event.y, bounds: bounds)

        case UInt32(VX_INPUT_POINTER_REL):
            handlePointerRel(dx: event.x, dy: event.y, bounds: bounds)

        case UInt32(VX_INPUT_MOUSE_BUTTON):
            if (event.tool_flags & UInt32(VX_INPUT_FLAG_POINTER_POSITION)) != 0 {
                handlePointerAbs(normX: event.x, normY: event.y, bounds: bounds)
            }
            handleMouseButton(buttonMask: event.code, pressed: event.pressed)

        case UInt32(VX_INPUT_MOUSE_WHEEL):
            handleMouseWheel(dx: event.x, dy: event.y)

        case UInt32(VX_INPUT_KEYBOARD):
            let keyCode = Self.resolveMacVirtualKeyCode(event.code)
            let flags = Self.cgFlags(from: event.modifiers)
            postKeyEvent(virtualKey: keyCode, keyDown: event.pressed, flags: flags)

        case UInt32(VX_INPUT_PEN):
            handleStylusPen(event, bounds: bounds)

        default:
            break
        }
    }

    private func handlePointerAbs(normX: Float, normY: Float, bounds: CGRect) {
        guard bounds.width > 1.0 && bounds.height > 1.0 else { return }

        let clampedX = CGFloat(max(0.0, min(1.0, normX)))
        let clampedY = CGFloat(max(0.0, min(1.0, normY)))
        let target = CGPoint(
            x: bounds.minX + clampedX * (bounds.width - 1.0),
            y: bounds.minY + clampedY * (bounds.height - 1.0)
        )

        let dx = target.x - lastPointerLocation.x
        let dy = target.y - lastPointerLocation.y
        lastPointerLocation = target

        let (eventType, mouseButton) = activeMoveOrDragEventType()
        guard let cgEvent = CGEvent(
            mouseEventSource: eventSource,
            mouseType: eventType,
            mouseCursorPosition: target,
            mouseButton: mouseButton
        ) else {
            return
        }
        cgEvent.setDoubleValueField(.mouseEventDeltaX, value: Double(dx))
        cgEvent.setDoubleValueField(.mouseEventDeltaY, value: Double(dy))
        stampAndPost(cgEvent)
    }

    private func handlePointerRel(dx: Float, dy: Float, bounds: CGRect) {
        let current = CGEvent(source: nil)?.location ?? lastPointerLocation
        let nextX = max(bounds.minX, min(bounds.maxX - 1.0, current.x + CGFloat(dx)))
        let nextY = max(bounds.minY, min(bounds.maxY - 1.0, current.y + CGFloat(dy)))
        let target = CGPoint(x: nextX, y: nextY)
        lastPointerLocation = target

        let (eventType, mouseButton) = activeMoveOrDragEventType()
        guard let cgEvent = CGEvent(
            mouseEventSource: eventSource,
            mouseType: eventType,
            mouseCursorPosition: target,
            mouseButton: mouseButton
        ) else {
            return
        }
        cgEvent.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        cgEvent.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        stampAndPost(cgEvent)
    }

    private func handleMouseButton(buttonMask: UInt32, pressed: Bool) {
        let location = lastPointerLocation != .zero
            ? lastPointerLocation
            : (CGEvent(source: nil)?.location ?? .zero)

        let mouseType: CGEventType
        let cgButton: CGMouseButton
        var otherButtonNumber: Int64? = nil

        if (buttonMask & UInt32(VX_MOUSE_BTN_LEFT)) != 0 {
            mouseType = pressed ? .leftMouseDown : .leftMouseUp
            cgButton = .left
        } else if (buttonMask & UInt32(VX_MOUSE_BTN_RIGHT)) != 0 {
            mouseType = pressed ? .rightMouseDown : .rightMouseUp
            cgButton = .right
        } else if (buttonMask & UInt32(VX_MOUSE_BTN_MIDDLE)) != 0 {
            mouseType = pressed ? .otherMouseDown : .otherMouseUp
            cgButton = .center
            otherButtonNumber = 2
        } else if (buttonMask & UInt32(VX_MOUSE_BTN_X1)) != 0 {
            mouseType = pressed ? .otherMouseDown : .otherMouseUp
            cgButton = .center
            otherButtonNumber = 3
        } else if (buttonMask & UInt32(VX_MOUSE_BTN_X2)) != 0 {
            mouseType = pressed ? .otherMouseDown : .otherMouseUp
            cgButton = .center
            otherButtonNumber = 4
        } else {
            return
        }

        if pressed {
            heldButtonMask |= buttonMask
            let now = CACurrentMediaTime()
            let dist = hypot(location.x - lastClickLocation.x, location.y - lastClickLocation.y)
            if buttonMask == lastClickButton && (now - lastClickTime) <= 0.35 && dist <= 5.0 {
                clickCount = min(3, clickCount + 1)
            } else {
                clickCount = 1
            }
            lastClickTime = now
            lastClickButton = buttonMask
            lastClickLocation = location
        } else {
            heldButtonMask &= ~buttonMask
        }

        guard let cgEvent = CGEvent(
            mouseEventSource: eventSource,
            mouseType: mouseType,
            mouseCursorPosition: location,
            mouseButton: cgButton
        ) else {
            return
        }

        cgEvent.setIntegerValueField(.mouseEventClickState, value: clickCount)
        if let btnNum = otherButtonNumber {
            cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: btnNum)
        }
        stampAndPost(cgEvent)
    }

    private func handleMouseWheel(dx: Float, dy: Float) {
        let pixelY = Int32((dy * 16.0).rounded())
        let pixelX = Int32((dx * 16.0).rounded())
        guard pixelX != 0 || pixelY != 0 else { return }

        guard let cgEvent = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: pixelY,
            wheel2: pixelX,
            wheel3: 0
        ) else {
            return
        }
        stampAndPost(cgEvent)
    }

    private func postKeyEvent(virtualKey: CGKeyCode, keyDown: Bool, flags: CGEventFlags) {
        guard let cgEvent = CGEvent(
            keyboardEventSource: eventSource,
            virtualKey: virtualKey,
            keyDown: keyDown
        ) else {
            return
        }
        if !flags.isEmpty {
            cgEvent.flags = flags
        }
        stampAndPost(cgEvent)
    }

    /// Injects arbitrary UTF-8 strings (CJK, emoji, accented chars, symbols) via `CGEventKeyboardSetUnicodeString`.
    private func injectUnicodeStringOnQueue(_ text: String) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }

        let maxChunkUnits = 16 // Safely below Apple's 20 UniChar per-event limit
        var index = 0
        while index < utf16.count {
            var end = min(utf16.count, index + maxChunkUnits)
            // Never split a UTF-16 surrogate pair across two events.
            if end < utf16.count && (utf16[end - 1] & 0xFC00) == 0xD800 {
                end -= 1
                if end == index {
                    end = min(utf16.count, index + 2)
                }
            }

            let slice = Array(utf16[index..<end])
            if let down = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: slice)
                stampAndPost(down)
                stampAndPost(up)
            }
            index = end
        }
    }

    /// Injects stylus/pen coordinates, pressure, tilt X/Y, twist, and eraser state via CoreGraphics tablet fields.
    private func handleStylusPen(_ event: VxInputEvent, bounds: CGRect) {
        guard bounds.width > 1.0 && bounds.height > 1.0 else { return }

        let clampedX = CGFloat(max(0.0, min(1.0, event.x)))
        let clampedY = CGFloat(max(0.0, min(1.0, event.y)))
        let target = CGPoint(
            x: bounds.minX + clampedX * (bounds.width - 1.0),
            y: bounds.minY + clampedY * (bounds.height - 1.0)
        )
        lastPointerLocation = target

        let phase = event.modifiers
        let isEraser = (event.tool_flags & UInt32(VX_PEN_FLAG_ERASER)) != 0
        let inContact = (event.tool_flags & UInt32(VX_PEN_FLAG_IN_CONTACT)) != 0
        let pressure = Double(max(0.0, min(1.0, event.pressure)))
        let tiltX = Double(max(-1.0, min(1.0, event.tilt_x)))
        let tiltY = Double(max(-1.0, min(1.0, event.tilt_y)))
        let twist = Double(event.twist)

        // Emit tablet proximity when entering proximity or switching between Pen and Eraser tip.
        if !penInProximity || penIsEraser != isEraser {
            postTabletProximity(entering: true, isEraser: isEraser)
            penInProximity = true
            penIsEraser = isEraser
        }

        let mouseType: CGEventType
        switch phase {
        case UInt32(VX_PEN_DOWN):
            mouseType = .leftMouseDown
            penInContact = true
        case UInt32(VX_PEN_MOVE):
            mouseType = (inContact || penInContact) ? .leftMouseDragged : .mouseMoved
        case UInt32(VX_PEN_UP):
            mouseType = .leftMouseUp
            penInContact = false
        default: // VX_PEN_HOVER
            mouseType = .mouseMoved
            penInContact = false
        }

        guard let cgEvent = CGEvent(
            mouseEventSource: eventSource,
            mouseType: mouseType,
            mouseCursorPosition: target,
            mouseButton: .left
        ) else {
            return
        }

        cgEvent.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
        cgEvent.setIntegerValueField(.tabletEventDeviceID, value: 0x5658)
        cgEvent.setDoubleValueField(.tabletEventPointPressure, value: pressure)
        cgEvent.setDoubleValueField(.tabletEventTiltX, value: tiltX)
        cgEvent.setDoubleValueField(.tabletEventTiltY, value: tiltY)
        cgEvent.setDoubleValueField(.tabletEventRotation, value: twist)
        cgEvent.setIntegerValueField(.tabletEventPointButtons, value: Int64(event.code))
        stampAndPost(cgEvent)
    }

    private func postTabletProximity(entering: Bool, isEraser: Bool) {
        guard let proxEvent = CGEvent(source: eventSource) else { return }
        proxEvent.type = .tabletProximity
        proxEvent.setIntegerValueField(.tabletProximityEventVendorID, value: 0x16C0)
        proxEvent.setIntegerValueField(.tabletProximityEventTabletID, value: 0x5658)
        proxEvent.setIntegerValueField(.tabletProximityEventDeviceID, value: 0x5658)
        proxEvent.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        // CoreGraphics pointerType: 1 = Pen, 3 = Eraser
        proxEvent.setIntegerValueField(.tabletProximityEventPointerType, value: isEraser ? 3 : 1)
        stampAndPost(proxEvent)
    }

    // MARK: - Remote Power Control

    private static func performPowerActionSync(_ action: UInt32) -> (success: Bool, detail: String) {
        switch action {
        case UInt32(VX_POWER_LOCK):
            typealias LockFn = @convention(c) () -> Void
            if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) {
                defer { dlclose(handle) }
                if let sym = dlsym(handle, "SACLockScreenImmediate") {
                    let lockFn = unsafeBitCast(sym, to: LockFn.self)
                    lockFn()
                    return (true, "Locked macOS screen via SACLockScreenImmediate")
                }
            }
            let cgSessionPath = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
            if FileManager.default.isExecutableFile(atPath: cgSessionPath),
               runProcess(executable: cgSessionPath, arguments: ["-suspend"]) {
                return (true, "Locked macOS screen via CGSession -suspend")
            }
            if runProcess(executable: "/usr/bin/pmset", arguments: ["displaysleepnow"]) {
                return (true, "Put macOS display to sleep via pmset")
            }
            return (false, "Unable to lock macOS screen")

        case UInt32(VX_POWER_SLEEP):
            let ok = runProcess(executable: "/usr/bin/pmset", arguments: ["sleepnow"])
            return (ok, ok ? "Entered macOS sleep via pmset sleepnow" : "pmset sleepnow failed")

        case UInt32(VX_POWER_REBOOT):
            let status = sendLoginWindowAppleEvent(eventID: AEEventID(kAERestart))
            if status == noErr {
                return (true, "Dispatched reboot AppleEvent to loginwindow")
            }
            return (false, "macOS reboot blocked (OSStatus \(status)); grant Automation permission for System Events / loginwindow")

        case UInt32(VX_POWER_SHUTDOWN):
            let status = sendLoginWindowAppleEvent(eventID: AEEventID(kAEShutDown))
            if status == noErr {
                return (true, "Dispatched shutdown AppleEvent to loginwindow")
            }
            return (false, "macOS shutdown blocked (OSStatus \(status)); grant Automation permission for System Events / loginwindow")

        default:
            return (false, "Unsupported power action \(action)")
        }
    }

    private static func runProcess(executable: String, arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func sendLoginWindowAppleEvent(eventID: AEEventID) -> OSStatus {
        let bundleID = "com.apple.loginwindow"
        var targetDesc = AEAddressDesc()
        let createTargetErr: OSErr = bundleID.withCString { cStr in
            AECreateDesc(
                DescType(typeApplicationBundleID),
                cStr,
                Int(strlen(cStr)),
                &targetDesc
            )
        }
        guard createTargetErr == noErr else { return OSStatus(createTargetErr) }
        defer { AEDisposeDesc(&targetDesc) }

        var appleEvent = AppleEvent()
        let createEventErr: OSErr = AECreateAppleEvent(
            AEEventClass(kCoreEventClass),
            eventID,
            &targetDesc,
            AEReturnID(kAutoGenerateReturnID),
            AETransactionID(kAnyTransactionID),
            &appleEvent
        )
        guard createEventErr == noErr else { return OSStatus(createEventErr) }
        defer { AEDisposeDesc(&appleEvent) }

        var reply = AppleEvent()
        let sendStatus = AESendMessage(
            &appleEvent,
            &reply,
            AESendMode(kAENoReply),
            kAEDefaultTimeout
        )
        AEDisposeDesc(&reply)
        return sendStatus
    }

    private func activeMoveOrDragEventType() -> (CGEventType, CGMouseButton) {
        if (heldButtonMask & UInt32(VX_MOUSE_BTN_LEFT)) != 0 {
            return (.leftMouseDragged, .left)
        }
        if (heldButtonMask & UInt32(VX_MOUSE_BTN_RIGHT)) != 0 {
            return (.rightMouseDragged, .right)
        }
        if (heldButtonMask & UInt32(VX_MOUSE_BTN_MIDDLE | VX_MOUSE_BTN_X1 | VX_MOUSE_BTN_X2)) != 0 {
            return (.otherMouseDragged, .center)
        }
        return (.mouseMoved, .left)
    }

    private static func cgFlags(from modifiers: UInt32) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (modifiers & UInt32(VX_MOD_SHIFT)) != 0 { flags.insert(.maskShift) }
        if (modifiers & UInt32(VX_MOD_CTRL)) != 0 { flags.insert(.maskControl) }
        if (modifiers & UInt32(VX_MOD_ALT)) != 0 { flags.insert(.maskAlternate) }
        if (modifiers & UInt32(VX_MOD_META)) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    /// Passes native macOS `CGKeyCode` (`0...127`) through directly (Rust `vx-input` already translates
    /// cross-OS HID/WinVK/Android/OHOS keys to macOS `CGKeyCode` when `vx_host_set_os_info(VX_OS_MACOS)` is set).
    private static func resolveMacVirtualKeyCode(_ code: UInt32) -> CGKeyCode {
        if code <= 0x7F {
            return CGKeyCode(code)
        }
        switch code {
        case 0x0100: return CGKeyCode(kVK_ForwardDelete)
        case 0x0101: return CGKeyCode(kVK_Home)
        case 0x0102: return CGKeyCode(kVK_End)
        case 0x0103: return CGKeyCode(kVK_PageUp)
        case 0x0104: return CGKeyCode(kVK_PageDown)
        case 0x0105: return CGKeyCode(kVK_UpArrow)
        case 0x0106: return CGKeyCode(kVK_DownArrow)
        case 0x0107: return CGKeyCode(kVK_LeftArrow)
        case 0x0108: return CGKeyCode(kVK_RightArrow)
        default:
            return CGKeyCode(code & 0x7F)
        }
    }
}
