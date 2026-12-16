import CoreHaptics
import CVeloxCore
import Foundation
import GameController

/// Snapshot of a connected physical gamepad state mapped to `include/vx_core.h` `VX_GAMEPAD_*` flags.
public struct GamepadStateSnapshot: Sendable {
    public let gamepadId: UInt8
    public let buttons: UInt32
    public let lx: Float
    public let ly: Float
    public let rx: Float
    public let ry: Float
    public let lt: Float
    public let rt: Float
}

private final class ControllerHapticsSlot {
    let controller: GCController
    var leftEngine: CHHapticEngine?
    var rightEngine: CHHapticEngine?
    var fallbackEngine: CHHapticEngine?

    init(controller: GCController) {
        self.controller = controller
    }

    func stopAll() {
        leftEngine?.stop(completionHandler: nil)
        rightEngine?.stop(completionHandler: nil)
        fallbackEngine?.stop(completionHandler: nil)
        leftEngine = nil
        rightEngine = nil
        fallbackEngine = nil
    }
}

/// Bridges Apple `GameController` (`GCController`) physical controllers (Xbox, DualSense, MFi, Switch Pro)
/// directly into `vx_client_send_gamepad` and drives dual-motor `CoreHaptics` (`CHHapticEngine`)
/// rumble when `on_rumble` arrives from the remote host.
public final class GameControllerBridge: @unchecked Sendable {
    public var onGamepadStateChanged: ((GamepadStateSnapshot) -> Void)?
    public var onControllersChanged: (([String]) -> Void)?

    private let lock = NSLock()
    private let hapticsQueue = DispatchQueue(
        label: "com.veloxremote.media.gamepad.haptics",
        qos: .userInteractive
    )

    private var enginePtr: OpaquePointer?
    private var slots: [UInt8: ControllerHapticsSlot] = [:]
    private var running: Bool = false
    private var connectObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?

    public init(engine: OpaquePointer? = nil) {
        self.enginePtr = engine
    }

    deinit {
        stop()
    }

    public static var currentlyConnectedControllerNames: [String] {
        GCController.controllers().map { controller in
            controller.vendorName ?? controller.productCategory
        }
    }

    public var connectedControllerNames: [String] {
        lock.lock()
        let active = slots.keys.sorted().compactMap { id -> String? in
            guard let ctrl = slots[id]?.controller else { return nil }
            return ctrl.vendorName ?? ctrl.productCategory
        }
        lock.unlock()
        if !active.isEmpty {
            return active
        }
        return Self.currentlyConnectedControllerNames
    }

    public func setEngine(_ engine: OpaquePointer?) {
        lock.lock()
        enginePtr = engine
        lock.unlock()
    }

