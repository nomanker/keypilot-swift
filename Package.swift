// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeyPilot",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "KeyPilotCore",
            targets: ["KeyPilotCore"]
        ),
        .executable(
            name: "KeyPilot",
            targets: ["KeyPilotApp"]
        )
    ],
    targets: [
        .target(
            name: "KeyPilotCore",
            path: "Sources/KeyPilotCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "KeyPilotApp",
            dependencies: ["KeyPilotCore"],
            path: "Sources/KeyPilotApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreML"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Vision")
            ]
        ),
        .testTarget(
            name: "KeyPilotCoreTests",
            dependencies: ["KeyPilotCore"],
            path: "Tests/KeyPilotCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
