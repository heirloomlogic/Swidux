//
//  PaywallAction.swift
//  SwiduxPaywall
//

public import Foundation

/// Actions that drive paywall presentation, customer-info observation, and purchases.
public enum PaywallAction: Sendable, Equatable, Hashable {
    /// Present the paywall sheet, tagging the request with a feature reason.
    case request(reason: String)
    /// Dismiss the paywall sheet and trigger a customer-info refresh.
    case dismiss
    /// Begin a long-lived subscription to entitlement-status updates from the service.
    case observeCustomerInfo
    /// The entitlement stream finished; clears the guard so observation can be
    /// started again. Dispatched by ``PaywallPlugin``, not by app code.
    case customerInfoStreamEnded(streamID: UUID)
    /// Fetch the current entitlement snapshot once; sets `isLoading`.
    case refreshCustomerInfo
    /// A new entitlement snapshot arrived; updates `isPro`, `hasPermanentLicense`,
    /// `isInBillingGracePeriod`, `trial`, and loading/error state.
    case customerInfoUpdated(EntitlementSnapshot)
    /// A refresh or restore failed; sets `error`.
    case refreshFailed(String)
    /// The current refresh or restore was cancelled, or a restore's snapshot
    /// was outranked by a newer stream update. Clears loading without
    /// changing entitlements or reporting an error. Dispatched by the plugin;
    /// the request ID prevents delayed cleanup from ending a newer request.
    case refreshCancelled(requestID: UUID)
    /// Restore previously completed purchases via the service.
    case restorePurchases
    /// Present the customer-center sheet.
    case presentCustomerCenter
    /// Dismiss the customer-center sheet.
    case dismissCustomerCenter
    /// Open the system Manage Subscriptions screen.
    case openManageSubscriptions
    /// Reset paywall state, cancel active customer-info observation, and clear
    /// any cached entitlement on the underlying service (e.g. on sign-out).
    ///
    /// When using ``ResilientPaywallService``, stream cache writes remain fenced
    /// after `.reset` until a subsequent `.refreshCustomerInfo` or
    /// `.restorePurchases` completes.
    case reset
}
