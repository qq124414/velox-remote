import SwiftUI

/// Screen 5: Settings (`设置`) — Clean grouped SandCard preferences with dedicated technical diagnostics home.
struct SettingsView: View {
    @Bindable var controller: VeloxEngineController
    @ViewState private var customPinInput = ""
    @ViewState private var relayDraft = ""

    private var s: VeloxStrings { controller.strings }

    private var trustedDevices: [VeloxDiscoveredDevice] {
        controller.discoveredDevices.filter(\.trusted)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VeloxSpacing.xl) {
                Text(s.navSettings)
                    .font(VeloxTypography.titlePage.weight(.bold))
                    .foregroundStyle(VeloxColors.textPrimary)

                appearanceAndLanguageSection
                identityAndSecuritySection
                videoAndQualitySection
                touchAndInputSection
                networkAndDiagnosticsSection
                aboutBrandFooter
            }
            .padding(.horizontal, VeloxSpacing.xxxl)
            .padding(.vertical, VeloxSpacing.xxl)
            .frame(maxWidth: 740, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(VeloxColors.bgPrimary)
        .onAppear {
            relayDraft = controller.relayServerUrl
            controller.refreshDiagnostics()
        }
    }

    // MARK: - 1. Appearance & Language

    private var appearanceAndLanguageSection: some View {
        settingsCard(title: s.settingsAppearance) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                HStack {
                    Text(s.themeLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    VeloxSegmentControl(
                        items: VeloxThemeMode.allCases,
                        selection: $controller.themeMode,
                        label: { mode in
                            switch mode {
                            case .system: return s.themeSystem
                            case .light: return s.themeLight
                            case .dark: return s.themeDark
                            }
                        }
                    )
                    .frame(width: 248)
                }

                sectionDivider

                HStack {
                    Text(s.languageLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    VeloxSegmentControl(
                        items: VeloxLanguageMode.allCases,
                        selection: $controller.languageMode,
                        label: { lang in
                            switch lang {
                            case .system: return s.languageSystem
                            case .zh: return s.languageZh
                            case .en: return s.languageEn
                            }
                        }
                    )
                    .frame(width: 248)
                }

                sectionDivider

                Toggle(s.pinTelemetryDefault, isOn: $controller.pinMiniTelemetryByDefault)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)

                sectionDivider

                sliderRow(
                    title: s.hudIdleOpacity,
                    valueText: "\(Int((controller.hudIdleOpacity * 100).rounded()))%",
                    value: $controller.hudIdleOpacity,
                    range: 0.25...0.95,
                    step: 0.05
                )
            }
        }
    }

    // MARK: - 2. Identity & Security

    private var identityAndSecuritySection: some View {
        settingsCard(title: s.settingsSecurity) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                HStack {
                    Text(s.deviceNameLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    TextField("", text: $controller.localDeviceName)
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.bodyPrimary)
                        .padding(.horizontal, VeloxSpacing.md)
                        .frame(width: 220, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                                .fill(VeloxColors.inputBg)
                        )
                }

                sectionDivider

                HStack(spacing: VeloxSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.customPinLabel)
                            .font(VeloxTypography.bodyPrimary)
                            .foregroundStyle(VeloxColors.textPrimary)
                        Text(VeloxFormatting.groupedPin(controller.localVerifyPin, masked: !controller.isPinRevealed))
                            .font(VeloxTypography.caption.monospaced())
                            .veloxTabular()
                            .foregroundStyle(VeloxColors.textSecondary)
                    }
                    Spacer()
                    TextField(s.sixDigitPlaceholder, text: $customPinInput)
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.monoTelemetry)
                        .veloxTabular()
                        .padding(.horizontal, VeloxSpacing.md)
                        .frame(width: 112, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                                .fill(VeloxColors.inputBg)
                        )
                        .onChange(of: customPinInput) { _, newValue in
                            let digits = String(newValue.filter(\.isNumber).prefix(6))
                            if digits != newValue { customPinInput = digits }
                        }

                    Button(s.apply) {
                        if controller.setCustomVerifyPin(customPinInput) {
                            customPinInput = ""
                        }
                    }
                    .buttonStyle(VeloxPrimaryCapsuleButtonStyle(height: 34, horizontalPadding: 16))
                    .disabled(customPinInput.count != 6)
                    .opacity(customPinInput.count == 6 ? 1.0 : 0.45)
                }

                sectionDivider

                Toggle(s.autoHidePinLabel, isOn: $controller.autoHidePin)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)
                    .onChange(of: controller.autoHidePin) { _, hidden in
                        controller.isPinRevealed = !hidden
                    }

                if !trustedDevices.isEmpty {
                    sectionDivider
                    Text(s.trustedDevices)
                        .font(VeloxTypography.caption)
                        .foregroundStyle(VeloxColors.textSecondary)

                    ForEach(trustedDevices) { peer in
                        HStack {
                            Text(peer.name)
                                .font(VeloxTypography.bodyPrimary)
                                .foregroundStyle(VeloxColors.textPrimary)
                            Text(peer.formattedDisplayId)
                                .font(VeloxTypography.bodySecondary.monospaced())
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.textSecondary)
                            Spacer()
                            Button(s.revokeTrust) {
                                controller.trustDevice(deviceId: peer.deviceId, trusted: false)
                            }
                            .buttonStyle(VeloxSecondaryCapsuleButtonStyle(isActive: true, activeColor: VeloxColors.danger, compact: true))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Video & Quality

    private var videoAndQualitySection: some View {
        settingsCard(title: s.settingsVideo) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                HStack {
                    Text(s.preferredCodecLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    VeloxSegmentControl(
                        items: VeloxPreferredCodec.allCases,
                        selection: $controller.preferredCodec,
                        label: { $0.label(using: s) },
                        compact: true
                    )
                    .frame(width: 280)
                }

                sectionDivider

                HStack {
                    Text(s.defaultPresetLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    VeloxSegmentControl(
                        items: VeloxDisplayPreset.allCases,
                        selection: $controller.defaultDisplayPreset,
                        label: { $0.shortLabel(using: s) },
                        compact: true
                    )
                    .frame(width: 280)
                }

                sectionDivider

                sliderRow(
                    title: s.maxBitrateLabel,
                    valueText: "\(Int(controller.maxBitrateMbps)) Mbps",
                    value: $controller.maxBitrateMbps,
                    range: 10...500,
                    step: 10
                )

                sectionDivider

                HStack(spacing: VeloxSpacing.xxl) {
                    Toggle(s.defaultYuv444Label, isOn: $controller.defaultYuv444)
                        .tint(VeloxColors.blueAccent)
                    Toggle(s.defaultHdrLabel, isOn: $controller.defaultHdr)
                        .tint(VeloxColors.blueAccent)
                }
                .font(VeloxTypography.bodyPrimary)

                sectionDivider

                Toggle(s.autoMatchResLabel, isOn: $controller.autoMatchResolution)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)

                Toggle(s.viewOnlyModeLabel, isOn: $controller.viewOnlyMode)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)
            }
        }
    }

    // MARK: - 4. Touch & Input Physics

    private var touchAndInputSection: some View {
        settingsCard(title: s.settingsNetworkInput) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                sliderRow(
                    title: s.sensitivityLabel,
                    valueText: String(format: "%.2fx", controller.touchSensitivity),
                    value: $controller.touchSensitivity,
                    range: 0.5...3.0,
                    step: 0.05
                )

                sliderRow(
                    title: s.scrollSpeedLabel,
                    valueText: String(format: "%.2fx", controller.touchScrollSpeed),
                    value: $controller.touchScrollSpeed,
                    range: 0.5...3.0,
                    step: 0.05
                )

                sliderRow(
                    title: s.inertiaDecayLabel,
                    valueText: String(format: "%.2f", controller.touchInertiaDecay),
                    value: $controller.touchInertiaDecay,
                    range: 0.85...0.98,
                    step: 0.01
                )

                HStack(spacing: VeloxSpacing.xxl) {
                    Toggle(s.naturalScrollLabel, isOn: $controller.touchNaturalScroll)
                        .tint(VeloxColors.blueAccent)
                    Toggle(s.tapToClickLabel, isOn: $controller.touchTapToClick)
                        .tint(VeloxColors.blueAccent)
                }
                .font(VeloxTypography.bodyPrimary)

                sectionDivider

                Toggle(s.hudSwapCmdCtrl, isOn: $controller.smartSwapCmdCtrl)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)
                    .onChange(of: controller.smartSwapCmdCtrl) { _, _ in
                        controller.applyKeymapPolicy()
                    }

                Toggle(s.hudAutoMouseLock, isOn: $controller.autoPointerLockEnabled)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)

                Toggle(s.voiceSpeakerIntercomLabel, isOn: $controller.hostVoiceSpeakerIntercom)
                    .font(VeloxTypography.bodyPrimary)
                    .tint(VeloxColors.blueAccent)
                    .onChange(of: controller.hostVoiceSpeakerIntercom) { _, _ in
                        controller.applyHostVoiceIntercomPolicy()
                    }
            }
            .onChange(of: controller.touchSensitivity) { _, _ in controller.applyTouchConfig() }
            .onChange(of: controller.touchScrollSpeed) { _, _ in controller.applyTouchConfig() }
            .onChange(of: controller.touchInertiaDecay) { _, _ in controller.applyTouchConfig() }
            .onChange(of: controller.touchNaturalScroll) { _, _ in controller.applyTouchConfig() }
            .onChange(of: controller.touchTapToClick) { _, _ in controller.applyTouchConfig() }
        }
    }

    // MARK: - 5. Network & Permissions Diagnostics (Dedicated Technical Home)

    private var networkAndDiagnosticsSection: some View {
        settingsCard(title: s.settingsDiagnostics) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                // Network Config (Port, Relay, IPv6, LAN Discovery)
                HStack {
                    Text(s.hostPortLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    TextField("47989", value: $controller.hostPort, format: .number.grouping(.never))
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.monoTelemetry)
                        .veloxTabular()
                        .padding(.horizontal, VeloxSpacing.md)
                        .frame(width: 100, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                                .fill(VeloxColors.inputBg)
                        )
                }

                sectionDivider

                HStack(spacing: VeloxSpacing.sm) {
                    Text(s.relayServerLabel)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Spacer()
                    TextField(s.relayPlaceholder, text: $relayDraft)
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.monoTelemetry)
                        .padding(.horizontal, VeloxSpacing.md)
                        .frame(width: 220, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                                .fill(VeloxColors.inputBg)
                        )
                    Button(s.apply) {
                        controller.applyRelayServer(relayDraft)
                    }
                    .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                }

                sectionDivider

                HStack(spacing: VeloxSpacing.xxl) {
                    Toggle(s.preferIPv6Label, isOn: $controller.preferIPv6Direct)
                        .tint(VeloxColors.blueAccent)
                    Toggle(s.enableMdnsLabel, isOn: $controller.enableMdnsDiscovery)
                        .tint(VeloxColors.blueAccent)
                }
                .font(VeloxTypography.bodyPrimary)

                sectionDivider

                // Live Local Network Interfaces
                let ipv4Text = controller.diagnostics.localIPv4Addresses.first ?? "—"
                let ipv6Text = controller.diagnostics.localIPv6Addresses.first ?? "—"
                diagnosticRow(
                    title: s.diagNetwork,
                    detail: "IPv4: \(ipv4Text)  ·  IPv6: \(ipv6Text)",
                    badgeText: ":\(controller.hostPort)",
                    tone: .neutral
                ) { EmptyView() }

                sectionDivider

                // Screen Recording TCC
                diagnosticRow(
                    title: s.diagScreenRecording,
                    detail: "ScreenCaptureKit",
                    badgeText: controller.diagnostics.screenRecordingGranted ? s.diagGranted : s.diagNeedsGrant,
                    tone: controller.diagnostics.screenRecordingGranted ? .success : .warning
                ) {
                    if !controller.diagnostics.screenRecordingGranted {
                        Button(s.openSettings) {
                            controller.openScreenRecordingSettings()
                        }
                        .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                    }
                }

                sectionDivider

                // Accessibility TCC
                diagnosticRow(
                    title: s.diagAccessibility,
                    detail: "CGEvent / AXIsProcessTrusted",
                    badgeText: controller.diagnostics.accessibilityGranted ? s.diagGranted : s.diagNeedsGrant,
                    tone: controller.diagnostics.accessibilityGranted ? .success : .warning
                ) {
                    if !controller.diagnostics.accessibilityGranted {
                        Button(s.authorize) {
                            controller.requestAccessibilityPrompt()
                        }
                        .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                    }
                }

                sectionDivider

                // Microphone TCC
                diagnosticRow(
                    title: s.diagMicrophone,
                    detail: "Opus Audio",
                    badgeText: controller.diagnostics.microphoneAuthorized ? s.diagGranted : s.diagNeedsGrant,
                    tone: controller.diagnostics.microphoneAuthorized ? .success : .neutral
                ) {
                    if !controller.diagnostics.microphoneAuthorized {
                        Button(s.authorize) {
                            controller.requestMicrophonePermission()
                        }
                        .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                    }
                }

                sectionDivider

                // Metal & EDR
                let gpuName = controller.diagnostics.metalDeviceName.isEmpty ? "Metal" : controller.diagnostics.metalDeviceName
                let edrText = controller.diagnostics.supportsEDR ? "EDR" : "SDR"
                diagnosticRow(
                    title: s.diagMetal,
                    detail: "\(gpuName) · \(edrText)",
                    badgeText: s.diagReady,
                    tone: .success
                ) { EmptyView() }

                sectionDivider

                // VideoToolbox Hardware Codec
                let hevcState = controller.diagnostics.hevcHardwareEncodeSupported && controller.diagnostics.hevcHardwareDecodeSupported
                let av1Text = controller.diagnostics.av1HardwareDecodeSupported ? "HEVC · AV1" : "HEVC"
                diagnosticRow(
                    title: s.diagVideoToolbox,
                    detail: "VideoToolbox (\(av1Text))",
                    badgeText: hevcState ? s.diagReady : s.diagUnavailable,
                    tone: hevcState ? .success : .warning
                ) { EmptyView() }

                sectionDivider

                // Virtual Display
                diagnosticRow(
                    title: s.diagVirtualDisplay,
                    detail: "CGVirtualDisplay",
                    badgeText: controller.diagnostics.virtualDisplaySupported ? s.diagReady : s.diagUnavailable,
                    tone: controller.diagnostics.virtualDisplaySupported ? .success : .neutral
                ) { EmptyView() }

                sectionDivider

                // Virtual Mic Routing (BlackHole / Loopback Audio)
                diagnosticRow(
                    title: s.diagVirtualMic,
                    detail: controller.diagnostics.virtualMicDeviceName ?? s.pick("未检测到虚拟声卡（BlackHole / Loopback）", "No virtual audio device detected"),
                    badgeText: controller.diagnostics.virtualMicDeviceName != nil ? s.diagReady : s.diagUnavailable,
                    tone: controller.diagnostics.virtualMicDeviceName != nil ? .success : .neutral
                ) { EmptyView() }

                HStack {
                    Spacer()
                    Button(s.recheckDiagnostics) {
                        controller.refreshDiagnostics()
                        controller.showToast(s.pick("已更新诊断状态", "Diagnostics refreshed"))
                    }
                    .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - About Brand Footer

    private var aboutBrandFooter: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.lg) {
            HStack(spacing: VeloxSpacing.md) {
                VeloxLogoMark(size: 40, showTile: true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(s.appName)
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Text(s.pick("版本 0.1.0", "Version 0.1.0"))
                        .font(VeloxTypography.caption)
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.textSecondary)
                }

                Spacer()
            }
        }
    }

    // MARK: - Helpers

    private var sectionDivider: some View {
        Rectangle()
            .fill(VeloxColors.divider)
            .frame(height: 0.8)
    }

    private func settingsCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.md) {
            Text(title)
                .font(VeloxTypography.titleSection)
                .foregroundStyle(VeloxColors.textPrimary)
                .padding(.leading, 2)

            VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.lg) {
                content()
            }
        }
    }

    private func diagnosticRow<ActionContent: View>(
        title: String,
        detail: String,
        badgeText: String,
        tone: VeloxBadgeTone,
        @ViewBuilder action: () -> ActionContent
    ) -> some View {
        HStack(alignment: .center, spacing: VeloxSpacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(VeloxTypography.bodyPrimary)
                    .foregroundStyle(VeloxColors.textPrimary)
                Text(detail)
                    .font(VeloxTypography.caption.monospaced())
                    .veloxTabular()
                    .foregroundStyle(VeloxColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            VeloxStatusBadge(text: badgeText, tone: tone, compact: true)
            action()
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(VeloxTypography.bodyPrimary)
                    .foregroundStyle(VeloxColors.textPrimary)
                Spacer()
                Text(valueText)
                    .font(VeloxTypography.monoTelemetry)
                    .veloxTabular()
                    .foregroundStyle(VeloxColors.textSecondary)
            }
            Slider(value: value, in: range, step: step)
                .tint(VeloxColors.blueAccent)
        }
    }
}
