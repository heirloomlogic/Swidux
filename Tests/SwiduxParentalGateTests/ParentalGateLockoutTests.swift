//
//  ParentalGateLockoutTests.swift
//  SwiduxParentalGateTests
//
//  The attempt limit has to hold across the two things a child can reach
//  without solving anything: the app switcher and the device clock.
//

import Foundation
import Swidux
import Synchronization
import Testing

@testable import SwiduxParentalGate

/// A wall clock the test can move, the way Settings > Date & Time can.
private final class MovableClock: Sendable {
    private let date: Mutex<Date>

    init(_ start: Date) { date = Mutex(start) }

    var now: Date { date.withLock { $0 } }

    func move(by interval: TimeInterval) {
        date.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}

/// A key-value store whose armed write pauses deterministically on a semaphore
/// so concurrent lockout writes can be tested for strict serialization without
/// sleeping on Swift's cooperative pool.
private final class GatedFirstWriteStore: SecureKeyValueStore {
    private struct State: Sendable {
        var armed = false
        var landed = 0
        var log: [String] = []
        var waitResult: DispatchTimeoutResult?
    }

    private let backing = InMemoryKeyValueStore()
    private let state = Mutex(State())
    private let gatedWriteEntered = AsyncStream<Void>.makeStream()
    private let releaseGate = DispatchSemaphore(value: 0)

    var enteredGatedWrite: AsyncStream<Void> { gatedWriteEntered.stream }
    var completedWrites: Int { state.withLock { $0.landed } }
    var writeLog: [String] { state.withLock { $0.log } }
    var waitResult: DispatchTimeoutResult? { state.withLock { $0.waitResult } }

    func armGate() {
        state.withLock { $0.armed = true }
    }

    func release() {
        releaseGate.signal()
    }

    func waitForEnteredGatedWrite(timeout: Duration = .seconds(10)) async throws {
        let stream = enteredGatedWrite
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    throw GatedWriteTimeoutError()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw GatedWriteTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> { backing.lookup(key) }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        let label: String =
            if let lockout = value as? ParentalGateLockout {
                "\(lockout.attempts):\(lockout.cooldownUntil == nil ? "free" : "locked")"
            } else {
                "other"
            }
        let shouldGate = state.withLock { state -> Bool in
            state.log.append("start:\(label)")
            guard state.armed else { return false }
            state.armed = false
            return true
        }
        if shouldGate {
            gatedWriteEntered.continuation.yield()
            let result = releaseGate.wait(timeout: .now() + .seconds(30))
            state.withLock { $0.waitResult = result }
        }
        let ok = backing.setValue(value, for: key)
        state.withLock {
            $0.landed += 1
            $0.log.append("end:\(label)")
        }
        return ok
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool { backing.removeValue(for: key) }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}

private struct GatedWriteTimeoutError: Error {}

/// A store root for the one test that needs the real effect runner: `Store`
/// runs every effect in its own task, which is what lets writes race.
@Swidux
nonisolated struct LockoutStoreRoot: Equatable, Sendable {
    @Slice var parentalGate: ParentalGateState = .init()
}

enum LockoutStoreAction: Sendable {
    case gate(ParentalGateAction)
}

@Suite("ParentalGate lockout persistence under the store")
@MainActor
struct ParentalGateLockoutStoreTests {
    @Test("the persisted lockout ends up matching state, whatever order the writes run in")
    func persistedLockoutFollowsDispatchOrder() async throws {
        // 1. Concurrent lockout writes serialize behind the gated attempts=1 write.
        do {
            let kv = GatedFirstWriteStore()
            let plugin = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
                state: \.parentalGate,
                action: LockoutStoreAction.gate,
                extractAction: { if case .gate(let a) = $0 { a } else { nil } },
                challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
                attemptLimit: 2,
                cooldown: .seconds(3600),
                keyValueStore: kv
            )
            let store = Store(initialState: LockoutStoreRoot(), reducer: { _, _ in nil }, plugins: [plugin])
            defer {
                kv.release()
                store.cancelEffects()
            }

            store.send(.gate(.request(reason: "purchase")))
            #expect(try await store.waitForEffects(timeout: .seconds(10)))
            await store.flush()

            kv.armGate()
            store.send(.gate(.submitAnswer(99)))  // attempts 1, no cooldown — gated write
            try await kv.waitForEnteredGatedWrite()

            store.send(.gate(.submitAnswer(99)))  // the limit: attempts 0, cooldown
            let live = store.parentalGate.cooldownUntil
            #expect(live != nil)

            try await Task.sleep(for: .milliseconds(25))
            #expect(kv.writeLog == ["start:0:free", "end:0:free", "start:1:free"])

            kv.release()
            await store.flush()

            #expect(kv.waitResult == .success)
            #expect(
                kv.writeLog == [
                    "start:0:free", "end:0:free",
                    "start:1:free", "end:1:free",
                    "start:0:locked", "end:0:locked",
                ]
            )
            let relaunched = ParentalGateState.hydrated(from: kv)
            #expect(relaunched.cooldownUntil == live)
            #expect(relaunched.attempts == 0)
        }

        // 2. An in-flight flush drains newer staged cooldown even if the follow-up persist effect never runs.
        do {
            let kv = GatedFirstWriteStore()
            let plugin = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
                state: \.parentalGate,
                action: LockoutStoreAction.gate,
                extractAction: { if case .gate(let a) = $0 { a } else { nil } },
                challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
                attemptLimit: 2,
                cooldown: .seconds(3600),
                keyValueStore: kv
            )
            var state = LockoutStoreRoot()
            defer { kv.release() }

            let requestEffect = try #require(
                plugin.reduce(state: &state, action: .gate(.request(reason: "purchase")))
            )
            try await requestEffect { _ in }

