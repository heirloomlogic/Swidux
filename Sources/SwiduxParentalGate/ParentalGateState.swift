//
//  ParentalGateState.swift
//  SwiduxParentalGate
//

public import Foundation
public import Swidux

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

    /// Creates a parental-gate state with default values.
    ///
    /// - Parameters:
    ///   - pendingReason: Reason currently gating, or `nil`.
    ///   - challenge: Currently-presented challenge, or `nil`.
    ///   - attempts: Incorrect attempts accumulated since the last accepted
    ///     answer or cooldown.
    ///   - passedReasons: Reasons already passed this session.
    ///   - cooldownUntil: Time until which answers are refused, or `nil`.
    public init(
        pendingReason: String? = nil,
        challenge: MathChallenge? = nil,
        attempts: Int = 0,
        passedReasons: Set<String> = [],
        cooldownUntil: Date? = nil
    ) {
        self.pendingReason = pendingReason
        self.challenge = challenge
        self.attempts = attempts
        self.passedReasons = passedReasons
        self.cooldownUntil = cooldownUntil
    }

    /// `true` when a parental-gate sheet is currently requested (`pendingReason != nil`).
    public var isPresented: Bool { pendingReason != nil }

    /// `true` while answers are temporarily paused behind a cooldown.
    public var isInCooldown: Bool { cooldownUntil != nil }

    /// Builds an initial state carrying persisted attempt counts and cooldown,
    /// discarding any cooldown that has already elapsed by `now`.
    ///
    /// Pass the same store to the plugin's `keyValueStore:`. Everything else —
    /// the pending gate, the challenge, `passedReasons` — starts fresh; only
    /// the rate limit outlives the process.
    ///
    /// - Parameters:
    ///   - store: Key-value store holding persisted lockout state.
    ///   - now: Reference wall-clock timestamp used to prune expired cooldowns.
    /// - Returns: Hydrated ``ParentalGateState``.
    public static func hydrated(
        from store: any KeyValueStore,
        now: Date = Date()
    ) -> ParentalGateState {
        guard let lockout = store.value(.parentalGateLockout) else {
            return ParentalGateState()
        }
        let cooldown = lockout.cooldownUntil.flatMap { $0 > now ? $0 : nil }
        return ParentalGateState(
            attempts: max(0, lockout.attempts),
            cooldownUntil: cooldown
        )
    }
}

extension ParentalGateStateObserver {
    /// `true` when a parental-gate sheet is currently requested (`pendingReason != nil`).
    public var isPresented: Bool { pendingReason != nil }

    /// `true` while answers are temporarily paused behind a cooldown.
    public var isInCooldown: Bool { cooldownUntil != nil }
}

/// The part of the gate that has to outlive the process: without it,
/// swiping the app away resets the attempt limit.
struct ParentalGateLockout: Codable, Equatable, Sendable {
    var attempts: Int
    var cooldownUntil: Date?

    init(_ state: ParentalGateState) {
        attempts = state.attempts
        cooldownUntil = state.cooldownUntil
    }
}

extension KVKey where Value == ParentalGateLockout {
    /// The persisted attempt count and cooldown deadline.
    static let parentalGateLockout = KVKey<ParentalGateLockout>("swidux.parentalGate.lockout")
}
