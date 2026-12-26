// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "TouchMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "TouchMacCore",
            targets: ["TouchMacCore"]
        ),
        .executable(
            name: "TouchMacApp",
            targets: ["TouchMacApp"]
        )
    ],
    targets: [
        .target(
            name: "TouchMacVirtualDisplay",
            path: "Sources/TouchMacVirtualDisplay",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(
            name: "TouchMacCore",
            dependencies: ["TouchMacVirtualDisplay"],
            path: "Sources/TouchMacCore",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Network"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "TouchMacApp",
            dependencies: ["TouchMacCore"],
            path: "Sources/TouchMacApp"
        ),
        .testTarget(
            name: "TouchMacCoreTests",
            dependencies: ["TouchMacCore"],
            path: "Tests/TouchMacCoreTests"
        )
    ]
)
