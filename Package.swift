// swift-tools-version: 6.0
import Foundation
import PackageDescription

let cltTestingPluginDir = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPluginDir)
    ? [.unsafeFlags(["-plugin-path", cltTestingPluginDir])]
    : []

let package = Package(
    name: "Jarvis",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "JarvisCore", targets: ["JarvisCore"]),
        .executable(name: "JarvisApp", targets: ["JarvisApp"]),
        .executable(name: "jarvis-mcp", targets: ["JarvisMCP"])
    ],
    targets: [
        .target(
            name: "JarvisCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Accelerate")
            ]
        ),
        .executableTarget(
            name: "JarvisMCP",
            dependencies: ["JarvisCore"]
        ),
        .executableTarget(
            name: "JarvisApp",
            dependencies: ["JarvisCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("PDFKit")
            ]
        ),
        .testTarget(
            name: "JarvisCoreTests",
            dependencies: ["JarvisCore"],
            swiftSettings: testSwiftSettings
        )
    ]
)
