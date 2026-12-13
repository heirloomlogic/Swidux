//
//  KillswitchPluginTests.swift
//  SwiduxKillswitchTests
//
//  Tests for the KillswitchPlugin reducer.
//

import Foundation
import Swidux
import SwiftUI
import Synchronization
import Testing

@testable import SwiduxKillswitch

@Suite("KillswitchPlugin")
@MainActor
struct KillswitchPluginTests {
    struct TestState: Sendable, Equatable {
        var killswitch = KillswitchState()
    }

    enum TestAction: Sendable {
        case killswitch(KillswitchAction)
        case unrelated
    }

    func makePlugin(
        service: KillswitchService = .mock()
    ) -> KillswitchPlugin<TestState, TestAction> {
        KillswitchPlugin(
            state: \.killswitch,
            action: TestAction.killswitch,
            extractAction: {
                if case .killswitch(let a) = $0 { return a }
                return nil
            },
            service: service,
            appVersion: { "1.0.0" },
            openURL: { _ in }
        )
    }

    private func collectActions(
        from effect: Effect<TestAction>?
    ) async throws -> [KillswitchAction] {
        guard let effect else { return [] }
        var collected: [KillswitchAction] = []
        try await effect { action in
            if case .killswitch(let a) = action {
                collected.append(a)
            }
        }
        return collected
    }

    // MARK: - Routing

    @Test("ignores unrelated actions")
    func ignoresUnrelatedActions() {
        let plugin = makePlugin()
        var state = TestState()
        let effect = plugin.reduce(state: &state, action: .unrelated)
        #expect(effect == nil)
    }

    // MARK: - Verdict & Error

    @Test("verdictReceived updates state")
    func verdictReceivedUpdatesState() {
        let plugin = makePlugin()
        var state = TestState()
        let verdict = KillswitchVerdict.blocked(
            title: "Blocked",
            message: "Update now",
            updateURL: nil
        )
        let effect = plugin.reduce(
            state: &state,
            action: .killswitch(.verdictReceived(verdict, fromNetwork: true))
        )
        #expect(effect == nil)
        #expect(state.killswitch.verdict == verdict)
        #expect(state.killswitch.lastFetchedAt != nil)
        #expect(state.killswitch.lastFetchError == nil)
    }

    @Test("cache-served verdict does not refresh the freshness window")
    func cacheServedVerdictKeepsFreshnessWindow() {
        let plugin = makePlugin()
        var state = TestState()
        let staleFetch = Date(timeIntervalSinceNow: -120)
        state.killswitch.lastFetchedAt = staleFetch

        _ = plugin.reduce(
            state: &state,
            action: .killswitch(.verdictReceived(.allowed, fromNetwork: false))
        )

        // The verdict lands, but `lastFetchedAt` keeps its old value — otherwise a
        // session polling .fetch inside cacheLifetime would never hit the
        // network again and a newly published block/unblock would not be seen.
        #expect(state.killswitch.verdict == .allowed)
        #expect(state.killswitch.lastFetchedAt == staleFetch)
    }

    @Test("fetchFailed records error")
    func fetchFailedRecordsError() {
        let plugin = makePlugin()
        var state = TestState()
        let effect = plugin.reduce(
            state: &state,
            action: .killswitch(.fetchFailed("Network error"))
        )
        #expect(effect == nil)
        #expect(state.killswitch.lastFetchError == "Network error")
    }

    // MARK: - Cache-first fetch

    @Test("fetch uses cache when fresh")
    func fetchUsesCacheWhenFresh() async throws {
        let config = KillswitchConfig(minimumSupportedVersion: "0.5.0")
        try await confirmation("network not called", expectedCount: 0) { networkCall in
            let service = KillswitchService.mock(
                result: {
                    networkCall()
                    return KillswitchConfig()
                },
                cached: config,
                cacheLifetime: .seconds(3600)
            )
            let plugin = makePlugin(service: service)
            var state = TestState()
            state.killswitch.lastFetchedAt = Date()

            let staleFetch = try #require(state.killswitch.lastFetchedAt)
            let effect = plugin.reduce(
                state: &state, action: .killswitch(.fetch)
            )
            // Applied in the reducer, not by a later action: nothing can land
            // in between and be overwritten by this older answer.
            #expect(effect == nil)
            #expect(state.killswitch.verdict == .allowed)
            #expect(state.killswitch.lastFetchedAt == staleFetch)
        }
    }

