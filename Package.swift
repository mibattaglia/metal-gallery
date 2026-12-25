// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableExperimentalFeature("StrictConcurrency"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "Tintype",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "Tintype",
            targets: ["Tintype"]
        )
    ],
    targets: [
        .target(
            name: "Tintype",
            resources: [
                .process("GridShaders.metal")
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "TintypeTests",
            dependencies: ["Tintype"],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
