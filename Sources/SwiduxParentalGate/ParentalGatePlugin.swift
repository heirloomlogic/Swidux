//
//  ParentalGatePlugin.swift
//  SwiduxParentalGate
//

import Dispatch
public import Foundation
public import Swidux
import Synchronization

/// Controls whether passing a parental-gate challenge satisfies only that request
/// or remembers the passed reason for the remainder of the app session.
public enum ParentalGatePassPolicy: Sendable, Equatable, Hashable {
    /// Requires a fresh challenge on every `.request(reason:)` (default;
    /// satisfies App Store Guideline 1.3 Kids Category requirements).
    case everyRequest
    /// Remembers passed reasons in ``ParentalGateState/passedReasons`` until
    /// cleared by ``ParentalGateAction/clearPassedReasons``.
    case perSession
}

/// A Swidux plugin that guards actions behind a math challenge.
///
/// Wrong answers are limited: after `attemptLimit` consecutive rejections the
/// gate enters a cooldown during which `.submitAnswer` is ignored — even with
/// the correct answer — and `.dismiss`/`.request` don't reset it. Host UIs
/// should disable the submit control and show a countdown while
/// ``ParentalGateState/cooldownUntil`` is non-`nil`; the plugin always
/// delivers `.cooldownExpired` to clear it, re-arming the timer on every
/// `.request` made during a cooldown.
///
/// The limit is per process unless you pass a `keyValueStore`: without one,
/// force-quitting the app starts the next launch with no attempts counted and
/// no cooldown. With one, hydrate the slice from the same store with
/// ``ParentalGateState/hydrated(from:now:systemUptime:)``.
@MainActor
public final class ParentalGatePlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    /// Root state type of the host app.
    public typealias State = RootState
    /// Root action type of the host app.
    public typealias Action = RootAction

    private let stateKeyPath: WritableKeyPath<RootState, ParentalGateState>
    private let toRootAction: @MainActor (ParentalGateAction) -> RootAction
    private let extractAction: @MainActor (RootAction) -> ParentalGateAction?
    private let challengeSource: ParentalChallengeSource
    private let attemptLimit: Int
    private let cooldown: Duration
    private let maxRegenerations: Int
    private let passPolicy: ParentalGatePassPolicy
    private let now: @MainActor () -> Date
    private let uptime: @MainActor () -> TimeInterval
    private let persister: LockoutPersister?
    private let onAccepted: (@MainActor (String) -> RootAction?)?
    private let cooldownClock = CooldownClock()
    private let expiryID = UUID()
    private var activeCooldownMeta: (until: Date, startedAtUptime: TimeInterval?, duration: TimeInterval)?

    private static var maxRemainingSeconds: TimeInterval { 31_536_000 }

    private func validUptime() -> TimeInterval? {
        let value = uptime()
        return (value.isFinite && value > 0) ? value : nil
    }

    /// Creates a parental-gate plugin wired into the host app.
    ///
    /// - Parameters:
    ///   - state: Key path to the ``ParentalGateState`` slice on the root state.
    ///   - toRootAction: Lifts a local gate action into the root action type.
    ///   - extractAction: Extracts a gate action from a root action, or `nil`.
    ///   - challengeSource: Source of math challenges; defaults to `.standard`.
    ///   - attemptLimit: Consecutive wrong answers before a cooldown starts.
    ///   - cooldown: How long answers are refused after the limit is reached.
    ///   - maxRegenerations: Maximum times a challenge may be cycled before
    ///     passing or waiting out a cooldown; defaults to `2`.
    ///   - passPolicy: Whether passed reasons are re-challenged per request
    ///     (`.everyRequest`, default) or remembered for the session (`.perSession`).
    ///   - now: Wall-clock read that stamps ``ParentalGateState/cooldownUntil``;
    ///     injectable for tests. Once this process has seen a deadline, its
    ///     expiry runs on the monotonic clock, so moving the device clock
    ///     neither skips nor extends it.
    ///   - uptime: Monotonic clock reader stored alongside persisted
    ///     cooldowns so wall-clock jumps across relaunches cannot bypass or
    ///     extend a cooldown. Defaults to `CLOCK_MONOTONIC_RAW` seconds.
    ///   - keyValueStore: Secure store where the attempt count and cooldown are
    ///     persisted so they survive a relaunch, or `nil` to keep them in memory only.
    ///   - onAccepted: Optional mapping from a newly validated `reason` to a
    ///     follow-up root action dispatched right after `.answerAccepted`.
    public init(
        state: WritableKeyPath<RootState, ParentalGateState>,
        action toRootAction: @escaping @MainActor (ParentalGateAction) -> RootAction,
        extractAction: @escaping @MainActor (RootAction) -> ParentalGateAction?,
        challengeSource: ParentalChallengeSource = .standard,
        attemptLimit: Int = 3,
        cooldown: Duration = .seconds(30),
        maxRegenerations: Int = 2,
        passPolicy: ParentalGatePassPolicy = .everyRequest,
        now: @escaping @MainActor () -> Date = { Date() },
        uptime: @escaping @MainActor () -> TimeInterval = { parentalGateMonotonicSeconds() },
        keyValueStore: (any SecureKeyValueStore)? = nil,
        onAccepted: (@MainActor (String) -> RootAction?)? = nil
    ) {
        self.stateKeyPath = state
        self.toRootAction = toRootAction
        self.extractAction = extractAction
        self.challengeSource = challengeSource
        self.attemptLimit = max(1, attemptLimit)
        self.cooldown = min(max(.zero, cooldown), .seconds(31_536_000))
        self.maxRegenerations = max(0, maxRegenerations)
        self.passPolicy = passPolicy
        self.now = now
        self.uptime = uptime
        self.persister = keyValueStore.map(LockoutPersister.init)
        self.onAccepted = onAccepted
    }

    /// Seeds initial ``ParentalGateState/canRegenerate`` configuration into the slice.
    public func prepare(state: inout RootState) {
        syncConfiguration(into: &state)
        let slice = state[keyPath: stateKeyPath]
        if let persister, !slice.needsHydrationRetry, slice.needsLockoutSync {
            persister.stage(makeLockout(for: slice))
        }
    }

    /// Routes parental-gate actions and returns effects for async work.
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        syncConfiguration(into: &state)
        guard let local = extractAction(action) else { return nil }
        var slice = state[keyPath: stateKeyPath]
        let rehydration = retryHydrationIfNeeded(state: &slice)
        let hadPendingLockoutSync = slice.needsLockoutSync
        let before = makeLockout(for: slice)
        var armedExpiry = false
        var lifted = reduceLocal(state: &slice, action: local, armedExpiry: &armedExpiry)
        if case .found(_, mergedNewCooldown: true) = rehydration,
            !armedExpiry,
            slice.pendingReason != nil,
            let deadline = cooldownDeadline(&slice)
        {
            lifted = .merge(lifted, expiry(at: deadline).map(toRootAction))
        }
        let after = makeLockout(for: slice)
        let shouldPersist =
            switch rehydration {
            case .stillUnreadable:
                false
            case .cleared:
                !after.isClean
            case .found(let stored, _):
                after != stored
            case .none:
                after != before || hadPendingLockoutSync
            }
        if persister != nil, !slice.needsHydrationRetry, shouldPersist {
            slice.needsLockoutSync = false
        }
        state[keyPath: stateKeyPath] = slice
        guard let persister, !slice.needsHydrationRetry else { return lifted }
        guard shouldPersist || persister.needsRetry else { return lifted }
        if shouldPersist {
            persister.stage(after)
        }
        let persist = Effect<RootAction> { _ in
            await persister.flush()
        }
        return .merge(persist, lifted)
    }

    private enum RehydrationOutcome {
        case none
        case stillUnreadable
        case cleared
        case found(ParentalGateLockout, mergedNewCooldown: Bool)
    }

    private func retryHydrationIfNeeded(state: inout ParentalGateState) -> RehydrationOutcome {
        guard state.needsHydrationRetry, let persister else { return .none }
        switch persister.lookupLockout() {
        case .missing:
            state.needsHydrationRetry = false
            return .cleared
        case .unreadable:
            return .stillUnreadable
        case .undecodable:
            persister.removeCorruptLockout()
            state.needsHydrationRetry = false
            return .cleared
        case .found(let lockout):
            let nowDate = now()
            let currentUptime = validUptime()
            let maxAllowed = min(cooldown.timeInterval, Self.maxRemainingSeconds)
            let rawHydrated: ParentalGateState.ReconciledCooldown? =
                if cooldown > .zero {
                    ParentalGateState.reconciledCooldownInfo(
                        for: lockout,
                        now: nowDate,
                        systemUptime: currentUptime ?? .nan
                    )
                } else {
                    nil
                }
            let clampedStored: (info: ParentalGateState.ReconciledCooldown, remaining: TimeInterval)? =
                rawHydrated.flatMap { info in
                    let rawRemaining: TimeInterval
                    if let storedStart = info.startedAtUptime,
                        storedStart.isFinite,
                        storedStart > 0,
                        let currentUptime,
                        currentUptime >= storedStart
                    {
                        rawRemaining = min(info.duration - (currentUptime - storedStart), info.duration)
                    } else {
                        rawRemaining = info.until.timeIntervalSince(nowDate)
                    }
                    guard rawRemaining.isFinite, rawRemaining > 0 else { return nil }
                    if rawRemaining > maxAllowed {
                        return (
                            ParentalGateState.ReconciledCooldown(
                                until: nowDate.addingTimeInterval(maxAllowed),
                                startedAtUptime: currentUptime,
                                duration: maxAllowed
                            ),
                            maxAllowed
                        )
                    }
                    return (info, rawRemaining)
                }
            let cooldownExpiredBetweenLaunches = lockout.cooldownUntil != nil && clampedStored == nil
            var mergedNewCooldown = false
            switch (state.cooldownUntil, clampedStored) {
            case (let current?, let (stored, storedRemaining)?):
                let pinnedRemaining = cooldownClock.deadline(for: current).map {
                    max(0, ContinuousClock.now.duration(to: $0).timeInterval)
                }
                let monotonicRemaining: TimeInterval? =
                    if let liveStart = state.cooldownStartedAtUptime,
                        let liveDuration = state.cooldownDuration,
                        liveStart.isFinite,
                        liveStart > 0,
                        liveDuration.isFinite,
                        liveDuration > 0,
                        let currentUptime,
                        currentUptime >= liveStart
                    {
                        max(0, min(liveDuration - (currentUptime - liveStart), liveDuration))
                    } else {
                        nil
                    }
                let currentRemaining: TimeInterval =
                    switch (pinnedRemaining, monotonicRemaining) {
                    case (let pinned?, let monotonic?):
                        min(pinned, monotonic)
                    case (let pinned?, nil):
                        pinned
                    case (nil, let monotonic?):
                        monotonic
                    case (nil, nil):
                        max(0, current.timeIntervalSince(nowDate))
                    }
                if storedRemaining > currentRemaining {
                    state.cooldownUntil = stored.until
                    state.cooldownStartedAtUptime = stored.startedAtUptime
                    state.cooldownDuration = stored.duration
                    activeCooldownMeta = (stored.until, stored.startedAtUptime, stored.duration)
                    cooldownClock.clear()
                    mergedNewCooldown = true
                }
            case (nil, let (stored, _)?):
                state.cooldownUntil = stored.until
                state.cooldownStartedAtUptime = stored.startedAtUptime
                state.cooldownDuration = stored.duration
                activeCooldownMeta = (stored.until, stored.startedAtUptime, stored.duration)
                cooldownClock.clear()
                mergedNewCooldown = true
            case (.some, nil), (nil, nil):
                break
            }
            if mergedNewCooldown {
                state.attempts = max(0, lockout.attempts)
                state.regenerations = max(0, lockout.regenerations ?? 0)
                state.retainedChallenge = lockout.activeChallenge
            } else if state.cooldownUntil == nil {
                state.attempts = max(state.attempts, max(0, lockout.attempts))
                if !cooldownExpiredBetweenLaunches {
                    state.regenerations = max(
                        state.regenerations,
                        max(0, lockout.regenerations ?? 0)
                    )
                    if state.challenge == nil && state.retainedChallenge == nil {
                        state.retainedChallenge = lockout.activeChallenge
                    }
                }
            }
            state.needsHydrationRetry = false
            return .found(lockout, mergedNewCooldown: mergedNewCooldown)
        }
    }

    private func clearCooldownState(_ state: inout ParentalGateState) {
        state.cooldownUntil = nil
        state.cooldownStartedAtUptime = nil
        state.cooldownDuration = nil
        state.regenerations = 0
        activeCooldownMeta = nil
        cooldownClock.clear()
    }

    /// Re-synchronizes plugin configuration after external state edits.
    public func afterReduce(state: inout RootState, action: RootAction) {
        syncConfiguration(into: &state)
    }

    private func syncConfiguration(into state: inout RootState) {
        if state[keyPath: stateKeyPath].maxRegenerations != maxRegenerations {
            state[keyPath: stateKeyPath].maxRegenerations = maxRegenerations
        }
    }

    private func makeLockout(for slice: ParentalGateState) -> ParentalGateLockout {
        if let meta = activeCooldownMeta, meta.until == slice.cooldownUntil {
            return ParentalGateLockout(
                slice,
                cooldownStartedAtUptime: meta.startedAtUptime,
                cooldownDuration: meta.duration
            )
        }
        return ParentalGateLockout(
            slice,
            cooldownStartedAtUptime: slice.cooldownStartedAtUptime,
            cooldownDuration: slice.cooldownDuration
        )
    }

    /// Flushes any pending lockout persistence to the configured key-value store.
    public func flush() async {
        await persister?.flush()
    }

    private func acceptedEffect(for reason: String) -> Effect<RootAction> {
        let lift = self.toRootAction
        let onAccepted = self.onAccepted
        return Effect { send in
            try Task.checkCancellation()
            await MainActor.run {
                guard !Task.isCancelled else { return }
                send(lift(.answerAccepted(reason: reason)))
                guard !Task.isCancelled else { return }
                if let followUp = onAccepted?(reason) {
                    send(followUp)
                }
            }
        }
    }

    private func reduceLocal(
        state: inout ParentalGateState,
        action: ParentalGateAction,
        armedExpiry: inout Bool
    ) -> Effect<RootAction>? {
        switch action {
        case .request(let reason):
            if passPolicy == .perSession, state.passedReasons.contains(reason) {
                return acceptedEffect(for: reason)
            }
            state.pendingReason = reason
            if state.challenge == nil {
                if let retained = state.retainedChallenge {
                    state.challenge = retained
                } else {
                    let fresh = challengeSource.generate()
                    state.retainedChallenge = fresh
                    state.challenge = fresh
                }
            } else {
                state.retainedChallenge = state.challenge
            }
            let wasPinned = state.cooldownUntil.flatMap({ cooldownClock.deadline(for: $0) }) != nil
            // A cooldown may have nothing counting it down: hydrated from a
            // previous launch, or its effect cancelled with the scene. Re-arm
            // it, so a host that disables Submit until `.cooldownExpired`
            // can't wait forever.
            guard let deadline = cooldownDeadline(&state) else {
                return wasPinned ? Effect.cancel(id: expiryID).map(toRootAction) : nil
            }
            armedExpiry = true
            return expiry(at: deadline).map(toRootAction)

        case .dismiss:
            state.pendingReason = nil
            state.challenge = nil

        case .regenerateChallenge:
            let hadCooldown = state.cooldownUntil != nil
            let activeDeadline = cooldownDeadline(&state)
            let cancelStaleExpiry: Effect<RootAction>? =
                (hadCooldown && activeDeadline == nil)
                ? Effect.cancel(id: expiryID).map(toRootAction)
                : nil
            guard state.pendingReason != nil, activeDeadline == nil, state.regenerations < maxRegenerations else {
                return cancelStaleExpiry
            }
            state.regenerations += 1
            let next = nextDistinctChallenge(from: state.challenge ?? state.retainedChallenge)
            state.challenge = next
            state.retainedChallenge = next
            return cancelStaleExpiry

        case .submitAnswer(let answer):
            let hadCooldown = state.cooldownUntil != nil
            if let deadline = cooldownDeadline(&state) {
                // Answers are refused during cooldown — even correct ones —
                // so the limit can't be raced. `.cooldownExpired` clears it.
                guard ContinuousClock.now >= deadline else { return nil }
                clearCooldownState(&state)
            }
            let expiredCooldown = hadCooldown && state.cooldownUntil == nil
            let cancelStaleExpiry: Effect<RootAction>? =
                expiredCooldown ? Effect.cancel(id: expiryID).map(toRootAction) : nil
            guard let challenge = state.challenge, let reason = state.pendingReason else {
                return cancelStaleExpiry
            }
            if answer == challenge.expected {
                if passPolicy == .perSession {
                    state.passedReasons.insert(reason)
                }
                state.pendingReason = nil
                state.challenge = nil
                state.retainedChallenge = nil
                state.attempts = 0
                state.regenerations = 0
                return .merge(cancelStaleExpiry, acceptedEffect(for: reason))
            }

            // Commit the attempt synchronously. A delayed notification must
            // neither validate a different challenge nor bypass the limit.
            state.attempts = state.attempts == .max ? .max : state.attempts + 1
            state.rejectionCount &+= 1
            let next = nextDistinctChallenge(from: challenge)
            state.challenge = next
            state.retainedChallenge = next
            var deadline: ContinuousClock.Instant?
            if state.attempts >= attemptLimit {
                state.attempts = 0
                state.regenerations = 0
                if cooldown > .zero {
                    state.retainedChallenge = nil
                    let durationSeconds = cooldown.timeInterval
                    let startedAt = validUptime()
                    let until = now().addingTimeInterval(durationSeconds)
                    state.cooldownUntil = until
                    state.cooldownStartedAtUptime = startedAt
                    state.cooldownDuration = durationSeconds
                    activeCooldownMeta = (until, startedAt, durationSeconds)
                    deadline = cooldownClock.pin(until, remaining: cooldown)
                }
            }
            if deadline != nil {
                armedExpiry = true
            }
            return .merge(
                deadline == nil ? cancelStaleExpiry : nil,
                Effect.send(toRootAction(.answerRejected)),
                deadline.map { expiry(at: $0).map(toRootAction) }
            )

        case .answerAccepted, .answerRejected:
            // Notifications for the host, not commands that can mutate a newer
            // challenge or grant a reason that was never validated.
            break

        case .cooldownExpired:
            guard state.cooldownUntil != nil else { return nil }
            if let deadline = cooldownDeadline(&state), ContinuousClock.now < deadline {
                // Early — a stale expiry from an earlier cooldown, or a deadline
                // re-pinned since this timer was armed. Wait out the rest rather
                // than drop it: nothing else may be left to send it.
                armedExpiry = true
                return expiry(at: deadline).map(toRootAction)
            }
            clearCooldownState(&state)
            if state.pendingReason != nil {
                let next = nextDistinctChallenge(from: state.challenge ?? state.retainedChallenge)
                state.challenge = next
                state.retainedChallenge = next
            } else {
                state.retainedChallenge = nil
            }

        case .clearPassedReasons:
            state.passedReasons.removeAll()
        }
        return nil
    }

    private func nextDistinctChallenge(from previous: MathChallenge?) -> MathChallenge {
        var next = challengeSource.generate()
        guard let previous else { return next }
        for _ in 0..<8 {
            guard next == previous else { break }
            next = challengeSource.generate()
        }
        return next
    }

    /// The cooldown's deadline on the monotonic clock, or `nil` when there is
    /// no cooldown.
    ///
    /// A deadline this process set, or has already seen, keeps the instant it
    /// was pinned to, whatever the wall clock has done since. One seen for the
    /// first time — hydrated from a previous launch, or written by the host —
    /// is cleared immediately if already elapsed, or otherwise held to at most
    /// one cooldown from now, so a clock that has moved backward (or an edited
    /// store) can't lock the gate for longer.
    private func cooldownDeadline(_ state: inout ParentalGateState) -> ContinuousClock.Instant? {
        guard var until = state.cooldownUntil else { return nil }
        guard cooldown > .zero else {
            clearCooldownState(&state)
            return nil
        }
        if let pinned = cooldownClock.deadline(for: until) {
            if ContinuousClock.now >= pinned {
                clearCooldownState(&state)
                return nil
            }
            return pinned
        }
        let now = self.now()
        let maxAllowed = min(cooldown.timeInterval, Self.maxRemainingSeconds)
        if let storedStart = state.cooldownStartedAtUptime,
            let storedDuration = state.cooldownDuration,
            storedStart.isFinite,
            storedStart > 0,
            storedDuration.isFinite,
            storedDuration > 0
        {
            if let currentUptime = validUptime(), currentUptime >= storedStart {
                let monotonicRemaining = storedDuration - (currentUptime - storedStart)
                guard monotonicRemaining > 0 else {
                    clearCooldownState(&state)
                    return nil
                }
                let wallRemaining = until.timeIntervalSince(now)
                let startedAt: TimeInterval
                let duration: TimeInterval
                let remaining: TimeInterval
                if monotonicRemaining > maxAllowed {
                    remaining = maxAllowed
                    until = now.addingTimeInterval(maxAllowed)
                    state.cooldownUntil = until
                    startedAt = currentUptime
                    duration = maxAllowed
                } else {
                    remaining = min(monotonicRemaining, storedDuration)
                    if !(wallRemaining > 0 && abs(wallRemaining - remaining) <= 1.0) {
                        until = now.addingTimeInterval(remaining)
                        state.cooldownUntil = until
                    }
                    startedAt = storedStart
                    duration = storedDuration
                }
                state.cooldownStartedAtUptime = startedAt
                state.cooldownDuration = duration
                activeCooldownMeta = (until, startedAt, duration)
                return cooldownClock.pin(until, remaining: .seconds(remaining))
            }
        }
        guard until > now else {
            clearCooldownState(&state)
            return nil
        }
        let latest = now.addingTimeInterval(maxAllowed)
        if until > latest {
            until = latest
            state.cooldownUntil = latest
        }
        let rawRemaining = until.timeIntervalSince(now)
        let boundedRemaining =
            rawRemaining.isFinite
            ? min(max(0, rawRemaining), maxAllowed)
            : maxAllowed
        let startedAt = validUptime()
        state.cooldownStartedAtUptime = startedAt
        state.cooldownDuration = boundedRemaining
        activeCooldownMeta = (until, startedAt, boundedRemaining)
        return cooldownClock.pin(until, remaining: .seconds(boundedRemaining))
    }

    /// Sleeps until `deadline`, then reports the cooldown as expired.
    /// Keyed on `expiryID` with `cancelInFlight: true` so repeated `.request`
    /// calls during a cooldown replace the previous timer instead of stacking.
    private func expiry(at deadline: ContinuousClock.Instant) -> Effect<ParentalGateAction> {
        .cancellable(id: expiryID, cancelInFlight: true) { send in
            try await Task.sleep(until: deadline, clock: .continuous)
            await send(.cooldownExpired)
        }
    }
}

