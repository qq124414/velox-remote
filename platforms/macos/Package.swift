// swift-tools-version: 5.10
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let repoRoot = URL(fileURLWithPath: packageDir)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .path
let includeDir = "\(repoRoot)/include"
let rustLibDir = "\(repoRoot)/target/release"

let package = Package(
    name: "VeloxRemote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CVeloxCore", targets: ["CVeloxCore"]),
        .library(name: "VeloxMedia", targets: ["VeloxMedia"]),
        .executable(name: "VeloxRemoteApp", targets: ["VeloxRemoteApp"]),
    ],
    targets: [
        .target(
            name: "CVeloxCore",
            path: "Sources/CVeloxCore",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(includeDir)"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(rustLibDir)", "-lvx_ffi"]),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit"),
            ]
        ),
        .target(
            name: "VeloxMedia",
            dependencies: ["CVeloxCore"],
            path: "Sources/VeloxMedia",
            exclude: [
                // Compiled at runtime via MTLDevice.makeLibrary(source:options:) so SwiftPM builds
                // cleanly on CommandLineTools without Xcode's offline `xcrun metal` compiler.
                "Render/Shaders.metal"
            ],
            swiftSettings: [
                .unsafeFlags(["-I\(includeDir)"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(rustLibDir)", "-lvx_ffi"]),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOSurface"),
                .linkedFramework("IOKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("GameController"),
                .linkedFramework("CoreHaptics"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "VeloxRemoteApp",
            dependencies: ["CVeloxCore", "VeloxMedia"],
            path: "Sources/VeloxRemoteApp",
            swiftSettings: [
                .unsafeFlags(["-I\(includeDir)"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(rustLibDir)", "-lvx_ffi", "-Xlinker", "-rpath", "-Xlinker", rustLibDir]),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("GameController"),
                .linkedFramework("CoreHaptics"),
            ]
        ),
    ]
)
