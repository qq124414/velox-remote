import SwiftUI

/// Screen 1: Remote Control (`远程控制`) — Clean UU远程 hierarchy styled with RokBot Sand tokens.
/// Zero neon gradients, zero bilingual labels, zero protocol/port/IP clutter.
struct LobbyView: View {
    @Bindable var controller: VeloxEngineController

    @ViewState private var targetInput = ""
    @ViewState private var pinInput = ""
    @ViewState private var showCustomPinPopover = false
    @ViewState private var customPinDraft = ""
    @ViewState private var pendingDeviceForPin: VeloxDiscoveredDevice?
    @ViewState private var sheetPinDraft = ""
    @FocusState private var focusedField: ConnectField?

    private enum ConnectField: Hashable {
        case target
        case pin
    }

    private var s: VeloxStrings { controller.strings }

    private var missingPermissionMessage: String? {
        let diag = controller.diagnostics
        if !diag.screenRecordingGranted && !diag.accessibilityGranted {
            return s.permissionNotice
        }
        if !diag.screenRecordingGranted {
            return s.screenRecordingMissing
        }
        if !diag.accessibilityGranted {
            return s.accessibilityMissing
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VeloxSpacing.xl) {
                // Single-line clean page header (no preachy subtitle)
                Text(s.navRemote)
                    .font(VeloxTypography.titlePage.weight(.bold))
                    .foregroundStyle(VeloxColors.textPrimary)

                allowControlCard
                connectPartnerCard
                nearbyQuickSection
            }
            .padding(.horizontal, VeloxSpacing.xxxl)
            .padding(.vertical, VeloxSpacing.xxl)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(VeloxColors.bgPrimary)
        .sheet(item: $pendingDeviceForPin) { device in
            devicePinPromptSheet(device)
        }
    }

    // MARK: - Section 1: Allow Remote Control (`允许控制本机`)

