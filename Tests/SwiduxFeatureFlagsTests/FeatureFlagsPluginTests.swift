//
//  FeatureFlagsPluginTests.swift
//  SwiduxFeatureFlagsTests
//

import Foundation
import Observation
import Swidux
import SwiftUI
import Synchronization
import Testing

@testable import SwiduxFeatureFlags

@Suite("FeatureFlagsPlugin")
@MainActor
struct FeatureFlagsPluginTests {
    @Test("Repeated refreshes share the in-flight request", arguments: [RefreshPolicy.manual, .automatic])
    func refreshDoesNotOverlap(_ policy: RefreshPolicy) {
        let plugin = makePlugin(refreshPolicy: policy)
        var state = TestState()
        #expect(plugin.reduce(state: &state, action: .featureFlags(.refresh)) != nil)
        #expect(plugin.reduce(state: &state, action: .featureFlags(.refresh)) == nil)
        _ = plugin.reduce(state: &state, action: .featureFlags(.refreshFailed("offline")))
        #expect(plugin.reduce(state: &state, action: .featureFlags(.refresh)) != nil)
    }

    // MARK: - Test fixtures

    struct TestState: Sendable, Equatable {
        var featureFlags = FeatureFlagsState()
        var deviceID: String = "device-1"
        var userID: String? = nil
    }

    enum TestAction: Sendable, Equatable {
        case featureFlags(FeatureFlagsAction)
        case exposed(String, FlagValue)
        case unrelated
    }

    func makePlugin(
        service: any FeatureFlagsService = MockFeatureFlagsService(outcome: .success(.empty)),
        deviceIDKeyPath: KeyPath<TestState, String> = \.deviceID,
        userIDKeyPath: KeyPath<TestState, String?>? = nil,
        refreshPolicy: RefreshPolicy = .manual,
        keyValueStore: any KeyValueStore = InMemoryKeyValueStore(),
        onExposure: (@Sendable (String, FlagValue) -> Void)? = nil,
        fetchTimeout: Duration = .seconds(30),
        onExposureAction: (@Sendable (String, FlagValue) -> TestAction?)? = nil
    ) -> FeatureFlagsPlugin<TestState, TestAction> {
        FeatureFlagsPlugin(
            state: \.featureFlags,
            action: TestAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: service,
            deviceIDKeyPath: deviceIDKeyPath,
            userIDKeyPath: userIDKeyPath,
            refreshPolicy: refreshPolicy,
            keyValueStore: keyValueStore,
            onExposure: onExposure,
            fetchTimeout: fetchTimeout,
            onExposureAction: onExposureAction
        )
    }

    // MARK: - .refresh

    @Test(".refresh hits the service and dispatches refreshSucceeded")
    func refreshSuccess() async throws {
        let config = FeatureFlagsConfig(version: 1, flags: ["f": .boolean(rollout: 50)])
        let service = MockFeatureFlagsService(outcome: .success(config))
        let plugin = makePlugin(service: service)
        var state = TestState()

        let effect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        #expect(state.featureFlags.isFetching)

        var dispatched: [TestAction] = []
        try await effect?({ action in dispatched.append(action) })

        #expect(service.fetchCount == 1)
        #expect(dispatched.count == 1)
        guard case .featureFlags(.refreshSucceeded(let received, _)) = dispatched[0] else {
            Issue.record("expected refreshSucceeded")
            return
        }
        #expect(received == config)
    }

    @Test(".refresh dispatches refreshFailed on service error")
    func refreshFailure() async throws {
        let service = MockFeatureFlagsService(outcome: .failure(URLError(.notConnectedToInternet)))
        let plugin = makePlugin(service: service)
        var state = TestState()

        let effect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        var dispatched: [TestAction] = []
        try await effect?({ action in dispatched.append(action) })

        #expect(dispatched.count == 1)
        guard case .featureFlags(.refreshFailed) = dispatched[0] else {
            Issue.record("expected refreshFailed")
            return
        }
    }

