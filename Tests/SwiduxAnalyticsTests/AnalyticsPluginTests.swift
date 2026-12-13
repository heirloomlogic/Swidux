//
//  AnalyticsPluginTests.swift
//  SwiduxAnalyticsTests
//

import Foundation
import Swidux
import Synchronization
import Testing

@testable import SwiduxAnalytics

@Suite("AnalyticsPlugin")
@MainActor
struct AnalyticsPluginTests {
    // MARK: - Test fixtures

    struct TestState: Sendable, Equatable {
        var analytics = AnalyticsState()
        var counter: Int = 0
        var userID: String? = nil
    }

    enum TestAction: Sendable, Equatable {
        case analytics(AnalyticsAction)
        case incrementBy(Int)
        case setUserID(String?)
        case unrelated
    }

    func makePlugin(
        service: any AnalyticsService = NoOpAnalyticsService(),
        mapper: AnalyticsMapper<TestState, TestAction> = .none,
        identity: AnalyticsIdentity<TestState>? = nil,
        onConsentChange: (@Sendable (Bool) async -> Void)? = nil
    ) -> AnalyticsPlugin<TestState, TestAction> {
        AnalyticsPlugin(
            state: \.analytics,
            extractAction: {
                if case .analytics(let a) = $0 { return a }
                return nil
            },
            service: service,
            mapper: mapper,
            identity: identity,
            onConsentChange: onConsentChange
        )
    }

    // MARK: - Mapper-driven tracking

