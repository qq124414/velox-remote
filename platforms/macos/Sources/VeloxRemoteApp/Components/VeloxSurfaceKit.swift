import SwiftUI

// MARK: - RokBot SurfaceKit Primitives for macOS SwiftUI

enum VeloxBadgeTone: Sendable {
    case neutral
    case accent
    case info
    case success
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .neutral: return VeloxColors.textSecondary
        case .accent: return VeloxColors.accentText
        case .info: return VeloxColors.blueAccent
        case .success: return VeloxColors.success
        case .warning: return VeloxColors.warning
        case .danger: return VeloxColors.danger
        }
    }

    var background: Color {
        switch self {
        case .neutral: return VeloxColors.inputBg
        case .accent: return VeloxColors.accent
        case .info: return VeloxColors.blueTint
        case .success: return VeloxColors.successSoft
        case .warning: return VeloxColors.warningSoft
        case .danger: return VeloxColors.dangerSoft
        }
    }
}

/// RokBot SandCard: clean 16pt continuous radius, subtle 0.8pt hairline border, zero glow.
struct VeloxSandCard<Content: View>: View {
    let radius: CGFloat
    let padding: CGFloat
    let isHovered: Bool
    let content: Content

    init(
        radius: CGFloat = VeloxRadius.lg,
        padding: CGFloat = VeloxSpacing.xl,
        isHovered: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.isHovered = isHovered
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isHovered ? VeloxColors.cardHover : VeloxColors.cardBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(VeloxColors.cardBorder, lineWidth: 0.8)
            )
    }
}

/// RokBot CircleIconButton: 34–38pt tactile circular button with hairline border or liquid glass fill.
struct VeloxCircleIconButton: View {
    let systemName: String
    var size: CGFloat = 36
    var iconSize: CGFloat = 15
    var highlighted: Bool = false
    var glass: Bool = false
    var tint: Color? = nil
    var rotationDegrees: Double = 0
    var helpText: String = ""
    var action: () -> Void

    @ViewState private var isHovered = false

    private var foregroundColor: Color {
        if let tint { return tint }
        return highlighted ? VeloxColors.blueAccent : VeloxColors.textPrimary
    }

    private var fillColor: Color {
        if highlighted { return VeloxColors.blueTint }
        if glass { return VeloxColors.glassFloating }
        return isHovered ? VeloxColors.cardHover : VeloxColors.inputBg
    }

    private var borderColor: Color {
        if highlighted { return VeloxColors.blueAccent.opacity(0.6) }
        return glass ? VeloxColors.glassBorder : VeloxColors.cardBorder
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                if glass {
                    Circle().fill(.ultraThinMaterial)
                }
                Circle().fill(fillColor)
                Image(systemName: systemName)
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(foregroundColor)
                    .rotationEffect(.degrees(rotationDegrees))
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: size, height: size)
            .overlay(
                Circle()
                    .strokeBorder(borderColor, lineWidth: highlighted ? 1.0 : 0.8)
            )
        }
        .buttonStyle(VeloxTactileScaleButtonStyle())
        .onHover { hovering in
            withAnimation(VeloxMotion.snappy) {
                isHovered = hovering
            }
        }
        .help(helpText)
    }
}

/// RokBot StatusBadge: restrained soft semantic pill (max 1 per list item / card).
struct VeloxStatusBadge: View {
    let text: String
    var iconName: String? = nil
    var tone: VeloxBadgeTone = .neutral
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let iconName, !iconName.isEmpty {
                Image(systemName: iconName)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
            }
            Text(text)
                .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 2.5 : 4)
        .background(Capsule().fill(tone.background))
    }
}

/// RokBot SegmentControl: capsule/rounded segmented control with native spring selection indicator.
struct VeloxSegmentControl<Item: Identifiable & Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String
    var glass: Bool = false
    var compact: Bool = false

    @Namespace private var segmentNS

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSelected = item == selection
                Button {
                    withAnimation(VeloxMotion.snappy) {
                        selection = item
                    }
                } label: {
                    Text(label(item))
                        .font(.system(size: compact ? 12 : 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? VeloxColors.textPrimary : VeloxColors.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 28 : 32)
                        .padding(.horizontal, compact ? 8 : 10)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                                    .fill(VeloxColors.bgElevated)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                                            .strokeBorder(VeloxColors.cardBorder, lineWidth: 0.6)
                                    )
                                    .shadow(color: VeloxColors.glassShadow, radius: 3, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "velox_segment_pill", in: segmentNS)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: compact ? 10 : 13, style: .continuous)
                .fill(glass ? VeloxColors.glassFloating : VeloxColors.inputBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 10 : 13, style: .continuous)
                .strokeBorder(glass ? VeloxColors.glassBorder : VeloxColors.cardBorder.opacity(0.6), lineWidth: 0.6)
        )
    }
}