    @Test(".refreshSucceeded updates state with new config and clears isFetching")
    func refreshSucceededUpdatesState() {
        let plugin = makePlugin()
        var state = TestState()
        state.featureFlags.isFetching = true
        let config = FeatureFlagsConfig(version: 1, flags: ["x": .boolean(rollout: 100)])
        let now = Date()

        _ = plugin.reduce(
            state: &state,
            action: .featureFlags(.refreshSucceeded(config, fetchedAt: now))
        )

        #expect(state.featureFlags.config == config)
        #expect(state.featureFlags.lastFetchedAt == now)
        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError == nil)
    }

    @Test(".refreshFailed records error message and clears isFetching")
    func refreshFailedUpdatesState() {
        let plugin = makePlugin()
        var state = TestState()
        state.featureFlags.isFetching = true

        _ = plugin.reduce(state: &state, action: .featureFlags(.refreshFailed("boom")))

        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError == "boom")
    }

    @Test("automatic policy debounces refresh inside minInterval")
    func automaticDebounce() async throws {
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(service: service, refreshPolicy: .automatic(minInterval: 300))
        var state = TestState()
        state.featureFlags.lastFetchedAt = Date()

        let effect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        try await effect?({ _ in })

        #expect(service.fetchCount == 0)
    }

    @Test("automatic policy refreshes when lastFetchedAt is in the future (clock skew)")
    func automaticRefreshesOnClockSkew() async throws {
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(service: service, refreshPolicy: .automatic(minInterval: 300))
        var state = TestState()
        // A wall clock rolled backward leaves lastFetchedAt in the future;
        // that must count as expired, not starve refreshes for the skew.
        state.featureFlags.lastFetchedAt = Date(timeIntervalSinceNow: 3600)

        let effect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        try await effect?({ _ in })

        #expect(service.fetchCount == 1)
    }

    @Test("a service that never returns can't latch isFetching for the session")
    func hungServiceDoesNotLatchIsFetching() async throws {
        let plugin = makePlugin(service: HangingFeatureFlagsService(), fetchTimeout: .milliseconds(50))
        var state = TestState()

        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        var dispatched: [TestAction] = []
        Task { try? await effect { dispatched.append($0) } }
        var waited = Duration.zero
        while dispatched.isEmpty, waited < .seconds(2) {
            try await Task.sleep(for: .milliseconds(5))
            waited += .milliseconds(5)
        }

        guard case .featureFlags(let failure)? = dispatched.first, case .refreshFailed = failure else {
            Issue.record("expected refreshFailed once the fetch timed out, got \(dispatched)")
            return
        }
        _ = plugin.reduce(state: &state, action: .featureFlags(failure))
        #expect(!state.featureFlags.isFetching)
        #expect(plugin.reduce(state: &state, action: .featureFlags(.refresh)) != nil)
    }

    @Test("cancelling the refresh effect reports a failure even if the service ignores it")
    func cancelledRefreshOfHungServiceReportsFailure() async throws {
        let plugin = makePlugin(service: HangingFeatureFlagsService(), fetchTimeout: .seconds(30))
        var state = TestState()

        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        var dispatched: [TestAction] = []
        let running = Task { try? await effect { dispatched.append($0) } }
        try await Task.sleep(for: .milliseconds(20))
        running.cancel()
        var waited = Duration.zero
        while dispatched.isEmpty, waited < .seconds(2) {
            try await Task.sleep(for: .milliseconds(5))
            waited += .milliseconds(5)
        }

        guard case .featureFlags(.refreshFailed)? = dispatched.first else {
            Issue.record("expected refreshFailed after cancellation, got \(dispatched)")
            return
        }
    }

    @Test("manual policy never debounces")
    func manualNeverDebounces() async throws {
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(service: service, refreshPolicy: .manual)
        var state = TestState()
        state.featureFlags.lastFetchedAt = Date()

        let effect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        try await effect?({ _ in })

        #expect(service.fetchCount == 1)
    }

    // MARK: - Overrides

    @Test("setLocalOverride writes into state")
    func setLocalOverride() {
        let plugin = makePlugin()
        var state = TestState()

        _ = plugin.reduce(
            state: &state,
            action: .featureFlags(.setLocalOverride(key: "k", value: .bool(true)))
        )

        #expect(state.featureFlags.localOverrides["k"] == .bool(true))
    }

    @Test("clearLocalOverride removes a single key")
    func clearLocalOverride() {
        let plugin = makePlugin()
        var state = TestState()
        state.featureFlags.localOverrides = ["a": .bool(true), "b": .int(1)]

        _ = plugin.reduce(state: &state, action: .featureFlags(.clearLocalOverride(key: "a")))

        #expect(state.featureFlags.localOverrides == ["b": .int(1)])
    }

    @Test("clearAllLocalOverrides empties the map")
    func clearAllLocalOverrides() {
        let plugin = makePlugin()
        var state = TestState()
        state.featureFlags.localOverrides = ["a": .bool(true)]

        _ = plugin.reduce(state: &state, action: .featureFlags(.clearAllLocalOverrides))

        #expect(state.featureFlags.localOverrides.isEmpty)
    }

    // MARK: - Exposure

    @Test("recordExposure records the value and fires onExposure once")
    func recordExposureFiresOnce() async throws {
        let counter = ExposureCounter()
        let plugin = makePlugin(onExposure: { key, value in
            Task { @MainActor in counter.record(key: key, value: value) }
        })
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .boolean(rollout: 100)]
        )

        let effect1 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        try await effect1?({ _ in })
        await Task.yield()

        #expect(state.featureFlags.exposedValues["k"] != nil)
        #expect(counter.count == 1)

        let effect2 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        try await effect2?({ _ in })
        await Task.yield()

        #expect(counter.count == 1)
    }

    // MARK: - Identity resolution (userIDKeyPath)

    @Test("afterReduce resolves deviceID and userIDKeyPath into state for default bucketing")
    func userIDKeyPathResolution() {
        let plugin = makePlugin(userIDKeyPath: \.userID)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .boolean(rollout: 50)]
        )

        // Signed out: bucketing falls back to the resolved device ID.
        plugin.afterReduce(state: &state, action: .unrelated)
        #expect(state.featureFlags.resolvedUserID == nil)
        #expect(state.featureFlags.resolvedDeviceID == "device-1")
        #expect(
            state.featureFlags.isEnabled(.init("k"))
                == (Bucketing.bucket(id: "device-1", flagKey: "k") < 5_000)
        )

        // Sign-in: the next dispatch resolves the user ID; default reads use it.
        state.userID = "user-1"
        plugin.afterReduce(state: &state, action: .unrelated)
        #expect(state.featureFlags.resolvedUserID == "user-1")
        #expect(
            state.featureFlags.isEnabled(.init("k"))
                == (Bucketing.bucket(id: "user-1", flagKey: "k") < 5_000)
        )

        // Sign-out clears it again.
        state.userID = nil
        plugin.afterReduce(state: &state, action: .unrelated)
        #expect(state.featureFlags.resolvedUserID == nil)
    }

    @Test("exposure records bucket by the same identity as default reads")
    func exposureUsesResolvedIdentity() async throws {
        let counter = ExposureCounter()
        let plugin = makePlugin(
            userIDKeyPath: \.userID,
            onExposure: { key, value in
                Task { @MainActor in counter.record(key: key, value: value) }
            }
        )
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .boolean(rollout: 50)]
        )
        state.userID = "user-1"
        plugin.afterReduce(state: &state, action: .unrelated)

        let effect = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        try await effect?({ _ in })
        await Task.yield()

        let expected = Bucketing.bucket(id: "user-1", flagKey: "k") < 5_000
        #expect(counter.records.first?.1 == .bool(expected))
    }

    @Test("recordExposure with a programmatically-built empty variant set does not trap")
    func recordExposureEmptyVariants() async throws {
        let counter = ExposureCounter()
        let plugin = makePlugin(onExposure: { key, value in
            Task { @MainActor in counter.record(key: key, value: value) }
        })
        var state = TestState()
        // Bypasses decode validation — built in code, not from the wire.
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .variant(variants: [])]
        )

        let flag = VariantFlag<Checkout>("k", default: .control)
        let effect = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: flag)))
        try await effect?({ _ in })
        await Task.yield()

        #expect(counter.count == 0)
    }

    @Test("recordExposure for unknown key does not fire callback")
    func recordExposureUnknownKey() async throws {
        let counter = ExposureCounter()
        let plugin = makePlugin(onExposure: { key, value in
            Task { @MainActor in counter.record(key: key, value: value) }
        })
        var state = TestState()

        let effect = plugin.reduce(
            state: &state,
            action: .featureFlags(.recordExposure(of: BoolFlag("nope")))
        )
        try await effect?({ _ in })
        await Task.yield()

        #expect(counter.count == 0)
        #expect(state.featureFlags.exposedValues["nope"] == nil)
    }

    // MARK: - Exposure matches the read

    enum Checkout: String { case control, treatment }

    /// Records exposures synchronously so assertions need no yield.
    private func exposurePlugin(
        _ log: ExposureLog,
        userIDKeyPath: KeyPath<TestState, String?>? = nil
    ) -> FeatureFlagsPlugin<TestState, TestAction> {
        makePlugin(userIDKeyPath: userIDKeyPath, onExposure: { key, value in log.append(key, value) })
    }

    private func record(
        _ action: FeatureFlagsAction,
        with plugin: FeatureFlagsPlugin<TestState, TestAction>,
        in state: inout TestState
    ) async throws {
        try await plugin.reduce(state: &state, action: .featureFlags(action))?({ _ in })
    }

    /// First ID in `candidates` whose bucket for `key` lands on the other side
    /// of `threshold` from `id`'s.
    private func idOnOtherSide(of id: String, key: String, threshold: Int = 5_000) -> String {
        let side = Bucketing.bucket(id: id, flagKey: key) < threshold
        let other = (0..<1_000).map { "other-\($0)" }
            .first { (Bucketing.bucket(id: $0, flagKey: key) < threshold) != side }
        guard let other else {
            Issue.record("no candidate ID buckets on the other side of \(threshold) for \(key)")
            return id
        }
        return other
    }

    @Test("a remote variant the app can't parse renders the default and records no exposure")
    func unparseableVariantRecordsNoExposure() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["checkout": .variant(variants: [.init(value: "v3", weight: 100)])]
        )
        let flag = VariantFlag<Checkout>("checkout", default: .control)

        #expect(state.featureFlags.variant(of: flag) == .control)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        #expect(log.all.isEmpty)
    }

    @Test("an override the read ignores is not what the exposure records")
    func wrongTypedOverrideRecordsRenderedValue() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .boolean(rollout: 100)]
        )
        state.featureFlags.localOverrides = ["k": .string("off")]

        #expect(state.featureFlags.isEnabled(BoolFlag("k")))
        try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)

        #expect(log.all.map(\.value) == [.bool(true)])
    }

    @Test("a parseable variant override is recorded as shown")
    func variantOverrideRecorded() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["checkout": .variant(variants: [.init(value: "control", weight: 100)])]
        )
        state.featureFlags.localOverrides = ["checkout": .string("treatment")]
        let flag = VariantFlag<Checkout>("checkout", default: .control)

        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        #expect(log.all.map(\.value) == [.string("treatment")])
    }

    @Test("an exposure buckets by the same explicit bucketingID as the read")
    func exposureHonorsExplicitBucketingID() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        plugin.afterReduce(state: &state, action: .unrelated)
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .boolean(rollout: 50)]
        )
        let team = idOnOtherSide(of: "device-1", key: "k")
        let shown = state.featureFlags.isEnabled(BoolFlag("k"), bucketingID: team)

        try await record(.recordExposure(of: BoolFlag("k"), bucketingID: team), with: plugin, in: &state)

        #expect(shown != state.featureFlags.isEnabled(BoolFlag("k")))
        #expect(log.all.map(\.value) == [.bool(shown)])
    }

    // MARK: - Exposure dedupe

    @Test("a reassignment at sign-in records the new variant")
    func reassignmentAtSignInReRecords() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log, userIDKeyPath: \.userID)
        var state = TestState()
        plugin.afterReduce(state: &state, action: .unrelated)
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: [
                "checkout": .variant(variants: [
                    .init(value: "control", weight: 50), .init(value: "treatment", weight: 50),
                ])
            ]
        )
        let flag = VariantFlag<Checkout>("checkout", default: .control)

        let before = state.featureFlags.variant(of: flag)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)
        state.userID = idOnOtherSide(of: "device-1", key: "checkout")
        plugin.afterReduce(state: &state, action: .unrelated)
        let after = state.featureFlags.variant(of: flag)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        #expect(before != after)
        #expect(log.all.map(\.value) == [.string(before.rawValue), .string(after.rawValue)])
    }

    @Test("a config change that flips the rendered value records it once")
    func configChangeReRecords() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 0)])

        try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)
        let ramped = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])
        _ = plugin.reduce(state: &state, action: .featureFlags(.refreshSucceeded(ramped, fetchedAt: Date())))
        try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)
        try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)

        #expect(log.all.map(\.value) == [.bool(false), .bool(true)])
    }

    @Test("alternating identities record each rendered value once per session")
    func alternatingIdentitiesRecordEachValueOnce() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 50)])
        let account = idOnOtherSide(of: "device-1", key: "k")
        plugin.afterReduce(state: &state, action: .unrelated)

        // One view buckets by account, another by the default identity; both
        // re-appear several times in a session.
        for _ in 0..<3 {
            try await record(.recordExposure(of: BoolFlag("k"), bucketingID: account), with: plugin, in: &state)
            try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)
        }

        #expect(log.all.count == 2, "recorded \(log.all.map(\.value))")
        #expect(Set(log.all.map(\.value)) == [.bool(true), .bool(false)])
    }

    @Test("toggling a QA override back and forth records each value once")
    func toggledOverrideRecordsEachValueOnce() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log)
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 0)])

        for _ in 0..<3 {
            _ = plugin.reduce(state: &state, action: .featureFlags(.setLocalOverride(key: "k", value: .bool(true))))
            try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)
            _ = plugin.reduce(state: &state, action: .featureFlags(.clearLocalOverride(key: "k")))
            try await record(.recordExposure(of: BoolFlag("k")), with: plugin, in: &state)
        }

        #expect(log.all.map(\.value) == [.bool(true), .bool(false)])
    }

    private func idOnSameSide(
        of id: String,
        key: String,
        excluding excluded: Set<String> = [],
        threshold: Int = 5_000
    ) -> String {
        let side = Bucketing.bucket(id: id, flagKey: key) < threshold
        let match = (0..<1_000).map { "same-\($0)" }
            .first { !excluded.contains($0) && (Bucketing.bucket(id: $0, flagKey: key) < threshold) == side }
        guard let match else {
            Issue.record("no candidate ID buckets on the same side of \(threshold) for \(key)")
            return id
        }
        return match
    }

    @Test("sign-in and account switching record exposure per identity even in the same arm")
    func signInAndAccountSwitchRecordSameArmPerIdentity() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log, userIDKeyPath: \.userID)
        var state = TestState()
        plugin.afterReduce(state: &state, action: .unrelated)
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: [
                "checkout": .variant(variants: [
                    .init(value: "control", weight: 50),
                    .init(value: "treatment", weight: 50),
                ])
            ]
        )
        let flag = VariantFlag<Checkout>("checkout", default: .control)
        let arm = state.featureFlags.variant(of: flag)
        let userA = idOnSameSide(of: "device-1", key: "checkout")
        let userB = idOnSameSide(of: "device-1", key: "checkout", excluding: [userA])

        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        state.userID = userA
        plugin.afterReduce(state: &state, action: .unrelated)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        state.userID = userB
        plugin.afterReduce(state: &state, action: .unrelated)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        // Switching back to already-exposed identities must not re-fire.
        state.userID = userA
        plugin.afterReduce(state: &state, action: .unrelated)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        state.userID = nil
        plugin.afterReduce(state: &state, action: .unrelated)
        try await record(.recordExposure(of: flag), with: plugin, in: &state)

        #expect(log.all.count == 3)
        #expect(log.all.map(\.value) == Array(repeating: .string(arm.rawValue), count: 3))
    }

    @Test("ValueFlag exposures record once per identity and re-record on sign-in")
    func valueFlagExposuresRecordOncePerIdentity() async throws {
        let log = ExposureLog()
        let plugin = exposurePlugin(log, userIDKeyPath: \.userID)
        var state = TestState()
        plugin.afterReduce(state: &state, action: .unrelated)
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: [
                "enabled": .value(.bool(true)),
                "limit": .value(.int(5)),
                "ratio": .value(.double(1.5)),
                "label": .value(.string("v1")),
            ]
        )

        let boolFlag = ValueFlag<Bool>("enabled", default: false)
        let intFlag = ValueFlag<Int>("limit", default: 0)
        let doubleFlag = ValueFlag<Double>("ratio", default: 0.0)
        let stringFlag = ValueFlag<String>("label", default: "")

        try await record(.recordExposure(of: boolFlag), with: plugin, in: &state)
        try await record(.recordExposure(of: boolFlag), with: plugin, in: &state)
        try await record(.recordExposure(of: intFlag), with: plugin, in: &state)
        try await record(.recordExposure(of: doubleFlag), with: plugin, in: &state)
        try await record(.recordExposure(of: stringFlag), with: plugin, in: &state)
        #expect(log.all.count == 4)

        state.userID = "user-1"
        plugin.afterReduce(state: &state, action: .unrelated)
        try await record(.recordExposure(of: stringFlag), with: plugin, in: &state)
        #expect(log.all.count == 5)
    }

    // MARK: - onExposureAction

    @Test("recordExposure returns nil effect when neither onExposure nor onExposureAction is configured")
    func recordExposureWithoutCallbacksReturnsNilEffect() {
        let plugin = makePlugin()
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])

        let effect = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))

        #expect(effect == nil)
        #expect(state.featureFlags.exposedValues["k"] == [.bool(true)])
    }

    @Test("onExposureAction dispatches returned action once per (bucketingID, key, value)")
    func onExposureActionDispatchesOnceAndDedupes() async throws {
        let plugin = makePlugin(onExposureAction: { key, value in .exposed(key, value) })
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])

        let effect1 = try #require(
            plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        )
        var dispatched: [TestAction] = []
        try await effect1 { dispatched.append($0) }

        #expect(dispatched == [.exposed("k", .bool(true))])

        let effect2 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        #expect(effect2 == nil)
    }

    @Test("onExposureAction returning nil dispatches nothing while recording exposure")
    func onExposureActionNilSuppressesDispatchAndStillDedupes() async throws {
        let builderCalls = AtomicCounter()
        let plugin = makePlugin(onExposureAction: { _, _ in
            builderCalls.increment()
            return nil
        })
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])

        let effect1 = try #require(
            plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        )
        var dispatched: [TestAction] = []
        try await effect1 { dispatched.append($0) }

        #expect(dispatched.isEmpty)
        #expect(builderCalls.value == 1)
        #expect(state.featureFlags.exposedValues["k"] == [.bool(true)])

        let effect2 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        #expect(effect2 == nil)
        #expect(builderCalls.value == 1)
    }

    @Test("onExposure and onExposureAction both fire when both are provided")
    func onExposureAndOnExposureActionBothFire() async throws {
        let log = ExposureLog()
        let plugin = makePlugin(
            onExposure: { key, value in log.append(key, value) },
            onExposureAction: { key, value in .exposed(key, value) }
        )
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .value(.string("hello"))])

        let effect = try #require(
            plugin.reduce(
                state: &state,
                action: .featureFlags(.recordExposure(of: ValueFlag<String>("k", default: "")))
            )
        )
        var dispatched: [TestAction] = []
        try await effect { dispatched.append($0) }

        #expect(log.all.count == 1)
        #expect(log.all.first?.key == "k")
        #expect(log.all.first?.value == .string("hello"))
        #expect(dispatched == [.exposed("k", .string("hello"))])
    }

    @Test("onExposureAction re-fires on identity switch in same arm and skips switching back")
    func onExposureActionFollowsIdentitySwitches() async throws {
        let plugin = makePlugin(
            userIDKeyPath: \.userID,
            onExposureAction: { key, value in .exposed(key, value) }
        )
        var state = TestState()
        plugin.afterReduce(state: &state, action: .unrelated)
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: [
                "checkout": .variant(variants: [
                    .init(value: "control", weight: 50),
                    .init(value: "treatment", weight: 50),
                ])
            ]
        )
        let flag = VariantFlag<Checkout>("checkout", default: .control)
        let arm = state.featureFlags.variant(of: flag)
        let userA = idOnSameSide(of: "device-1", key: "checkout")

        var dispatched: [TestAction] = []
        let eff1 = try #require(plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: flag))))
        try await eff1 { dispatched.append($0) }

        state.userID = userA
        plugin.afterReduce(state: &state, action: .unrelated)
        let eff2 = try #require(plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: flag))))
        try await eff2 { dispatched.append($0) }

        // Returning to device-1 must not re-fire.
        state.userID = nil
        plugin.afterReduce(state: &state, action: .unrelated)
        let eff3 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: flag)))
        #expect(eff3 == nil)

        #expect(
            dispatched == [
                .exposed("checkout", .string(arm.rawValue)),
                .exposed("checkout", .string(arm.rawValue)),
            ]
        )
    }

    @Test("cancelling exposure effect before execution suppresses onExposureAction")
    func cancelledExposureEffectSuppressesAction() async throws {
        let plugin = makePlugin(onExposureAction: { key, value in .exposed(key, value) })
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])

        let effect = try #require(
            plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        )
        let dispatched = ActionRecorder<TestAction>()
        let gate = AsyncStream<Void>.makeStream()
        let task = Task { @concurrent in
            for await _ in gate.stream { break }
            try await effect { action in
                dispatched.append(action)
            }
        }
        task.cancel()
        gate.continuation.finish()
        _ = await task.result

        #expect(dispatched.all.isEmpty)
    }

    @Test("onExposureAction dispatches through live Store without cycle and respects opt-out gate")
    func onExposureActionThroughStoreRespectsOptOut() async throws {
        let config = FeatureFlagsConfig(
            version: 1,
            flags: [
                "flag_a": .boolean(rollout: 100),
                "flag_b": .boolean(rollout: 100),
            ]
        )
        let plugin = FeatureFlagsPlugin<ConsentExposureRoot, ConsentExposureAction>(
            state: \.featureFlags,
            action: ConsentExposureAction.featureFlags,
            extractAction: {
                if case .featureFlags(let action) = $0 { return action }
                return nil
            },
            service: StaticFeatureFlagsService(config: config),
            deviceIDKeyPath: \.deviceID,
            userIDKeyPath: \.userID,
            keyValueStore: InMemoryKeyValueStore(),
            onExposureAction: { key, value in
                .trackExposure(key, value)
            }
        )
        let plugins = PluginHost<ConsentExposureRoot, ConsentExposureAction>()
        plugins.register(plugin)

        let store = TestStore(
            initialState: ConsentExposureRoot(
                featureFlags: FeatureFlagsState(config: config, resolvedDeviceID: "device-1")
            ),
            reducer: { state, action in
                switch action {
                case .featureFlags:
                    return nil
                case .trackExposure(let key, let value):
                    guard !state.isAnalyticsOptedOut else { return nil }
                    state.trackedExposures.append("\(key)=\(value)")
                    return nil
                case .setAnalyticsOptedOut(let optedOut):
                    state.isAnalyticsOptedOut = optedOut
                    return nil
                case .setUserID(let userID):
                    state.userID = userID
                    return nil
                }
            },
            plugins: plugins
        )

        // Opted in: exposure forwards through Store and records trackedExposures.
        try store.send(.featureFlags(.recordExposure(of: BoolFlag("flag_a")))) {
            $0.featureFlags.exposedValues["flag_a"] = [.bool(true)]
        }
        try await store.receive(.trackExposure("flag_a", .bool(true))) {
            $0.trackedExposures = ["flag_a=bool(true)"]
        }

        // Opted out: exposure still records in FeatureFlagsState and dispatches the action,
        // and the store-side consent gate drops tracking.
        try store.send(.setAnalyticsOptedOut(true)) {
            $0.isAnalyticsOptedOut = true
        }
        try store.send(.featureFlags(.recordExposure(of: BoolFlag("flag_b")))) {
            $0.featureFlags.exposedValues["flag_b"] = [.bool(true)]
        }
        try await store.receive(.trackExposure("flag_b", .bool(true)))
        #expect(store.state.trackedExposures == ["flag_a=bool(true)"])

        // Re-opting in and switching userID dispatches exposure for the new identity.
        try store.send(.setAnalyticsOptedOut(false)) {
            $0.isAnalyticsOptedOut = false
        }
        try store.send(.setUserID("user-1")) {
            $0.userID = "user-1"
            $0.featureFlags.resolvedUserID = "user-1"
        }
        try store.send(.featureFlags(.recordExposure(of: BoolFlag("flag_b"))))
        try await store.receive(.trackExposure("flag_b", .bool(true))) {
            $0.trackedExposures = ["flag_a=bool(true)", "flag_b=bool(true)"]
        }

        try await store.finish()
    }

    @Test("redundant refreshSucceeded skips KeyValueStore write when config is unchanged")
    func redundantRefreshSucceededSkipsWrite() async throws {
        let kv = CountingKeyValueStore()
        let plugin = makePlugin(keyValueStore: kv)
        var state = TestState()
        let config = FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 50)])
        let t1 = Date(timeIntervalSince1970: 100)
        let t2 = Date(timeIntervalSince1970: 200)
        let t3 = Date(timeIntervalSince1970: 300)

        let eff1 = plugin.reduce(
            state: &state,
            action: .featureFlags(.refreshSucceeded(config, fetchedAt: t1))
        )
        try await eff1?({ _ in })
        #expect(kv.writeCount == 1)

        let eff2 = plugin.reduce(
            state: &state,
            action: .featureFlags(.refreshSucceeded(config, fetchedAt: t2))
        )
        #expect(eff2 == nil)
        #expect(kv.writeCount == 1)
        #expect(state.featureFlags.lastFetchedAt == t2)

        let updated = FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 100)])
        let eff3 = plugin.reduce(
            state: &state,
            action: .featureFlags(.refreshSucceeded(updated, fetchedAt: t3))
        )
        try await eff3?({ _ in })
        #expect(kv.writeCount == 2)
        #expect(kv.value(.featureFlagsConfig) == updated)
    }

    @Test("refreshSucceeded refuses to persist non-finite Double configs")
    func nonFiniteDoubleConfigIsNotPersisted() async throws {
        let kv = CountingKeyValueStore()
        let plugin = makePlugin(keyValueStore: kv)
        var state = TestState()
        let badConfigs = [
            FeatureFlagsConfig(version: 1, flags: ["bad": .value(.double(.nan))]),
            FeatureFlagsConfig(version: 1, flags: ["bad": .value(.double(.infinity))]),
        ]

        for bad in badConfigs {
            let effect = plugin.reduce(
                state: &state,
                action: .featureFlags(.refreshSucceeded(bad, fetchedAt: Date()))
            )
            #expect(effect == nil)
        }
        await plugin.flush()
        #expect(kv.writeCount == 0)
        #expect(!kv.contains(.featureFlagsConfig))
    }

    @Test("concurrent refreshSucceeded writes serialize so the newest config wins")
    func concurrentRefreshSucceededSerializesWrites() async throws {
        let kv = SlowFirstFeatureFlagsStore()
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                guard case .featureFlags(let a) = $0 else { return nil }
                return a
            },
            service: MockFeatureFlagsService(outcome: .success(.empty)),
            deviceIDKeyPath: \.deviceID,
            userIDKeyPath: \.userID,
            refreshPolicy: .manual,
            keyValueStore: kv
        )
        let host = PluginHost<ExposureModifierRoot, ExposureModifierAction>()
        host.register(plugin)
        let store = Store(initialState: ExposureModifierRoot(), reducer: { _, _ in nil }, plugins: host)
        defer { store.cancelEffects() }

        let older = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 10)])
        let newer = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 90)])

        store.send(.featureFlags(.refreshSucceeded(older, fetchedAt: Date(timeIntervalSince1970: 1))))
        store.send(.featureFlags(.refreshSucceeded(newer, fetchedAt: Date(timeIntervalSince1970: 2))))
        await store.flush()

        #expect(kv.value(.featureFlagsConfig) == newer)
    }

    @Test(
        "non-positive fetchTimeout runs fetch directly without immediate timeout",
        arguments: [Duration.zero, .seconds(-1)]
    )
    func nonPositiveTimeoutFetchesDirectly(_ timeout: Duration) async throws {
        let config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])
        let plugin = makePlugin(
            service: DelayedFeatureFlagsService(delay: .milliseconds(20), config: config),
            fetchTimeout: timeout
        )
        var state = TestState()

        let actions = try await {
            var collected: [TestAction] = []
            try await plugin.reduce(state: &state, action: .featureFlags(.refresh))? { collected.append($0) }
            return collected
        }()

        guard case .featureFlags(.refreshSucceeded(let received, _))? = actions.first else {
            Issue.record("expected refreshSucceeded, got \(actions)")
            return
        }
        #expect(received == config)
    }

    @Test("recordsExposure modifier overloads compile and ExposureModifier observes evaluation inputs")
    func exposureModifierOverloadsAndTriggerObservation() async {
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                guard case .featureFlags(let a) = $0 else { return nil }
                return a
            },
            service: MockFeatureFlagsService(outcome: .success(.empty)),
            deviceIDKeyPath: \.deviceID,
            userIDKeyPath: \.userID,
            refreshPolicy: .manual,
            keyValueStore: InMemoryKeyValueStore()
        )
        let host = PluginHost<ExposureModifierRoot, ExposureModifierAction>()
        host.register(plugin)
        let store = Store(
            initialState: ExposureModifierRoot(),
            reducer: { state, action in
                switch action {
                case .setUser(let id): state.userID = id
                case .setDevice(let id): state.deviceID = id
                case .bumpSibling: state.sibling += 1
                case .featureFlags: break
                }
                return nil
            },
            plugins: host
        )
        defer { store.cancelEffects() }

        let lift = ExposureModifierAction.featureFlags
        _ = Text("v")
            .recordsExposure(
                of: VariantFlag<Checkout>("c", default: .control),
                store: store,
                action: lift
            )
            .recordsExposure(of: BoolFlag("b"), store: store, action: lift)
            .recordsExposure(of: ValueFlag<Bool>("vb", default: false), store: store, action: lift)
            .recordsExposure(of: ValueFlag<Int>("vi", default: 0), store: store, action: lift)
            .recordsExposure(of: ValueFlag<Double>("vd", default: 0), store: store, action: lift)
            .recordsExposure(of: ValueFlag<String>("vs", default: ""), store: store, action: lift)

        // Sync initial `resolvedDeviceID` before observing so the next sibling mutation
        // truly changes only the unrelated sibling property.
        store.send(.bumpSibling)

        // Mutating an unrelated sibling property does not invalidate ExposureModifier's observation.
        let siblingFired = ObservationFlag()
        withObservationTracking {
            _ = ExposureModifier.trigger(for: store, bucketingID: nil)
        } onChange: {
            siblingFired.mark()
        }
        store.send(.bumpSibling)
        await Task.yield()
        #expect(!siblingFired.fired)

        // Each evaluation-relevant field invalidates observation and changes the trigger.
        let beforeConfig = ExposureModifier.trigger(for: store, bucketingID: nil)
        let configFired = ObservationFlag()
        withObservationTracking {
            _ = ExposureModifier.trigger(for: store, bucketingID: nil)
        } onChange: {
            configFired.mark()
        }
        let nextConfig = FeatureFlagsConfig(version: 1, flags: ["b": .boolean(rollout: 100)])
        store.send(.featureFlags(.refreshSucceeded(nextConfig, fetchedAt: Date())))
        await Task.yield()
        #expect(configFired.fired)
        #expect(ExposureModifier.trigger(for: store, bucketingID: nil) != beforeConfig)

        let beforeOverride = ExposureModifier.trigger(for: store, bucketingID: nil)
        store.send(.featureFlags(.setLocalOverride(key: "b", value: .bool(false))))
        #expect(ExposureModifier.trigger(for: store, bucketingID: nil) != beforeOverride)

        let beforeUser = ExposureModifier.trigger(for: store, bucketingID: nil)
        store.send(.setUser("user-42"))
        #expect(ExposureModifier.trigger(for: store, bucketingID: nil) != beforeUser)

        let beforeDevice = ExposureModifier.trigger(for: store, bucketingID: nil)
        store.send(.setDevice("device-42"))
        #expect(ExposureModifier.trigger(for: store, bucketingID: nil) != beforeDevice)

        #expect(
            ExposureModifier.trigger(for: store, bucketingID: "team-a")
                != ExposureModifier.trigger(for: store, bucketingID: "team-b")
        )
    }

    @Test("non-finite Double local override is ignored cleanly")
    func nonFiniteOverrideIgnored() {
        let plugin = makePlugin()
        var state = TestState()
        _ = plugin.reduce(
            state: &state,
            action: .featureFlags(.setLocalOverride(key: "bad", value: .double(.nan)))
        )
        _ = plugin.reduce(
            state: &state,
            action: .featureFlags(.setLocalOverride(key: "bad2", value: .double(.infinity)))
        )
        #expect(state.featureFlags.localOverrides.isEmpty)
    }

    @Test("HTTPFeatureFlagsService persists endpoint-scoped v2 cache via plugin")
    func httpServicePersistsV2Cache() async throws {
        let kv = InMemoryKeyValueStore()
        let endpoint = URL(static: "https://flags.example.test/config.json")
        let plugin = FeatureFlagsPlugin<TestState, TestAction>(
            state: \.featureFlags,
            action: TestAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: HTTPFeatureFlagsService(url: endpoint),
            deviceIDKeyPath: \.deviceID,
            refreshPolicy: .manual,
            keyValueStore: kv
        )
        var state = TestState()
        let updated = FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 100)])
        let effect = plugin.reduce(
            state: &state,
            action: .featureFlags(.refreshSucceeded(updated, fetchedAt: Date()))
        )
        try await effect? { _ in }

        let hydrated = FeatureFlagsState.hydrated(
            from: kv,
            deviceID: "d",
            endpoint: endpoint
        )
        #expect(hydrated.config == updated)
        #expect(kv.value(.featureFlagsConfig) == nil)
    }

    @Test("scoped ExposureTrigger ignores unrelated flags and direct state overloads compile")
    func scopedExposureTriggerAndDirectOverloads() {
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                guard case .featureFlags(let a) = $0 else { return nil }
                return a
            },
            service: MockFeatureFlagsService(outcome: .success(.empty)),
            deviceIDKeyPath: \.deviceID,
            userIDKeyPath: \.userID,
            refreshPolicy: .manual,
            keyValueStore: InMemoryKeyValueStore()
        )
        let host = PluginHost<ExposureModifierRoot, ExposureModifierAction>()
        host.register(plugin)
        let store = Store(initialState: ExposureModifierRoot(), reducer: { _, _ in nil }, plugins: host)
        defer { store.cancelEffects() }

        let lift = ExposureModifierAction.featureFlags
        _ = Text("direct")
            .recordsExposure(
                of: VariantFlag<Checkout>("c", default: .control),
                store: store,
                state: \.featureFlags,
                action: lift
            )
            .recordsExposure(of: BoolFlag("target"), store: store, state: \.featureFlags, action: lift)
            .recordsExposure(
                of: ValueFlag<Bool>("vb", default: false),
                store: store,
                state: \.featureFlags,
                action: lift
            )
            .recordsExposure(of: ValueFlag<Int>("vi", default: 0), store: store, state: \.featureFlags, action: lift)
            .recordsExposure(of: ValueFlag<Double>("vd", default: 0), store: store, state: \.featureFlags, action: lift)
            .recordsExposure(
                of: ValueFlag<String>("vs", default: ""),
                store: store,
                state: \.featureFlags,
                action: lift
            )

        // Sync `resolvedDeviceID` before sampling the baseline trigger so
        // only flag config changes are under test below.
        store.send(.bumpSibling)

        let before = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "target",
            usesBucketing: true,
            bucketingID: nil
        )
        // Updating an unrelated flag leaves the scoped trigger equal.
        let otherConfig = FeatureFlagsConfig(version: 1, flags: ["other": .boolean(rollout: 100)])
        store.send(.featureFlags(.refreshSucceeded(otherConfig, fetchedAt: Date())))
        let afterOther = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "target",
            usesBucketing: true,
            bucketingID: nil
        )
        #expect(afterOther == before)

        // Updating the scoped flag changes the trigger.
        let targetConfig = FeatureFlagsConfig(
            version: 1,
            flags: ["other": .boolean(rollout: 100), "target": .boolean(rollout: 50)]
        )
        store.send(.featureFlags(.refreshSucceeded(targetConfig, fetchedAt: Date())))
        let afterTarget = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "target",
            usesBucketing: true,
            bucketingID: nil
        )
        #expect(afterTarget != before)
    }
}

