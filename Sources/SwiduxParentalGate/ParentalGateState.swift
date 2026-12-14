//
//  ParentalGateState.swift
//  SwiduxParentalGate
//

import Darwin
public import Foundation
public import Swidux

/// Monotonic raw seconds since an arbitrary epoch (continues ticking while asleep).
@usableFromInline
func parentalGateMonotonicSeconds() -> TimeInterval {
    TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
}

/// The state for a parental gate challenge flow.
///
/// Hosted in the app's root state via `@Slice var parentalGate: ParentalGateState`.
@Swidux
public nonisolated struct ParentalGateState: Sendable, Equatable {
    /// `false`: undo and redo never roll this slice back; restoring it would erase a cooldown or hand back a revoked pass.
    public static var restoresOnUndo: Bool { false }

    /// Reason the sheet is currently gating, or `nil` when no gate is active.
    public internal(set) var pendingReason: String? = nil
    /// Currently-presented math challenge, or `nil`.
    public internal(set) var challenge: MathChallenge? = nil
    /// Number of incorrect attempts accumulated since the last accepted answer
    /// or cooldown (persists across `.dismiss`, `.request`, and challenge
    /// rotations).
    public internal(set) var attempts: Int = 0
    /// Reasons already passed this session (populated under
    /// ``ParentalGatePassPolicy/perSession``).
    public internal(set) var passedReasons: Set<String> = []
    /// Answers are refused until this time; `nil` when not in cooldown.
    ///
    /// Set after too many wrong answers in a row. Survives `.dismiss` and
    /// `.request` so the gate can't be reset by reopening it. Host UIs should
    /// disable the submit control and show a countdown while non-`nil`.
    public internal(set) var cooldownUntil: Date? = nil
    /// Number of challenge regenerations used since the last accepted answer or
    /// cooldown (persists across `.dismiss` and `.request` so cycling problems
    /// cannot hunt for an easier question indefinitely).
    public internal(set) var regenerations: Int = 0
    /// Synced by ``ParentalGatePlugin`` to compute ``canRegenerate`` without
    /// breaking ``Equatable`` comparisons inside `TestStore`.
    var maxRegenerations: Int = 2
    /// Retains the active challenge across `.dismiss`/`.request` or reason switches
    /// so cycling the sheet cannot farm an easier question without counting toward
    /// ``regenerations``.
    var retainedChallenge: MathChallenge? = nil
    /// Marks that `.hydrated(from:now:uptime:)` hit `.unreadable` (e.g. a
    /// locked keychain before first unlock) and should retry before staging writes.
    var needsHydrationRetry: Bool = false
    /// Marks that `.hydrated(from:now:uptime:)` modified the persisted
    /// lockout (for example re-anchoring monotonic uptime after a reboot or
    /// clearing a cooldown that expired between launches) and should sync back
    /// to the `SecureKeyValueStore`.
    var needsLockoutSync: Bool = false
    /// Monotonic timestamp and duration recorded alongside an active cooldown so
    /// subsequent saves preserve same-boot anti-tamper metadata across relaunches.
    var cooldownStartedAtUptime: TimeInterval? = nil
    var cooldownDuration: TimeInterval? = nil
    /// Monotonically incremented on each rejected answer so host UIs can surface
    /// wrong-answer feedback even when `cooldown == .zero` wraps `attempts` to `0`.
    var rejectionCount: UInt64 = 0

    /// Creates a parental-gate state with default values.
    ///
    /// - Parameters:
    ///   - pendingReason: Reason currently gating, or `nil`.
    ///   - challenge: Currently-presented challenge, or `nil`.
    ///   - attempts: Incorrect attempts accumulated since the last accepted
    ///     answer or cooldown.
    ///   - passedReasons: Reasons already passed this session.
    ///   - cooldownUntil: Time until which answers are refused, or `nil`.
    ///   - regenerations: Challenge regenerations used since the last reset.
    public init(
        pendingReason: String? = nil,
        challenge: MathChallenge? = nil,
        attempts: Int = 0,
        passedReasons: Set<String> = [],
        cooldownUntil: Date? = nil,
        regenerations: Int = 0
    ) {
        self.pendingReason = pendingReason
        self.challenge = challenge
        self.attempts = attempts
        self.passedReasons = passedReasons
        self.cooldownUntil = cooldownUntil
        self.regenerations = regenerations
    }

    /// Compares public gate state fields, excluding internal plugin
    /// configuration (`maxRegenerations`) so `TestStore` assertions remain
    /// independent of plugin configuration.
    public static func == (lhs: ParentalGateState, rhs: ParentalGateState) -> Bool {
        lhs.pendingReason == rhs.pendingReason
            && lhs.challenge == rhs.challenge
            && lhs.attempts == rhs.attempts
            && lhs.passedReasons == rhs.passedReasons
            && lhs.cooldownUntil == rhs.cooldownUntil
            && lhs.regenerations == rhs.regenerations
    }

    /// `true` when a parental-gate sheet is currently requested (`pendingReason != nil`).
    public var isPresented: Bool { pendingReason != nil }

    /// `true` while answers are temporarily paused behind a cooldown.
    public var isInCooldown: Bool { cooldownUntil != nil }

    /// `true` when the user may still request another challenge via
    /// ``ParentalGateAction/regenerateChallenge``.
    public var canRegenerate: Bool { !isInCooldown && regenerations < maxRegenerations }

    /// Builds an initial state carrying persisted attempt counts and cooldown,
    /// discarding any cooldown that has already elapsed by `now` (and
    /// reconciling against `uptime` when monotonic metadata from the same
    /// boot session is present).
    ///
    /// Pass the same `SecureKeyValueStore` to the plugin's `keyValueStore:`.
    /// Persisted attempt counts, active cooldown metadata, challenge
    /// regeneration counts, and any active unattempted challenge (re-presented on
    /// the next `.request`) outlive the process whenever no persisted cooldown
    /// expired between launches (when one did expire between launches,
    /// `regenerations` resets to `0` and `retainedChallenge` clears);
    /// `pendingReason`, live `challenge`, and `passedReasons` start fresh.
    ///
    /// - Parameters:
    ///   - store: Secure key-value store holding persisted lockout state.
    ///   - now: Reference wall-clock timestamp used to prune expired cooldowns.
    ///   - uptime: Monotonic clock seconds (`CLOCK_MONOTONIC_RAW`). Do not pass
    ///     `ProcessInfo.processInfo.systemUptime`, which reads
    ///     `CLOCK_UPTIME_RAW` and pauses while the device sleeps.
    /// - Returns: Hydrated ``ParentalGateState``.
    public static func hydrated(
        from store: any SecureKeyValueStore,
        now: Date = Date(),
        uptime: TimeInterval = parentalGateMonotonicSeconds()
    ) -> ParentalGateState {
        switch store.lookup(.parentalGateLockout) {
        case .missing:
            return ParentalGateState()
        case .unreadable:
            var deferred = ParentalGateState()
            deferred.needsHydrationRetry = true
            return deferred
        case .undecodable:
            _ = store.removeValue(for: .parentalGateLockout)
            return ParentalGateState()
        case .found(let lockout):
            let reconciled = reconciledCooldownInfo(
                for: lockout,
                now: now,
                uptime: uptime
            )
            let cooldownExpiredBetweenLaunches = lockout.cooldownUntil != nil && reconciled == nil
            var state = ParentalGateState(
                attempts: max(0, lockout.attempts),
                cooldownUntil: reconciled?.until,
                regenerations: cooldownExpiredBetweenLaunches
                    ? 0 : max(0, lockout.regenerations ?? 0)
            )
            state.retainedChallenge = cooldownExpiredBetweenLaunches ? nil : lockout.activeChallenge
            state.cooldownStartedAtUptime = reconciled?.startedAtUptime
            state.cooldownDuration = reconciled?.duration
            let hydratedLockout = ParentalGateLockout(
                state,
                cooldownStartedAtUptime: state.cooldownStartedAtUptime,
                cooldownDuration: state.cooldownDuration
            )
            state.needsLockoutSync = hydratedLockout != lockout
            return state
        }
    }

    struct ReconciledCooldown: Sendable, Equatable {
        let until: Date
        let startedAtUptime: TimeInterval?
        let duration: TimeInterval
    }

    static func reconciledCooldown(
        for lockout: ParentalGateLockout,
        now: Date,
        uptime: TimeInterval
    ) -> Date? {
        reconciledCooldownInfo(for: lockout, now: now, uptime: uptime)?.until
    }

    static func reconciledCooldownInfo(
        for lockout: ParentalGateLockout,
        now: Date,
        uptime: TimeInterval
    ) -> ReconciledCooldown? {
        guard let rawUntil = lockout.cooldownUntil else { return nil }
        if let startedUptime = lockout.cooldownStartedAtUptime,
            let duration = lockout.cooldownDuration,
            duration.isFinite,
            duration > 0,
            startedUptime.isFinite,
            startedUptime > 0,
            uptime.isFinite,
            uptime >= startedUptime
        {
            let monotonicRemaining = duration - (uptime - startedUptime)
            guard monotonicRemaining > 0 else { return nil }
            let wallRemaining = rawUntil.timeIntervalSince(now)
            let resolvedUntil =
                wallRemaining > 0 && abs(wallRemaining - monotonicRemaining) <= 1.0
                ? rawUntil
                : now.addingTimeInterval(min(monotonicRemaining, duration))
            return ReconciledCooldown(
                until: resolvedUntil,
                startedAtUptime: startedUptime,
                duration: duration
            )
        }
        guard rawUntil > now else { return nil }
        let resolvedUntil =
            if let duration = lockout.cooldownDuration, duration.isFinite, duration > 0 {
                min(rawUntil, now.addingTimeInterval(duration))
            } else {
                rawUntil
            }
        let remaining = resolvedUntil.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let safeUptime: TimeInterval? =
            (uptime.isFinite && uptime > 0) ? uptime : nil
        return ReconciledCooldown(
            until: resolvedUntil,
            startedAtUptime: safeUptime,
            duration: remaining
        )
    }
}

