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
    .library(name: "AnimationTestingSwiftTesting", targets: ["AnimationTestingSwiftTesting"]),
    .library(name: "AnimationTestingUIAutomation", targets: ["AnimationTestingUIAutomation"]),
    .executable(name: "animation-testing", targets: ["animation-testing"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-algorithms.git", from: "1.2.0"),
    .package(url: "https://github.com/apple/swift-async-algorithms.git", from: "1.0.0"),
    .package(url: "https://github.com/apple/swift-collections.git", from: "1.1.0"),
    .package(url: "https://github.com/fumoboy007/swift-retry.git", from: "0.2.4"),
    .package(url: "https://github.com/mtj0928/swift-async-operations.git", from: "0.5.0"),
    .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
    .package(url: "https://github.com/swiftlang/swift-subprocess", from: "1.0.2"),
    .package(url: "https://github.com/swiftlang/swift-serialization.git", exact: "0.0.1"),
  ],
  targets: [
    .target(
      name: "AnimationTesting",
      dependencies: [
        .product(name: "Algorithms", package: "swift-algorithms"),
        .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
        .product(name: "Collections", package: "swift-collections"),
        .product(name: "NewCodable", package: "swift-serialization"),
      ],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "AnimationTestingXCTest",
      dependencies: ["AnimationTesting"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "AnimationTestingSwiftTesting",
      dependencies: ["AnimationTesting"],
      swiftSettings: swiftSettings
    ),
    .target(
      name: "AnimationTestingUIAutomation",
      swiftSettings: swiftSettings
    ),
    .executableTarget(
      name: "animation-testing",
      dependencies: [
        "AnimationTesting",
        .product(name: "NewCodable", package: "swift-serialization"),
        .product(
          name: "ArgumentParser",
          package: "swift-argument-parser",
          condition: .when(platforms: [.macOS])
        ),
        .product(
          name: "Subprocess",
          package: "swift-subprocess",
          condition: .when(platforms: [.macOS])
        ),
        .product(name: "DMRetry", package: "swift-retry", condition: .when(platforms: [.macOS])),
        .product(
          name: "AsyncOperations",
          package: "swift-async-operations",
          condition: .when(platforms: [.macOS])
        ),
      ],
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "AnimationTestingTests",
      dependencies: [
        "AnimationTesting", "AnimationTestingXCTest", "AnimationTestingSwiftTesting",
        "AnimationTestingUIAutomation",
        .product(name: "NewCodable", package: "swift-serialization"),
      ],
      resources: [.copy("Fixtures")],
      swiftSettings: swiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
