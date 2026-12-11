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

/// App Store signing environment reported by `AppTransaction.environment`.
enum StoreKitAppEnvironment: String, Sendable, Equatable, Hashable {
    case production
    case sandbox
    case xcode
}

/// Verified app-level receipt metadata extracted from `AppTransaction.shared`.
struct StoreKitAppTransactionInfo: Sendable, Equatable {
    let originalPurchaseDate: Date
    let originalAppVersion: String
    /// App Store receipt environment; non-`.production` environments must not
    /// receive production-only privileges such as Sandbox grandfathering or
    /// placeholder trial anchor dates.
    let environment: StoreKitAppEnvironment

    /// `true` when the app receipt comes from Apple's Sandbox or Xcode
    /// StoreKit testing environment rather than App Store Production.
    var isSandbox: Bool { environment != .production }

    init(
        originalPurchaseDate: Date,
        originalAppVersion: String,
        isSandbox: Bool = false
    ) {
        self.originalPurchaseDate = originalPurchaseDate
        self.originalAppVersion = originalAppVersion
        self.environment = isSandbox ? .sandbox : .production
    }

    init(
        originalPurchaseDate: Date,
        originalAppVersion: String,
        environment: StoreKitAppEnvironment
    ) {
        self.originalPurchaseDate = originalPurchaseDate
        self.originalAppVersion = originalAppVersion
        self.environment = environment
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
    let currencyCode: String?
    let subscriptionPeriod: StoreKitProduct.SubscriptionPeriod?
    let introductoryOffer: StoreKitProduct.IntroductoryOffer?

    init(
        id: String,
        displayName: String,
        description: String,
        displayPrice: String,
        price: Decimal,
        currencyCode: String? = nil,
        subscriptionPeriod: StoreKitProduct.SubscriptionPeriod? = nil,
        introductoryOffer: StoreKitProduct.IntroductoryOffer? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.displayPrice = displayPrice
        self.price = price
        self.currencyCode = currencyCode
        self.subscriptionPeriod = subscriptionPeriod
        self.introductoryOffer = introductoryOffer
    }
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
    func isInBillingGracePeriod(for productIDs: Set<String>) async -> Bool
    func products(for ids: Set<String>) async throws -> [StoreKitProductMetadata]
    func purchase(productID: String) async throws -> StoreKitBackendPurchaseOutcome
    func sync() async throws
}

extension StoreKitBackend {
    func isInBillingGracePeriod(for productIDs: Set<String>) async -> Bool {
        false
    }
}

/// Production StoreKit 2 backend speaking directly to Apple's `StoreKit` APIs.
actor LiveStoreKitBackend: StoreKitBackend {
    private var cachedProducts: [String: Product] = [:]

    func currentEntitlements() async -> [StoreKitTransactionRecord] {
        var records: [StoreKitTransactionRecord] = []
        for await result in Transaction.currentEntitlements {
            records.append(Self.record(from: result))
        }
        return records
    }

    nonisolated func transactionUpdates() -> AsyncStream<StoreKitTransactionRecord> {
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
                environment: Self.environment(from: appTransaction.environment)
            )
        case .unverified:
            return nil
        }
    }

    func isInBillingGracePeriod(for productIDs: Set<String>) async -> Bool {
        guard !productIDs.isEmpty else { return false }
        let storeProducts: [Product]
        do {
            storeProducts = try await resolvedProducts(for: productIDs)
        } catch {
            return false
        }
        let groupIDs = Set(storeProducts.compactMap { $0.subscription?.subscriptionGroupID })
        for groupID in groupIDs {
            guard let statuses = try? await Product.SubscriptionInfo.status(for: groupID) else {
                continue
            }
            for status in statuses where status.state == .inGracePeriod {
                if case .verified(let transaction) = status.transaction,
                    productIDs.contains(transaction.productID),
                    transaction.revocationDate == nil
                {
                    return true
                }
            }
        }
        return false
    }

    func products(for ids: Set<String>) async throws -> [StoreKitProductMetadata] {
        guard !ids.isEmpty else { return [] }
        let storeProducts = try await resolvedProducts(for: ids)
        return storeProducts.map { product in
            let rawCode = product.priceFormatStyle.currencyCode
            let currencyCode = rawCode.isEmpty ? nil : rawCode
            return StoreKitProductMetadata(
                id: product.id,
                displayName: product.displayName,
                description: product.description,
                displayPrice: product.displayPrice,
                price: product.price,
                currencyCode: currencyCode,
                subscriptionPeriod: product.subscription.map {
                    Self.period(from: $0.subscriptionPeriod)
                },
                introductoryOffer: product.subscription?.introductoryOffer.map {
                    Self.introductoryOffer(from: $0)
                }
            )
        }
    }

    func purchase(productID: String) async throws -> StoreKitBackendPurchaseOutcome {
        let storeProducts = try await resolvedProducts(for: [productID])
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

    private func resolvedProducts(for ids: Set<String>) async throws -> [Product] {
        let missing = ids.filter { cachedProducts[$0] == nil }
        if !missing.isEmpty {
            let fetched = try await Product.products(for: missing)
            for product in fetched {
                cachedProducts[product.id] = product
            }
        }
        return ids.compactMap { cachedProducts[$0] }
    }

    private static func environment(
        from environment: StoreKit.AppStore.Environment
    ) -> StoreKitAppEnvironment {
        switch environment {
        case .production:
            .production
        case .sandbox:
            .sandbox
        case .xcode:
            .xcode
        default:
            .sandbox
        }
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

    private static func introductoryOffer(
        from offer: Product.SubscriptionOffer
    ) -> StoreKitProduct.IntroductoryOffer {
        let paymentMode: StoreKitProduct.IntroductoryOffer.PaymentMode =
            switch offer.paymentMode {
            case .freeTrial:
                .freeTrial
            case .payAsYouGo:
                .payAsYouGo
            case .payUpFront:
                .payUpFront
            default:
                .payAsYouGo
            }
        return StoreKitProduct.IntroductoryOffer(
            paymentMode: paymentMode,
            displayPrice: offer.displayPrice,
            price: offer.price,
            period: period(from: offer.period),
            periodCount: offer.periodCount
        )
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
