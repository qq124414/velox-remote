import SwiftUI

/// Restrained RokBot Sand Device Card: clean face (max 1 soft StatusBadge, plain subtle capability text,
/// monochrome Connect capsule) with all secondary actions (`远程开机`, `免密信任`, `文件传输`, `复制设备码`, `移除设备`)
/// housed inside the trailing `⋯` `CircleIconButton` menu per `DESIGN_SYSTEM.md §7.3.A`.
struct DeviceCardView: View {
    let device: VeloxDiscoveredDevice
    let strings: VeloxStrings
    let isConnecting: Bool
    let onConnect: () -> Void
    let onFileTransfer: () -> Void
    let onWakeDevice: () -> Void
    let onToggleTrust: () -> Void
    let onCopyId: () -> Void
    let onRemove: () -> Void

    @ViewState private var isHovered = false

    private var capabilitySummary: String {
        let caps = device.capabilities
        var parts: [String] = []
        if caps.maxWidth >= 3840 {
            parts.append("4K")
        } else if caps.maxWidth >= 2560 {
            parts.append("2K")
        } else if caps.maxWidth > 0 {
            parts.append("1080P")
        }
        if caps.maxHz > 0 {
            parts.append("\(caps.maxHz)Hz")
        }
        if let rtt = device.rttMs, rtt > 0 {
            parts.append(String(format: "%.0fms", rtt))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.lg, isHovered: isHovered) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                // Top Row: OS icon + Hostname + Online dot + at most 1 soft StatusBadge
                HStack(alignment: .center, spacing: VeloxSpacing.md) {
                    ZStack {
                        RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                            .fill(VeloxColors.inputBg)
                            .frame(width: 38, height: 38)
                        Image(systemName: device.osSymbolName)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(device.online ? VeloxColors.textPrimary : VeloxColors.textTertiary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(device.name)
                                .font(VeloxTypography.titleSection)
                                .foregroundStyle(VeloxColors.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Circle()
                                .fill(device.online ? VeloxColors.success : VeloxColors.textTertiary)
                                .frame(width: 7, height: 7)
                                .help(device.online ? strings.online : strings.offline)
                        }

                        HStack(spacing: 6) {
                            Text(device.formattedDisplayId)
                                .font(VeloxTypography.bodySecondary.monospaced())
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.textSecondary)

                            if !capabilitySummary.isEmpty {
                                Text("·")
                                    .foregroundStyle(VeloxColors.textTertiary)
                                Text(capabilitySummary)
                                    .font(VeloxTypography.caption)
                                    .veloxTabular()
                                    .foregroundStyle(VeloxColors.textTertiary)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    // Strict Anti-Badge-Salad: at most 1 restrained soft StatusBadge
                    if device.trusted {
                        VeloxStatusBadge(text: strings.trustedTag, tone: .success, compact: true)
                    } else {
                        VeloxStatusBadge(
                            text: device.routeHint.label(using: strings),
                            tone: device.routeHint.badgeTone,
                            compact: true
                        )
                    }
                }

                // Bottom Row: Monochrome Primary Connect Capsule + File Shortcut + `⋯` Context Menu
                HStack(spacing: VeloxSpacing.sm) {
                    Button(action: onConnect) {
                        HStack(spacing: 6) {
                            if isConnecting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(VeloxColors.accentText)
                                Text(strings.connecting)
                            } else {
                                Text(device.trusted ? strings.quickConnectAction : strings.connectAction)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VeloxPrimaryCapsuleButtonStyle(height: 34, horizontalPadding: 14))
                    .disabled(!device.online && !isConnecting)
                    .opacity(device.online || isConnecting ? 1.0 : 0.45)

                    VeloxCircleIconButton(
                        systemName: "folder",
                        size: 34,
                        iconSize: 13.5,
                        helpText: strings.sendFileAction,
                        action: onFileTransfer
                    )

                    Menu {
                        Button {
                            onWakeDevice()
                        } label: {
                            Label(strings.wakeDeviceAction, systemImage: "power")
                        }

                        Button {
                            onToggleTrust()
                        } label: {
                            Label(
                                device.trusted ? strings.untrustAction : strings.trustAction,
                                systemImage: device.trusted ? "shield.slash" : "checkmark.shield"
                            )
                        }

                        Button {
                            onFileTransfer()
                        } label: {
                            Label(strings.sendFileAction, systemImage: "folder")
                        }

                        Button {
                            onCopyId()
                        } label: {
                            Label(strings.copyDeviceIdAction, systemImage: "doc.on.doc")
                        }

                        Divider()

                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Label(strings.removeDeviceAction, systemImage: "trash")
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(VeloxColors.inputBg)
                                .frame(width: 34, height: 34)
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(VeloxColors.textPrimary)
                        }
                        .overlay(
                            Circle()
                                .strokeBorder(VeloxColors.cardBorder, lineWidth: 0.8)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
        .frame(minWidth: 280, alignment: .leading)
        .onHover { hovering in
            withAnimation(VeloxMotion.snappy) {
                isHovered = hovering
            }
        }
    }
}
