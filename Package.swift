// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ToneTap",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "ToneTap", targets: ["ToneTap"]),
        .executable(name: "ToneTapBench", targets: ["ToneTapBench"])
    ],
    targets: [
        .target(
            name: "ToneTapCore",
            path: "Sources/ToneTapCore",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "ToneTap",
            dependencies: ["ToneTapCore"],
            path: "Sources/ToneTap",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Combine")
            ]
        ),
        .executableTarget(
            name: "ToneTapBench",
            dependencies: ["ToneTapCore"],
            path: "Sources/ToneTapBench"
        ),
        .testTarget(
            name: "ToneTapCoreTests",
            dependencies: ["ToneTapCore"],
            path: "Tests/ToneTapCoreTests"
        )
    ]
)
