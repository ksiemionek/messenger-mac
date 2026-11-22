// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Messenger",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Messenger",
            path: "Sources/Messenger",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
