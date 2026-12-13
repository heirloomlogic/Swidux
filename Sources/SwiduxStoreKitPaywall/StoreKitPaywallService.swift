//
//  StoreKitPaywallService.swift
//  SwiduxStoreKitPaywall
//

import Foundation
import Swidux
public import SwiduxPaywall
import Synchronization
import os

#if canImport(UIKit) && !os(watchOS)
public import UIKit
#endif

/// Native StoreKit 2 ``/SwiduxPaywall/PaywallService`` with zero third-party
/// dependencies and zero bundled UI.
///
/// Supports one-time lifetime unlocks, auto-renewable subscriptions,
/// app-level free trials (anchored to Apple-signed `AppTransaction.shared` or
/// a ``/Swidux/SecureKeyValueStore``), native StoreKit introductory subscription
/// trials, and version-based grandfathering.
///
/// Wire it into ``/SwiduxPaywall/PaywallPlugin`` (ideally wrapped in
/// ``/SwiduxPaywall/ResilientPaywallService`` backed by
/// ``/Swidux/KeychainKeyValueStore``):
///
/// ```swift
/// let storeKit = StoreKitPaywallService {
///     Lifetime("com.example.app.lifetime")
///     Trial.days(14, anchor: .appTransaction(fallbackStore: keychain))
/// }
///
/// let paywallPlugin = PaywallPlugin<AppState, AppAction>(
///     state: \.paywall,
///     action: AppAction.paywall,
///     extractAction: { if case .paywall(let a) = $0 { return a }; return nil },
///     service: ResilientPaywallService(base: storeKit, store: keychain)
/// )
/// ```
///
/// Hold a reference to `storeKit` in your app's environment if your custom
/// SwiftUI paywall screen calls ``products()`` or `purchase(_:)`.
public actor StoreKitPaywallService: PaywallService {
    /// Active StoreKit paywall configuration.
    public nonisolated let configuration: StoreKitPaywallConfiguration

    private let backend: any StoreKitBackend
    private let mockConfiguration: StoreKitMockBehavior?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    private let logger: Logger

    private var continuations: [UUID: AsyncStream<EntitlementSnapshot>.Continuation] = [:]
    private var unseededContinuationIDs: Set<UUID> = []
    private var pendingRegistrations: Set<UUID> = []
    private var updatesTask: Task<Void, Never>?
    private var updatesTaskID: UUID?
    private var statusUpdatesTask: Task<Void, Never>?
    private var statusUpdatesTaskID: UUID?
    private var trialExpiryTask: Task<Void, Never>?
    private var trialExpiryTaskID: UUID?
    private var scheduledTrialContext: ScheduledTrialContext?
    private var lastBroadcast: EntitlementSnapshot?
    private var latestCommittedSnapshot: EntitlementSnapshot?
    private var evaluationGeneration: UInt64 = 0
    private var committedGeneration: UInt64 = 0
    private var syncEpoch: UInt64 = 0
    private var invalidationEpoch: UInt64 = 0
    private nonisolated let cacheClearEpoch = Mutex<UInt64>(0)
    private var appliedCacheClearEpoch: UInt64 = 0
    private struct InFlightPurchase: Sendable {
        let transaction: StoreKitTransactionRecord
        let recordedAt: Date
        let recordedMonotonic: ContinuousClock.Instant
    }

    private struct ObservedTrialClock: Sendable {
        var lastWallClock: Date
        var lastMonotonic: ContinuousClock.Instant
    }

    private struct ObservedSubscriptionClock: Sendable {
        var lastWallClock: Date
        var lastMonotonic: ContinuousClock.Instant
        var rolledBack: Bool = false
    }

    private struct ScheduledTrialContext: Equatable, Sendable {
        let expiresAt: Date
        let isNative: Bool
        let nativeTrialTransactionIDs: Set<UInt64>
    }

    private struct EvaluatedSnapshot: Sendable {
        let snapshot: EntitlementSnapshot
        let activeNativeTrialTransactionIDs: Set<UInt64>
        let invalidatedDuringEval: Bool
    }

    private static let inFlightPurchaseTTL: TimeInterval = 30
    private static let maxObservedSubscriptionClocks = 256

    private var highestObservedTrialClock: ObservedTrialClock?
    private var observedSubscriptionClocks: [UInt64: ObservedSubscriptionClock] = [:]
    private var activeNativeTrialTransactionIDs: Set<UInt64> = []
    private var inFlightPurchasedTransactions: [UInt64: InFlightPurchase] = [:]
    private var invalidatedPurchasedTransactionIDs: Set<UInt64> = []

    /// Number of tracked per-transaction clocks. Test hook.
    var observedSubscriptionClocksCount: Int { observedSubscriptionClocks.count }

    /// Creates a StoreKit 2 paywall service with an explicit configuration.
    ///
    /// - Parameters:
    ///   - configuration: Product, trial, and grandfathering rules.
    ///   - subsystem: Unified logging subsystem.
    ///   - category: Unified logging category.
    public init(
        configuration: StoreKitPaywallConfiguration,
        subsystem: String = "swidux",
        category: String = "StoreKitPaywall"
    ) {
        self.init(
            configuration: configuration,
            backend: LiveStoreKitBackend(),
            now: { Date() },
            subsystem: subsystem,
            category: category
        )
    }

    /// Creates a StoreKit 2 paywall service using the declarative configuration
    /// DSL.
    ///
    /// - Parameters:
    ///   - subsystem: Unified logging subsystem.
    ///   - category: Unified logging category.
    ///   - isolation: Caller actor isolation inherited so `configuration` runs
    ///     synchronously in the caller's isolation domain.
    ///   - configuration: Builder closure emitting ``StoreKitPaywallRule`` values.
    public init(
        subsystem: String = "swidux",
        category: String = "StoreKitPaywall",
        isolation: isolated (any Actor)? = #isolation,
        @StoreKitPaywallConfigurationBuilder configuration: () -> [any StoreKitPaywallRule]
    ) {
        self.init(
            configuration: StoreKitPaywallConfiguration(configuration),
            backend: LiveStoreKitBackend(),
            now: { Date() },
            subsystem: subsystem,
            category: category
        )
    }

    /// Creates a deterministic mock `StoreKitPaywallService` for tests and
    /// SwiftUI previews without contacting StoreKit or App Store Connect.
    ///
    /// - Parameters:
    ///   - configuration: Product, trial, and grandfathering rules exposed via ``configuration``.
    ///   - products: Preconfigured products returned by ``products()`` and ``product(for:)``.
    ///   - isPro: Whether the mock user holds an active pro subscription.
    ///   - hasPermanentLicense: Whether the mock user owns a permanent license.
    ///   - isInBillingGracePeriod: Whether the mock subscription is in a billing grace period.
    ///   - trial: Mock trial status reported in entitlement snapshots.
    /// - Returns: A configured mock ``StoreKitPaywallService``.
    public static func mock(
        configuration: StoreKitPaywallConfiguration = .init(),
        products: [StoreKitProduct] = [],
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none
    ) -> StoreKitPaywallService {
        let snapshot = EntitlementSnapshot(
            isPro: isPro || isInBillingGracePeriod,
            hasPermanentLicense: hasPermanentLicense,
            isInBillingGracePeriod: isInBillingGracePeriod,
            trial: trial,
            source: .live
        )
        let behavior = StoreKitMockBehavior(products: products, snapshot: snapshot)
        return StoreKitPaywallService(
            configuration: configuration,
            backend: MockStoreKitBackend(),
            mockBehavior: behavior
        )
    }

    init(
        configuration: StoreKitPaywallConfiguration,
        backend: any StoreKitBackend,
        mockBehavior: StoreKitMockBehavior? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await ContinuousClock().sleep(for: $0)
        },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        subsystem: String = "swidux",
        category: String = "StoreKitPaywall"
    ) {
        self.configuration = configuration
        self.backend = backend
        self.mockConfiguration = mockBehavior
        self.now = now
        self.sleep = sleep
        self.monotonicNow = monotonicNow
        self.logger = Logger(subsystem: subsystem, category: category)
        #if DEBUG
        if mockBehavior == nil {
            configuration.warnIfEmptyInDebug()
        }
        #endif
    }

    deinit {
        updatesTask?.cancel()
        statusUpdatesTask?.cancel()
        trialExpiryTask?.cancel()
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    /// Starts listening to `Transaction.updates` and
    /// `Product.SubscriptionInfo.Status.updates` eagerly, even before any
    /// ``customerInfoStream()`` subscriber attaches. Once started, listeners remain
    /// active for the lifetime of the service.
    public func startListening() {
        ensureListenersStarted()
    }

    var activeContinuationCount: Int {
        continuations.count
    }

    var hasScheduledTrialExpiryTask: Bool {
        trialExpiryTask != nil
    }

    var currentTrialExpiryTaskID: UUID? {
        trialExpiryTaskID
    }

    var hasLastBroadcast: Bool {
        lastBroadcast != nil
    }

    // MARK: - PaywallService

    /// Clears in-memory broadcast snapshots and pending purchase bookkeeping
    /// (for example on `.paywall(.reset)`).
    ///
    /// - Returns: `true`.
    @discardableResult
    public nonisolated func clearCache() -> Bool {
        cacheClearEpoch.withLock { $0 &+= 1 }
        return true
    }

    @discardableResult
    private func reconcileCacheClearIfNeeded() -> UInt64 {
        let epoch = cacheClearEpoch.withLock { $0 }
        guard epoch != appliedCacheClearEpoch else { return epoch }
        appliedCacheClearEpoch = epoch
        lastBroadcast = nil
        latestCommittedSnapshot = nil
        unseededContinuationIDs.removeAll()
        inFlightPurchasedTransactions.removeAll()
        activeNativeTrialTransactionIDs.removeAll()
        // Apple-assigned StoreKit `Transaction.id` values are globally unique
        // and immutable; preserve verified revocations/upgrades and observed
        // subscription clocks across `clearCache()` (matching
        // `highestObservedTrialClock`) so lagging `Transaction.currentEntitlements`
        // cannot resurrect them or reset rollback detection after `.reset`.
        trialExpiryTask?.cancel()
        trialExpiryTask = nil
        trialExpiryTaskID = nil
        scheduledTrialContext = nil
        committedGeneration = beginEvaluation()
        return epoch
    }

    /// Evaluates current StoreKit entitlements, grandfathering, and free-trial
    /// status.
    ///
    /// - Returns: The live ``/SwiduxPaywall/EntitlementSnapshot``.
    public func customerInfo() async throws -> EntitlementSnapshot {
        for _ in 0..<8 {
            try Task.checkCancellation()
            let startEpoch = reconcileCacheClearIfNeeded()
            let generation = beginEvaluation()
            let evaluated = try await evaluateSnapshot()
            try Task.checkCancellation()
            let endEpoch = reconcileCacheClearIfNeeded()
            if endEpoch != startEpoch || evaluated.invalidatedDuringEval {
                continue
            }
            let snapshot = evaluated.snapshot
            if generation >= committedGeneration {
                committedGeneration = generation
                latestCommittedSnapshot = snapshot
                activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                if lastBroadcast != nil || !continuations.isEmpty, snapshot != lastBroadcast {
                    broadcast(snapshot)
                } else {
                    deliverToUnseededContinuations(snapshot)
                    scheduleTrialExpiryIfNeeded(for: snapshot)
                }
                return snapshot
            }
            return latestCommittedSnapshot ?? lastBroadcast ?? snapshot
        }
        throw EntitlementReadError.superseded
    }

    /// Long-lived multicast stream that emits the current entitlement snapshot
    /// on registration, again whenever StoreKit delivers a transaction update,
    /// purchase, or restore that changes entitlement, and automatically when an
    /// active trial reaches its expiration timestamp while the app is open.
    ///
    /// - Returns: An `AsyncStream` of live entitlement snapshots.
    public nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            let registerTask = Task {
                await self.register(id, continuation)
            }
            continuation.onTermination = { [weak self] _ in
                registerTask.cancel()
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    /// Calls `AppStore.sync()`, re-evaluates current entitlements (including a
    /// fresh `AppTransaction.shared` read), broadcasts any change to stream
    /// subscribers, and returns the resulting snapshot.
    ///
    /// - Returns: The refreshed ``/SwiduxPaywall/EntitlementSnapshot``.
    public func restorePurchases() async throws -> EntitlementSnapshot {
        try Task.checkCancellation()
        _ = reconcileCacheClearIfNeeded()
        let preSyncTransactionIDs = Set(inFlightPurchasedTransactions.keys)
        try await backend.sync()
        try Task.checkCancellation()
        var postSyncEpoch = reconcileCacheClearIfNeeded()
        syncEpoch &+= 1
        for id in preSyncTransactionIDs {
            inFlightPurchasedTransactions.removeValue(forKey: id)
        }
        for _ in 0..<8 {
            try Task.checkCancellation()
            let generation = beginEvaluation()
            let evaluated = try await evaluateSnapshot()
            try Task.checkCancellation()
            let endEpoch = reconcileCacheClearIfNeeded()
            if endEpoch != postSyncEpoch || evaluated.invalidatedDuringEval {
                postSyncEpoch = endEpoch
                continue
            }
            let snapshot = evaluated.snapshot
            if generation >= committedGeneration {
                committedGeneration = generation
                latestCommittedSnapshot = snapshot
                activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                if lastBroadcast == nil || snapshot != lastBroadcast {
                    broadcast(snapshot)
                } else {
                    deliverToUnseededContinuations(snapshot)
                    scheduleTrialExpiryIfNeeded(for: snapshot)
                }
                return snapshot
            }
            return latestCommittedSnapshot ?? lastBroadcast ?? snapshot
        }
        throw EntitlementReadError.superseded
    }

    // MARK: - Products & Purchases (Zero UI)

    /// Loads StoreKit product metadata for all configured subscription and
    /// lifetime product identifiers, sorted by price ascending then identifier.
    ///
    /// - Returns: Loaded ``StoreKitProduct`` values for configured products.
    public func products() async throws -> [StoreKitProduct] {
        if let mockConfiguration {
            return mockConfiguration.products.sorted { lhs, rhs in
                if lhs.price != rhs.price { return lhs.price < rhs.price }
                return lhs.id < rhs.id
            }
        }
        let ids = configuration.allProductIDs
        guard !ids.isEmpty else { return [] }
        let metadata = try await backend.products(for: ids)
        return metadata.compactMap { item -> StoreKitProduct? in
            let kind: StoreKitProduct.Kind
            if configuration.lifetimeProductIDs.contains(item.id) {
                kind = .lifetime
            } else if configuration.subscriptionProductIDs.contains(item.id) {
                kind = .subscription
            } else {
                return nil
            }
            #if DEBUG
            warnIfUnexpectedProductType(item, configuredKind: kind)
            #endif
            return StoreKitProduct(
                id: item.id,
                displayName: item.displayName,
                description: item.description,
                displayPrice: item.displayPrice,
                price: item.price,
                kind: kind,
                currencyCode: item.currencyCode,
                subscriptionPeriod: item.subscriptionPeriod,
                introductoryOffer: item.introductoryOffer,
                isEligibleForIntroductoryOffer: item.isEligibleForIntroductoryOffer
            )
        }
        .sorted { lhs, rhs in
            if lhs.price != rhs.price { return lhs.price < rhs.price }
            return lhs.id < rhs.id
        }
    }

    /// Loads StoreKit product metadata for a single configured product
    /// identifier.
    ///
    /// - Parameter productID: A product identifier listed in ``configuration``.
    /// - Returns: The matching ``StoreKitProduct``.
    /// - Throws: ``StoreKitPaywallError/unconfiguredProduct(_:)`` if
    ///   `productID` is not in ``configuration``, or
    ///   ``StoreKitPaywallError/productNotFound(_:)`` if StoreKit returned no
    ///   product for it.
    public func product(for productID: String) async throws -> StoreKitProduct {
        if let mockConfiguration {
            try validateMockProductID(productID, mock: mockConfiguration)
            guard let found = mockConfiguration.products.first(where: { $0.id == productID }) else {
                throw StoreKitPaywallError.productNotFound(productID)
            }
            return found
        }
        guard configuration.allProductIDs.contains(productID) else {
            throw StoreKitPaywallError.unconfiguredProduct(productID)
        }
        let metadata = try await backend.products(for: [productID])
        guard let item = metadata.first(where: { $0.id == productID }) else {
            throw StoreKitPaywallError.productNotFound(productID)
        }
        let kind: StoreKitProduct.Kind =
            configuration.lifetimeProductIDs.contains(productID) ? .lifetime : .subscription
        #if DEBUG
        warnIfUnexpectedProductType(item, configuredKind: kind)
        #endif
        return StoreKitProduct(
            id: item.id,
            displayName: item.displayName,
            description: item.description,
            displayPrice: item.displayPrice,
            price: item.price,
            kind: kind,
            currencyCode: item.currencyCode,
            subscriptionPeriod: item.subscriptionPeriod,
            introductoryOffer: item.introductoryOffer,
            isEligibleForIntroductoryOffer: item.isEligibleForIntroductoryOffer
        )
    }

    /// Initiates a StoreKit purchase for a configured product identifier.
    ///
    /// On a verified purchase, finishes the transaction, re-evaluates
    /// entitlements, broadcasts the updated snapshot to `customerInfoStream()`,
    /// and returns `.purchased(snapshot)`. Unverified transactions are never
    /// finished and throw ``StoreKitPaywallError/unverifiedTransaction(productID:reason:)``.
    ///
    /// - Parameter productID: A product identifier listed in ``configuration``.
    /// - Returns: The purchase outcome (`.purchased`, `.pending`, or `.userCancelled`).
    /// - Throws: ``StoreKitPaywallError`` or an underlying StoreKit error if
    ///   the purchase cannot be completed or verified.
    @available(visionOS, unavailable, message: "Use purchase(_:confirmIn:) on visionOS.")
    public func purchase(_ productID: String) async throws -> StoreKitPurchaseResult {
        #if os(visionOS)
        fatalError("Use purchase(_:confirmIn:) on visionOS.")
        #else
        if let mockConfiguration {
            try validateMockProductID(productID, mock: mockConfiguration)
            broadcast(mockConfiguration.snapshot)
            return .purchased(mockConfiguration.snapshot)
        }
        guard configuration.allProductIDs.contains(productID) else {
            throw StoreKitPaywallError.unconfiguredProduct(productID)
        }
        let purchaseEpoch = reconcileCacheClearIfNeeded()
        let outcome = try await backend.purchase(productID: productID)
        return try await completePurchase(
            productID: productID,
            outcome: outcome,
            purchaseEpoch: purchaseEpoch
        )
        #endif
    }

    /// Initiates a StoreKit purchase for a previously fetched
    /// ``StoreKitProduct``.
    ///
    /// - Parameter product: The product to purchase.
    /// - Returns: The purchase outcome.
    /// - Throws: ``StoreKitPaywallError`` or an underlying StoreKit error if
    ///   the purchase cannot be completed or verified.
    @available(visionOS, unavailable, message: "Use purchase(_:confirmIn:) on visionOS.")
    public func purchase(_ product: StoreKitProduct) async throws -> StoreKitPurchaseResult {
        try await purchase(product.id)
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Initiates a StoreKit purchase confirmed in the specified `UIScene`.
    ///
    /// Required on visionOS and preferred in multi-window iOS/iPadOS/Mac Catalyst
    /// scenes so StoreKit anchors the payment sheet to `scene`.
    ///
    /// - Parameters:
    ///   - productID: A product identifier listed in ``configuration``.
    ///   - scene: Scene confirming the purchase sheet.
    /// - Returns: The purchase outcome (`.purchased`, `.pending`, or `.userCancelled`).
    /// - Throws: ``StoreKitPaywallError`` or an underlying StoreKit error if
    ///   the purchase cannot be completed or verified.
    public func purchase(
        _ productID: String,
        confirmIn scene: UIScene
    ) async throws -> StoreKitPurchaseResult {
        if let mockConfiguration {
            try validateMockProductID(productID, mock: mockConfiguration)
            broadcast(mockConfiguration.snapshot)
            return .purchased(mockConfiguration.snapshot)
        }
        guard configuration.allProductIDs.contains(productID) else {
            throw StoreKitPaywallError.unconfiguredProduct(productID)
        }
        let purchaseEpoch = reconcileCacheClearIfNeeded()
        let outcome = try await backend.purchase(productID: productID, confirmIn: scene)
        return try await completePurchase(
            productID: productID,
            outcome: outcome,
            purchaseEpoch: purchaseEpoch
        )
    }

    /// Initiates a StoreKit purchase for a previously fetched ``StoreKitProduct``
    /// confirmed in the specified `UIScene`.
    ///
    /// - Parameters:
    ///   - product: The product to purchase.
    ///   - scene: Scene confirming the purchase sheet.
    /// - Returns: The purchase outcome.
    /// - Throws: ``StoreKitPaywallError`` or an underlying StoreKit error if
    ///   the purchase cannot be completed or verified.
    public func purchase(
        _ product: StoreKitProduct,
        confirmIn scene: UIScene
    ) async throws -> StoreKitPurchaseResult {
        try await purchase(product.id, confirmIn: scene)
    }
    #endif

    private func completePurchase(
        productID: String,
        outcome: StoreKitBackendPurchaseOutcome,
        purchaseEpoch: UInt64
    ) async throws -> StoreKitPurchaseResult {
        switch outcome {
        case .success(let transaction):
            guard transaction.isVerified else {
                let reason = transaction.verificationFailureReason ?? "Unverified JWS signature."
                logger.warning(
                    "Rejected unverified purchase for \(productID, privacy: .public): \(reason)"
                )
                throw StoreKitPaywallError.unverifiedTransaction(
                    productID: productID,
                    reason: reason
                )
            }
            await transaction.finish()
            let postFinishEpoch = reconcileCacheClearIfNeeded()
            let currentTime = now()
            let currentMonotonic = monotonicNow()
            let alreadyInvalidated = invalidatedPurchasedTransactionIDs.contains(transaction.id)
            let shouldPreserveInFlight = postFinishEpoch == purchaseEpoch && !alreadyInvalidated
            if shouldPreserveInFlight {
                inFlightPurchasedTransactions[transaction.id] = InFlightPurchase(
                    transaction: transaction,
                    recordedAt: currentTime,
                    recordedMonotonic: currentMonotonic
                )
            }
            for attempt in 0..<8 {
                try Task.checkCancellation()
                let startEpoch = reconcileCacheClearIfNeeded()
                let generation = beginEvaluation()
                let included =
                    (attempt == 0 && startEpoch == purchaseEpoch && shouldPreserveInFlight
                        && !invalidatedPurchasedTransactionIDs.contains(transaction.id))
                    ? transaction : nil
                let evaluated = try await evaluateSnapshot(including: included)
                try Task.checkCancellation()
                let endEpoch = reconcileCacheClearIfNeeded()
                if endEpoch != startEpoch || evaluated.invalidatedDuringEval {
                    continue
                }
                let snapshot = evaluated.snapshot
                if generation >= committedGeneration {
                    committedGeneration = generation
                    latestCommittedSnapshot = snapshot
                    activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                    broadcast(snapshot)
                }
                return .purchased(snapshot)
            }
            throw EntitlementReadError.superseded
        case .pending:
            return .pending
        case .userCancelled:
            return .userCancelled
        case .unknown:
            throw StoreKitPaywallError.unknownPurchaseResult
        }
    }

    // MARK: - Stream lifecycle

    private func register(
        _ id: UUID,
        _ continuation: AsyncStream<EntitlementSnapshot>.Continuation
    ) async {
        guard !Task.isCancelled else { return }
        _ = reconcileCacheClearIfNeeded()
        pendingRegistrations.insert(id)
        ensureListenersStarted()
        while !Task.isCancelled {
            let startEpoch = appliedCacheClearEpoch
            let generation = beginEvaluation()
            let evaluated: EvaluatedSnapshot
            do {
                evaluated = try await evaluateSnapshot()
            } catch {
                let endEpoch = reconcileCacheClearIfNeeded()
                if endEpoch != startEpoch {
                    continue
                }
                logger.warning(
                    "Initial entitlement evaluation failed on customerInfoStream(): \(error.localizedDescription)"
                )
                guard !Task.isCancelled, pendingRegistrations.remove(id) != nil else { return }
                continuations[id] = continuation
                if generation < committedGeneration,
                    let newer = latestCommittedSnapshot
                {
                    if lastBroadcast == nil || newer != lastBroadcast {
                        broadcast(newer)
                    } else {
                        continuation.yield(newer)
                        deliverToUnseededContinuations(newer)
                        scheduleTrialExpiryIfNeeded(for: newer)
                    }
                } else {
                    unseededContinuationIDs.insert(id)
                }
                return
            }
            let endEpoch = reconcileCacheClearIfNeeded()
            if endEpoch != startEpoch || evaluated.invalidatedDuringEval {
                continue
            }
            let snapshot = evaluated.snapshot
            guard !Task.isCancelled, pendingRegistrations.remove(id) != nil else { return }
            continuations[id] = continuation
            let current: EntitlementSnapshot
            if generation >= committedGeneration {
                committedGeneration = generation
                latestCommittedSnapshot = snapshot
                activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                current = snapshot
            } else {
                current = latestCommittedSnapshot ?? lastBroadcast ?? snapshot
            }
            if lastBroadcast == nil || current != lastBroadcast {
                broadcast(current)
            } else {
                continuation.yield(current)
                deliverToUnseededContinuations(current)
                scheduleTrialExpiryIfNeeded(for: current)
            }
            return
        }
    }

    private func removeContinuation(_ id: UUID) {
        pendingRegistrations.remove(id)
        continuations[id] = nil
        unseededContinuationIDs.remove(id)
        if continuations.isEmpty && pendingRegistrations.isEmpty {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            trialExpiryTaskID = nil
            scheduledTrialContext = nil
        }
    }

    private func ensureListenersStarted() {
        if updatesTask == nil {
            let taskID = UUID()
            updatesTaskID = taskID
            let updates = backend.transactionUpdates()
            updatesTask = Task { [weak self] in
                for await transaction in updates {
                    if Task.isCancelled { break }
                    guard let self else { break }
                    await self.handleTransactionUpdate(transaction)
                }
                await self?.clearUpdatesTask(id: taskID)
            }
        }
        if statusUpdatesTask == nil, !configuration.subscriptionProductIDs.isEmpty {
            let taskID = UUID()
            statusUpdatesTaskID = taskID
            let statusUpdates = backend.subscriptionStatusUpdates()
            statusUpdatesTask = Task { [weak self] in
                for await _ in statusUpdates {
                    if Task.isCancelled { break }
                    guard let self else { break }
                    await self.handleSubscriptionStatusUpdate()
                }
                await self?.clearStatusUpdatesTask(id: taskID)
            }
        }
    }

    private func clearUpdatesTask(id: UUID) {
        guard updatesTaskID == id else { return }
        updatesTask = nil
        updatesTaskID = nil
    }

    private func clearStatusUpdatesTask(id: UUID) {
        guard statusUpdatesTaskID == id else { return }
        statusUpdatesTask = nil
        statusUpdatesTaskID = nil
    }

    private func recordInvalidatedTransactionID(_ id: UInt64) {
        observedSubscriptionClocks.removeValue(forKey: id)
        if invalidatedPurchasedTransactionIDs.insert(id).inserted {
            invalidationEpoch &+= 1
        }
    }

    private func handleTransactionUpdate(_ transaction: StoreKitTransactionRecord) async {
        guard configuration.allProductIDs.contains(transaction.productID) else { return }
        guard transaction.isVerified else {
            let reason = transaction.verificationFailureReason ?? "Unverified JWS signature."
            logger.warning(
                "Ignored unverified transaction update for \(transaction.productID, privacy: .public): \(reason)"
            )
            return
        }
        _ = reconcileCacheClearIfNeeded()
        if transaction.revocationDate != nil || transaction.isUpgraded {
            recordInvalidatedTransactionID(transaction.id)
            inFlightPurchasedTransactions.removeValue(forKey: transaction.id)
        }
        // Finish verified transactions for configured products — including
        // revocations — so StoreKit stops redelivering them on every launch.
        await transaction.finish()
        for _ in 0..<8 {
            guard !Task.isCancelled else { return }
            let startEpoch = reconcileCacheClearIfNeeded()
            let generation = beginEvaluation()
            do {
                let evaluated = try await evaluateSnapshot()
                let endEpoch = reconcileCacheClearIfNeeded()
                guard endEpoch == startEpoch else { return }
                if evaluated.invalidatedDuringEval { continue }
                guard generation >= committedGeneration else { return }
                let snapshot = evaluated.snapshot
                committedGeneration = generation
                latestCommittedSnapshot = snapshot
                activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                if snapshot != lastBroadcast {
                    broadcast(snapshot)
                } else {
                    deliverToUnseededContinuations(snapshot)
                    scheduleTrialExpiryIfNeeded(for: snapshot)
                }
                return
            } catch {
                logger.warning(
                    "Entitlement evaluation failed after transaction update: \(error.localizedDescription)"
                )
                return
            }
        }
    }

    private func handleSubscriptionStatusUpdate() async {
        for _ in 0..<8 {
            guard !Task.isCancelled else { return }
            let startEpoch = reconcileCacheClearIfNeeded()
            let generation = beginEvaluation()
            do {
                let evaluated = try await evaluateSnapshot()
                let endEpoch = reconcileCacheClearIfNeeded()
                guard endEpoch == startEpoch else { return }
                if evaluated.invalidatedDuringEval { continue }
                guard generation >= committedGeneration else { return }
                let snapshot = evaluated.snapshot
                committedGeneration = generation
                latestCommittedSnapshot = snapshot
                activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                if snapshot != lastBroadcast {
                    broadcast(snapshot)
                } else {
                    deliverToUnseededContinuations(snapshot)
                    scheduleTrialExpiryIfNeeded(for: snapshot)
                }
                return
            } catch {
                logger.warning(
                    "Entitlement evaluation failed after subscription status update: \(error.localizedDescription)"
                )
                return
            }
        }
    }

    private func broadcast(_ snapshot: EntitlementSnapshot) {
        latestCommittedSnapshot = snapshot
        lastBroadcast = snapshot
        unseededContinuationIDs.removeAll()
        for continuation in continuations.values {
            continuation.yield(snapshot)
        }
        scheduleTrialExpiryIfNeeded(for: snapshot)
    }

    private func deliverToUnseededContinuations(_ snapshot: EntitlementSnapshot) {
        guard !unseededContinuationIDs.isEmpty else { return }
        let ids = unseededContinuationIDs
        unseededContinuationIDs.removeAll()
        for id in ids {
            continuations[id]?.yield(snapshot)
        }
    }

    private func scheduleTrialExpiryIfNeeded(for snapshot: EntitlementSnapshot) {
        guard mockConfiguration == nil,
            !continuations.isEmpty,
            case .active(_, let expiresAt) = snapshot.trial
        else {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            trialExpiryTaskID = nil
            scheduledTrialContext = nil
            return
        }

        let trackedNativeTrialIDs = snapshot.isPro ? activeNativeTrialTransactionIDs : []
        let context = ScheduledTrialContext(
            expiresAt: expiresAt,
            isNative: snapshot.isPro,
            nativeTrialTransactionIDs: trackedNativeTrialIDs
        )
        if scheduledTrialContext == context, trialExpiryTask != nil {
            return
        }

        trialExpiryTask?.cancel()
        trialExpiryTask = nil
        trialExpiryTaskID = nil
        scheduledTrialContext = context

        let taskID = UUID()
        trialExpiryTaskID = taskID
        let currentWall = now()
        let currentMonotonic = monotonicNow()
        let initialWallClock: Date
        if !snapshot.isPro {
            initialWallClock =
                currentObservedTrialFloor(at: currentMonotonic).map { max($0, currentWall) }
                ?? currentWall
        } else {
            let winningFloors = trackedNativeTrialIDs.compactMap { txID -> Date? in
                guard let entry = observedSubscriptionClocks[txID] else { return nil }
                let elapsed = max(0, entry.lastMonotonic.duration(to: currentMonotonic).timeInterval)
                return max(currentWall, entry.lastWallClock.addingTimeInterval(elapsed))
            }
            initialWallClock = winningFloors.min() ?? currentWall
        }
        let now = self.now
        let sleep = self.sleep
        let monotonicNow = self.monotonicNow
        let rollbackTolerance = configuration.trial?.clockSkewToleranceInterval ?? 60
        trialExpiryTask = Task { [weak self] in
            // Sleep in bounded chunks (at most 24 hours per iteration) so
            // distant expiry dates never overflow `Duration` and wall-clock
            // changes are observed cleanly.
            let maxChunkSeconds: TimeInterval = 86_400
            var lastWallClock = initialWallClock
            var lastReportedWallClock = initialWallClock
            var remainingBudget = expiresAt.timeIntervalSince(initialWallClock)
            var detectedRollback = false
            while !Task.isCancelled {
                let current = now()
                if current < lastWallClock.addingTimeInterval(-rollbackTolerance) {
                    detectedRollback = true
                    break
                }
                lastWallClock = max(lastWallClock, current)
                if lastWallClock > lastReportedWallClock, let self {
                    lastReportedWallClock = lastWallClock
                    await self.recordObservedTrialClock(
                        lastWallClock,
                        expectedTaskID: taskID,
                        nativeTrialTransactionIDs: trackedNativeTrialIDs
                    )
                    guard !Task.isCancelled else { return }
                }
                let remaining = min(expiresAt.timeIntervalSince(lastWallClock), remainingBudget)
                guard remaining > 0 else { break }
                let sleepSeconds = min(remaining, maxChunkSeconds)
                let monotonicStart = monotonicNow()
                do {
                    try await sleep(.seconds(sleepSeconds))
                } catch {
                    return
                }
                let elapsed = max(0, monotonicStart.duration(to: monotonicNow()).timeInterval)
                remainingBudget -= elapsed
                if elapsed > 0 {
                    lastWallClock = lastWallClock.addingTimeInterval(elapsed)
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.refreshAfterTrialExpiry(
                taskID: taskID,
                observedWallClock: lastWallClock,
                nativeTrialTransactionIDs: trackedNativeTrialIDs,
                detectedRollback: detectedRollback
            )
        }
    }

    private func currentObservedTrialFloor(at monotonic: ContinuousClock.Instant) -> Date? {
        guard let prev = highestObservedTrialClock else { return nil }
        let elapsed = max(0, prev.lastMonotonic.duration(to: monotonic).timeInterval)
        return prev.lastWallClock.addingTimeInterval(elapsed)
    }

    private func advanceObservedTrialClock(
        to observed: Date,
        at monotonic: ContinuousClock.Instant
    ) -> Date {
        if let prev = highestObservedTrialClock, monotonic < prev.lastMonotonic {
            let advanced = max(prev.lastWallClock, observed)
            highestObservedTrialClock = ObservedTrialClock(
                lastWallClock: advanced,
                lastMonotonic: prev.lastMonotonic
            )
            return advanced
        }
        let floor = currentObservedTrialFloor(at: monotonic)
        let advanced = floor.map { max($0, observed) } ?? observed
        highestObservedTrialClock = ObservedTrialClock(
            lastWallClock: advanced,
            lastMonotonic: monotonic
        )
        return advanced
    }

    private func trialAnchorStore(for trialConfig: Trial) -> any SecureKeyValueStore {
        switch trialConfig.anchor.storage {
        case .appTransaction(let fallbackStore):
            fallbackStore
        case .keyValueStore(let store):
            store
        }
    }

    private func persistObservedTrialClockIfNeeded(
        _ observed: Date,
        throttled: Bool,
        rollbackWallClock: Date? = nil
    ) {
        guard let trialConfig = configuration.trial else { return }
        let anchorStore = trialAnchorStore(for: trialConfig)
        let writeInterval = min(30, max(1, trialConfig.clockSkewToleranceInterval / 2))
        switch anchorStore.lookup(.storeKitTrialLastSeenDate) {
        case .found(let persistedLastSeen):
            guard observed > persistedLastSeen else { return }
            let unsealedRollback =
                rollbackWallClock.map {
                    $0 >= persistedLastSeen.addingTimeInterval(-trialConfig.clockSkewToleranceInterval)
                } ?? false
            if !throttled
                || unsealedRollback
                || observed.timeIntervalSince(persistedLastSeen) >= writeInterval
            {
                _ = anchorStore.setValue(observed, for: .storeKitTrialLastSeenDate)
            }
        case .missing:
            _ = anchorStore.setValue(observed, for: .storeKitTrialLastSeenDate)
        case .unreadable, .undecodable:
            break
        }
    }

    private func recordObservedTrialClock(
        _ observed: Date,
        throttled: Bool = true,
        expectedTaskID: UUID? = nil,
        nativeTrialTransactionIDs: Set<UInt64> = [],
        detectedRollback: Bool = false
    ) {
        _ = reconcileCacheClearIfNeeded()
        if let expectedTaskID {
            guard !Task.isCancelled, trialExpiryTaskID == expectedTaskID else { return }
        }
        let currentMonotonic = monotonicNow()
        let advancedTrialClock = advanceObservedTrialClock(to: observed, at: currentMonotonic)
        if !nativeTrialTransactionIDs.isEmpty {
            for txID in nativeTrialTransactionIDs {
                if let prev = observedSubscriptionClocks[txID] {
                    let elapsed = max(0, prev.lastMonotonic.duration(to: currentMonotonic).timeInterval)
                    let monotonicFloor = prev.lastWallClock.addingTimeInterval(elapsed)
                    observedSubscriptionClocks[txID] = ObservedSubscriptionClock(
                        lastWallClock: max(monotonicFloor, observed),
                        lastMonotonic: max(prev.lastMonotonic, currentMonotonic),
                        rolledBack: prev.rolledBack || detectedRollback
                    )
                } else {
                    observedSubscriptionClocks[txID] = ObservedSubscriptionClock(
                        lastWallClock: observed,
                        lastMonotonic: currentMonotonic,
                        rolledBack: detectedRollback
                    )
                }
            }
        }
        persistObservedTrialClockIfNeeded(advancedTrialClock, throttled: throttled)
    }

    func refreshAfterTrialExpiry(
        taskID: UUID,
        observedWallClock: Date? = nil,
        nativeTrialTransactionIDs: Set<UInt64> = [],
        detectedRollback: Bool = false,
        retryAttempt: Int = 0
    ) async {
        _ = reconcileCacheClearIfNeeded()
        guard trialExpiryTaskID == taskID else { return }
        trialExpiryTask = nil
        trialExpiryTaskID = nil
        scheduledTrialContext = nil
        if observedWallClock != nil || detectedRollback {
            recordObservedTrialClock(
                observedWallClock ?? now(),
                throttled: false,
                nativeTrialTransactionIDs: nativeTrialTransactionIDs,
                detectedRollback: detectedRollback
            )
        }
        guard !continuations.isEmpty else { return }
        for _ in 0..<8 {
            guard !Task.isCancelled else { return }
            let startEpoch = reconcileCacheClearIfNeeded()
            let generation = beginEvaluation()
            do {
                let evaluated = try await evaluateSnapshot()
                let endEpoch = reconcileCacheClearIfNeeded()
                guard endEpoch == startEpoch else { return }
                if evaluated.invalidatedDuringEval { continue }
                guard generation >= committedGeneration else { return }
                let snapshot = evaluated.snapshot
                committedGeneration = generation
                latestCommittedSnapshot = snapshot
                activeNativeTrialTransactionIDs = evaluated.activeNativeTrialTransactionIDs
                if snapshot != lastBroadcast {
                    broadcast(snapshot)
                } else {
                    deliverToUnseededContinuations(snapshot)
                    scheduleTrialExpiryIfNeeded(for: snapshot)
                }
                return
            } catch {
                logger.warning(
                    "Entitlement evaluation failed on trial expiry: \(error.localizedDescription)"
                )
                guard !Task.isCancelled,
                    reconcileCacheClearIfNeeded() == startEpoch,
                    !continuations.isEmpty,
                    trialExpiryTaskID == nil,
                    generation >= committedGeneration
                else {
                    return
                }
                let delaySeconds = min(60.0, 5.0 * pow(2.0, Double(min(retryAttempt, 4))))
                let retryTaskID = UUID()
                let sleep = self.sleep
                let nextAttempt = retryAttempt + 1
                trialExpiryTaskID = retryTaskID
                trialExpiryTask = Task { [weak self] in
                    do {
                        try await sleep(.seconds(delaySeconds))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, let self else { return }
                    await self.refreshAfterTrialExpiry(taskID: retryTaskID, retryAttempt: nextAttempt)
                }
                return
            }
        }
    }

    private func beginEvaluation() -> UInt64 {
        evaluationGeneration += 1
        return evaluationGeneration
    }

    // MARK: - Entitlement & Trial evaluation

    /// Advances or initializes per-subscription monotonic wall-clock tracking
    /// for `record` and reports whether a rollback beyond tolerance occurred.
    private func observeSubscriptionClock(
        for record: StoreKitTransactionRecord,
        wallClock: Date,
        monotonic: ContinuousClock.Instant,
        persistedHighWater: Date? = nil
    ) -> (effectiveTime: Date, rolledBack: Bool) {
        let rollbackTolerance = configuration.trial?.clockSkewToleranceInterval ?? 60
        let updated: ObservedSubscriptionClock
        if let prev = observedSubscriptionClocks[record.id] {
            let elapsed = max(0, prev.lastMonotonic.duration(to: monotonic).timeInterval)
            let monotonicFloor = prev.lastWallClock.addingTimeInterval(elapsed)
            let floor = persistedHighWater.map { max(monotonicFloor, $0) } ?? monotonicFloor
            let effectiveTime = max(wallClock, floor)
            let detectedRollback =
                prev.rolledBack
                || wallClock < floor.addingTimeInterval(-rollbackTolerance)
                || wallClock < record.purchaseDate.addingTimeInterval(-rollbackTolerance)
            updated = ObservedSubscriptionClock(
                lastWallClock: effectiveTime,
                lastMonotonic: max(prev.lastMonotonic, monotonic),
                rolledBack: detectedRollback
            )
        } else {
            let baseline = persistedHighWater.map { max(record.purchaseDate, $0) } ?? record.purchaseDate
            let detectedRollback = wallClock < baseline.addingTimeInterval(-rollbackTolerance)
            let effectiveTime = max(wallClock, baseline)
            updated = ObservedSubscriptionClock(
                lastWallClock: effectiveTime,
                lastMonotonic: monotonic,
                rolledBack: detectedRollback
            )
        }
        observedSubscriptionClocks[record.id] = updated
        return (updated.lastWallClock, updated.rolledBack)
    }

    private func pruneObservedSubscriptionClocks(preserving protectedIDs: Set<UInt64>) {
        guard observedSubscriptionClocks.count > Self.maxObservedSubscriptionClocks else { return }
        let excess = observedSubscriptionClocks.count - Self.maxObservedSubscriptionClocks
        let evictable =
            observedSubscriptionClocks
            .filter { !protectedIDs.contains($0.key) }
            .sorted { $0.value.lastMonotonic < $1.value.lastMonotonic }
        for (id, _) in evictable.prefix(excess) {
            observedSubscriptionClocks.removeValue(forKey: id)
        }
    }

    private func evaluateSnapshot(
        including justPurchased: StoreKitTransactionRecord? = nil
    ) async throws -> EvaluatedSnapshot {
        if let mockConfiguration {
            return EvaluatedSnapshot(
                snapshot: mockConfiguration.snapshot,
                activeNativeTrialTransactionIDs: [],
                invalidatedDuringEval: false
            )
        }
        let currentTime = now()
        let initialMonotonic = monotonicNow()
        let startEpoch = reconcileCacheClearIfNeeded()
        let startSyncEpoch = syncEpoch
        pruneInFlightPurchases(at: currentTime, monotonic: initialMonotonic, liveRecords: [])
        let preAwaitPending = Array(inFlightPurchasedTransactions.values)
        var records = await backend.currentEntitlements()
        let endEpoch = reconcileCacheClearIfNeeded()
        guard endEpoch == startEpoch else {
            return EvaluatedSnapshot(
                snapshot: EntitlementSnapshot(),
                activeNativeTrialTransactionIDs: [],
                invalidatedDuringEval: false
            )
        }
        let postFetchTime = max(currentTime, now())
        let currentMonotonic = monotonicNow()
        for record in records where record.isVerified {
            if record.revocationDate != nil || record.isUpgraded {
                recordInvalidatedTransactionID(record.id)
            }
            inFlightPurchasedTransactions.removeValue(forKey: record.id)
        }
        let evaluatedInvalidationEpoch = invalidationEpoch
        let liveRecords = records
        let liveCount = liveRecords.count
        pruneInFlightPurchases(at: postFetchTime, monotonic: currentMonotonic, liveRecords: liveRecords)
        var seenIDs = Set(records.lazy.filter(\.isVerified).map(\.id))
        if let justPurchased,
            !invalidatedPurchasedTransactionIDs.contains(justPurchased.id),
            justPurchased.revocationDate == nil,
            !justPurchased.isUpgraded,
            justPurchased.expirationDate.map({ $0 > postFetchTime }) ?? true,
            !isSupersededByLiveRecords(justPurchased, at: postFetchTime, liveRecords: liveRecords),
            seenIDs.insert(justPurchased.id).inserted
        {
            records.append(justPurchased)
        }
        for entry in inFlightPurchasedTransactions.values
        where isInFlightValid(entry, at: postFetchTime, monotonic: currentMonotonic, liveRecords: liveRecords)
            && seenIDs.insert(entry.transaction.id).inserted
        {
            records.append(entry.transaction)
        }
        if syncEpoch == startSyncEpoch {
            for entry in preAwaitPending
            where isInFlightValid(entry, at: postFetchTime, monotonic: currentMonotonic, liveRecords: liveRecords)
                && seenIDs.insert(entry.transaction.id).inserted
            {
                records.append(entry.transaction)
            }
        }

        var isPro = false
        var hasPermanentLicense = false
        var isInBillingGracePeriod = false
        var hasPaidSubscription = false
        var expiredGroupEffectiveTimes: [String: Date] = [:]
        var maxObservedSubscriptionTime: Date?
        let rollbackTolerance = configuration.trial?.clockSkewToleranceInterval ?? 60
        var persistedTrialHighWater: Date??
        var currentSubscriptionRollback = false
        var crossedNativeTrialExpiry = false
        var nativeSubTrial: (startedAt: Date, expiresAt: Date)?
        var activeNativeTrialIDs: Set<UInt64> = []

        for (index, record) in records.enumerated() {
            let isLiveRecord = index < liveCount
            guard record.isVerified else {
                logger.warning(
                    "Ignored unverified entitlement for \(record.productID, privacy: .public)"
                )
                continue
            }
            guard record.revocationDate == nil,
                !record.isUpgraded,
                !invalidatedPurchasedTransactionIDs.contains(record.id)
            else { continue }
            if !configuration.lifetimeProductIDs.contains(record.productID),
                configuration.subscriptionProductIDs.contains(record.productID),
                record.productType == nil || record.productType == .autoRenewable,
                let expiration = record.expirationDate
            {
                let persistedHighWater: Date?
                if record.isIntroductoryFreeTrial {
                    if let cached = persistedTrialHighWater {
                        persistedHighWater = cached
                    } else if let trialConfig = configuration.trial {
                        let loaded: Date? =
                            if case .found(let date) = trialAnchorStore(for: trialConfig).lookup(
                                .storeKitTrialLastSeenDate
                            ) {
                                date
                            } else {
                                nil
                            }
                        persistedTrialHighWater = .some(loaded)
                        persistedHighWater = loaded
                    } else {
                        persistedTrialHighWater = .some(nil)
                        persistedHighWater = nil
                    }
                } else {
                    persistedHighWater = nil
                }
                let (effectiveTime, rolledBack) = observeSubscriptionClock(
                    for: record,
                    wallClock: postFetchTime,
                    monotonic: currentMonotonic,
                    persistedHighWater: persistedHighWater
                )
                if postFetchTime < effectiveTime.addingTimeInterval(-rollbackTolerance)
                    || postFetchTime < record.purchaseDate.addingTimeInterval(-rollbackTolerance)
                {
                    currentSubscriptionRollback = true
                }
                maxObservedSubscriptionTime =
                    maxObservedSubscriptionTime.map { max($0, effectiveTime) } ?? effectiveTime
                if expiration <= effectiveTime {
                    if record.isIntroductoryFreeTrial,
                        persistedHighWater.map({ $0 < expiration }) ?? true
                    {
                        crossedNativeTrialExpiry = true
                    }
                    if isLiveRecord, let groupID = record.subscriptionGroupID {
                        expiredGroupEffectiveTimes[groupID] =
                            expiredGroupEffectiveTimes[groupID].map { max($0, effectiveTime) }
                            ?? effectiveTime
                    }
                    continue
                }
                if record.isIntroductoryFreeTrial, rolledBack {
                    continue
                }
                isPro = true
                if record.isIntroductoryFreeTrial {
                    if let existing = nativeSubTrial {
                        if expiration > existing.expiresAt {
                            nativeSubTrial = (record.purchaseDate, expiration)
                            activeNativeTrialIDs = [record.id]
                        } else if expiration == existing.expiresAt {
                            activeNativeTrialIDs.insert(record.id)
                        }
                    } else {
                        nativeSubTrial = (record.purchaseDate, expiration)
                        activeNativeTrialIDs = [record.id]
                    }
                } else {
                    hasPaidSubscription = true
                }
                continue
            }
            if let expiration = record.expirationDate, expiration <= postFetchTime {
                continue
            }

            if configuration.lifetimeProductIDs.contains(record.productID) {
                guard record.productType == nil || record.productType == .nonConsumable else {
                    logger.warning(
                        "Ignored entitlement '\(record.productID, privacy: .public)' configured as Lifetime because StoreKit reported unexpected productType."
                    )
                    continue
                }
                hasPermanentLicense = true
            } else if configuration.subscriptionProductIDs.contains(record.productID) {
                logger.warning(
                    "Ignored entitlement '\(record.productID, privacy: .public)' configured as Subscription without auto-renewable expiration."
                )
                continue
            }
        }

        // Persist subscription clock watermarks and prune evicted IDs before
        // async AppTransaction / grace-period lookups so an offline error
        // cannot drop an expired native trial seal across relaunch.
        if configuration.trial != nil, let observedSubTime = maxObservedSubscriptionTime {
            let advanced = advanceObservedTrialClock(to: observedSubTime, at: currentMonotonic)
            persistObservedTrialClockIfNeeded(
                advanced,
                throttled: !crossedNativeTrialExpiry,
                rollbackWallClock: currentSubscriptionRollback ? postFetchTime : nil
            )
        }

        let protectedIDs = seenIDs.union(activeNativeTrialTransactionIDs).union(activeNativeTrialIDs)
        pruneObservedSubscriptionClocks(preserving: protectedIDs)

        var appTransactionMemo: StoreKitAppTransactionInfo??
        if !hasPermanentLicense,
            let grandfather = configuration.grandfather
        {
            let appTx = await backend.appTransaction()
            appTransactionMemo = .some(appTx)
            if let appTx,
                appTx.environment == .production,
                appTx.revocationDate == nil,
                let cutoff = grandfather.cutoff(for: appTx.originalPlatform),
                StoreKitAppVersion.isEarlier(appTx.originalAppVersion, than: cutoff)
            {
                hasPermanentLicense = true
            }
        }
        guard reconcileCacheClearIfNeeded() == startEpoch else {
            return EvaluatedSnapshot(
                snapshot: EntitlementSnapshot(),
                activeNativeTrialTransactionIDs: [],
                invalidatedDuringEval: false
            )
        }

        if !hasPermanentLicense,
            !hasPaidSubscription,
            !configuration.subscriptionProductIDs.isEmpty,
            !expiredGroupEffectiveTimes.isEmpty
        {
            do {
                if try await backend.isInBillingGracePeriod(
                    for: configuration.subscriptionProductIDs,
                    groupEffectiveTimes: expiredGroupEffectiveTimes
                ) {
                    isPro = true
                    isInBillingGracePeriod = true
                    hasPaidSubscription = true
                }
            } catch {
                guard isPro else { throw error }
                logger.warning(
                    "Billing grace period lookup failed while another subscription is active: \(error.localizedDescription)"
                )
            }
        }

        guard reconcileCacheClearIfNeeded() == startEpoch else {
            return EvaluatedSnapshot(
                snapshot: EntitlementSnapshot(),
                activeNativeTrialTransactionIDs: [],
                invalidatedDuringEval: false
            )
        }

        let trial = await resolveTrialStatus(
            isPro: isPro,
            hasPermanentLicense: hasPermanentLicense,
            nativeSubTrial: hasPaidSubscription ? nil : nativeSubTrial,
            expectedEpoch: startEpoch,
            prefetchedAppTransaction: appTransactionMemo
        )

        let snapshot = EntitlementSnapshot(
            isPro: isPro,
            hasPermanentLicense: hasPermanentLicense,
            isInBillingGracePeriod: isInBillingGracePeriod,
            trial: trial,
            source: .live
        )
        return EvaluatedSnapshot(
            snapshot: snapshot,
            activeNativeTrialTransactionIDs: (hasPermanentLicense || hasPaidSubscription)
                ? [] : activeNativeTrialIDs,
            invalidatedDuringEval: invalidationEpoch != evaluatedInvalidationEpoch
        )
    }

    private func resolveTrialStatus(
        isPro: Bool,
        hasPermanentLicense: Bool,
        nativeSubTrial: (startedAt: Date, expiresAt: Date)?,
        expectedEpoch: UInt64,
        prefetchedAppTransaction: StoreKitAppTransactionInfo??
    ) async -> TrialStatus {
        // Lifetime / grandfathered owners are permanently unlocked; suppress
        // any trial messaging.
        if hasPermanentLicense {
            return .none
        }

        // Active subscribers surface StoreKit's native introductory free trial
        // when present, otherwise `.none`.
        if isPro {
            if let nativeSubTrial {
                return .active(
                    startedAt: nativeSubTrial.startedAt,
                    expiresAt: nativeSubTrial.expiresAt
                )
            }
            return .none
        }

        // Unpaid users evaluate the configured app-level trial, if any.
        guard let trialConfig = configuration.trial else {
            return .none
        }
        guard
            let startedAt = await resolveTrialStartDate(
                using: trialConfig,
                expectedEpoch: expectedEpoch,
                prefetchedAppTransaction: prefetchedAppTransaction
            ),
            reconcileCacheClearIfNeeded() == expectedEpoch
        else {
            return .none
        }

        if trialConfig.durationInterval <= 0 {
            return .expired(endedAt: startedAt)
        }
        let expiresAt = startedAt.addingTimeInterval(trialConfig.durationInterval)

        let evalNow = now()
        let evalMonotonic = monotonicNow()
        let anchorStore = trialAnchorStore(for: trialConfig)

        var highWater = currentObservedTrialFloor(at: evalMonotonic)
        let lastSeenLookup = anchorStore.lookup(.storeKitTrialLastSeenDate)
        switch lastSeenLookup {
        case .found(let persistedLastSeen):
            highWater = highWater.map { max($0, persistedLastSeen) } ?? persistedLastSeen
        case .unreadable:
            logger.warning(
                "Unable to read trial last-seen date from SecureKeyValueStore; trial inactive until readable."
            )
            return .none
        case .undecodable:
            logger.warning(
                "Corrupt trial last-seen date in SecureKeyValueStore; failing closed until cleared or overwritten."
            )
            return .none
        case .missing:
            break
        }

        let rolledBackBeforeStart =
            evalNow < startedAt.addingTimeInterval(-trialConfig.clockSkewToleranceInterval)
        let rolledBackBeforeHighWater =
            highWater.map {
                evalNow < $0.addingTimeInterval(-trialConfig.clockSkewToleranceInterval)
            } ?? false
        if rolledBackBeforeStart || rolledBackBeforeHighWater {
            if let highWater {
                let recorded = advanceObservedTrialClock(to: highWater, at: evalMonotonic)
                switch lastSeenLookup {
                case .missing:
                    _ = anchorStore.setValue(recorded, for: .storeKitTrialLastSeenDate)
                case .found(let persistedLastSeen) where recorded > persistedLastSeen:
                    let writeInterval = min(30, max(1, trialConfig.clockSkewToleranceInterval / 2))
                    let unsealedRollback =
                        rolledBackBeforeHighWater
                        && evalNow
                            >= persistedLastSeen.addingTimeInterval(-trialConfig.clockSkewToleranceInterval)
                    let crossedExpiry = persistedLastSeen < expiresAt && recorded >= expiresAt
                    if unsealedRollback
                        || crossedExpiry
                        || recorded.timeIntervalSince(persistedLastSeen) >= writeInterval
                    {
                        _ = anchorStore.setValue(recorded, for: .storeKitTrialLastSeenDate)
                    }
                case .found, .unreadable, .undecodable:
                    break
                }
            }
            return .expired(endedAt: expiresAt)
        }

        guard reconcileCacheClearIfNeeded() == expectedEpoch else {
            return .none
        }

        let effectiveTime = advanceObservedTrialClock(
            to: highWater.map { max($0, evalNow) } ?? evalNow,
            at: evalMonotonic
        )
        switch lastSeenLookup {
        case .found(let persistedLastSeen):
            let writeInterval = min(30, max(1, trialConfig.clockSkewToleranceInterval / 2))
            let crossedExpiry = persistedLastSeen < expiresAt && effectiveTime >= expiresAt
            if effectiveTime.timeIntervalSince(persistedLastSeen) >= writeInterval || crossedExpiry {
                _ = anchorStore.setValue(effectiveTime, for: .storeKitTrialLastSeenDate)
            }
        case .missing:
            guard anchorStore.setValue(effectiveTime, for: .storeKitTrialLastSeenDate) else {
                logger.warning(
                    "Unable to persist trial last-seen date in SecureKeyValueStore; trial inactive until store is writable."
                )
                return .none
            }
        case .unreadable, .undecodable:
            break
        }

        if effectiveTime >= expiresAt {
            return .expired(endedAt: expiresAt)
        }
        return .active(startedAt: startedAt, expiresAt: expiresAt)
    }

    /// Apple's hardcoded `AppTransaction.originalPurchaseDate` in Sandbox
    /// (`2013-08-01T07:00:00Z`), documented by Apple for TestFlight and App
    /// Store Review receipts.
    static let sandboxPlaceholderPurchaseDate = Date(timeIntervalSince1970: 1_375_340_400)

    private func resolveTrialStartDate(
        using trial: Trial,
        expectedEpoch: UInt64,
        prefetchedAppTransaction: StoreKitAppTransactionInfo??
    ) async -> Date? {
        switch trial.anchor.storage {
        case .appTransaction(let fallbackStore):
            let appTx: StoreKitAppTransactionInfo? =
                if let prefetchedAppTransaction {
                    prefetchedAppTransaction
                } else {
                    await backend.appTransaction()
                }
            guard reconcileCacheClearIfNeeded() == expectedEpoch else {
                return nil
            }
            // In Apple's Sandbox and Xcode testing environments,
            // `AppTransaction.originalPurchaseDate` is hardcoded to August 1,
            // 2013 rather than the real install date. Ignore it for trial
            // anchoring so testers and reviewers receive a real trial anchored
            // to `fallbackStore`, while Production continues using the
            // Apple-signed receipt timestamp.
            let appTxDate: Date? =
                if let appTx, appTx.environment == .production {
                    appTx.originalPurchaseDate
                } else {
                    nil
                }
            let storedDate: Date?
            switch fallbackStore.lookup(.storeKitTrialStartDate) {
            case .found(let date):
                storedDate = date
            case .missing:
                storedDate = nil
            case .undecodable:
                logger.warning(
                    "Corrupt fallback trial start date in SecureKeyValueStore; failing closed."
                )
                return nil
            case .unreadable:
                logger.warning(
                    "Unable to read fallback trial start date from SecureKeyValueStore; trial inactive until readable."
                )
                return nil
            }
            let usableStoredDate: Date? =
                if let storedDate,
                    storedDate == Self.sandboxPlaceholderPurchaseDate
                        || (appTx?.environment != .production
                            && storedDate == appTx?.originalPurchaseDate)
                {
                    nil
                } else {
                    storedDate
                }
            if let appTxDate {
                let earliest = usableStoredDate.map { min($0, appTxDate) } ?? appTxDate
                if storedDate != earliest {
                    _ = fallbackStore.setValue(earliest, for: .storeKitTrialStartDate)
                }
                return earliest
            }
            if let usableStoredDate {
                return usableStoredDate
            }
            // AppTransaction unavailable (e.g. unsigned dev build) or
            // non-production (TestFlight / App Review / Xcode); record
            // first-seen launch timestamp in the fallback store. Fail closed
            // if the store rejects the write (e.g. locked keychain).
            let currentTime = now()
            guard fallbackStore.setValue(currentTime, for: .storeKitTrialStartDate) else {
                logger.warning(
                    "Unable to persist fallback trial start date; trial inactive until store is writable."
                )
                return nil
            }
            return currentTime

        case .keyValueStore(let store):
            switch store.lookup(.storeKitTrialStartDate) {
            case .found(let storedDate):
                return storedDate
            case .missing:
                break
            case .undecodable:
                logger.warning(
                    "Corrupt trial start date in SecureKeyValueStore; failing closed."
                )
                return nil
            case .unreadable:
                logger.warning(
                    "Unable to read trial start date from SecureKeyValueStore; trial inactive until readable."
                )
                return nil
            }
            let currentTime = now()
            guard store.setValue(currentTime, for: .storeKitTrialStartDate) else {
                logger.warning(
                    "Unable to persist trial start date in SecureKeyValueStore; trial inactive until store is writable."
                )
                return nil
            }
            return currentTime
        }
    }

    private func pruneInFlightPurchases(
        at currentTime: Date,
        monotonic: ContinuousClock.Instant,
        liveRecords: [StoreKitTransactionRecord]
    ) {
        inFlightPurchasedTransactions = inFlightPurchasedTransactions.filter { _, entry in
            isInFlightValid(
                entry,
                at: currentTime,
                monotonic: monotonic,
                liveRecords: liveRecords
            )
        }
    }

    private func isInFlightValid(
        _ entry: InFlightPurchase,
        at currentTime: Date,
        monotonic: ContinuousClock.Instant,
        liveRecords: [StoreKitTransactionRecord]
    ) -> Bool {
        if invalidatedPurchasedTransactionIDs.contains(entry.transaction.id) {
            return false
        }
        if entry.transaction.revocationDate != nil || entry.transaction.isUpgraded {
            return false
        }
        if let expiration = entry.transaction.expirationDate {
            let effectiveTime: Date
            if let prev = observedSubscriptionClocks[entry.transaction.id] {
                let elapsed = max(0, prev.lastMonotonic.duration(to: monotonic).timeInterval)
                effectiveTime = max(currentTime, prev.lastWallClock.addingTimeInterval(elapsed))
            } else {
                effectiveTime = currentTime
            }
            if expiration <= effectiveTime {
                return false
            }
        }
        let age = currentTime.timeIntervalSince(entry.recordedAt)
        let monotonicAge = max(0, entry.recordedMonotonic.duration(to: monotonic).timeInterval)
        if age < -60 || max(age, monotonicAge) >= Self.inFlightPurchaseTTL {
            return false
        }
        return !isSupersededByLiveRecords(entry.transaction, at: currentTime, liveRecords: liveRecords)
    }

    private func isSupersededByLiveRecords(
        _ transaction: StoreKitTransactionRecord,
        at currentTime: Date,
        liveRecords: [StoreKitTransactionRecord]
    ) -> Bool {
        liveRecords.contains { record in
            guard record.id != transaction.id,
                record.isVerified,
                record.revocationDate == nil,
                !record.isUpgraded,
                !invalidatedPurchasedTransactionIDs.contains(record.id),
                record.expirationDate.map({ $0 > currentTime }) ?? true,
                record.purchaseDate >= transaction.purchaseDate
            else {
                return false
            }
            if record.productID == transaction.productID {
                return true
            }
            if let entryGroup = transaction.subscriptionGroupID,
                let recordGroup = record.subscriptionGroupID,
                entryGroup == recordGroup
            {
                return true
            }
            return false
        }
    }

    private func validateMockProductID(_ productID: String, mock: StoreKitMockBehavior) throws {
        guard
            mock.products.contains(where: { $0.id == productID })
                || configuration.allProductIDs.contains(productID)
        else {
            throw StoreKitPaywallError.unconfiguredProduct(productID)
        }
    }

    #if DEBUG
    private func warnIfUnexpectedProductType(
        _ item: StoreKitProductMetadata,
        configuredKind: StoreKitProduct.Kind
    ) {
        guard let actualType = item.productType else { return }
        switch configuredKind {
        case .lifetime:
            if actualType == .consumable || actualType == .autoRenewable || actualType == .nonRenewable {
                logger.warning(
                    "Lifetime product '\(item.id, privacy: .public)' is configured as Lifetime but StoreKit reports it as \(String(describing: actualType), privacy: .public)."
                )
            }
        case .subscription:
            if actualType == .consumable || actualType == .nonConsumable || actualType == .nonRenewable {
                logger.warning(
                    "Subscription product '\(item.id, privacy: .public)' is configured as Subscription but StoreKit reports it as \(String(describing: actualType), privacy: .public)."
                )
            }
        }
    }
    #endif
}

struct StoreKitMockBehavior: Sendable {
    let products: [StoreKitProduct]
    let snapshot: EntitlementSnapshot
}

private struct MockStoreKitBackend: StoreKitBackend {
    func currentEntitlements() async -> [StoreKitTransactionRecord] { [] }

    func transactionUpdates() -> AsyncStream<StoreKitTransactionRecord> {
        AsyncStream { $0.finish() }
    }

    func appTransaction() async -> StoreKitAppTransactionInfo? { nil }

    func isInBillingGracePeriod(
        for productIDs: Set<String>,
        groupEffectiveTimes: [String: Date]
    ) async throws -> Bool {
        false
    }

    func products(for ids: Set<String>) async throws -> [StoreKitProductMetadata] { [] }

    #if !os(visionOS)
    func purchase(productID: String) async throws -> StoreKitBackendPurchaseOutcome {
        .userCancelled
    }
    #endif

    #if canImport(UIKit) && !os(watchOS)
    func purchase(
        productID: String,
        confirmIn scene: UIScene
    ) async throws -> StoreKitBackendPurchaseOutcome {
        .userCancelled
    }
    #endif

    func sync() async throws {}
}