/// Pins a cooldown's wall-clock deadline to the monotonic clock.
///
/// `cooldownUntil` is a `Date` because it has to survive a relaunch and drive
/// a countdown, but a `Date` comparison follows the device clock: moved
/// forward, it skips the cooldown; moved back, it extends it. Within a process
/// the plugin compares against the instant the deadline was pinned to instead.
@MainActor
private final class CooldownClock {
    private var pinned: (until: Date, deadline: ContinuousClock.Instant)?

    func deadline(for until: Date) -> ContinuousClock.Instant? {
        guard let pinned, pinned.until == until else { return nil }
        return pinned.deadline
    }

    func pin(_ until: Date, remaining: Duration) -> ContinuousClock.Instant {
        let clamped = min(max(.zero, remaining), .seconds(31_536_000))
        let deadline = ContinuousClock.now.advanced(by: clamped)
        pinned = (until, deadline)
        return deadline
    }

    func clear() {
        pinned = nil
    }
}

/// Persists the newest lockout, never an older one.
///
/// Each change is written by its own effect, and the store runs effects
/// concurrently, so two writes can land in either order: a slow Keychain
/// write of "one wrong answer" landing after "cooldown until T" would leave a
/// relaunch with no cooldown. Staging stays synchronous in dispatch order via
/// `Mutex`, and serially queued flushes off the cooperative pool always drain
/// whatever is newest when the persistence turn runs.
private final class LockoutPersister: Sendable {
    private struct State {
        var latest: ParentalGateLockout?
        var retryNeeded = false
    }

