// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "aura-scanner",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AuraCore", targets: ["AuraCore"]),
        .library(name: "AuraDevice", targets: ["AuraDevice"]),
        .executable(name: "AuraScanner", targets: ["AuraApp"]),
        .executable(name: "aura", targets: ["aura"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Image pipeline, OCR, PDF, file names, troubleshooting log (copied from SnapScan's ScanCore, adapted).
        .target(name: "AuraCore"),
        // The scanner: USB/UVC descriptors, IOKit control requests, CZUR extension-unit commands, AVFoundation capture.
        .target(name: "AuraDevice", dependencies: ["AuraCore", "CUSB"]),
        // IOKit IOUSBLib in C: list devices, control requests on endpoint 0.
        .target(name: "CUSB", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // Window app (SwiftUI).
        .executableTarget(name: "AuraApp", dependencies: ["AuraCore", "AuraDevice"]),
        // CLI for probing and testing.
        .executableTarget(
            name: "aura",
            dependencies: [
                "AuraCore", "AuraDevice",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]),
        .testTarget(name: "AuraCoreTests", dependencies: ["AuraCore"], exclude: ["Fixtures"]),
        .testTarget(name: "AuraDeviceTests", dependencies: ["AuraDevice"], exclude: ["Fixtures"]),
        // App model logic (selection, exclude/remove, paste, run files); no camera or window needed.
        .testTarget(name: "AuraAppTests", dependencies: ["AuraApp", "AuraCore"]),
    ]
)
