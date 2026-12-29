// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "AgyBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AgyBarCore",
            targets: ["AgyBarCore"]
        ),
        .executable(
            name: "AgyBar",
            targets: ["AgyBar"]
        )
    ],
    targets: [
        .target(
            name: "AgyBarCore",
            path: "Sources/AgyBarCore"
        ),
        .executableTarget(
            name: "AgyBar",
            dependencies: ["AgyBarCore"],
            path: "Sources/AgyBar"
        ),
        .testTarget(
            name: "AgyBarTests",
            dependencies: ["AgyBarCore"],
            path: "Tests/AgyBarTests"
        )
    ]
)
