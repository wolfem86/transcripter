// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Transcripter",
    platforms: [
        .macOS(.v13) // ScreenCaptureKit audio tap requires macOS 13+; MenuBarExtra requires 13+
    ],
    targets: [
        .executableTarget(
            name: "Transcripter",
            path: "Sources/Transcripter",
            resources: [
                // Bundled default whisper model prompt / config, if any, go here later.
            ]
        )
    ]
)
