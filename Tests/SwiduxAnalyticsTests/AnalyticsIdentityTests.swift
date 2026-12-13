//
//  AnalyticsIdentityTests.swift
//  SwiduxAnalyticsTests
//

import Foundation
import Swidux
import Testing

@testable import SwiduxAnalytics

@Suite("AnalyticsIdentity keypath inits")
@MainActor
struct AnalyticsIdentityTests {
    // MARK: - Fixtures

    struct State: Sendable, Equatable {
        var analytics = AnalyticsState()
        var deviceID: String = ""
        var userID: String? = nil
    }

    enum Action: Sendable, Equatable {
        case analytics(AnalyticsAction)
        case touch
    }

    func makePlugin(
        service: any AnalyticsService,
        identity: AnalyticsIdentity<State>
    ) -> AnalyticsPlugin<State, Action> {
        AnalyticsPlugin(
            state: \.analytics,
            extractAction: {
                if case .analytics(let a) = $0 { return a }
                return nil
            },
            service: service,
            mapper: .none,
            identity: identity
        )
    }

    // MARK: - Non-optional keypath overload (device-stable identity)

    @Test("non-optional keypath identifies from an always-present property")
    func nonOptionalKeyPathIdentifies() async {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<State>(
            userID: \.deviceID,
            userProperties: { _ in ["tier": .string("free")] }
        )
        let plugin = makePlugin(service: service, identity: identity)
        var state = State()
        state.deviceID = "device-abc"

        plugin.afterReduce(state: &state, action: .touch)
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.userID == "device-abc")
        #expect(calls.first?.properties["tier"] == .string("free"))
        #expect(state.analytics.lastIdentifiedUserID == "device-abc")
    }

    @Test("non-optional keypath is a no-op when the ID is unchanged")
    func nonOptionalKeyPathStable() async {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<State>(userID: \.deviceID)
        let plugin = makePlugin(service: service, identity: identity)
        var state = State()
        state.deviceID = "device-abc"
        state.analytics.lastIdentifiedUserID = "device-abc"

        plugin.afterReduce(state: &state, action: .touch)
        await plugin.flush()

        let calls = await service.identifyCalls
        let resets = await service.resetCount
        #expect(calls.isEmpty)
        #expect(resets == 0)
    }

    // MARK: - Optional keypath overload (auth) — regression guard

    @Test("optional keypath fires identify on nil → value")
    func optionalKeyPathIdentifiesOnSignIn() async {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<State>(userID: \.userID)
        let plugin = makePlugin(service: service, identity: identity)
        var state = State()
        state.userID = "u1"

        plugin.afterReduce(state: &state, action: .touch)
        await plugin.flush()

        let calls = await service.identifyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.userID == "u1")
    }

    @Test("optional keypath fires reset on value → nil")
    func optionalKeyPathResetsOnSignOut() async {
        let service = RecordingAnalyticsService()
        let identity = AnalyticsIdentity<State>(userID: \.userID)
        let plugin = makePlugin(service: service, identity: identity)
        var state = State()
        state.analytics.lastIdentifiedUserID = "u1"
        state.userID = nil

        plugin.afterReduce(state: &state, action: .touch)
        await plugin.flush()

        let resets = await service.resetCount
        #expect(resets == 1)
        #expect(state.analytics.lastIdentifiedUserID == nil)
    }

    // MARK: - Overload resolution

    @Test("each keypath value type selects its intended overload, unambiguously")
    func overloadResolution() async {
        let device = AnalyticsIdentity<State>(userID: \.deviceID)
        let auth = AnalyticsIdentity<State>(userID: \.userID)

        var state = State()
        state.deviceID = "d1"
        state.userID = nil

        #expect(device.userID(state) == "d1")
        #expect(auth.userID(state) == nil)
    }

    // MARK: - Memoizing observing projection

    @Test("observing skips re-evaluating userID and userProperties while projection is unchanged")
    func observingMemoizesUntilProjectionChanges() async {
        struct IdentityProjection: Equatable, Sendable {
            let userID: String?
            let deviceID: String
        }

        var idCalls = 0
        var propsCalls = 0
        let identity = AnalyticsIdentity<State>.observing(
            { IdentityProjection(userID: $0.userID, deviceID: $0.deviceID) },
            userID: { proj in
                idCalls += 1
                return proj.userID
            },
            userProperties: { proj in
                propsCalls += 1
                return ["device": .string(proj.deviceID)]
            }
        )
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: identity)
        var state = State()
        state.deviceID = "dev-1"
        state.userID = "user-1"

        // Unrelated analytics field changes must not invalidate the projection.
        plugin.afterReduce(state: &state, action: .touch)
        state.analytics.currentScreen = "Home"
        plugin.afterReduce(state: &state, action: .touch)
        state.analytics.currentScreen = "Settings"
        plugin.afterReduce(state: &state, action: .touch)

        #expect(idCalls == 1)
        #expect(propsCalls == 1)

        // Changing projected userID recomputes and triggers a new identify.
        state.userID = "user-2"
        plugin.afterReduce(state: &state, action: .touch)
        #expect(idCalls == 2)
        #expect(propsCalls == 2)

        await plugin.flush()
        let calls = await service.identifyCalls
        #expect(calls.map(\.userID) == ["user-1", "user-2"])
    }

    @Test("observing invokes projection once per dispatch and skips unchanged dispatches")
    func observingInvokesProjectionOncePerDispatch() async {
        struct Proj: Equatable, Sendable {
            let userID: String?
            let plan: String
        }
        var projectionCalls = 0
        var propsCalls = 0
        let identity = AnalyticsIdentity<State>.observing(
            { state in
                projectionCalls += 1
                return Proj(userID: state.userID, plan: state.deviceID)
            },
            userID: \.userID,
            userProperties: { proj in
                propsCalls += 1
                return ["plan": .string(proj.plan)]
            }
        )
        let service = RecordingAnalyticsService()
        let plugin = makePlugin(service: service, identity: identity)
        var state = State(deviceID: "pro", userID: "u-once")

        plugin.afterReduce(state: &state, action: .touch)
        #expect(projectionCalls == 1)
        #expect(propsCalls == 1)

        // Second dispatch with equal projection evaluates projection ONCE more and skips userProperties.
        plugin.afterReduce(state: &state, action: .touch)
        #expect(projectionCalls == 2)
        #expect(propsCalls == 1)
    }
}