extension ParentalGateStateObserver {
    /// `true` when a parental-gate sheet is currently requested (`pendingReason != nil`).
    public var isPresented: Bool { pendingReason != nil }

    /// `true` while answers are temporarily paused behind a cooldown.
    public var isInCooldown: Bool { cooldownUntil != nil }

    /// `true` when the user may still request another challenge via
    /// ``ParentalGateAction/regenerateChallenge``.
    public var canRegenerate: Bool { !isInCooldown && regenerations < maxRegenerations }
}

/// The part of the gate that has to outlive the process: without it,
/// swiping the app away resets the attempt limit.
struct ParentalGateLockout: Codable, Equatable, Sendable {
    var attempts: Int
    var cooldownUntil: Date?
    var cooldownStartedAtUptime: TimeInterval?
    var cooldownDuration: TimeInterval?
    var regenerations: Int?
    var activeChallenge: MathChallenge?

    var isClean: Bool {
        attempts == 0
            && cooldownUntil == nil
            && (regenerations ?? 0) == 0
            && activeChallenge == nil
    }

    init(
        _ state: ParentalGateState,
        cooldownStartedAtUptime: TimeInterval? = nil,
        cooldownDuration: TimeInterval? = nil
    ) {
        attempts = state.attempts
        cooldownUntil = state.cooldownUntil
        self.cooldownStartedAtUptime = state.cooldownUntil == nil ? nil : cooldownStartedAtUptime
        self.cooldownDuration = state.cooldownUntil == nil ? nil : cooldownDuration
        regenerations = state.regenerations > 0 ? state.regenerations : nil
        activeChallenge = state.challenge ?? state.retainedChallenge
    }
}

extension KVKey where Value == ParentalGateLockout {
    /// The persisted attempt count and cooldown deadline.
    static let parentalGateLockout = KVKey<ParentalGateLockout>("swidux.parentalGate.lockout")
}
