import AppKit
import SwiftUI

/// Resolves explicitly to SwiftUI's `@propertyWrapper public struct State<Value>` rather than
/// macOS 27 SDK's `SwiftUIMacros.StateMacro` plugin (absent in standalone CommandLineTools),
/// keeping 100% native `SwiftUI.State` storage and SwiftPM CLI buildability.
typealias ViewState<Value> = SwiftUI.State<Value>

// MARK: - Appearance Preference (Default: Follow System Light/Dark)

public enum VeloxThemeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - Hex & Adaptive NSColor Helpers

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    static func veloxAdaptive(
        lightHex: UInt32,
        lightAlpha: Double = 1.0,
        darkHex: UInt32,
        darkAlpha: Double = 1.0
    ) -> Color {
        let nsColor = NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
            let isDark = (match == .darkAqua || match == .vibrantDark)
            let hex = isDark ? darkHex : lightHex
            let alpha = isDark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: CGFloat(alpha))
        }
        return Color(nsColor: nsColor)
    }
}

// MARK: - RokBot "Sand" Adaptive Light / Dark Design Tokens

enum VeloxColors {
    // Surfaces
    static let bgPrimary = Color.veloxAdaptive(lightHex: 0xFCFCFC, darkHex: 0x141414)
    static let bgSecondary = Color.veloxAdaptive(lightHex: 0xF7F7F7, darkHex: 0x1E1E1E)
    static let bgSidebar = Color.veloxAdaptive(lightHex: 0xFCFCFC, darkHex: 0x141414)
    static let bgElevated = Color.veloxAdaptive(lightHex: 0xFFFFFF, darkHex: 0x1E1E22)
    static let groupedBg = Color.veloxAdaptive(lightHex: 0xF2F2F7, darkHex: 0x000000)
    static let groupedCard = Color.veloxAdaptive(lightHex: 0xFFFFFF, darkHex: 0x1C1C1E)
    static let cardBg = Color.veloxAdaptive(lightHex: 0xFFFFFF, darkHex: 0x1E1E22)
    static let cardHover = Color.veloxAdaptive(lightHex: 0xF2F2F7, darkHex: 0x26262C)
    static let cardBorder = Color.veloxAdaptive(lightHex: 0xE5E5EA, darkHex: 0x303038)
    static let divider = Color.veloxAdaptive(lightHex: 0xE8E8ED, darkHex: 0x28282E)
    static let inputBg = Color.veloxAdaptive(lightHex: 0xF2F2F7, darkHex: 0x2C2C32)

    // Monochrome High-Contrast Primary CTA & Restrained Blue Accent
    static let accent = Color.veloxAdaptive(lightHex: 0x141414, darkHex: 0xF5F5F7)
    static let accentText = Color.veloxAdaptive(lightHex: 0xFFFFFF, darkHex: 0x141414)
    static let accentSoft = Color.veloxAdaptive(lightHex: 0xEFEFF4, darkHex: 0x2C2C32)
    static let blueAccent = Color.veloxAdaptive(lightHex: 0x1677FF, darkHex: 0x1677FF)
    static let blueTint = Color.veloxAdaptive(
        lightHex: 0x1677FF, lightAlpha: 0x14 / 255.0,
        darkHex: 0x1677FF, darkAlpha: 0x24 / 255.0
    )

    // Typography Hierarchy
    static let textPrimary = Color.veloxAdaptive(lightHex: 0x141414, darkHex: 0xF5F5F7)
    static let textSecondary = Color.veloxAdaptive(lightHex: 0x6E6E73, darkHex: 0xA1A1AA)
    static let textTertiary = Color.veloxAdaptive(lightHex: 0x8E8E93, darkHex: 0x71717A)

    // Soft Semantic Fills (No neon glow)
    static let success = Color.veloxAdaptive(lightHex: 0x16A34A, darkHex: 0x4ADE80)
    static let successSoft = Color.veloxAdaptive(lightHex: 0xE6F6EF, darkHex: 0x142E21)
    static let warning = Color.veloxAdaptive(lightHex: 0xD97706, darkHex: 0xFBBF24)
    static let warningSoft = Color.veloxAdaptive(lightHex: 0xFEF3C7, darkHex: 0x2E220E)
    static let noticeBg = Color.veloxAdaptive(lightHex: 0xFFFBEB, darkHex: 0x2A2212)
    static let danger = Color.veloxAdaptive(lightHex: 0xD93636, darkHex: 0xFF6B6B)
    static let dangerSoft = Color.veloxAdaptive(lightHex: 0xFEE2E2, darkHex: 0x311518)

