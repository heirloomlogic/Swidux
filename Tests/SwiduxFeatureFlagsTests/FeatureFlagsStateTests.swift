//
//  FeatureFlagsStateTests.swift
//  SwiduxFeatureFlagsTests
//

import Foundation
import Swidux
import Testing

@testable import SwiduxFeatureFlags

@Suite("FeatureFlagsState")
struct FeatureFlagsStateTests {
    @Test("default initializer sets empty config and an empty device ID")
    func defaultInit() {
        let state = FeatureFlagsState()
        #expect(state.config == .empty)
        #expect(state.lastFetchedAt == nil)
        #expect(state.localOverrides.isEmpty)
        #expect(state.resolvedDeviceID == "")
        #expect(state.resolvedUserID == nil)
    }

    @Test("hydrated seeds the bucketing device ID from the passed-in value")
    func hydratedSeedsDeviceID() {
        let store = InMemoryKeyValueStore()
        let state = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "device-42",
            service: StaticFeatureFlagsService()
        )
        #expect(state.resolvedDeviceID == "device-42")
        // The seeded device ID is the default bucketing identity until a user signs in.
        #expect(state.defaultBucketingID == "device-42")
    }

    @Test("hydrated recalls last-known config")
    func hydratedRecallsConfig() {
        let store = InMemoryKeyValueStore()
        let config = FeatureFlagsConfig(
            version: 1,
            flags: [
                "x": .boolean(rollout: 50)
            ]
        )
        let service = StaticFeatureFlagsService()
        store.setValue(
            CachedFeatureFlagsConfig(cacheScope: service.cacheScope, config: config),
            for: .featureFlagsConfigV3
        )

        let state = FeatureFlagsState.hydrated(from: store, deviceID: "d", service: service)
        #expect(state.config == config)
    }

    @Test("hydrated falls back to defaultConfig when no cache")
    func hydratedUsesDefault() {
        let store = InMemoryKeyValueStore()
        let fallback = FeatureFlagsConfig(version: 1, flags: ["fb": .boolean(rollout: 10)])
        let state = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "d",
            service: StaticFeatureFlagsService(),
            defaultConfig: fallback
        )
        #expect(state.config == fallback)
    }

    @Test("hydrated isolates v3 cache per service cacheScope and seeds userID")
    func hydratedScopesToEndpointAndSeedsUserID() {
        let store = InMemoryKeyValueStore()
        let serviceA = HTTPFeatureFlagsService(url: URL(static: "https://a.example.test/flags.json"))
        let serviceB = HTTPFeatureFlagsService(url: URL(static: "https://b.example.test/flags.json"))
        let configA = FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 100)])
        let fallback = FeatureFlagsConfig(version: 1, flags: ["fb": .boolean(rollout: 50)])

        store.setValue(
            CachedFeatureFlagsConfig(cacheScope: serviceA.cacheScope, config: configA),
            for: .featureFlagsConfigV3
        )

        let matching = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "device-1",
            userID: "user-9",
            service: serviceA,
            defaultConfig: fallback
        )
        #expect(matching.config == configA)
        #expect(matching.resolvedUserID == "user-9")
        #expect(matching.defaultBucketingID == "user-9")

        let mismatched = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "device-1",
            service: serviceB,
            defaultConfig: fallback
        )
        #expect(mismatched.config == fallback)

        let mismatchedStatic = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "device-1",
            service: StaticFeatureFlagsService(),
            defaultConfig: fallback
        )
        #expect(mismatchedStatic.config == fallback)
    }

    @Test("StaticFeatureFlagsService returns configured flags and conforms to Hashable")
    func staticFeatureFlagsService() async throws {
        let expected = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])
        let service = StaticFeatureFlagsService(config: expected)
        #expect(try await service.fetch() == expected)
        #expect(Set([service, StaticFeatureFlagsService(config: expected)]).count == 1)
    }

    @Test("hydrated purges undecodable v3 cache, preserves unreadable v3 cache, and normalizes blank identities")
    func hydratedUndecodableUnreadableAndIdentityNormalization() {
        let store = InMemoryKeyValueStore([
            KVKey<CachedFeatureFlagsConfig>.featureFlagsConfigV3.name: Data("corrupt-json".utf8)
        ])
        let fallback = FeatureFlagsConfig(version: 1, flags: ["fb": .boolean(rollout: 100)])
        let fromCorrupt = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "device-1",
            userID: "  \n\t ",
            service: StaticFeatureFlagsService(),
            defaultConfig: fallback
        )
        #expect(fromCorrupt.config == fallback)
        #expect(fromCorrupt.resolvedUserID == nil)
        #expect(fromCorrupt.defaultBucketingID == "device-1")
        #expect(!store.contains(.featureFlagsConfigV3))

        // Unreadable store falls back without deleting stored cache bytes.
        let validConfig = FeatureFlagsConfig(version: 1, flags: ["ok": .boolean(rollout: 100)])
        let service = StaticFeatureFlagsService()
        store.setValue(
            CachedFeatureFlagsConfig(cacheScope: service.cacheScope, config: validConfig),
            for: .featureFlagsConfigV3
        )
        store.setUnreadable(true, for: .featureFlagsConfigV3)
        let whileUnreadable = FeatureFlagsState.hydrated(
            from: store,
            deviceID: "device-1",
            service: service
        )
        #expect(whileUnreadable.config == .empty)
        store.setUnreadable(false, for: .featureFlagsConfigV3)
        let afterUnlock = FeatureFlagsState.hydrated(from: store, deviceID: "device-1", service: service)
        #expect(afterUnlock.config == validConfig)

        // Whitespace-only bucketingID falls back to defaultBucketingID.
        enum Checkout: String { case control, treatment }
        let mixed = FeatureFlagsState(
            config: FeatureFlagsConfig(
                version: 1,
                flags: [
                    "b": .boolean(rollout: 50),
                    "v": .variant(variants: [
                        .init(value: "control", weight: 50),
                        .init(value: "treatment", weight: 50),
                    ]),
                ]
            ),
            resolvedDeviceID: "device-99",
            resolvedUserID: "   "
        )
        #expect(mixed.resolvedUserID == nil)
        #expect(mixed.isEnabled(BoolFlag("b"), bucketingID: " \t ") == mixed.isEnabled(BoolFlag("b")))
        let vFlag = VariantFlag<Checkout>("v", default: .control)
        #expect(mixed.variant(of: vFlag, bucketingID: "\n") == mixed.variant(of: vFlag))
    }

    @Test("hydrated rejects invalid defaultConfig with non-finite double or unsupported version")
    func hydratedRejectsInvalidDefaultConfig() {
        let store = InMemoryKeyValueStore()
        let nanDefault = FeatureFlagsConfig(version: 1, flags: ["x": .value(.double(.nan))])
        #expect(
            FeatureFlagsState.hydrated(
                from: store,
                deviceID: "d",
                service: StaticFeatureFlagsService(),
                defaultConfig: nanDefault
            ).config == .empty
        )
        let badVersionDefault = FeatureFlagsConfig(version: 2, flags: ["x": .boolean(rollout: 100)])
        #expect(
            FeatureFlagsState.hydrated(
                from: store,
                deviceID: "d",
                service: StaticFeatureFlagsService(),
                defaultConfig: badVersionDefault
            ).config == .empty
        )

        let badRolloutDefault = FeatureFlagsConfig(version: 1, flags: ["x": .boolean(rollout: 150)])
        #expect(
            FeatureFlagsState.hydrated(
                from: store,
                deviceID: "d",
                service: StaticFeatureFlagsService(),
                defaultConfig: badRolloutDefault
            ).config == .empty
        )

        let badVariantsDefault = FeatureFlagsConfig(
            version: 1,
            flags: ["x": .variant(variants: [.init(value: "a", weight: 50)])]
        )
        #expect(
            FeatureFlagsState.hydrated(
                from: store,
                deviceID: "d",
                service: StaticFeatureFlagsService(),
                defaultConfig: badVariantsDefault
            ).config == .empty
        )

        let emptyVariantsDefault = FeatureFlagsConfig(
            version: 1,
            flags: ["x": .variant(variants: [])]
        )
        #expect(
            FeatureFlagsState.hydrated(
                from: store,
                deviceID: "d",
                service: StaticFeatureFlagsService(),
                defaultConfig: emptyVariantsDefault
            ).config == .empty
        )
    }
}
