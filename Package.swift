// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableExperimentalFeature("StrictConcurrency"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "MetalGallery",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "MetalGallery",
            targets: ["MetalGallery"]
        )
    ],
    targets: [
        .target(
            name: "MetalGallery",
            resources: [
                .process("GridShaders.metal")
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MetalGalleryTests",
            dependencies: ["MetalGallery"],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
