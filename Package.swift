// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Xshot",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Xshot", targets: ["Xshot"])],
    targets: [
        .executableTarget(
            name: "Xshot",
            path: "Sources/Xshot",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ScreenCaptureKit")
            ]
        )
    ]
)
