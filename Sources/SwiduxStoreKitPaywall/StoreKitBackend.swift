//
//  StoreKitBackend.swift
//  SwiduxStoreKitPaywall
//

import Foundation
import StoreKit

/// Normalized transaction payload bridging `StoreKit.Transaction` to a
/// unit-testable boundary.
struct StoreKitTransactionRecord: Sendable {
    let id: UInt64
    let productID: String
    let purchaseDate: Date
    let expirationDate: Date?
    let revocationDate: Date?
    let isUpgraded: Bool
    let isIntroductoryFreeTrial: Bool
    let isVerified: Bool
    let verificationFailureReason: String?
    let finish: @Sendable () async -> Void

    init(
        id: UInt64,
        productID: String,
        purchaseDate: Date,
        expirationDate: Date? = nil,
        revocationDate: Date? = nil,
        isUpgraded: Bool = false,
        isIntroductoryFreeTrial: Bool = false,
        isVerified: Bool = true,
        verificationFailureReason: String? = nil,
        finish: @escaping @Sendable () async -> Void = {}
    ) {
        self.id = id
        self.productID = productID
        self.purchaseDate = purchaseDate
        self.expirationDate = expirationDate
        self.revocationDate = revocationDate
        self.isUpgraded = isUpgraded
        self.isIntroductoryFreeTrial = isIntroductoryFreeTrial
        self.isVerified = isVerified
        self.verificationFailureReason = verificationFailureReason
        self.finish = finish
    }
}

/// Verified app-level receipt metadata extracted from `AppTransaction.shared`.
struct StoreKitAppTransactionInfo: Sendable, Equatable {
    let originalPurchaseDate: Date
    let originalAppVersion: String
    /// `true` when `AppTransaction.environment == .sandbox` (TestFlight and
    /// App Store Review), where Apple hardcodes `originalPurchaseDate` to
    /// August 1, 2013 (`2013-08-01T07:00:00Z`) rather than the user's real
    /// install date.
    let isSandbox: Bool

    init(
        originalPurchaseDate: Date,
        originalAppVersion: String,
        isSandbox: Bool = false
    ) {
        self.originalPurchaseDate = originalPurchaseDate
        self.originalAppVersion = originalAppVersion
        self.isSandbox = isSandbox
    }
}

/// Raw StoreKit product metadata returned before classifying `.lifetime` vs
/// `.subscription`.
struct StoreKitProductMetadata: Sendable, Equatable {
    let id: String
    let displayName: String
    let description: String
    let displayPrice: String
    let price: Decimal
    let subscriptionPeriod: StoreKitProduct.SubscriptionPeriod?
}

/// Outcome of a backend purchase request.
enum StoreKitBackendPurchaseOutcome: Sendable {
    case success(StoreKitTransactionRecord)
    case pending
    case userCancelled
    case unknown
}

/// Internal StoreKit 2 seam allowing deterministic, hermetic unit testing
/// without requiring a `.storekit` host application.
protocol StoreKitBackend: Sendable {
    func currentEntitlements() async -> [StoreKitTransactionRecord]
    func transactionUpdates() -> AsyncStream<StoreKitTransactionRecord>
    func appTransaction() async -> StoreKitAppTransactionInfo?
    func products(for ids: Set<String>) async throws -> [StoreKitProductMetadata]
    func purchase(productID: String) async throws -> StoreKitBackendPurchaseOutcome
    func sync() async throws
}

/// Production StoreKit 2 backend speaking directly to Apple's `StoreKit` APIs.
struct LiveStoreKitBackend: StoreKitBackend {
    func currentEntitlements() async -> [StoreKitTransactionRecord] {
        var records: [StoreKitTransactionRecord] = []
        for await result in Transaction.currentEntitlements {
            records.append(Self.record(from: result))
        }
        return records
    }

    func transactionUpdates() -> AsyncStream<StoreKitTransactionRecord> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates {
                    if Task.isCancelled { break }
                    continuation.yield(Self.record(from: result))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func appTransaction() async -> StoreKitAppTransactionInfo? {
        // Deliberately reads `AppTransaction.shared` and NEVER calls
        // `AppTransaction.refresh()` automatically, which would trigger an
        // unprompted Apple ID authentication sheet at launch.
        guard let result = try? await AppTransaction.shared else { return nil }
        switch result {
        case .verified(let appTransaction):
            return StoreKitAppTransactionInfo(
                originalPurchaseDate: appTransaction.originalPurchaseDate,
                originalAppVersion: appTransaction.originalAppVersion,
                isSandbox: appTransaction.environment == .sandbox
            )
        case .unverified:
            return nil
        }
    }

    func products(for ids: Set<String>) async throws -> [StoreKitProductMetadata] {
        guard !ids.isEmpty else { return [] }
        let storeProducts = try await Product.products(for: ids)
        return storeProducts.map { product in
            StoreKitProductMetadata(
                id: product.id,
                displayName: product.displayName,
                description: product.description,
                displayPrice: product.displayPrice,
                price: product.price,
                subscriptionPeriod: product.subscription.map {
                    Self.period(from: $0.subscriptionPeriod)
                }
            )
        }
    }

    func purchase(productID: String) async throws -> StoreKitBackendPurchaseOutcome {
        let storeProducts = try await Product.products(for: [productID])
        guard let product = storeProducts.first else {
            throw StoreKitPaywallError.productNotFound(productID)
        }
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            return .success(Self.record(from: verification))
        case .pending:
            return .pending
        case .userCancelled:
            return .userCancelled
        @unknown default:
            return .unknown
        }
    }

    func sync() async throws {
        try await AppStore.sync()
    }

    private static func record(
        from result: VerificationResult<Transaction>
    ) -> StoreKitTransactionRecord {
        switch result {
        case .verified(let transaction):
            let isIntroTrial =
                transaction.offer?.type == .introductory
                && transaction.offer?.paymentMode == .freeTrial
            return StoreKitTransactionRecord(
                id: transaction.id,
                productID: transaction.productID,
                purchaseDate: transaction.purchaseDate,
                expirationDate: transaction.expirationDate,
                revocationDate: transaction.revocationDate,
                isUpgraded: transaction.isUpgraded,
                isIntroductoryFreeTrial: isIntroTrial,
                isVerified: true,
                finish: { await transaction.finish() }
            )
        case .unverified(let transaction, let error):
            return StoreKitTransactionRecord(
                id: transaction.id,
                productID: transaction.productID,
                purchaseDate: transaction.purchaseDate,
                expirationDate: transaction.expirationDate,
                revocationDate: transaction.revocationDate,
                isUpgraded: transaction.isUpgraded,
                isIntroductoryFreeTrial: false,
                isVerified: false,
                verificationFailureReason: error.localizedDescription
            )
        }
    }

    private static func period(
        from period: Product.SubscriptionPeriod
    ) -> StoreKitProduct.SubscriptionPeriod {
        let unit: StoreKitProduct.SubscriptionPeriod.Unit =
            switch period.unit {
            case .day:
                .day
            case .week:
                .week
            case .month:
                .month
            case .year:
                .year
            @unknown default:
                .month
            }
        return StoreKitProduct.SubscriptionPeriod(unit: unit, value: period.value)
    }
}
