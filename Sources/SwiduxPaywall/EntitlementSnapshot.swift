//
//  EntitlementSnapshot.swift
//  SwiduxPaywall
//

/// Provider-agnostic snapshot of the user's entitlement status.
public struct EntitlementSnapshot: Sendable, Equatable, Hashable {
    /// Where a snapshot came from and whether it completes an entitlement read.
    public enum Source: Sendable, Equatable, Hashable {
        /// A response or update from the live provider.
        case live
        /// A cached fallback completing a one-shot read.
        case cache
        /// A provisional cache value emitted when observation starts. It must
        /// not supersede a live result or complete an in-flight refresh.
        case cacheSeed
    }

    /// `true` when the user has an active pro subscription.
    public let isPro: Bool
    /// `true` when the user owns a permanent/lifetime license.
    public let hasPermanentLicense: Bool
    /// `true` when the user's active pro subscription is currently in a
    /// billing grace period while renewal payment retries.
    public let isInBillingGracePeriod: Bool
    /// Lifecycle state of the user's free trial, if any.
    public let trial: TrialStatus
    /// Provenance used by ``PaywallPlugin`` to distinguish provisional cache
    /// seeds from completed reads. Included in snapshot equality.
    public let source: Source

    /// Creates a snapshot with the given entitlement status and provenance.
    /// Providers normally use the default `.live`; cache decorators label
    /// fallback reads `.cache` and provisional stream values `.cacheSeed`.
    ///
    /// - Parameters:
    ///   - isPro: Whether the user holds an active pro subscription.
    ///   - hasPermanentLicense: Whether the user owns a permanent/lifetime license.
    ///   - isInBillingGracePeriod: Whether the active subscription is in a billing grace period.
    ///   - trial: Current free-trial status.
    ///   - source: Provenance of the snapshot.
    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        source: Source = .live
    ) {
        self.isPro = isPro || isInBillingGracePeriod
        self.hasPermanentLicense = hasPermanentLicense
        self.isInBillingGracePeriod = isInBillingGracePeriod
        self.trial = trial
        self.source = source
    }

    /// `true` when the user holds a paid subscription or permanent license
    /// (excludes an active unpaid or introductory free trial).
    public var isPaid: Bool { hasPermanentLicense || (isPro && !trial.isActive) }

    /// `true` when the user is entitled via subscription, permanent license, or
    /// an active free trial.
    public var isGateSatisfied: Bool { isPaid || trial.isActive }
}
