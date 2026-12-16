import SwiftUI

/// Screen 2: Devices (`设备列表`) — Dedicated device hub with RokBot SegmentControl filter,
/// WOL support, and clean SandCard grid.
struct DevicesView: View {
    @Bindable var controller: VeloxEngineController

    @ViewState private var filter: DeviceFilter = .all
    @ViewState private var searchQuery = ""
    @ViewState private var pendingDeviceForPin: VeloxDiscoveredDevice?
    @ViewState private var sheetPinDraft = ""
    @ViewState private var pendingDeviceForWol: VeloxDiscoveredDevice?
    @ViewState private var wolMacDraft = ""

    private enum DeviceFilter: String, CaseIterable, Identifiable, Hashable {
        case all
        case lan
        case trusted

        var id: String { rawValue }

        func label(using s: VeloxStrings) -> String {
            switch self {
            case .all: return s.allDevices
            case .lan: return s.lanDevicesFilter
            case .trusted: return s.trustedDevices
            }
        }
    }

    private var s: VeloxStrings { controller.strings }

    private var filteredDevices: [VeloxDiscoveredDevice] {
        let source = controller.visibleDiscoveredDevices
        let base: [VeloxDiscoveredDevice]
        switch filter {
        case .all:
            base = source
        case .lan:
            base = source.filter { $0.routeHint == .lan }
        case .trusted:
            base = source.filter(\.trusted)
        }

        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        let compactQ = q.replacingOccurrences(of: " ", with: "")
        return base.filter {
            $0.name.lowercased().contains(q)
                || $0.deviceId.contains(compactQ)
                || $0.osDisplayLabel.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VeloxSpacing.xl) {
                HStack(alignment: .center, spacing: VeloxSpacing.lg) {
                    Text(s.navDevices)
                        .font(VeloxTypography.titlePage.weight(.bold))
                        .foregroundStyle(VeloxColors.textPrimary)

                    Spacer()

                    VeloxSegmentControl(
                        items: DeviceFilter.allCases,
                        selection: $filter,
                        label: { $0.label(using: s) }
                    )
                    .frame(width: 240)
                }

                // Clean borderless search bar
                HStack(spacing: VeloxSpacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(VeloxColors.textTertiary)
                    TextField(s.searchDevicesPlaceholder, text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(VeloxColors.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, VeloxSpacing.md)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(VeloxColors.inputBg)
                )

                if filteredDevices.isEmpty {
                    VeloxEmptyStateCard(
                        iconName: "macbook.and.iphone",
                        title: searchQuery.isEmpty ? s.noDevicesTitle : s.noMatchingDevices,
                        subtitle: s.noDevicesSubtitle
                    )
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 290), spacing: VeloxSpacing.lg)],
                        spacing: VeloxSpacing.lg
                    ) {
                        ForEach(filteredDevices) { device in
                            DeviceCardView(
                                device: device,
                                strings: s,
                                isConnecting: controller.telemetry.connectionState == .connecting
                                    && controller.activePeerId == device.deviceId,
                                onConnect: {
                                    if device.trusted {
                                        controller.connectToDevice(device, pin: "")
                                    } else {
                                        sheetPinDraft = ""
                                        pendingDeviceForPin = device
                                    }
                                },
                                onFileTransfer: {
                                    controller.fileTransferTargetDeviceId = device.deviceId
                                    withAnimation(VeloxMotion.snappy) {
                                        controller.selectedTab = .files
                                    }
                                    if controller.telemetry.connectionState.isConnected {
                                        controller.requestRemoteDirectory("")
                                    }
                                },
                                onWakeDevice: {
                                    if let mac = device.primaryMacAddress {
                                        controller.sendWakeOnLan(macAddress: mac, viaRelayPeerId: device.deviceId)
                                    } else {
                                        wolMacDraft = ""
                                        pendingDeviceForWol = device
                                    }
                                },
                                onToggleTrust: {
                                    controller.trustDevice(deviceId: device.deviceId, trusted: !device.trusted)
                                },
                                onCopyId: {
                                    controller.copyText(device.deviceId, label: s.deviceCodeCopied)
                                },
                                onRemove: {
                                    controller.removeDevice(deviceId: device.deviceId)
                                }
                            )
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }
                    }
                    .animation(VeloxMotion.snappy, value: filteredDevices)
                }
            }
            .padding(.horizontal, VeloxSpacing.xxxl)
            .padding(.vertical, VeloxSpacing.xxl)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(VeloxColors.bgPrimary)
        .sheet(item: $pendingDeviceForPin) { device in
            devicePinPromptSheet(device)
        }
        .sheet(item: $pendingDeviceForWol) { device in
            wolMacPromptSheet(device)
        }
    }

    private func devicePinPromptSheet(_ device: VeloxDiscoveredDevice) -> some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.connectToDeviceTitle) \(device.name)")
                    .font(VeloxTypography.titleSection)
                    .foregroundStyle(VeloxColors.textPrimary)
                Text(device.formattedDisplayId)
                    .font(VeloxTypography.bodySecondary.monospaced())
                    .veloxTabular()
                    .foregroundStyle(VeloxColors.textSecondary)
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

    private func wolMacPromptSheet(_ device: VeloxDiscoveredDevice) -> some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(s.wakeMacPromptTitle) · \(device.name)")
                    .font(VeloxTypography.titleSection)
                    .foregroundStyle(VeloxColors.textPrimary)
                Text(s.wakeMacPromptSubtitle)
                    .font(VeloxTypography.bodySecondary)
                    .foregroundStyle(VeloxColors.textSecondary)
            }

            TextField(s.wakeMacPlaceholder, text: $wolMacDraft)
                .textFieldStyle(.plain)
                .font(VeloxTypography.monoTelemetry)
                .padding(.horizontal, VeloxSpacing.md)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                        .fill(VeloxColors.inputBg)
                )

            HStack {
                Spacer()
                Button(s.cancel) {
                    pendingDeviceForWol = nil
                }
                .buttonStyle(VeloxSecondaryCapsuleButtonStyle())

                Button(s.wakeDeviceAction) {
                    let mac = wolMacDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    pendingDeviceForWol = nil
                    controller.sendWakeOnLan(macAddress: mac, viaRelayPeerId: device.deviceId)
                }
                .buttonStyle(VeloxPrimaryCapsuleButtonStyle(height: 34, horizontalPadding: 18))
                .disabled(wolMacDraft.trimmingCharacters(in: .whitespacesAndNewlines).count < 12)
            }
        }
        .padding(VeloxSpacing.xxl)
        .frame(width: 360)
        .background(VeloxColors.cardBg)
    }
}
