import SwiftUI

/// Compact Sand Liquid-Glass Telemetry Strip rendered inside the expanded Flat 1st-Level HUD Drawer.
/// Strictly enforces `.monospacedDigit()` and `.contentTransition(.numericText())` with `VeloxMotion.telemetryTick`.
struct TelemetryStripView: View {
    let telemetry: VeloxTelemetry
    let strings: VeloxStrings
    @Binding var isPinnedMiniOverlay: Bool

    var body: some View {
        VStack(spacing: VeloxSpacing.sm) {
            HStack(spacing: VeloxSpacing.sm) {
                telemetryMetric(
                    label: strings.metricFps,
                    valueText: "\(Int(telemetry.currentFps.rounded()))",
                    numericValue: Double(Int(telemetry.currentFps.rounded())),
                    tint: telemetry.fpsHealthColor
                )

                separator

                telemetryMetric(
                    label: strings.metricEncode,
                    valueText: String(format: "%.1fms", telemetry.encodeLatencyMs),
                    numericValue: Double(telemetry.encodeLatencyMs),
                    tint: VeloxColors.textPrimary
                )

                separator

                telemetryMetric(
                    label: strings.metricDecode,
                    valueText: String(format: "%.1fms", telemetry.decodeLatencyMs),
                    numericValue: Double(telemetry.decodeLatencyMs),
                    tint: VeloxColors.textPrimary
                )

                separator

                telemetryMetric(
                    label: strings.metricRtt,
                    valueText: String(format: "%.1fms", telemetry.networkRttMs),
                    numericValue: Double(telemetry.networkRttMs),
                    tint: telemetry.rttHealthColor
                )
            }

            HStack(spacing: VeloxSpacing.sm) {
                telemetryMetric(
                    label: strings.metricBitrate,
                    valueText: String(format: "%.1f Mbps", telemetry.bitrateMbps),
                    numericValue: Double(telemetry.bitrateMbps),
                    tint: VeloxColors.textPrimary
                )

                separator

                telemetryMetric(
                    label: strings.metricLoss,
                    valueText: String(format: "%.1f%%", telemetry.packetLossPct),
                    numericValue: Double(telemetry.packetLossPct),
                    tint: telemetry.lossHealthColor
                )

                separator

                telemetryMetric(
                    label: strings.metricFec,
                    valueText: "\(telemetry.fecRecoveredFrames)",
                    numericValue: Double(telemetry.fecRecoveredFrames),
                    tint: telemetry.fecRecoveredFrames > 0 ? VeloxColors.blueAccent : VeloxColors.textSecondary
                )

                Spacer(minLength: 4)

                VeloxCircleIconButton(
                    systemName: isPinnedMiniOverlay ? "pin.fill" : "pin",
                    size: 26,
                    iconSize: 11,
                    highlighted: isPinnedMiniOverlay,
                    glass: true,
                    helpText: isPinnedMiniOverlay ? strings.hudUnpinMetrics : strings.hudPinMetrics
                ) {
                    withAnimation(VeloxMotion.snappy) {
                        isPinnedMiniOverlay.toggle()
                    }
                }
            }
        }
        .padding(.horizontal, VeloxSpacing.md)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                .fill(VeloxColors.glassChip)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                .strokeBorder(VeloxColors.glassBorder, lineWidth: 0.6)
        )
    }

    private func telemetryMetric(
        label: String,
        valueText: String,
        numericValue: Double,
        tint: Color
    ) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(VeloxColors.textTertiary)
            Text(valueText)
                .font(VeloxTypography.monoTelemetry)
                .veloxTabular()
                .foregroundStyle(tint)
                .contentTransition(.numericText(value: numericValue))
                .animation(VeloxMotion.telemetryTick, value: numericValue)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var separator: some View {
        Rectangle()
            .fill(VeloxColors.divider)
            .frame(width: 0.8, height: 11)
    }
}

/// Optional non-interactive pinned mini telemetry pill in the top-left corner of the stream canvas.
struct PinnedMiniTelemetryBadge: View {
    let telemetry: VeloxTelemetry

    var body: some View {
        HStack(spacing: VeloxSpacing.sm) {
            Circle()
                .fill(telemetry.fpsHealthColor)
                .frame(width: 6, height: 6)

            Text("\(Int(telemetry.currentFps.rounded())) FPS")
                .foregroundStyle(telemetry.fpsHealthColor)
                .contentTransition(.numericText(value: Double(Int(telemetry.currentFps.rounded()))))
                .animation(VeloxMotion.telemetryTick, value: Int(telemetry.currentFps.rounded()))

            Text("·")
                .foregroundStyle(VeloxColors.textTertiary)

            Text(String(format: "%.1fms", telemetry.networkRttMs))
                .foregroundStyle(telemetry.rttHealthColor)
                .contentTransition(.numericText(value: Double(telemetry.networkRttMs)))
                .animation(VeloxMotion.telemetryTick, value: telemetry.networkRttMs)

            Text("·")
                .foregroundStyle(VeloxColors.textTertiary)

            Text(String(format: "%.1f Mbps", telemetry.bitrateMbps))
                .foregroundStyle(VeloxColors.textPrimary)
                .contentTransition(.numericText(value: Double(telemetry.bitrateMbps)))
                .animation(VeloxMotion.telemetryTick, value: telemetry.bitrateMbps)

            if telemetry.fecRecoveredFrames > 0 {
                Text("· FEC \(telemetry.fecRecoveredFrames)")
                    .foregroundStyle(VeloxColors.blueAccent)
            }
        }
        .font(VeloxTypography.monoTelemetry)
        .veloxTabular()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .veloxLiquidGlass(in: Capsule())
        .allowsHitTesting(false)
    }
}
