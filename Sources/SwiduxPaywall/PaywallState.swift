//
//  PaywallState.swift
//  SwiduxPaywall
//

public import Foundation
public import Swidux

/// Current paywall state — entitlement status, sheet presentation, and async progress.
///
/// Hosted in the app's root state via `@Slice var paywall: PaywallState`.
@Swidux
public nonisolated struct PaywallState: Sendable, Equatable {
    /// `false`: undo and redo never roll this slice back; entitlement and purchase progress reflect the store, not the user's edits.
    public static var restoresOnUndo: Bool { false }

    /// `true` when the active entitlement grants pro access.
    public internal(set) var isPro: Bool = false
    /// `true` when the user owns a permanent license.
    public internal(set) var hasPermanentLicense: Bool = false
    /// `true` when the user's active pro subscription is in a billing grace period.
    public internal(set) var isInBillingGracePeriod: Bool = false
    /// Lifecycle state of the user's free trial, if any.
    public internal(set) var trial: TrialStatus = .none
    /// Reason supplied when the paywall was requested. Non-`nil` while presented.
    public internal(set) var requestedReason: String? = nil
    /// `true` while an async customer-info refresh or restore is in flight.
    public internal(set) var isLoading: Bool = false
    /// Human-readable error description, or `nil`.
    public internal(set) var error: String? = nil
    /// `true` while the customer-center sheet is presented.
    public internal(set) var isCustomerCenterPresented: Bool = false

    /// Creates a paywall state; defaults represent a free, non-presented state.
    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        requestedReason: String? = nil,
        isLoading: Bool = false,
        error: String? = nil,
        isCustomerCenterPresented: Bool = false
    ) {
        self.isPro = isPro || isInBillingGracePeriod
        self.hasPermanentLicense = hasPermanentLicense
        self.isInBillingGracePeriod = isInBillingGracePeriod
        self.trial = trial
        self.requestedReason = requestedReason
        self.isLoading = isLoading
        self.error = error
        self.isCustomerCenterPresented = isCustomerCenterPresented
    }

    /// `true` while the paywall sheet is presented.
    public var isPresented: Bool { requestedReason != nil }

    /// `true` when the user holds a paid subscription or permanent license
    /// (excludes an active unpaid or introductory free trial).
    public var isPaid: Bool { hasPermanentLicense || (isPro && !trial.isActive) }

    /// `true` when the user is entitled via subscription, permanent license, or
    /// an active free trial.
    public var isGateSatisfied: Bool { isPaid || trial.isActive }

    /// Hydrates initial ``PaywallState`` from a persisted ``/Swidux/SecureKeyValueStore``
    /// snapshot while enforcing staleness, offline trial expiry, and clock-rollback
    /// protections matching ``ResilientPaywallService``.
    ///
    /// - Parameters:
    ///   - store: Secure storage populated by ``ResilientPaywallService``.
    ///   - maxCacheAge: Maximum cache age honoring `isPro` (defaults to 72 hours).
    ///   - now: Reference timestamp for staleness and trial-expiry checks (defaults to `Date()`).
    /// - Returns: A hydrated ``PaywallState`` when a usable cache entry is present,
    ///   otherwise a default free ``PaywallState``.
    public static func hydrated(
        from store: any SecureKeyValueStore,
        maxCacheAge: Duration = .seconds(72 * 3600),
        now: Date = Date()
    ) -> PaywallState {
        let cached: CachedEntitlement? =
            switch store.lookup(.lastKnownEntitlement) {
            case .found(let entry):
                entry
            case .undecodable:
                {
                    _ = store.removeValue(for: .lastKnownEntitlement)
                    return nil
                }()
            case .missing, .unreadable:
                nil
            }
        let maxCacheAgeInterval = max(0, maxCacheAge.timeInterval)
        guard let cached else {
            return PaywallState()
        }
        if let updated = cached.advancedForReadIfNeeded(
            maxCacheAgeInterval: maxCacheAgeInterval,
            currentTime: now
        ) {
            _ = store.setValue(updated, for: .lastKnownEntitlement)
        }
        guard
            let snapshot = cached.usableSnapshot(
                maxCacheAgeInterval: maxCacheAgeInterval,
                currentTime: now,
                highestObservedTime: nil,
                source: .cache
            )
        else {
            return PaywallState()
        }
        return PaywallState(
            isPro: snapshot.isPro,
            hasPermanentLicense: snapshot.hasPermanentLicense,
            isInBillingGracePeriod: snapshot.isInBillingGracePeriod,
            trial: snapshot.trial
        )
    }
}

extension PaywallStateObserver {
    /// `true` while the paywall sheet is presented.
    public var isPresented: Bool { requestedReason != nil }

    /// `true` when the user holds a paid subscription or permanent license
    /// (excludes an active unpaid or introductory free trial).
    public var isPaid: Bool { hasPermanentLicense || (isPro && !trial.isActive) }

    /// `true` when the user is entitled via subscription, permanent license, or
    /// an active free trial.
    public var isGateSatisfied: Bool { isPaid || trial.isActive }
}
