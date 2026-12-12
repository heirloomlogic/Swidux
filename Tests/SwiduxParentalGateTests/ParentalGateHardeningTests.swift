//
//  ParentalGateHardeningTests.swift
//  SwiduxParentalGateTests
//
//  Tests for ParentalGate hardening, action Equatable conformance, challenge
//  uniqueness, zero-cooldown behavior, actor persistence, and SwiftUI sheets.
//

import Foundation
import Swidux
import SwiftUI
import Synchronization
import Testing

@testable import SwiduxParentalGate

@Swidux
nonisolated private struct GateHostState: Equatable, Sendable {
    @Slice var parentalGate: ParentalGateState = .init()
}

private enum GateHostAction: Sendable, Equatable {
    case parentalGate(ParentalGateAction)
}

private final class RecordingKeyValueStore: KeyValueStore, Sendable {
    private let inner = InMemoryKeyValueStore()
    private let writesLock = Mutex(0)

    var writeCount: Int { writesLock.withLock { $0 } }

    func lookup<Value: Codable>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> {
        inner.lookup(key)
    }

    @discardableResult
    func setValue<Value: Codable>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        writesLock.withLock { $0 += 1 }
        return inner.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value: Codable>(for key: KVKey<Value>) -> Bool {
        writesLock.withLock { $0 += 1 }
        return inner.removeValue(for: key)
    }

    func contains<Value: Codable>(_ key: KVKey<Value>) -> Bool {
        inner.contains(key)
    }
}

private struct ParentalGateHostView: View {
    let store: Store<GateHostState, GateHostAction>

    var body: some View {
        VStack {
            Text("Settings")
                .parentalGate(store: store, state: \.parentalGate, action: GateHostAction.parentalGate)

            Text("Custom")
                .parentalGate(
                    store: store,
                    state: \.parentalGate,
                    action: GateHostAction.parentalGate
                ) {
                    Text("Custom Gate")
                }

            Text("Observer")
                .parentalGate(state: store.observer.parentalGate) { action in
                    store.send(.parentalGate(action))
                }
        }
    }
}

