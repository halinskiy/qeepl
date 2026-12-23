// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "Qeepl",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/halinskiy/SwiftTerm", branch: "qeepl", traits: []),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0"),
    ],
    targets: [
        .target(
            name: "PtyKeep",
            path: "Sources/PtyKeep",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Qeepl",
            dependencies: [
                "PtyKeep",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/Qeepl",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "qeeplctl",
            dependencies: ["PtyKeep"],
            path: "Sources/qeeplctl",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "KeeperStarter",
            path: "Sources/KeeperStarter",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
