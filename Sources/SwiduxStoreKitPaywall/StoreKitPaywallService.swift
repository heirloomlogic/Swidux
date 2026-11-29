//
//  StoreKitPaywallService.swift
//  SwiduxStoreKitPaywall
//

import Foundation
import Swidux
import SwiduxPaywall
import os

/// Native StoreKit 2 ``/SwiduxPaywall/PaywallService`` with zero third-party
/// dependencies and zero bundled UI.
///
/// Supports one-time lifetime unlocks, auto-renewable subscriptions,
/// app-level free trials (anchored to Apple-signed `AppTransaction.shared` or
/// a ``/Swidux/KeyValueStore``), native StoreKit introductory subscription
/// trials, and version-based grandfathering.
///
/// Wire it into ``/SwiduxPaywall/PaywallPlugin`` (ideally wrapped in
/// ``/SwiduxPaywall/ResilientPaywallService`` backed by
/// ``/Swidux/KeychainKeyValueStore``):
///
/// ```swift
/// let storeKit = StoreKitPaywallService {
///     Lifetime("com.example.app.lifetime")
///     Trial.days(14).anchored(.appTransaction(fallbackStore: keychain))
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
    public let configuration: StoreKitPaywallConfiguration

    private let backend: any StoreKitBackend
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let logger: Logger

    private var continuations: [UUID: AsyncStream<EntitlementSnapshot>.Continuation] = [:]
    private var updatesTask: Task<Void, Never>?
    private var trialExpiryTask: Task<Void, Never>?
    private var lastBroadcast: EntitlementSnapshot?
    private var cachedAppTransaction: StoreKitAppTransactionInfo?

    /// Creates a StoreKit 2 paywall service with an explicit configuration.
    ///
    /// - Parameters:
    ///   - configuration: Product, trial, and grandfathering rules.
    ///   - subsystem: Unified logging subsystem.
    ///   - category: Unified logging category.
    public init(
        configuration: StoreKitPaywallConfiguration,
        subsystem: String = "Swidux",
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
    ///   - configuration: Builder closure emitting ``StoreKitPaywallRule`` values.
    public init(
        subsystem: String = "Swidux",
        category: String = "StoreKitPaywall",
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

    init(
        configuration: StoreKitPaywallConfiguration,
        backend: any StoreKitBackend,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        subsystem: String = "Swidux",
        category: String = "StoreKitPaywall"
    ) {
        self.configuration = configuration
        self.backend = backend
        self.now = now
        self.sleep = sleep
        self.logger = Logger(subsystem: subsystem, category: category)
    }

    deinit {
        updatesTask?.cancel()
        trialExpiryTask?.cancel()
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    // MARK: - PaywallService

    /// Evaluates current StoreKit entitlements, grandfathering, and free-trial
    /// status.
    ///
    /// - Returns: The live ``/SwiduxPaywall/EntitlementSnapshot``.
    public func customerInfo() async throws -> EntitlementSnapshot {
        try Task.checkCancellation()
        let snapshot = await evaluateSnapshot()
        if lastBroadcast != nil, snapshot != lastBroadcast {
            broadcast(snapshot)
        } else {
            scheduleTrialExpiryIfNeeded(for: snapshot)
        }
        return snapshot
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
        try await backend.sync()
        try Task.checkCancellation()
        cachedAppTransaction = nil
        let snapshot = await evaluateSnapshot()
        broadcast(snapshot)
        return snapshot
    }

    // MARK: - Products & Purchases (Zero UI)

    /// Loads StoreKit product metadata for all configured subscription and
    /// lifetime product identifiers, sorted by price ascending then identifier.
    ///
    /// - Returns: Loaded ``StoreKitProduct`` values for configured products.
    public func products() async throws -> [StoreKitProduct] {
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
            return StoreKitProduct(
                id: item.id,
                displayName: item.displayName,
                description: item.description,
                displayPrice: item.displayPrice,
                price: item.price,
                kind: kind,
                subscriptionPeriod: item.subscriptionPeriod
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
        guard configuration.allProductIDs.contains(productID) else {
            throw StoreKitPaywallError.unconfiguredProduct(productID)
        }
        let metadata = try await backend.products(for: [productID])
        guard let item = metadata.first(where: { $0.id == productID }) else {
            throw StoreKitPaywallError.productNotFound(productID)
        }
        let kind: StoreKitProduct.Kind =
            configuration.lifetimeProductIDs.contains(productID) ? .lifetime : .subscription
        return StoreKitProduct(
            id: item.id,
            displayName: item.displayName,
            description: item.description,
            displayPrice: item.displayPrice,
            price: item.price,
            kind: kind,
            subscriptionPeriod: item.subscriptionPeriod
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
    public func purchase(_ productID: String) async throws -> StoreKitPurchaseResult {
        guard configuration.allProductIDs.contains(productID) else {
            throw StoreKitPaywallError.unconfiguredProduct(productID)
        }
        let outcome = try await backend.purchase(productID: productID)
        switch outcome {
        case .success(let transaction):
            guard transaction.isVerified else {
                let reason = transaction.verificationFailureReason ?? "Unverified JWS signature."
                logger.warning(
                    "Rejected unverified purchase for \(productID, privacy: .public): \(reason, privacy: .public)"
                )
                throw StoreKitPaywallError.unverifiedTransaction(
                    productID: productID,
                    reason: reason
                )
            }
            await transaction.finish()
            let snapshot = await evaluateSnapshot(including: transaction)
            broadcast(snapshot)
            return .purchased(snapshot)
        case .pending:
            return .pending
        case .userCancelled:
            return .userCancelled
        case .unknown:
            throw StoreKitPaywallError.unknownPurchaseResult
        }
    }

    /// Initiates a StoreKit purchase for a previously fetched
    /// ``StoreKitProduct``.
    ///
    /// - Parameter product: The product to purchase.
    /// - Returns: The purchase outcome.
    /// - Throws: ``StoreKitPaywallError`` or an underlying StoreKit error if
    ///   the purchase cannot be completed or verified.
    public func purchase(_ product: StoreKitProduct) async throws -> StoreKitPurchaseResult {
        try await purchase(product.id)
    }

    // MARK: - Stream lifecycle

    private func register(
        _ id: UUID,
        _ continuation: AsyncStream<EntitlementSnapshot>.Continuation
    ) async {
        guard !Task.isCancelled else { return }
        continuations[id] = continuation
        ensureTransactionListenerStarted()
        let snapshot = await evaluateSnapshot()
        guard !Task.isCancelled, continuations[id] != nil else { return }
        lastBroadcast = snapshot
        continuation.yield(snapshot)
        scheduleTrialExpiryIfNeeded(for: snapshot)
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
        if continuations.isEmpty {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            updatesTask?.cancel()
            updatesTask = nil
        }
    }

    private func ensureTransactionListenerStarted() {
        guard updatesTask == nil else { return }
        let updates = backend.transactionUpdates()
        updatesTask = Task { [weak self] in
            for await transaction in updates {
                if Task.isCancelled { break }
                guard let self else { break }
                await self.handleTransactionUpdate(transaction)
            }
        }
    }

    private func handleTransactionUpdate(_ transaction: StoreKitTransactionRecord) async {
        guard configuration.allProductIDs.contains(transaction.productID) else { return }
        guard transaction.isVerified else {
            let reason = transaction.verificationFailureReason ?? "Unverified JWS signature."
            logger.warning(
                "Ignored unverified transaction update for \(transaction.productID, privacy: .public): \(reason, privacy: .public)"
            )
            return
        }
        // Finish verified transactions for configured products — including
        // revocations — so StoreKit stops redelivering them on every launch.
        await transaction.finish()
        let snapshot = await evaluateSnapshot()
        if snapshot != lastBroadcast {
            broadcast(snapshot)
        } else {
            scheduleTrialExpiryIfNeeded(for: snapshot)
        }
    }

    private func broadcast(_ snapshot: EntitlementSnapshot) {
        lastBroadcast = snapshot
        for continuation in continuations.values {
            continuation.yield(snapshot)
        }
        scheduleTrialExpiryIfNeeded(for: snapshot)
    }

    private func scheduleTrialExpiryIfNeeded(for snapshot: EntitlementSnapshot) {
        trialExpiryTask?.cancel()
        trialExpiryTask = nil

        guard !continuations.isEmpty,
            case .active(_, let expiresAt) = snapshot.trial
        else {
            return
        }

        let now = self.now
        let sleep = self.sleep
        trialExpiryTask = Task { [weak self] in
            // Sleep in bounded chunks (at most 24 hours per iteration) so
            // distant expiry dates never overflow `Duration` and wall-clock
            // changes are observed cleanly.
            let maxChunkSeconds: TimeInterval = 86_400
            while !Task.isCancelled {
                let remaining = expiresAt.timeIntervalSince(now())
                guard remaining > 0 else { break }
                let sleepSeconds = min(remaining, maxChunkSeconds)
                do {
                    try await sleep(.seconds(sleepSeconds))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.refreshAfterTrialExpiry()
        }
    }

    private func refreshAfterTrialExpiry() async {
        guard !continuations.isEmpty else { return }
        let snapshot = await evaluateSnapshot()
        if snapshot != lastBroadcast {
            broadcast(snapshot)
        } else {
            scheduleTrialExpiryIfNeeded(for: snapshot)
        }
    }

    // MARK: - Entitlement & Trial evaluation

    private func evaluateSnapshot(
        including justPurchased: StoreKitTransactionRecord? = nil
    ) async -> EntitlementSnapshot {
        let currentTime = now()
        var records = await backend.currentEntitlements()
        if let justPurchased, !records.contains(where: { $0.id == justPurchased.id }) {
            records.append(justPurchased)
        }

        var isPro = false
        var hasPermanentLicense = false
        var nativeSubTrial: (startedAt: Date, expiresAt: Date)?

        for record in records {
            guard record.isVerified else {
                logger.warning(
                    "Ignored unverified entitlement for \(record.productID, privacy: .public)"
                )
                continue
            }
            guard record.revocationDate == nil, !record.isUpgraded else { continue }
            if let expiration = record.expirationDate, expiration <= currentTime {
                continue
            }

            if configuration.lifetimeProductIDs.contains(record.productID) {
                hasPermanentLicense = true
            } else if configuration.subscriptionProductIDs.contains(record.productID) {
                isPro = true
                if record.isIntroductoryFreeTrial, let expiresAt = record.expirationDate {
                    if let existing = nativeSubTrial {
                        if expiresAt > existing.expiresAt {
                            nativeSubTrial = (record.purchaseDate, expiresAt)
                        }
                    } else {
                        nativeSubTrial = (record.purchaseDate, expiresAt)
                    }
                }
            }
        }

        if !hasPermanentLicense, let cutoff = configuration.grandfatherBeforeAppVersion {
            if let appTx = await resolvedAppTransaction(),
                StoreKitAppVersion.isEarlier(appTx.originalAppVersion, than: cutoff)
            {
                hasPermanentLicense = true
            }
        }

        let trial = await resolveTrialStatus(
            isPro: isPro,
            hasPermanentLicense: hasPermanentLicense,
            nativeSubTrial: nativeSubTrial,
            now: currentTime
        )

        return EntitlementSnapshot(
            isPro: isPro,
            hasPermanentLicense: hasPermanentLicense,
            trial: trial,
            source: .live
        )
    }

    private func resolveTrialStatus(
        isPro: Bool,
        hasPermanentLicense: Bool,
        nativeSubTrial: (startedAt: Date, expiresAt: Date)?,
        now currentTime: Date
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
        guard let startedAt = await resolveTrialStartDate(using: trialConfig, now: currentTime)
        else {
            return .none
        }

        let expiresAt = startedAt.addingTimeInterval(trialConfig.durationInterval)
        if currentTime < startedAt.addingTimeInterval(-trialConfig.clockSkewToleranceInterval) {
            return .expired(endedAt: expiresAt)
        }
        if currentTime >= expiresAt {
            return .expired(endedAt: expiresAt)
        }
        return .active(startedAt: startedAt, expiresAt: expiresAt)
    }

    /// Apple's hardcoded `AppTransaction.originalPurchaseDate` in Sandbox
    /// (`2013-08-01T07:00:00Z`), documented by Apple for TestFlight and App
    /// Store Review receipts.
    static let sandboxPlaceholderPurchaseDate = Date(timeIntervalSince1970: 1_375_340_400)

    private func resolveTrialStartDate(using trial: Trial, now currentTime: Date) async -> Date? {
        switch trial.anchor {
        case .appTransaction(let fallbackStore):
            let appTx = await resolvedAppTransaction()
            // In Apple's Sandbox environment (TestFlight and App Store Review),
            // `AppTransaction.originalPurchaseDate` is always August 1, 2013
            // rather than the real install date. Ignore it for trial anchoring
            // so testers and reviewers receive a real trial anchored to
            // `fallbackStore`, while Production continues using the Apple-signed
            // receipt timestamp.
            let appTxDate: Date? =
                if let appTx, !appTx.isSandbox {
                    appTx.originalPurchaseDate
                } else {
                    nil
                }
            if let fallbackStore {
                let storedDate = fallbackStore.value(.storeKitTrialStartDate)
                let usableStoredDate: Date? =
                    if let storedDate,
                        storedDate == Self.sandboxPlaceholderPurchaseDate
                            || (appTx?.isSandbox == true && storedDate == appTx?.originalPurchaseDate)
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
                // sandboxed (TestFlight / App Review); record first-seen launch
                // timestamp in the fallback store. Fail closed if the store
                // rejects the write (e.g. locked keychain).
                guard fallbackStore.setValue(currentTime, for: .storeKitTrialStartDate) else {
                    logger.warning(
                        "Unable to persist fallback trial start date; trial inactive until store is writable."
                    )
                    return nil
                }
                return currentTime
            }

            if let appTxDate {
                return appTxDate
            }
            logger.warning(
                "AppTransaction.shared unavailable or sandboxed and no fallbackStore configured; trial fails closed to .none."
            )
            return nil

        case .keyValueStore(let store):
            if let storedDate = store.value(.storeKitTrialStartDate) {
                return storedDate
            }
            guard store.setValue(currentTime, for: .storeKitTrialStartDate) else {
                logger.warning(
                    "Unable to persist trial start date in KeyValueStore; trial inactive until store is writable."
                )
                return nil
            }
            return currentTime
        }
    }

    private func resolvedAppTransaction() async -> StoreKitAppTransactionInfo? {
        if let cachedAppTransaction {
            return cachedAppTransaction
        }
        let fetched = await backend.appTransaction()
        cachedAppTransaction = fetched
        return fetched
    }
}
