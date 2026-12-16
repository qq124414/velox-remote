import AppKit
import CVeloxCore
import Foundation

struct VeloxPenSample: Sendable {
    let pressure: Float
    let tiltX: Float
    let tiltY: Float
    let twist: Float
    let buttons: UInt32
    let phase: UInt32
    let isEraser: Bool
}

enum VeloxInputTranslator {
    /// Converts AppKit `NSEvent.ModifierFlags` to `vx_core.h` `VX_MOD_*` bitmasks.
    static func modifiersMask(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.shift) { mask |= UInt32(VX_MOD_SHIFT) }
        if flags.contains(.control) { mask |= UInt32(VX_MOD_CTRL) }
        if flags.contains(.option) { mask |= UInt32(VX_MOD_ALT) }
        if flags.contains(.command) { mask |= UInt32(VX_MOD_META) }
        return mask
    }

    /// Converts AppKit `NSEvent.pressedMouseButtons` bitmask to `vx_core.h` `VX_MOUSE_BTN_*`.
    static func mouseButtonMask(from pressedMask: Int) -> UInt32 {
        var mask: UInt32 = 0
        if (pressedMask & (1 << 0)) != 0 { mask |= UInt32(VX_MOUSE_BTN_LEFT) }
        if (pressedMask & (1 << 1)) != 0 { mask |= UInt32(VX_MOUSE_BTN_RIGHT) }
        if (pressedMask & (1 << 2)) != 0 { mask |= UInt32(VX_MOUSE_BTN_MIDDLE) }
        if (pressedMask & (1 << 3)) != 0 { mask |= UInt32(VX_MOUSE_BTN_X1) }
        if (pressedMask & (1 << 4)) != 0 { mask |= UInt32(VX_MOUSE_BTN_X2) }
        return mask
    }

    /// Extracts stylus/tablet pen pressure, tilt, twist, and eraser state from AppKit `NSEvent` if present.
    static func penSample(from event: NSEvent, phase: UInt32, activePointingDevice: NSEvent.PointingDeviceType) -> VeloxPenSample? {
        let isTabletSubtype = event.subtype == .tabletPoint || event.subtype == .tabletProximity
        let isPenTool = activePointingDevice == .pen || activePointingDevice == .eraser
        guard isTabletSubtype || isPenTool else { return nil }

        let pressure = Float(min(max(event.pressure, 0.0), 1.0))
        let tiltX = Float(min(max(event.tilt.x, -1.0), 1.0))
        let tiltY = Float(min(max(event.tilt.y, -1.0), 1.0))
        let twist = Float(event.rotation)
        let buttons = UInt32(event.buttonMask.rawValue)
        let isEraser = activePointingDevice == .eraser

        return VeloxPenSample(
            pressure: pressure,
            tiltX: tiltX,
            tiltY: tiltY,
            twist: twist,
            buttons: buttons,
            phase: phase,
            isEraser: isEraser
        )
    }

    /// Maps an AppKit view-local point (origin bottom-left) to remote normalized top-left coordinates [0, 1] x [0, 1],
    /// accurately removing aspect-ratio letterboxing bars when remote resolution differs from the view aspect ratio.
    static func normalizedRemotePoint(
        viewPoint: CGPoint,
        viewBounds: CGRect,
        remoteWidth: UInt32,
        remoteHeight: UInt32
    ) -> (x: Float, y: Float) {
        guard viewBounds.width > 1, viewBounds.height > 1 else {
            return (0.5, 0.5)
        }

        let contentRect: CGRect
        if remoteWidth > 0 && remoteHeight > 0 {
            let videoAspect = CGFloat(remoteWidth) / CGFloat(remoteHeight)
            let viewAspect = viewBounds.width / viewBounds.height
            if viewAspect > videoAspect {
                let fittedWidth = viewBounds.height * videoAspect
                let offsetX = (viewBounds.width - fittedWidth) * 0.5
                contentRect = CGRect(x: offsetX, y: 0, width: fittedWidth, height: viewBounds.height)
            } else {
                let fittedHeight = viewBounds.width / videoAspect
                let offsetY = (viewBounds.height - fittedHeight) * 0.5
                contentRect = CGRect(x: 0, y: offsetY, width: viewBounds.width, height: fittedHeight)
            }
        } else {
            contentRect = viewBounds
        }

        let normX = (viewPoint.x - contentRect.minX) / max(contentRect.width, 1)
        let normY = 1.0 - ((viewPoint.y - contentRect.minY) / max(contentRect.height, 1))

        let clampedX = Float(min(max(normX, 0.0), 1.0))
        let clampedY = Float(min(max(normY, 0.0), 1.0))
        return (clampedX, clampedY)
    }

    /// Detects modifier key press/release transitions from AppKit `flagsChanged(with:)`.
    static func modifierKeyTransition(
        for keyCode: UInt16,
        flags: NSEvent.ModifierFlags
    ) -> Bool? {
        switch keyCode {
        case 56, 60: return flags.contains(.shift)
        case 59, 62: return flags.contains(.control)
        case 58, 61: return flags.contains(.option)
        case 55, 54: return flags.contains(.command)
        case 57: return flags.contains(.capsLock)
        default: return nil
        }
    }
}
