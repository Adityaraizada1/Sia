// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sia",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Sia", targets: ["Sia"])
    ],
    targets: [
        .executableTarget(
            name: "Sia",
            path: "Sources/Sia",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Speech"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("EventKit"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "SiaTests",
            dependencies: ["Sia"],
            path: "Tests/SiaTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