    private let store: any SecureKeyValueStore
    private let queue = DispatchQueue(label: "swidux.parentalgate.lockout-persister")
    private let state = Mutex(State())

    init(_ store: any SecureKeyValueStore) {
        self.store = store
    }

    var needsRetry: Bool {
        state.withLock { $0.retryNeeded }
    }

    func stage(_ lockout: ParentalGateLockout) {
        state.withLock {
            $0.latest = lockout
            $0.retryNeeded = false
        }
    }

    func lookupLockout() -> KeyValueLookupResult<ParentalGateLockout> {
        store.lookup(.parentalGateLockout)
    }

    func removeCorruptLockout() {
        _ = store.removeValue(for: .parentalGateLockout)
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                while let lockout = state.withLock({ state -> ParentalGateLockout? in
                    guard let pending = state.latest.take() else { return nil }
                    state.retryNeeded = false
                    return pending
                }) {
                    let succeeded =
                        if lockout.isClean {
                            store.removeValue(for: .parentalGateLockout)
                        } else {
                            store.setValue(lockout, for: .parentalGateLockout)
                        }
                    if !succeeded {
                        state.withLock {
                            if $0.latest == nil {
                                $0.latest = lockout
                            }
                            $0.retryNeeded = true
                        }
                        break
                    }
                }
                continuation.resume()
            }
        }
    }
}
