import Swidux
import Synchronization
import Testing

@testable import SwiduxAnalytics

extension AnalyticsPluginTests {
    @Test("Flush delivers explicit calls in dispatch order")
    func flushIncludesExplicitActions() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "user", properties: [:])))
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("event"))))
        await plugin.flush()
        #expect(await service.log == ["identify", "track", "flush"])
    }

    @Test("Explicit actions queue their call and return no effect")
    func explicitActionsReturnNoEffect() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        #expect(plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("e")))) == nil)
        #expect(plugin.reduce(state: &state, action: .analytics(.screenView("Home"))) == nil)
        #expect(plugin.reduce(state: &state, action: .analytics(.identify(userID: "u"))) == nil)
        #expect(plugin.reduce(state: &state, action: .analytics(.alias(newID: "u"))) == nil)
        #expect(plugin.reduce(state: &state, action: .analytics(.reset)) == nil)
        #expect(plugin.reduce(state: &state, action: .analytics(.setOptedOut(true))) == nil)
        #expect(plugin.queuedCallCount == 1, "opting out coalesces consecutive resets to one")
        await plugin.flush()
        #expect(await service.log == ["reset", "flush"])
    }

    @Test("Opt-out discards queued explicit and mapped events, including across opt-in")
    func optOutDiscardsQueuedEvents() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(
            service: service,
            mapper: .init { _, _ in [AnalyticsEvent("mapped")] },
            onConsentChange: { await service.setOptedOut($0) })
        var state = TestState()
        // Submit without yielding so consent changes invalidate both queued paths.
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("explicit"))))
        plugin.didReduce(before: state, after: state, action: .unrelated)
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        await plugin.flush()
        #expect(await service.trackedEvents.isEmpty)
        let log = await service.log
        #expect(log.filter { $0.hasPrefix("consent") } == ["consent(true)", "consent(false)"])
        #expect(log.filter { !$0.hasPrefix("consent") } == ["reset", "flush"])
    }

    @Test("Opting out removes queued calls at once while the service is stalled")
    func optOutFreesQueuedCallsBehindStalledService() async {
        let service = StallingAnalyticsService()
        let plugin = makePlugin(
            service: service,
            mapper: .init { _, _ in [AnalyticsEvent("mapped")] },
            onConsentChange: { await service.setOptedOut($0) })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stalled"))))
        await service.trackStarted()

        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("explicit"))))
        _ = plugin.reduce(state: &state, action: .analytics(.screenView("Home")))
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "u1")))
        plugin.didReduce(before: state, after: state, action: .unrelated)
        #expect(plugin.queuedCallCount == 5)

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        #expect(plugin.queuedCallCount == 1, "only the reset stays queued")

        await service.release()
        await plugin.flush()
        #expect(await service.log == ["track", "consent(true)", "reset", "flush"])
        #expect(await service.trackedEvents.map(\.name) == ["stalled"])
    }

    @Test("A call queued behind a slow opt-in hook is dropped by a later opt-out")
    func callBehindOptInHookDroppedByLaterOptOut() async {
        let service = RecordingAnalyticsService()
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let plugin = makePlugin(
            service: service,
            onConsentChange: { optedOut in
                await service.setOptedOut(optedOut)
                guard !optedOut else { return }
                entered.continuation.yield()
                for await _ in release.stream { break }
            })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        for await _ in entered.stream { break }
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("gated"))))
        // Give the worker a chance to run; it must leave the call queued while the hook is out.
        try? await poll(until: { plugin.queuedCallCount == 0 }, timeout: .milliseconds(50))
        #expect(plugin.queuedCallCount == 1)
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        release.continuation.yield()
        await plugin.flush()
        #expect(await service.trackedEvents.isEmpty)
        #expect(await service.log == ["consent(false)", "consent(true)", "reset", "flush"])
    }

    @Test("Identity calls survive overflow; the oldest queued track is dropped")
    func identityCallsSurviveOverflow() async {
        let service = StallingAnalyticsService()
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stalled"))))
        await service.trackStarted()

        let capacity = ServiceCallQueue.droppableCapacity
        state.userID = "u1"
        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        for index in 1...(capacity + 1) {
            _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("\(index)"))))
        }
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "u1")))
        state.userID = nil
        plugin.afterReduce(state: &state, action: .setUserID(nil))
        _ = plugin.reduce(state: &state, action: .analytics(.reset))
        #expect(plugin.queuedCallCount == capacity + 3)

        await service.release()
        await plugin.flush()
        let log = await service.log
        #expect(log.filter { $0 != "track" } == ["identify", "alias", "reset", "flush"])
        let tracked = await service.trackedEvents.map(\.name)
        #expect(tracked.count == capacity + 1)
        #expect(tracked.prefix(2) == ["stalled", "2"])
        #expect(tracked.last == "\(capacity + 1)")
    }

    @Test("Consent withdrawal bypasses a stalled tracking call")
    func consentBypassesBlockedTracking() async {
        let service = StallingAnalyticsService()
        let plugin = makePlugin(service: service, onConsentChange: { await service.setOptedOut($0) })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("blocked"))))
        await service.trackStarted()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        await plugin.flush(timeout: .milliseconds(100))
        #expect(await service.log == ["track", "consent(true)"])
        await service.release()
        await plugin.flush()
        #expect(await service.log == ["track", "consent(true)", "reset", "flush"])
    }

    @Test("Opt-in behind a stalled call waits for the opt-out's reset")
    func optInWaitsForOptOutReset() async {
        let service = StallingAnalyticsService()
        let plugin = makePlugin(service: service, onConsentChange: { await service.setOptedOut($0) })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stalled"))))
        await service.trackStarted()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        await plugin.flush(timeout: .milliseconds(50))
        await service.release()
        await plugin.flush()
        // A reset landing after the SDK opts back in would hand it an identity
        // change that is eligible to be sent (#132).
        let log = await service.log
        #expect(log == ["track", "consent(true)", "reset", "consent(false)", "flush"])
    }

    @Test("An opt-in still queued is dropped by a later opt-out")
    func queuedOptInDroppedByLaterOptOut() async {
        let service = StallingAnalyticsService()
        let plugin = makePlugin(service: service, onConsentChange: { await service.setOptedOut($0) })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stalled"))))
        await service.trackStarted()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        await service.release()
        await plugin.flush()
        // The SDK must end opted out, matching the plugin's state.
        let log = await service.log
        #expect(log == ["track", "consent(true)", "consent(true)", "reset", "flush"])
    }

    @Test("An opt-out waits for an opt-in hook that is still running")
    func optOutWaitsForRunningOptInHook() async {
        let service = RecordingAnalyticsService()
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let plugin = makePlugin(
            service: service,
            onConsentChange: { optedOut in
                if !optedOut {
                    entered.continuation.yield()
                    for await _ in release.stream { break }
                }
                // Logged on completion: what matters is which call the SDK finishes last.
                await service.setOptedOut(optedOut)
            })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        for await _ in entered.stream { break }
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        await plugin.flush(timeout: .milliseconds(50))
        release.continuation.yield()
        await plugin.flush()
        let log = await service.log
        #expect(log == ["consent(false)", "consent(true)", "reset", "flush"])
    }

    @Test("cancel() during slow opt-in hook preserves ordering before opt-out and protects in-flight reset")
    func cancelPreservesConsentOrderAndInFlightReset() async {
        let service = RecordingAnalyticsService()
        let optInEntered = AsyncStream<Void>.makeStream()
        let optInRelease = AsyncStream<Void>.makeStream()
        let events = Mutex<[String]>([])
        let plugin = makePlugin(
            service: service,
            onConsentChange: { optedOut in
                events.withLock { $0.append("start(\(optedOut))") }
                if !optedOut {
                    optInEntered.continuation.yield()
                    for await _ in optInRelease.stream { break }
                }
                await service.setOptedOut(optedOut)
                events.withLock { $0.append("end(\(optedOut))") }
            }
        )
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        for await _ in optInEntered.stream { break }

        // Cancelling effects mid opt-in hook must not let a subsequent opt-out overtake it.
        plugin.cancel()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        #expect(events.withLock { $0 } == ["start(false)"])

        optInRelease.continuation.yield()
        await plugin.flush()
        let consentOrder = events.withLock { $0 }
        #expect(consentOrder == ["start(false)", "end(false)", "start(true)", "end(true)"])

        // An in-flight reset is never cancelled by plugin.cancel().
        let resetService = InFlightResetCancelsService()
        let resetPlugin = makePlugin(service: resetService)
        var resetState = TestState()
        _ = resetPlugin.reduce(state: &resetState, action: .analytics(.reset))
        await resetService.waitUntilStarted()
        resetPlugin.cancel()
        await resetService.release()
        let resetCancelled = await resetService.wasCancelled
        #expect(resetCancelled == false)
    }

    @Test("Evicting unconfirmed identify from ServiceCallQueue triggers resync on next auto-identify")
    func evictingUnconfirmedIdentifyTriggersResync() async {
        let stalledService = StallingAnalyticsService()
        let plugin = makePlugin(
            service: stalledService,
            identity: AnalyticsIdentity<TestState>(userID: \.userID)
        )
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("blocker"))))
        await stalledService.trackStarted()

        state.userID = "user-evicted"
        plugin.afterReduce(state: &state, action: .unrelated)
        #expect(state.analytics.lastIdentifiedUserID == "user-evicted")

        // Overflow identity queue past identityCapacity (1,000) with .alias calls so unconfirmed identify drops.
        for index in 0..<ServiceCallQueue.identityCapacity {
            _ = plugin.reduce(
                state: &state,
                action: .analytics(.alias(newID: "alias-\(index)", previousID: nil))
            )
        }

        // Next auto-identify must notice eviction and re-queue identify("user-evicted").
        plugin.afterReduce(state: &state, action: .unrelated)
        await stalledService.release()
        await plugin.flush()

        let identified = await stalledService.recorder.identifiedUserIDs
        #expect(identified == ["user-evicted"])
    }

    @Test("Events following opt-in wait for the SDK consent hook")
    func optInWaitsForConsent() async {
        let service = RecordingAnalyticsService()
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let plugin = makePlugin(
            service: service,
            onConsentChange: { _ in
                entered.continuation.yield()
                for await _ in release.stream { break }
            })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        for await _ in entered.stream { break }
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("after opt-in"))))
        await plugin.flush(timeout: .milliseconds(50))
        #expect(await service.trackedEvents.isEmpty)
        release.continuation.yield()
        await plugin.flush()
        #expect(await service.trackedEvents.map(\.name) == ["after opt-in"])
    }
}

private actor InFlightResetCancelsService: AnalyticsService {
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private(set) var wasCancelled = false

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startedWaiter = $0 }
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }

    func track(_ event: AnalyticsEvent) async {}
    func identify(userID: String, properties: [String: AnalyticsValue]) async {}
    func alias(newID: String, previousID: String?) async {}

    func reset() async {
        started = true
        startedWaiter?.resume()
        startedWaiter = nil
        await withTaskCancellationHandler {
            await withCheckedContinuation { releaseWaiter = $0 }
        } onCancel: {
            Task { await self.markCancelled() }
        }
        if Task.isCancelled {
            wasCancelled = true
        }
    }

    private func markCancelled() {
        wasCancelled = true
    }

    func flush() async {}
}