    @Test("a cache read inside the freshness window can't land after a newer network verdict")
    func freshCacheReadCannotOverwriteNewerNetworkVerdict() async throws {
        let service = KillswitchService(
            fetch: { KillswitchConfig(minimumSupportedVersion: "2.0.0") },
            loadCached: { KillswitchConfig() },  // the older config on disk
            saveCached: { _ in },
            cacheLifetime: .seconds(3_600)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.killswitch.verdict = .allowed
        state.killswitch.lastFetchedAt = Date()

        // `.fetch` inside the window, then a `.forceFetch` whose network
        // answer lands first.
        let cacheRead = plugin.reduce(state: &state, action: .killswitch(.fetch))
        let network = plugin.reduce(state: &state, action: .killswitch(.forceFetch))
        for action in try await collectActions(from: network) {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }
        for action in try await collectActions(from: cacheRead) {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }

        #expect(state.killswitch.isBlocked, "the older cached verdict overwrote the newer network one")
    }

    @Test("fetch hits network when cache expired")
    func fetchHitsNetworkWhenCacheExpired() async throws {
        let config = KillswitchConfig()
        try await confirmation("network called") { networkCall in
            let service = KillswitchService.mock(
                result: {
                    networkCall()
                    return config
                },
                cached: config,
                cacheLifetime: .seconds(60)
            )
            let plugin = makePlugin(service: service)
            var state = TestState()
            state.killswitch.lastFetchedAt = Date(timeIntervalSinceNow: -120)

            let effect = plugin.reduce(
                state: &state, action: .killswitch(.fetch)
            )
            _ = try await collectActions(from: effect)
        }
    }

    @Test("fetch hits network when lastFetchedAt is in the future (clock skew)")
    func fetchHitsNetworkOnClockSkew() async throws {
        let config = KillswitchConfig()
        try await confirmation("network called") { networkCall in
            let service = KillswitchService.mock(
                result: {
                    networkCall()
                    return config
                },
                cached: config,
                cacheLifetime: .seconds(3600)
            )
            let plugin = makePlugin(service: service)
            var state = TestState()
            // A wall clock rolled backward leaves lastFetchedAt in the future;
            // that must count as expired, not pin the install to the cache.
            state.killswitch.lastFetchedAt = Date(timeIntervalSinceNow: 3600)

            let effect = plugin.reduce(
                state: &state, action: .killswitch(.fetch)
            )
            _ = try await collectActions(from: effect)
        }
    }

    @Test("fetch hits network when no prior fetch")
    func fetchHitsNetworkWhenNoPriorFetch() async throws {
        try await confirmation("network called") { networkCall in
            let service = KillswitchService.mock(
                result: {
                    networkCall()
                    return KillswitchConfig()
                },
                cacheLifetime: .seconds(3600)
            )
            let plugin = makePlugin(service: service)
            var state = TestState()

            let effect = plugin.reduce(
                state: &state, action: .killswitch(.fetch)
            )
            _ = try await collectActions(from: effect)
        }
    }

    // MARK: - Force fetch

    @Test("forceFetch bypasses cache")
    func forceFetchBypassesCache() async throws {
        let config = KillswitchConfig()
        try await confirmation("network called") { networkCall in
            let service = KillswitchService.mock(
                result: {
                    networkCall()
                    return config
                },
                cached: config,
                cacheLifetime: .seconds(3600)
            )
            let plugin = makePlugin(service: service)
            var state = TestState()
            state.killswitch.lastFetchedAt = Date()

            let effect = plugin.reduce(
                state: &state, action: .killswitch(.forceFetch)
            )
            _ = try await collectActions(from: effect)
        }
    }

    // MARK: - Cache fallback on failure

    @Test("fetch falls back to cache on network error")
    func fetchFallsToCacheOnNetworkError() async throws {
        let cached = KillswitchConfig(minimumSupportedVersion: "2.0.0")
        let service = KillswitchService.mock(
            result: { throw URLError(.notConnectedToInternet) },
            cached: cached,
            cacheLifetime: .seconds(3600)
        )
        let plugin = makePlugin(service: service)
        var coldState = TestState()

        // Cold launch applies cached block synchronously in reduce and emits `.fetchFailed`.
        let coldEffect = plugin.reduce(state: &coldState, action: .killswitch(.fetch))
        #expect(coldState.killswitch.isBlocked)
        let coldActions = try await collectActions(from: coldEffect)
        #expect(coldActions.count == 1)
        if case .fetchFailed = coldActions.first {
        } else {
            Issue.record("Expected fetchFailed, got \(coldActions)")
        }

        // Warm state whose verdict wasn't previewed falls back inside fetchFromNetwork.
        var warmState = TestState(killswitch: KillswitchState(verdict: .allowed))
        let warmEffect = plugin.reduce(state: &warmState, action: .killswitch(.forceFetch))
        let warmActions = try await collectActions(from: warmEffect)
        #expect(warmActions.count == 2)
        if case .verdictReceived(.blocked, fromNetwork: false) = warmActions.first {
        } else {
            Issue.record("Expected cache-served verdictReceived(.blocked), got \(warmActions)")
        }
        if case .fetchFailed = warmActions.last {
        } else {
            Issue.record("Expected fetchFailed, got \(warmActions)")
        }
    }

    @Test("fetch dispatches only fetchFailed when no cache and network error")
    func fetchFailsCompletelyWhenNoCacheAndNetworkError() async throws {
        let service = KillswitchService.mock(
            result: { throw URLError(.notConnectedToInternet) },
            cached: nil,
            cacheLifetime: .seconds(3600)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()

        let effect = plugin.reduce(
            state: &state, action: .killswitch(.fetch)
        )
        let actions = try await collectActions(from: effect)

        #expect(actions.count == 1)
        if case .fetchFailed = actions.first {
        } else {
            Issue.record("Expected fetchFailed, got \(actions)")
        }
    }

    // MARK: - Bounded fetch

    /// Observes timeout delivery while the fetch is still suspended. The
    /// iteration budget lets queued actor work run without counting that delay
    /// as fetch execution time; cleanup releases the fetch even on failure.
    private func driveBoundedFetch(honorsCancellation: Bool) async throws {
        let pending = PendingKillswitchFetch(honorsCancellation: honorsCancellation)
        defer { pending.release() }
        let service = KillswitchService(
            fetch: { try await pending.fetch() }, loadCached: { nil }, saveCached: { _ in },
            cacheLifetime: .seconds(3_600), fetchTimeout: .milliseconds(200))
        let plugin = makePlugin(service: service)
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.forceFetch)))
        var dispatched: [TestAction] = []
        var completed = false
        let run = Task { @MainActor in
            try? await effect { dispatched.append($0) }
            completed = true
        }
        defer { run.cancel() }
        try await pending.waitUntilStarted()
        let timeoutDeadline = ContinuousClock.now + .seconds(10)
        while !(completed && pending.wasCancelled), ContinuousClock.now < timeoutDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let finishedBeforeRelease = completed
        let cancelledBeforeRelease = pending.wasCancelled
        pending.release()
        await run.value