    private var allowControlCard: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.xl) {
            VStack(alignment: .leading, spacing: VeloxSpacing.lg) {
                // Card header: OS glyph + section title & device name + Host Switch
                HStack(spacing: VeloxSpacing.md) {
                    ZStack {
                        RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                            .fill(VeloxColors.inputBg)
                            .frame(width: 34, height: 34)
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(VeloxColors.textPrimary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.allowRemoteControl)
                            .font(VeloxTypography.titleSection)
                            .foregroundStyle(VeloxColors.textPrimary)
                        Text(controller.localDeviceName)
                            .font(VeloxTypography.caption)
                            .foregroundStyle(VeloxColors.textSecondary)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { controller.isHostRunning },
                        set: { enabled in
                            if enabled {
                                controller.startHost()
                            } else {
                                controller.stopHost()
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(VeloxColors.success)
                }

                Rectangle()
                    .fill(VeloxColors.divider)
                    .frame(height: 0.8)

                // Clean 2-column identity layout (28pt Device ID + 22pt Passcode + CircleIconButtons)
                HStack(alignment: .top, spacing: VeloxSpacing.xxl) {
                    // Left column: 9-digit Device ID
                    VStack(alignment: .leading, spacing: VeloxSpacing.sm) {
                        Text(s.thisDeviceCode)
                            .font(VeloxTypography.bodySecondary)
                            .foregroundStyle(VeloxColors.textSecondary)

                        HStack(spacing: VeloxSpacing.md) {
                            Text(VeloxFormatting.groupedDeviceID(controller.localDeviceId))
                                .font(VeloxTypography.displayDeviceId)
                                .tracking(1.1)
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.textPrimary)
                                .textSelection(.enabled)

                            VeloxCircleIconButton(
                                systemName: controller.copyIdConfirmed ? "checkmark" : "doc.on.doc",
                                size: 36,
                                iconSize: 14,
                                tint: controller.copyIdConfirmed ? VeloxColors.success : VeloxColors.textPrimary,
                                helpText: controller.copyIdConfirmed ? s.copied : s.copy
                            ) {
                                controller.copyLocalDeviceId()
                            }
                        }
                    }

                    Spacer(minLength: VeloxSpacing.md)

                    Rectangle()
                        .fill(VeloxColors.divider)
                        .frame(width: 0.8, height: 64)

                    // Right column: 6-digit Verification Code
                    VStack(alignment: .leading, spacing: VeloxSpacing.sm) {
                        Text(s.verifyPasscode)
                            .font(VeloxTypography.bodySecondary)
                            .foregroundStyle(VeloxColors.textSecondary)

                        HStack(spacing: VeloxSpacing.sm) {
                            Text(VeloxFormatting.groupedPin(controller.localVerifyPin, masked: !controller.isPinRevealed))
                                .font(VeloxTypography.displayPin)
                                .tracking(1.4)
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.textPrimary)
                                .frame(minWidth: 102, alignment: .leading)

                            VeloxCircleIconButton(
                                systemName: controller.isPinRevealed ? "eye.slash" : "eye",
                                size: 36,
                                iconSize: 14,
                                helpText: controller.isPinRevealed ? s.hidePasscode : s.revealPasscode
                            ) {
                                withAnimation(VeloxMotion.snappy) {
                                    controller.isPinRevealed.toggle()
                                }
                            }

                            VeloxCircleIconButton(
                                systemName: "arrow.clockwise",
                                size: 36,
                                iconSize: 14,
                                rotationDegrees: controller.pinSpinAngle,
                                helpText: s.refreshPasscode
                            ) {
                                controller.refreshVerifyPin()
                            }

                            VeloxCircleIconButton(
                                systemName: "pencil",
                                size: 36,
                                iconSize: 14,
                                helpText: s.editPasscode
                            ) {
                                customPinDraft = controller.localVerifyPin
                                showCustomPinPopover = true
                            }
                            .popover(isPresented: $showCustomPinPopover, arrowEdge: .bottom) {
                                customPinPopoverContent
                            }
                        }
                    }
                }

                // Single understated inline notice banner ONLY when OS permission is missing
                if let notice = missingPermissionMessage {
                    VeloxInlineNoticeBanner(
                        message: notice,
                        actionLabel: s.grantNow
                    ) {
                        if !controller.diagnostics.screenRecordingGranted {
                            controller.openScreenRecordingSettings()
                        } else {
                            controller.requestAccessibilityPrompt()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Section 2: Connect to a Device (`远程控制设备`)

    private var connectPartnerCard: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.xl) {
            VStack(alignment: .leading, spacing: VeloxSpacing.lg) {
                HStack(alignment: .center) {
                    Text(s.connectDeviceSection)
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)

                    Spacer()

                    // Quiet secondary action for local screen pipeline preview
                    HStack(spacing: 6) {
                        Button {
                            controller.startLoopback(preset: .uhd4k120)
                        } label: {
                            Text(s.localPreview)
                        }
                        .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))

                        Menu {
                            ForEach(VeloxDisplayPreset.allCases) { preset in
                                Button(preset.fullLabel(using: s)) {
                                    controller.startLoopback(preset: preset)
                                }
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(VeloxColors.accentSoft)
                                    .frame(width: 28, height: 28)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(VeloxColors.textSecondary)
                            }
                            .overlay(
                                Circle()
                                    .strokeBorder(VeloxColors.cardBorder, lineWidth: 0.8)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(s.previewPreset)
                    }
                }

                // Borderless soft-filled inputs + Monochrome high-contrast primary capsule
                HStack(spacing: VeloxSpacing.md) {
                    TextField(s.partnerCodePlaceholder, text: $targetInput)
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.bodyPrimary)
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.textPrimary)
                        .padding(.horizontal, VeloxSpacing.lg)
                        .frame(height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(VeloxColors.inputBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    focusedField == .target ? VeloxColors.blueAccent : Color.clear,
                                    lineWidth: 1.5
                                )
                        )
                        .focused($focusedField, equals: .target)
                        .onChange(of: targetInput) { _, newValue in
                            let formatted = VeloxFormatting.formatTargetInput(newValue)
                            if formatted != newValue {
                                targetInput = formatted
                            }
                        }
                        .onSubmit {
                            initiateQuickConnect()
                        }

                    TextField(s.partnerPinPlaceholder, text: $pinInput)
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.bodyPrimary)
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.textPrimary)
                        .padding(.horizontal, VeloxSpacing.lg)
                        .frame(width: 132, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(VeloxColors.inputBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    focusedField == .pin ? VeloxColors.blueAccent : Color.clear,
                                    lineWidth: 1.5
                                )
                        )
                        .focused($focusedField, equals: .pin)
                        .onChange(of: pinInput) { _, newValue in
                            let digits = String(newValue.filter(\.isNumber).prefix(6))
                            if digits != newValue {
                                pinInput = digits
                            }
                        }
                        .onSubmit {
                            initiateQuickConnect()
                        }

                    let isConnecting = controller.telemetry.connectionState == .connecting
                    Button {
                        if isConnecting {
                            controller.disconnect()
                        } else {
                            initiateQuickConnect()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isConnecting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(VeloxColors.accentText)
                                Text(s.connecting)
                            } else {
                                Text(s.startConnect)
                            }
                        }
                        .frame(minWidth: 86)
                    }
                    .buttonStyle(VeloxPrimaryCapsuleButtonStyle(height: 44, horizontalPadding: 22))
                    .disabled(!isConnecting && targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(!isConnecting && targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
                }
            }
        }
    }

    // MARK: - Section 3: Nearby Quick List (Up to 3 Peers or Clean Empty State)

    private var nearbyQuickSection: some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.md) {
            HStack {
                Text(s.nearbyDevices)
                    .font(VeloxTypography.titleSection)
                    .foregroundStyle(VeloxColors.textPrimary)

                Spacer()

                if controller.visibleDiscoveredDevices.count > 3 {
                    Button(s.viewAllDevices) {
                        withAnimation(VeloxMotion.snappy) {
                            controller.selectedTab = .devices
                        }
                    }
                    .buttonStyle(.plain)
                    .font(VeloxTypography.bodySecondary.weight(.medium))
                    .foregroundStyle(VeloxColors.blueAccent)
                }
            }

            if controller.visibleDiscoveredDevices.isEmpty {
                VeloxEmptyStateCard(
                    iconName: "macbook.and.iphone",
                    title: s.noDevicesTitle,
                    subtitle: s.noDevicesSubtitle
                )
            } else {
                VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.sm) {
                    VStack(spacing: 0) {
                        let previewList = Array(controller.visibleDiscoveredDevices.prefix(3))
                        ForEach(Array(previewList.enumerated()), id: \.element.id) { index, device in
                            nearbyDeviceRow(device)
                            if index < previewList.count - 1 {
                                Rectangle()
                                    .fill(VeloxColors.divider)
                                    .frame(height: 0.8)
                                    .padding(.leading, 56)
                            }
                        }
                    }
                }
            }
        }
    }

    private func nearbyDeviceRow(_ device: VeloxDiscoveredDevice) -> some View {
        HStack(spacing: VeloxSpacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .fill(VeloxColors.inputBg)
                    .frame(width: 36, height: 36)
                Image(systemName: device.osSymbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(device.online ? VeloxColors.textPrimary : VeloxColors.textTertiary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.name)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                        .lineLimit(1)
                    Circle()
                        .fill(device.online ? VeloxColors.success : VeloxColors.textTertiary)
                        .frame(width: 7, height: 7)
                }
                Text(device.formattedDisplayId)
                    .font(VeloxTypography.caption.monospaced())
                    .veloxTabular()
                    .foregroundStyle(VeloxColors.textSecondary)
            }

            Spacer()

            // Max 1 soft StatusBadge per row
            if device.trusted {
                VeloxStatusBadge(text: s.trustedTag, tone: .success, compact: true)
            } else {
                VeloxStatusBadge(
                    text: device.routeHint.label(using: s),
                    tone: device.routeHint.badgeTone,
                    compact: true
                )
            }

            Button(s.connectAction) {
                if device.trusted {
                    controller.connectToDevice(device, pin: "")
                } else {
                    sheetPinDraft = ""
                    pendingDeviceForPin = device
                }
            }
            .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
            .disabled(!device.online)
            .opacity(device.online ? 1.0 : 0.45)
        }
        .padding(.horizontal, VeloxSpacing.md)
        .padding(.vertical, 10)
    }

    // MARK: - Popover & PIN Sheet

    private var customPinPopoverContent: some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.md) {
            Text(s.customPasscodeTitle)
                .font(VeloxTypography.titleSection)
                .foregroundStyle(VeloxColors.textPrimary)

            TextField(s.sixDigitPlaceholder, text: $customPinDraft)
                .textFieldStyle(.plain)
                .font(VeloxTypography.displayPin)
                .veloxTabular()
                .padding(.horizontal, VeloxSpacing.md)
                .frame(width: 190, height: 40)
                .background(
                    RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                        .fill(VeloxColors.inputBg)
                )
                .onChange(of: customPinDraft) { _, newValue in
                    let digits = String(newValue.filter(\.isNumber).prefix(6))
                    if digits != newValue {
                        customPinDraft = digits
                    }
                }

            HStack {
                Spacer()
                Button(s.cancel) {
                    showCustomPinPopover = false
                }
                .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))

                Button(s.confirm) {
                    if controller.setCustomVerifyPin(customPinDraft) {
                        showCustomPinPopover = false
                    }
                }
                .buttonStyle(VeloxPrimaryCapsuleButtonStyle(height: 28, horizontalPadding: 14))
                .disabled(customPinDraft.count != 6)
                .opacity(customPinDraft.count == 6 ? 1.0 : 0.45)
            }
        }
        .padding(VeloxSpacing.lg)
        .background(VeloxColors.bgElevated)
    }

    private func devicePinPromptSheet(_ device: VeloxDiscoveredDevice) -> some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.lg) {
            HStack(spacing: VeloxSpacing.md) {
                ZStack {
                    RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                        .fill(VeloxColors.inputBg)
                        .frame(width: 40, height: 40)
                    Image(systemName: device.osSymbolName)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(VeloxColors.textPrimary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(s.connectToDeviceTitle) \(device.name)")
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Text(device.formattedDisplayId)
                        .font(VeloxTypography.bodySecondary.monospaced())
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: VeloxSpacing.sm) {
                Text(s.enterPartnerPinPrompt)
                    .font(VeloxTypography.bodySecondary)
                    .foregroundStyle(VeloxColors.textSecondary)

                TextField(s.sixDigitPlaceholder, text: $sheetPinDraft)
                    .textFieldStyle(.plain)
                    .font(VeloxTypography.displayPin)
                    .veloxTabular()
                    .padding(.horizontal, VeloxSpacing.md)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                            .fill(VeloxColors.inputBg)
                    )
                    .onChange(of: sheetPinDraft) { _, newValue in
                        let digits = String(newValue.filter(\.isNumber).prefix(6))
                        if digits != newValue {
                            sheetPinDraft = digits
                        }
                    }
                    .onSubmit {
                        if sheetPinDraft.count == 6 {
                            let pin = sheetPinDraft
                            pendingDeviceForPin = nil
                            controller.connectToDevice(device, pin: pin)
                        }
                    }
            }

            HStack {
                Spacer()
                Button(s.cancel) {
                    pendingDeviceForPin = nil
                }
                .buttonStyle(VeloxSecondaryCapsuleButtonStyle())

                Button(s.startConnect) {
                    let pin = sheetPinDraft
                    pendingDeviceForPin = nil
                    controller.connectToDevice(device, pin: pin)
                }
                .buttonStyle(VeloxPrimaryCapsuleButtonStyle(height: 34, horizontalPadding: 18))
                .disabled(sheetPinDraft.count != 6)
                .opacity(sheetPinDraft.count == 6 ? 1.0 : 0.45)
            }
        }
        .padding(VeloxSpacing.xxl)
        .frame(width: 360)
        .background(VeloxColors.cardBg)
    }

    private func initiateQuickConnect() {
        let normalizedTarget = VeloxFormatting.normalizeTargetForConnect(targetInput)
        guard !normalizedTarget.isEmpty else { return }
        let matched = controller.discoveredDevices.first { $0.deviceId == normalizedTarget }
        controller.connect(
            target: normalizedTarget,
            pin: pinInput,
            peerName: matched?.name ?? normalizedTarget
        )
    }
}
