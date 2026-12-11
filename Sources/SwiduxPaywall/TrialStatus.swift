//
//  TrialStatus.swift
//  SwiduxPaywall
//

import Foundation

/// Lifecycle state of a user's free trial, exposed on ``EntitlementSnapshot``
/// and ``PaywallState`` for downstream UI messaging and gating.
public enum TrialStatus: Sendable, Equatable, Codable {
    /// No trial is active or recorded — for example, the app does not offer a
    /// trial, the user has already purchased, or trial eligibility could not be
    /// verified.
    case none
    /// The user is currently inside an active free-trial window.
    case active(startedAt: Date, expiresAt: Date)
    /// The user's free trial has ended without a paid unlock.
    case expired(endedAt: Date)

    /// `true` while the trial is ``active(startedAt:expiresAt:)``.
    public var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    /// `true` when the trial is ``active(startedAt:expiresAt:)`` and `now` is
    /// strictly before its expiration deadline.
    ///
    /// - Parameter now: Reference timestamp to evaluate against `expiresAt`.
    /// - Returns: Whether the trial window is still active at `now`.
    public func isActive(at now: Date) -> Bool {
        guard case .active(_, let expiresAt) = self else { return false }
        return now < expiresAt
    }

    /// `true` when the trial is ``expired(endedAt:)``.
    public var isExpired: Bool {
        if case .expired = self { return true }
        return false
    }

    /// When an active trial began, or `nil` when not active.
    public var startedAt: Date? {
        if case .active(let startedAt, _) = self { return startedAt }
        return nil
    }

    /// When the trial expires (if active) or ended (if expired), or `nil` for
    /// ``none``.
    public var expiresAt: Date? {
        switch self {
        case .none:
            nil
        case .active(_, let expiresAt):
            expiresAt
        case .expired(let endedAt):
            endedAt
        }
    }

    /// Seconds remaining until an active trial expires, clamped to finite
    /// non-negative seconds (`0` minimum), or `nil` when the trial is not active.
    ///
    /// - Parameter now: Reference time used to compute remaining duration.
    /// - Returns: Non-negative finite seconds remaining, or `nil` if not active.
    public func timeRemaining(from now: Date = Date()) -> TimeInterval? {
        guard case .active(_, let expiresAt) = self else { return nil }
        let interval = expiresAt.timeIntervalSince(now)
        guard interval.isFinite else { return 0 }
        return max(0, interval)
    }

    /// Whole days remaining in an active trial, rounded up so a partial final
    /// day still reads as `1`, or `nil` when not active.
    ///
    /// Returns `0` if `now` is at or past `expiresAt`.
    ///
    /// - Parameter now: Reference time used to compute remaining days.
    /// - Returns: Non-negative whole days remaining, or `nil` if not active.
    public func daysRemaining(from now: Date = Date()) -> Int? {
        guard let remaining = timeRemaining(from: now) else { return nil }
        guard remaining > 0 else { return 0 }
        let days = ceil(remaining / 86_400)
        guard days.isFinite, days < Double(Int.max) else { return Int.max }
        return Int(days)
    }

    /// Whole days remaining from the current wall clock, or `nil` when not
    /// active. Convenience wrapper around ``daysRemaining(from:)``.
    public var daysRemaining: Int? {
        daysRemaining(from: Date())
    }
}
