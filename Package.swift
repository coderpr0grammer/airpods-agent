// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AirPodsAgent",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "airpods-agent", targets: ["AirPodsAgent"])
    ],
    targets: [
        .executableTarget(
            name: "AirPodsAgent",
            path: "Sources/AirPodsAgent",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Speech")
            ]
        )
    ]
)