    @Test("mapper returning empty array makes no service calls")
    func mapperEmpty() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, mapper: .none)
        let state = TestState()

        plugin.didReduce(before: state, after: state, action: .incrementBy(1))
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.isEmpty)
    }

    @Test("mapper returning one event calls service.track once")
    func mapperOneEvent() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, action in
            if case .incrementBy(let n) = action {
                return [AnalyticsEvent("counter_added", ["amount": .int(n)])]
            }
            return []
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        let state = TestState()

        plugin.didReduce(before: state, after: state, action: .incrementBy(5))
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.count == 1)
        #expect(events.first?.name == "counter_added")
        #expect(events.first?.properties["amount"] == .int(5))
    }

    @Test("mapper returning multiple events calls service.track in order")
    func mapperMultipleEvents() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [
                AnalyticsEvent("first"),
                AnalyticsEvent("second"),
                AnalyticsEvent("third"),
            ]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        let state = TestState()

        plugin.didReduce(before: state, after: state, action: .unrelated)
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.map(\.name) == ["first", "second", "third"])
    }

    @Test("currentScreen is auto-attached to mapper events")
    func currentScreenAutoAttach() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("button_tap")]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        var state = TestState()
        state.analytics.currentScreen = "Settings"

        plugin.didReduce(before: state, after: state, action: .unrelated)
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.first?.properties["screen"] == .string("Settings"))
    }

    @Test("app-provided screen wins over auto-attach")
    func appProvidedScreenWins() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("button_tap", ["screen": .string("Override")])]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        var state = TestState()
        state.analytics.currentScreen = "Settings"

        plugin.didReduce(before: state, after: state, action: .unrelated)
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.first?.properties["screen"] == .string("Override"))
    }

    @Test("mapper is skipped when isOptedOut")
    func mapperSkippedWhenOptedOut() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("should_not_fire")]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        var state = TestState()
        state.analytics.isOptedOut = true

        plugin.didReduce(before: state, after: state, action: .unrelated)
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.isEmpty)
    }

    @Test("mapper is skipped for analytics actions (no double-tracking)")
    func mapperSkippedForAnalyticsActions() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("from_mapper")]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        let state = TestState()

        // didReduce alone (the explicit track is handled by reduce, but we're
        // testing didReduce's short-circuit on analytics actions here).
        plugin.didReduce(
            before: state,
            after: state,
            action: .analytics(.track(AnalyticsEvent("from_explicit")))
        )
        await plugin.flush()

        // No mapper events fire, and the explicit .track event isn't doubled
        // because reduce wasn't invoked in this test path.
        let events = await service.trackedEvents
        #expect(events.isEmpty)
    }

    // MARK: - Explicit AnalyticsAction: track

    @Test(".track calls service with enriched event")
    func trackCallsService() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.currentScreen = "Home"

        let event = AnalyticsEvent("custom", ["foo": .string("bar")])
        _ = plugin.reduce(state: &state, action: .analytics(.track(event)))
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.count == 1)
        #expect(events.first?.name == "custom")
        #expect(events.first?.properties["foo"] == .string("bar"))
        #expect(events.first?.properties["screen"] == .string("Home"))
    }

    @Test(".track is skipped when opted out")
    func trackSkippedWhenOptedOut() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.isOptedOut = true

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.track(AnalyticsEvent("nope")))
        )
        await plugin.flush()

        let events = await service.trackedEvents
        #expect(events.isEmpty)
    }

    // MARK: - Explicit AnalyticsAction: screenView

    @Test(".screenView updates currentScreen and tracks screen_view")
    func screenViewUpdatesAndTracks() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.screenView("Profile", properties: ["origin": .string("tab")]))
        )
        await plugin.flush()

        #expect(state.analytics.currentScreen == "Profile")
        let events = await service.trackedEvents
        #expect(events.count == 1)
        #expect(events.first?.name == "screen_view")
        #expect(events.first?.properties["screen"] == .string("Profile"))
        #expect(events.first?.properties["origin"] == .string("tab"))
    }

    @Test(".screenView updates currentScreen even when opted out")
    func screenViewUpdatesStateWhenOptedOut() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.isOptedOut = true

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.screenView("Profile"))
        )

        #expect(state.analytics.currentScreen == "Profile")
        #expect(plugin.queuedCallCount == 0)
        let events = await service.trackedEvents
        #expect(events.isEmpty)
    }

    // MARK: - Explicit AnalyticsAction: identify, alias, reset

    @Test(".identify updates lastIdentifiedUserID and calls service.identify")
    func identifyUpdatesAndCalls() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()

        _ = plugin.reduce(
            state: &state,
            action: .analytics(
                .identify(userID: "u1", properties: ["plan": .string("pro")])
            )
        )
        await plugin.flush()

        #expect(state.analytics.lastIdentifiedUserID == "u1")
        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.userID == "u1")
        #expect(calls.first?.properties["plan"] == .string("pro"))
    }

    @Test(".alias calls service.alias without state mutation")
    func aliasCallsService() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        let before = state

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.alias(newID: "user-42", previousID: "anon-7"))
        )
        await plugin.flush()

        #expect(state == before)
        let calls = await service.aliasCalls
        #expect(calls.count == 1)
        #expect(calls.first?.newID == "user-42")
        #expect(calls.first?.previousID == "anon-7")
    }

    @Test(".reset clears lastIdentifiedUserID/Properties and calls service.reset")
    func resetClearsAndCalls() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.lastIdentifiedUserID = "u1"
        state.analytics.lastIdentifiedProperties = ["tier": .string("pro")]

        _ = plugin.reduce(state: &state, action: .analytics(.reset))
        await plugin.flush()

        #expect(state.analytics.lastIdentifiedUserID == nil)
        #expect(state.analytics.lastIdentifiedProperties == [:])
        let resets = await service.resetCount
        #expect(resets == 1)
    }

    @Test("explicit .identify and .alias are skipped when opted out")
    func explicitSkippedWhenOptedOut() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.isOptedOut = true

        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "n")))
        await plugin.flush()

        let identifyCalls = await service.identifyCalls
        let aliasCalls = await service.aliasCalls
        #expect(identifyCalls.isEmpty)
        #expect(aliasCalls.isEmpty)
    }

    @Test("an opted-out .identify does not poison identification after opting back in")
    func optedOutIdentifyDoesNotPoisonLaterIdentify() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.isOptedOut = true

        // Suppressed — and must not be recorded as "already identified".
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        #expect(state.analytics.lastIdentifiedUserID == nil)

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))

        // The same identify after opting back in must reach the service.
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        await plugin.flush()
        let identifyCalls = await service.identifyCalls
        #expect(identifyCalls.count == 1)
        #expect(state.analytics.lastIdentifiedUserID == "u1")
    }

    // MARK: - Explicit AnalyticsAction: setOptedOut

    @Test(".setOptedOut(true) sets flag, clears identity, calls service.reset")
    func optOutClearsAndResets() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.lastIdentifiedUserID = "u1"

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.setOptedOut(true))
        )
        await plugin.flush()

        #expect(state.analytics.isOptedOut == true)
        #expect(state.analytics.lastIdentifiedUserID == nil)
        let resets = await service.resetCount
        #expect(resets == 1)
    }

    @Test(".setOptedOut(false) clears flag without service call")
    func optInClearsFlagOnly() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service)
        var state = TestState()
        state.analytics.isOptedOut = true

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.setOptedOut(false))
        )

        #expect(state.analytics.isOptedOut == false)
        #expect(plugin.queuedCallCount == 0)
        let resets = await service.resetCount
        #expect(resets == 0)
    }

    // MARK: - Explicit AnalyticsAction: consent hook

    @Test("opt-out invokes the consent hook before service.reset")
    func optOutRunsConsentHookBeforeReset() async throws {
        let recorder = RecordingAnalyticsService()
        let plugin = makePlugin(
            service: recorder,
            onConsentChange: { optedOut in await recorder.setOptedOut(optedOut) }
        )
        var state = TestState()

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        await plugin.flush()

        // Order matters: the SDK's own opt-out must close the tap before the
        // reset hands it an identity change that is still eligible to be sent.
        let log = await recorder.log
        #expect(log == ["consent(true)", "reset", "flush"])
    }

    @Test("opt-in invokes the consent hook without resetting")
    func optInRunsConsentHookOnly() async throws {
        let recorder = RecordingAnalyticsService()
        let plugin = makePlugin(
            service: recorder,
            onConsentChange: { optedOut in await recorder.setOptedOut(optedOut) }
        )
        var state = TestState()
        state.analytics.isOptedOut = true

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        await plugin.flush()

        #expect(state.analytics.isOptedOut == false)
        let log = await recorder.log
        #expect(log == ["consent(false)", "flush"])
    }

    @Test("consent hook is optional — opt-in queues nothing without one")
    func consentHookDefaultsToNil() async throws {
        let recorder = RecordingAnalyticsService()
        let plugin = makePlugin(service: recorder)
        var state = TestState()
        state.analytics.isOptedOut = true

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.setOptedOut(false))
        )

        #expect(plugin.queuedCallCount == 0)
        await plugin.flush()
        let log = await recorder.log
        #expect(log == ["flush"])
    }

    @Test("consent hook does not reopen the plugin-side gate")
    func consentHookDoesNotUngateDispatch() async throws {
        let recorder = RecordingAnalyticsService()
        let plugin = makePlugin(
            service: recorder,
            onConsentChange: { optedOut in await recorder.setOptedOut(optedOut) }
        )
        var state = TestState()

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        // Every dispatch path must still short-circuit while opted out.
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("e"))))
        _ = plugin.reduce(state: &state, action: .analytics(.screenView("home")))
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1", properties: [:])))
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "n", previousID: nil)))
        await plugin.flush()

        let log = await recorder.log
        #expect(log == ["consent(true)", "reset", "flush"])
    }

    // MARK: - Auto-identify

    @Test("auto-identify fires on nil → userID transition")
    func autoIdentifyOnSignIn() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { _ in ["tier": .string("free")] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"

        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.userID == "u1")
        #expect(calls.first?.properties["tier"] == .string("free"))
        #expect(state.analytics.lastIdentifiedUserID == "u1")
        #expect(state.analytics.lastIdentifiedProperties == ["tier": .string("free")])
    }

    @Test("auto-identify fires on userID change")
    func autoIdentifyOnUserIDChange() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(userID: { $0.userID })
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.analytics.lastIdentifiedUserID = "u1"
        state.userID = "u2"

        plugin.afterReduce(state: &state, action: .setUserID("u2"))
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.userID == "u2")
        #expect(state.analytics.lastIdentifiedUserID == "u2")
    }

    @Test("auto-identify calls service.reset on userID → nil transition")
    func autoIdentifyOnSignOut() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(userID: { $0.userID })
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.analytics.lastIdentifiedUserID = "u1"
        state.analytics.lastIdentifiedProperties = ["tier": .string("pro")]
        state.userID = nil

        plugin.afterReduce(state: &state, action: .setUserID(nil))
        await plugin.flush()

        let resets = await service.resetCount
        #expect(resets == 1)
        let identifyCalls = await service.identifyCalls
        #expect(identifyCalls.isEmpty)
        #expect(state.analytics.lastIdentifiedUserID == nil)
        #expect(state.analytics.lastIdentifiedProperties == [:])
    }

    @Test("auto-identify is a no-op when userID is unchanged")
    func autoIdentifyStable() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(userID: { $0.userID })
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.analytics.lastIdentifiedUserID = "u1"
        state.userID = "u1"

        plugin.afterReduce(state: &state, action: .unrelated)
        plugin.afterReduce(state: &state, action: .unrelated)
        await plugin.flush()

        let calls = await service.identifyCalls
        let resets = await service.resetCount
        #expect(calls.isEmpty)
        #expect(resets == 0)
    }

    @Test("auto-identify userProperties closure receives current state")
    func autoIdentifyPropertiesFromState() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { state in
                ["counter_value": .int(state.counter)]
            }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"
        state.counter = 42

        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.first?.properties["counter_value"] == .int(42))
    }

    @Test("auto-identify is paused when opted out")
    func autoIdentifyPausedWhenOptedOut() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(userID: { $0.userID })
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.analytics.isOptedOut = true
        state.userID = "u1"

        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.isEmpty)
        // Crucially, lastIdentifiedUserID stays nil so opt-in re-identifies.
        #expect(state.analytics.lastIdentifiedUserID == nil)
    }

    @Test("opting back in re-identifies on next dispatch")
    func optInReIdentifies() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(userID: { $0.userID })
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"
        state.analytics.isOptedOut = true

        // While opted out: no identify, no state update.
        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        await plugin.flush()

        // Opt back in via the explicit path (skips afterReduce processing).
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        await plugin.flush()

        // Opting back in immediately triggers auto-identify("u1").
        plugin.afterReduce(state: &state, action: .unrelated)
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.userID == "u1")
        #expect(state.analytics.lastIdentifiedUserID == "u1")
    }

    @Test("auto-identify re-fires when userProperties content changes with stable userID")
    func autoIdentifyOnPropertiesChange() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { state in ["counter": .int(state.counter)] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"
        state.counter = 1

        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        state.counter = 2
        plugin.afterReduce(state: &state, action: .incrementBy(1))
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 2)
        #expect(calls.first?.properties["counter"] == .int(1))
        #expect(calls.last?.properties["counter"] == .int(2))
        #expect(state.analytics.lastIdentifiedProperties == ["counter": .int(2)])
    }

    @Test("auto-identify preserves submission order across rapid afterReduce calls")
    func autoIdentifyPreservesOrderUnderRapidCalls() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { state in ["counter": .int(state.counter)] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"

        for index in 1...100 {
            state.counter = index
            plugin.afterReduce(state: &state, action: .incrementBy(1))
        }
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 100)
        let counters: [Int] = calls.compactMap { call in
            if case .int(let n) = call.properties["counter"] { return n }
            return nil
        }
        #expect(counters == Array(1...100))
    }

    @Test("auto-identify is a no-op when both userID and userProperties are stable")
    func autoIdentifyStableProperties() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { _ in ["tier": .string("free")] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"

        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        plugin.afterReduce(state: &state, action: .unrelated)
        plugin.afterReduce(state: &state, action: .unrelated)
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
    }

    @Test("property changes do not fire identify while opted out")
    func autoIdentifyPropertiesChangeWhileOptedOut() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { state in ["counter": .int(state.counter)] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.analytics.isOptedOut = true
        state.userID = "u1"
        state.counter = 1

        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        state.counter = 2
        plugin.afterReduce(state: &state, action: .incrementBy(1))
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.isEmpty)
        #expect(state.analytics.lastIdentifiedProperties == [:])
    }

    @Test("explicit .identify records properties so auto-identify sees no diff")
    func explicitIdentifyRecordsPropertiesForAutoPath() async throws {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { _ in ["plan": .string("pro")] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = TestState()
        state.userID = "u1"

        _ = plugin.reduce(
            state: &state,
            action: .analytics(.identify(userID: "u1", properties: ["plan": .string("pro")]))
        )
        plugin.afterReduce(state: &state, action: .unrelated)
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.properties["plan"] == .string("pro"))
        #expect(state.analytics.lastIdentifiedProperties == ["plan": .string("pro")])
    }

    // MARK: - Explicit identify vs auto-identify

    /// The documented use of `.identify`: force identity before the auth state
    /// the identity keypath reads has landed.
    private func identifyAheadOfState(
        _ service: RecordingAnalyticsService
    ) -> (AnalyticsPlugin<TestState, TestAction>, TestState) {
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        return (plugin, state)
    }

    @Test("explicit .identify survives dispatches before state catches up")
    func explicitIdentifyAheadOfStateIsNotReset() async throws {
        let service = RecordingAnalyticsService()
        let (plugin, initial) = identifyAheadOfState(service)
        var state = initial

        plugin.afterReduce(state: &state, action: .unrelated)
        plugin.afterReduce(state: &state, action: .unrelated)
        await plugin.flush()

        let log = await service.log
        #expect(log == ["identify", "flush"])
        #expect(state.analytics.lastIdentifiedUserID == "u1")
    }

    @Test("state catching up to the explicit ID does not re-identify")
    func stateCatchingUpToExplicitIdentify() async throws {
        let service = RecordingAnalyticsService()
        let (plugin, initial) = identifyAheadOfState(service)
        var state = initial
        plugin.afterReduce(state: &state, action: .unrelated)

        state.userID = "u1"
        plugin.afterReduce(state: &state, action: .setUserID("u1"))
        await plugin.flush()

        let log = await service.log
        #expect(log == ["identify", "flush"])
    }

    @Test("once state has caught up, its later transitions drive identity again")
    func stateTransitionsAfterExplicitIdentify() async throws {
        let service = RecordingAnalyticsService()
        let (plugin, initial) = identifyAheadOfState(service)
        var state = initial
        state.userID = "u1"
        plugin.afterReduce(state: &state, action: .setUserID("u1"))

        state.userID = "u2"
        plugin.afterReduce(state: &state, action: .setUserID("u2"))
        state.userID = nil
        plugin.afterReduce(state: &state, action: .setUserID(nil))
        await plugin.flush()

        let log = await service.log
        let identified = await service.identifyCalls.map(\.userID)
        #expect(log == ["identify", "identify", "reset", "flush"])
        #expect(identified == ["u1", "u2"])
        #expect(state.analytics.lastIdentifiedUserID == nil)
    }

    @Test("state moving off its value at .identify time takes over, sign-out included")
    func stateSignOutAfterExplicitOverride() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()
        state.userID = "u2"
        plugin.afterReduce(state: &state, action: .setUserID("u2"))

        // Override what state says; the override holds while state is unchanged.
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        plugin.afterReduce(state: &state, action: .unrelated)
        state.userID = nil
        plugin.afterReduce(state: &state, action: .setUserID(nil))
        await plugin.flush()

        let log = await service.log
        let identified = await service.identifyCalls.map(\.userID)
        #expect(log == ["identify", "identify", "reset", "flush"])
        #expect(identified == ["u2", "u1"])
    }

    @Test("opting out drops an explicit identity, so opting back in re-identifies from state")
    func optOutDropsExplicitIdentity() async throws {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()
        state.userID = "u2"
        plugin.afterReduce(state: &state, action: .setUserID("u2"))
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u1")))
        // Deliver the explicit identify first: opting out discards queued calls.
        await plugin.flush()

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        plugin.afterReduce(state: &state, action: .unrelated)
        await plugin.flush()

        let identified = await service.identifyCalls.map(\.userID)
        #expect(identified == ["u2", "u1", "u2"])
        #expect(state.analytics.lastIdentifiedUserID == "u2")
    }

    // MARK: - Flush

    @Test("flush awaits pending tasks and calls service.flush")
    func flushDrainsAndFlushes() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("e")]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        let state = TestState()

        plugin.didReduce(before: state, after: state, action: .unrelated)
        await plugin.flush()

        let events = await service.trackedEvents
        let flushes = await service.flushCount
        #expect(events.count == 1)
        #expect(flushes == 1)
    }

    @Test("flush(timeout:) returns even when the service flush hangs")
    func flushTimeoutBoundsHungService() async throws {
        let service = HangingAnalyticsService()
        let plugin = makePlugin(service: service)

        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            await plugin.flush(timeout: .milliseconds(50))
        }

        #expect(elapsed < .seconds(15), "a hung service.flush() must not block past the timeout")
    }

    @Test("flush(timeout:) gives up on hung in-flight work")
    func flushTimeoutBoundsHungInflightWork() async throws {
        let service = HangingAnalyticsService()  // track() also hangs
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("e")]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        defer { plugin.cancel() }
        let state = TestState()

        plugin.didReduce(before: state, after: state, action: .unrelated)  // spawns a hung track
        let clock = ContinuousClock()
        let elapsed = await clock.measure {
            await plugin.flush(timeout: .milliseconds(50))
        }

        #expect(elapsed < .seconds(15), "hung in-flight work must not block past the timeout")
    }

    @Test("concurrent flushes both complete")
    func concurrentFlushesBothComplete() async throws {
        let service = RecordingAnalyticsService()
        let mapper = AnalyticsMapper<TestState, TestAction> { _, _ in
            [AnalyticsEvent("e")]
        }
        let plugin = makePlugin(service: service, mapper: mapper)
        let state = TestState()
        plugin.didReduce(before: state, after: state, action: .unrelated)

        async let first: Void = plugin.flush()
        async let second: Bool = plugin.flush(timeout: .seconds(10))
        let (_, timedOK) = await (first, second)
        #expect(timedOK == true)

        let flushes = await service.flushCount
        #expect(flushes == 2)
    }

    @Test("cancelling a task awaiting flush unblocks promptly without hanging")
    func cancellingFlushUnblocksPromptly() async throws {
        let service = HangingAnalyticsService()
        let plugin = makePlugin(service: service)
        defer { plugin.cancel() }
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stuck"))))

        let task = Task { await plugin.flush() }
        defer { task.cancel() }
        try #require(await poll(until: { plugin.parkedFlushWaiterCount == 1 }))
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            task.cancel()
            try await awaitWithTimeout(task: task)
        }

        #expect(elapsed < .seconds(15))
    }

    @Test("cancelling a task awaiting flush(timeout:) unblocks promptly")
    func cancellingTimedFlushUnblocksPromptly() async throws {
        let service = HangingAnalyticsService()
        let plugin = makePlugin(service: service)
        defer { plugin.cancel() }
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stuck"))))

        let task = Task { await plugin.flush(timeout: .seconds(30)) }
        defer { task.cancel() }
        try #require(await poll(until: { plugin.parkedFlushWaiterCount == 1 }))
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            task.cancel()
            let result = try await awaitWithTimeout(task: task)
            #expect(result == false)
        }

        #expect(elapsed < .seconds(15))
    }

    @Test("flush(timeout:) with zero or negative duration returns immediately even when work is pending")
    func flushWithNonPositiveTimeoutReturnsImmediately() async throws {
        let service = HangingAnalyticsService()
        let plugin = makePlugin(service: service)
        defer { plugin.cancel() }
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("stuck"))))

        let clock = ContinuousClock()
        let zeroElapsed = await clock.measure {
            await plugin.flush(timeout: .zero)
        }
        let negativeElapsed = await clock.measure {
            await plugin.flush(timeout: .milliseconds(-10))
        }

        #expect(zeroElapsed < .seconds(15))
        #expect(negativeElapsed < .seconds(15))
    }

    // MARK: - Ergonomic init and auto-identify on explicit actions

    @Test("ergonomic init without action parameter routes explicit and mapped actions")
    func ergonomicInitWithoutActionParameter() async {
        let service = RecordingAnalyticsService()
        let plugin = AnalyticsPlugin<TestState, TestAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let a) = $0 { return a }
                return nil
            },
            service: service,
            mapper: AnalyticsMapper { _, action in
                if case .incrementBy(let n) = action {
                    return [AnalyticsEvent("inc", ["n": .int(n)])]
                }
                return []
            },
            identity: AnalyticsIdentity(userID: \.userID)
        )
        var state = TestState()
        state.userID = "u1"

        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("explicit"))))
        plugin.afterReduce(state: &state, action: .incrementBy(2))
        plugin.didReduce(before: state, after: state, action: .incrementBy(2))
        await plugin.flush()

        #expect(await service.log == ["identify", "track", "track", "flush"])
        #expect(await service.identifyCalls.map(\.userID) == ["u1"])
    }

    @Test("explicit .track on cold launch identifies before tracking")
    func coldLaunchTrackIdentifiesFirst() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()
        state.userID = "u1"

        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("launch"))))
        await plugin.flush()

        #expect(await service.log == ["identify", "track", "flush"])
        #expect(await service.identifyCalls.map(\.userID) == ["u1"])
        #expect(state.analytics.lastIdentifiedUserID == "u1")
    }

    @Test("explicit .screenView on cold launch identifies before tracking")
    func coldLaunchScreenViewIdentifiesFirst() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()
        state.userID = "u1"

        _ = plugin.reduce(state: &state, action: .analytics(.screenView("Home")))
        await plugin.flush()

        #expect(await service.log == ["identify", "track", "flush"])
        #expect(await service.identifyCalls.map(\.userID) == ["u1"])
        #expect(state.analytics.currentScreen == "Home")
    }

    @Test("explicit .track right after opt-in re-identifies before tracking")
    func trackRightAfterOptInIdentifiesFirst() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(
            service: service,
            identity: AnalyticsIdentity(userID: \.userID),
            onConsentChange: { await service.setOptedOut($0) }
        )
        var state = TestState()
        state.userID = "u1"
        state.analytics.isOptedOut = true

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("after_opt_in"))))
        await plugin.flush()

        #expect(await service.log == ["consent(false)", "identify", "track", "flush"])
        #expect(await service.identifyCalls.map(\.userID) == ["u1"])
    }

    @Test("explicit .track and .screenView respect explicitIdentityPin and opt-out")
    func explicitTrackRespectsIdentityPinAndOptOut() async {
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: AnalyticsIdentity(userID: \.userID))
        var state = TestState()

        // Explicit identify while derived userID is nil pins the override.
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "u-pin")))
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("e1"))))
        _ = plugin.reduce(state: &state, action: .analytics(.screenView("Detail")))
        await plugin.flush()

        #expect(await service.log == ["identify", "track", "track", "flush"])
        #expect(await service.identifyCalls.map(\.userID) == ["u-pin"])

        // While opted out, .track and .screenView do not auto-identify.
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        state.userID = "u2"
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("ignored"))))
        _ = plugin.reduce(state: &state, action: .analytics(.screenView("Settings")))
        await plugin.flush()

        #expect(await service.identifyCalls.map(\.userID) == ["u-pin"])
        #expect(state.analytics.lastIdentifiedUserID == nil)
    }

    // MARK: - Lifting (root ↔ analytics action plumbing)

    @Test("reduce returns nil for non-analytics actions")
    func reduceIgnoresUnrelated() {
        let plugin = makePlugin()
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .unrelated)
        #expect(plugin.queuedCallCount == 0)
        #expect(state == TestState())
    }

    // MARK: - AnalyticsValue literal conformances

    @Test("AnalyticsValue literals produce the expected cases")
    func valueLiterals() {
        let dict: [String: AnalyticsValue] = [
            "amount": 5,
            "tier": "pro",
            "active": true,
            "ratio": 0.5,
            "tags": ["a", "b"],
        ]
        #expect(dict["amount"] == .int(5))
        #expect(dict["tier"] == .string("pro"))
        #expect(dict["active"] == .bool(true))
        #expect(dict["ratio"] == .double(0.5))
        #expect(dict["tags"] == .array([.string("a"), .string("b")]))

        let nilValue: AnalyticsValue = nil
        #expect(nilValue == .null)
    }

    @Test("AnalyticsEvent Hashable, NoOpAnalyticsService.noOp, AnalyticsState init, and AnalyticsMapper.events")
    func pr4ApiCoverage() async {
        let first = AnalyticsEvent("tap", ["index": .int(1)])
        let second = AnalyticsEvent("tap", ["index": .int(1)])
        let set: Set<AnalyticsEvent> = [first, second]
        #expect(set.count == 1)

        let service: any AnalyticsService = .noOp
        await service.track(first)
        await service.flush()

        let state = AnalyticsState(
            isOptedOut: false,
            currentScreen: "Home",
            lastIdentifiedUserID: "u1",
            lastIdentifiedProperties: ["plan": "pro"]
        )
        #expect(state.lastIdentifiedUserID == "u1")
        #expect(state.lastIdentifiedProperties == ["plan": "pro"])

        let actionMapper = AnalyticsMapper<TestState, TestAction> { _, action in
            if case .incrementBy(let n) = action {
                return [AnalyticsEvent("inc", ["n": .int(n)])]
            }
            return []
        }
        #expect(
            actionMapper.events(oldState: TestState(), newState: TestState(), action: .incrementBy(3))
                == [AnalyticsEvent("inc", ["n": .int(3)])]
        )
    }

    @Test("opting back in immediately triggers auto-identify after consent grant")
    func optInImmediatelyAutoIdentifies() async {
        let recorder = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<TestState>(
            userID: { $0.userID },
            userProperties: { _ in ["plan": "pro"] }
        )
        let plugin = makePlugin(
            service: recorder,
            identity: identity,
            onConsentChange: { optedOut in await recorder.setOptedOut(optedOut) }
        )
        var state = TestState(analytics: AnalyticsState(isOptedOut: true), userID: "user-9")

        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        await plugin.flush()

        #expect(state.analytics.lastIdentifiedUserID == "user-9")
        let calls = await recorder.calls
        #expect(
            calls == [
                .setOptedOut(false),
                .identify(userID: "user-9", properties: ["plan": .string("pro")]),
                .flush,
            ]
        )
    }

    @Test(".alias ignores empty and whitespace-only newIDs and analytics models conform to Hashable")
    func aliasValidationAndHashableConformances() async {
        let recorder = RecordingAnalyticsService()
        let plugin = makePlugin(service: recorder)
        var state = TestState()

        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "", previousID: "anon")))
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: " \n\t ", previousID: "anon")))
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "user-1", previousID: "anon")))
        _ = plugin.reduce(state: &state, action: .analytics(.alias(newID: "user-2", previousID: "  \n\t ")))
        await plugin.flush()

        let aliases = await recorder.aliasCalls
        #expect(
            aliases == [
                RecordingAnalyticsService.AliasCall(newID: "user-1", previousID: "anon"),
                RecordingAnalyticsService.AliasCall(newID: "user-2", previousID: nil),
            ]
        )

        let actionSet: Set<AnalyticsAction> = [.reset, .setOptedOut(true), .alias(newID: "a", previousID: nil)]
        #expect(actionSet.count == 3)
        let noOpSet: Set<NoOpAnalyticsService> = [NoOpAnalyticsService(), .noOp]
        #expect(noOpSet.count == 1)
        let callSet: Set<RecordingAnalyticsService.Call> = [.reset, .flush, .setOptedOut(false)]
        #expect(callSet.count == 3)
        let idSet: Set<RecordingAnalyticsService.IdentifyCall> = [
            RecordingAnalyticsService.IdentifyCall(userID: "u1", properties: ["k": .int(1)])
        ]
        #expect(idSet.count == 1)
    }

    @Test("plugin.cancel preserves chained opt-out withdrawal hooks and queued resets")
    func cancelPreservesWithdrawalHooksAndResets() async throws {
        let firstEntered = AsyncStream<Void>.makeStream()
        let releaseFirst = AsyncStream<Void>.makeStream()
        let consentLog = Mutex<[Int]>([])
        let grantLog = Mutex<[Bool]>([])
        let hookNumber = Mutex(0)
        let service = RecordingAnalyticsService()

        let plugin = makePlugin(
            service: service,
            onConsentChange: { optedOut in
                if !optedOut {
                    grantLog.withLock { $0.append(optedOut) }
                    return
                }
                let index = hookNumber.withLock { n -> Int in
                    n += 1
                    return n
                }
                consentLog.withLock { $0.append(index) }
                if index == 1 {
                    firstEntered.continuation.yield()
                    for await _ in releaseFirst.stream { break }
                }
            }
        )
        defer {
            releaseFirst.continuation.finish()
            firstEntered.continuation.finish()
            plugin.cancel()
        }
        var state = TestState()

        // Enqueue W1 <- W2 chained withdrawal hooks + queued reset, then an
        // opt-in grant, track, and identify behind them while W1 stalls the worker.
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(true)))
        _ = plugin.reduce(state: &state, action: .analytics(.setOptedOut(false)))
        _ = plugin.reduce(state: &state, action: .analytics(.track(AnalyticsEvent("dropped"))))
        _ = plugin.reduce(state: &state, action: .analytics(.identify(userID: "dropped-user")))

        try await waitForSignal(firstEntered.stream)
        plugin.cancel()
        releaseFirst.continuation.yield()
        releaseFirst.continuation.finish()
        firstEntered.continuation.finish()

        #expect(await plugin.flush(timeout: .seconds(10)))
        #expect(consentLog.withLock { $0 } == [1, 2])
        #expect(grantLog.withLock { $0 }.isEmpty)
        #expect(await service.resetCount == 1)
        #expect(await service.trackedEvents.isEmpty)
        #expect(await service.identifyCalls.isEmpty)
    }

    @Test("plugin.cancel marks unconfirmed identify dirty so the next dispatch resyncs")
    func cancelMarksUnconfirmedIdentifyForResync() async throws {
        let service = StallingIdentifyAnalyticsService()
        let plugin = makePlugin(
            service: service,
            identity: AnalyticsIdentity<TestState>(userID: \.userID)
        )
        defer {
            plugin.cancel()
            Task { await service.releaseIdentify() }
        }
        var state = TestState()
        state.userID = "u-resync"

        plugin.afterReduce(state: &state, action: .incrementBy(1))
        try await service.identifyStarted()
        #expect(state.analytics.lastIdentifiedUserID == "u-resync")

        plugin.cancel()
        await service.releaseIdentify()

        // State still holds "u-resync", yet the interrupted identify triggers a fresh sync.
        plugin.afterReduce(state: &state, action: .incrementBy(2))
        #expect(await plugin.flush(timeout: .seconds(10)))
        let calls = await service.recorder.identifyCalls
        #expect(calls.filter { $0.userID == "u-resync" }.count == 2)
    }
}

private actor StallingIdentifyAnalyticsService: AnalyticsService {
    let recorder = RecordingAnalyticsService()
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var hasStarted = false
    private var hasReleased = false

    func identifyStarted(timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !hasStarted {
            guard ContinuousClock.now < deadline else { throw AnalyticsTestTimeoutError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func releaseIdentify() {
        hasReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func track(_ event: AnalyticsEvent) async {
        await recorder.track(event)
    }

    func identify(userID: String, properties: [String: AnalyticsValue]) async {
        await recorder.identify(userID: userID, properties: properties)
        if !hasStarted {
            hasStarted = true
            if !hasReleased {
                await withCheckedContinuation { continuation in
                    if hasReleased {
                        continuation.resume()
                    } else {
                        releaseContinuation = continuation
                    }
                }
            }
        }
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

// `RecordingAnalyticsService` is shared — see RecordingAnalyticsService.swift.
