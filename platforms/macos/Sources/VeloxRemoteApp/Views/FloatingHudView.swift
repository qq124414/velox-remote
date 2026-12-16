import AppKit
import CVeloxCore
import SwiftUI

/// Liquid-Glass Edge-Docked Magnetic Floating Pill expanding via `.spring()` + `matchedGeometryEffect`
/// into the Flat 1st-Level Quick Control Drawer grouped per `DESIGN_SYSTEM.md §7.3.B`:
/// Header/Telemetry · 画面 (Display) · 操控 (Input) · 工具 (Tools).
struct FloatingHudView: View {
    @Bindable var controller: VeloxEngineController
    @Binding var isExpanded: Bool

    @Environment(\.openWindow) private var openWindow
    @Namespace private var hudNamespace
    @ViewState private var dockAnchor: DockAnchor = .topCenter
    @ViewState private var dragTranslation: CGSize = .zero
    @ViewState private var isDragging = false
    @ViewState private var isHovering = false
    @ViewState private var isIdleDimmed = false
    @ViewState private var idleTask: Task<Void, Never>?
    @ViewState private var pendingPowerConfirm: VeloxPowerAction?

    private enum DockAnchor: Equatable {
        case topCenter
        case topLeft
        case topRight
        case leftCenter
        case rightCenter
    }

    private var s: VeloxStrings { controller.strings }

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size

            ZStack(alignment: .topLeading) {
                if isExpanded {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            collapseDrawer()
                        }
                }

                // Calm non-modal reconnecting banner when auto-reconnect is active
                if controller.telemetry.reconnecting && !isExpanded {
                    HStack(spacing: VeloxSpacing.sm) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(VeloxColors.warning)
                        Text(s.hudReconnecting)
                            .font(VeloxTypography.caption)
                            .foregroundStyle(VeloxColors.warning)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(VeloxColors.warningSoft))
                    .overlay(Capsule().strokeBorder(VeloxColors.warning.opacity(0.35), lineWidth: 0.8))
                    .position(x: containerSize.width * 0.5, y: 74)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if controller.pinMiniTelemetryActive && !isExpanded {
                    PinnedMiniTelemetryBadge(telemetry: controller.telemetry)
                        .padding(.top, VeloxSpacing.md)
                        .padding(.leading, VeloxSpacing.md)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }

