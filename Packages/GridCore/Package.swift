// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GridCore",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "GridCore",
            targets: ["GridCore"]
        )
    ],
    targets: [
        .target(
            name: "GridCore"
        ),
        .testTarget(
            name: "GridCoreTests",
            dependencies: ["GridCore"]
        )
    ]
)
