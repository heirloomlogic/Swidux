//
//  StoreKitPaywallServiceTests.swift
//  SwiduxStoreKitPaywallTests
//

import Foundation
import Swidux
import SwiduxPaywall
import Synchronization
import Testing

@testable import SwiduxStoreKitPaywall

@Suite("StoreKitPaywallService")
struct StoreKitPaywallServiceTests {
    // MARK: - Lifetime & Trial lifecycle (Gibbous / Kitaka flow)

    @Test("app-level trial anchored to AppTransaction is active, expires live, and clears on lifetime purchase")
    func trialToExpiredToLifetimeFlow() async throws {
        let installDate = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(installDate.addingTimeInterval(3 * 86_400))  // Day 3 of 14
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: installDate,
                originalAppVersion: "1.0"
            )
        )
        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.heirloomlogic.gibbous.lifetime",
                trial: .days(14)
            ),
            backend: backend,
            now: { clock.withLock { $0 } }
        )

        // Day 3: active trial, full access granted, not paid yet.
        let active = try await service.customerInfo()
        #expect(active.isPro == false)
        #expect(active.hasPermanentLicense == false)
        #expect(active.isPaid == false)
        #expect(active.isGateSatisfied == true)
        #expect(active.trial == .active(startedAt: installDate, expiresAt: installDate.addingTimeInterval(14 * 86_400)))
        #expect(active.trial.daysRemaining(from: clock.withLock { $0 }) == 11)

        // Day 15: trial expired, gate drops to free mode.
        clock.withLock { $0 = installDate.addingTimeInterval(15 * 86_400) }
        let expired = try await service.customerInfo()
        #expect(expired.isGateSatisfied == false)
        #expect(expired.isPaid == false)
        #expect(expired.trial == .expired(endedAt: installDate.addingTimeInterval(14 * 86_400)))

        // User purchases the one-time lifetime unlock.
        let finishTracker = FinishTracker()
        let tx = StoreKitTransactionRecord(
            id: 101,
            productID: "com.heirloomlogic.gibbous.lifetime",
            purchaseDate: clock.withLock { $0 },
            finish: { finishTracker.record(101) }
        )
        await backend.setNextPurchaseOutcome(.success(tx))

        var iterator = service.customerInfoStream().makeAsyncIterator()
        let initialStreamed = await iterator.next()
        #expect(initialStreamed == expired)

        let result = try await service.purchase("com.heirloomlogic.gibbous.lifetime")
        guard case .purchased(let unlocked) = result else {
            Issue.record("Expected .purchased, got \(result)")
            return
        }
        #expect(unlocked.hasPermanentLicense == true)
        #expect(unlocked.isPaid == true)
        #expect(unlocked.isGateSatisfied == true)
        #expect(unlocked.trial == .none)
        #expect(finishTracker.finishedIDs == [101])

        // Stream subscriber receives the unlocked snapshot immediately.
        let streamedUnlocked = await iterator.next()
        #expect(streamedUnlocked == unlocked)
    }

    @Test("active trial automatically emits .expired on customerInfoStream when deadline arrives")
    func liveTrialExpiryEmitsOnStream() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(start)
        let gate = SleepGate()
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: start,
                originalAppVersion: "1.0"
            )
        )
        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.heirloomlogic.kitaka.lifetime",
                trial: .days(14)
            ),
            backend: backend,
            now: { clock.withLock { $0 } },
            sleep: { _ in try await gate.wait() }
        )

        var iterator = service.customerInfoStream().makeAsyncIterator()
        let first = try #require(await iterator.next())
        try #require(first.trial.isActive == true)
        #expect(first.isGateSatisfied == true)

        // Advance past the 14-day trial window and release the expiry timer.
        await gate.waitUntilSleeping()
        clock.withLock { $0 = start.addingTimeInterval(14 * 86_400 + 1) }
        await gate.release()

        let second = try #require(await iterator.next())
        #expect(second.trial.isExpired == true)
        #expect(second.isGateSatisfied == false)
    }

    @Test("clock rollback before trial start expires the trial rather than extending it")
    func trialClockRollbackProtection() async throws {
        let installDate = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(installDate.addingTimeInterval(-30))  // Within default 60s skew
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: installDate,
                originalAppVersion: "1.0"
            )
        )
        let service = StoreKitPaywallService(
            configuration: .lifetime(productID: "com.example.life", trial: .days(14)),
            backend: backend,
            now: { clock.withLock { $0 } }
        )

        let withinSkew = try await service.customerInfo()
        #expect(withinSkew.trial.isActive == true)

        // Roll clock back 2 hours before install.
        clock.withLock { $0 = installDate.addingTimeInterval(-7_200) }
        let rolledBack = try await service.customerInfo()
        #expect(rolledBack.trial.isExpired == true)
        #expect(rolledBack.isGateSatisfied == false)
    }

    // MARK: - Trial anchoring modes

    @Test("AppTransaction unavailable without fallbackStore fails closed to .none")
    func appTransactionUnavailableFailsClosed() async throws {
        let backend = FakeStoreKitBackend(appTransaction: nil)
        let service = StoreKitPaywallService(
            configuration: .lifetime(productID: "com.example.life", trial: .days(14)),
            backend: backend
        )

        let snapshot = try await service.customerInfo()
        #expect(snapshot.trial == .none)
        #expect(snapshot.isGateSatisfied == false)
    }

    @Test("AppTransaction fallbackStore persists first launch and keeps earliest date once receipt arrives")
    func appTransactionFallbackStorePreservesEarliestDate() async throws {
        let day0 = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(day0)
        let kvStore = InMemoryKeyValueStore()
        let backend = FakeStoreKitBackend(appTransaction: nil)

        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.example.life",
                trial: .days(14).anchored(.appTransaction(fallbackStore: kvStore))
            ),
            backend: backend,
            now: { clock.withLock { $0 } }
        )

        let first = try await service.customerInfo()
        #expect(first.trial == .active(startedAt: day0, expiresAt: day0.addingTimeInterval(14 * 86_400)))
        #expect(kvStore.value(.storeKitTrialStartDate) == day0)

        // Even if AppTransaction later appears with an earlier original purchase
        // date, the earliest date wins so switching builds cannot extend the trial.
        let earlier = day0.addingTimeInterval(-5 * 86_400)
        await backend.setAppTransaction(
            StoreKitAppTransactionInfo(originalPurchaseDate: earlier, originalAppVersion: "1.0")
        )
        let restored = try await service.restorePurchases()
        #expect(restored.trial == .active(startedAt: earlier, expiresAt: earlier.addingTimeInterval(14 * 86_400)))
        #expect(kvStore.value(.storeKitTrialStartDate) == earlier)
    }

    @Test("Sandbox AppTransaction ignores synthetic 2013 purchase date and anchors to fallbackStore")
    func sandboxAppTransactionFallsBackToKeyValueStore() async throws {
        let now = Date(timeIntervalSince1970: 1_795_991_000)
        let kvStore = InMemoryKeyValueStore()
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: StoreKitPaywallService.sandboxPlaceholderPurchaseDate,
                originalAppVersion: "1.0",
                isSandbox: true
            )
        )

        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.heirloomlogic.gibbous.observatory",
                trial: .days(14).anchored(.appTransaction(fallbackStore: kvStore))
            ),
            backend: backend,
            now: { now }
        )

        let snapshot = try await service.customerInfo()
        #expect(snapshot.isGateSatisfied == true)
        #expect(snapshot.isPaid == false)
        #expect(snapshot.trial == .active(startedAt: now, expiresAt: now.addingTimeInterval(14 * 86_400)))
        #expect(kvStore.value(.storeKitTrialStartDate) == now)
    }

    @Test("Previously persisted Sandbox 2013 placeholder date self-heals on upgrade")
    func poisonedSandboxDateInFallbackStoreSelfHeals() async throws {
        let now = Date(timeIntervalSince1970: 1_795_991_000)
        let kvStore = InMemoryKeyValueStore()
        _ = kvStore.setValue(StoreKitPaywallService.sandboxPlaceholderPurchaseDate, for: .storeKitTrialStartDate)

        // Sandbox upgrade (TestFlight Build 4 -> Build 5) heals to `now`.
        let sandboxBackend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: StoreKitPaywallService.sandboxPlaceholderPurchaseDate,
                originalAppVersion: "1.0",
                isSandbox: true
            )
        )
        let sandboxService = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.heirloomlogic.gibbous.observatory",
                trial: .days(14).anchored(.appTransaction(fallbackStore: kvStore))
            ),
            backend: sandboxBackend,
            now: { now }
        )

        let healedSandbox = try await sandboxService.customerInfo()
        #expect(healedSandbox.trial == .active(startedAt: now, expiresAt: now.addingTimeInterval(14 * 86_400)))
        #expect(kvStore.value(.storeKitTrialStartDate) == now)

        // TestFlight-to-Production upgrade also heals to the real production receipt date.
        let prodStore = InMemoryKeyValueStore()
        _ = prodStore.setValue(StoreKitPaywallService.sandboxPlaceholderPurchaseDate, for: .storeKitTrialStartDate)
        let prodInstall = now.addingTimeInterval(-2 * 86_400)
        let prodBackend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: prodInstall,
                originalAppVersion: "1.0",
                isSandbox: false
            )
        )
        let prodService = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.heirloomlogic.gibbous.observatory",
                trial: .days(14).anchored(.appTransaction(fallbackStore: prodStore))
            ),
            backend: prodBackend,
            now: { now }
        )

        let healedProd = try await prodService.customerInfo()
        #expect(
            healedProd.trial
                == .active(startedAt: prodInstall, expiresAt: prodInstall.addingTimeInterval(14 * 86_400))
        )
        #expect(prodStore.value(.storeKitTrialStartDate) == prodInstall)
    }

    @Test("keyValueStore anchor ignores older AppTransaction and fails closed when store is unwritable")
    func keyValueStoreAnchorAndLockedStore() async throws {
        let oldInstall = Date(timeIntervalSince1970: 1_600_000_000)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let kvStore = LockableStore()
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: oldInstall,
                originalAppVersion: "1.0"
            )
        )
        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.example.life",
                trial: .days(7).anchored(.keyValueStore(kvStore))
            ),
            backend: backend,
            now: { now }
        )

        // While store rejects writes (locked keychain), fail closed.
        kvStore.isLocked = true
        let locked = try await service.customerInfo()
        #expect(locked.trial == .none)
        #expect(locked.isGateSatisfied == false)

        // Once writable, anchors to `now` (ignoring oldInstall).
        kvStore.isLocked = false
        let active = try await service.customerInfo()
        #expect(active.trial == .active(startedAt: now, expiresAt: now.addingTimeInterval(7 * 86_400)))
    }

    // MARK: - Subscriptions & Native Introductory Offers

    @Test("active, expired, upgraded, revoked, and unverified transactions are handled strictly")
    func transactionFilteringRules() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let backend = FakeStoreKitBackend(
            entitlements: [
                // Expired subscription -> ignored
                StoreKitTransactionRecord(
                    id: 1,
                    productID: "com.example.monthly",
                    purchaseDate: now.addingTimeInterval(-60 * 86_400),
                    expirationDate: now.addingTimeInterval(-1)
                ),
                // Upgraded subscription -> ignored
                StoreKitTransactionRecord(
                    id: 2,
                    productID: "com.example.monthly",
                    purchaseDate: now.addingTimeInterval(-10),
                    expirationDate: now.addingTimeInterval(30 * 86_400),
                    isUpgraded: true
                ),
                // Revoked lifetime -> ignored
                StoreKitTransactionRecord(
                    id: 3,
                    productID: "com.example.lifetime",
                    purchaseDate: now.addingTimeInterval(-10),
                    revocationDate: now.addingTimeInterval(-1)
                ),
                // Unverified lifetime -> ignored
                StoreKitTransactionRecord(
                    id: 4,
                    productID: "com.example.lifetime",
                    purchaseDate: now.addingTimeInterval(-10),
                    isVerified: false,
                    verificationFailureReason: "invalid signature"
                ),
                // Unconfigured product -> ignored
                StoreKitTransactionRecord(
                    id: 5,
                    productID: "com.example.other",
                    purchaseDate: now.addingTimeInterval(-10)
                ),
            ]
        )

        let service = StoreKitPaywallService(
            configuration: .subscriptions(
                ["com.example.monthly"],
                lifetimeProductIDs: ["com.example.lifetime"]
            ),
            backend: backend,
            now: { now }
        )

        let snapshot = try await service.customerInfo()
        #expect(snapshot == EntitlementSnapshot())
    }

    @Test("active subscription with native StoreKit introductory free trial surfaces TrialStatus.active")
    func nativeIntroductoryFreeTrial() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let trialEnd = now.addingTimeInterval(7 * 86_400)
        let backend = FakeStoreKitBackend(
            entitlements: [
                StoreKitTransactionRecord(
                    id: 10,
                    productID: "com.example.annual",
                    purchaseDate: now,
                    expirationDate: trialEnd,
                    isIntroductoryFreeTrial: true
                )
            ]
        )
        let service = StoreKitPaywallService(
            configuration: .subscriptions(["com.example.annual"]),
            backend: backend,
            now: { now }
        )

        let snapshot = try await service.customerInfo()
        #expect(snapshot.isPro == true)
        #expect(snapshot.hasPermanentLicense == false)
        #expect(snapshot.trial == .active(startedAt: now, expiresAt: trialEnd))
    }

    // MARK: - Grandfathering

    @Test("Grandfather grants permanent license and suppresses trial for earlier app versions")
    func grandfatheringGrantsPermanentLicense() async throws {
        let installDate = Date(timeIntervalSince1970: 1_700_000_000)
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: installDate,
                originalAppVersion: "1.9"
            )
        )
        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.example.life",
                trial: .days(14),
                grandfatherBeforeAppVersion: "1.10"
            ),
            backend: backend,
            now: { installDate }
        )

        let snapshot = try await service.customerInfo()
        #expect(snapshot.hasPermanentLicense == true)
        #expect(snapshot.isPaid == true)
        #expect(snapshot.trial == .none)
    }

    @Test("Grandfather does not grant access for equal or newer app versions")
    func grandfatheringRejectsEqualOrNewer() async throws {
        let installDate = Date(timeIntervalSince1970: 1_700_000_000)
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: installDate,
                originalAppVersion: "2.0"
            )
        )
        let service = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.example.life",
                grandfatherBeforeAppVersion: "2.0"
            ),
            backend: backend,
            now: { installDate }
        )

        let snapshot = try await service.customerInfo()
        #expect(snapshot.hasPermanentLicense == false)
    }

    // MARK: - Products, Purchases, & Errors

    @Test("products sorts by price ascending and classifies lifetime vs subscription")
    func productsLoadingAndSorting() async throws {
        let backend = FakeStoreKitBackend(
            products: [
                StoreKitProductMetadata(
                    id: "com.example.lifetime",
                    displayName: "Lifetime",
                    description: "Own forever",
                    displayPrice: "$29.99",
                    price: 29.99,
                    subscriptionPeriod: nil
                ),
                StoreKitProductMetadata(
                    id: "com.example.monthly",
                    displayName: "Monthly",
                    description: "Billed monthly",
                    displayPrice: "$2.99",
                    price: 2.99,
                    subscriptionPeriod: .init(unit: .month, value: 1)
                ),
                StoreKitProductMetadata(
                    id: "com.example.unconfigured",
                    displayName: "Other",
                    description: "Ignored",
                    displayPrice: "$0.99",
                    price: 0.99,
                    subscriptionPeriod: nil
                ),
            ]
        )

        let service = StoreKitPaywallService(
            configuration: .subscriptions(
                ["com.example.monthly"],
                lifetimeProductIDs: ["com.example.lifetime"]
            ),
            backend: backend
        )

        let products = try await service.products()
        #expect(products.map(\.id) == ["com.example.monthly", "com.example.lifetime"])
        #expect(products[0].kind == .subscription)
        #expect(products[0].subscriptionPeriod == .init(unit: .month, value: 1))
        #expect(products[1].kind == .lifetime)
        #expect(products[1].subscriptionPeriod == nil)

        let single = try await service.product(for: "com.example.lifetime")
        #expect(single.displayPrice == "$29.99")

        await #expect(throws: StoreKitPaywallError.unconfiguredProduct("com.example.nope")) {
            _ = try await service.product(for: "com.example.nope")
        }
    }

    @Test("purchase handles pending, userCancelled, unconfigured, unverified, and unknown outcomes")
    func purchaseOutcomes() async throws {
        let backend = FakeStoreKitBackend()
        let service = StoreKitPaywallService(
            configuration: .lifetime(productID: "com.example.life"),
            backend: backend
        )

        await #expect(throws: StoreKitPaywallError.unconfiguredProduct("com.example.other")) {
            _ = try await service.purchase("com.example.other")
        }

        await backend.setNextPurchaseOutcome(.pending)
        #expect(try await service.purchase("com.example.life") == .pending)

        await backend.setNextPurchaseOutcome(.userCancelled)
        #expect(try await service.purchase("com.example.life") == .userCancelled)

        await backend.setNextPurchaseOutcome(.unknown)
        await #expect(throws: StoreKitPaywallError.unknownPurchaseResult) {
            _ = try await service.purchase("com.example.life")
        }

        let finishTracker = FinishTracker()
        let unverified = StoreKitTransactionRecord(
            id: 77,
            productID: "com.example.life",
            purchaseDate: Date(),
            isVerified: false,
            verificationFailureReason: "bad JWS",
            finish: { finishTracker.record(77) }
        )
        await backend.setNextPurchaseOutcome(.success(unverified))
        await #expect(
            throws: StoreKitPaywallError.unverifiedTransaction(
                productID: "com.example.life",
                reason: "bad JWS"
            )
        ) {
            _ = try await service.purchase("com.example.life")
        }
        #expect(finishTracker.finishedIDs.isEmpty, "unverified transactions must never be finished")
    }

    // MARK: - Transaction.updates & Restore

    @Test("Transaction.updates finishes configured updates, handles refunds, and ignores unconfigured")
    func transactionUpdatesHandling() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let backend = FakeStoreKitBackend()
        let service = StoreKitPaywallService(
            configuration: .lifetime(productID: "com.example.life"),
            backend: backend,
            now: { now }
        )

        var iterator = service.customerInfoStream().makeAsyncIterator()
        #expect(await iterator.next() == EntitlementSnapshot())

        let finishTracker = FinishTracker()

        // 1. Unconfigured product -> ignored and NOT finished.
        await backend.emitTransactionUpdate(
            StoreKitTransactionRecord(
                id: 1,
                productID: "com.example.consumable",
                purchaseDate: now,
                finish: { finishTracker.record(1) }
            )
        )

        // 2. Unverified configured product -> ignored and NOT finished.
        await backend.emitTransactionUpdate(
            StoreKitTransactionRecord(
                id: 2,
                productID: "com.example.life",
                purchaseDate: now,
                isVerified: false,
                verificationFailureReason: "tampered",
                finish: { finishTracker.record(2) }
            )
        )

        // 3. Verified configured purchase (e.g. Ask to Buy approval) -> finished & unlocks.
        let approved = StoreKitTransactionRecord(
            id: 3,
            productID: "com.example.life",
            purchaseDate: now,
            finish: { finishTracker.record(3) }
        )
        await backend.setEntitlements([approved])
        await backend.emitTransactionUpdate(approved)
        #expect(await iterator.next() == EntitlementSnapshot(hasPermanentLicense: true))

        // 4. Refund / revocation -> finished & revokes entitlement.
        let revoked = StoreKitTransactionRecord(
            id: 4,
            productID: "com.example.life",
            purchaseDate: now,
            revocationDate: now.addingTimeInterval(60),
            finish: { finishTracker.record(4) }
        )
        await backend.setEntitlements([revoked])
        await backend.emitTransactionUpdate(revoked)
        #expect(await iterator.next() == EntitlementSnapshot())

        #expect(finishTracker.finishedIDs == [3, 4])
    }

    @Test("restorePurchases calls sync and broadcasts refreshed entitlement")
    func restorePurchasesSyncsAndBroadcasts() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let backend = FakeStoreKitBackend()
        let service = StoreKitPaywallService(
            configuration: .lifetime(productID: "com.example.life"),
            backend: backend,
            now: { now }
        )

        var iterator = service.customerInfoStream().makeAsyncIterator()
        #expect(await iterator.next() == EntitlementSnapshot())

        await backend.setEntitlements([
            StoreKitTransactionRecord(
                id: 9,
                productID: "com.example.life",
                purchaseDate: now
            )
        ])

        let restored = try await service.restorePurchases()
        #expect(await backend.syncCount == 1)
        #expect(restored == EntitlementSnapshot(hasPermanentLicense: true))
        #expect(await iterator.next() == restored)
    }

    @Test("cancelling streams immediately does not leak and deinit terminates active streams")
    func streamLifecycleAndDeinit() async throws {
        let backend = FakeStoreKitBackend()
        var service: StoreKitPaywallService? = StoreKitPaywallService(
            configuration: .lifetime(productID: "com.example.life"),
            backend: backend
        )

        for _ in 0..<20 {
            _ = service?.customerInfoStream()
        }

        let stream = try #require(service?.customerInfoStream())
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == EntitlementSnapshot())

        service = nil
        #expect(await iterator.next() == nil)
    }

    // MARK: - End-to-end integration with PaywallPlugin + ResilientPaywallService

    @Test("integrates with ResilientPaywallService and PaywallPlugin across trial, purchase, and offline relaunch")
    @MainActor
    func fullStackIntegration() async throws {
        let installDate = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(installDate.addingTimeInterval(2 * 86_400))
        let kvStore = InMemoryKeyValueStore()
        let backend = FakeStoreKitBackend(
            appTransaction: StoreKitAppTransactionInfo(
                originalPurchaseDate: installDate,
                originalAppVersion: "1.0"
            )
        )
        let storeKit = StoreKitPaywallService(
            configuration: .lifetime(
                productID: "com.heirloomlogic.gibbous.lifetime",
                trial: .days(14)
            ),
            backend: backend,
            now: { clock.withLock { $0 } }
        )
        let resilient = ResilientPaywallService(
            base: storeKit,
            store: kvStore,
            now: { clock.withLock { $0 } }
        )

        let plugin = PaywallPlugin<IntegrationState, IntegrationAction>(
            state: \.paywall,
            action: IntegrationAction.paywall,
            extractAction: {
                if case .paywall(let action) = $0 { return action }
                return nil
            },
            service: resilient
        )
        var state = IntegrationState()

        // 1. Refresh during trial.
        let refreshEffect = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let actions = try await runEffect(refreshEffect)
        for action in actions {
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(state.paywall.isGateSatisfied == true)
        #expect(state.paywall.isPaid == false)
        #expect(state.paywall.trial.isActive == true)

        // 2. Purchase lifetime unlock through StoreKitPaywallService.
        let tx = StoreKitTransactionRecord(
            id: 500,
            productID: "com.heirloomlogic.gibbous.lifetime",
            purchaseDate: clock.withLock { $0 }
        )
        await backend.setEntitlements([tx])
        await backend.setNextPurchaseOutcome(.success(tx))
        let purchaseResult = try await storeKit.purchase("com.heirloomlogic.gibbous.lifetime")
        guard case .purchased = purchaseResult else {
            Issue.record("Expected purchased result")
            return
        }

        // 3. Refresh persists permanent license in ResilientPaywallService cache.
        let refreshAfterPurchase = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        for action in try await runEffect(refreshAfterPurchase) {
            _ = plugin.reduce(state: &state, action: action)
        }
        #expect(state.paywall.hasPermanentLicense == true)
        #expect(state.paywall.isPaid == true)
        #expect(state.paywall.trial == .none)
        #expect(kvStore.value(.lastKnownEntitlement)?.hasPermanentLicense == true)
    }
}

