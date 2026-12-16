import AppKit
import SwiftUI

/// Exact 1:1 native SwiftUI & AppKit vector renderer for Velox Remote's master brand artwork
/// (`assets/logo/velox-logo.svg`, `velox-mark.svg`, and `velox-menubar.svg`).
///
/// Master 1024x1024 coordinates:
/// - Tile: rx=236, linear gradient #22242A -> #141416, inner rim #FFFFFF@0.12 (sw=6), outer rim #000000@0.35 (sw=4)
/// - Right Companion Wing: stadium capsule (512.0, 732.0) <-> (657.3, 462.16), r=64 (#A1A1AA on dark / #8E8E93 on light)
/// - Left Primary Wing: stadium capsule (288.0, 316.0) <-> (512.0, 732.0), r=64 (#F5F5F7 on dark / #141414 on light)
/// - P2P Live Node: circle (736.0, 316.0), r=64 (#1677FF)
struct VeloxLogoMark: View {
    var size: CGFloat = 28
    var showTile: Bool = true

    private static let tileTop = Color(hex: 0x22242A)
    private static let tileBottom = Color(hex: 0x141416)
    private static let rightWingOnTile = Color(hex: 0xA1A1AA)
    private static let leftWingOnTile = Color(hex: 0xF5F5F7)
    private static let rightWingAdaptive = Color.veloxAdaptive(lightHex: 0x8E8E93, darkHex: 0xA1A1AA)
    private static let leftWingAdaptive = Color.veloxAdaptive(lightHex: 0x141414, darkHex: 0xF5F5F7)
    private static let liveNodeBlue = Color(hex: 0x1677FF)

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            let s = side / 1024.0
            let originX = (canvasSize.width - side) * 0.5
            let originY = (canvasSize.height - side) * 0.5

            context.translateBy(x: originX, y: originY)

            if showTile {
                let outerRect = CGRect(x: 0, y: 0, width: side, height: side)
                let tilePath = Path(roundedRect: outerRect, cornerRadius: 236.0 * s, style: .continuous)
                context.fill(
                    tilePath,
                    with: .linearGradient(
                        Gradient(colors: [Self.tileTop, Self.tileBottom]),
                        startPoint: CGPoint(x: side * 0.5, y: 0),
                        endPoint: CGPoint(x: side * 0.5, y: side)
                    )
                )

                let innerRimRect = CGRect(x: 12.0 * s, y: 12.0 * s, width: 1000.0 * s, height: 1000.0 * s)
                let innerRimPath = Path(roundedRect: innerRimRect, cornerRadius: 224.0 * s, style: .continuous)
                context.stroke(
                    innerRimPath,
                    with: .color(Color.white.opacity(0.12)),
                    lineWidth: max(0.5, 6.0 * s)
                )

                let outerRimRect = CGRect(x: 2.0 * s, y: 2.0 * s, width: 1020.0 * s, height: 1020.0 * s)
                let outerRimPath = Path(roundedRect: outerRimRect, cornerRadius: 234.0 * s, style: .continuous)
                context.stroke(
                    outerRimPath,
                    with: .color(Color.black.opacity(0.35)),
                    lineWidth: max(0.5, 4.0 * s)
                )
            }

            let rightColor = showTile ? Self.rightWingOnTile : Self.rightWingAdaptive
            let leftColor = showTile ? Self.leftWingOnTile : Self.leftWingAdaptive

            // 1. Right Companion Wing
            var rightPath = Path()
            rightPath.move(to: CGPoint(x: 512.0 * s, y: 732.0 * s))
            rightPath.addLine(to: CGPoint(x: 657.3 * s, y: 462.16 * s))
            context.stroke(
                rightPath,
                with: .color(rightColor),
                style: StrokeStyle(lineWidth: 128.0 * s, lineCap: .round, lineJoin: .round)
            )

            // 2. Left Primary Wing
            var leftPath = Path()
            leftPath.move(to: CGPoint(x: 288.0 * s, y: 316.0 * s))
            leftPath.addLine(to: CGPoint(x: 512.0 * s, y: 732.0 * s))
            context.stroke(
                leftPath,
                with: .color(leftColor),
                style: StrokeStyle(lineWidth: 128.0 * s, lineCap: .round, lineJoin: .round)
            )

            // 3. P2P Live Node Circle (cx=736, cy=316, r=64)
            let nodeRect = CGRect(
                x: (736.0 - 64.0) * s,
                y: (316.0 - 64.0) * s,
                width: 128.0 * s,
                height: 128.0 * s
            )
            context.fill(Path(ellipseIn: nodeRect), with: .color(Self.liveNodeBlue))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Renders the exact `24x24` `assets/logo/velox-menubar.svg` monochrome template icon as a crisp `NSImage`
/// (`isTemplate = true`) for macOS `MenuBarExtra`.
enum VeloxMenuBarIconFactory {
    @MainActor
    private static var cachedActive: NSImage?
    @MainActor
    private static var cachedIdle: NSImage?

    @MainActor
    static func makeTemplateImage(isActive: Bool) -> NSImage {
        if isActive, let cached = cachedActive { return cached }
        if !isActive, let cached = cachedIdle { return cached }

        let ptSize = NSSize(width: 18, height: 18)
        let image = NSImage(size: ptSize, flipped: true) { rect in
            let s = min(rect.width, rect.height) / 24.0
            let ox = (rect.width - 24.0 * s) * 0.5
            let oy = (rect.height - 24.0 * s) * 0.5

            let baseAlpha: CGFloat = isActive ? 1.0 : 0.72
            let strokeWidth = 4.12 * s // 2 * r (2.06)

            // 1. Right Companion Wing (fill-opacity="0.55")
            let rightPath = NSBezierPath()
            rightPath.lineWidth = strokeWidth
            rightPath.lineCapStyle = .round
            rightPath.move(to: NSPoint(x: ox + 12.0 * s, y: oy + 18.685 * s))
            rightPath.line(to: NSPoint(x: ox + 16.67 * s, y: oy + 10.015 * s))
            NSColor.black.withAlphaComponent(0.55 * baseAlpha).setStroke()
            rightPath.stroke()

            // 2. Left Primary Wing (solid)
            let leftPath = NSBezierPath()
            leftPath.lineWidth = strokeWidth
            leftPath.lineCapStyle = .round
            leftPath.move(to: NSPoint(x: ox + 4.81 * s, y: oy + 5.315 * s))
            leftPath.line(to: NSPoint(x: ox + 12.0 * s, y: oy + 18.685 * s))
            NSColor.black.withAlphaComponent(baseAlpha).setStroke()
            leftPath.stroke()

            // 3. P2P Live Node (cx=19.19, cy=5.32, r=2.06)
            let nodeRect = NSRect(
                x: ox + (19.19 - 2.06) * s,
                y: oy + (5.32 - 2.06) * s,
                width: 4.12 * s,
                height: 4.12 * s
            )
            NSColor.black.withAlphaComponent(baseAlpha).setFill()
            NSBezierPath(ovalIn: nodeRect).fill()

            return true
        }

        image.isTemplate = true
        if isActive {
            cachedActive = image
        } else {
            cachedIdle = image
        }
        return image
    }
}