                Group {
                    if isExpanded {
                        expandedDrawer
                            .position(drawerCenter(in: containerSize))
                    } else {
                        collapsedPill
                            .position(pillCenter(in: containerSize))
                            .gesture(pillDragGesture(in: containerSize))
                    }
                }
                .onHover { hovering in
                    isHovering = hovering
                    if hovering {
                        wakeHudFromIdle()
                    } else if !isExpanded {
                        scheduleIdleFade()
                    }
                }
            }
        }
        .sheet(item: $pendingPowerConfirm) { action in
            powerConfirmSheet(action)
        }
        .onAppear {
            scheduleIdleFade()
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                wakeHudFromIdle()
            } else {
                scheduleIdleFade()
            }
        }
        .onDisappear {
            idleTask?.cancel()
        }
    }

    // MARK: - Collapsed Liquid-Glass Magnetic Pill

    private var collapsedPill: some View {
        let fps = Int(controller.telemetry.currentFps.rounded())
        let rtt = controller.telemetry.networkRttMs

        return Button {
            withAnimation(VeloxMotion.drawer) {
                isExpanded = true
            }
        } label: {
            HStack(spacing: VeloxSpacing.sm) {
                if controller.isRecordingStream {
                    Circle()
                        .fill(VeloxColors.danger)
                        .frame(width: 7, height: 7)
                } else if controller.telemetry.privacyBlankOn {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(VeloxColors.danger)
                } else if controller.telemetry.reconnecting {
                    Circle()
                        .fill(VeloxColors.warning)
                        .frame(width: 7, height: 7)
                } else {
                    Circle()
                        .fill(VeloxColors.success)
                        .frame(width: 7, height: 7)
                }

                Text("\(fps) FPS")
                    .font(VeloxTypography.monoTelemetry.weight(.semibold))
                    .veloxTabular()
                    .foregroundStyle(VeloxColors.textPrimary)
                    .contentTransition(.numericText(value: Double(fps)))
                    .animation(VeloxMotion.telemetryTick, value: fps)

                Text("·")
                    .font(VeloxTypography.monoTelemetry)
                    .foregroundStyle(VeloxColors.textTertiary)

                Text(String(format: "%.0fms", rtt))
                    .font(VeloxTypography.monoTelemetry)
                    .veloxTabular()
                    .foregroundStyle(controller.telemetry.rttHealthColor)
                    .contentTransition(.numericText(value: Double(rtt)))
                    .animation(VeloxMotion.telemetryTick, value: Int(rtt.rounded()))

                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(VeloxColors.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 112, minHeight: 36, maxHeight: 36)
            .veloxLiquidGlass(
                in: Capsule(),
                borderColor: (controller.telemetry.privacyBlankOn || controller.isRecordingStream)
                    ? VeloxColors.danger.opacity(0.5)
                    : VeloxColors.glassBorder
            )
            .matchedGeometryEffect(id: "velox_hud_morph", in: hudNamespace)
        }
        .buttonStyle(.plain)
        .opacity(isIdleDimmed && !isHovering && !isDragging ? controller.hudIdleOpacity : 1.0)
        .scaleEffect(isDragging ? 1.03 : 1.0)
        .animation(VeloxMotion.snappy, value: isIdleDimmed)
        .animation(VeloxMotion.snappy, value: isHovering)
    }

    // MARK: - Expanded Flat 1st-Level Liquid Glass Drawer (§7.3.B)

    private var expandedDrawer: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                // 1. Header & Telemetry Strip
                HStack(spacing: VeloxSpacing.sm) {
                    Text(controller.activePeerName)
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)
                        .lineLimit(1)

                    VeloxStatusBadge(
                        text: controller.isLoopbackActive
                            ? s.localPreview
                            : controller.telemetry.connectionState.routeLabel(using: s),
                        tone: controller.isLoopbackActive ? .neutral : controller.telemetry.connectionState.badgeTone,
                        compact: true
                    )

                    Spacer()

                    VeloxCircleIconButton(
                        systemName: "arrow.up.left.and.arrow.down.right",
                        size: 30,
                        iconSize: 12,
                        glass: true,
                        helpText: s.hudFullscreen
                    ) {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }

                    VeloxCircleIconButton(
                        systemName: "xmark",
                        size: 30,
                        iconSize: 12,
                        glass: true,
                        helpText: s.hudClose
                    ) {
                        collapseDrawer()
                    }
                }

                if controller.telemetry.reconnecting {
                    HStack(spacing: VeloxSpacing.sm) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(VeloxColors.warning)
                        Text(s.hudReconnecting)
                            .font(VeloxTypography.caption)
                            .foregroundStyle(VeloxColors.warning)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                            .fill(VeloxColors.warningSoft)
                    )
                }

                TelemetryStripView(
                    telemetry: controller.telemetry,
                    strings: s,
                    isPinnedMiniOverlay: $controller.pinMiniTelemetryActive
                )

                hudHairline

                // 2. 画面 (Display)
                drawerSectionLabel(s.hudSectionDisplay)

                VeloxSegmentControl(
                    items: VeloxDisplayPreset.allCases,
                    selection: Binding(
                        get: { controller.selectedPreset },
                        set: { controller.applyDisplayPreset($0) }
                    ),
                    label: { $0.shortLabel(using: s) },
                    glass: true,
                    compact: true
                )

                // Multi-Monitor Bar (from vx_client_poll_monitors_json) + 多屏同显 + 副屏窗口
                multiMonitorRow

                // 2x2 Display Toggle Grid
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    hudToggleChip(
                        title: s.hudYuv444,
                        icon: "paintpalette",
                        active: controller.telemetry.yuv444On,
                        danger: false
                    ) {
                        controller.toggleYuv444()
                    }

                    hudToggleChip(
                        title: s.hudHdr,
                        icon: "sun.max",
                        active: controller.telemetry.hdrOn,
                        danger: false
                    ) {
                        controller.toggleHdr()
                    }

                    hudToggleChip(
                        title: s.hudVirtualDisplay,
                        icon: "rectangle.badge.plus",
                        active: controller.telemetry.virtualDisplayOn,
                        danger: false
                    ) {
                        controller.toggleVirtualDisplay()
                    }

                    hudToggleChip(
                        title: s.hudPrivacyBlank,
                        icon: "eye.slash",
                        active: controller.telemetry.privacyBlankOn,
                        danger: true
                    ) {
                        controller.togglePrivacyBlank()
                    }
                }

                hudHairline

                // 3. 操控 (Input)
                drawerSectionLabel(s.hudSectionInput)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    hudToggleChip(
                        title: s.hudSwapCmdCtrl,
                        icon: "command",
                        active: controller.smartSwapCmdCtrl,
                        danger: false
                    ) {
                        controller.toggleSmartSwapCmdCtrl()
                    }

                    hudToggleChip(
                        title: s.hudAutoMouseLock,
                        icon: "scope",
                        active: controller.autoPointerLockEnabled,
                        danger: false
                    ) {
                        withAnimation(VeloxMotion.snappy) {
                            controller.autoPointerLockEnabled.toggle()
                        }
                    }
                }

                hudToggleChip(
                    title: controller.relativePointerLocked ? s.hudPointerLocked : s.hudPointerUnlocked,
                    icon: controller.relativePointerLocked ? "lock.fill" : "cursorarrow",
                    active: controller.relativePointerLocked,
                    danger: false
                ) {
                    withAnimation(VeloxMotion.snappy) {
                        controller.relativePointerLocked.toggle()
                    }
                }

                hudHairline

                // 4. 工具 (Tools)
                drawerSectionLabel(s.hudSectionTools)

                // Tidy row: Screenshot · Record (live red dot) · Voice Mode · Remote Power ▾
                HStack(spacing: 6) {
                    hudActionChip(title: s.hudScreenshot, icon: "camera") {
                        controller.captureStreamScreenshot()
                    }

                    hudToggleChip(
                        title: controller.isRecordingStream ? s.hudRecordStop : s.hudRecordStart,
                        icon: controller.isRecordingStream ? "stop.circle.fill" : "record.circle",
                        active: controller.isRecordingStream,
                        danger: true
                    ) {
                        controller.toggleStreamRecording()
                    }

                    Menu {
                        ForEach(VeloxPowerAction.allCases) { action in
                            if action == .reboot {
                                Divider()
                            }
                            Button(role: action.requiresConfirmation ? .destructive : nil) {
                                if action.requiresConfirmation {
                                    pendingPowerConfirm = action
                                } else {
                                    controller.sendRemotePowerAction(action)
                                }
                            } label: {
                                Label(action.label(using: s), systemImage: action.iconName)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "power")
                                .font(.system(size: 11.5, weight: .medium))
                            Text(s.hudPowerMenu)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(VeloxColors.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                                .fill(VeloxColors.glassChip)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                                .strokeBorder(VeloxColors.glassBorder, lineWidth: 0.6)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }

                // Voice Intercom 3-way SegmentControl (`仅收听` / `语音对讲` / `静音`)
                VeloxSegmentControl(
                    items: VeloxVoiceMode.allCases,
                    selection: Binding(
                        get: { controller.voiceMode },
                        set: { controller.setVoiceMode($0) }
                    ),
                    label: { $0.label(using: s) },
                    glass: true,
                    compact: true
                )

                // Clipboard · Send File · Refresh Frame
                HStack(spacing: VeloxSpacing.sm) {
                    hudActionChip(title: s.hudSyncClipboard, icon: "doc.on.clipboard") {
                        controller.syncLocalClipboardToRemote()
                    }
                    hudActionChip(title: s.hudSendFile, icon: "folder") {
                        controller.pickAndSendFiles()
                    }
                    hudActionChip(title: s.hudRefreshFrame, icon: "arrow.clockwise") {
                        controller.requestKeyframe()
                    }
                }

                // 1-Tap Combo Hotkeys
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 74), spacing: 6)],
                    spacing: 6
                ) {
                    ForEach(VeloxComboHotkey.allCases) { combo in
                        Button {
                            controller.sendComboHotkey(combo)
                        } label: {
                            Text(combo.label)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(VeloxColors.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: VeloxRadius.xs, style: .continuous)
                                        .fill(VeloxColors.glassChip)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: VeloxRadius.xs, style: .continuous)
                                        .strokeBorder(VeloxColors.glassBorder, lineWidth: 0.6)
                                )
                        }
                        .buttonStyle(VeloxTactileScaleButtonStyle())
                    }
                }

                // Disconnect CTA
                Button {
                    collapseDrawer()
                    controller.disconnect()
                } label: {
                    Text(s.hudDisconnect)
                }
                .buttonStyle(VeloxDangerCapsuleButtonStyle())
                .padding(.top, 2)
            }
            .padding(VeloxSpacing.lg)
        }
        .frame(width: 356)
        .frame(maxHeight: 620)
        .veloxLiquidGlass(in: RoundedRectangle(cornerRadius: VeloxRadius.xl, style: .continuous))
        .matchedGeometryEffect(id: "velox_hud_morph", in: hudNamespace)
    }

    // MARK: - Multi-Monitor Bar (Real Monitor JSON + 多屏同显 + 副屏窗口)

    private var multiMonitorRow: some View {
        let monitors = effectiveMonitors()
        let activeIdx = controller.telemetry.activeMonitor
        let allCombined = UInt32(VX_MONITOR_ALL_COMBINED)

        return HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(monitors) { mon in
                        let isSelected = activeIdx == mon.index
                        Button {
                            controller.selectMonitor(mon.index)
                        } label: {
                            Text(mon.displayLabel(using: s))
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? VeloxColors.blueAccent : VeloxColors.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? VeloxColors.blueTint : VeloxColors.glassChip)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? VeloxColors.blueAccent.opacity(0.5) : VeloxColors.glassBorder,
                                            lineWidth: 0.7
                                        )
                                )
                        }
                        .buttonStyle(VeloxTactileScaleButtonStyle())
                    }

                    if monitors.count > 1 || controller.telemetry.virtualDisplayOn {
                        let isAllSelected = activeIdx == allCombined
                        Button {
                            controller.selectMonitor(allCombined)
                        } label: {
                            Text(s.hudAllMonitors)
                                .font(.system(size: 11.5, weight: isAllSelected ? .semibold : .medium))
                                .foregroundStyle(isAllSelected ? VeloxColors.blueAccent : VeloxColors.textPrimary)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(
                                    Capsule()
                                        .fill(isAllSelected ? VeloxColors.blueTint : VeloxColors.glassChip)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isAllSelected ? VeloxColors.blueAccent.opacity(0.5) : VeloxColors.glassBorder,
                                            lineWidth: 0.7
                                        )
                                )
                        }
                        .buttonStyle(VeloxTactileScaleButtonStyle())
                    }
                }
            }

            if monitors.count > 1 || controller.telemetry.virtualDisplayOn {
                VeloxCircleIconButton(
                    systemName: "macwindow.badge.plus",
                    size: 28,
                    iconSize: 12,
                    glass: true,
                    helpText: s.hudSecondWindow
                ) {
                    let targetIndex: UInt32 = (activeIdx == 0 && monitors.count > 1) ? monitors[1].index : 0
                    openWindow(id: "secondary-stream", value: targetIndex)
                }
            }
        }
    }

    private func effectiveMonitors() -> [VeloxRemoteMonitor] {
        if !controller.remoteMonitors.isEmpty {
            return controller.remoteMonitors
        }
        let count = max(1, Int(controller.telemetry.monitorCount))
        let remoteWidth = controller.telemetry.remoteWidth
        let remoteHeight = controller.telemetry.remoteHeight
        let remoteHz = controller.telemetry.remoteHz
        let primaryLabel = s.hudPrimaryMonitor
        let monitorPrefix = s.hudMonitorN
        return (0..<count).map { (idx: Int) -> VeloxRemoteMonitor in
            let monId = "display-\(idx)"
            let displayName: String = (idx == 0) ? primaryLabel : "\(monitorPrefix) \(idx + 1)"
            return VeloxRemoteMonitor(
                index: UInt32(idx),
                monitorId: monId,
                name: displayName,
                width: remoteWidth,
                height: remoteHeight,
                hz: remoteHz,
                isPrimary: idx == 0,
                isVirtual: false
            )
        }
    }

    private func powerConfirmSheet(_ action: VeloxPowerAction) -> some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.lg) {
            Text(s.hudPowerConfirmTitle)
                .font(VeloxTypography.titleSection)
                .foregroundStyle(VeloxColors.textPrimary)

            Text(action == .reboot ? s.hudPowerRebootMessage : s.hudPowerShutdownMessage)
                .font(VeloxTypography.bodySecondary)
                .foregroundStyle(VeloxColors.textSecondary)

            HStack {
                Spacer()
                Button(s.cancel) {
                    pendingPowerConfirm = nil
                }
                .buttonStyle(VeloxSecondaryCapsuleButtonStyle())

                Button(action.label(using: s)) {
                    let target = action
                    pendingPowerConfirm = nil
                    controller.sendRemotePowerAction(target)
                }
                .buttonStyle(VeloxDangerCapsuleButtonStyle())
                .frame(width: 110)
            }
        }
        .padding(VeloxSpacing.xxl)
        .frame(width: 360)
        .background(VeloxColors.cardBg)
    }

    private var hudHairline: some View {
        Rectangle()
            .fill(VeloxColors.glassBorder)
            .frame(height: 0.6)
    }

    private func drawerSectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(VeloxColors.textSecondary)
    }

    private func hudToggleChip(
        title: String,
        icon: String,
        active: Bool,
        danger: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let fg: Color = active ? (danger ? VeloxColors.danger : VeloxColors.blueAccent) : VeloxColors.textPrimary
        let bg: Color = active ? (danger ? VeloxColors.dangerSoft : VeloxColors.blueTint) : VeloxColors.glassChip
        let border: Color = active ? fg.opacity(0.45) : VeloxColors.glassBorder

        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .fill(bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .strokeBorder(border, lineWidth: 0.8)
            )
        }
        .buttonStyle(VeloxTactileScaleButtonStyle())
    }

    private func hudActionChip(
        title: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(VeloxColors.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .fill(VeloxColors.glassChip)
            )
            .overlay(
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .strokeBorder(VeloxColors.glassBorder, lineWidth: 0.6)
            )
        }
        .buttonStyle(VeloxTactileScaleButtonStyle())
    }

    // MARK: - Magnetic Edge Docking Geometry & Drag Gesture

    private func anchorPoint(for anchor: DockAnchor, in size: CGSize) -> CGPoint {
        let topY: CGFloat = 30
        let sideMargin: CGFloat = 76
        switch anchor {
        case .topCenter: return CGPoint(x: size.width * 0.5, y: topY)
        case .topLeft: return CGPoint(x: max(sideMargin, 90), y: topY)
        case .topRight: return CGPoint(x: max(sideMargin, size.width - 90), y: topY)
        case .leftCenter: return CGPoint(x: sideMargin, y: size.height * 0.42)
        case .rightCenter: return CGPoint(x: max(sideMargin, size.width - sideMargin), y: size.height * 0.42)
        }
    }

    private func pillCenter(in size: CGSize) -> CGPoint {
        let base = anchorPoint(for: dockAnchor, in: size)
        let rawX = base.x + dragTranslation.width
        let rawY = base.y + dragTranslation.height
        return CGPoint(
            x: min(max(rawX, 64), max(64, size.width - 64)),
            y: min(max(rawY, 26), max(26, size.height - 26))
        )
    }

    private func drawerCenter(in size: CGSize) -> CGPoint {
        let drawerWidth: CGFloat = 356
        let drawerHeight: CGFloat = min(600, max(320, size.height - 40))
        let base = anchorPoint(for: dockAnchor, in: size)
        let clampedX = min(max(base.x, drawerWidth * 0.5 + 16), max(drawerWidth * 0.5 + 16, size.width - drawerWidth * 0.5 - 16))
        let preferredY = max(drawerHeight * 0.5 + 18, min(base.y + drawerHeight * 0.45, size.height - drawerHeight * 0.5 - 18))
        return CGPoint(x: clampedX, y: preferredY)
    }

    private func pillDragGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                wakeHudFromIdle()
                isDragging = true
                withAnimation(VeloxMotion.interactiveDrag) {
                    dragTranslation = value.translation
                }
            }
            .onEnded { value in
                isDragging = false
                let base = anchorPoint(for: dockAnchor, in: size)
                let predicted = CGPoint(
                    x: base.x + value.predictedEndTranslation.width,
                    y: base.y + value.predictedEndTranslation.height
                )
                let candidates: [DockAnchor] = [.topCenter, .topLeft, .topRight, .leftCenter, .rightCenter]
                let nearest = candidates.min { lhs, rhs in
                    let pL = anchorPoint(for: lhs, in: size)
                    let pR = anchorPoint(for: rhs, in: size)
                    return hypot(predicted.x - pL.x, predicted.y - pL.y) < hypot(predicted.x - pR.x, predicted.y - pR.y)
                } ?? .topCenter

                withAnimation(VeloxMotion.dockSnap) {
                    dockAnchor = nearest
                    dragTranslation = .zero
                }
                scheduleIdleFade()
            }
    }

    private func collapseDrawer() {
        withAnimation(VeloxMotion.drawer) {
            isExpanded = false
        }
    }

    private func wakeHudFromIdle() {
        idleTask?.cancel()
        isIdleDimmed = false
    }

    private func scheduleIdleFade() {
        idleTask?.cancel()
        guard !isExpanded else { return }
        idleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, !isExpanded, !isHovering, !isDragging else { return }
            isIdleDimmed = true
        }
    }
}