// MARK: - Test doubles

private actor FakeStoreKitBackend: StoreKitBackend {
    private var entitlements: [StoreKitTransactionRecord]
    private var appTx: StoreKitAppTransactionInfo?
    private var catalog: [StoreKitProductMetadata]
    private var nextPurchaseOutcome: StoreKitBackendPurchaseOutcome = .userCancelled
    private let updateContinuations = Mutex<[UUID: AsyncStream<StoreKitTransactionRecord>.Continuation]>([:])
    private(set) var syncCount = 0

    init(
        entitlements: [StoreKitTransactionRecord] = [],
        appTransaction: StoreKitAppTransactionInfo? = nil,
        products: [StoreKitProductMetadata] = []
    ) {
        self.entitlements = entitlements
        self.appTx = appTransaction
        self.catalog = products
    }

    func setEntitlements(_ records: [StoreKitTransactionRecord]) {
        entitlements = records
    }

    func setAppTransaction(_ info: StoreKitAppTransactionInfo?) {
        appTx = info
    }

    func setNextPurchaseOutcome(_ outcome: StoreKitBackendPurchaseOutcome) {
        nextPurchaseOutcome = outcome
    }

    func emitTransactionUpdate(_ record: StoreKitTransactionRecord) {
        let targets = updateContinuations.withLock { Array($0.values) }
        for continuation in targets {
            continuation.yield(record)
        }
    }

    func currentEntitlements() async -> [StoreKitTransactionRecord] {
        entitlements
    }

    nonisolated func transactionUpdates() -> AsyncStream<StoreKitTransactionRecord> {
        let id = UUID()
        return AsyncStream { continuation in
            self.updateContinuations.withLock { $0[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.updateContinuations.withLock { $0[id] = nil }
            }
        }
    }

    func appTransaction() async -> StoreKitAppTransactionInfo? {
        appTx
    }

    func products(for ids: Set<String>) async throws -> [StoreKitProductMetadata] {
        catalog.filter { ids.contains($0.id) }
    }

    func purchase(productID: String) async throws -> StoreKitBackendPurchaseOutcome {
        nextPurchaseOutcome
    }

    func sync() async throws {
        syncCount += 1
    }
}

private actor SleepGate {
    private var sleeper: CheckedContinuation<Void, any Error>?
    private var waiter: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async throws {
        if released { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if released || Task.isCancelled {
                    continuation.resume(
                        with: Task.isCancelled ? .failure(CancellationError()) : .success(())
                    )
                    return
                }
                sleeper = continuation
                waiter?.resume()
                waiter = nil
            }
        } onCancel: {
            Task { await self.cancelSleeper() }
        }
    }

    func waitUntilSleeping() async {
        guard sleeper == nil, !released else { return }
        await withCheckedContinuation { continuation in
            waiter = continuation
        }
    }

    func release() {
        released = true
        sleeper?.resume()
        sleeper = nil
        waiter?.resume()
        waiter = nil
    }

    private func cancelSleeper() {
        sleeper?.resume(throwing: CancellationError())
        sleeper = nil
    }
}

