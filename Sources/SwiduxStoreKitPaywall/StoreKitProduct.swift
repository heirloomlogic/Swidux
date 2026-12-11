//
//  StoreKitProduct.swift
//  SwiduxStoreKitPaywall
//

import Foundation
import SwiduxPaywall

/// Lightweight, `Sendable` product metadata fetched from StoreKit for custom
/// app paywall UIs.
public struct StoreKitProduct: Sendable, Equatable, Identifiable {
    /// Classification derived from ``StoreKitPaywallConfiguration``.
    public enum Kind: Sendable, Equatable {
        /// A non-consumable product granting `hasPermanentLicense`.
        case lifetime
        /// An auto-renewable or non-renewing subscription granting `isPro`.
        case subscription
    }

    /// Billing period of a subscription product.
    public struct SubscriptionPeriod: Sendable, Equatable {
        /// Calendar unit of a subscription period.
        public enum Unit: Sendable, Equatable {
            /// Day unit.
            case day
            /// Week unit.
            case week
            /// Month unit.
            case month
            /// Year unit.
            case year
        }

        /// Calendar unit of the period.
        public let unit: Unit
        /// Number of units per billing cycle (e.g. `1` month, `1` year).
        public let value: Int

        /// Creates a subscription period descriptor.
        ///
        /// - Parameters:
        ///   - unit: Calendar unit.
        ///   - value: Number of units per cycle.
        public init(unit: Unit, value: Int) {
            self.unit = unit
            self.value = value
        }
    }

    /// Introductory offer metadata on a StoreKit subscription product.
    public struct IntroductoryOffer: Sendable, Equatable, Hashable {
        /// Billing mode applied during the introductory offer period.
        public enum PaymentMode: String, Sendable, Equatable, Hashable {
            /// Free trial with zero upfront charge until the trial period ends.
            case freeTrial
            /// Discounted recurring price per period for `periodCount` periods.
            case payAsYouGo
            /// Single discounted upfront charge covering `periodCount` periods.
            case payUpFront
        }

        /// Introductory payment mode.
        public let paymentMode: PaymentMode
        /// Locale-formatted introductory price string.
        public let displayPrice: String
        /// Numeric introductory price in the user's storefront currency.
        public let price: Decimal
        /// Length of a single introductory offer period.
        public let period: SubscriptionPeriod
        /// Number of billing periods included in the introductory offer.
        public let periodCount: Int

        /// Creates an introductory offer descriptor.
        ///
        /// - Parameters:
        ///   - paymentMode: Payment mode applied during the introductory offer.
        ///   - displayPrice: Locale-formatted introductory price string.
        ///   - price: Numeric introductory price in storefront currency.
        ///   - period: Duration of each offer period.
        ///   - periodCount: Number of offer periods.
        public init(
            paymentMode: PaymentMode,
            displayPrice: String,
            price: Decimal,
            period: SubscriptionPeriod,
            periodCount: Int
        ) {
            self.paymentMode = paymentMode
            self.displayPrice = displayPrice
            self.price = price
            self.period = period
            self.periodCount = periodCount
        }
    }

    /// StoreKit product identifier.
    public let id: String
    /// Localized display title from App Store Connect.
    public let displayName: String
    /// Localized product description from App Store Connect.
    public let description: String
    /// Locale-formatted price string (e.g. `"$19.99"`).
    public let displayPrice: String
    /// Numeric price in the user's storefront currency.
    public let price: Decimal
    /// ISO 4217 currency code of the storefront price (e.g. `"USD"`), when available.
    public let currencyCode: String?
    /// Whether this product unlocks a lifetime license or a subscription.
    public let kind: Kind
    /// Subscription billing period, or `nil` for lifetime products.
    public let subscriptionPeriod: SubscriptionPeriod?
    /// Introductory offer attached to a subscription product, or `nil`.
    public let introductoryOffer: IntroductoryOffer?

    /// Creates a product metadata value.
    ///
    /// - Parameters:
    ///   - id: StoreKit product identifier.
    ///   - displayName: Localized product name.
    ///   - description: Localized product description.
    ///   - displayPrice: Locale-formatted price string.
    ///   - price: Numeric price in storefront currency.
    ///   - currencyCode: ISO 4217 currency code of the storefront price, or `nil`.
    ///   - kind: Entitlement kind granted by the product.
    ///   - subscriptionPeriod: Billing period for subscriptions, or `nil`.
    ///   - introductoryOffer: Introductory subscription offer, or `nil`.
    public init(
        id: String,
        displayName: String,
        description: String,
        displayPrice: String,
        price: Decimal,
        currencyCode: String? = nil,
        kind: Kind,
        subscriptionPeriod: SubscriptionPeriod? = nil,
        introductoryOffer: IntroductoryOffer? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.displayPrice = displayPrice
        self.price = price
        self.currencyCode = currencyCode
        self.kind = kind
        self.subscriptionPeriod = subscriptionPeriod
        self.introductoryOffer = introductoryOffer
    }
}

extension StoreKitProduct.SubscriptionPeriod: Hashable {}

/// Outcome returned by `StoreKitPaywallService.purchase(_:)`.
public enum StoreKitPurchaseResult: Sendable, Equatable {
    /// Purchase succeeded, its JWS signature verified, the transaction was
    /// finished, and the resulting entitlement snapshot was broadcast to
    /// `customerInfoStream()`.
    case purchased(EntitlementSnapshot)
    /// Purchase is awaiting external approval (for example, Ask to Buy or
    /// Strong Customer Authentication).
    case pending
    /// The user dismissed the StoreKit payment sheet without purchasing.
    case userCancelled
}

/// Errors thrown by ``StoreKitPaywallService`` beyond native StoreKit errors.
public enum StoreKitPaywallError: LocalizedError, Sendable, Equatable {
    /// Attempted to fetch or purchase a product identifier that is not present
    /// in ``StoreKitPaywallConfiguration``.
    case unconfiguredProduct(String)
    /// StoreKit returned no product metadata for the requested identifier.
    case productNotFound(String)
    /// StoreKit returned a transaction whose JWS signature failed verification.
    case unverifiedTransaction(productID: String, reason: String)
    /// StoreKit returned an unrecognized future `Product.PurchaseResult` case.
    case unknownPurchaseResult

    /// Human-readable description of the error.
    public var errorDescription: String? {
        switch self {
        case .unconfiguredProduct(let id):
            "Product '\(id)' is not registered in StoreKitPaywallConfiguration."
        case .productNotFound(let id):
            "StoreKit did not return a product for identifier '\(id)'."
        case .unverifiedTransaction(let productID, let reason):
            "Transaction for '\(productID)' failed StoreKit verification: \(reason)"
        case .unknownPurchaseResult:
            "StoreKit returned an unrecognized purchase result."
        }
    }
}
