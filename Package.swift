// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ThermalViewer",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ThermalViewer",
            path: "Sources/ThermalViewer",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        )
    ]
)