@Swidux
nonisolated struct ExposureModifierRoot: Equatable, Sendable {
    @Slice var featureFlags: FeatureFlagsState = .init()
    var deviceID: String = "device-1"
    var userID: String? = nil
    var sibling: Int = 0
}

enum ExposureModifierAction: Sendable {
    case featureFlags(FeatureFlagsAction)
    case setUser(String?)
    case setDevice(String)
    case bumpSibling
}

@Swidux
private nonisolated struct ConsentExposureRoot: Equatable, Sendable {
    @Slice var featureFlags: FeatureFlagsState = .init()
    var deviceID: String = "device-1"
    var userID: String? = nil
    var isAnalyticsOptedOut: Bool = false
    var trackedExposures: [String] = []
}

private enum ConsentExposureAction: Sendable, Equatable {
    case featureFlags(FeatureFlagsAction)
    case trackExposure(String, FlagValue)
    case setAnalyticsOptedOut(Bool)
    case setUserID(String?)
}

private final class ObservationFlag: Sendable {
    private let flag = Mutex(false)
    var fired: Bool { flag.withLock { $0 } }
    func mark() { flag.withLock { $0 = true } }
}

private final class AtomicCounter: Sendable {
    private let storage = Mutex(0)
    var value: Int { storage.withLock { $0 } }
    func increment() { storage.withLock { $0 += 1 } }
}

