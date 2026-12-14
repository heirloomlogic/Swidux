// swift-tools-version: 6.2

import CompilerPluginSupport
import Foundation
import PackageDescription

let librarySwiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
]

let package = Package(
    name: "Swidux",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2),
        .macCatalyst(.v18),
    ],
    products: [
        .library(name: "Swidux", targets: ["Swidux"]),
        .library(name: "SwiduxAnalytics", targets: ["SwiduxAnalytics"]),
        .library(name: "SwiduxFeatureFlags", targets: ["SwiduxFeatureFlags"]),
        .library(name: "SwiduxKillswitch", targets: ["SwiduxKillswitch"]),
        .library(name: "SwiduxParentalGate", targets: ["SwiduxParentalGate"]),
        .library(name: "SwiduxPaywall", targets: ["SwiduxPaywall"]),
        .library(name: "SwiduxStoreKitPaywall", targets: ["SwiduxStoreKitPaywall"]),
        .library(name: "SwiduxDevPaywallUI", targets: ["SwiduxDevPaywallUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", "600.0.0"..<"700.0.0")
    ],
    targets: [
        .macro(
            name: "SwiduxMacros",
            dependencies: [
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
            ],
            swiftSettings: librarySwiftSettings
        ),
        .target(name: "Swidux", dependencies: ["SwiduxMacros"], swiftSettings: librarySwiftSettings),
        .target(
            name: "SwiduxMacroAccessFixtures",
            dependencies: ["Swidux"],
            path: "Tests/SwiduxMacroAccessFixtures",
            swiftSettings: librarySwiftSettings
        ),
        .target(name: "SwiduxAnalytics", dependencies: ["Swidux"], swiftSettings: librarySwiftSettings),
        .target(name: "SwiduxFeatureFlags", dependencies: ["Swidux"], swiftSettings: librarySwiftSettings),
        .target(name: "SwiduxKillswitch", dependencies: ["Swidux"], swiftSettings: librarySwiftSettings),
        .target(name: "SwiduxParentalGate", dependencies: ["Swidux"], swiftSettings: librarySwiftSettings),
        .target(name: "SwiduxPaywall", dependencies: ["Swidux"], swiftSettings: librarySwiftSettings),
        .target(
            name: "SwiduxStoreKitPaywall",
            dependencies: ["Swidux", "SwiduxPaywall"],
            swiftSettings: librarySwiftSettings
        ),
        .target(
            name: "SwiduxDevPaywallUI",
            dependencies: ["Swidux", "SwiduxPaywall"],
            swiftSettings: librarySwiftSettings
        ),
        .testTarget(name: "SwiduxTests", dependencies: ["Swidux"]),
        .testTarget(
            name: "SwiduxMacroAccessTests",
            dependencies: ["Swidux", "SwiduxMacroAccessFixtures"]
        ),
        .testTarget(name: "SwiduxAnalyticsTests", dependencies: ["Swidux", "SwiduxAnalytics"]),
        .testTarget(name: "SwiduxFeatureFlagsTests", dependencies: ["Swidux", "SwiduxFeatureFlags"]),
        .testTarget(name: "SwiduxKillswitchTests", dependencies: ["Swidux", "SwiduxKillswitch"]),
        .testTarget(
            name: "SwiduxMacrosTests",
            dependencies: [
                "SwiduxMacros",
                .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
            ]
        ),
        .testTarget(name: "SwiduxParentalGateTests", dependencies: ["Swidux", "SwiduxParentalGate"]),
        .testTarget(name: "SwiduxPaywallTests", dependencies: ["Swidux", "SwiduxPaywall"]),
        .testTarget(
            name: "SwiduxStoreKitPaywallTests",
            dependencies: ["Swidux", "SwiduxPaywall", "SwiduxStoreKitPaywall"]
        ),
        .testTarget(
            name: "SwiduxDevPaywallUITests",
            dependencies: ["Swidux", "SwiduxPaywall", "SwiduxDevPaywallUI"]
        ),
        .testTarget(
            name: "SwiduxMainActorConsumerTests",
            dependencies: [
                "Swidux",
                "SwiduxAnalytics",
                "SwiduxFeatureFlags",
                "SwiduxKillswitch",
                "SwiduxParentalGate",
                "SwiduxPaywall",
                "SwiduxStoreKitPaywall",
                "SwiduxDevPaywallUI",
            ],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)

// MARK: - Dev-only tooling
//
// Dev-only tooling (the Persnoop swift-format linter and the DocC command plugin) must not
// leak into downstream consumers' dependency graphs. A build-tool plugin attached to a
// shipping target follows that target into every consumer — as a forced "trust and enable"
// prompt in Xcode, not merely a wasted checkout. SwiftPM has no first-class dev
// dependencies, so gate them on a gitignored `.dev-tooling` sentinel, present only in this
// package's own working clone (and created as a CI step, before the first resolve).
//
// `Context.packageDirectory` anchors the lookup to this manifest's directory, independent
// of the current working directory. Attaching the plugin here, after the package is
// constructed, keeps the target list above free of gating noise.
//
// Toggling the sentinel on an already-evaluated package requires `swift package purge-cache`:
// SwiftPM caches the evaluated manifest keyed on its source text alone, so a gate that reads
// an external file is invisible to that cache key.

let packageDir = URL(fileURLWithPath: Context.packageDirectory, isDirectory: true)
let devSentinel = packageDir.appendingPathComponent(".dev-tooling").path

if FileManager.default.fileExists(atPath: devSentinel) {
    package.dependencies += [
        // swift-docc-plugin 1.5.0
        .package(
            url: "https://github.com/apple/swift-docc-plugin",
            revision: "647c708be89f834fa6a6d4945442793a77ddf5b6"
        ),
        // Persnicket 2.2.0
        .package(
            url: "https://github.com/HeirloomLogic/Persnicket",
            revision: "06bda7e73c3e4d1358f1e612225716bfaf17cca6"
        ),
    ]
    for target in package.targets where target.type != .plugin && target.type != .binary {
        target.plugins = (target.plugins ?? []) + [.plugin(name: "Persnoop", package: "Persnicket")]
    }
}
