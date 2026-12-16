import AppKit
import Darwin
import Foundation
import VeloxMedia

enum VeloxDiagnosticsProbe {
    static func runLiveDiagnostics() -> VeloxSystemDiagnostics {
        let media = VeloxMediaDiagnostics.collect()
        let (ipv4s, ipv6s) = enumerateLocalNetworkAddresses()

        return VeloxSystemDiagnostics(
            screenRecordingGranted: media.screenRecordingGranted,
            accessibilityGranted: media.accessibilityTrusted,
            microphoneAuthorized: media.microphoneAuthorized,
            hevcHardwareDecodeSupported: media.hardwareHEVCDecoderAvailable,
            hevcHardwareEncodeSupported: media.hardwareHEVCEncoderAvailable,
            av1HardwareDecodeSupported: media.hardwareAV1DecoderAvailable,
            virtualDisplaySupported: media.virtualDisplaySupported,
            metalDeviceName: media.metalDeviceName,
            supportsEDR: media.supportsEDR,
            virtualMicDeviceName: media.virtualAudioSinkName,
            connectedControllers: media.connectedControllers,
            localIPv4Addresses: ipv4s,
            localIPv6Addresses: ipv6s
        )
    }

    static func refreshPermissionFlags(into current: inout VeloxSystemDiagnostics) {
        let perms = VeloxMediaDiagnostics.currentPermissions()
        current.screenRecordingGranted = perms.screenRecording
        current.accessibilityGranted = perms.accessibility
        current.microphoneAuthorized = perms.microphone
    }

    private static func openPrivacyPreferences(anchor: String) {
        // Prefer modern macOS 13+ ExtensionKit System Settings identifier, falling back to legacy pane ID.
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    static func openScreenRecordingPreferences() {
        _ = VeloxMediaDiagnostics.requestScreenRecordingPermission()
        openPrivacyPreferences(anchor: "Privacy_ScreenCapture")
    }

    static func openAccessibilityPreferences() {
        openPrivacyPreferences(anchor: "Privacy_Accessibility")
    }

    static func openMicrophonePreferences() {
        openPrivacyPreferences(anchor: "Privacy_Microphone")
    }

    @discardableResult
    static func promptAccessibilityTrust() -> Bool {
        VeloxMediaDiagnostics.requestAccessibilityPermission()
    }

    static func requestMicrophonePermission(completion: @escaping @Sendable (Bool) -> Void) {
        VeloxMediaDiagnostics.requestMicrophonePermission(completion: completion)
    }

    private static func enumerateLocalNetworkAddresses() -> (ipv4: [String], ipv6: [String]) {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return ([], [])
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ipv4List: [String] = []
        var ipv6List: [String] = []
        var current: UnsafeMutablePointer<ifaddrs>? = first

        while let ptr = current {
            let interface = ptr.pointee
            current = interface.ifa_next

            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = interface.ifa_addr else { continue }

            let family = addr.pointee.sa_family
            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))

            if family == UInt8(AF_INET) {
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostBuffer)
                    let isLinkLocal = ip.hasPrefix("169.254.")
                    let isFakeTun = ip.hasPrefix("198.18.") || ip.hasPrefix("198.19.")
                    if !isLinkLocal && !isFakeTun && !ipv4List.contains(ip) {
                        ipv4List.append(ip)
                    }
                }
            } else if family == UInt8(AF_INET6) {
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let rawIp = String(cString: hostBuffer)
                    let ip = rawIp.split(separator: "%").first.map(String.init) ?? rawIp
                    let lower = ip.lowercased()
                    if !lower.hasPrefix("fe80:")
                        && !lower.hasPrefix("fdfe:dcba:9876:")
                        && ip != "::1"
                        && !ipv6List.contains(ip)
                    {
                        ipv6List.append(ip)
                    }
                }
            }
        }

        ipv4List.sort { lhs, rhs in
            ipv4SortPriority(lhs) < ipv4SortPriority(rhs)
        }

        return (ipv4List, ipv6List)
    }

    private static func ipv4SortPriority(_ ip: String) -> Int {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") {
            return 0
        }
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 && parts[0] == 172 && (16...31).contains(parts[1]) {
            return 0
        }
        return 1
    }
}
