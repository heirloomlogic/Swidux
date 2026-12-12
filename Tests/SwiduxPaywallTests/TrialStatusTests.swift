//
//  TrialStatusTests.swift
//  SwiduxPaywallTests
//

import Foundation
import Swidux
import Synchronization
import Testing

@testable import SwiduxPaywall

@Suite("TrialStatus")
struct TrialStatusTests {
    @Test("none reports inactive, non-expired, and nil dates and remaining time")
    func noneProperties() {
        let status = TrialStatus.none
        #expect(status.isActive == false)
        #expect(status.isExpired == false)
        #expect(status.startedAt == nil)
        #expect(status.expiresAt == nil)
        #expect(status.timeRemaining(from: Date()) == nil)
        #expect(status.daysRemaining(from: Date()) == nil)
    }

    @Test("active computes remaining seconds and rounds partial days upward")
    func activeRemainingCalculations() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(14 * 86_400)
        let status = TrialStatus.active(startedAt: start, expiresAt: end)

        #expect(status.isActive == true)
        #expect(status.isExpired == false)
        #expect(status.startedAt == start)
        #expect(status.expiresAt == end)
        #expect(status.timeRemaining(from: start) == .seconds(14 * 86_400))
        #expect(status.daysRemaining(from: start) == 14)

        // 1 second left still reads as 1 day remaining for user messaging.
        #expect(status.daysRemaining(from: end.addingTimeInterval(-1)) == 1)
        // Exactly 24h left reads as 1 day remaining.
        #expect(status.daysRemaining(from: end.addingTimeInterval(-86_400)) == 1)
        // 24h + 1s left reads as 2 days remaining.
        #expect(status.daysRemaining(from: end.addingTimeInterval(-86_401)) == 2)
        // At or past expiry clamps to 0.
        #expect(status.timeRemaining(from: end) == .zero)
        #expect(status.daysRemaining(from: end) == 0)
        #expect(status.daysRemaining(from: end.addingTimeInterval(3600)) == 0)