@Suite("ParentalGate hardening and ergonomics")
@MainActor
struct ParentalGateHardeningTests {
    private func makeStore(
        initialState: GateHostState = GateHostState(),
        plugin: ParentalGatePlugin<GateHostState, GateHostAction>
    ) -> Store<GateHostState, GateHostAction> {
        Store(
            initialState: initialState,
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
    }

    @Test("ParentalGateAction conforms to Equatable across all cases")
    func actionEquatable() {
        #expect(ParentalGateAction.request(reason: "a") == .request(reason: "a"))
        #expect(ParentalGateAction.request(reason: "a") != .request(reason: "b"))
        #expect(ParentalGateAction.dismiss == .dismiss)
        #expect(ParentalGateAction.regenerateChallenge == .regenerateChallenge)
        #expect(ParentalGateAction.submitAnswer(42) == .submitAnswer(42))
        #expect(ParentalGateAction.submitAnswer(42) != .submitAnswer(7))
        #expect(ParentalGateAction.answerAccepted(reason: "a") == .answerAccepted(reason: "a"))
        #expect(ParentalGateAction.answerRejected == .answerRejected)
        #expect(ParentalGateAction.cooldownExpired == .cooldownExpired)
        #expect(ParentalGateAction.clearPassedReasons == .clearPassedReasons)
        #expect(ParentalGatePassPolicy.everyRequest != .perSession)
    }

    @Test("MathChallenge.prompt formats operators cleanly and standard minus stays at least 5 apart")
    func challengePromptAndMinusMargin() {
        #expect(MathChallenge(left: 14, right: 9, op: .plus).prompt == "14 + 9")
        #expect(MathChallenge(left: 42, right: 17, op: .minus).prompt == "42 − 17")
        #expect(MathChallenge(left: 7, right: 6, op: .times).prompt == "7 × 6")

        for _ in 0..<200 {
            let challenge = ParentalChallengeSource.standard.generate()
            if challenge.op == .minus {
                #expect(challenge.right >= 5)
                #expect(challenge.right <= challenge.left - 5)
                #expect(challenge.expected >= 5)
            }
        }
    }

    @Test("State and observer report isPresented and isInCooldown consistently and hydrated(from:now:) prunes expired")
    func statePropertiesAndNowHydration() {
        var state = ParentalGateState()
        #expect(!state.isPresented)
        #expect(!state.isInCooldown)

        state.pendingReason = "export"
        state.cooldownUntil = Date(timeIntervalSince1970: 2_000)
        #expect(state.isPresented)
        #expect(state.isInCooldown)

        let observer = ParentalGateState.makeObserver(from: state)
        #expect(observer.isPresented)
        #expect(observer.isInCooldown)

        let kv = InMemoryKeyValueStore()
        let activeFuture = Date(timeIntervalSince1970: 5_000)
        _ = kv.setValue(
            ParentalGateLockout(ParentalGateState(attempts: 2, cooldownUntil: activeFuture)),
            for: .parentalGateLockout
        )

        let kept = ParentalGateState.hydrated(from: kv, now: Date(timeIntervalSince1970: 4_000))
        #expect(kept.attempts == 2)
        #expect(kept.cooldownUntil == activeFuture)

        let expired = ParentalGateState.hydrated(from: kv, now: Date(timeIntervalSince1970: 6_000))
        #expect(expired.attempts == 2)
        #expect(expired.cooldownUntil == nil)
    }

    @Test("Duplicate request keeps the active challenge while switching reason generates a new one")
    func duplicateRequestPreservesChallenge() {
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } }
        )
        var state = GateHostState()

        _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "purchase")))
        let initial = state.parentalGate.challenge
        #expect(initial != nil)

        _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "purchase")))
        #expect(state.parentalGate.challenge == initial)

        // With a distinct reason the gate switches `pendingReason` and picks a challenge.
        _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "settings")))
        #expect(state.parentalGate.pendingReason == "settings")
        #expect(state.parentalGate.challenge != nil)
    }

    @Test("Regenerate respects active cooldown and seeks a distinct challenge otherwise")
    func regenerateCooldownGuardAndDistinctness() {
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } }
        )
        var state = GateHostState()
        _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "purchase")))
        let before = state.parentalGate.challenge
        #expect(before != nil)

        _ = plugin.reduce(state: &state, action: .parentalGate(.regenerateChallenge))
        #expect(state.parentalGate.challenge != before)

        // During cooldown regenerate is ignored.
        let lockedChallenge = state.parentalGate.challenge
        state.parentalGate.cooldownUntil = Date().addingTimeInterval(60)
        _ = plugin.reduce(state: &state, action: .parentalGate(.regenerateChallenge))
        #expect(state.parentalGate.challenge == lockedChallenge)
    }

    @Test("Zero cooldown resets attempts after attemptLimit without setting cooldownUntil")
    func zeroCooldownDoesNotLockOut() async throws {
        let fixedChallenge = MathChallenge(left: 2, right: 3, op: .plus)
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } },
            challengeSource: .fixed(fixedChallenge),
            attemptLimit: 2,
            cooldown: .zero
        )
        let testStore = TestStore(
            initialState: GateHostState(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        try testStore.send(.parentalGate(.request(reason: "purchase"))) {
            $0.parentalGate.pendingReason = "purchase"
            $0.parentalGate.challenge = fixedChallenge
        }
        for attempt in 1...2 {
            let wrong = fixedChallenge.expected + 1
            try testStore.send(.parentalGate(.submitAnswer(wrong))) {
                $0.parentalGate.attempts = attempt < 2 ? attempt : 0
            }
            try await testStore.receive(.parentalGate(.answerRejected))
        }
        try await testStore.finish()

        #expect(testStore.state.parentalGate.attempts == 0)
        #expect(testStore.state.parentalGate.cooldownUntil == nil)
    }

    @Test("Persistence survives expiry cancelInFlight across repeated requests")
    func persistenceSurvivesCancelledExpiry() async {
        let kv = RecordingKeyValueStore()
        let fixedNow = Date(timeIntervalSince1970: 10_000)
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } },
            attemptLimit: 1,
            cooldown: .seconds(60),
            now: { fixedNow },
            keyValueStore: kv
        )
        let store = makeStore(plugin: plugin)

        store.send(.parentalGate(.request(reason: "purchase")))
        let wrong = (store.observer.parentalGate.challenge?.expected ?? 0) + 1
        store.send(.parentalGate(.submitAnswer(wrong)))
        await plugin.flush()

        let persisted = kv.value(.parentalGateLockout)
        #expect(persisted?.cooldownUntil == fixedNow.addingTimeInterval(60))
        let baselineWrites = kv.writeCount

        // Dispatch an unrelated expired cooldown update and repeated `.request` back-to-back
        // with a pre-expired hydrated state so `cooldownUntil` transitions and cancels in-flight expiry.
        let kv2 = RecordingKeyValueStore()
        _ = kv2.setValue(
            ParentalGateLockout(
                ParentalGateState(attempts: 2, cooldownUntil: fixedNow.addingTimeInterval(300))
            ),
            for: .parentalGateLockout
        )
        let plugin2 = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } },
            cooldown: .seconds(30),
            now: { fixedNow },
            keyValueStore: kv2
        )
        let store2 = makeStore(
            initialState: GateHostState(parentalGate: .hydrated(from: kv2, now: fixedNow)),
            plugin: plugin2
        )
        let before2 = kv2.writeCount
        store2.send(.parentalGate(.request(reason: "a")))
        store2.send(.parentalGate(.request(reason: "a")))
        await plugin2.flush()

        #expect(baselineWrites >= 1)
        #expect(kv2.writeCount > before2)
        #expect(kv2.value(.parentalGateLockout)?.cooldownUntil == fixedNow.addingTimeInterval(30))
    }

    @Test("SwiftUI .parentalGate modifiers compile cleanly")
    func swiftUIModifiersCompile() {
        let store = Store<GateHostState, GateHostAction>(
            initialState: GateHostState(),
            reducer: { _, _ in nil }
        )
        _ = ParentalGateHostView(store: store).body
    }

    @Test("submitAnswer wrong after elapsed cooldown rearms cooldown without cancelling its new timer")
    func submitWrongAfterElapsedCooldownRearmsNewCooldownTimer() async throws {
        let fixedChallenge = MathChallenge(left: 2, right: 3, op: .plus)
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } },
            challengeSource: .fixed(fixedChallenge),
            attemptLimit: 1,
            cooldown: .milliseconds(40)
        )
        let store = makeStore(
            initialState: GateHostState(
                parentalGate: ParentalGateState(
                    pendingReason: "buy",
                    challenge: fixedChallenge,
                    cooldownUntil: Date().addingTimeInterval(-1)
                )
            ),
            plugin: plugin
        )
        defer { store.cancelEffects() }

        store.send(.parentalGate(.submitAnswer(999)))
        #expect(store.parentalGate.cooldownUntil != nil)

        for _ in 0..<50 where store.parentalGate.cooldownUntil != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.parentalGate.cooldownUntil == nil)
    }
}
