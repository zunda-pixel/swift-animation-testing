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
    ],
    products: [
        .library(name: "AnimationTesting", targets: ["AnimationTesting"]),
        .library(name: "AnimationTestingXCTest", targets: ["AnimationTestingXCTest"]),
        .executable(name: "animation-testing", targets: ["animation-testing"]),
    ],
    targets: [
        .target(
            name: "AnimationTesting",
            swiftSettings: swiftSettings
        ),
        .target(
            name: "AnimationTestingXCTest",
            dependencies: ["AnimationTesting"],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "animation-testing",
            dependencies: ["AnimationTesting"],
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