        let farFuture = TrialStatus.active(startedAt: Date(timeIntervalSince1970: 0), expiresAt: .distantFuture)
        #expect(farFuture.timeRemaining(from: .distantPast) != nil)
    }

    @Test("expired reports endedAt and nil remaining duration")
    func expiredProperties() {
        let end = Date(timeIntervalSince1970: 2_000_000)
        let status = TrialStatus.expired(endedAt: end)
        #expect(status.isActive == false)
        #expect(status.isExpired == true)
        #expect(status.startedAt == nil)
        #expect(status.expiresAt == end)
        #expect(status.timeRemaining(from: end) == nil)
        #expect(status.daysRemaining(from: end) == nil)
    }

    @Test("TrialStatus round-trips through JSONEncoder and JSONDecoder")
    func codableRoundTrip() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(14 * 86_400)
        let cases: [TrialStatus] = [
            .none,
            .active(startedAt: start, expiresAt: end),
            .expired(endedAt: end),
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for original in cases {
            let data = try encoder.encode(original)
            let decoded = try decoder.decode(TrialStatus.self, from: data)
            #expect(decoded == original)
        }
    }

    @Test("CachedEntitlement decodes legacy JSON missing the trial field as .none")
    func cachedEntitlementDecodesLegacyPayload() throws {
        let json = #"{"isPro":true,"hasPermanentLicense":false,"cachedAt":0}"#
        let decoded = try JSONDecoder().decode(CachedEntitlement.self, from: Data(json.utf8))
        #expect(decoded.isPro == true)
        #expect(decoded.hasPermanentLicense == false)
        #expect(decoded.trial == .none)
    }

    @Test("EntitlementSnapshot, PaywallState, and PaywallStateObserver distinguish isPaid from active trial")
    @MainActor
    func gateAndPaidSemantics() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(7 * 86_400)

        let activeTrial = EntitlementSnapshot(trial: .active(startedAt: start, expiresAt: end))
        #expect(activeTrial.isGateSatisfied == true)
        #expect(activeTrial.isPaid == false)

        let expiredTrial = EntitlementSnapshot(trial: .expired(endedAt: end))
        #expect(expiredTrial.isGateSatisfied == false)
        #expect(expiredTrial.isPaid == false)

        var state = PaywallState(trial: .active(startedAt: start, expiresAt: end))
        #expect(state.isGateSatisfied == true)
        #expect(state.isPaid == false)

        let observer = PaywallState.makeObserver(from: state)
        #expect(observer.isGateSatisfied == true)
        #expect(observer.isPaid == false)
        #expect(observer.trial == .active(startedAt: start, expiresAt: end))

        state.trial = .expired(endedAt: end)
        PaywallState.apply(state, to: observer)
        #expect(state.isGateSatisfied == false)
        #expect(observer.isGateSatisfied == false)

        let lifetimeState = PaywallState(hasPermanentLicense: true, trial: state.trial)
        PaywallState.apply(lifetimeState, to: observer)
        #expect(observer.isPaid == true)
        #expect(observer.isGateSatisfied == true)
    }

    @Test("PaywallPlugin propagates trial on both live updates and cache seeds")
    @MainActor
    func pluginPropagatesTrial() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(14 * 86_400)
        let plugin = makePlugin()
        var state = TestState()

        let seed = EntitlementSnapshot(
            trial: .active(startedAt: start, expiresAt: end),
            source: .cacheSeed
        )
        _ = plugin.reduce(state: &state, action: .paywall(.customerInfoUpdated(seed)))
        #expect(state.paywall.trial == .active(startedAt: start, expiresAt: end))
        #expect(state.paywall.isGateSatisfied == true)

        let expired = EntitlementSnapshot(trial: .expired(endedAt: end), source: .live)
        _ = plugin.reduce(state: &state, action: .paywall(.customerInfoUpdated(expired)))
        #expect(state.paywall.trial == .expired(endedAt: end))
        #expect(state.paywall.isGateSatisfied == false)
    }

    @Test("ResilientPaywallService expires a cached active trial once its deadline passes or clock rolls back")
    func resilientServiceExpiresCachedTrial() async throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(3600)
        let clock = Mutex(start.addingTimeInterval(600))
        let kvStore = InMemoryKeyValueStore()
        kvStore.setValue(
            CachedEntitlement(
                isPro: false,
                hasPermanentLicense: false,
                trial: .active(startedAt: start, expiresAt: end),
                cachedAt: start.addingTimeInterval(600)
            ),
            for: .lastKnownEntitlement
        )

        let service = ResilientPaywallService(
            base: AlwaysFailingPaywallService(),
            store: kvStore,
            maxAttempts: 1,
            now: { clock.withLock { $0 } }
        )

        // While within the trial window, cached trial stays active.
        let active = try await service.customerInfo()
        #expect(active.trial == .active(startedAt: start, expiresAt: end))
        #expect(active.isGateSatisfied == true)

        // Once the trial deadline passes (even while cache age < maxCacheAge),
        // the cached trial transitions to .expired and drops the gate.
        clock.withLock { $0 = end.addingTimeInterval(1) }
        let expired = try await service.customerInfo()
        #expect(expired.trial == .expired(endedAt: end))
        #expect(expired.isGateSatisfied == false)

        // Rolling the clock back before startedAt - skewTolerance also expires
        // the cached trial rather than extending it.
        kvStore.setValue(
            CachedEntitlement(
                isPro: false,
                hasPermanentLicense: false,
                trial: .active(startedAt: start, expiresAt: end),
                cachedAt: start.addingTimeInterval(-30)
            ),
            for: .lastKnownEntitlement
        )
        clock.withLock { $0 = start.addingTimeInterval(-90) }
        let rolledBack = try await service.customerInfo()
        #expect(rolledBack.trial == .expired(endedAt: end))
        #expect(rolledBack.isGateSatisfied == false)
    }

    @Test("native introductory free trial (isPro + active trial) reports isPaid == false")
    @MainActor
    func nativeIntroTrialIsNotPaid() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(7 * 86_400)
        let introTrial = TrialStatus.active(startedAt: start, expiresAt: end)

        let snapshot = EntitlementSnapshot(isPro: true, hasPermanentLicense: false, trial: introTrial)
        #expect(snapshot.isPaid == false)
        #expect(snapshot.isGateSatisfied == true)

        let state = PaywallState(isPro: true, hasPermanentLicense: false, trial: introTrial)
        #expect(state.isPaid == false)
        #expect(state.isGateSatisfied == true)

        let observer = PaywallState.makeObserver(from: state)
        #expect(observer.isPaid == false)
        #expect(observer.isGateSatisfied == true)
    }

    @Test("TrialStatus.isActive(at:) checks active window boundaries")
    func trialStatusIsActiveAtDate() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(3600)
        let active = TrialStatus.active(startedAt: start, expiresAt: end)

        #expect(active.isActive(at: start) == true)
        #expect(active.isActive(at: end.addingTimeInterval(-1)) == true)
        #expect(active.isActive(at: end) == false)
        #expect(active.isActive(at: end.addingTimeInterval(10)) == false)
        #expect(TrialStatus.none.isActive(at: start) == false)
        #expect(TrialStatus.expired(endedAt: end).isActive(at: start) == false)
    }
}

private struct AlwaysFailingPaywallService: PaywallService {
    private enum StubError: Error { case offline }
    func customerInfo() async throws -> EntitlementSnapshot { throw StubError.offline }
    func customerInfoStream() -> AsyncStream<EntitlementSnapshot> { AsyncStream { $0.finish() } }
    func restorePurchases() async throws -> EntitlementSnapshot { throw StubError.offline }
}
