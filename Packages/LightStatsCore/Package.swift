// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LightStatsCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LightStatsCore",
            targets: ["LightStatsCore"]
        )
    ],
    targets: [
        .target(
            name: "LightStatsCore"
        ),
        .testTarget(
            name: "LightStatsCoreTests",
            dependencies: ["LightStatsCore"]
        )
    ]
)
