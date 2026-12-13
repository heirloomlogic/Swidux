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
        keyValueStore: any KeyValueStore = InMemoryKeyValueStore(),
        userIDKeyPath: KeyPath<TestState, String?>? = nil,
        refreshPolicy: RefreshPolicy = .manual,
        fetchTimeout: Duration = .seconds(30),
        onExposure: (@MainActor (TestState, String, FlagValue) -> TestAction?)? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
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
            keyValueStore: keyValueStore,
            userIDKeyPath: userIDKeyPath,
            refreshPolicy: refreshPolicy,
            fetchTimeout: fetchTimeout,
            onExposure: onExposure,
            now: now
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
        let now = Date(timeIntervalSince1970: 1_000)
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(
            service: service,
            refreshPolicy: .automatic(minInterval: .seconds(300)),
            now: { now }
        )
        var state = TestState()
        state.featureFlags.lastFetchedAt = now

        let effect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        try await effect?({ _ in })

        #expect(service.fetchCount == 0)
    }

    @Test("forceRefresh bypasses automatic debounce while respecting in-flight guard")
    func forceRefreshBypassesDebounce() async throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(
            service: service,
            refreshPolicy: .automatic(minInterval: .seconds(300)),
            now: { now }
        )
        var state = TestState()
        state.featureFlags.lastFetchedAt = now

        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.forceRefresh)))
        #expect(state.featureFlags.isFetching)
        #expect(plugin.reduce(state: &state, action: .featureFlags(.refresh)) == nil)

        var dispatched: [TestAction] = []
        try await effect({ dispatched.append($0) })

        #expect(service.fetchCount == 1)
        guard case .featureFlags(.refreshSucceeded(_, let fetchedAt))? = dispatched.first else {
            Issue.record("expected refreshSucceeded")
            return
        }
        #expect(fetchedAt == now)
    }

    @Test("automatic policy refreshes when lastFetchedAt is in the future (clock skew)")
    func automaticRefreshesOnClockSkew() async throws {
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(
            service: service,
            refreshPolicy: .automatic(minInterval: .seconds(300))
        )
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
        let service = HangingFeatureFlagsService()
        defer { service.release() }
        let plugin = makePlugin(service: service, fetchTimeout: .milliseconds(50))
        var state = TestState()

        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        var dispatched: [TestAction] = []
        let running = Task { try? await effect { dispatched.append($0) } }
        defer { running.cancel() }
        var waited = Duration.zero
        while dispatched.isEmpty, waited < .seconds(10) {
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

    @Test("cancelling the refresh effect dispatches refreshCancelled even if the service ignores it")
    func cancelledRefreshOfHungServiceDispatchesRefreshCancelled() async throws {
        let service = HangingFeatureFlagsService()
        defer { service.release() }
        let plugin = makePlugin(service: service, fetchTimeout: .seconds(30))
        var state = TestState()

        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        var dispatched: [TestAction] = []
        let running = Task { try? await effect { dispatched.append($0) } }
        defer { running.cancel() }
        try #require(await service.waitUntilParked(timeout: .seconds(10)))
        running.cancel()
        var waited = Duration.zero
        while dispatched.isEmpty, waited < .seconds(10) {
            try await Task.sleep(for: .milliseconds(5))
            waited += .milliseconds(5)
        }

        guard case .featureFlags(.refreshCancelled)? = dispatched.first else {
            Issue.record("expected refreshCancelled after cancellation, got \(dispatched)")
            return
        }
        _ = plugin.reduce(state: &state, action: dispatched[0])
        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError == nil)
    }

    @Test("direct task cancellation after fetch completes emits refreshCancelled and clears isFetching")
    func directTaskCancelAfterFetchCompletesEmitsRefreshCancelled() async throws {
        let (ready, readyCont) = AsyncStream<Void>.makeStream()
        let taskBox = Mutex<Task<[TestAction], any Error>?>(nil)
        let fetchedConfig = FeatureFlagsConfig(version: 1, flags: ["flag": .boolean(rollout: 100)])
        let plugin = makePlugin(
            service: MockFeatureFlagsService(outcome: .success(fetchedConfig)),
            now: {
                taskBox.withLock { $0 }?.cancel()
                return Date(timeIntervalSince1970: 1_700_000_000)
            }
        )
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        #expect(state.featureFlags.isFetching == true)

        let refreshTask = Task {
            for await _ in ready { break }
            var dispatched: [TestAction] = []
            try await effect { dispatched.append($0) }
            return dispatched
        }
        taskBox.withLock { $0 = refreshTask }
        readyCont.yield()

        let dispatched = try await refreshTask.value
        #expect(dispatched == [.featureFlags(.refreshCancelled)])
        for action in dispatched {
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError == nil)
        #expect(state.featureFlags.config == .empty)
    }

    @Test("direct task cancellation during failure summary emits refreshCancelled without logging")
    func directTaskCancelDuringFailureSummaryEmitsRefreshCancelledWithoutLogging() async throws {
        struct CancellingError: LocalizedError {
            let cancelTask: @Sendable () -> Void
            var errorDescription: String? {
                cancelTask()
                return "network failed"
            }
        }
        struct ThrowingService: FeatureFlagsService {
            let error: CancellingError
            func fetch() async throws -> FeatureFlagsConfig { throw error }
        }
        let (ready, readyCont) = AsyncStream<Void>.makeStream()
        let taskBox = Mutex<Task<[TestAction], any Error>?>(nil)
        let plugin = makePlugin(
            service: ThrowingService(
                error: CancellingError(cancelTask: {
                    taskBox.withLock { $0 }?.cancel()
                })
            )
        )
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        #expect(state.featureFlags.isFetching == true)

        let refreshTask = Task {
            for await _ in ready { break }
            var dispatched: [TestAction] = []
            try await effect { dispatched.append($0) }
            return dispatched
        }
        taskBox.withLock { $0 = refreshTask }
        readyCont.yield()

        let dispatched = try await refreshTask.value
        #expect(dispatched == [.featureFlags(.refreshCancelled)])
        #expect(plugin.failureLog.lastLogged == nil)
        for action in dispatched {
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError == nil)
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
        let plugin = makePlugin(onExposure: { _, key, value in
            counter.record(key: key, value: value)
            return .exposed(key, value)
        })
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(
            version: 1,
            flags: ["k": .boolean(rollout: 100)]
        )

        let effect1 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        var dispatched: [TestAction] = []
        try await effect1?({ dispatched.append($0) })

        #expect(counter.count == 1)
        #expect(dispatched == [.exposed("k", .bool(true))])

        let effect2 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        #expect(effect2 == nil)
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
            onExposure: { _, key, value in
                counter.record(key: key, value: value)
                return .exposed(key, value)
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

        let expected = Bucketing.bucket(id: "user-1", flagKey: "k") < 5_000
        #expect(counter.records.first?.1 == .bool(expected))
    }

    @Test("recordExposure with a programmatically-built empty variant set does not trap")
    func recordExposureEmptyVariants() async throws {
        let counter = ExposureCounter()
        let plugin = makePlugin(onExposure: { _, key, value in
            counter.record(key: key, value: value)
            return .exposed(key, value)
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

        #expect(counter.count == 0)
    }

    @Test("recordExposure for unknown key does not fire callback")
    func recordExposureUnknownKey() async throws {
        let counter = ExposureCounter()
        let plugin = makePlugin(onExposure: { _, key, value in
            counter.record(key: key, value: value)
            return .exposed(key, value)
        })
        var state = TestState()

        let effect = plugin.reduce(
            state: &state,
            action: .featureFlags(.recordExposure(of: BoolFlag("nope")))
        )
        #expect(effect == nil)
        #expect(counter.count == 0)
    }

    // MARK: - Exposure matches the read

    enum Checkout: String { case control, treatment }

    /// Records exposures synchronously so assertions need no yield.
    private func exposurePlugin(
        _ log: ExposureLog,
        userIDKeyPath: KeyPath<TestState, String?>? = nil
    ) -> FeatureFlagsPlugin<TestState, TestAction> {
        makePlugin(
            userIDKeyPath: userIDKeyPath,
            onExposure: { _, key, value in
                log.append(key, value)
                return nil
            }
        )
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

    // MARK: - onExposure

    @Test("recordExposure returns nil effect when onExposure is nil and still dedupes")
    func recordExposureWithoutCallbackReturnsNilEffect() {
        let plugin = makePlugin()
        var state = TestState()
        state.featureFlags.config = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 100)])

        let effect = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        #expect(effect == nil)
    }

    @Test("onExposure dispatches returned action once per (bucketingID, key, value)")
    func onExposureDispatchesOnceAndDedupes() async throws {
        let plugin = makePlugin(onExposure: { _, key, value in .exposed(key, value) })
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

    @Test("onExposure returning nil dispatches nothing while recording exposure")
    func onExposureNilSuppressesDispatchAndStillDedupes() async throws {
        let builderCalls = AtomicCounter()
        let plugin = makePlugin(onExposure: { _, _, _ in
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

        let effect2 = plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("k"))))
        #expect(effect2 == nil)
        #expect(builderCalls.value == 1)
    }

    @Test("onExposure re-fires on identity switch in same arm and skips switching back")
    func onExposureFollowsIdentitySwitches() async throws {
        let plugin = makePlugin(
            userIDKeyPath: \.userID,
            onExposure: { _, key, value in .exposed(key, value) }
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

    @Test("cancelling exposure effect before execution suppresses onExposure")
    func cancelledExposureEffectSuppressesAction() async throws {
        let plugin = makePlugin(onExposure: { _, key, value in .exposed(key, value) })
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

    @Test("onExposure dispatches through live Store without cycle and respects opt-out gate")
    func onExposureThroughStoreRespectsOptOut() async throws {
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
            keyValueStore: InMemoryKeyValueStore(),
            userIDKeyPath: \.userID,
            onExposure: { _, key, value in
                .trackExposure(key, value)
            }
        )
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
            plugins: [plugin]
        )

        // Opted in: exposure forwards through Store and records trackedExposures.
        try store.send(.featureFlags(.recordExposure(of: BoolFlag("flag_a"))))
        try await store.receive(.trackExposure("flag_a", .bool(true)), timeout: .seconds(10)) {
            $0.trackedExposures = ["flag_a=bool(true)"]
        }

        // Opted out: exposure still dispatches the action, and the store-side
        // consent gate drops tracking.
        try store.send(.setAnalyticsOptedOut(true)) {
            $0.isAnalyticsOptedOut = true
        }
        try store.send(.featureFlags(.recordExposure(of: BoolFlag("flag_b"))))
        try await store.receive(.trackExposure("flag_b", .bool(true)), timeout: .seconds(10))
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
        try await store.receive(.trackExposure("flag_b", .bool(true)), timeout: .seconds(10)) {
            $0.trackedExposures = ["flag_a=bool(true)", "flag_b=bool(true)"]
        }

        try await store.finish(timeout: .seconds(10))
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
        #expect(kv.value(.featureFlagsConfigV3)?.config == updated)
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
        #expect(!kv.contains(.featureFlagsConfigV3))
    }

    @Test("concurrent refreshSucceeded writes serialize so the newest config wins")
    func concurrentRefreshSucceededSerializesWrites() async throws {
        let older = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 10)])
        let newer = FeatureFlagsConfig(version: 1, flags: ["k": .boolean(rollout: 90)])

        // 1. Concurrent writes serialize strictly behind the in-flight first write.
        do {
            let kv = GatedFirstFeatureFlagsStore()
            let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
                state: \.featureFlags,
                action: ExposureModifierAction.featureFlags,
                extractAction: {
                    guard case .featureFlags(let a) = $0 else { return nil }
                    return a
                },
                service: MockFeatureFlagsService(outcome: .success(.empty)),
                deviceIDKeyPath: \.deviceID,
                keyValueStore: kv,
                userIDKeyPath: \.userID,
                refreshPolicy: .manual
            )
            let store = Store(initialState: ExposureModifierRoot(), reducer: { _, _ in nil }, plugins: [plugin])
            defer {
                kv.release()
                store.cancelEffects()
            }

            store.send(.featureFlags(.refreshSucceeded(older, fetchedAt: Date(timeIntervalSince1970: 1))))
            try #require(await kv.waitUntilEnteredFirstWrite())

            store.send(.featureFlags(.refreshSucceeded(newer, fetchedAt: Date(timeIntervalSince1970: 2))))
            try await Task.sleep(for: .milliseconds(25))
            #expect(kv.writeLog == ["start:10"])

            kv.release()
            #expect(await store.flush(timeout: .seconds(10)))
            #expect(try await store.waitForEffects(timeout: .seconds(10)))

            #expect(kv.waitResult == .success)
            #expect(kv.writeLog == ["start:10", "end:10", "start:90", "end:90"])
            #expect(kv.value(.featureFlagsConfigV3)?.config == newer)
        }

        // 2. An in-flight flush drains newer staged config even if the follow-up persist effect never runs.
        do {
            let kv = GatedFirstFeatureFlagsStore()
            let plugin = makePlugin(keyValueStore: kv)
            var state = TestState()
            defer { kv.release() }

            let firstPersist = try #require(
                plugin.reduce(
                    state: &state,
                    action: .featureFlags(.refreshSucceeded(older, fetchedAt: Date(timeIntervalSince1970: 1)))
                )
            )
            let firstTask = Task { try await firstPersist { _ in } }
            try #require(await kv.waitUntilEnteredFirstWrite())

            _ = try #require(
                plugin.reduce(
                    state: &state,
                    action: .featureFlags(.refreshSucceeded(newer, fetchedAt: Date(timeIntervalSince1970: 2)))
                )
            )
            try await Task.sleep(for: .milliseconds(25))
            #expect(kv.writeLog == ["start:10"])

            kv.release()
            try await firstTask.value

            #expect(kv.waitResult == .success)
            #expect(kv.writeLog == ["start:10", "end:10", "start:90", "end:90"])
            #expect(kv.value(.featureFlagsConfigV3)?.config == newer)
        }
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

    @Test("HTTPFeatureFlagsService persists cacheScope-isolated v3 cache via plugin")
    func httpServicePersistsV3Cache() async throws {
        let kv = InMemoryKeyValueStore()
        let endpoint = URL(static: "https://flags.example.test/config.json")
        let service = HTTPFeatureFlagsService(url: endpoint)
        let plugin = FeatureFlagsPlugin<TestState, TestAction>(
            state: \.featureFlags,
            action: TestAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: service,
            deviceIDKeyPath: \.deviceID,
            keyValueStore: kv,
            refreshPolicy: .manual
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
            service: service
        )
        #expect(hydrated.config == updated)

        let mismatched = FeatureFlagsState.hydrated(
            from: kv,
            deviceID: "d",
            service: StaticFeatureFlagsService()
        )
        #expect(mismatched.config == .empty)
    }

    @Test("scoped ExposureTrigger ignores unrelated flags and direct state overloads compile")
    func scopedExposureTriggerAndDirectOverloads() async {
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                guard case .featureFlags(let a) = $0 else { return nil }
                return a
            },
            service: MockFeatureFlagsService(outcome: .success(.empty)),
            deviceIDKeyPath: \.deviceID,
            keyValueStore: InMemoryKeyValueStore(),
            userIDKeyPath: \.userID,
            refreshPolicy: .manual
        )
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
            plugins: [plugin]
        )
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
        // only evaluation-relevant changes are under test below.
        store.send(.bumpSibling)

        // Mutating an unrelated sibling property does not invalidate ExposureModifier's observation.
        let siblingFired = ObservationFlag()
        withObservationTracking {
            _ = ExposureModifier.trigger(
                for: store,
                sliceKeyPath: \.featureFlags,
                flagKey: "target",
                bucketingID: nil
            )
        } onChange: {
            siblingFired.mark()
        }
        store.send(.bumpSibling)
        await Task.yield()
        #expect(!siblingFired.fired)

        let before = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "target",
            bucketingID: nil
        )
        // Updating an unrelated flag leaves the scoped trigger equal.
        let otherConfig = FeatureFlagsConfig(version: 1, flags: ["other": .boolean(rollout: 100)])
        store.send(.featureFlags(.refreshSucceeded(otherConfig, fetchedAt: Date())))
        let afterOther = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "target",
            bucketingID: nil
        )
        #expect(afterOther == before)

        // Updating the scoped flag invalidates observation and changes the trigger.
        let targetFired = ObservationFlag()
        withObservationTracking {
            _ = ExposureModifier.trigger(
                for: store,
                sliceKeyPath: \.featureFlags,
                flagKey: "target",
                bucketingID: nil
            )
        } onChange: {
            targetFired.mark()
        }
        let targetConfig = FeatureFlagsConfig(
            version: 1,
            flags: ["other": .boolean(rollout: 100), "target": .boolean(rollout: 50)]
        )
        store.send(.featureFlags(.refreshSucceeded(targetConfig, fetchedAt: Date())))
        await Task.yield()
        #expect(targetFired.fired)

        let afterTarget = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "target",
            bucketingID: nil
        )
        #expect(afterTarget != before)

        store.send(.setUser("user-42"))
        #expect(
            ExposureModifier.trigger(
                for: store,
                sliceKeyPath: \.featureFlags,
                flagKey: "target",
                bucketingID: nil
            ) != afterTarget
        )

        #expect(
            ExposureModifier.trigger(
                for: store,
                sliceKeyPath: \.featureFlags,
                flagKey: "target",
                bucketingID: "team-a"
            )
                != ExposureModifier.trigger(
                    for: store,
                    sliceKeyPath: \.featureFlags,
                    flagKey: "target",
                    bucketingID: "team-b"
                )
        )

        #expect(
            ExposureModifier.trigger(
                for: store,
                sliceKeyPath: \.featureFlags,
                flagKey: "missing_a",
                bucketingID: nil
            )
                != ExposureModifier.trigger(
                    for: store,
                    sliceKeyPath: \.featureFlags,
                    flagKey: "missing_b",
                    bucketingID: nil
                )
        )
    }

    @Test(".refreshSucceeded rejects invalid version or non-finite doubles before mutating state")
    func refreshSucceededRejectsInvalidVersionAndNonFiniteDouble() {
        let plugin = makePlugin()
        let initialConfig = FeatureFlagsConfig(version: 1, flags: ["safe": .boolean(rollout: 100)])
        let initialDate = Date(timeIntervalSince1970: 1_000)
        var state = TestState(
            featureFlags: FeatureFlagsState(config: initialConfig, lastFetchedAt: initialDate, isFetching: true)
        )

        let badVersion = FeatureFlagsConfig(version: 2, flags: ["safe": .boolean(rollout: 0)])
        #expect(
            plugin.reduce(
                state: &state,
                action: .featureFlags(.refreshSucceeded(badVersion, fetchedAt: Date(timeIntervalSince1970: 2_000)))
            ) == nil
        )
        #expect(state.featureFlags.config == initialConfig)
        #expect(state.featureFlags.lastFetchedAt == initialDate)
        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError != nil)

        state.featureFlags.isFetching = true
        let badFloat = FeatureFlagsConfig(version: 1, flags: ["f": .value(.double(.nan))])
        #expect(
            plugin.reduce(
                state: &state,
                action: .featureFlags(.refreshSucceeded(badFloat, fetchedAt: Date(timeIntervalSince1970: 3_000)))
            ) == nil
        )
        #expect(state.featureFlags.config == initialConfig)
        #expect(state.featureFlags.lastFetchedAt == initialDate)
        #expect(state.featureFlags.isFetching == false)
        #expect(state.featureFlags.lastFetchError != nil)
    }

    @Test("FeatureFlagsAction and FlagExposure conform to Hashable")
    func actionAndExposureHashable() {
        let exposureAction = FeatureFlagsAction.recordExposure(of: BoolFlag("flag_a"))
        let actions: Set<FeatureFlagsAction> = [
            .refresh,
            .forceRefresh,
            .refreshCancelled,
            exposureAction,
            exposureAction,
        ]
        #expect(actions.count == 4)
    }

    @Test("URLError(.cancelled) dispatches .refreshCancelled cleanly")
    func urlErrorCancelledMapsToRefreshCancelled() async throws {
        let store = InMemoryKeyValueStore()
        let service = MockFeatureFlagsService(
            outcome: .success(FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 100)]))
        )
        let plugin = makePlugin(service: service, keyValueStore: store)
        var state = TestState()
        let refreshEffect = plugin.reduce(state: &state, action: .featureFlags(.forceRefresh))
        var refreshed: [TestAction] = []
        try await refreshEffect?({ refreshed.append($0) })
        for action in refreshed {
            if let persistEffect = plugin.reduce(state: &state, action: action) {
                try await persistEffect({ _ in })
            }
        }
        #expect(store.contains(.featureFlagsConfigV3))

        let cancelledService = MockFeatureFlagsService(outcome: .failure(URLError(.cancelled)))
        let cancelledPlugin = makePlugin(service: cancelledService, fetchTimeout: .zero)
        var cancelledState = TestState()
        let cancelEffect = cancelledPlugin.reduce(state: &cancelledState, action: .featureFlags(.forceRefresh))
        var cancelledActions: [TestAction] = []
        try await cancelEffect?({ cancelledActions.append($0) })
        #expect(cancelledActions == [.featureFlags(.refreshCancelled)])
    }

    @Test("ConfigWriter retries persistence via flush and subsequent identical refreshSucceeded after failed write")
    func configWriterRetriesAfterFailedWrite() async throws {
        let config = FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 100)])
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 1. Failed write re-stages config so an explicit flush() retries and persists it.
        let store1 = FailableWriteFeatureFlagsStore()
        let plugin1 = makePlugin(keyValueStore: store1)
        var state1 = TestState()
        let persist1 = plugin1.reduce(
            state: &state1,
            action: .featureFlags(.refreshSucceeded(config, fetchedAt: t0))
        )
        try await persist1?({ _ in })
        #expect(!store1.contains(.featureFlagsConfigV3))

        store1.setAllowWrites(true)
        await plugin1.flush()
        #expect(store1.contains(.featureFlagsConfigV3))
        #expect(store1.value(.featureFlagsConfigV3)?.config == config)

        // 2. Identical refreshSucceeded retries persistence when previous flush failed.
        let store2 = FailableWriteFeatureFlagsStore()
        let plugin2 = makePlugin(keyValueStore: store2)
        var state2 = TestState()
        let firstAttempt = plugin2.reduce(
            state: &state2,
            action: .featureFlags(.refreshSucceeded(config, fetchedAt: t0))
        )
        try await firstAttempt?({ _ in })
        #expect(!store2.contains(.featureFlagsConfigV3))

        store2.setAllowWrites(true)
        let secondAttempt = try #require(
            plugin2.reduce(
                state: &state2,
                action: .featureFlags(.refreshSucceeded(config, fetchedAt: t0.addingTimeInterval(5)))
            )
        )
        try await secondAttempt({ _ in })
        #expect(store2.contains(.featureFlagsConfigV3))
    }

    @Test("programmatic invalid rollout and variant weights are rejected in startRefresh and refreshSucceeded")
    func invalidDefinitionsRejectedInRefresh() async throws {
        let badRollout = FeatureFlagsConfig(version: 1, flags: ["a": .boolean(rollout: 150)])
        let badVariants = FeatureFlagsConfig(
            version: 1,
            flags: [
                "b": .variant(variants: [
                    .init(value: "control", weight: 60),
                    .init(value: "treatment", weight: 20),
                ])
            ]
        )

        for invalid in [badRollout, badVariants] {
            let service = MockFeatureFlagsService(outcome: .success(invalid))
            let plugin = makePlugin(service: service)
            var fetchState = TestState()
            let effect = try #require(plugin.reduce(state: &fetchState, action: .featureFlags(.forceRefresh)))
            var actions: [FeatureFlagsAction] = []
            try await effect {
                if case .featureFlags(let local) = $0 { actions.append(local) }
            }
            #expect(plugin.failureLog.lastLogged != nil)
            #expect(actions.contains { if case .refreshFailed = $0 { true } else { false } })
            #expect(!actions.contains { if case .refreshSucceeded = $0 { true } else { false } })

            var directState = TestState()
            directState.featureFlags.isFetching = true
            let followUp = plugin.reduce(
                state: &directState,
                action: .featureFlags(.refreshSucceeded(invalid, fetchedAt: Date()))
            )
            #expect(followUp == nil)
            #expect(directState.featureFlags.isFetching == false)
            #expect(directState.featureFlags.lastFetchError != nil)
            #expect(directState.featureFlags.config == .empty)
        }
    }

    @Test("zero timeout honors cancellation after uncancelled fetch returns")
    func zeroTimeoutChecksPostFetchCancellation() async throws {
        let service = GatedFeatureFlagsService(
            returning: FeatureFlagsConfig(version: 1, flags: ["x": .boolean(rollout: 100)])
        )
        defer { service.release() }
        let plugin = makePlugin(service: service, fetchTimeout: .zero)
        var state = TestState()
        let effect = try #require(
            plugin.reduce(state: &state, action: .featureFlags(.forceRefresh))
        )
        let task = Task {
            var actions: [TestAction] = []
            try await effect { actions.append($0) }
            return actions
        }
        try #require(await service.waitUntilParked())
        task.cancel()
        service.release()
        let actions = try await task.value

        #expect(actions == [.featureFlags(.refreshCancelled)])
    }

    @Test("cancelled exposure effect rolls back dedup so future exposure fires")
    func cancelledExposureRollsBackDeduplication() async throws {
        let log = ExposureLog()
        let plugin = makePlugin(
            onExposure: { _, key, value in
                log.append(key, value)
                return .exposed(key, value)
            }
        )
        var state = TestState(
            featureFlags: FeatureFlagsState(
                config: FeatureFlagsConfig(version: 1, flags: ["flag": .boolean(rollout: 100)])
            )
        )

        let firstEffect = try #require(
            plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("flag"))))
        )
        let cancelledTask = Task { try await firstEffect { _ in } }
        cancelledTask.cancel()
        _ = try? await cancelledTask.value
        #expect(log.all.isEmpty)

        // Because the first exposure effect was cancelled before firing, a repeat attempt must still fire.
        let retryEffect = try #require(
            plugin.reduce(state: &state, action: .featureFlags(.recordExposure(of: BoolFlag("flag"))))
        )
        var recordedActions: [TestAction] = []
        try await retryEffect { recordedActions.append($0) }
        #expect(log.all.count == 1)
        #expect(recordedActions == [.exposed("flag", .bool(true))])
    }

    @Test("store.cancelEffects() rolls back unsettled exposure dedup synchronously for immediate re-dispatch")
    func storeCancelEffectsRollsBackExposureSynchronously() async throws {
        let log = ExposureLog()
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: MockFeatureFlagsService(outcome: .success(.empty)),
            deviceIDKeyPath: \.deviceID,
            keyValueStore: InMemoryKeyValueStore(),
            onExposure: { _, key, value in
                log.append(key, value)
                return nil
            }
        )
        let store = Store(
            initialState: ExposureModifierRoot(
                featureFlags: FeatureFlagsState(
                    config: FeatureFlagsConfig(version: 1, flags: ["flag": .boolean(rollout: 100)]),
                    resolvedDeviceID: "device-1"
                )
            ),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        store.send(.featureFlags(.recordExposure(of: BoolFlag("flag"))))
        store.cancelEffects()
        // Immediately re-dispatch on @MainActor without awaiting detached cancellation tasks.
        store.send(.featureFlags(.recordExposure(of: BoolFlag("flag"))))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))

        #expect(log.all.count == 1)
        #expect(log.all.first?.key == "flag")
        #expect(log.all.first?.value == .bool(true))
    }

    @Test("ExposureModifier.trigger changes when Store instance changes even with identical slice state")
    func exposureTriggerChangesWhenStoreSwaps() {
        let storeA = Store<ExposureModifierRoot, ExposureModifierAction>(
            initialState: ExposureModifierRoot(),
            reducer: { _, _ in nil }
        )
        let storeB = Store<ExposureModifierRoot, ExposureModifierAction>(
            initialState: ExposureModifierRoot(),
            reducer: { _, _ in nil }
        )

        let triggerA = ExposureModifier.trigger(
            for: storeA,
            sliceKeyPath: \.featureFlags,
            flagKey: "flag",
            bucketingID: nil
        )
        let triggerB = ExposureModifier.trigger(
            for: storeB,
            sliceKeyPath: \.featureFlags,
            flagKey: "flag",
            bucketingID: nil
        )
        #expect(triggerA != triggerB)

        // Sequential release-then-allocate reuse of heap memory must still produce distinct instance triggers.
        @MainActor
        func makeReleasedTrigger() -> ExposureTrigger {
            let temp = Store<ExposureModifierRoot, ExposureModifierAction>(
                initialState: ExposureModifierRoot(),
                reducer: { _, _ in nil }
            )
            return ExposureModifier.trigger(
                for: temp,
                sliceKeyPath: \.featureFlags,
                flagKey: "flag",
                bucketingID: nil
            )
        }
        var seenTriggers: [ExposureTrigger] = []
        for _ in 0..<8 {
            seenTriggers.append(makeReleasedTrigger())
        }
        #expect(Set(seenTriggers.map(\.storeID)).count == 8)
    }

    @Test("forceRefresh supersedes an in-flight refresh and ignores stale completions")
    func forceRefreshSupersedesInFlightRefresh() async throws {
        let firstGate = GatedFeatureFlagsService(
            returning: FeatureFlagsConfig(version: 1, flags: ["stale": .boolean(rollout: 100)])
        )
        defer { firstGate.release() }
        let fetchCount = Mutex(0)
        let service = SequencedFeatureFlagsService {
            let call = fetchCount.withLock { c -> Int in
                c += 1
                return c
            }
            if call == 1 {
                return try await firstGate.fetch()
            }
            return FeatureFlagsConfig(version: 1, flags: ["fresh": .boolean(rollout: 100)])
        }
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                guard case .featureFlags(let a) = $0 else { return nil }
                return a
            },
            service: service,
            deviceIDKeyPath: \.deviceID,
            keyValueStore: InMemoryKeyValueStore(),
            refreshPolicy: .manual
        )
        let store = Store(initialState: ExposureModifierRoot(), reducer: { _, _ in nil }, plugins: [plugin])
        defer { store.cancelEffects() }

        store.send(.featureFlags(.refresh))
        try #require(await firstGate.waitUntilParked())
        #expect(store.featureFlags.isFetching)

        store.send(.featureFlags(.forceRefresh))
        for _ in 0..<2_000 where store.featureFlags.isFetching {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.featureFlags.isBlockedOrFresh(flagKey: "fresh"))
        #expect(store.featureFlags.config.flags["stale"] == nil)

        firstGate.release()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(store.featureFlags.config.flags["fresh"] != nil)
        #expect(store.featureFlags.config.flags["stale"] == nil)
    }

    @Test(
        "prepare syncs identity, onExposure reads RootState, .resetExposures clears dedup, and ExposureVisibilityGate deduplicates"
    )
    func prepareOnExposureStateResetAndVisibilityGate() async throws {
        let config = FeatureFlagsConfig(version: 1, flags: ["banner": .boolean(rollout: 100)])
        let recordedSiblings = Mutex<[Int]>([])
        let plugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: {
                guard case .featureFlags(let a) = $0 else { return nil }
                return a
            },
            service: StaticFeatureFlagsService(config: config),
            deviceIDKeyPath: \.deviceID,
            keyValueStore: InMemoryKeyValueStore(),
            userIDKeyPath: \.userID,
            onExposure: { rootState, _, _ in
                recordedSiblings.withLock { $0.append(rootState.sibling) }
                return nil
            }
        )

        var initial = ExposureModifierRoot(
            featureFlags: FeatureFlagsState(config: config),
            deviceID: "prepared-device",
            userID: "  \n ",
            sibling: 7
        )
        plugin.prepare(state: &initial)
        #expect(initial.featureFlags.resolvedDeviceID == "prepared-device")
        #expect(initial.featureFlags.resolvedUserID == nil)

        let store = Store(
            initialState: initial,
            reducer: { state, action in
                switch action {
                case .bumpSibling:
                    state.sibling += 1
                case .setUser(let user):
                    state.userID = user
                case .setDevice(let device):
                    state.deviceID = device
                case .featureFlags:
                    break
                }
                return nil
            },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }

        store.send(.featureFlags(.recordExposure(of: BoolFlag("banner"))))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        store.send(.bumpSibling)
        store.send(.featureFlags(.recordExposure(of: BoolFlag("banner"))))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(recordedSiblings.withLock { $0 } == [7])

        store.send(.featureFlags(.resetExposures))
        store.send(.featureFlags(.recordExposure(of: BoolFlag("banner"))))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(recordedSiblings.withLock { $0 } == [7, 8])

        // ValueFlag trigger tracks user identity transitions and resetExposures bumps exposureEpoch.
        let valueTriggerBefore = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "max_cap",
            bucketingID: nil
        )
        store.send(.bumpSibling)
        let valueTriggerAfterSibling = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "max_cap",
            bucketingID: nil
        )
        #expect(valueTriggerBefore == valueTriggerAfterSibling)
        #expect(valueTriggerBefore.slice.effectiveBucketingID == "prepared-device")

        store.send(.setUser("user-after-signin"))
        let valueTriggerSignedIn = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "max_cap",
            bucketingID: nil
        )
        #expect(valueTriggerSignedIn != valueTriggerBefore)
        #expect(valueTriggerSignedIn.slice.effectiveBucketingID == "user-after-signin")

        store.send(.featureFlags(.resetExposures))
        let valueTriggerAfterReset = ExposureModifier.trigger(
            for: store,
            sliceKeyPath: \.featureFlags,
            flagKey: "max_cap",
            bucketingID: nil
        )
        #expect(valueTriggerAfterReset != valueTriggerSignedIn)

        var gate = ExposureVisibilityGate()
        let changeBeforeAppear = gate.onChange(trigger: valueTriggerBefore)
        #expect(!changeBeforeAppear)
        let firstAppear = gate.onAppear(trigger: valueTriggerBefore)
        #expect(firstAppear)
        let redundantChange = gate.onChange(trigger: valueTriggerBefore)
        #expect(!redundantChange)
        let redundantAppear = gate.onAppear(trigger: valueTriggerBefore)
        #expect(!redundantAppear)
        gate.onDisappear()
        let changeWhileHidden = gate.onChange(trigger: valueTriggerBefore)
        #expect(!changeWhileHidden)
        let reappear = gate.onAppear(trigger: valueTriggerBefore)
        #expect(reappear)

        // Manual refreshSucceeded/refreshFailed advances refreshGeneration so stale in-flight fetches are ignored.
        let staleGate = GatedFeatureFlagsService(
            returning: FeatureFlagsConfig(version: 1, flags: [:])
        )
        defer { staleGate.release() }
        let genPlugin = FeatureFlagsPlugin<ExposureModifierRoot, ExposureModifierAction>(
            state: \.featureFlags,
            action: ExposureModifierAction.featureFlags,
            extractAction: { if case .featureFlags(let a) = $0 { a } else { nil } },
            service: staleGate,
            deviceIDKeyPath: \.deviceID,
            keyValueStore: InMemoryKeyValueStore()
        )
        let genStore = Store(
            initialState: ExposureModifierRoot(deviceID: " \n\t "),
            reducer: { _, _ in nil },
            plugins: [genPlugin]
        )
        defer { genStore.cancelEffects() }
        #expect(genStore.featureFlags.resolvedDeviceID == "")

        genStore.send(.featureFlags(.refresh))
        try #require(await staleGate.waitUntilParked())
        let freshConfig = FeatureFlagsConfig(version: 1, flags: ["flag": .boolean(rollout: 100)])
        genStore.send(.featureFlags(.refreshSucceeded(freshConfig, fetchedAt: Date())))
        staleGate.release()
        #expect(try await genStore.waitForEffects(timeout: .seconds(10)))
        #expect(genStore.featureFlags.config == freshConfig)
        #expect(genStore.featureFlags.resolvedDeviceID == "")

        // ExposureModifier.trigger differs between unsupported config versions and v1 with identical definitions.
        let promoDef: [String: FlagDefinition] = ["promo": .boolean(rollout: 100)]
        let unsupportedStore = Store<ExposureModifierRoot, ExposureModifierAction>(
            initialState: ExposureModifierRoot(
                featureFlags: FeatureFlagsState(config: FeatureFlagsConfig(version: 2, flags: promoDef))
            ),
            reducer: { _, _ in nil }
        )
        let supportedStore = Store<ExposureModifierRoot, ExposureModifierAction>(
            initialState: ExposureModifierRoot(
                featureFlags: FeatureFlagsState(config: FeatureFlagsConfig(version: 1, flags: promoDef))
            ),
            reducer: { _, _ in nil }
        )
        #expect(
            ExposureModifier.trigger(
                for: unsupportedStore,
                sliceKeyPath: \.featureFlags,
                flagKey: "promo",
                bucketingID: nil
            ).slice
                != ExposureModifier.trigger(
                    for: supportedStore,
                    sliceKeyPath: \.featureFlags,
                    flagKey: "promo",
                    bucketingID: nil
                ).slice
        )
    }

    @Test("partial clock rollback past monotonic debounce interval allows automatic refresh")
    func partialClockRollbackDoesNotStarveAutomaticRefreshDebounce() async throws {
        let startWall = Date(timeIntervalSince1970: 1_700_000_000)
        let wallClock = Mutex(startWall)
        let monoBase = ContinuousClock.now
        let monotonicClock = Mutex(monoBase)
        let service = MockFeatureFlagsService(outcome: .success(.empty))
        let plugin = makePlugin(
            service: service,
            refreshPolicy: .automatic(minInterval: .seconds(300)),
            now: { wallClock.withLock { $0 } }
        )
        plugin.monotonicNow = { monotonicClock.withLock { $0 } }

        var state = TestState()
        let firstEffect = try #require(plugin.reduce(state: &state, action: .featureFlags(.refresh)))
        try await firstEffect { action in
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(service.fetchCount == 1)

        // Monotonic time advances +301s (> 300s minInterval) while wall clock rewinds back to +100s (< 300s).
        wallClock.withLock { $0 = startWall.addingTimeInterval(100) }
        monotonicClock.withLock { $0 = monoBase.advanced(by: .seconds(301)) }

        let secondEffect = plugin.reduce(state: &state, action: .featureFlags(.refresh))
        try await secondEffect? { action in
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(service.fetchCount == 2)
    }
}

extension FeatureFlagsStateObserver {
    fileprivate func isBlockedOrFresh(flagKey: String) -> Bool {
        config.flags[flagKey] != nil
    }
}

private struct SequencedFeatureFlagsService: FeatureFlagsService {
    let handler: @Sendable () async throws -> FeatureFlagsConfig
    func fetch() async throws -> FeatureFlagsConfig { try await handler() }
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

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> { backing.lookup(key) }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        writes.withLock { $0 += 1 }
        return backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool { backing.removeValue(for: key) }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}

private final class GatedFirstFeatureFlagsStore: KeyValueStore {
    private let backing = InMemoryKeyValueStore()
    private let state = Mutex<
        (writes: Int, entered: Bool, log: [String], waitResult: DispatchTimeoutResult?)
    >((0, false, [], nil))
    private let releaseFirstWrite = DispatchSemaphore(value: 0)

    var writeLog: [String] { state.withLock { $0.log } }
    var waitResult: DispatchTimeoutResult? { state.withLock { $0.waitResult } }

    func release() {
        releaseFirstWrite.signal()
    }

    func waitUntilEnteredFirstWrite(timeout: Duration = .seconds(10)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !state.withLock({ $0.entered }) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> { backing.lookup(key) }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        let rollout: Int =
            if let cached = value as? CachedFeatureFlagsConfig,
                case .boolean(let flagRollout) = cached.config.flags["k"]
            {
                flagRollout
            } else {
                -1
            }
        let isFirst = state.withLock { state -> Bool in
            state.writes += 1
            state.log.append("start:\(rollout)")
            if state.writes == 1 {
                state.entered = true
                return true
            }
            return false
        }
        if isFirst {
            let result = releaseFirstWrite.wait(timeout: .now() + .seconds(30))
            state.withLock { $0.waitResult = result }
        }
        let ok = backing.setValue(value, for: key)
        state.withLock { $0.log.append("end:\(rollout)") }
        return ok
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool { backing.removeValue(for: key) }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}

private final class FailableWriteFeatureFlagsStore: KeyValueStore {
    private let backing = InMemoryKeyValueStore()
    private let allowWrites = Mutex(false)

    func setAllowWrites(_ allowed: Bool) {
        allowWrites.withLock { $0 = allowed }
    }

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> { backing.lookup(key) }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        guard allowWrites.withLock({ $0 }) else { return false }
        return backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool { backing.removeValue(for: key) }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}

private final class GatedFeatureFlagsService: FeatureFlagsService {
    private struct GateState {
        var parked = false
        var released = false
        var fetchCont: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(GateState())
    private let config: FeatureFlagsConfig

    init(returning config: FeatureFlagsConfig) {
        self.config = config
    }

    func fetch() async throws -> FeatureFlagsConfig {
        await withCheckedContinuation { continuation in
            let alreadyReleased = state.withLock { s -> Bool in
                s.parked = true
                if s.released { return true }
                s.fetchCont = continuation
                return false
            }
            if alreadyReleased {
                continuation.resume()
            }
        }
        return config
    }

    func waitUntilParked(timeout: Duration = .seconds(10)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !state.withLock({ $0.parked || $0.released }) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    func release() {
        let cont = state.withLock { s -> CheckedContinuation<Void, Never>? in
            s.released = true
            defer { s.fetchCont = nil }
            return s.fetchCont
        }
        cont?.resume()
    }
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

final class ExposureCounter: Sendable {
    private let storage = Mutex<[(String, FlagValue)]>([])
    var count: Int { storage.withLock(\.count) }
    var records: [(String, FlagValue)] { storage.withLock { $0 } }
    func record(key: String, value: FlagValue) {
        storage.withLock { $0.append((key, value)) }
    }
}
