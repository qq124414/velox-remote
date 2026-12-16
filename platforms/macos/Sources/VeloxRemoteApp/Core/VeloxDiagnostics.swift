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

    static func openScreenRecordingPreferences() {
        _ = VeloxMediaDiagnostics.requestScreenRecordingPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAccessibilityPreferences() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openMicrophonePreferences() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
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
                    if !ip.hasPrefix("169.254.") && !ipv4List.contains(ip) {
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
                    if !ip.lowercased().hasPrefix("fe80:") && ip != "::1" && !ipv6List.contains(ip) {
                        ipv6List.append(ip)
                    }
                }
            }
        }

        return (ipv4List, ipv6List)
    }
}
