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

private final class RecordingKeyValueStore: SecureKeyValueStore, Sendable {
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

    @Test(
        "MathChallenge.prompt formats operators cleanly and standard challenges require carrying, borrowing, or upper multiplication"
    )
    func challengePromptAndMinusMargin() throws {
        #expect(MathChallenge(left: 14, right: 9, op: .plus).prompt == "14 + 9")
        #expect(MathChallenge(left: 42, right: 17, op: .minus).prompt == "42 − 17")
        #expect(MathChallenge(left: 7, right: 6, op: .times).prompt == "7 × 6")

        // MathChallenge Codable round-trip and overflow-safe expected saturation.
        let sample = MathChallenge(left: 28, right: 19, op: .minus)
        let data = try JSONEncoder().encode(sample)
        #expect(try JSONDecoder().decode(MathChallenge.self, from: data) == sample)
        #expect(MathChallenge(left: Int.max, right: 1, op: .plus).expected == Int.max)
        #expect(MathChallenge(left: Int.min, right: 1, op: .minus).expected == Int.min)
        #expect(MathChallenge(left: Int.max, right: 2, op: .times).expected == Int.max)
        #expect(MathChallenge(left: Int.max, right: -2, op: .times).expected == Int.min)

        for _ in 0..<200 {
            let challenge = ParentalChallengeSource.standard.generate()
            switch challenge.op {
            case .plus:
                #expect((15...49).contains(challenge.left))
                #expect((11...49).contains(challenge.right))
                #expect((challenge.left % 10) + (challenge.right % 10) >= 10)
            case .minus:
                #expect((30...87).contains(challenge.left))
                #expect((11...79).contains(challenge.right))
                #expect((challenge.left % 10) < (challenge.right % 10))
                #expect(challenge.expected >= 1)
            case .times:
                #expect((6...12).contains(challenge.left))
                #expect((7...12).contains(challenge.right))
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

    @Test("Duplicate request and switching reason preserve the active unattempted challenge")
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

        // With a distinct reason the gate switches `pendingReason` while retaining
        // the unattempted challenge so reason switching cannot farm easier problems.
        _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "settings")))
        #expect(state.parentalGate.pendingReason == "settings")
        #expect(state.parentalGate.challenge == initial)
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
            try await testStore.receive(.parentalGate(.answerRejected), timeout: .seconds(10))
        }
        try await testStore.finish(timeout: .seconds(10))

        #expect(testStore.state.parentalGate.attempts == 0)
        #expect(testStore.state.parentalGate.cooldownUntil == nil)
    }

    @Test("Persistence survives expiry cancelInFlight across repeated requests")
    func persistenceSurvivesCancelledExpiry() async throws {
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
        defer { store.cancelEffects() }

        store.send(.parentalGate(.request(reason: "purchase")))
        let wrong = (store.observer.parentalGate.challenge?.expected ?? 0) + 1
        store.send(.parentalGate(.submitAnswer(wrong)))

        // Wait for effect-driven persistence before flushing so cancelled expiry timers cannot hide dropped writes.
        let deadline1 = ContinuousClock.now + .seconds(10)
        while kv.value(.parentalGateLockout)?.cooldownUntil != fixedNow.addingTimeInterval(60),
            ContinuousClock.now < deadline1
        {
            try await Task.sleep(for: .milliseconds(5))
        }

        let persisted = kv.value(.parentalGateLockout)
        #expect(persisted?.cooldownUntil == fixedNow.addingTimeInterval(60))
        let baselineWrites = kv.writeCount
        await plugin.flush()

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
        defer { store2.cancelEffects() }
        let before2 = kv2.writeCount
        store2.send(.parentalGate(.request(reason: "a")))
        store2.send(.parentalGate(.request(reason: "a")))

        let deadline2 = ContinuousClock.now + .seconds(10)
        while kv2.writeCount <= before2
            || kv2.value(.parentalGateLockout)?.cooldownUntil != fixedNow.addingTimeInterval(30),
            ContinuousClock.now < deadline2
        {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(baselineWrites >= 1)
        #expect(kv2.writeCount > before2)
        #expect(kv2.value(.parentalGateLockout)?.cooldownUntil == fixedNow.addingTimeInterval(30))
        await plugin2.flush()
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

        let cooldownDeadline = ContinuousClock.now + .seconds(10)
        while store.parentalGate.cooldownUntil != nil, ContinuousClock.now < cooldownDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.parentalGate.cooldownUntil == nil)
    }

    @Test("parseParentalAnswer normalizes Unicode decimal digits, strips bidi marks, and rejects invalid input")
    func parseParentalAnswerUnicodeAndValidation() {
        #expect(parseParentalAnswer("25") == 25)
        #expect(parseParentalAnswer("  25 \n") == 25)
        #expect(parseParentalAnswer("\u{202E}25\u{202C}") == 25)
        #expect(parseParentalAnswer("\u{200E}42\u{200F}") == 42)
        #expect(parseParentalAnswer("\u{061C}\u{2066}-12\u{2069}") == -12)
        #expect(parseParentalAnswer("٢٥") == 25)
        #expect(parseParentalAnswer("۲۵") == 25)
        #expect(parseParentalAnswer("२५") == 25)
        #expect(parseParentalAnswer("２５") == 25)
        #expect(parseParentalAnswer("\u{2212}12") == -12)
        #expect(parseParentalAnswer("\u{FF0D}２５") == -25)
        #expect(parseParentalAnswer("-12") == -12)
        #expect(parseParentalAnswer("+42") == 42)
        #expect(parseParentalAnswer("\u{FF0B}42") == 42)
        #expect(parseParentalAnswer("+") == nil)
        #expect(parseParentalAnswer("5️⃣") == nil)
        #expect(parseParentalAnswer("12a") == nil)
        #expect(parseParentalAnswer("-") == nil)
        #expect(parseParentalAnswer("") == nil)
    }

    @Test("parentalGateCooldownSeconds clamps extreme future timestamps without trapping")
    func cooldownSecondsClampsExtremeFutureWithoutTrapping() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(parentalGateCooldownSeconds(until: now.addingTimeInterval(-10), now: now) == 0)
        #expect(parentalGateCooldownSeconds(until: now, now: now) == 0)
        #expect(parentalGateCooldownSeconds(until: now.addingTimeInterval(0.1), now: now) == 1)
        #expect(
            parentalGateCooldownSeconds(until: Date(timeIntervalSinceReferenceDate: 1e20), now: now)
                == Int.max
        )
        #expect(
            parentalGateCooldownSeconds(
                until: now.addingTimeInterval(Double(Int.max)),
                now: now
            ) == Int.max
        )
        #expect(
            parentalGateCooldownSeconds(until: .distantFuture, now: now)
                >= min(Int.max, Int(clamping: Int64(60_000_000_000)))
        )
        #expect(parentalGateCooldownSeconds(until: .distantPast, now: now) == 0)
    }

    @Test("zero cooldown clears hydrated cooldownUntil synchronously on regenerate and request")
    func zeroCooldownClearsHydratedLockoutSynchronously() async throws {
        let fixedChallenge = MathChallenge(left: 2, right: 3, op: .plus)
        let alternateChallenge = MathChallenge(left: 4, right: 5, op: .plus)
        let callIndex = Mutex(0)
        let source = ParentalChallengeSource {
            let idx = callIndex.withLock { c -> Int in
                c += 1
                return c
            }
            return idx == 1 ? alternateChallenge : fixedChallenge
        }
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } },
            challengeSource: source,
            attemptLimit: 1,
            cooldown: .zero
        )

        var regenState = GateHostState(
            parentalGate: ParentalGateState(
                pendingReason: "buy",
                challenge: fixedChallenge,
                cooldownUntil: Date().addingTimeInterval(600)
            )
        )
        let regenEffect = plugin.reduce(state: &regenState, action: .parentalGate(.regenerateChallenge))
        #expect(regenState.parentalGate.cooldownUntil == nil)
        #expect(regenState.parentalGate.challenge == alternateChallenge)
        var regenActions: [GateHostAction] = []
        try await regenEffect? { regenActions.append($0) }
        #expect(regenActions.isEmpty)

        var reqState = GateHostState(
            parentalGate: ParentalGateState(cooldownUntil: Date().addingTimeInterval(600))
        )
        let reqEffect = plugin.reduce(state: &reqState, action: .parentalGate(.request(reason: "export")))
        #expect(reqState.parentalGate.cooldownUntil == nil)
        #expect(reqState.parentalGate.pendingReason == "export")
        #expect(reqState.parentalGate.challenge != nil)
        #expect(reqEffect == nil)
    }

    @Test("elapsed pinned cooldown cancels stale expiry timer cleanly in TestStore")
    func elapsedPinnedCooldownCancelsCleanlyInTestStore() async throws {
        let fixedChallenge = MathChallenge(left: 2, right: 3, op: .plus)
        let fixedNow = Date(timeIntervalSince1970: 1_000_000)
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let action) = $0 { action } else { nil } },
            challengeSource: .fixed(fixedChallenge),
            attemptLimit: 1,
            cooldown: .milliseconds(500),
            now: { fixedNow }
        )
        let testStore = TestStore(
            initialState: GateHostState(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        try testStore.send(.parentalGate(.request(reason: "buy"))) {
            $0.parentalGate.pendingReason = "buy"
            $0.parentalGate.challenge = fixedChallenge
        }
        try testStore.send(.parentalGate(.submitAnswer(999))) {
            $0.parentalGate.cooldownUntil = fixedNow.addingTimeInterval(0.5)
        }
        try await testStore.receive(.parentalGate(.answerRejected), timeout: .seconds(10))

        // Simulate scene cancellation before cooldown expires, then let the pinned deadline elapse.
        testStore.cancelEffects()
        try await Task.sleep(for: .milliseconds(550))

        try testStore.send(.parentalGate(.request(reason: "export"))) {
            $0.parentalGate.pendingReason = "export"
            $0.parentalGate.cooldownUntil = nil
        }
        try await testStore.finish(timeout: .seconds(10))
    }

    @Test("maxRegenerations caps challenge cycling across dismiss/request and resets on accept or cooldown")
    func maxRegenerationsCapsAcrossDismissAndResets() async throws {
        let index = Mutex(0)
        let rotatingSource = ParentalChallengeSource {
            let n = index.withLock { c -> Int in
                c += 1
                return c
            }
            return MathChallenge(left: 10 + n, right: n, op: .plus)
        }
        let fixedNow = Date(timeIntervalSince1970: 1_000_000)
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let a) = $0 { a } else { nil } },
            challengeSource: rotatingSource,
            attemptLimit: 1,
            cooldown: .seconds(30),
            maxRegenerations: 1,
            now: { fixedNow }
        )
        let testStore = TestStore(
            initialState: GateHostState(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        #expect(testStore.store.observer.parentalGate.canRegenerate)
        try testStore.send(.parentalGate(.request(reason: "buy"))) {
            $0.parentalGate.pendingReason = "buy"
            $0.parentalGate.challenge = MathChallenge(left: 11, right: 1, op: .plus)
        }
        try testStore.send(.parentalGate(.regenerateChallenge)) {
            $0.parentalGate.regenerations = 1
            $0.parentalGate.challenge = MathChallenge(left: 12, right: 2, op: .plus)
        }
        #expect(!testStore.store.observer.parentalGate.canRegenerate)

        // Second regenerate hits cap and keeps challenge unchanged.
        try testStore.send(.parentalGate(.regenerateChallenge))

        // Dismiss + re-request must retain both `regenerations` and the unattempted challenge.
        let unattempted = MathChallenge(left: 12, right: 2, op: .plus)
        try testStore.send(.parentalGate(.dismiss)) {
            $0.parentalGate.pendingReason = nil
            $0.parentalGate.challenge = nil
        }
        try testStore.send(.parentalGate(.request(reason: "buy"))) {
            $0.parentalGate.pendingReason = "buy"
            $0.parentalGate.challenge = unattempted
        }
        #expect(!testStore.store.observer.parentalGate.canRegenerate)
        try testStore.send(.parentalGate(.regenerateChallenge))

        // Answering the retained challenge correctly resets regenerations back to 0.
        try testStore.send(.parentalGate(.submitAnswer(unattempted.expected))) {
            $0.parentalGate.pendingReason = nil
            $0.parentalGate.challenge = nil
            $0.parentalGate.regenerations = 0
        }
        try await testStore.receive(.parentalGate(.answerAccepted(reason: "buy")), timeout: .seconds(10))
        #expect(testStore.store.observer.parentalGate.canRegenerate)
        try await testStore.finish(timeout: .seconds(10))
    }

    @Test("regenerations and activeChallenge persist across relaunch and lazy hydration merges unreadable keychain")
    func persistedRegenerationsActiveChallengeAndLazyRehydration() async throws {
        let index = Mutex(0)
        let rotatingSource = ParentalChallengeSource {
            let n = index.withLock { c -> Int in
                c += 1
                return c
            }
            return MathChallenge(left: 20 + n, right: n, op: .plus)
        }
        let kv = InMemoryKeyValueStore()
        let fixedNow = Date(timeIntervalSince1970: 2_000_000)

        let plugin1 = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let a) = $0 { a } else { nil } },
            challengeSource: rotatingSource,
            attemptLimit: 3,
            cooldown: .seconds(30),
            maxRegenerations: 1,
            now: { fixedNow },
            keyValueStore: kv
        )
        let store1 = makeStore(plugin: plugin1)
        defer { store1.cancelEffects() }
        store1.send(.parentalGate(.request(reason: "buy")))
        store1.send(.parentalGate(.regenerateChallenge))
        let persistedChallenge = store1.parentalGate.challenge
        await store1.flush()

        #expect(kv.value(.parentalGateLockout)?.regenerations == 1)
        #expect(kv.value(.parentalGateLockout)?.activeChallenge == persistedChallenge)

        // Simulate relaunch: regenerated challenge and used regeneration count survive.
        let hydrated = ParentalGateState.hydrated(from: kv, now: fixedNow)
        #expect(hydrated.regenerations == 1)
        let plugin2 = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let a) = $0 { a } else { nil } },
            challengeSource: rotatingSource,
            attemptLimit: 3,
            cooldown: .seconds(30),
            maxRegenerations: 1,
            now: { fixedNow },
            keyValueStore: kv
        )
        let store2 = makeStore(
            initialState: GateHostState(parentalGate: hydrated),
            plugin: plugin2
        )
        defer { store2.cancelEffects() }
        store2.send(.parentalGate(.request(reason: "settings")))
        #expect(store2.parentalGate.challenge == persistedChallenge)
        #expect(!store2.observer.parentalGate.canRegenerate)

        // Solving clears the persisted lockout key completely.
        store2.send(.parentalGate(.submitAnswer(persistedChallenge?.expected ?? 0)))
        await store2.flush()
        #expect(!kv.contains(.parentalGateLockout))

        // Lazy rehydration when keychain starts unreadable must not clobber stored lockout.
        let lockableKV = LockableSecureKeyValueStore()
        let storedCooldown = fixedNow.addingTimeInterval(25)
        let storedChallenge = MathChallenge(left: 33, right: 7, op: .plus)
        lockableKV.setValue(
            ParentalGateLockout(
                ParentalGateState(
                    challenge: storedChallenge,
                    attempts: 2,
                    cooldownUntil: storedCooldown,
                    regenerations: 1
                )
            ),
            for: .parentalGateLockout
        )
        lockableKV.setLocked(true)

        let deferred = ParentalGateState.hydrated(from: lockableKV, now: fixedNow)
        #expect(deferred.needsHydrationRetry == true)

        let lazyPlugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let a) = $0 { a } else { nil } },
            challengeSource: rotatingSource,
            attemptLimit: 3,
            cooldown: .seconds(30),
            maxRegenerations: 1,
            now: { fixedNow },
            keyValueStore: lockableKV
        )
        var lazyState = GateHostState(parentalGate: deferred)
        _ = lazyPlugin.reduce(state: &lazyState, action: .parentalGate(.request(reason: "buy")))
        #expect(lazyState.parentalGate.needsHydrationRetry == true)

        // Unlock keychain: next dispatch lazily re-hydrates persisted attempts/cooldown/regenerations.
        lockableKV.setLocked(false)
        lazyState.parentalGate.challenge = nil
        lazyState.parentalGate.retainedChallenge = nil
        _ = lazyPlugin.reduce(state: &lazyState, action: .parentalGate(.request(reason: "buy")))
        #expect(lazyState.parentalGate.needsHydrationRetry == false)
        #expect(lazyState.parentalGate.attempts == 2)
        #expect(lazyState.parentalGate.cooldownUntil == storedCooldown)
        #expect(lazyState.parentalGate.regenerations == 1)
        #expect(lazyState.parentalGate.challenge == storedChallenge)
    }

    @Test("rejectionCount increments monotonically on wrong answer even when cooldown is zero")
    func rejectionCountIncrementsWithZeroCooldown() {
        let fixedChallenge = MathChallenge(left: 2, right: 3, op: .plus)
        let plugin = ParentalGatePlugin<GateHostState, GateHostAction>(
            state: \.parentalGate,
            action: GateHostAction.parentalGate,
            extractAction: { if case .parentalGate(let a) = $0 { a } else { nil } },
            challengeSource: .fixed(fixedChallenge),
            attemptLimit: 1,
            cooldown: .zero
        )
        var state = GateHostState()
        _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "buy")))
        #expect(state.parentalGate.rejectionCount == 0)

        _ = plugin.reduce(state: &state, action: .parentalGate(.submitAnswer(999)))
        #expect(state.parentalGate.attempts == 0)
        #expect(state.parentalGate.rejectionCount == 1)

        _ = plugin.reduce(state: &state, action: .parentalGate(.submitAnswer(999)))
        #expect(state.parentalGate.attempts == 0)
        #expect(state.parentalGate.rejectionCount == 2)
    }
}

private final class LockableSecureKeyValueStore: SecureKeyValueStore, Sendable {
    private let backing = InMemoryKeyValueStore()
    private let locked = Mutex(false)

    func setLocked(_ isLocked: Bool) {
        locked.withLock { $0 = isLocked }
    }

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> {
        locked.withLock { $0 } ? .unreadable : backing.lookup(key)
    }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        locked.withLock { $0 } ? false : backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool {
        locked.withLock { $0 } ? false : backing.removeValue(for: key)
    }

    func contains<Value>(_ key: KVKey<Value>) -> Bool {
        locked.withLock { $0 } ? false : backing.contains(key)
    }
}