private final class ActionRecorder<Action: Sendable>: Sendable {
    private let actions = Mutex<[Action]>([])
    var all: [Action] { actions.withLock { $0 } }
    func append(_ action: Action) { actions.withLock { $0.append(action) } }
}

private final class CountingKeyValueStore: KeyValueStore {
    private let backing = InMemoryKeyValueStore()
    private let writes = Mutex(0)
    var writeCount: Int { writes.withLock { $0 } }

    func value<Value>(_ key: KVKey<Value>) -> Value? { backing.value(key) }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        writes.withLock { $0 += 1 }
        return backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool { backing.removeValue(for: key) }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}

private final class SlowFirstFeatureFlagsStore: KeyValueStore {
    private let backing = InMemoryKeyValueStore()
    private let writes = Mutex(0)

    func value<Value>(_ key: KVKey<Value>) -> Value? { backing.value(key) }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        let index = writes.withLock { count in
            count += 1
            return count
        }
        if index == 1 { Thread.sleep(forTimeInterval: 0.15) }
        return backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool { backing.removeValue(for: key) }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}

private struct DelayedFeatureFlagsService: FeatureFlagsService {
    let delay: Duration
    let config: FeatureFlagsConfig

    func fetch() async throws -> FeatureFlagsConfig {
        try await Task.sleep(for: delay)
        return config
    }
}

/// Thread-safe exposure recorder; `onExposure` runs inside the effect.
final class ExposureLog: @unchecked Sendable {
    private let lock = NSLock()
    private var records: [(key: String, value: FlagValue)] = []

    var all: [(key: String, value: FlagValue)] { lock.withLock { records } }

    func append(_ key: String, _ value: FlagValue) {
        lock.withLock { records.append((key, value)) }
    }
}

// MARK: - Helpers

@MainActor
final class ExposureCounter {
    private(set) var count = 0
    private(set) var records: [(String, FlagValue)] = []
    func record(key: String, value: FlagValue) {
        count += 1
        records.append((key, value))
    }
}
