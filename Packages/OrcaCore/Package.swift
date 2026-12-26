// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrcaCore",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OrcaCore",
            targets: ["OrcaCore"]
        )
    ],
    targets: [
        .target(
            name: "OrcaCore",
            path: "Sources/OrcaCore"
        ),
        .testTarget(
            name: "OrcaCoreTests",
            dependencies: ["OrcaCore"],
            path: "Tests/OrcaCoreTests"
        )
    ]
)