            kv.armGate()
            let firstSubmitEffect = try #require(
                plugin.reduce(state: &state, action: .gate(.submitAnswer(99)))
            )
            let firstTask = Task { try await firstSubmitEffect { _ in } }
            defer { firstTask.cancel() }
            try await kv.waitForEnteredGatedWrite()

            _ = try #require(
                plugin.reduce(state: &state, action: .gate(.submitAnswer(99)))
            )
            let live = state.parentalGate.cooldownUntil
            #expect(live != nil)

            try await Task.sleep(for: .milliseconds(25))
            #expect(kv.writeLog == ["start:0:free", "end:0:free", "start:1:free"])

            kv.release()
            try await firstTask.value

            #expect(kv.waitResult == .success)
            #expect(
                kv.writeLog == [
                    "start:0:free", "end:0:free",
                    "start:1:free", "end:1:free",
                    "start:0:locked", "end:0:locked",
                ]
            )
            let relaunched = ParentalGateState.hydrated(from: kv)
            #expect(relaunched.cooldownUntil == live)
            #expect(relaunched.attempts == 0)
        }
    }

    @Test("store.flush() awaits pending lockout persistence before returning")
    func storeFlushAwaitsPendingLockoutPersistence() async throws {
        let kv = GatedFirstWriteStore()
        let plugin = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: { if case .gate(let a) = $0 { a } else { nil } },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .seconds(3600),
            keyValueStore: kv
        )
        let store = Store(initialState: LockoutStoreRoot(), reducer: { _, _ in nil }, plugins: [plugin])
        defer {
            kv.release()
            store.cancelEffects()
        }

        store.send(.gate(.request(reason: "purchase")))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        await store.flush()

        kv.armGate()
        store.send(.gate(.submitAnswer(99)))
        try await kv.waitForEnteredGatedWrite()

        let flushFinished = Mutex(false)
        let flushTask = Task {
            await store.flush()
            flushFinished.withLock { $0 = true }
        }
        defer { flushTask.cancel() }
        try await Task.sleep(for: .milliseconds(25))
        #expect(!flushFinished.withLock { $0 })
        #expect(kv.completedWrites == 1)

        kv.release()
        await flushTask.value

        #expect(flushFinished.withLock { $0 })
        #expect(kv.waitResult == .success)
        #expect(kv.completedWrites == 2)
        let relaunched = ParentalGateState.hydrated(from: kv)
        #expect(relaunched.cooldownUntil == store.parentalGate.cooldownUntil)
    }

    @Test("reboot-reanchored cooldown persists on gate request and resists same-boot clock jump")
    func rebootReanchoredCooldownPersistsOnRequestAndResistsClockJump() async throws {
        let kv = InMemoryKeyValueStore()
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        let plugin1 = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: { if case .gate(let a) = $0 { a } else { nil } },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .seconds(3600),
            now: { t0 },
            uptime: { 5_000 },
            keyValueStore: kv
        )
        let store1 = Store(
            initialState: LockoutStoreRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin1]
        )
        defer { store1.cancelEffects() }

        store1.send(.gate(.request(reason: "buy")))
        store1.send(.gate(.submitAnswer(999)))
        let deadline1 = ContinuousClock.now + .seconds(10)
        while kv.value(.parentalGateLockout)?.cooldownStartedAtUptime != 5_000,
            ContinuousClock.now < deadline1
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        store1.cancelEffects()
        await store1.flush()
        #expect(kv.value(.parentalGateLockout)?.cooldownStartedAtUptime == 5_000)

        // Reboot: uptime drops from 5_000 to 50 with 3_540s remaining.
        let t1 = t0.addingTimeInterval(60)
        let hydrated2 = ParentalGateState.hydrated(from: kv, now: t1, systemUptime: 50)
        #expect(hydrated2.cooldownStartedAtUptime == 50)
        #expect(hydrated2.cooldownDuration == 3540)
        #expect(hydrated2.needsLockoutSync == true)

        let plugin2 = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: { if case .gate(let a) = $0 { a } else { nil } },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .seconds(3600),
            now: { t1 },
            uptime: { 50 },
            keyValueStore: kv
        )
        let store2 = Store(
            initialState: LockoutStoreRoot(parentalGate: hydrated2),
            reducer: { _, _ in nil },
            plugins: [plugin2]
        )
        defer { store2.cancelEffects() }

        store2.send(.gate(.request(reason: "buy")))
        let deadline2 = ContinuousClock.now + .seconds(10)
        while kv.value(.parentalGateLockout)?.cooldownStartedAtUptime != 50,
            ContinuousClock.now < deadline2
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(kv.value(.parentalGateLockout)?.cooldownStartedAtUptime == 50)
        #expect(kv.value(.parentalGateLockout)?.cooldownDuration == 3540)
        #expect(store2.parentalGate.needsLockoutSync == false)
        store2.cancelEffects()

        // Same-boot relaunch after jumping the wall clock +2h must still enforce 3_520s remaining.
        let jumped = ParentalGateState.hydrated(
            from: kv,
            now: t0.addingTimeInterval(7260),
            systemUptime: 70
        )
        #expect(jumped.cooldownUntil == t0.addingTimeInterval(7260 + 3520))
    }

    @Test("reboot-reanchored cooldown persists on store.flush() even without a gate action")
    func rebootReanchoredCooldownPersistsOnStoreFlushWithoutGateAction() async throws {
        let kv = InMemoryKeyValueStore()
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        let plugin1 = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: { if case .gate(let a) = $0 { a } else { nil } },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .seconds(3600),
            now: { t0 },
            uptime: { 5_000 },
            keyValueStore: kv
        )
        let store1 = Store(
            initialState: LockoutStoreRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin1]
        )
        defer { store1.cancelEffects() }

        store1.send(.gate(.request(reason: "buy")))
        store1.send(.gate(.submitAnswer(999)))
        let lockoutDeadline = ContinuousClock.now + .seconds(10)
        while kv.value(.parentalGateLockout)?.cooldownStartedAtUptime != 5_000,
            ContinuousClock.now < lockoutDeadline
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        store1.cancelEffects()
        await store1.flush()
        #expect(kv.value(.parentalGateLockout)?.cooldownStartedAtUptime == 5_000)

        let t1 = t0.addingTimeInterval(60)
        let hydrated2 = ParentalGateState.hydrated(from: kv, now: t1, systemUptime: 50)
        let plugin2 = ParentalGatePlugin<LockoutStoreRoot, LockoutStoreAction>(
            state: \.parentalGate,
            action: LockoutStoreAction.gate,
            extractAction: { if case .gate(let a) = $0 { a } else { nil } },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus)),
            attemptLimit: 1,
            cooldown: .seconds(3600),
            now: { t1 },
            uptime: { 50 },
            keyValueStore: kv
        )
        let store2 = Store(
            initialState: LockoutStoreRoot(parentalGate: hydrated2),
            reducer: { _, _ in nil },
            plugins: [plugin2]
        )
        defer { store2.cancelEffects() }

        await store2.flush()
        #expect(kv.value(.parentalGateLockout)?.cooldownStartedAtUptime == 50)
        #expect(kv.value(.parentalGateLockout)?.cooldownDuration == 3540)

        let jumped = ParentalGateState.hydrated(
            from: kv,
            now: t0.addingTimeInterval(7260),
            systemUptime: 70
        )
        #expect(jumped.cooldownUntil == t0.addingTimeInterval(7260 + 3520))
    }
}

