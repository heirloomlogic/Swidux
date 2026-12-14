//
//  PaywallService.swift
//  SwiduxPaywall
//

/// Provider-agnostic paywall service protocol.
///
/// Conform to this protocol with a RevenueCat, StoreKit, or custom implementation.
/// The plugin manages state transitions; the service handles actual purchases.
///
/// Conformers may throw ``EntitlementReadError/superseded`` (or
/// `CancellationError` / `URLError(.cancelled)`) from `customerInfo()` or
/// `restorePurchases()` when a request is superseded or cancelled; ``PaywallPlugin``
/// translates those errors into `.refreshCancelled(requestID:)` instead of
/// surfacing a user-facing `error`.
///
/// ```swift
/// // RevenueCat implementation (in app code, not in Swidux):
/// struct RevenueCatPaywallService: PaywallService { ... }
///
/// // Vanilla StoreKit implementation:
/// actor StoreKitPaywallService: PaywallService { ... }
/// ```
public protocol PaywallService: Sendable {
    func customerInfo() async throws -> EntitlementSnapshot
    func customerInfoStream() -> AsyncStream<EntitlementSnapshot>
    func restorePurchases() async throws -> EntitlementSnapshot
    /// Clears any cached entitlement state held by the service (for example on
    /// sign-out or reset). Defaults to a no-op returning `true`.
    ///
    /// Called synchronously on `@MainActor` during `.paywall(.reset)`; actor
    /// conformers therefore implement it as `nonisolated`.
    @discardableResult
    func clearCache() -> Bool
}

extension PaywallService {
    /// Clears any cached entitlement state held by the service. Defaults to a
    /// no-op returning `true`.
    @discardableResult
    public func clearCache() -> Bool { true }
}

/// Test/preview service that returns configurable entitlement snapshots.
public struct MockPaywallService: PaywallService, Equatable, Hashable {
    private let snapshot: EntitlementSnapshot

    /// Creates a mock service returning the given entitlement status.
    ///
    /// - Parameters:
    ///   - isPro: Whether the mock user holds an active pro subscription.
    ///   - hasPermanentLicense: Whether the mock user owns a permanent license.
    ///   - isInBillingGracePeriod: Whether the mock subscription is in a billing grace period.
    ///   - trial: Free-trial status returned in every snapshot.
    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none
    ) {
        self.snapshot = EntitlementSnapshot(
            isPro: isPro || isInBillingGracePeriod,
            hasPermanentLicense: hasPermanentLicense,
            isInBillingGracePeriod: isInBillingGracePeriod,
            trial: trial
        )
    }

    /// Fetches the current entitlement status.
    public func customerInfo() async throws -> EntitlementSnapshot { snapshot }

    /// Long-lived stream of entitlement status updates. Yields `snapshot`
    /// once before finishing.
    public func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        let snapshot = self.snapshot
        return AsyncStream { continuation in
            continuation.yield(snapshot)
            continuation.finish()
        }
    }

    /// Restores previously completed purchases.
    public func restorePurchases() async throws -> EntitlementSnapshot { snapshot }
}
