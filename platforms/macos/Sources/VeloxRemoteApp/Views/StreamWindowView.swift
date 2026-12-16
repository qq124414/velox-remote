import AppKit
import CoreGraphics
import CVeloxCore
import SwiftUI
import UniformTypeIdentifiers
import VeloxMedia

/// Full-bleed zero-copy Metal streaming screen hosting `MetalStreamRenderer`,
/// native AppKit absolute/relative mouse + cross-OS keyboard (`VX_KEY_DOMAIN_MACOS_CG`) +
/// tablet/stylus pressure & tilt (`vx_client_send_pen`), clean drop overlay, and Floating HUD.
struct StreamWindowView: View {
    @Bindable var controller: VeloxEngineController

    @ViewState private var isHudExpanded = false
    @ViewState private var isFileDropTargeted = false

    private var s: VeloxStrings { controller.strings }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VeloxMetalStreamRepresentable(
                controller: controller,
                isHudExpanded: $isHudExpanded
            )
            .ignoresSafeArea()

            if isFileDropTargeted {
                fileDropOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }

            FloatingHudView(
                controller: controller,
                isExpanded: $isHudExpanded
            )
        }
        .animation(VeloxMotion.snappy, value: isFileDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .onDisappear {
            controller.relativePointerLocked = false
        }
    }

    private var fileDropOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: VeloxRadius.xl, style: .continuous)
                .fill(VeloxColors.blueTint)
                .overlay(
                    RoundedRectangle(cornerRadius: VeloxRadius.xl, style: .continuous)
                        .strokeBorder(VeloxColors.blueAccent.opacity(0.8), lineWidth: 2)
                )
                .padding(VeloxSpacing.lg)

            VStack(spacing: VeloxSpacing.md) {
                ZStack {
                    Circle()
                        .fill(VeloxColors.blueTint)
                        .frame(width: 52, height: 52)
                    Image(systemName: "arrow.up.doc")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(VeloxColors.blueAccent)
                }

                Text("\(s.dropToSendTo) \(controller.activePeerName)")
                    .font(VeloxTypography.titleSection)
                    .foregroundStyle(VeloxColors.textPrimary)

                Text(s.dropVerifiedHint)
                    .font(VeloxTypography.bodySecondary)
                    .foregroundStyle(VeloxColors.textSecondary)
            }
            .padding(.horizontal, VeloxSpacing.xxxl)
            .padding(.vertical, VeloxSpacing.xxl)
            .veloxLiquidGlass(in: RoundedRectangle(cornerRadius: VeloxRadius.xl, style: .continuous))
        }
        .allowsHitTesting(false)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var resolvedURLs: [URL] = []
            for provider in validProviders {
                if let url = await loadFileURL(from: provider) {
                    resolvedURLs.append(url)
                }
            }
            if !resolvedURLs.isEmpty {
                await MainActor.run {
                    controller.sendFiles(urls: resolvedURLs)
                }
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// Dedicated secondary macOS window (`副屏窗口`) for multi-monitor sessions (`DESIGN_SYSTEM.md §7.3.B`).
struct SecondaryStreamWindowView: View {
    @Bindable var controller: VeloxEngineController
    let initialMonitorIndex: UInt32

    @ViewState private var selectedMonitorIndex: UInt32
    @ViewState private var dummyHudExpanded = false

    private var s: VeloxStrings { controller.strings }

    init(controller: VeloxEngineController, initialMonitorIndex: UInt32) {
        self.controller = controller
        self.initialMonitorIndex = initialMonitorIndex
        self._selectedMonitorIndex = ViewState(initialValue: initialMonitorIndex)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            if controller.isStreamingPresented {
                VeloxMetalStreamRepresentable(
                    controller: controller,
                    isHudExpanded: $dummyHudExpanded
                )
                .ignoresSafeArea()

                // Compact top liquid-glass display selector pill
                HStack(spacing: VeloxSpacing.sm) {
                    Text(s.hudSecondWindow)
                        .font(VeloxTypography.caption)
                        .foregroundStyle(VeloxColors.textSecondary)

                    ForEach(controller.remoteMonitors) { mon in
                        let active = selectedMonitorIndex == mon.index
                        Button {
                            selectedMonitorIndex = mon.index
                            controller.selectMonitor(mon.index)
                        } label: {
                            Text(mon.displayLabel(using: s))
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? VeloxColors.blueAccent : VeloxColors.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(Capsule().fill(active ? VeloxColors.blueTint : VeloxColors.glassChip))
                        }
                        .buttonStyle(VeloxTactileScaleButtonStyle())
                    }

                    let allIdx = UInt32(VX_MONITOR_ALL_COMBINED)
                    Button {
                        selectedMonitorIndex = allIdx
                        controller.selectMonitor(allIdx)
                    } label: {
                        Text(s.hudAllMonitors)
                            .font(.system(size: 11.5, weight: selectedMonitorIndex == allIdx ? .semibold : .medium))
                            .foregroundStyle(selectedMonitorIndex == allIdx ? VeloxColors.blueAccent : VeloxColors.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(Capsule().fill(selectedMonitorIndex == allIdx ? VeloxColors.blueTint : VeloxColors.glassChip))
                    }
                    .buttonStyle(VeloxTactileScaleButtonStyle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .veloxLiquidGlass(in: Capsule())
                .padding(.top, VeloxSpacing.md)
            } else {
                VeloxEmptyStateCard(
                    iconName: "display.2",
                    title: s.filesRemoteEmptyTitle,
                    subtitle: s.filesRemoteEmptySubtitle
                )
                .padding(VeloxSpacing.xxl)
            }
        }
        .onAppear {
            if controller.isStreamingPresented {
                controller.selectMonitor(initialMonitorIndex)
            }
        }
    }
}

// MARK: - Active Stream View Registry (Multi-Window Safe Detach)

@MainActor
private final class VeloxStreamViewRegistry {
    static let shared = VeloxStreamViewRegistry()

    private struct WeakBox {
        weak var view: VeloxInteractiveStreamNSView?
    }

    private var entries: [WeakBox] = []

    func register(_ view: VeloxInteractiveStreamNSView) {
        prune()
        if !entries.contains(where: { $0.view === view }) {
            entries.append(WeakBox(view: view))
        }
    }

    func unregister(_ view: VeloxInteractiveStreamNSView, renderer: MetalStreamRenderer?) {
        entries.removeAll { $0.view == nil || $0.view === view }
        if view.delegate === renderer {
            view.delegate = nil
        }
        if let remaining = entries.last?.view {
            renderer?.attach(to: remaining)
        } else {
            renderer?.detach()
        }
    }

    private func prune() {
        entries.removeAll { $0.view == nil }
    }
}

// MARK: - NSViewRepresentable Hosting Subclassed VeloxMetalStreamView

private struct VeloxMetalStreamRepresentable: NSViewRepresentable {
    let controller: VeloxEngineController
    @Binding var isHudExpanded: Bool

    func makeNSView(context: Context) -> VeloxInteractiveStreamNSView {
        let view = VeloxInteractiveStreamNSView(
            frame: .zero,
            renderer: controller.clientPipeline.renderer
        )
        VeloxStreamViewRegistry.shared.register(view)
        view.controller = controller
        view.onEscapePressed = {
            if controller.relativePointerLocked {
                controller.relativePointerLocked = false
                return true
            }
            if isHudExpanded {
                withAnimation(VeloxMotion.drawer) {
                    isHudExpanded = false
                }
                return true
            }
            return false
        }
        return view
    }

    func updateNSView(_ nsView: VeloxInteractiveStreamNSView, context: Context) {
        VeloxStreamViewRegistry.shared.register(nsView)
        if let renderer = controller.clientPipeline.renderer, nsView.delegate !== renderer {
            nsView.bind(renderer: renderer)
        }
        nsView.controller = controller
        nsView.setRelativePointerLock(controller.relativePointerLocked)
        nsView.onEscapePressed = {
            if controller.relativePointerLocked {
                controller.relativePointerLocked = false
                return true
            }
            if isHudExpanded {
                withAnimation(VeloxMotion.drawer) {
                    isHudExpanded = false
                }
                return true
            }
            return false
        }
        if !isHudExpanded, nsView.window?.isKeyWindow == true, nsView.window?.firstResponder !== nsView {
            nsView.window?.makeFirstResponder(nsView)
        }
    }

    static func dismantleNSView(_ nsView: VeloxInteractiveStreamNSView, coordinator: ()) {
        nsView.setRelativePointerLock(false)
        VeloxStreamViewRegistry.shared.unregister(nsView, renderer: nsView.streamRenderer)
    }
}

// MARK: - AppKit Subclass of VeloxMetalStreamView (Mouse, Cross-OS Keyboard & Stylus Pen Capture)

private final class VeloxInteractiveStreamNSView: VeloxMetalStreamView {
    weak var controller: VeloxEngineController?
    var onEscapePressed: (() -> Bool)?

    private var trackingArea: NSTrackingArea?
    private var isRelativeLocked = false
    private var isCursorHidden = false
    private var activePointingDevice: NSEvent.PointingDeviceType = .unknown

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resignFirstResponder() -> Bool {
        setRelativePointerLock(false)
        return super.resignFirstResponder()
    }

    func setRelativePointerLock(_ locked: Bool) {
        guard isRelativeLocked != locked else { return }
        isRelativeLocked = locked
        if locked {
            CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
            if !isCursorHidden {
                NSCursor.hide()
                isCursorHidden = true
            }
        } else {
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            if isCursorHidden {
                NSCursor.unhide()
                isCursorHidden = false
            }
        }
    }

    // MARK: - Tablet / Stylus Proximity & Pressure Events

    override func tabletProximity(with event: NSEvent) {
        activePointingDevice = event.isEnteringProximity ? event.pointingDeviceType : .unknown
    }

    override func tabletPoint(with event: NSEvent) {
        if !forwardPenEventIfApplicable(event, phase: UInt32(VX_PEN_MOVE)) {
            forwardPointerEvent(event)
        }
    }

    private func forwardPenEventIfApplicable(_ event: NSEvent, phase: UInt32) -> Bool {
        guard let controller, !controller.viewOnlyMode else { return false }
        guard let pen = VeloxInputTranslator.penSample(
            from: event,
            phase: phase,
            activePointingDevice: activePointingDevice
        ) else {
            return false
        }
        let pt = normalizedPoint(from: event)
        controller.sendPen(
            normX: pt.x,
            normY: pt.y,
            pressure: pen.pressure,
            tiltX: pen.tiltX,
            tiltY: pen.tiltY,
            twist: pen.twist,
            buttons: pen.buttons,
            phase: pen.phase,
            isEraser: pen.isEraser
        )
        return true
    }

    // MARK: - Mouse & Scroll Events

    override func mouseMoved(with event: NSEvent) {
        if forwardPenEventIfApplicable(event, phase: UInt32(VX_PEN_HOVER)) { return }
        forwardPointerEvent(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if forwardPenEventIfApplicable(event, phase: UInt32(VX_PEN_MOVE)) { return }
        forwardPointerEvent(event)
    }

    override func rightMouseDragged(with event: NSEvent) { forwardPointerEvent(event) }
    override func otherMouseDragged(with event: NSEvent) { forwardPointerEvent(event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if forwardPenEventIfApplicable(event, phase: UInt32(VX_PEN_DOWN)) { return }
        forwardPointerEvent(event)
    }

    override func mouseUp(with event: NSEvent) {
        if forwardPenEventIfApplicable(event, phase: UInt32(VX_PEN_UP)) { return }
        forwardPointerEvent(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        forwardPointerEvent(event)
    }

    override func rightMouseUp(with event: NSEvent) { forwardPointerEvent(event) }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        forwardPointerEvent(event)
    }

    override func otherMouseUp(with event: NSEvent) { forwardPointerEvent(event) }

    override func scrollWheel(with event: NSEvent) {
        guard let controller, !controller.viewOnlyMode else { return }
        let dx = Float(event.scrollingDeltaX)
        let dy = Float(event.scrollingDeltaY)
        let buttons = VeloxInputTranslator.mouseButtonMask(from: NSEvent.pressedMouseButtons)
        if isRelativeLocked {
            controller.sendPointer(x: 0, y: 0, buttonMask: buttons, wheelX: dx, wheelY: dy, isRelative: true)
        } else {
            let pt = normalizedPoint(from: event)
            controller.sendPointer(x: pt.x, y: pt.y, buttonMask: buttons, wheelX: dx, wheelY: dy, isRelative: false)
        }
    }

    private func forwardPointerEvent(_ event: NSEvent) {
        guard let controller, !controller.viewOnlyMode else { return }
        let buttons = VeloxInputTranslator.mouseButtonMask(from: NSEvent.pressedMouseButtons)
        if isRelativeLocked {
            controller.sendPointer(
                x: Float(event.deltaX),
                y: Float(event.deltaY),
                buttonMask: buttons,
                wheelX: 0,
                wheelY: 0,
                isRelative: true
            )
        } else {
            let pt = normalizedPoint(from: event)
            controller.sendPointer(
                x: pt.x,
                y: pt.y,
                buttonMask: buttons,
                wheelX: 0,
                wheelY: 0,
                isRelative: false
            )
        }
    }

    private func normalizedPoint(from event: NSEvent) -> (x: Float, y: Float) {
        let local = convert(event.locationInWindow, from: nil)
        let contentRect = videoContentRect()
        if contentRect.width > 1 && contentRect.height > 1 {
            let nx = (local.x - contentRect.minX) / contentRect.width
            let ny = 1.0 - ((local.y - contentRect.minY) / contentRect.height)
            return (Float(min(max(nx, 0.0), 1.0)), Float(min(max(ny, 0.0), 1.0)))
        }
        return VeloxInputTranslator.normalizedRemotePoint(
            viewPoint: local,
            viewBounds: bounds,
            remoteWidth: controller?.telemetry.remoteWidth ?? 0,
            remoteHeight: controller?.telemetry.remoteHeight ?? 0
        )
    }

    // MARK: - Cross-OS Keyboard Events (`VX_KEY_DOMAIN_MACOS_CG`)

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(VeloxComboKeyCodes.escape), onEscapePressed?() == true {
            return
        }
        guard let controller, !controller.viewOnlyMode else { return }
        let mods = VeloxInputTranslator.modifiersMask(from: event.modifierFlags)
        controller.sendKeyboard(keyCode: UInt32(event.keyCode), modifiers: mods, pressed: true)
    }

    override func keyUp(with event: NSEvent) {
        guard let controller, !controller.viewOnlyMode else { return }
        let mods = VeloxInputTranslator.modifiersMask(from: event.modifierFlags)
        controller.sendKeyboard(keyCode: UInt32(event.keyCode), modifiers: mods, pressed: false)
    }

    override func flagsChanged(with event: NSEvent) {
        guard let controller, !controller.viewOnlyMode else { return }
        guard let pressed = VeloxInputTranslator.modifierKeyTransition(
            for: event.keyCode,
            flags: event.modifierFlags
        ) else {
            return
        }
        let mods = VeloxInputTranslator.modifiersMask(from: event.modifierFlags)
        controller.sendKeyboard(keyCode: UInt32(event.keyCode), modifiers: mods, pressed: pressed)
    }
}