extension ParentalGatePluginTests {
    // MARK: - Relaunch

    @Test("attempts and the cooldown survive a relaunch when a store is supplied")
    func lockoutSurvivesRelaunch() async throws {
        let kv = InMemoryKeyValueStore()
        let fixedNow = Date(timeIntervalSince1970: 1_000_000)
        let fixedUptime: TimeInterval = 1_000
        let plugin = makePlugin(
            attemptLimit: 2,
            now: { fixedNow },
            uptime: { fixedUptime },
            keyValueStore: kv
        )
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "purchase")))

        let wrong = try #require(plugin.reduce(state: &state, action: .parental(.submitAnswer(99))))
        try await wrong { _ in }
        #expect(ParentalGateState.hydrated(from: kv, now: fixedNow, systemUptime: fixedUptime).attempts == 1)

        // The limit's effect sleeps out the cooldown; the write comes first.
        let limit = try #require(plugin.reduce(state: &state, action: .parental(.submitAnswer(99))))
        let running = Task { try await limit { _ in } }
        defer { running.cancel() }
        let cooldownDeadline = ContinuousClock.now + .seconds(10)
        while ParentalGateState.hydrated(from: kv, now: fixedNow, systemUptime: fixedUptime).cooldownUntil == nil,
            ContinuousClock.now < cooldownDeadline
        {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ParentalGateState.hydrated(from: kv, now: fixedNow, systemUptime: fixedUptime).cooldownUntil != nil)
        running.cancel()
        _ = await running.result

        // Swiping the app away used to hand back a fresh set of guesses.
        var relaunched = TestState(
            parental: .hydrated(from: kv, now: fixedNow, systemUptime: fixedUptime)
        )
        #expect(relaunched.parental.cooldownUntil == fixedNow.addingTimeInterval(30))
        let fresh = makePlugin(
            attemptLimit: 2,
            passPolicy: .perSession,
            now: { fixedNow },
            uptime: { fixedUptime },
            keyValueStore: kv
        )
        _ = fresh.reduce(state: &relaunched, action: .parental(.request(reason: "purchase")))
        let submitEffect = fresh.reduce(state: &relaunched, action: .parental(.submitAnswer(5)))
        #expect(submitEffect == nil)
        #expect(relaunched.parental.pendingReason == "purchase")
        #expect(relaunched.parental.cooldownUntil == fixedNow.addingTimeInterval(30))
        #expect(relaunched.parental.passedReasons.isEmpty)
    }

    @Test("without a store the limit is per process: nothing is written")
    func noStoreMeansPerProcessLimit() {
        let plugin = makePlugin(attemptLimit: 1)
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "purchase")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(99)))

        #expect(state.parental.cooldownUntil != nil)
        #expect(ParentalGateState.hydrated(from: InMemoryKeyValueStore()) == ParentalGateState())
    }

    @Test("a hydrated cooldown is held to one cooldown and re-armed when the gate is next requested")
    func hydratedCooldownIsRearmed() async throws {
        let plugin = makePlugin(cooldown: .milliseconds(50))
        // A deadline from a previous process, set far ahead — by a clock that
        // has since moved back, or by an edited store. Nothing in this process
        // armed its expiry, and a host that disables Submit during a cooldown
        // would wait on it forever.
        var state = TestState(parental: ParentalGateState(cooldownUntil: Date(timeIntervalSinceNow: 86_400)))

        let rearm = try #require(plugin.reduce(state: &state, action: .parental(.request(reason: "purchase"))))
        #expect(try #require(state.parental.cooldownUntil) <= Date(timeIntervalSinceNow: 1))

        var expired = false
        try await rearm { action in
            if case .parental(.cooldownExpired) = action { expired = true }
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(expired)
        #expect(state.parental.cooldownUntil == nil)
    }

    // MARK: - Wall clock

    @Test("moving the clock forward does not skip the cooldown")
    func clockForwardDoesNotSkipCooldown() {
        let clock = MovableClock(Date(timeIntervalSince1970: 1_000_000))
        let plugin = makePlugin(attemptLimit: 1, passPolicy: .perSession, now: { clock.now })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "purchase")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(99)))

        clock.move(by: 3_600)
        let submitEffect = plugin.reduce(state: &state, action: .parental(.submitAnswer(5)))

        #expect(submitEffect == nil)
        #expect(state.parental.pendingReason == "purchase")
        #expect(state.parental.passedReasons.isEmpty)
        #expect(state.parental.cooldownUntil != nil)
    }

    @Test("moving the clock back does not leave the gate locked past the cooldown")
    func clockBackDoesNotExtendCooldown() async throws {
        let clock = MovableClock(Date(timeIntervalSince1970: 1_000_000))
        let plugin = makePlugin(attemptLimit: 1, cooldown: .milliseconds(50), now: { clock.now })
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "purchase")))
        let limit = try #require(plugin.reduce(state: &state, action: .parental(.submitAnswer(99))))

        // An NTP correction lands mid-cooldown. The expiry still fires on
        // time; it must not be refused because the wall clock now reads an
        // hour before the deadline, with nothing left to send it again.
        clock.move(by: -3_600)
        try await limit { action in _ = plugin.reduce(state: &state, action: action) }

        #expect(state.parental.cooldownUntil == nil)
    }

    @Test("expired persisted cooldown clears synchronously on request without swapping the challenge")
    func expiredPersistedCooldownClearsSynchronouslyOnRequest() async throws {
        let kv = InMemoryKeyValueStore()
        let fixedNow = Date(timeIntervalSince1970: 1_000_000)
        kv.setValue(
            ParentalGateLockout(ParentalGateState(cooldownUntil: fixedNow.addingTimeInterval(-60))),
            for: .parentalGateLockout
        )

        // Without store: request clears cooldownUntil synchronously and emits no effect.
        let baseUptime: TimeInterval = 1_000
        let memoryPlugin = makePlugin(passPolicy: .perSession, now: { fixedNow }, uptime: { baseUptime + 120 })
        var memoryState = TestState(
            parental: .hydrated(
                from: kv,
                now: fixedNow.addingTimeInterval(-120),
                systemUptime: baseUptime
            )
        )
        let memoryEffect = memoryPlugin.reduce(state: &memoryState, action: .parental(.request(reason: "purchase")))
        #expect(memoryEffect == nil)
        #expect(memoryState.parental.cooldownUntil == nil)
        #expect(memoryState.parental.challenge == fixedChallenge)

        // With store: request clears cooldownUntil synchronously, persists nil, and dispatches no cooldownExpired.
        let persistedPlugin = makePlugin(
            passPolicy: .perSession,
            now: { fixedNow },
            uptime: { baseUptime + 120 },
            keyValueStore: kv
        )
        var persistedState = TestState(
            parental: .hydrated(
                from: kv,
                now: fixedNow.addingTimeInterval(-120),
                systemUptime: baseUptime
            )
        )
        let persistedEffect = persistedPlugin.reduce(
            state: &persistedState,
            action: .parental(.request(reason: "purchase"))
        )
        #expect(persistedState.parental.cooldownUntil == nil)
        var dispatched: [TestAction] = []
        try await persistedEffect? { dispatched.append($0) }
        #expect(dispatched.isEmpty)
        #expect(
            ParentalGateState.hydrated(from: kv, now: fixedNow, systemUptime: baseUptime + 120).cooldownUntil == nil
        )

        // Correct answer succeeds right away without waiting for any expiry task.
        let acceptedEffect = persistedPlugin.reduce(state: &persistedState, action: .parental(.submitAnswer(5)))
        #expect(acceptedEffect != nil)
        #expect(persistedState.parental.passedReasons.contains("purchase"))
    }

    @Test("extreme cooldown Duration values do not trap when clamping remaining time")
    func extremeCooldownDurationDoesNotTrap() {
        let extremeCooldown = Duration(secondsComponent: Int64.max, attosecondsComponent: 0)
        let fixedNow = Date(timeIntervalSince1970: 1_000_000)
        let plugin = makePlugin(attemptLimit: 1, cooldown: extremeCooldown, now: { fixedNow })

        var hydratedState = TestState(parental: ParentalGateState(cooldownUntil: .distantFuture))
        let requestEffect = plugin.reduce(state: &hydratedState, action: .parental(.request(reason: "purchase")))
        #expect(requestEffect != nil)
        #expect(hydratedState.parental.cooldownUntil != nil)

        var freshState = TestState()
        _ = plugin.reduce(state: &freshState, action: .parental(.request(reason: "purchase")))
        let limitEffect = plugin.reduce(state: &freshState, action: .parental(.submitAnswer(999)))
        #expect(limitEffect != nil)
        #expect(freshState.parental.cooldownUntil != nil)
    }

    @Test(
        "monotonic uptime across relaunch resists forward and backward wall-clock jumps and undecodable lockouts purge cleanly"
    )
    func monotonicUptimeAndUndecodableAndPersisterHardening() async throws {
        let kv = InMemoryKeyValueStore([
            KVKey<ParentalGateLockout>.parentalGateLockout.name: Data("corrupt-lockout".utf8)
        ])
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        // Corrupt entry is purged on hydration instead of lingering.
        #expect(ParentalGateState.hydrated(from: kv, now: t0, systemUptime: 100) == ParentalGateState())
        #expect(!kv.contains(.parentalGateLockout))

        // Unreadable entry is NOT deleted on hydration.
        kv.setValue(ParentalGateLockout(ParentalGateState(attempts: 2)), for: .parentalGateLockout)
        kv.setUnreadable(true, for: .parentalGateLockout)
        #expect(ParentalGateState.hydrated(from: kv, now: t0, systemUptime: 100) == ParentalGateState())
        kv.setUnreadable(false, for: .parentalGateLockout)
        #expect(ParentalGateState.hydrated(from: kv, now: t0, systemUptime: 100).attempts == 2)

        // Start a 30s cooldown at monotonic uptime = 500s.
        let kv2 = InMemoryKeyValueStore()
        let clockBox = MovableClock(t0)
        let uptimeBox = Mutex(500.0)
        let plugin = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            maxRegenerations: 2,
            now: { clockBox.now },
            uptime: { uptimeBox.withLock { $0 } },
            keyValueStore: kv2
        )
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        await plugin.flush()

        // Even if the user jumps wall clock +1 hour forward after only 10s of uptime,
        // 20s remain monotonically and cooldown is rebased rather than skipped.
        let jumpedForward = ParentalGateState.hydrated(
            from: kv2,
            now: t0.addingTimeInterval(3_600),
            systemUptime: 510.0
        )
        #expect(jumpedForward.cooldownUntil == t0.addingTimeInterval(3_620))

        // Conversely, if the wall clock moves back 1 hour but 35s of monotonic uptime elapsed,
        // the cooldown has expired.
        let jumpedBackwardExpired = ParentalGateState.hydrated(
            from: kv2,
            now: t0.addingTimeInterval(-3_600),
            systemUptime: 535.0
        )
        #expect(jumpedBackwardExpired.cooldownUntil == nil)

        // When cooldown clears and attempts == 0, persistence removes the lockout item cleanly.
        let cleanupPlugin = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            maxRegenerations: 2,
            now: { t0.addingTimeInterval(35) },
            uptime: { 535.0 },
            keyValueStore: kv2
        )
        var expiredState = TestState(
            parental: ParentalGateState(attempts: 0, cooldownUntil: t0.addingTimeInterval(30))
        )
        _ = cleanupPlugin.reduce(state: &expiredState, action: .parental(.cooldownExpired))
        #expect(expiredState.parental.cooldownUntil == nil)
        await cleanupPlugin.flush()
        #expect(!kv2.contains(.parentalGateLockout))
    }

    @Test("LockoutPersister re-stages failed writes so a subsequent flush persists them")
    func persisterRestagesFailedWrites() async throws {
        let kv = FailableSecureKeyValueStore()
        let plugin = makePlugin(attemptLimit: 2, keyValueStore: kv)
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        let persist = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        try await persist?({ _ in })
        #expect(!kv.contains(.parentalGateLockout))

        kv.setAllowWrites(true)
        await plugin.flush()
        #expect(kv.value(.parentalGateLockout)?.attempts == 1)
    }

    @Test("monotonic cooldown metadata survives relaunch hydration and subsequent saves against wall-clock jumps")
    func monotonicMetadataSurvivesRelaunchRequestAndClockJump() async {
        let kv = InMemoryKeyValueStore()
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // Launch 1: hit attemptLimit at u0 = 5000, dismiss sheet, flush lockout.
        let plugin1 = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { t0 },
            uptime: { 5_000 },
            keyValueStore: kv
        )
        var state1 = TestState()
        _ = plugin1.reduce(state: &state1, action: .parental(.request(reason: "buy")))
        _ = plugin1.reduce(state: &state1, action: .parental(.submitAnswer(999)))
        _ = plugin1.reduce(state: &state1, action: .parental(.dismiss))
        await plugin1.flush()

        // Launch 2: hydrate at t = t0 + 5, u = 5005, then tap .request (writes activeChallenge to Keychain).
        let plugin2 = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { t0.addingTimeInterval(5) },
            uptime: { 5_005 },
            keyValueStore: kv
        )
        var state2 = TestState(
            parental: .hydrated(
                from: kv,
                now: t0.addingTimeInterval(5),
                systemUptime: 5_005
            )
        )
        _ = plugin2.reduce(state: &state2, action: .parental(.request(reason: "buy")))
        await plugin2.flush()

        // Launch 3: wall clock jumped +1h, same boot uptime only +6s (24s remaining monotonically).
        let state3 = ParentalGateState.hydrated(
            from: kv,
            now: t0.addingTimeInterval(3_606),
            systemUptime: 5_006
        )
        #expect(state3.cooldownUntil == t0.addingTimeInterval(3_630))
    }

    @Test(
        "lazy .unreadable re-hydration during open sheet actions arms cooldown expiry timer"
    )
    func lazyRehydrationDuringSubmitOrRegenerateArmsExpiryTimer() async throws {
        let backing = FailableSecureKeyValueStore()
        backing.setAllowWrites(true)
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // Trigger lazy re-hydration across open-sheet actions (including already-passed .perSession .request).
        let triggerActions: [ParentalGateAction] = [
            .submitAnswer(5),
            .regenerateChallenge,
            .answerRejected,
            .request(reason: "settings"),
        ]
        for action in triggerActions {
            backing.setAllowWrites(true)
            backing.setAllowReads(true)
            _ = backing.setValue(
                ParentalGateLockout(
                    ParentalGateState(cooldownUntil: t0.addingTimeInterval(0.03)),
                    cooldownStartedAtUptime: 500,
                    cooldownDuration: 0.03
                ),
                for: .parentalGateLockout
            )
            backing.setAllowReads(false)
            let plugin = makePlugin(
                attemptLimit: 2,
                cooldown: .milliseconds(30),
                passPolicy: .perSession,
                now: { t0 },
                uptime: { 500 },
                keyValueStore: backing
            )
            var state = TestState(
                parental: .hydrated(from: backing, now: t0, systemUptime: 500)
            )
            #expect(state.parental.needsHydrationRetry == true)
            _ = plugin.reduce(state: &state, action: .parental(.request(reason: "settings")))
            _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(5)))
            _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))

            backing.setAllowReads(true)
            let effect = try #require(plugin.reduce(state: &state, action: .parental(action)))
            #expect(state.parental.cooldownUntil == t0.addingTimeInterval(0.03))

            var emitted: [TestAction] = []
            try await effect { emitted.append($0) }
            #expect(emitted.contains(.parental(.cooldownExpired)))
        }
    }

    @Test("cooldownDeadline enforces monotonic uptime across forward and backward wall-clock jumps before first pin")
    func cooldownDeadlineHonorsMonotonicMetadataBeforeFirstPin() async {
        let kv = InMemoryKeyValueStore()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let clock = Mutex(t0)
        let currentUptime = Mutex<TimeInterval>(5_000)

        // Launch 1 starts 30s cooldown at u0 = 5000.
        let plugin1 = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { clock.withLock { $0 } },
            uptime: { currentUptime.withLock { $0 } },
            keyValueStore: kv
        )
        var s1 = TestState()
        _ = plugin1.reduce(state: &s1, action: .parental(.request(reason: "buy")))
        _ = plugin1.reduce(state: &s1, action: .parental(.submitAnswer(999)))
        _ = plugin1.reduce(state: &s1, action: .parental(.dismiss))
        await plugin1.flush()

        // Relaunch at T0 + 5, u = 5005, then jump wall clock +1h BEFORE .request (only 10s elapsed monotonically).
        clock.withLock { $0 = t0.addingTimeInterval(3_610) }
        currentUptime.withLock { $0 = 5_010 }
        let plugin2 = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { clock.withLock { $0 } },
            uptime: { currentUptime.withLock { $0 } },
            keyValueStore: kv
        )
        var s2 = TestState(
            parental: .hydrated(from: kv, now: t0.addingTimeInterval(5), systemUptime: 5_005)
        )
        let effect = plugin2.reduce(state: &s2, action: .parental(.request(reason: "buy")))
        #expect(effect != nil)
        #expect(s2.parental.cooldownUntil == t0.addingTimeInterval(3_630))
        await plugin2.flush()
        #expect(kv.value(.parentalGateLockout)?.cooldownUntil == t0.addingTimeInterval(3_630))

        // Relaunch with wall clock rewound -1h AFTER monotonic cooldown elapsed (u = 5045 -> 45s > 30s).
        clock.withLock { $0 = t0.addingTimeInterval(-3_555) }
        currentUptime.withLock { $0 = 5_045 }
        let plugin3 = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { clock.withLock { $0 } },
            uptime: { currentUptime.withLock { $0 } },
            keyValueStore: kv
        )
        var s3 = TestState(
            parental: .hydrated(from: kv, now: t0.addingTimeInterval(5), systemUptime: 5_005)
        )
        let clearedEffect = plugin3.reduce(state: &s3, action: .parental(.request(reason: "buy")))
        #expect(s3.parental.cooldownUntil == nil)
        await plugin3.flush()
        _ = clearedEffect
        #expect(kv.value(.parentalGateLockout)?.cooldownUntil == nil)
    }

    @Test(
        "lazy .unreadable re-hydration persists live lockout on no-op actions and cooldownDeadline clears regenerations"
    )
    func lazyRehydrationAndExpiredDeadlinePersistence() async throws {
        let store = FailableSecureKeyValueStore()
        store.setAllowWrites(true)
        store.setAllowReads(false)
        let nowLock = Mutex(Date(timeIntervalSince1970: 1_000_000))
        let plugin = makePlugin(
            attemptLimit: 3,
            cooldown: .seconds(30),
            maxRegenerations: 2,
            now: { nowLock.withLock { $0 } },
            uptime: { 500 },
            keyValueStore: store
        )

        var state = TestState(
            parental: .hydrated(
                from: store,
                now: nowLock.withLock { $0 },
                systemUptime: 500
            )
        )
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        #expect(state.parental.attempts == 1)
        #expect(!store.contains(.parentalGateLockout))

        // Keychain becomes readable (.missing), and next action is .dismiss (after == before).
        store.setAllowReads(true)
        _ = plugin.reduce(state: &state, action: .parental(.dismiss))
        await plugin.flush()
        #expect(store.value(.parentalGateLockout)?.attempts == 1)

        // Clearing an expired cooldown via cooldownDeadline resets regenerations to 0.
        var cooldownState = TestState(
            parental: ParentalGateState(
                pendingReason: "buy",
                challenge: fixedChallenge,
                cooldownUntil: nowLock.withLock { $0 }.addingTimeInterval(10),
                regenerations: 2
            )
        )
        nowLock.withLock { $0 = $0.addingTimeInterval(20) }
        _ = plugin.reduce(state: &cooldownState, action: .parental(.regenerateChallenge))
        #expect(cooldownState.parental.cooldownUntil == nil)
        #expect(cooldownState.parental.regenerations == 1)
    }

    @Test("LockoutPersister failed writes retry on subsequent gate actions with identical lockout")
    func persisterRetriesOnSubsequentNoOpGateAction() async throws {
        let kv = FailableSecureKeyValueStore()
        let plugin = makePlugin(attemptLimit: 2, keyValueStore: kv)
        var state = TestState()
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        let persist = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        try await persist?({ _ in })
        #expect(!kv.contains(.parentalGateLockout))

        // Re-allow writes and dispatch .dismiss (which keeps activeChallenge via retainedChallenge).
        kv.setAllowWrites(true)
        let retryEffect = try #require(plugin.reduce(state: &state, action: .parental(.dismiss)))
        try await retryEffect { _ in }
        #expect(kv.value(.parentalGateLockout)?.attempts == 1)
    }

    @Test("zero or invalid uptime does not cause infinite lockout, bypass, or encode failure")
    func zeroAndInvalidUptimeSafeFallback() async throws {
        let kv = InMemoryKeyValueStore()
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // 1. uptime() == 0 omits monotonic anchor and expires normally across relaunches.
        let pluginZero = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { t0 },
            uptime: { 0 },
            keyValueStore: kv
        )
        var sZero = TestState()
        _ = pluginZero.reduce(state: &sZero, action: .parental(.request(reason: "buy")))
        _ = pluginZero.reduce(state: &sZero, action: .parental(.submitAnswer(999)))
        await pluginZero.flush()
        #expect(kv.value(.parentalGateLockout)?.cooldownStartedAtUptime == nil)

        let relaunchedZero = ParentalGateState.hydrated(
            from: kv,
            now: t0.addingTimeInterval(120),
            systemUptime: 0
        )
        #expect(relaunchedZero.cooldownUntil == nil)

        // 2. Non-finite/negative systemUptime falls back cleanly without fabricating 0 or breaking active lockouts.
        let kvActive = InMemoryKeyValueStore()
        _ = kvActive.setValue(
            ParentalGateLockout(
                ParentalGateState(cooldownUntil: t0.addingTimeInterval(30)),
                cooldownDuration: 30
            ),
            for: .parentalGateLockout
        )
        let hydratedNeg = ParentalGateState.hydrated(from: kvActive, now: t0, systemUptime: -1)
        #expect(hydratedNeg.cooldownUntil == t0.addingTimeInterval(30))
        #expect(hydratedNeg.cooldownStartedAtUptime == nil)

        let pluginReal = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { t0 },
            uptime: { 5_000 },
            keyValueStore: kvActive
        )
        var stateAfterNeg = TestState(parental: hydratedNeg)
        _ = pluginReal.reduce(state: &stateAfterNeg, action: .parental(.request(reason: "buy")))
        #expect(stateAfterNeg.parental.cooldownUntil == t0.addingTimeInterval(30))

        // 3. NaN uptime() does not fail JSON encoding in LockoutPersister.
        let kvNaN = InMemoryKeyValueStore()
        let pluginNaN = makePlugin(
            attemptLimit: 1,
            cooldown: .seconds(30),
            now: { t0 },
            uptime: { .nan },
            keyValueStore: kvNaN
        )
        var sNaN = TestState()
        _ = pluginNaN.reduce(state: &sNaN, action: .parental(.request(reason: "buy")))
        _ = pluginNaN.reduce(state: &sNaN, action: .parental(.submitAnswer(999)))
        await pluginNaN.flush()
        #expect(kvNaN.value(.parentalGateLockout)?.cooldownUntil == t0.addingTimeInterval(30))
        #expect(kvNaN.value(.parentalGateLockout)?.cooldownStartedAtUptime == nil)
    }

    @Test("retryHydrationIfNeeded compares monotonic remaining across clock jumps and clamps stored duration")
    func retryHydrationClockJumpAndClamping() async throws {
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // +1h clock jump before Keychain unlocks must keep longer live cooldown intact (29s vs 24s).
        do {
            let store = FailableSecureKeyValueStore()
            store.setAllowWrites(true)
            store.setValue(
                ParentalGateLockout(
                    ParentalGateState(cooldownUntil: t0.addingTimeInterval(30)),
                    cooldownStartedAtUptime: 5_000,
                    cooldownDuration: 30
                ),
                for: .parentalGateLockout
            )
            store.setAllowReads(false)

            let nowBox = Mutex(t0.addingTimeInterval(5))
            let uptimeBox = Mutex<TimeInterval>(5_005)
            let plugin = makePlugin(
                attemptLimit: 1,
                cooldown: .seconds(30),
                now: { nowBox.withLock { $0 } },
                uptime: { uptimeBox.withLock { $0 } },
                keyValueStore: store
            )
            var state = TestState(
                parental: .hydrated(from: store, now: t0.addingTimeInterval(5), systemUptime: 5_005)
            )
            _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
            _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
            let liveUntil = state.parental.cooldownUntil

            uptimeBox.withLock { $0 = 5_006 }
            nowBox.withLock { $0 = t0.addingTimeInterval(3_606) }
            store.setAllowReads(true)
            _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
            #expect(state.parental.cooldownUntil == liveUntil)
        }

        // -1h clock jump before Keychain unlocks adopts longer persisted cooldown (28s vs 5s).
        do {
            let store = FailableSecureKeyValueStore()
            store.setAllowWrites(true)
            store.setValue(
                ParentalGateLockout(
                    ParentalGateState(cooldownUntil: t0.addingTimeInterval(53)),
                    cooldownStartedAtUptime: 5_023,
                    cooldownDuration: 30
                ),
                for: .parentalGateLockout
            )
            store.setAllowReads(false)

            let nowBox = Mutex(t0)
            let uptimeBox = Mutex<TimeInterval>(5_000)
            let plugin = makePlugin(
                attemptLimit: 1,
                cooldown: .seconds(30),
                now: { nowBox.withLock { $0 } },
                uptime: { uptimeBox.withLock { $0 } },
                keyValueStore: store
            )
            var state = TestState(
                parental: .hydrated(from: store, now: t0, systemUptime: 5_000)
            )
            _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
            _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))

            // Advance 25s monotonically (live has ~5s left, stored from u=5023 has 28s left), then rewind -1h.
            uptimeBox.withLock { $0 = 5_025 }
            nowBox.withLock { $0 = t0.addingTimeInterval(-3_575) }
            store.setAllowReads(true)
            let effect = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
            #expect(effect != nil)
            #expect(state.parental.cooldownUntil == nowBox.withLock { $0 }.addingTimeInterval(28))
        }

        // Stored 60s cooldown unlocked via .dismiss is clamped to plugin's 30s cooldown, and cooldown .zero ignores stored.
        do {
            let store = FailableSecureKeyValueStore()
            store.setAllowWrites(true)
            store.setValue(
                ParentalGateLockout(
                    ParentalGateState(cooldownUntil: t0.addingTimeInterval(60)),
                    cooldownStartedAtUptime: 5_000,
                    cooldownDuration: 60
                ),
                for: .parentalGateLockout
            )
            store.setAllowReads(false)

            let plugin = makePlugin(
                attemptLimit: 1,
                cooldown: .seconds(30),
                now: { t0.addingTimeInterval(1) },
                uptime: { 5_001 },
                keyValueStore: store
            )
            var state = TestState(
                parental: .hydrated(from: store, now: t0.addingTimeInterval(1), systemUptime: 5_001)
            )
            _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
            store.setAllowReads(true)
            _ = plugin.reduce(state: &state, action: .parental(.dismiss))
            #expect(state.parental.cooldownUntil == t0.addingTimeInterval(31))

            let storeZero = FailableSecureKeyValueStore()
            storeZero.setAllowWrites(true)
            storeZero.setValue(
                ParentalGateLockout(
                    ParentalGateState(cooldownUntil: t0.addingTimeInterval(60)),
                    cooldownStartedAtUptime: 5_000,
                    cooldownDuration: 60
                ),
                for: .parentalGateLockout
            )
            storeZero.setAllowReads(false)
            let zeroPlugin = makePlugin(
                attemptLimit: 1,
                cooldown: .zero,
                now: { t0.addingTimeInterval(1) },
                uptime: { 5_001 },
                keyValueStore: storeZero
            )
            var zeroState = TestState(
                parental: .hydrated(from: storeZero, now: t0.addingTimeInterval(1), systemUptime: 5_001)
            )
            storeZero.setAllowReads(true)
            _ = zeroPlugin.reduce(state: &zeroState, action: .parental(.dismiss))
            #expect(zeroState.parental.cooldownUntil == nil)
        }
    }

    @Test("retryHydrationIfNeeded does not resurrect stale pre-cooldown counts onto a surviving live cooldown")
    func retryHydrationDoesNotResurrectStalePreCooldownCounts() async throws {
        let kv = FailableSecureKeyValueStore()
        kv.setAllowWrites(true)
        let staleChallenge = MathChallenge(left: 11, right: 22, op: .plus)
        kv.setValue(
            ParentalGateLockout(
                ParentalGateState(
                    challenge: staleChallenge,
                    attempts: 2,
                    cooldownUntil: nil,
                    regenerations: 1
                )
            ),
            for: .parentalGateLockout
        )
        kv.setAllowReads(false)
        kv.setAllowWrites(false)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let plugin = makePlugin(
            attemptLimit: 3,
            cooldown: .seconds(3600),
            maxRegenerations: 1,
            now: { t0 },
            uptime: { 5_000 },
            keyValueStore: kv
        )
        var state = TestState(
            parental: .hydrated(from: kv, now: t0, systemUptime: 5_000)
        )
        #expect(state.parental.needsHydrationRetry == true)

        // While Keychain is still unreadable, hit attemptLimit in memory to start a fresh
        // cooldown and clear pre-cooldown counts/challenge, then dismiss before unlocking.
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        _ = plugin.reduce(state: &state, action: .parental(.dismiss))
        #expect(state.parental.attempts == 0)
        #expect(state.parental.regenerations == 0)
        #expect(state.parental.retainedChallenge == nil)
        let liveCooldown = try #require(state.parental.cooldownUntil)

        // Keychain unlocks with the older non-cooldown lockout; rehydration must preserve the
        // live cooldown's cleared counts and not resurrect stale attempts/regenerations/challenge.
        kv.setAllowReads(true)
        kv.setAllowWrites(true)
        _ = plugin.reduce(state: &state, action: .parental(.dismiss))
        #expect(state.parental.needsHydrationRetry == false)
        #expect(state.parental.cooldownUntil == liveCooldown)
        #expect(state.parental.attempts == 0)
        #expect(state.parental.regenerations == 0)
        #expect(state.parental.retainedChallenge == nil)

        await plugin.flush()
        let persisted = try #require(kv.value(.parentalGateLockout))
        #expect(persisted.attempts == 0)
        #expect(persisted.regenerations == nil)
        #expect(persisted.activeChallenge == nil)
        #expect(persisted.cooldownUntil == liveCooldown)

        // Re-requesting while in cooldown generates a fresh challenge, not the stale one.
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        #expect(state.parental.challenge == fixedChallenge)

        // Once the cooldown expires, a single wrong answer must record attempts == 1 rather than
        // immediately triggering a second full cooldown.
        let postExpiryNow = t0.addingTimeInterval(3601)
        let postExpiryUptime: TimeInterval = 5_000 + 3601
        let postPlugin = makePlugin(
            attemptLimit: 3,
            cooldown: .seconds(3600),
            maxRegenerations: 1,
            now: { postExpiryNow },
            uptime: { postExpiryUptime },
            keyValueStore: kv
        )
        var postState = TestState(
            parental: .hydrated(from: kv, now: postExpiryNow, systemUptime: postExpiryUptime)
        )
        #expect(postState.parental.cooldownUntil == nil)
        #expect(postState.parental.attempts == 0)
        _ = postPlugin.reduce(state: &postState, action: .parental(.request(reason: "buy")))
        _ = postPlugin.reduce(state: &postState, action: .parental(.submitAnswer(999)))
        #expect(postState.parental.attempts == 1)
        #expect(postState.parental.cooldownUntil == nil)
    }

    @Test("retryHydrationIfNeeded adopts stored cooldown without carrying pre-unlock counts")
    func retryHydrationDoesNotCarryPreUnlockCountsOntoStoredCooldown() async throws {
        let kv = FailableSecureKeyValueStore()
        kv.setAllowWrites(true)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let storedCooldownUntil = t0.addingTimeInterval(3600)
        kv.setValue(
            ParentalGateLockout(
                ParentalGateState(
                    attempts: 0,
                    cooldownUntil: storedCooldownUntil,
                    regenerations: 0
                ),
                cooldownStartedAtUptime: 5_000,
                cooldownDuration: 3600
            ),
            for: .parentalGateLockout
        )
        kv.setAllowReads(false)
        kv.setAllowWrites(false)

        let plugin = makePlugin(
            attemptLimit: 3,
            cooldown: .seconds(3600),
            maxRegenerations: 1,
            now: { t0.addingTimeInterval(10) },
            uptime: { 5_010 },
            keyValueStore: kv
        )
        var state = TestState(
            parental: .hydrated(from: kv, now: t0.addingTimeInterval(10), systemUptime: 5_010)
        )
        #expect(state.parental.needsHydrationRetry == true)

        // While Keychain is unreadable, regenerate once, make 2 wrong guesses, and dismiss.
        _ = plugin.reduce(state: &state, action: .parental(.request(reason: "buy")))
        _ = plugin.reduce(state: &state, action: .parental(.regenerateChallenge))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        _ = plugin.reduce(state: &state, action: .parental(.submitAnswer(999)))
        _ = plugin.reduce(state: &state, action: .parental(.dismiss))
        #expect(state.parental.attempts == 2)
        #expect(state.parental.regenerations == 1)

        // Unlock Keychain: adopting the stored cooldown must reset in-memory pre-unlock counts
        // and not retain the pre-unlock challenge.
        kv.setAllowReads(true)
        kv.setAllowWrites(true)
        _ = plugin.reduce(state: &state, action: .parental(.dismiss))
        #expect(state.parental.needsHydrationRetry == false)
        #expect(state.parental.cooldownUntil == storedCooldownUntil)
        #expect(state.parental.attempts == 0)
        #expect(state.parental.regenerations == 0)
        #expect(state.parental.retainedChallenge == nil)

        await plugin.flush()
        let persisted = try #require(kv.value(.parentalGateLockout))
        #expect(persisted.attempts == 0)
        #expect(persisted.regenerations == nil)
        #expect(persisted.activeChallenge == nil)
        #expect(persisted.cooldownUntil == storedCooldownUntil)

        // Post-expiry relaunch hydration: single wrong guess yields attempts == 1, no re-lock.
        let postExpiryNow = t0.addingTimeInterval(3601)
        let postExpiryUptime: TimeInterval = 5_000 + 3601
        let postPlugin = makePlugin(
            attemptLimit: 3,
            cooldown: .seconds(3600),
            maxRegenerations: 1,
            now: { postExpiryNow },
            uptime: { postExpiryUptime },
            keyValueStore: kv
        )
        var postState = TestState(
            parental: .hydrated(from: kv, now: postExpiryNow, systemUptime: postExpiryUptime)
        )
        #expect(postState.parental.cooldownUntil == nil)
        #expect(postState.parental.attempts == 0)
        _ = postPlugin.reduce(state: &postState, action: .parental(.request(reason: "buy")))
        _ = postPlugin.reduce(state: &postState, action: .parental(.submitAnswer(999)))
        #expect(postState.parental.attempts == 1)
        #expect(postState.parental.cooldownUntil == nil)

        // In-process .cooldownExpired path: clearing the adopted cooldown preserves attempts == 0,
        // so one wrong guess after expiry yields attempts == 1 without re-locking.
        let inProcessClock = Mutex(t0.addingTimeInterval(10))
        let inProcessUptime = Mutex<TimeInterval>(5_010)
        let inProcessPlugin = makePlugin(
            attemptLimit: 3,
            cooldown: .seconds(3600),
            maxRegenerations: 1,
            now: { inProcessClock.withLock { $0 } },
            uptime: { inProcessUptime.withLock { $0 } },
            keyValueStore: InMemoryKeyValueStore()
        )
        var inProcessState = state
        inProcessClock.withLock { $0 = postExpiryNow }
        inProcessUptime.withLock { $0 = postExpiryUptime }
        _ = inProcessPlugin.reduce(state: &inProcessState, action: .parental(.cooldownExpired))
        #expect(inProcessState.parental.cooldownUntil == nil)
        #expect(inProcessState.parental.attempts == 0)
        _ = inProcessPlugin.reduce(state: &inProcessState, action: .parental(.request(reason: "buy")))
        _ = inProcessPlugin.reduce(state: &inProcessState, action: .parental(.submitAnswer(999)))
        #expect(inProcessState.parental.attempts == 1)
        #expect(inProcessState.parental.cooldownUntil == nil)
    }
}

private final class FailableSecureKeyValueStore: SecureKeyValueStore {
    private let backing = InMemoryKeyValueStore()
    private let allowWrites = Mutex(false)
    private let allowReads = Mutex(true)

    func setAllowWrites(_ allowed: Bool) { allowWrites.withLock { $0 = allowed } }
    func setAllowReads(_ allowed: Bool) { allowReads.withLock { $0 = allowed } }

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> {
        guard allowReads.withLock({ $0 }) else { return .unreadable }
        return backing.lookup(key)
    }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        guard allowWrites.withLock({ $0 }) else { return false }
        return backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool {
        guard allowWrites.withLock({ $0 }) else { return false }
        return backing.removeValue(for: key)
    }

    func contains<Value>(_ key: KVKey<Value>) -> Bool { backing.contains(key) }
}
