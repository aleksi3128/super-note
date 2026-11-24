// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SuperNoteDeployer",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "SuperNoteDeployer",
            path: "Sources",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