    public func start(engine: OpaquePointer? = nil) {
        if let engine = engine {
            setEngine(engine)
        }

        lock.lock()
        if running {
            lock.unlock()
            return
        }
        running = true
        lock.unlock()

        GCController.shouldMonitorBackgroundEvents = true

        connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let controller = notification.object as? GCController else { return }
            self?.registerController(controller)
        }

        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let controller = notification.object as? GCController else { return }
            self?.unregisterController(controller)
        }

        for controller in GCController.controllers() {
            registerController(controller)
        }
    }

    public func stop() {
        lock.lock()
        running = false
        let existingSlots = slots
        slots.removeAll()
        let cObs = connectObserver
        let dObs = disconnectObserver
        connectObserver = nil
        disconnectObserver = nil
        lock.unlock()

        if let cObs = cObs { NotificationCenter.default.removeObserver(cObs) }
        if let dObs = dObs { NotificationCenter.default.removeObserver(dObs) }

        for (_, slot) in existingSlots {
            slot.controller.extendedGamepad?.valueChangedHandler = nil
            slot.stopAll()
        }
    }

    /// Triggers dual-motor `CoreHaptics` rumble on the matching physical controller (`on_rumble`).
    public func triggerRumble(
        gamepadId: UInt8,
        lowFreq: Float,
        highFreq: Float,
        durationMs: UInt32
    ) {
        let clampedLow = max(0.0, min(1.0, lowFreq))
        let clampedHigh = max(0.0, min(1.0, highFreq))
        let durationSec = max(0.015, min(5.0, Double(durationMs) / 1000.0))

        hapticsQueue.async { [weak self] in
            guard let self = self else { return }

            self.lock.lock()
            let slot = self.slots[gamepadId] ?? self.slots[0]
            self.lock.unlock()

            guard let validSlot = slot,
                  let haptics = validSlot.controller.haptics else {
                return
            }

            if clampedLow <= 0.001 && clampedHigh <= 0.001 {
                validSlot.leftEngine?.stop(completionHandler: nil)
                validSlot.rightEngine?.stop(completionHandler: nil)
                validSlot.fallbackEngine?.stop(completionHandler: nil)
                return
            }

            let supported = haptics.supportedLocalities
            var playedSplit = false

            if supported.contains(.leftHandle) && clampedLow > 0.001 {
                if validSlot.leftEngine == nil {
                    validSlot.leftEngine = haptics.createEngine(withLocality: .leftHandle)
                }
                if let left = validSlot.leftEngine {
                    Self.playContinuousRumble(
                        engine: left,
                        intensity: clampedLow,
                        sharpness: 0.15,
                        duration: durationSec
                    )
                    playedSplit = true
                }
            }

            if supported.contains(.rightHandle) && clampedHigh > 0.001 {
                if validSlot.rightEngine == nil {
                    validSlot.rightEngine = haptics.createEngine(withLocality: .rightHandle)
                }
                if let right = validSlot.rightEngine {
                    Self.playContinuousRumble(
                        engine: right,
                        intensity: clampedHigh,
                        sharpness: 0.85,
                        duration: durationSec
                    )
                    playedSplit = true
                }
            }

            if !playedSplit {
                if validSlot.fallbackEngine == nil {
                    validSlot.fallbackEngine = haptics.createEngine(withLocality: .default)
                }
                if let fallback = validSlot.fallbackEngine {
                    let combinedIntensity = max(clampedLow, clampedHigh)
                    let sharpness: Float = clampedHigh > clampedLow ? 0.7 : 0.25
                    Self.playContinuousRumble(
                        engine: fallback,
                        intensity: combinedIntensity,
                        sharpness: sharpness,
                        duration: durationSec
                    )
                }
            }
        }
    }

    // MARK: - Controller Registration & Mapping

    private func registerController(_ controller: GCController) {
        guard let extended = controller.extendedGamepad else { return }

        lock.lock()
        if slots.values.contains(where: { $0.controller === controller }) {
            lock.unlock()
            return
        }

        // Assign first free slot in 0...3.
        guard let padId = (0..<4).map({ UInt8($0) }).first(where: { slots[$0] == nil }) else {
            lock.unlock()
            return
        }

        slots[padId] = ControllerHapticsSlot(controller: controller)
        let names = slots.keys.sorted().compactMap { id -> String? in
            guard let c = slots[id]?.controller else { return nil }
            return c.vendorName ?? c.productCategory
        }
        let notify = onControllersChanged
        lock.unlock()

        extended.valueChangedHandler = { [weak self] gamepad, _ in
            self?.emitGamepadState(padId: padId, gamepad: gamepad)
        }

        notify?(names)
    }

    private func unregisterController(_ controller: GCController) {
        lock.lock()
        var removedSlot: ControllerHapticsSlot?
        for (id, slot) in slots where slot.controller === controller {
            removedSlot = slots.removeValue(forKey: id)
            break
        }
        let names = slots.keys.sorted().compactMap { id -> String? in
            guard let c = slots[id]?.controller else { return nil }
            return c.vendorName ?? c.productCategory
        }
        let notify = onControllersChanged
        lock.unlock()

        removedSlot?.controller.extendedGamepad?.valueChangedHandler = nil
        removedSlot?.stopAll()
        notify?(names)
    }

    private func emitGamepadState(padId: UInt8, gamepad: GCExtendedGamepad) {
        var buttons: UInt32 = 0

        if gamepad.dpad.up.isPressed    { buttons |= UInt32(VX_GAMEPAD_DPAD_UP) }
        if gamepad.dpad.down.isPressed  { buttons |= UInt32(VX_GAMEPAD_DPAD_DOWN) }
        if gamepad.dpad.left.isPressed  { buttons |= UInt32(VX_GAMEPAD_DPAD_LEFT) }
        if gamepad.dpad.right.isPressed { buttons |= UInt32(VX_GAMEPAD_DPAD_RIGHT) }

        if gamepad.buttonMenu.isPressed               { buttons |= UInt32(VX_GAMEPAD_START) }
        if gamepad.buttonOptions?.isPressed == true   { buttons |= UInt32(VX_GAMEPAD_BACK) }
        if gamepad.buttonHome?.isPressed == true      { buttons |= UInt32(VX_GAMEPAD_GUIDE) }

        if gamepad.leftThumbstickButton?.isPressed == true  { buttons |= UInt32(VX_GAMEPAD_LEFT_THUMB) }
        if gamepad.rightThumbstickButton?.isPressed == true { buttons |= UInt32(VX_GAMEPAD_RIGHT_THUMB) }
        if gamepad.leftShoulder.isPressed                   { buttons |= UInt32(VX_GAMEPAD_LEFT_SHOULDER) }
        if gamepad.rightShoulder.isPressed                  { buttons |= UInt32(VX_GAMEPAD_RIGHT_SHOULDER) }

        if gamepad.buttonA.isPressed { buttons |= UInt32(VX_GAMEPAD_A) }
        if gamepad.buttonB.isPressed { buttons |= UInt32(VX_GAMEPAD_B) }
        if gamepad.buttonX.isPressed { buttons |= UInt32(VX_GAMEPAD_X) }
        if gamepad.buttonY.isPressed { buttons |= UInt32(VX_GAMEPAD_Y) }

        let lx = gamepad.leftThumbstick.xAxis.value
        let ly = gamepad.leftThumbstick.yAxis.value
        let rx = gamepad.rightThumbstick.xAxis.value
        let ry = gamepad.rightThumbstick.yAxis.value
        let lt = gamepad.leftTrigger.value
        let rt = gamepad.rightTrigger.value

        lock.lock()
        let engine = enginePtr
        let handler = onGamepadStateChanged
        lock.unlock()

        if let engine = engine {
            _ = vx_client_send_gamepad(engine, padId, buttons, lx, ly, rx, ry, lt, rt)
        }

        if let handler = handler {
            handler(
                GamepadStateSnapshot(
                    gamepadId: padId,
                    buttons: buttons,
                    lx: lx,
                    ly: ly,
                    rx: rx,
                    ry: ry,
                    lt: lt,
                    rt: rt
                )
            )
        }
    }

    private static func playContinuousRumble(
        engine: CHHapticEngine,
        intensity: Float,
        sharpness: Float,
        duration: TimeInterval
    ) {
        do {
            try engine.start()
            let intensityParam = CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity)
            let sharpnessParam = CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [intensityParam, sharpnessParam],
                relativeTime: 0,
                duration: duration
            )
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Gracefully ignore transient controller disconnect or unsupported haptic locality errors.
        }
    }
}
