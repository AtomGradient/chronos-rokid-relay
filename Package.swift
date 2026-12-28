// swift-tools-version: 5.9
// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

import PackageDescription

let package = Package(
    name: "ChronosRokidRelay",
    platforms: [
        .macOS(.v14),
        .iOS("18.0"),
    ],
    products: [
        .library(
            name: "RokidRelayCore",
            targets: ["RokidRelayCore"]
        ),
        .executable(
            name: "chronos-rokid-relay-cli",
            targets: ["RokidRelayCLI"]
        ),
        .executable(
            name: "RokidPeer",
            targets: ["RokidPeer"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/AtomGradient/chronos-kit.git", from: "0.8.0"),
    ],
    targets: [
        .target(
            name: "RokidRelayCore",
            dependencies: [
                .product(name: "ChronosKit", package: "chronos-kit"),
                .product(name: "ChronosLearnKit", package: "chronos-kit"),
                .product(name: "ChronosInferKit", package: "chronos-kit"),
            ],
            path: "Sources/RokidRelayCore"
        ),
        .executableTarget(
            name: "RokidRelayCLI",
            dependencies: ["RokidRelayCore"],
            path: "Sources/RokidRelayCLI"
        ),
        .executableTarget(
            name: "RokidPeer",
            dependencies: ["RokidRelayCore"],
            path: "ios/Sources",
            linkerSettings: [
                .linkedFramework("CoreBluetooth", .when(platforms: [.iOS])),
                .linkedFramework("Security", .when(platforms: [.iOS])),
                .linkedFramework("SwiftUI", .when(platforms: [.iOS])),
                .linkedFramework("UIKit", .when(platforms: [.iOS])),
            ]
        ),
        .testTarget(
            name: "RokidRelayCoreTests",
            dependencies: ["RokidRelayCore"],
            path: "Tests/RokidRelayCoreTests"
        ),
    ]
)