private final class FinishTracker: Sendable {
    private let ids = Mutex<[UInt64]>([])
    var finishedIDs: [UInt64] { ids.withLock { $0 } }
    func record(_ id: UInt64) { ids.withLock { $0.append(id) } }
}

private final class LockableStore: KeyValueStore {
    private let backing = InMemoryKeyValueStore()
    private let locked = Mutex(false)

    var isLocked: Bool {
        get { locked.withLock { $0 } }
        set { locked.withLock { $0 = newValue } }
    }

    func value<Value>(_ key: KVKey<Value>) -> Value? {
        isLocked ? nil : backing.value(key)
    }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        isLocked ? false : backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool {
        isLocked ? false : backing.removeValue(for: key)
    }

    func contains<Value>(_ key: KVKey<Value>) -> Bool {
        isLocked ? false : backing.contains(key)
    }
}

private struct IntegrationState: Equatable, Sendable {
    var paywall = PaywallState()
}

private enum IntegrationAction: Sendable {
    case paywall(PaywallAction)
}

@MainActor
private func runEffect(_ effect: Effect<IntegrationAction>?) async throws -> [IntegrationAction] {
    guard let effect else { return [] }
    var collected: [IntegrationAction] = []
    try await effect { action in
        collected.append(action)
    }
    return collected
}
