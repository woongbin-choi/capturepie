// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CapturePie",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "CapturePie",
            path: "Sources/CapturePie",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        )
    ]
)
