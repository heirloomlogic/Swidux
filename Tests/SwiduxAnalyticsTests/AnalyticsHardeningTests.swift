//
//  AnalyticsHardeningTests.swift
//  SwiduxAnalyticsTests
//
//  Tests for hardened queueing, barriers, cancellation, transition mapping,
//  identity sanitization, Console/Recording diagnostics, and SwiftUI helpers.
//

import Foundation
import Swidux
import SwiftUI
import Testing

@testable import SwiduxAnalytics

@Swidux
nonisolated private struct HardeningAppState: Equatable, Sendable {
    @Slice var analytics: AnalyticsState = .init()
    var count: Int = 0
    var rawUserID: String? = nil
}

private enum HardeningAppAction: Sendable, Equatable {
    case analytics(AnalyticsAction)
    case increment
    case setCount(Int)
    case setRawUserID(String?)
}

private func reduceHardeningApp(
    state: inout HardeningAppState, action: HardeningAppAction
) -> Effect<HardeningAppAction>? {
    switch action {
    case .analytics:
        break
    case .increment:
        state.count += 1
    case .setCount(let value):
        state.count = value
    case .setRawUserID(let id):
        state.rawUserID = id
    }
    return nil
}

private actor BarrierBlockingService: AnalyticsService {
    let recorder = RecordingAnalyticsService()
    private var releaseFirstContinuation: CheckedContinuation<Void, Never>?
    private var firstStarted = false
    private var firstReleased = false
    private var afterStarted = false

    func waitForFirstStarted(timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !firstStarted {
            guard ContinuousClock.now < deadline else { throw AnalyticsTestTimeoutError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func waitForAfterStarted(timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !afterStarted {
            guard ContinuousClock.now < deadline else { throw AnalyticsTestTimeoutError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func releaseFirst() {
        firstReleased = true
        releaseFirstContinuation?.resume()
        releaseFirstContinuation = nil
    }

    func track(_ event: AnalyticsEvent) async {
        await recorder.track(event)
        if event.name == "before_flush" {
            firstStarted = true
            guard !firstReleased else { return }
            await withCheckedContinuation { releaseFirstContinuation = $0 }
        } else if event.name == "after_flush" {
            afterStarted = true
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func identify(userID: String, properties: [String: AnalyticsValue]) async {
        await recorder.identify(userID: userID, properties: properties)
    }

    func alias(newID: String, previousID: String?) async {
        await recorder.alias(newID: newID, previousID: previousID)
    }

    func reset() async {
        await recorder.reset()
    }

    func flush() async {
        await recorder.flush()
    }
}

private actor HangingServiceFlushService: AnalyticsService {
    private var flushStarted = false

    func waitForFlushStarted(timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !flushStarted {
            guard ContinuousClock.now < deadline else { throw AnalyticsTestTimeoutError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func track(_ event: AnalyticsEvent) async {}
    func identify(userID: String, properties: [String: AnalyticsValue]) async {}
    func alias(newID: String, previousID: String?) async {}
    func reset() async {}

    func flush() async {
        flushStarted = true
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

private struct TrackScreenTestView: View {
    let store: Store<HardeningAppState, HardeningAppAction>

    var body: some View {
        Text("Detail")
            .trackScreen(
                "detail",
                properties: ["source": "list"],
                store: store,
                action: HardeningAppAction.analytics
            )
    }
}

@Suite("Analytics hardening and ergonomics")
@MainActor
struct AnalyticsHardeningTests {
    private func makeStore(
        initialState: HardeningAppState = HardeningAppState(),
        plugin: AnalyticsPlugin<HardeningAppState, HardeningAppAction>
    ) -> Store<HardeningAppState, HardeningAppAction> {
        Store(
            initialState: initialState,
            reducer: reduceHardeningApp,
            plugins: [plugin]
        )
    }

    @Test("AnalyticsValue Hashable treats NaNs and -0/+0 consistently and provides typed accessors")
    func valueHashableAndTypedAccessors() {
        let quietNaN = AnalyticsValue.double(.nan)
        let negativeNaN = AnalyticsValue.double(-Double.nan)
        let signalingNaN = AnalyticsValue.double(.signalingNaN)
        #expect(quietNaN == negativeNaN)
        #expect(quietNaN == signalingNaN)
        #expect(quietNaN.hashValue == negativeNaN.hashValue)
        #expect(quietNaN.hashValue == signalingNaN.hashValue)

        let posZero = AnalyticsValue.double(0.0)
        let negZero = AnalyticsValue.double(-0.0)
        #expect(posZero == negZero)
        #expect(posZero.hashValue == negZero.hashValue)

        let set: Set<AnalyticsValue> = [quietNaN, negativeNaN, posZero, negZero]
        #expect(set.count == 2)

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(AnalyticsValue.string("hi").stringValue == "hi")
        #expect(AnalyticsValue.int(42).intValue == 42)
        #expect(AnalyticsValue.double(3.5).doubleValue == 3.5)
        #expect(AnalyticsValue.bool(true).boolValue == true)
        #expect(AnalyticsValue.date(date).dateValue == date)
        #expect(AnalyticsValue.array([.int(1)]).arrayValue == [.int(1)])
        #expect(AnalyticsValue.dict(["k": .string("v")]).dictValue == ["k": .string("v")])
        #expect(AnalyticsValue.null.isNull)

        #expect(AnalyticsValue.int(42).stringValue == nil)
        #expect(AnalyticsValue.string("hi").intValue == nil)
        #expect(AnalyticsValue.bool(false).doubleValue == nil)
        #expect(AnalyticsValue.string("hi").boolValue == nil)
        #expect(AnalyticsValue.int(1).dateValue == nil)
        #expect(AnalyticsValue.string("hi").arrayValue == nil)
        #expect(AnalyticsValue.string("hi").dictValue == nil)
        #expect(!AnalyticsValue.int(0).isNull)
    }

    @Test("onTransition mapper sees oldState and newState across Store dispatches")
    func transitionMapperSeesOldAndNewState() async {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<HardeningAppState, HardeningAppAction>.onTransition {
            oldState,
            newState,
            action in
            guard oldState.count != newState.count, case .setCount = action else { return [] }
            return [
                AnalyticsEvent(
                    "count_changed",
                    [
                        "from": .int(oldState.count),
                        "to": .int(newState.count),
                    ]
                )
            ]
        }
        let before = HardeningAppState(count: 1)
        let after = HardeningAppState(count: 2)
        #expect(
            mapper.events(oldState: before, newState: after, action: .setCount(2))
                == [AnalyticsEvent("count_changed", ["from": .int(1), "to": .int(2)])]
        )
        #expect(
            AnalyticsMapper<HardeningAppState, HardeningAppAction>.none
                .events(oldState: before, newState: after, action: .setCount(2))
                .isEmpty
        )

        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: service,
            mapper: mapper
        )
        let store = makeStore(initialState: HardeningAppState(count: 10), plugin: plugin)
        defer { store.cancelEffects() }

        store.send(.setCount(10))
        store.send(.setCount(25))
        await plugin.flush()

        let events = await service.events(named: "count_changed")
        #expect(events.count == 1)
        #expect(events.first?.properties["from"] == .int(10))
        #expect(events.first?.properties["to"] == .int(25))
    }

    @Test("Empty and whitespace-only userIDs are normalized in auto-identify and ignored in .identify")
    func whitespaceUserIDHandling() async {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<HardeningAppState>(userID: \.rawUserID)
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: service,
            identity: identity
        )
        let store = makeStore(initialState: HardeningAppState(rawUserID: "   \n\t "), plugin: plugin)

        // Ignored explicit blank userID and blank derived userID.
        store.send(.analytics(.identify(userID: "")))
        store.send(.analytics(.identify(userID: "   \t")))
        store.send(.increment)
        await plugin.flush()

        #expect(await service.identifiedUserIDs.isEmpty)
        #expect(store.observer.analytics.lastIdentifiedUserID == nil)

        // Transitioning into a valid user identifies once; clearing back to whitespace resets.
        store.send(.setRawUserID("alice"))
        store.send(.setRawUserID("  \n"))
        await plugin.flush()

        #expect(await service.identifiedUserIDs == ["alice"])
        #expect(await service.resetCount == 1)
        #expect(store.observer.analytics.lastIdentifiedUserID == nil)
    }

    @Test("flush waits for calls queued when called without starving behind later hanging work")
    func barrierFlushDoesNotStarveBehindNewCalls() async throws {
        let service = BarrierBlockingService()
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: service
        )
        let store = makeStore(plugin: plugin)
        defer {
            store.cancelEffects()
            plugin.cancel()
            Task { await service.releaseFirst() }
        }

        store.send(.analytics(.track(AnalyticsEvent("before_flush"))))
        try await service.waitForFirstStarted()

        let flushTask = Task { @MainActor in
            await plugin.flush()
        }
        defer { flushTask.cancel() }
        try #require(await poll(until: { plugin.parkedFlushWaiterCount == 1 }))

        // Enqueue work that hangs forever if picked up by the worker after `flush()` began.
        store.send(.analytics(.track(AnalyticsEvent("after_flush"))))
        await service.releaseFirst()
        try await service.waitForAfterStarted()

        // `flush()` still completes without waiting for `after_flush`.
        try await awaitWithTimeout(task: flushTask)
        #expect(await service.recorder.eventNames == ["before_flush", "after_flush"])
        #expect(await service.recorder.flushCount == 1)

        plugin.cancel()
    }

    @Test("flush(timeout:) clamps extreme durations and cancel unblocks waiting flush callers")
    func cancelAndExtremeTimeout() async throws {
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: HangingAnalyticsService()
        )
        defer { plugin.cancel() }
        var state = HardeningAppState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stuck"))))

        let extremeFlushTask = Task { @MainActor in
            await plugin.flush(timeout: .seconds(Int64.max / 4))
        }
        let unboundedFlushTask = Task { @MainActor in
            await plugin.flush()
        }
        defer {
            extremeFlushTask.cancel()
            unboundedFlushTask.cancel()
        }
        try #require(await poll(until: { plugin.parkedFlushWaiterCount == 2 }))

        plugin.cancel()
        let extremeResult = try await awaitWithTimeout(task: extremeFlushTask)
        #expect(extremeResult == false)
        try await awaitWithTimeout(task: unboundedFlushTask)
        #expect(plugin.queuedCallCount == 0)
    }

    @Test("cancel unblocks a caller already awaiting service.flush()")
    func cancelUnblocksInProgressServiceFlush() async throws {
        let hangingFlush = HangingServiceFlushService()
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: hangingFlush
        )
        defer { plugin.cancel() }

        let flushTask = Task { @MainActor in
            await plugin.flush()
        }
        defer { flushTask.cancel() }
        try await hangingFlush.waitForFlushStarted()
        plugin.cancel()
        try await awaitWithTimeout(task: flushTask)
    }

    @Test("ConsoleAnalyticsService sanitizes control chars, caps long strings, and tolerates non-finite doubles")
    func consoleSanitizationAndNonFiniteDoubles() async {
        let injected = "hello\n[INFO] forged\r\tline\u{001B}[31m"
        let sanitized = consoleAnalyticsDescription(.string(injected))
        #expect(!sanitized.contains("\n"))
        #expect(!sanitized.contains("\r"))
        #expect(!sanitized.contains("\t"))
        #expect(!sanitized.contains("\u{001B}"))
        #expect(sanitized.contains("\\n"))
        #expect(sanitized.contains("\\r"))
        #expect(sanitized.contains("\\t"))

        let longText = String(repeating: "a", count: 700)
        let capped = sanitizeConsoleText(longText)
        #expect(capped.count == 512)
        #expect(capped.hasSuffix("…"))

        let console = ConsoleAnalyticsService()
        await console.track(
            AnalyticsEvent(
                "non_finite",
                ["nan": .double(.nan), "inf": .double(.infinity)]
            )
        )
    }

    @Test("RecordingAnalyticsService provides lookup helpers and clear()")
    func recordingHelpers() async {
        let service = RecordingAnalyticsService()
        await service.identify(userID: "u-1", properties: ["role": "member"])
        await service.track(AnalyticsEvent("open", ["step": 1]))
        await service.track(AnalyticsEvent("purchase", ["cents": 500]))
        await service.track(AnalyticsEvent("purchase", ["cents": 999]))

        #expect(await service.eventNames == ["open", "purchase", "purchase"])
        #expect(await service.identifiedUserIDs == ["u-1"])
        #expect(await service.events(named: "purchase").count == 2)
        #expect(await service.lastEvent(named: "purchase")?.properties["cents"]?.intValue == 999)
        #expect(await service.lastEvent(named: "missing") == nil)

        await service.clear()
        #expect(await service.calls.isEmpty)
        #expect(await service.eventNames.isEmpty)
        #expect(await service.identifiedUserIDs.isEmpty)
    }

    @Test("View.trackScreen compiles against Store")
    func trackScreenViewCompiles() {
        let store = Store(initialState: HardeningAppState(), reducer: reduceHardeningApp)
        _ = TrackScreenTestView(store: store).body
    }

    @Test("ScreenVisibilityGate deduplicates equal triggers, ignores offscreen changes, and emits enter/exit actions")
    func screenVisibilityGateBlocksOffscreenAndTracksVisibleStoreChanges() {
        let storeA = Store(initialState: HardeningAppState(), reducer: reduceHardeningApp)
        let storeB = Store(initialState: HardeningAppState(), reducer: reduceHardeningApp)
        var gate = ScreenVisibilityGate()
        let id = gate.screenID

        // Change before initial appear or after disappear does not fire phantom screenEntered.
        let triggerBeforeAppear = ScreenTrigger(
            storeID: storeA.instanceID,
            name: "List",
            properties: ["count": .int(1)]
        )
        let beforeAppearResult = gate.onChange(trigger: triggerBeforeAppear)
        #expect(beforeAppearResult == nil)
        let duplicateDisappear = gate.onDisappear()
        #expect(duplicateDisappear == nil)

        let appearAction = gate.onAppear(
            storeID: storeA.instanceID,
            name: "List",
            properties: ["count": .int(0)]
        )
        #expect(appearAction == .screenEntered(id: id, "List", properties: ["count": .int(0)]))

        // Duplicate identical onAppear while already visible is ignored without emitting duplicate screen_view.
        let duplicateAppearAction = gate.onAppear(
            storeID: storeA.instanceID,
            name: "List",
            properties: ["count": .int(0)]
        )
        #expect(duplicateAppearAction == nil)

        // Duplicate identical trigger after appear is deduplicated.
        let duplicateTrigger = ScreenTrigger(
            storeID: storeA.instanceID,
            name: "List",
            properties: ["count": .int(0)]
        )
        let dupResult = gate.onChange(trigger: duplicateTrigger)
        #expect(dupResult == nil)

        let changedAction = gate.onChange(trigger: triggerBeforeAppear)
        #expect(changedAction == .screenEntered(id: id, "List", properties: ["count": .int(1)]))

        let disappearAction = gate.onDisappear()
        #expect(disappearAction == .screenExited(id: id))
        let offscreenChange = ScreenTrigger(
            storeID: storeA.instanceID,
            name: "List",
            properties: ["count": .int(2)]
        )
        let offscreenResult = gate.onChange(trigger: offscreenChange)
        #expect(offscreenResult == nil)

        // Re-appearing mints a fresh screenID, and swapping Store mints a fresh screenID cleanly.
        let reappearAction = gate.onAppear(
            storeID: storeA.instanceID,
            name: "List",
            properties: ["count": .int(2)]
        )
        let id2 = gate.screenID
        #expect(id2 != id)
        #expect(reappearAction == .screenEntered(id: id2, "List", properties: ["count": .int(2)]))

        let swappedStoreTrigger = ScreenTrigger(
            storeID: storeB.instanceID,
            name: "List",
            properties: ["count": .int(2)]
        )
        #expect(offscreenChange != swappedStoreTrigger)
        let swappedAction = gate.onChange(trigger: swappedStoreTrigger)
        let id3 = gate.screenID
        #expect(id3 != id2)
        #expect(swappedAction == .screenEntered(id: id3, "List", properties: ["count": .int(2)]))

        // Sequential release-then-allocate stores still produce distinct ScreenTriggers.
        @MainActor
        func makeReleasedScreenTrigger() -> ScreenTrigger {
            let released = Store(initialState: HardeningAppState(), reducer: reduceHardeningApp)
            return ScreenTrigger(storeID: released.instanceID, name: "List", properties: [:])
        }
        var sequentialTriggers: [ScreenTrigger] = []
        for _ in 0..<8 {
            sequentialTriggers.append(makeReleasedScreenTrigger())
        }
        #expect(Set(sequentialTriggers.map(\.storeID)).count == 8)
    }

    @Test("Modal screen stack restores underlying currentScreen on exit and ignores occluded updates")
    func modalScreenStackRestoresUnderlyingScreen() async {
        let service = RecordingAnalyticsService()
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: service
        )
        var state = HardeningAppState()
        let homeID = UUID()
        let modalID = UUID()

        _ = plugin.reduce(state: &state, action: .analytics(.screenEntered(id: homeID, "Home")))
        #expect(state.analytics.currentScreen == "Home")

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.screenEntered(id: modalID, "Paywall", properties: ["source": "banner"]))
        )
        #expect(state.analytics.currentScreen == "Paywall")

        // Occluded screen update records new name in stack without overwriting active modal or emitting event.
        _ = plugin.reduce(state: &state, action: .analytics(.screenEntered(id: homeID, "HomeUpdated")))
        #expect(state.analytics.currentScreen == "Paywall")

        // Dismissing modal restores underlying screen name cleanly without re-emitting.
        _ = plugin.reduce(state: &state, action: .analytics(.screenExited(id: modalID)))
        #expect(state.analytics.currentScreen == "HomeUpdated")

        _ = plugin.reduce(state: &state, action: .analytics(.screenExited(id: homeID)))
        #expect(state.analytics.currentScreen == nil)

        // Imperative .screenView more recent than stacked screen keeps currentScreen when old stack item exits.
        let sheetID = UUID()
        _ = plugin.reduce(state: &state, action: .analytics(.screenEntered(id: sheetID, "Sheet")))
        _ = plugin.reduce(state: &state, action: .analytics(.screenView("Detail")))
        _ = plugin.reduce(state: &state, action: .analytics(.screenExited(id: sheetID)))
        #expect(state.analytics.currentScreen == "Detail")

        // screenStack is capped at 64 entries so orphaned screens cannot grow unboundedly.
        for index in 0..<80 {
            _ = plugin.reduce(
                state: &state,
                action: .analytics(.screenEntered(id: UUID(), "Screen\(index)"))
            )
        }
        #expect(state.analytics.currentScreen == "Screen79")

        await plugin.flush()
        let events = await service.trackedEvents
        #expect(events.first?.name == "screen_view")
        #expect(events[0].properties["screen"] == .string("Home"))
        #expect(events[1].properties["screen"] == .string("Paywall"))
        #expect(events[1].properties["source"] == .string("banner"))
        #expect(events[2].properties["screen"] == .string("Sheet"))
        #expect(events[3].properties["screen"] == .string("Detail"))
        #expect(events.count == 84)
    }

    @Test("standalone willReduce without didReduce does not poison subsequent reduce calls")
    func standaloneWillReduceDoesNotPoisonReduce() async {
        let extractCalls = LockedCounter()
        let service = RecordingAnalyticsService()
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: { action in
                extractCalls.increment()
                if case .analytics(let local) = action { return local }
                return nil
            },
            service: service
        )
        var state = HardeningAppState()
        plugin.willReduce(state: state, action: .analytics(.track(AnalyticsEvent("ignored"))))
        #expect(extractCalls.value == 1)

        // Calling reduce directly with a *different* action after an interrupted cycle
        // works only once for .willReduce and does not reuse stale data on a second reduce.
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("first"))))
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("second"))))
        await plugin.flush()
        let names = await service.eventNames
        #expect(names == ["ignored", "second"])
        #expect(extractCalls.value == 2)
    }

    @Test("Store dispatch invokes extractAction once via willReduce cache and skips .none mapper")
    func storeDispatchCachesExtractActionOnce() async {
        let extractCalls = LockedCounter()
        let plugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: { action in
                extractCalls.increment()
                if case .analytics(let local) = action { return local }
                return nil
            },
            service: RecordingAnalyticsService(),
            mapper: .none
        )
        let store = Store(
            initialState: HardeningAppState(),
            reducer: reduceHardeningApp,
            plugins: [plugin]
        )

        store.send(.analytics(.screenView("Counter")))
        #expect(extractCalls.value == 1)

        store.send(.increment)
        #expect(extractCalls.value == 2)
    }

    @Test("flush(timeout:) returns true on completion and false on timeout or cancellation")
    func flushTimeoutReturnValue() async {
        let fastService = RecordingAnalyticsService()
        let fastPlugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: fastService
        )
        var fastState = HardeningAppState()
        _ = fastPlugin.reduce(state: &fastState, action: .analytics(.track(AnalyticsEvent("ok"))))
        let drained = await fastPlugin.flush(timeout: .seconds(10))
        #expect(drained == true)

        let hangingPlugin = AnalyticsPlugin<HardeningAppState, HardeningAppAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let action) = $0 { return action }
                return nil
            },
            service: HangingServiceFlushService()
        )
        let timedOut = await hangingPlugin.flush(timeout: .milliseconds(20))
        #expect(timedOut == false)
    }

    @Test("sanitizeConsoleText strips C1/line-separator controls and preserves exact 512-char length")
    func sanitizeConsoleTextC1SeparatorsAndExact512Boundary() {
        let withControls = "a\u{0085}b\u{009B}c\u{2028}d\u{2029}e"
        let cleaned = sanitizeConsoleText(withControls)
        #expect(cleaned == "a b c d e")

        let exact512 = String(repeating: "x", count: 512)
        let exactSanitized = sanitizeConsoleText(exact512)
        #expect(exactSanitized == exact512)
        #expect(exactSanitized.count == 512)

        let over512 = String(repeating: "x", count: 513)
        let overSanitized = sanitizeConsoleText(over512)
        #expect(overSanitized.count == 512)
        #expect(overSanitized.hasSuffix("\u{2026}"))
    }
}

private final class LockedCounter: @unchecked Sendable {
    private var raw = 0
    private let lock = NSLock()
    var value: Int { lock.withLock { raw } }
    func increment() { lock.withLock { raw += 1 } }
}