        let expectedSummary = FetchFailureLog.summary(of: URLError(.timedOut))
        #expect(finishedBeforeRelease, "fetchTimeout must finish the effect while its fetch is still pending")
        #expect(cancelledBeforeRelease, "the timed-out fetch must be cancelled")
        #expect(dispatched.count == 1)
        if case .killswitch(.fetchFailed(let message)) = dispatched.first {
            #expect(message == expectedSummary)
        } else {
            Issue.record("Expected fetchFailed with the timeout error, got \(dispatched)")
        }
        for action in dispatched { _ = plugin.reduce(state: &state, action: action) }
        #expect(state.killswitch.isFetching == false)
        #expect(state.killswitch.lastFetchError == expectedSummary)
    }

    @Test("a custom fetch that never returns is abandoned at fetchTimeout, releasing the guard")
    func hangingCustomFetchIsBounded() async throws {
        try await driveBoundedFetch(honorsCancellation: true)
    }

    @Test("a fetch that ignores cancellation is still abandoned at fetchTimeout")
    func uncooperativeFetchIsAbandoned() async throws {
        try await driveBoundedFetch(honorsCancellation: false)
    }

    @Test("cancelling an uncooperative fetch cancels work and timer without waiting for fetchTimeout")
    func cancelledUncooperativeFetchCompletesImmediately() async throws {
        let pending = PendingKillswitchFetch(honorsCancellation: false)
        defer { pending.release() }
        let service = KillswitchService(
            fetch: { try await pending.fetch() }, loadCached: { nil }, saveCached: { _ in },
            cacheLifetime: .seconds(3_600), fetchTimeout: .seconds(30))
        let plugin = makePlugin(service: service)
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.forceFetch)))
        var dispatched: [TestAction] = []
        let clock = ContinuousClock()
        let started = clock.now
        let run = Task { @MainActor in
            try? await effect { dispatched.append($0) }
        }
        defer { run.cancel() }
        try await pending.waitUntilStarted()
        run.cancel()
        await run.value

        #expect(clock.now - started < .seconds(15), "cancellation waited on fetchTimeout")
        #expect(pending.wasCancelled)
        #expect(plugin.failureLog.lastLogged == nil)
        #expect(dispatched.count == 1)
        guard case .killswitch(.fetchCancelled) = dispatched.first else {
            Issue.record("Expected fetchCancelled, got \(dispatched)")
            return
        }
        for action in dispatched { _ = plugin.reduce(state: &state, action: action) }
        #expect(state.killswitch.isFetching == false)
        #expect(state.killswitch.lastFetchError == nil)
    }

    @Test("Store.cancelEffects() cancels a hanging killswitch fetch without waiting for fetchTimeout")
    func storeCancelEffectsAbortsHangingFetchImmediately() async throws {
        let pending = PendingKillswitchFetch(honorsCancellation: false)
        defer { pending.release() }
        let service = KillswitchService(
            fetch: { try await pending.fetch() }, loadCached: { nil }, saveCached: { _ in },
            cacheLifetime: .seconds(3_600), fetchTimeout: .seconds(30))
        let plugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: service,
            appVersion: { "1.0.0" },
            openURL: { _ in }
        )
        let store = Store(initialState: KillswitchSliceRoot(), reducer: { _, _ in nil }, plugins: [plugin])
        defer { store.cancelEffects() }

        let clock = ContinuousClock()
        let started = clock.now
        store.send(.killswitch(.forceFetch))
        try await pending.waitUntilStarted()
        store.cancelEffects()

        let cancelDeadline = ContinuousClock.now + .seconds(10)
        while !pending.wasCancelled || store.killswitch.isFetching, ContinuousClock.now < cancelDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(clock.now - started < .seconds(15))
        #expect(pending.wasCancelled)
        #expect(store.killswitch.isFetching == false)
        #expect(plugin.failureLog.lastLogged == nil)
    }

    // MARK: - Cold launch

    @Test("KillswitchState.hydrated evaluates cached config synchronously on cold launch")
    func hydratedEvaluatesCachedConfigSynchronously() {
        let blockingService = KillswitchService.mock(
            cached: KillswitchConfig(minimumSupportedVersion: "2.0.0")
        )
        let blocked = KillswitchState.hydrated(from: blockingService, appVersion: "1.0.0")
        #expect(blocked.isBlocked)

        let uncached = KillswitchState.hydrated(from: .mock(), appVersion: "1.0.0")
        #expect(uncached.verdict == .unknown)
    }

    @Test("a cold-launch fetch shows the cached verdict synchronously before the network answers")
    func coldLaunchServesCacheBeforeNetwork() async throws {
        let events = Mutex<[String]>([])
        let service = KillswitchService.mock(
            result: {
                events.withLock { $0.append("network") }
                return KillswitchConfig()
            },
            cached: KillswitchConfig(minimumSupportedVersion: "2.0.0")
        )
        let plugin = makePlugin(service: service)
        var state = TestState()  // cold launch: verdict .unknown, lastFetchedAt nil

        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.fetch)))
        // Frame 1 is already blocked synchronously in reduce before the effect runs.
        #expect(state.killswitch.isBlocked)

        try await effect { action in
            guard case .killswitch(.verdictReceived(let verdict, let fromNetwork)) = action else { return }
            events.withLock { $0.append("\(verdict.isBlocked ? "blocked" : "allowed") fromNetwork:\(fromNetwork)") }
        }

        #expect(
            events.withLock { $0 } == [
                "network",
                "allowed fromNetwork:true",
            ])
    }

    @Test("a fetch after a verdict is known does not replay the cache first")
    func warmFetchSkipsCachePreview() async throws {
        let service = KillswitchService.mock(
            result: { KillswitchConfig() },
            cached: KillswitchConfig(minimumSupportedVersion: "2.0.0"),
            cacheLifetime: .seconds(60)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.killswitch.verdict = .allowed
        state.killswitch.lastFetchedAt = Date(timeIntervalSinceNow: -120)

        let actions = try await collectActions(
            from: plugin.reduce(state: &state, action: .killswitch(.fetch)))

        #expect(actions.count == 1)
        if case .verdictReceived(.allowed, fromNetwork: true) = actions.first {
        } else {
            Issue.record("Expected only the network verdict, got \(actions)")
        }
    }

    // MARK: - In-flight guard

    @Test("a fetch while another is in flight is dropped until the first finishes")
    func overlappingFetchIsDropped() {
        let plugin = makePlugin()
        var state = TestState()

        let first = plugin.reduce(state: &state, action: .killswitch(.fetch))
        let overlapping = plugin.reduce(state: &state, action: .killswitch(.fetch))

        // Two concurrent `.fetch` requests are collapsed by the in-flight guard;
        // `.forceFetch` explicitly supersedes an in-flight request instead.
        #expect(first != nil)
        #expect(overlapping == nil)

        _ = plugin.reduce(state: &state, action: .killswitch(.verdictReceived(.allowed, fromNetwork: true)))
        #expect(plugin.reduce(state: &state, action: .killswitch(.fetch)) != nil)
    }

    @Test("a failed fetch releases the in-flight guard; a cache-served verdict does not")
    func inFlightGuardReleasesOnlyOnCompletion() {
        let plugin = makePlugin()
        var state = TestState()

        _ = plugin.reduce(state: &state, action: .killswitch(.forceFetch))
        // The cold-launch cache preview lands mid-request; it is not the answer.
        _ = plugin.reduce(state: &state, action: .killswitch(.verdictReceived(.allowed, fromNetwork: false)))
        #expect(plugin.reduce(state: &state, action: .killswitch(.fetch)) == nil)

        _ = plugin.reduce(state: &state, action: .killswitch(.fetchFailed("offline")))
        #expect(plugin.reduce(state: &state, action: .killswitch(.fetch)) != nil)
    }

    @Test("a fresh window with no cache on disk goes to the network, under the guard")
    func freshWindowWithoutCacheGoesToNetwork() async throws {
        let plugin = makePlugin(service: .mock(cached: nil, cacheLifetime: .seconds(3600)))
        var state = TestState()
        state.killswitch.lastFetchedAt = Date()

        let effect = plugin.reduce(state: &state, action: .killswitch(.fetch))
        #expect(state.killswitch.isFetching)

        let actions = try await collectActions(from: effect)
        if case .verdictReceived(.allowed, fromNetwork: true) = actions.first, actions.count == 1 {
        } else {
            Issue.record("Expected a single network verdict, got \(actions)")
        }
    }

    // MARK: - Computed properties

    @Test(
        "isBlocked",
        arguments: [
            (KillswitchVerdict.unknown, false),
            (.allowed, false),
            (.blocked(title: nil, message: nil, updateURL: nil), true),
        ]
    )
    func isBlocked(verdict: KillswitchVerdict, expected: Bool) {
        let state = KillswitchState(verdict: verdict)
        #expect(state.isBlocked == expected)
    }

    @Test(
        "canOpenUpdateURL",
        arguments: [
            (KillswitchVerdict.unknown, false, false, false),
            (.allowed, false, false, false),
            (.blocked(title: nil, message: nil, updateURL: nil), false, false, false),
            (
                .blocked(
                    title: nil, message: nil,
                    updateURL: URL(static: "https://example.com")
                ), true, false, false
            ),
            (
                .blocked(
                    title: nil, message: nil,
                    updateURL: URL(static: "itms-apps://apps.apple.com/app/id123")
                ), true, true, false
            ),
            // Remote config must not be able to open arbitrary schemes.
            (
                .blocked(
                    title: nil, message: nil,
                    updateURL: URL(static: "file:///etc/passwd")
                ), false, false, false
            ),
        ]
    )
    func canOpenUpdateURL(
        verdict: KillswitchVerdict,
        expectedDefault: Bool,
        expectedTVOS: Bool,
        expectedWatchOS: Bool
    ) {
        let state = KillswitchState(verdict: verdict)
        #if os(watchOS)
        #expect(state.canOpenUpdateURL == expectedWatchOS)
        #elseif os(tvOS)
        #expect(state.canOpenUpdateURL == expectedTVOS)
        #else
        #expect(state.canOpenUpdateURL == expectedDefault)
        #endif
    }

    @Test("KillswitchAction Equatable and KillswitchStateObserver convenience properties match")
    func actionEquatableAndObserverProperties() {
        #expect(KillswitchAction.fetch == KillswitchAction.fetch)
        #expect(KillswitchAction.fetch != KillswitchAction.forceFetch)
        #expect(KillswitchAction.fetchFailed("a") == KillswitchAction.fetchFailed("a"))

        let blocked = KillswitchState.makeObserver(
            from: KillswitchState(
                verdict: .blocked(
                    title: nil,
                    message: nil,
                    updateURL: URL(static: "https://example.com/update")
                )
            )
        )
        #expect(blocked.isBlocked == true)
        #if os(watchOS) || os(tvOS)
        #expect(blocked.canOpenUpdateURL == false)
        #else
        #expect(blocked.canOpenUpdateURL == true)
        #endif

        let allowed = KillswitchState.makeObserver(from: KillswitchState(verdict: .allowed))
        #expect(allowed.isBlocked == false)
        #expect(allowed.canOpenUpdateURL == false)
    }

    @Test("fetchFailed sanitizes control characters")
    func fetchFailedSanitizesAndCaps() async throws {
        struct NoisyError: LocalizedError {
            var errorDescription: String? {
                "line1\nline2\t" + String(repeating: "x", count: 600)
            }
        }
        let service = KillswitchService(
            fetch: { throw NoisyError() },
            loadCached: { nil },
            saveCached: { _ in },
            cacheLifetime: .seconds(60)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()
        let actions = try await collectActions(from: plugin.reduce(state: &state, action: .killswitch(.forceFetch)))
        guard case .fetchFailed(let message) = actions.first else {
            Issue.record("Expected fetchFailed, got \(actions)")
            return
        }
        #expect(!message.contains("\n"))
        #expect(!message.contains("\t"))
    }

    @Test("cancelling an in-flight bounded fetch unblocks promptly without waiting for fetchTimeout")
    func cancellationUnblocksBoundedFetchPromptly() async throws {
        let pending = PendingKillswitchFetch(honorsCancellation: false)
        defer { pending.release() }
        let service = KillswitchService(
            fetch: { try await pending.fetch() },
            loadCached: { nil },
            saveCached: { _ in },
            cacheLifetime: .seconds(60),
            fetchTimeout: .seconds(30)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.forceFetch)))

        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await effect { _ in }
        }
        defer { task.cancel() }
        try await pending.waitUntilStarted()

        task.cancel()
        _ = await task.result
        #expect(clock.now - started < .seconds(15))
    }
    @Test("with Observation and store-wired killswitchBlocker modifier compiles")
    func storeWiredBlockerModifier() {
        let service = KillswitchService.mock(
            cached: KillswitchConfig(
                minimumSupportedVersion: "2.0.0",
                blockedTitle: "Update",
                blockedMessage: "Please update",
                updateURL: "https://example.com/update"
            )
        )
        let initialState = KillswitchSliceRoot(
            killswitch: .hydrated(from: service, appVersion: "1.0.0")
        )
        let plugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: service,
            appVersion: { "1.0.0" },
            openURL: { _ in }
        )
        let store = Store(initialState: initialState, reducer: { _, _ in nil }, plugins: [plugin])
        defer { store.cancelEffects() }

        _ = Text("App").killswitchBlocker(
            store: store,
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch
        )
        _ = Text("App").killswitchBlocker(
            store: store,
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch
        ) { title, _, onUpdate in
            Button(title ?? "Update") { onUpdate?() }
        }
    }

    @Test("KillswitchAction Hashable and cancelled fetch skips cache fallback")
    func actionHashableAndCancelledFetchSkipsCacheFallback() async throws {
        let actionSet: Set<KillswitchAction> = [
            .fetch,
            .forceFetch,
            .verdictReceived(.allowed, fromNetwork: true),
            .fetchFailed("err"),
            .fetchCancelled,
            .openUpdateURL,
        ]
        #expect(actionSet.count == 6)

        let service = KillswitchService.mock(
            result: { throw CancellationError() },
            cached: KillswitchConfig(minimumSupportedVersion: "2.0.0")
        )
        let plugin = makePlugin(service: service)
        var state = TestState(killswitch: KillswitchState(verdict: .allowed))
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.forceFetch)))
        let actions = try await collectActions(from: effect)
        #expect(actions == [.fetchCancelled])
        for action in actions {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }
        #expect(state.killswitch.verdict == .allowed)
        #expect(state.killswitch.isFetching == false)
        #expect(state.killswitch.lastFetchError == nil)
    }

    @Test("URLError(.cancelled) dispatches .fetchCancelled without cache fallback and version != 1 fails safely")
    func urlErrorCancelledAndUnsupportedConfigVersion() async throws {
        let cancelledService = KillswitchService(
            fetch: { throw URLError(.cancelled) },
            loadCached: { KillswitchConfig(minimumSupportedVersion: "9.9.9") },
            saveCached: { _ in },
            cacheLifetime: .seconds(60),
            fetchTimeout: .zero
        )
        let cancelledPlugin = makePlugin(service: cancelledService)
        var cancelledState = TestState(killswitch: KillswitchState(verdict: .allowed))
        let cancelledEffect = try #require(
            cancelledPlugin.reduce(state: &cancelledState, action: .killswitch(.forceFetch))
        )
        let cancelledActions = try await collectActions(from: cancelledEffect)
        #expect(cancelledActions == [.fetchCancelled])

        let savedVersions = Mutex<[Int]>([])
        let badVersionService = KillswitchService(
            fetch: { KillswitchConfig(version: 2, minimumSupportedVersion: "9.9.9") },
            loadCached: { KillswitchConfig(version: 2, minimumSupportedVersion: "9.9.9") },
            saveCached: { config in savedVersions.withLock { $0.append(config.version) } },
            cacheLifetime: .seconds(60)
        )
        let badVersionPlugin = makePlugin(service: badVersionService)
        var badState = TestState()
        let badEffect = try #require(
            badVersionPlugin.reduce(state: &badState, action: .killswitch(.forceFetch))
        )
        #expect(badState.killswitch.verdict == .unknown)
        let badActions = try await collectActions(from: badEffect)
        #expect(savedVersions.withLock { $0 }.isEmpty)
        #expect(!badActions.contains { if case .verdictReceived = $0 { true } else { false } })
        #expect(badActions.contains { if case .fetchFailed = $0 { true } else { false } })
    }

    @Test("fresh-window fetch skips unsupported cached version and zero timeout honors post-fetch cancellation")
    func freshFetchSkipsInvalidCacheVersionAndZeroTimeoutChecksCancellation() async throws {
        let networkCalls = Mutex(0)
        let now = Date(timeIntervalSince1970: 1_000)
        let v2Service = KillswitchService(
            fetch: {
                networkCalls.withLock { $0 += 1 }
                return KillswitchConfig(minimumSupportedVersion: "1.0.0")
            },
            loadCached: { KillswitchConfig(version: 2, minimumSupportedVersion: "99.0.0") },
            saveCached: { _ in },
            cacheLifetime: .seconds(60)
        )
        let plugin = KillswitchPlugin<TestState, TestAction>(
            state: \.killswitch,
            action: TestAction.killswitch,
            extractAction: {
                if case .killswitch(let a) = $0 { return a }
                return nil
            },
            service: v2Service,
            appVersion: { "2.0.0" },
            openURL: { _ in },
            now: { now }
        )
        var state = TestState(
            killswitch: KillswitchState(verdict: .allowed, lastFetchedAt: now.addingTimeInterval(-10))
        )
        let fetchEffect = try #require(plugin.reduce(state: &state, action: .killswitch(.fetch)))
        let actions = try await collectActions(from: fetchEffect)
        #expect(networkCalls.withLock { $0 } == 1)
        #expect(actions == [.verdictReceived(.allowed, fromNetwork: true)])

        // Zero fetchTimeout still honors cancellation after fetch() returns unblocked.
        let gate = PendingKillswitchFetch(honorsCancellation: false)
        defer { gate.release() }
        let cancelledService = KillswitchService(
            fetch: { try await gate.fetch() },
            loadCached: { nil },
            saveCached: { _ in },
            cacheLifetime: .seconds(60),
            fetchTimeout: .zero
        )
        let cancelPlugin = makePlugin(service: cancelledService)
        var cancelState = TestState()
        let cancelEffect = try #require(
            cancelPlugin.reduce(state: &cancelState, action: .killswitch(.forceFetch))
        )
        let fetchTask = Task { try await collectActions(from: cancelEffect) }
        defer { fetchTask.cancel() }
        try await gate.waitUntilStarted()
        fetchTask.cancel()
        gate.release()
        let cancelledActions = try await fetchTask.value
        #expect(cancelledActions == [.fetchCancelled])
    }

    @Test("forceFetch supersedes a stalled fetch and ignores late stale results")
    func forceFetchSupersedesStalledFetch() async throws {
        let stalledGate = PendingKillswitchFetch(honorsCancellation: false)
        defer { stalledGate.release() }
        let fetchCount = Mutex(0)
        let service = KillswitchService(
            fetch: {
                let n = fetchCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                if n == 1 {
                    return try await stalledGate.fetch()
                }
                return KillswitchConfig(minimumSupportedVersion: "99.0.0")
            },
            loadCached: { nil },
            saveCached: { _ in },
            cacheLifetime: .seconds(3600),
            fetchTimeout: .seconds(30)
        )
        let plugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: service,
            appVersion: { "1.0.0" },
            openURL: { _ in }
        )
        let store = Store(initialState: KillswitchSliceRoot(), reducer: { _, _ in nil }, plugins: [plugin])
        defer { store.cancelEffects() }

        store.send(.killswitch(.fetch))
        try await stalledGate.waitUntilStarted()
        #expect(store.killswitch.isFetching == true)

        // Dispatching forceFetch cancels the stalled fetch and runs the new request.
        store.send(.killswitch(.forceFetch))
        let fetchDeadline = ContinuousClock.now + .seconds(10)
        while store.killswitch.isFetching, ContinuousClock.now < fetchDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.killswitch.isBlocked == true)
        #expect(store.killswitch.isFetching == false)

        // Even if the superseded fetch finishes later, it cannot overwrite the newer verdict.
        stalledGate.release()
        try await Task.sleep(for: .milliseconds(25))
        #expect(store.killswitch.isBlocked == true)
    }

    @Test("TestStore equality ignores internal custom URL opener state")
    func testStoreIgnoresHasCustomURLOpener() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_000_000)
        let plugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: .mock(),
            appVersion: { "1.0.0" },
            openURL: { _ in },
            now: { fixedNow }
        )
        let testStore = TestStore(
            initialState: KillswitchSliceRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        #expect(testStore.store.observer.killswitch.hasCustomURLOpener == true)
        let blocked = KillswitchVerdict.blocked(title: nil, message: "Update", updateURL: nil)
        try testStore.send(.killswitch(.verdictReceived(blocked, fromNetwork: true))) {
            $0.killswitch = KillswitchState(verdict: blocked, lastFetchedAt: fixedNow)
        }
        try await testStore.finish(timeout: .seconds(10))
    }

    @Test("superseded fetch neither calls saveCached nor overwrites failureLog")
    func supersededFetchSkipsSaveCachedAndFailureLog() async throws {
        let staleGate = PendingKillswitchFetch(honorsCancellation: false)
        defer { staleGate.release() }
        let errorGate = PendingKillswitchFetch(honorsCancellation: false)
        defer { errorGate.release() }
        let savedVersions = Mutex<[String]>([])
        let fetchIndex = Mutex(0)
        struct BoomError: LocalizedError {
            var errorDescription: String? { "stale-network-failure" }
        }
        let service = KillswitchService(
            fetch: {
                let n = fetchIndex.withLock { c -> Int in
                    c += 1
                    return c
                }
                if n == 1 {
                    return try await staleGate.fetch()
                }
                if n == 2 {
                    _ = try await errorGate.fetch()
                    throw BoomError()
                }
                return KillswitchConfig(minimumSupportedVersion: "1.0.0")
            },
            loadCached: { nil },
            saveCached: { config in
                savedVersions.withLock { $0.append(config.minimumSupportedVersion ?? "") }
            },
            cacheLifetime: .seconds(3600),
            fetchTimeout: .seconds(30)
        )
        let plugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: service,
            appVersion: { "2.0.0" },
            openURL: { _ in }
        )
        let store = Store(initialState: KillswitchSliceRoot(), reducer: { _, _ in nil }, plugins: [plugin])
        defer { store.cancelEffects() }

        store.send(.killswitch(.forceFetch))
        try await staleGate.waitUntilStarted()

        // Supersede with a failing fetch, then supersede again with a healthy fetch.
        store.send(.killswitch(.forceFetch))
        try await errorGate.waitUntilStarted()
        store.send(.killswitch(.forceFetch))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))

        #expect(savedVersions.withLock { $0 } == ["1.0.0"])

        // Releasing both earlier superseded tasks must not call saveCached or pollute failureLog.
        staleGate.release()
        errorGate.release()
        try await Task.sleep(for: .milliseconds(25))
        #expect(savedVersions.withLock { $0 } == ["1.0.0"])
        #expect(plugin.failureLog.lastLogged == nil)

        // An uncancelled fetch (`fetchTimeout: .zero`) superseded by a manual `.verdictReceived`
        // also skips `saveCached` and `failureLog` when the parked fetch later settles.
        let uncancelledGate = PendingKillswitchFetch(honorsCancellation: false)
        defer { uncancelledGate.release() }
        let uncancelledFailGate = PendingKillswitchFetch(honorsCancellation: false)
        defer { uncancelledFailGate.release() }
        let uncancelledIndex = Mutex(0)
        let uncancelledSaved = Mutex<[String]>([])
        let uncancelledService = KillswitchService(
            fetch: {
                let idx = uncancelledIndex.withLock { count -> Int in
                    count += 1
                    return count
                }
                if idx == 1 {
                    return try await uncancelledGate.fetch()
                }
                _ = try await uncancelledFailGate.fetch()
                throw BoomError()
            },
            loadCached: { nil },
            saveCached: { config in
                uncancelledSaved.withLock { $0.append(config.minimumSupportedVersion ?? "") }
            },
            cacheLifetime: .seconds(3600),
            fetchTimeout: .zero
        )
        let uncancelledPlugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: uncancelledService,
            appVersion: { "2.0.0" },
            openURL: { _ in }
        )
        let uncancelledStore = Store(
            initialState: KillswitchSliceRoot(),
            reducer: { _, _ in nil },
            plugins: [uncancelledPlugin]
        )
        defer { uncancelledStore.cancelEffects() }

        uncancelledStore.send(.killswitch(.forceFetch))
        try await uncancelledGate.waitUntilStarted()
        uncancelledStore.send(.killswitch(.verdictReceived(.allowed, fromNetwork: true)))
        uncancelledGate.release()
        #expect(try await uncancelledStore.waitForEffects(timeout: .seconds(10)))
        #expect(uncancelledSaved.withLock { $0 }.isEmpty)

        uncancelledStore.send(.killswitch(.forceFetch))
        try await uncancelledFailGate.waitUntilStarted()
        uncancelledStore.send(.killswitch(.verdictReceived(.allowed, fromNetwork: true)))
        uncancelledFailGate.release()
        #expect(try await uncancelledStore.waitForEffects(timeout: .seconds(10)))
        #expect(uncancelledPlugin.failureLog.lastLogged == nil)

        // Verify CacheWriter prevents a superseded fetch that passed MainActor.run from
        // overwriting a newer emergency .blocked .forceFetch in memory or on disk.
        let allowedConfig = KillswitchConfig(minimumSupportedVersion: "1.0.0")
        let blockedConfig = KillswitchConfig(minimumSupportedVersion: "9.9.9")

        // Case 1: .fetch enters CacheWriter.saveCached before .forceFetch supersedes; CacheWriter
        // serializes .forceFetch strictly after .fetch so blockedConfig remains authoritative.
        let raceDisk = Mutex<KillswitchConfig?>(nil)
        let savedOrder = Mutex<[String]>([])
        let callIndex = Mutex(0)
        let enteredSave = AsyncStream<Void>.makeStream()
        let secondFetchStarted = AsyncStream<Void>.makeStream()
        let allowSaveToFinish = DispatchSemaphore(value: 0)
        let saveWaitResult = Mutex<DispatchTimeoutResult?>(nil)
        let raceService = KillswitchService(
            fetch: {
                let call = callIndex.withLock { c -> Int in
                    c += 1
                    return c
                }
                if call == 2 {
                    secondFetchStarted.continuation.yield()
                    return blockedConfig
                }
                return allowedConfig
            },
            loadCached: { raceDisk.withLock { $0 } },
            saveCached: { config in
                let version = config.minimumSupportedVersion ?? ""
                let isFirstSave = savedOrder.withLock { list in
                    let first = list.isEmpty
                    list.append("start:\(version)")
                    return first
                }
                if isFirstSave {
                    enteredSave.continuation.yield()
                    let waitResult = allowSaveToFinish.wait(timeout: .now() + .seconds(30))
                    saveWaitResult.withLock { $0 = waitResult }
                }
                raceDisk.withLock { $0 = config }
                savedOrder.withLock { $0.append("end:\(version)") }
            },
            cacheLifetime: .seconds(3600)
        )
        let racePlugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: raceService,
            appVersion: { "2.0.0" },
            openURL: { _ in }
        )
        let raceStore = Store(
            initialState: KillswitchSliceRoot(),
            reducer: { _, _ in nil },
            plugins: [racePlugin]
        )
        defer {
            enteredSave.continuation.finish()
            secondFetchStarted.continuation.finish()
            allowSaveToFinish.signal()
            raceStore.cancelEffects()
        }
        raceStore.send(.killswitch(.fetch))
        try await awaitKillswitchSignal(enteredSave.stream)
        racePlugin.failureLog.failed(URLError(.timedOut), endpoint: nil)
        raceStore.send(.killswitch(.forceFetch))
        try await awaitKillswitchSignal(secondFetchStarted.stream)
        let logResetDeadline = ContinuousClock.now + .seconds(10)
        while racePlugin.failureLog.lastLogged != nil, ContinuousClock.now < logResetDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(racePlugin.failureLog.lastLogged == nil)
        try await Task.sleep(for: .milliseconds(25))
        #expect(savedOrder.withLock { $0 } == ["start:1.0.0"])
        allowSaveToFinish.signal()
        #expect(try await raceStore.waitForEffects(timeout: .seconds(10)))
        #expect(saveWaitResult.withLock { $0 } == .success)
        #expect(
            savedOrder.withLock { $0 }
                == ["start:1.0.0", "end:1.0.0", "start:9.9.9", "end:9.9.9"]
        )
        #expect(raceDisk.withLock { $0 }?.minimumSupportedVersion == "9.9.9")
        #expect(raceStore.killswitch.isBlocked)

        // Case 2: uncancelled .fetch blocked on fetch1Gate is superseded by .forceFetch before reaching CacheWriter.
        let fetch1Gate = PendingKillswitchFetch(honorsCancellation: false)
        defer { fetch1Gate.release() }
        let disk2 = Mutex<KillswitchConfig?>(nil)
        let order2 = Mutex<[String]>([])
        let index2 = Mutex(0)
        let service2 = KillswitchService(
            fetch: {
                let call = index2.withLock { c -> Int in
                    c += 1
                    return c
                }
                if call == 1 { return try await fetch1Gate.fetch() }
                return blockedConfig
            },
            loadCached: { disk2.withLock { $0 } },
            saveCached: { config in
                disk2.withLock { $0 = config }
                order2.withLock { $0.append(config.minimumSupportedVersion ?? "") }
            },
            cacheLifetime: .seconds(3600)
        )
        let plugin2 = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: service2,
            appVersion: { "2.0.0" },
            openURL: { _ in }
        )
        let store2 = Store(initialState: KillswitchSliceRoot(), reducer: { _, _ in nil }, plugins: [plugin2])
        defer { store2.cancelEffects() }
        store2.send(.killswitch(.fetch))
        try await fetch1Gate.waitUntilStarted()
        store2.send(.killswitch(.forceFetch))
        #expect(try await store2.waitForEffects(timeout: .seconds(10)))
        fetch1Gate.release(returning: allowedConfig)
        try await Task.sleep(for: .milliseconds(25))
        #expect(order2.withLock { $0 } == ["9.9.9"])
        #expect(disk2.withLock { $0 }?.minimumSupportedVersion == "9.9.9")
        #expect(store2.killswitch.isBlocked)
    }

    @Test("openUpdateURL invokes openURL using platform or custom opener rules")
    func openUpdateURLDispatchesOpener() async throws {
        let openedCustom = Mutex<[URL]>([])
        let pluginWithCustom = KillswitchPlugin<TestState, TestAction>(
            state: \.killswitch,
            action: TestAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: .mock(),
            appVersion: { "1.0.0" },
            openURL: { url in openedCustom.withLock { $0.append(url) } }
        )
        let httpsURL = URL(static: "https://example.com/update")
        var state = TestState(
            killswitch: KillswitchState(
                verdict: .blocked(title: nil, message: nil, updateURL: httpsURL)
            )
        )
        let effect = try #require(pluginWithCustom.reduce(state: &state, action: .killswitch(.openUpdateURL)))
        try await effect { _ in }
        #expect(openedCustom.withLock { $0 } == [httpsURL])

        // Unsafe URL is ignored even with a custom openURL closure.
        var unsafeState = TestState(
            killswitch: KillswitchState(
                verdict: .blocked(title: nil, message: nil, updateURL: URL(static: "file:///etc/passwd"))
            )
        )
        #expect(pluginWithCustom.reduce(state: &unsafeState, action: .killswitch(.openUpdateURL)) == nil)
    }

    @Test("direct task cancellation while CacheWriter saves emits fetchCancelled and clears isFetching")
    func directTaskCancelDuringCacheSaveEmitsFetchCancelled() async throws {
        let (enteredSave, enteredSaveCont) = AsyncStream<Void>.makeStream()
        let releaseSave = DispatchSemaphore(value: 0)
        let saveCount = Mutex(0)
        defer {
            enteredSaveCont.finish()
            releaseSave.signal()
        }
        let service = KillswitchService(
            fetch: { KillswitchConfig() },
            loadCached: { nil },
            saveCached: { _ in
                saveCount.withLock { $0 += 1 }
                enteredSaveCont.yield()
                _ = releaseSave.wait(timeout: .now() + .seconds(30))
            },
            cacheLifetime: .seconds(60)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.fetch)))
        #expect(state.killswitch.isFetching == true)

        let fetchTask = Task { try await collectActions(from: effect) }
        defer { fetchTask.cancel() }
        try await awaitKillswitchSignal(enteredSave)
        fetchTask.cancel()
        releaseSave.signal()

        let actions = try await fetchTask.value
        #expect(saveCount.withLock { $0 } == 1)
        #expect(actions == [.fetchCancelled])
        for action in actions {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }
        #expect(state.killswitch.isFetching == false)
        #expect(state.killswitch.lastFetchError == nil)
        #expect(plugin.reduce(state: &state, action: .killswitch(.fetch)) != nil)
    }

    @Test("direct task cancellation after non-cancellation fetch error emits fetchCancelled instead of cache fallback")
    func directTaskCancelAfterFetchFailureEmitsFetchCancelled() async throws {
        let (ready, readyCont) = AsyncStream<Void>.makeStream()
        defer { readyCont.finish() }
        let taskBox = Mutex<Task<[KillswitchAction], any Error>?>(nil)
        let loadCalls = Mutex(0)
        let cachedConfig = KillswitchConfig(
            version: 1,
            minimumSupportedVersion: "9.9.9",
            blockedMessage: "blocked"
        )
        let service = KillswitchService(
            fetch: { throw URLError(.notConnectedToInternet) },
            loadCached: {
                let call = loadCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                if call == 1 {
                    return nil
                }
                taskBox.withLock { $0 }?.cancel()
                return cachedConfig
            },
            saveCached: { _ in },
            cacheLifetime: .seconds(60)
        )
        let plugin = makePlugin(service: service)
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.fetch)))
        #expect(state.killswitch.isFetching == true)

        let fetchTask = Task {
            try await awaitKillswitchSignal(ready)
            return try await collectActions(from: effect)
        }
        defer { fetchTask.cancel() }
        taskBox.withLock { $0 = fetchTask }
        readyCont.yield()

        let actions = try await fetchTask.value
        #expect(loadCalls.withLock { $0 } == 2)
        #expect(actions == [.fetchCancelled])
        #expect(plugin.failureLog.lastLogged == nil)
        for action in actions {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }
        #expect(state.killswitch.isFetching == false)
        #expect(state.killswitch.verdict == .unknown)
        #expect(state.killswitch.lastFetchError == nil)
    }

    @Test("cancelled openUpdateURL skips openURL on store and direct cancellation")
    func cancelledOpenUpdateURLSkipsOpenURL() async throws {
        let opened = Mutex<[URL]>([])
        let updateURL = try #require(URL(string: "https://example.com/update"))
        let initialState = KillswitchSliceRoot(
            killswitch: KillswitchState(
                verdict: .blocked(title: "Update", message: "Required", updateURL: updateURL)
            )
        )
        let plugin = KillswitchPlugin<KillswitchSliceRoot, KillswitchUndoAction>(
            state: \.killswitch,
            action: KillswitchUndoAction.killswitch,
            extractAction: { if case .killswitch(let a) = $0 { a } else { nil } },
            service: .mock(),
            appVersion: { "1.0.0" },
            openURL: { url in opened.withLock { $0.append(url) } }
        )

        let store = Store(
            initialState: initialState,
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }
        store.send(.killswitch(.openUpdateURL))
        store.cancelEffects()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(opened.withLock { $0 }.isEmpty)

        var state = initialState
        let effect = try #require(plugin.reduce(state: &state, action: .killswitch(.openUpdateURL)))
        let task = Task { @MainActor in
            try await effect { _ in }
        }
        task.cancel()
        try await task.value
        #expect(opened.withLock { $0 }.isEmpty)
    }

    @Test("partial clock rollback past monotonic cacheLifetime triggers network fetch instead of pinning cache")
    func partialClockRollbackDoesNotPinCachePastMonotonicLifetime() async throws {
        let startWall = Date(timeIntervalSince1970: 1_700_000_000)
        let wallClock = Mutex(startWall)
        let monoBase = ContinuousClock.now
        let monotonicClock = Mutex(monoBase)
        let networkCalls = Mutex(0)
        let config = KillswitchConfig()
        let service = KillswitchService.mock(
            result: {
                networkCalls.withLock { $0 += 1 }
                return config
            },
            cached: config,
            cacheLifetime: .seconds(3_600)
        )
        let plugin = KillswitchPlugin<TestState, TestAction>(
            state: \.killswitch,
            action: TestAction.killswitch,
            extractAction: {
                guard case .killswitch(let a) = $0 else { return nil }
                return a
            },
            service: service,
            appVersion: { "1.0.0" },
            openURL: { _ in },
            now: { wallClock.withLock { $0 } }
        )
        plugin.monotonicNow = { monotonicClock.withLock { $0 } }

        var state = TestState()
        let initialEffect = try #require(plugin.reduce(state: &state, action: .killswitch(.fetch)))
        let initialActions = try await collectActions(from: initialEffect)
        for action in initialActions {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }
        #expect(networkCalls.withLock { $0 } == 1)

        // Monotonic time exceeds cacheLifetime (+3601s), while wall clock only sits +1800s ahead of lastFetchedAt.
        wallClock.withLock { $0 = startWall.addingTimeInterval(1_800) }
        monotonicClock.withLock { $0 = monoBase.advanced(by: .seconds(3_601)) }

        let nextEffect = plugin.reduce(state: &state, action: .killswitch(.fetch))
        let nextActions = try await collectActions(from: nextEffect)
        for action in nextActions {
            _ = plugin.reduce(state: &state, action: .killswitch(action))
        }
        #expect(networkCalls.withLock { $0 } == 2)
    }
}

