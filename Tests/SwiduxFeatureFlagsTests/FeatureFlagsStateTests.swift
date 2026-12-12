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

    @Test("hydrated falls back one-way to legacy v2 and v1 caches while enforcing scope and validity")
    func hydratedLegacyV2AndV1Fallback() {
        let endpointA = URL(static: "https://a.example.test/flags.json")
        let serviceA = HTTPFeatureFlagsService(url: endpointA)
        let serviceB = HTTPFeatureFlagsService(url: URL(static: "https://b.example.test/flags.json"))
        let legacyConfig = FeatureFlagsConfig(version: 1, flags: ["legacy": .boolean(rollout: 100)])

        // Legacy v2 cache with matching endpointDigest hydrates scoped HTTP service.
        let v2Store = InMemoryKeyValueStore()
        struct V2Envelope: Codable {
            let endpointDigest: String
            let config: FeatureFlagsConfig
        }
        v2Store.setValue(
            V2Envelope(
                endpointDigest: FeatureFlagsState.endpointDigest(for: endpointA),
                config: legacyConfig
            ),
            for: KVKey<V2Envelope>("swidux.featureFlags.config.v2")
        )
        #expect(FeatureFlagsState.hydrated(from: v2Store, deviceID: "d", service: serviceA).config == legacyConfig)
        #expect(FeatureFlagsState.hydrated(from: v2Store, deviceID: "d", service: serviceB).config == .empty)
        #expect(
            FeatureFlagsState.hydrated(
                from: v2Store,
                deviceID: "d",
                service: StaticFeatureFlagsService()
            ).config == .empty
        )

        // Legacy v1 cache hydrates unscoped services only, and invalid version is ignored.
        let v1Store = InMemoryKeyValueStore()
        v1Store.setValue(legacyConfig, for: KVKey<FeatureFlagsConfig>("swidux.featureFlags.config"))
        #expect(
            FeatureFlagsState.hydrated(
                from: v1Store,
                deviceID: "d",
                service: StaticFeatureFlagsService()
            ).config == legacyConfig
        )
        #expect(FeatureFlagsState.hydrated(from: v1Store, deviceID: "d", service: serviceA).config == .empty)
    }

    @Test("hydrated never resurrects legacy v2/v1 caches when a v3 cache already exists")
    func hydratedDoesNotResurrectLegacyCachesOnceV3Exists() {
        let endpointA = URL(static: "https://a.example.test/flags.json")
        let endpointB = URL(static: "https://b.example.test/flags.json")
        let serviceA = HTTPFeatureFlagsService(url: endpointA)
        let serviceB = HTTPFeatureFlagsService(url: endpointB)
        let staticService = StaticFeatureFlagsService()

        let legacyAConfig = FeatureFlagsConfig(version: 1, flags: ["ancient_a": .boolean(rollout: 100)])
        let legacyV1Config = FeatureFlagsConfig(version: 1, flags: ["ancient_v1": .boolean(rollout: 100)])
        let currentBConfig = FeatureFlagsConfig(version: 1, flags: ["current_b": .boolean(rollout: 100)])

        struct V2Envelope: Codable {
            let endpointDigest: String
            let config: FeatureFlagsConfig
        }
        let store = InMemoryKeyValueStore()
        store.setValue(
            V2Envelope(
                endpointDigest: FeatureFlagsState.endpointDigest(for: endpointA),
                config: legacyAConfig
            ),
            for: KVKey<V2Envelope>("swidux.featureFlags.config.v2")
        )
        store.setValue(legacyV1Config, for: KVKey<FeatureFlagsConfig>("swidux.featureFlags.config"))
        store.setValue(
            CachedFeatureFlagsConfig(cacheScope: serviceB.cacheScope, config: currentBConfig),
            for: .featureFlagsConfigV3
        )

        #expect(FeatureFlagsState.hydrated(from: store, deviceID: "d", service: serviceA).config == .empty)
        #expect(FeatureFlagsState.hydrated(from: store, deviceID: "d", service: staticService).config == .empty)
        #expect(FeatureFlagsState.hydrated(from: store, deviceID: "d", service: serviceB).config == currentBConfig)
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

    @Test("hydrated refuses legacy v2/v1 fallback when v3 is unreadable or undecodable, and v2 blocks v1")
    func hydratedLegacyFallbackGuards() {
        struct V2Envelope: Codable {
            let endpointDigest: String
            let config: FeatureFlagsConfig
        }
        let v2Key = KVKey<V2Envelope>("swidux.featureFlags.config.v2")
        let v1Key = KVKey<FeatureFlagsConfig>("swidux.featureFlags.config")
        let legacyConfig = FeatureFlagsConfig(version: 1, flags: ["flag": .boolean(rollout: 100)])

        // 1. Unreadable v3 refuses legacy v1/v2 fallback.
        let unreadableStore = InMemoryKeyValueStore()
        unreadableStore.setValue(V2Envelope(endpointDigest: "scope", config: legacyConfig), for: v2Key)
        unreadableStore.setValue(legacyConfig, for: v1Key)
        unreadableStore.setUnreadable(true, for: .featureFlagsConfigV3)
        #expect(
            FeatureFlagsState.hydrated(
                from: unreadableStore,
                deviceID: "d",
                service: StaticFeatureFlagsService()
            ).config == .empty
        )

        // 2. Undecodable v3 refuses legacy v1/v2 fallback.
        let undecodableStore = InMemoryKeyValueStore([
            KVKey<CachedFeatureFlagsConfig>.featureFlagsConfigV3.name: Data("corrupt-json".utf8)
        ])
        undecodableStore.setValue(V2Envelope(endpointDigest: "scope", config: legacyConfig), for: v2Key)
        undecodableStore.setValue(legacyConfig, for: v1Key)
        #expect(
            FeatureFlagsState.hydrated(
                from: undecodableStore,
                deviceID: "d",
                service: StaticFeatureFlagsService()
            ).config == .empty
        )

        // 3. Unscoped service (v3 missing) refuses v1 fallback when a v2 cache exists.
        let blockedV1Store = InMemoryKeyValueStore()
        blockedV1Store.setValue(V2Envelope(endpointDigest: "https://example.test", config: legacyConfig), for: v2Key)
        blockedV1Store.setValue(legacyConfig, for: v1Key)
        #expect(
            FeatureFlagsState.hydrated(
                from: blockedV1Store,
                deviceID: "d",
                service: StaticFeatureFlagsService()
            ).config == .empty
        )
    }
}