/// RokBot EmptyStateCard: quiet icon well, concise title/subtitle, optional monochrome capsule button.
struct VeloxEmptyStateCard: View {
    let iconName: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VeloxSandCard(radius: VeloxRadius.xl, padding: VeloxSpacing.xxl) {
            VStack(spacing: VeloxSpacing.md) {
                ZStack {
                    Circle()
                        .fill(VeloxColors.inputBg)
                        .frame(width: 48, height: 48)
                    Image(systemName: iconName)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(VeloxColors.textSecondary)
                }

                VStack(spacing: 4) {
                    Text(title)
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)
                    Text(subtitle)
                        .font(VeloxTypography.bodySecondary)
                        .foregroundStyle(VeloxColors.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(VeloxSecondaryCapsuleButtonStyle())
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Clean single-line permission notice banner shown ONLY when macOS TCC permission is missing.
struct VeloxInlineNoticeBanner: View {
    let message: String
    let actionLabel: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: VeloxSpacing.md) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(VeloxColors.warning)

            Text(message)
                .font(VeloxTypography.bodySecondary)
                .foregroundStyle(VeloxColors.textPrimary)
                .lineLimit(1)

            Spacer(minLength: VeloxSpacing.sm)

            Button(actionLabel, action: action)
                .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
        }
        .padding(.horizontal, VeloxSpacing.md)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: VeloxRadius.md, style: .continuous)
                .fill(VeloxColors.noticeBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VeloxRadius.md, style: .continuous)
                .strokeBorder(VeloxColors.warning.opacity(0.28), lineWidth: 0.8)
        )
    }
}

// MARK: - RokBot Liquid Glass Surface Modifier (Floating HUD & Toast)

struct VeloxLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    var borderColor: Color = VeloxColors.glassBorder

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(VeloxColors.glassFloating)
                }
            }
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: 0.8)
            )
            .shadow(color: VeloxColors.glassShadow, radius: 18, x: 0, y: 6)
    }
}

extension View {
    func veloxLiquidGlass<S: InsettableShape>(
        in shape: S,
        borderColor: Color = VeloxColors.glassBorder
    ) -> some View {
        modifier(VeloxLiquidGlassModifier(shape: shape, borderColor: borderColor))
    }
}

// MARK: - Monochrome Capsule & Tactile Button Styles

struct VeloxTactileScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.84 : 1.0)
            .animation(VeloxMotion.snappy, value: configuration.isPressed)
    }
}

/// Monochrome high-contrast capsule CTA (#141414/#FFFFFF in Light; #F5F5F7/#141414 in Dark).
struct VeloxPrimaryCapsuleButtonStyle: ButtonStyle {
    var height: CGFloat = 40
    var horizontalPadding: CGFloat = 20

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(VeloxColors.accentText)
            .frame(height: height)
            .padding(.horizontal, horizontalPadding)
            .background(Capsule().fill(VeloxColors.accent))
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(VeloxMotion.snappy, value: configuration.isPressed)
    }
}

/// Quiet secondary capsule button with optional restrained active highlight.
struct VeloxSecondaryCapsuleButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var activeColor: Color = VeloxColors.blueAccent
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(isActive ? activeColor : VeloxColors.textPrimary)
            .padding(.horizontal, compact ? 12 : 14)
            .frame(height: compact ? 28 : 34)
            .background(
                Capsule()
                    .fill(isActive ? activeColor.opacity(0.14) : VeloxColors.accentSoft)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? activeColor.opacity(0.55) : VeloxColors.cardBorder,
                        lineWidth: 0.8
                    )
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(VeloxMotion.snappy, value: configuration.isPressed)
    }
}

/// Restrained danger capsule button for Disconnect.
struct VeloxDangerCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(VeloxColors.danger)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(
                Capsule()
                    .fill(VeloxColors.dangerSoft)
            )
            .overlay(
                Capsule()
                    .strokeBorder(VeloxColors.danger.opacity(0.32), lineWidth: 0.8)
            )
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(VeloxMotion.snappy, value: configuration.isPressed)
    }
}