/// Models a callback that stays pending until cancellation or explicit cleanup.
private struct KillswitchTestTimeoutError: Error {}

private final class PendingKillswitchFetch: Sendable {
    private struct State {
        var continuation: CheckedContinuation<KillswitchConfig, any Error>?
        var cancelled = false
        var released = false
    }
    private let state = Mutex(State())
    private let honorsCancellation: Bool
    private let registration = AsyncStream<Void>.makeStream()
    var started: AsyncStream<Void> { registration.stream }
    var wasCancelled: Bool { state.withLock { $0.cancelled } }

    init(honorsCancellation: Bool) { self.honorsCancellation = honorsCancellation }

    func fetch() async throws -> KillswitchConfig {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<KillswitchConfig, any Error>? = state.withLock { state in
                    if state.cancelled && honorsCancellation { return .failure(CancellationError()) }
                    if state.released { return .success(KillswitchConfig()) }
                    state.continuation = continuation
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
                registration.continuation.yield()
            }
        } onCancel: {
            let continuation = state.withLock { state in
                state.cancelled = true
                guard self.honorsCancellation else { return nil as CheckedContinuation<KillswitchConfig, any Error>? }
                defer { state.continuation = nil }
                return state.continuation
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func release(returning config: KillswitchConfig = KillswitchConfig()) {
        let continuation = state.withLock { state in
            state.released = true
            defer { state.continuation = nil }
            return state.continuation
        }
        continuation?.resume(returning: config)
    }

    func waitUntilStarted(timeout: Duration = .seconds(10)) async throws {
        try await awaitKillswitchSignal(started, timeout: timeout)
    }
}

private func awaitKillswitchSignal(
    _ stream: AsyncStream<Void>,
    timeout: Duration = .seconds(10)
) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            guard await iterator.next() != nil else {
                throw KillswitchTestTimeoutError()
            }
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw KillswitchTestTimeoutError()
        }
        defer { group.cancelAll() }
        _ = try await group.next()
    }
}
