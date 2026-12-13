import Foundation
import Swidux
import Synchronization
import Testing

@testable import SwiduxParentalGate

extension ParentalGatePluginTests {
    @Test("Rapid wrong answers consume the limit before their notifications run")
    func rapidSubmissionsAreCountedSynchronously() {
        let now = Date()
        let plugin = makePlugin(attemptLimit: 2, passPolicy: .perSession, now: { now })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "settings")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(99)))
        _ = plugin.reduce(state: &state, action: .parental(.dismiss))
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "settings")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(99)))
        #expect(state.parental.cooldownUntil == now.addingTimeInterval(30))
        #expect(plugin.reduce(state: &state, action: .parental(.submitAnswer(5))) == nil)
        #expect(state.parental.pendingReason == "settings")
        #expect(state.parental.passedReasons.isEmpty)
    }

    @Test("Delayed notifications cannot mutate a newer gate or expire its cooldown")
    func staleNotificationsDoNotChangeGate() {
        let now = Date()
        let plugin = makePlugin(now: { now })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "new")))
        state.parental.cooldownUntil = now.addingTimeInterval(30)
        let before = state.parental
        _ = plugin.reduce(state: &state, action: .parental(.answerAccepted(reason: "old")))
        _ = plugin.reduce(state: &state, action: .parental(.answerRejected))
        _ = plugin.reduce(state: &state, action: .parental(.cooldownExpired))
        #expect(state.parental == before)
    }

    @Test("repeated requests during cooldown deduplicate expiry timers")
    @MainActor
    func repeatedRequestsDuringCooldownDeduplicateExpiryTimers() async throws {
        let expiredCount = Mutex(0)
        let plugin = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: {
                guard case .gate(let a) = $0 else { return nil }
                return a
            },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .milliseconds(80)
        )
        let store = Store(
            initialState: LockoutStoreRoot(),
            reducer: { _, action in
                if case .gate(.cooldownExpired) = action {
                    expiredCount.withLock { $0 += 1 }
                }
                return nil
            },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }

        store.send(.gate(.request(reason: "purchase")))
        store.send(.gate(.submitAnswer(99)))
        #expect(store.parentalGate.cooldownUntil != nil)

        for _ in 0..<5 {
            store.send(.gate(.request(reason: "purchase")))
        }

        let cooldownDeadline1 = ContinuousClock.now + .seconds(10)
        while store.parentalGate.cooldownUntil != nil, ContinuousClock.now < cooldownDeadline1 {
            try await Task.sleep(for: .milliseconds(5))
        }
        // Allow any stray duplicate timers a brief window to fire if not cancelled.
        try await Task.sleep(for: .milliseconds(50))

        #expect(store.parentalGate.cooldownUntil == nil)
        #expect(expiredCount.withLock { $0 } == 1)
    }

    @Test("request after store.cancelEffects() still re-arms cooldown expiry")
    @MainActor
    func requestAfterCancelEffectsRearmsCooldown() async throws {
        let expiredCount = Mutex(0)
        let plugin = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: {
                guard case .gate(let a) = $0 else { return nil }
                return a
            },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .milliseconds(60)
        )
        let store = Store(
            initialState: LockoutStoreRoot(),
            reducer: { _, action in
                if case .gate(.cooldownExpired) = action {
                    expiredCount.withLock { $0 += 1 }
                }
                return nil
            },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }

        store.send(.gate(.request(reason: "purchase")))
        store.send(.gate(.submitAnswer(99)))
        store.cancelEffects()

        store.send(.gate(.request(reason: "purchase")))
        let cooldownDeadline1 = ContinuousClock.now + .seconds(10)
        while store.parentalGate.cooldownUntil != nil, ContinuousClock.now < cooldownDeadline1 {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(store.parentalGate.cooldownUntil == nil)
        #expect(expiredCount.withLock { $0 } == 1)
    }
}
