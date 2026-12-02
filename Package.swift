// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("ImmutableWeakCaptures"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .defaultIsolation(nil),
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "swift-animation-testing",
    platforms: [
        .iOS("27.3"),
        .macOS("27.3"),
    ],
    products: [
        .library(name: "AnimationTesting", targets: ["AnimationTesting"]),
        .library(name: "AnimationTestingXCTest", targets: ["AnimationTestingXCTest"]),
        .executable(name: "animation-testing", targets: ["animation-testing"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-algorithms", from: "1.2.1"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        .package(url: "https://github.com/swiftlang/swift-subprocess", from: "1.0.2"),
    ],
    targets: [
        .target(
            name: "AnimationTesting",
            dependencies: [
                .product(name: "Algorithms", package: "swift-algorithms")
            ],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "AnimationTestingXCTest",
            dependencies: ["AnimationTesting"],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "animation-testing",
            dependencies: [
                "AnimationTesting",
                // The command runs on the macOS host only.
                .product(
                    name: "ArgumentParser",
                    package: "swift-argument-parser",
                    condition: .when(platforms: [.macOS])
                ),
                .product(name: "Subprocess", package: "swift-subprocess", condition: .when(platforms: [.macOS])),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "AnimationTestingTests",
            dependencies: ["AnimationTesting", "AnimationTestingXCTest"],
            resources: [.copy("Fixtures")],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