    // Liquid Glass Surfaces (Floating HUD & Toasts)
    static let overlayScrim = Color.veloxAdaptive(
        lightHex: 0x000000, lightAlpha: 0x52 / 255.0,
        darkHex: 0x000000, darkAlpha: 0x8C / 255.0
    )
    static let glassFloating = Color.veloxAdaptive(
        lightHex: 0xFFFFFF, lightAlpha: 0x80 / 255.0,
        darkHex: 0x1E2028, darkAlpha: 0x78 / 255.0
    )
    static let glassBorder = Color.veloxAdaptive(
        lightHex: 0x141414, lightAlpha: 0x16 / 255.0,
        darkHex: 0xFCFCFC, darkAlpha: 0x26 / 255.0
    )
    static let glassShadow = Color.veloxAdaptive(
        lightHex: 0x000000, lightAlpha: 0x12 / 255.0,
        darkHex: 0x000000, darkAlpha: 0x33 / 255.0
    )
    static let glassChip = Color.veloxAdaptive(
        lightHex: 0xFFFFFF, lightAlpha: 0x4C / 255.0,
        darkHex: 0x1C202B, darkAlpha: 0x42 / 255.0
    )
    static let glassChipBorder = Color.veloxAdaptive(
        lightHex: 0xFFFFFF, lightAlpha: 0x7A / 255.0,
        darkHex: 0xFFFFFF, darkAlpha: 0x3D / 255.0
    )
}

// MARK: - Spacing & Radii

enum VeloxSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
}

enum VeloxRadius {
    static let xs: CGFloat = 6
    static let sm: CGFloat = 10
    static let md: CGFloat = 14
    static let lg: CGFloat = 16
    static let xl: CGFloat = 18
    static let pill: CGFloat = 9999
}

// MARK: - Typography Scale

enum VeloxTypography {
    static let displayDeviceId = Font.system(size: 28, weight: .bold, design: .rounded)
    static let displayPin = Font.system(size: 22, weight: .semibold, design: .rounded)
    static let titlePage = Font.system(size: 22, weight: .semibold, design: .default)
    static let titleSection = Font.system(size: 15, weight: .semibold, design: .default)
    static let bodyPrimary = Font.system(size: 14, weight: .medium, design: .default)
    static let bodySecondary = Font.system(size: 13, weight: .regular, design: .default)
    static let caption = Font.system(size: 12, weight: .medium, design: .default)
    static let captionBadge = Font.system(size: 11.5, weight: .semibold, design: .default)
    static let monoTelemetry = Font.system(size: 12, weight: .medium, design: .monospaced)
}

// MARK: - Unified Spring Physics Presets

enum VeloxMotion {
    /// R = 0.28s, zeta = 0.82: tactile press, copy checkmark, PIN spin, segment & switch selection
    static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
    /// R = 0.38s, zeta = 0.84: Floating Pill <-> Flat 1st-Level Quick Control Drawer morph
    static let drawer = Animation.spring(response: 0.38, dampingFraction: 0.84)
    /// R = 0.42s, zeta = 0.76: Floating Pill magnetic edge snap on drag release
    static let dockSnap = Animation.spring(response: 0.42, dampingFraction: 0.76)
    /// R = 0.15s, zeta = 0.86: Active pointer dragging of Floating Pill
    static let interactiveDrag = Animation.interactiveSpring(response: 0.15, dampingFraction: 0.86)
    /// R = 0.22s, zeta = 1.00: Critically damped numeric FPS / RTT / Mbps transitions
    static let telemetryTick = Animation.spring(response: 0.22, dampingFraction: 1.0)
}

// MARK: - Formatting & Tabular Numeral Helpers

enum VeloxFormatting {
    /// Formats a 9-digit device ID as `XXX XXX XXX`.
    static func groupedDeviceID(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        guard !digits.isEmpty else { return "--- --- ---" }
        var groups: [String] = []
        var idx = digits.startIndex
        while idx < digits.endIndex {
            let next = digits.index(idx, offsetBy: 3, limitedBy: digits.endIndex) ?? digits.endIndex
            groups.append(String(digits[idx..<next]))
            idx = next
        }
        return groups.joined(separator: " ")
    }

    /// Formats a 6-digit verification PIN as `XXX XXX`.
    static func groupedPin(_ raw: String, masked: Bool = false) -> String {
        if masked {
            return "••• •••"
        }
        let digits = raw.filter(\.isNumber)
        guard digits.count == 6 else {
            return raw.isEmpty ? "••• •••" : raw
        }
        let mid = digits.index(digits.startIndex, offsetBy: 3)
        return "\(digits[..<mid]) \(digits[mid...])"
    }

    /// Auto-formats a target input string: if purely digits (<= 9), inserts spaces `XXX XXX XXX`;
    /// otherwise preserves host:port or [ipv6]:port verbatim.
    static func formatTargetInput(_ raw: String) -> String {
        let strippedSpaces = raw.replacingOccurrences(of: " ", with: "")
        if !strippedSpaces.isEmpty && strippedSpaces.allSatisfy(\.isNumber) && strippedSpaces.count <= 9 {
            return groupedDeviceID(strippedSpaces)
        }
        return raw
    }

    static func normalizeTargetForConnect(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        if compact.count == 9 && compact.allSatisfy(\.isNumber) {
            return compact
        }
        return trimmed
    }

    static func formatByteCount(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(clamping: bytes))
    }
}

extension View {
    func veloxTabular() -> some View {
        monospacedDigit()
    }
}
