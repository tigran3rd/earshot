// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Phono",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Phono",
            path: "Sources/Phono",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
