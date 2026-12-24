// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Nearhand",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NearhandCore", targets: ["NearhandCore"]),
        .executable(name: "NearhandApp", targets: ["NearhandApp"]),
        .executable(name: "nearhand-cli", targets: ["nearhand-cli"]),
    ],
    targets: [
        .target(
            name: "NearhandCore",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "NearhandApp",
            dependencies: ["NearhandCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "nearhand-cli",
            dependencies: ["NearhandCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "NearhandCoreTests",
            dependencies: ["NearhandCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
