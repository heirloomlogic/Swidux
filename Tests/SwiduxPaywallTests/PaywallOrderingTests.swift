import Foundation
import Swidux
import Synchronization
import Testing

@testable import SwiduxPaywall

@Suite("Paywall result ordering")
struct PaywallOrderingTests {
    @Test("independent shared-service reads supersede a plugin refresh only on success", arguments: [false, true])
    @MainActor
    func independentReadDoesNotStrandRefresh(newerSucceeds: Bool) async throws {
        let store = InMemoryKeyValueStore()
        let base = ConcurrentPaywallService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, maxAttempts: 1)
        let plugin = makePlugin(service: service)
        var state = TestState()
        let refresh = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: refresh) }
        defer { read.cancel() }
        try await base.waitForReads(1)

        let independent = Task { try? await service.customerInfo() }
        defer { independent.cancel() }
        try await base.waitForReads(2)
        await base.finishRead(2, fails: !newerSucceeds, snapshot: .init())
        _ = await independent.value
        await base.finishRead(1, snapshot: .init(isPro: true))
        for action in try await read.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(!state.paywall.isLoading)
        #expect(state.paywall.isPro == !newerSucceeds)
        #expect(state.paywall.error == nil)
        #expect(store.value(.lastKnownEntitlement)?.isPro == !newerSucceeds)
    }

    @Test("provider cancellation completes a current refresh cleanly without stranding loading or setting error")
    @MainActor
    func providerCancellationCompletesRefresh() async throws {
        let base = ConcurrentPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let effect = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: effect) }
        defer { read.cancel() }
        try await base.waitForReads(1)
        await base.finishRead(1, cancelled: true, snapshot: .init())
        let actions = try await read.value
        #expect(actions.count == 1)
        guard case .refreshCancelled = actions.first else {
            Issue.record("Expected refreshCancelled, got \(actions)")
            return
        }
        for action in actions {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(!state.paywall.isLoading)
        #expect(state.paywall.error == nil)
    }

    @Test("obsolete cancellation cannot finish a newer refresh")
    @MainActor
    func cancelledOlderRefreshPreservesNewerLoading() async throws {
        let base = ConcurrentPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let first = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let firstRead = Task { try await collectActions(from: first) }
        defer { firstRead.cancel() }
        try await base.waitForReads(1)
        let second = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let secondRead = Task { try await collectActions(from: second) }
        defer { secondRead.cancel() }
        try await base.waitForReads(2)
        firstRead.cancel()
        await base.finishRead(1, snapshot: .init())
        for action in try await firstRead.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isLoading)
        await base.finishRead(2, snapshot: .init(isPro: true))
        for action in try await secondRead.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro)
        #expect(!state.paywall.isLoading)
    }

    @Test("cancellation finishes loading even while the provider remains suspended")
    @MainActor
    func cancellationDoesNotWaitForProvider() async throws {
        let base = ConcurrentPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let effect = try #require(plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo)))
        let (finished, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        let read = Task {
            try await effect { action in
                _ = plugin.reduce(state: &state, action: action)
                if !state.paywall.isLoading { continuation.yield(()) }
            }
        }
        defer { read.cancel() }
        try await base.waitForReads(1)
        read.cancel()
        let completedBeforeProvider = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = finished.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return false
            }
            let completed = await group.next() ?? false
            group.cancelAll()
            return completed
        }
        await base.finishRead(1, snapshot: .init(isPro: true))
        try await read.value
        continuation.finish()
        #expect(completedBeforeProvider)
        #expect(!state.paywall.isLoading)
        #expect(!state.paywall.isPro)
    }

    @Test("a cached stream seed cannot invalidate an in-flight live refresh", arguments: [false, true])
    @MainActor
    func cachedSeedCannotInvalidateLiveRefresh(liveIsPro: Bool) async throws {
        let store = InMemoryKeyValueStore()
        store.setValue(
            CachedEntitlement(isPro: !liveIsPro, hasPermanentLicense: false), for: .lastKnownEntitlement)
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        base.updates.finish()
        let service = ResilientPaywallService(base: base, store: store)
        let plugin = makePlugin(service: service)
        var state = TestState()
        let refresh = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: refresh) }
        defer { read.cancel() }
        try await base.waitForRead()

        let observation = plugin.reduce(state: &state, action: .paywall(.observeCustomerInfo))
        for action in try await collectActions(from: observation) {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro == !liveIsPro, "the cache still seeds the initial gate")
        #expect(state.paywall.isLoading, "a provisional seed does not complete the pending refresh")
        await base.finishRead(snapshot: .init(isPro: liveIsPro))
        for action in try await read.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro == liveIsPro)
        #expect(!state.paywall.isLoading)
        #expect(store.value(.lastKnownEntitlement)?.isPro == liveIsPro)
    }

    @Test("a delayed cached seed cannot replace an already resolved live entitlement")
    @MainActor
    func delayedSeedCannotOverwriteLiveResult() async throws {
        let store = InMemoryKeyValueStore()
        store.setValue(CachedEntitlement(isPro: false, hasPermanentLicense: false), for: .lastKnownEntitlement)
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        base.updates.finish()
        let plugin = makePlugin(service: ResilientPaywallService(base: base, store: store))
        var state = TestState()
        let refresh = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: refresh) }
        defer { read.cancel() }
        try await base.waitForRead()
        let observation = plugin.reduce(state: &state, action: .paywall(.observeCustomerInfo))
        let seededActions = try await collectActions(from: observation)

        await base.finishRead(snapshot: .init(isPro: true))
        for action in try await read.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        for action in seededActions {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro)
    }

    @Test("a cached fallback still completes a failed live refresh after seeding")
    @MainActor
    func cacheFallbackCompletesRefresh() async throws {
        let store = InMemoryKeyValueStore()
        store.setValue(CachedEntitlement(isPro: true, hasPermanentLicense: false), for: .lastKnownEntitlement)
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        base.updates.finish()
        let service = ResilientPaywallService(base: base, store: store, maxAttempts: 1)
        let plugin = makePlugin(service: service)
        var state = TestState()
        let refresh = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: refresh) }
        defer { read.cancel() }
        try await base.waitForRead()
        let observation = plugin.reduce(state: &state, action: .paywall(.observeCustomerInfo))
        for action in try await collectActions(from: observation) {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        await base.finishRead(fails: true)
        let actions = try await read.value
        for action in actions {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(!actions.isEmpty)
        #expect(state.paywall.isPro)
        #expect(!state.paywall.isLoading)
        #expect(state.paywall.error == nil)
    }

    @Test("an old refresh cannot overwrite a paid update or attach a stale error", arguments: [false, true])
    @MainActor
    func refreshCannotOverwriteNewerUpdate(fails: Bool) async throws {
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let effect = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: effect) }
        defer { read.cancel() }
        try await base.waitForRead()

        _ = plugin.reduce(state: &state, action: .paywall(.customerInfoUpdated(.init(isPro: true))))
        await base.finishRead(fails: fails)
        let actions = try await read.value
        for action in actions {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro)
        #expect(state.paywall.error == nil)
        #expect(!state.paywall.isLoading)
    }

    @Test("an old refresh cannot undo a newer restore")
    @MainActor
    func refreshCannotOverwriteRestore() async throws {
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let effect = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: effect) }
        defer { read.cancel() }
        try await base.waitForRead()

        let restore = plugin.reduce(state: &state, action: .paywall(.restorePurchases))
        for action in try await collectActions(from: restore) {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        await base.finishRead()
        for action in try await read.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro)
    }

    @Test(
        "a refresh started during a restore cannot supersede the restore's result or error",
        arguments: [false, true], [false, true]
    )
    @MainActor
    func laterRefreshCannotSupersedeRestore(resilient: Bool, restoreFails: Bool) async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let service: any PaywallService =
            resilient ? ResilientPaywallService(base: base, store: store, maxAttempts: 1) : base
        let plugin = makePlugin(service: service)
        var state = TestState()
        let restore = plugin.reduce(state: &state, action: .paywall(.restorePurchases))
        let restoreRun = Task { try await collectActions(from: restore) }
        defer { restoreRun.cancel() }
        try await base.waitForRestore()

        // The user closes the sheet while the restore is still in flight.
        let refresh = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let refreshRun = Task { try await collectActions(from: refresh) }
        defer { refreshRun.cancel() }
        try await base.waitForRead()
        await base.finishRead(snapshot: .init(isPro: false))
        for action in try await refreshRun.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(!state.paywall.isLoading, "a newer result releases the spinner; the restore can still land")

        await base.finishRestore(fails: restoreFails, snapshot: .init(isPro: true))
        for action in try await restoreRun.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro == !restoreFails)
        #expect((state.paywall.error != nil) == restoreFails)
        #expect(!state.paywall.isLoading)
        if resilient {
            #expect(store.value(.lastKnownEntitlement)?.isPro == !restoreFails)
        }
    }

    @Test("a restore holds loading until it finishes when nothing newer lands")
    @MainActor
    func restoreHoldsLoadingUntilItFinishes() async throws {
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let restore = plugin.reduce(state: &state, action: .paywall(.restorePurchases))
        let restoreRun = Task { try await collectActions(from: restore) }
        defer { restoreRun.cancel() }
        try await base.waitForRestore()
        #expect(state.paywall.isLoading)

        await base.finishRestore(snapshot: .init(isPro: true))
        for action in try await restoreRun.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro)
        #expect(!state.paywall.isLoading)
    }

    @Test("a restore that never returns cannot pin loading once a newer result lands")
    @MainActor
    func hungRestoreDoesNotPinLoading() async throws {
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let restore = plugin.reduce(state: &state, action: .paywall(.restorePurchases))
        let restoreRun = Task { try await collectActions(from: restore) }
        defer { restoreRun.cancel() }
        try await base.waitForRestore()

        // The user gives up on the restore and pulls to refresh.
        let refresh = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let refreshRun = Task { try await collectActions(from: refresh) }
        defer { refreshRun.cancel() }
        try await base.waitForRead()
        await base.finishRead(snapshot: .init(isPro: true))
        for action in try await refreshRun.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(state.paywall.isPro)
        #expect(!state.paywall.isLoading, "the spinner must not wait on a restore nothing will finish")

        restoreRun.cancel()
        await base.finishRestore(fails: true)
        _ = try await restoreRun.value
    }

    @Test("a stream update after a restore began outranks its snapshot but not its error", arguments: [false, true])
    @MainActor
    func streamUpdateOutranksRestoreSnapshot(restoreFails: Bool) async throws {
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let restore = plugin.reduce(state: &state, action: .paywall(.restorePurchases))
        let restoreRun = Task { try await collectActions(from: restore) }
        defer { restoreRun.cancel() }
        try await base.waitForRestore()

        // A refund lands through the provider's live feed while the restore runs.
        let observation = plugin.reduce(state: &state, action: .paywall(.observeCustomerInfo))
        base.updates.yield(.init(isPro: false))
        base.updates.finish()
        for action in try await collectActions(from: observation) {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }

        await base.finishRestore(fails: restoreFails, snapshot: .init(isPro: true))
        for action in try await restoreRun.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(!state.paywall.isPro, "the stream's newer state stands")
        #expect((state.paywall.error != nil) == restoreFails, "a failed restore still reports its error")
        #expect(!state.paywall.isLoading)
    }

    @Test("a cancelled refresh ignores a provider success and finishes its own loading")
    @MainActor
    func cancelledRefreshDoesNotPublishSnapshot() async throws {
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = makePlugin(service: base)
        var state = TestState()
        let effect = plugin.reduce(state: &state, action: .paywall(.refreshCustomerInfo))
        let read = Task { try await collectActions(from: effect) }
        defer { read.cancel() }
        try await base.waitForRead()
        read.cancel()
        await base.finishRead(snapshot: .init(isPro: true))
        for action in try await read.value {
            _ = plugin.reduce(state: &state, action: .paywall(action))
        }
        #expect(!state.paywall.isPro)
        #expect(!state.paywall.isLoading)
        #expect(state.paywall.error == nil)
    }

    @Test("an old live read cannot overwrite the streamed cache")
    func refreshCannotOverwriteStreamCache() async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, seedsFromCache: false)
        let read = Task { try await service.customerInfo() }
        defer { read.cancel() }
        try await base.waitForRead()
        var iterator = service.customerInfoStream().makeAsyncIterator()
        base.updates.yield(.init(isPro: true))
        #expect(await iterator.next()?.isPro == true)

        await base.finishRead()
        #expect(try await read.value.isPro)
        #expect(store.value(.lastKnownEntitlement)?.isPro == true)
        base.updates.finish()
    }

    @Test("an old live read cannot overwrite the restored cache")
    func refreshCannotOverwriteRestoreCache() async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store)
        let read = Task { try await service.customerInfo() }
        defer { read.cancel() }
        try await base.waitForRead()
        _ = try await service.restorePurchases()
        await base.finishRead()
        #expect(try await read.value.isPro)
        #expect(store.value(.lastKnownEntitlement)?.isPro == true)
    }

    @Test("a read started during a restore cannot discard the restored entitlement")
    func laterReadCannotSupersedeRestoreCache() async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, maxAttempts: 1)
        let restore = Task { try await service.restorePurchases() }
        defer { restore.cancel() }
        try await base.waitForRestore()
        let read = Task { await service.currentSnapshot() }
        defer { read.cancel() }
        try await base.waitForRead()
        await base.finishRead(snapshot: .init(isPro: false))
        #expect(await !read.value.isPro)

        await base.finishRestore(snapshot: .init(isPro: true))
        #expect(try await restore.value == EntitlementSnapshot(isPro: true))
        #expect(store.value(.lastKnownEntitlement)?.isPro == true)
    }

    @Test("a read or restore begun before clearCache cannot write the previous account back")
    func clearCacheSupersedesInFlightRequests() async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, maxAttempts: 1)
        let read = Task { try await service.customerInfo() }
        defer { read.cancel() }
        try await base.waitForRead()
        let restore = Task { try await service.restorePurchases() }
        defer { restore.cancel() }
        try await base.waitForRestore()

        service.clearCache()
        await base.finishRead(snapshot: .init(isPro: true))
        await base.finishRestore(snapshot: .init(isPro: true))
        await #expect(throws: (any Error).self) { try await read.value }
        await #expect(throws: (any Error).self) { try await restore.value }
        #expect(store.value(.lastKnownEntitlement) == nil)
    }

    @Test("a stream event after a restore began keeps the cache over the restore's snapshot")
    func streamEventOutranksRestoreCache() async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, seedsFromCache: false)
        var iterator = service.customerInfoStream().makeAsyncIterator()
        let restore = Task { try await service.restorePurchases() }
        defer { restore.cancel() }
        try await base.waitForRestore()
        base.updates.yield(.init(isPro: false))
        _ = await iterator.next()

        await base.finishRestore(snapshot: .init(isPro: true))
        let restored = try await restore.value
        #expect(!restored.isPro)
        #expect(restored.source == .cache)
        #expect(store.value(.lastKnownEntitlement)?.isPro == false)
        base.updates.finish()
    }

    @Test(
        "pre-clear stream stays fenced across clearCache while a fresh post-clear stream resumes after read"
    )
    func clearCacheFencesStreamUntilANewRead() async throws {
        let store = InMemoryKeyValueStore()
        let base = StreamFenceBaseService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, seedsFromCache: false)
        var preClearIterator = service.customerInfoStream().makeAsyncIterator()
        let preClearStream = try await base.nextStream()
        defer { preClearStream.finish() }

        // Account A's lifetime license, produced before the sign-out, reaches
        // the decorator only after the clear. Nothing marks it as A's.
        #expect(service.clearCache())
        preClearStream.yield(.init(isPro: true, hasPermanentLicense: true))
        #expect(await preClearIterator.next()?.hasPermanentLicense == true, "stream events are still forwarded")
        #expect(store.value(.lastKnownEntitlement) == nil)

        // A read begun after the clear speaks for the new account and unfences
        // streams opened in the current epoch, while preClearIterator stays fenced.
        await base.setNextRead(.init())
        _ = try await service.customerInfo()
        #expect(store.value(.lastKnownEntitlement)?.isPro == false)

        // Pre-clear stream stays permanently fenced even after unfencing.
        preClearStream.yield(.init(isPro: true, hasPermanentLicense: true))
        _ = await preClearIterator.next()
        #expect(store.value(.lastKnownEntitlement)?.isPro == false)

        // Fresh post-clear stream persists consecutive events after unfencing.
        var postIterator = service.customerInfoStream().makeAsyncIterator()
        let postStream = try await base.nextStream()
        defer { postStream.finish() }
        postStream.yield(.init(isPro: true))
        _ = await postIterator.next()
        #expect(store.value(.lastKnownEntitlement)?.isPro == true)
        preClearStream.finish()
        postStream.finish()
    }

    @Test("post-clear stream opened after clearCache persists multiple consecutive events once unfenced")
    func postClearStreamPersistsMultipleEventsAfterUnfencing() async throws {
        let kvStore = InMemoryKeyValueStore()
        let base = StreamFenceBaseService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: kvStore, seedsFromCache: false)

        #expect(service.clearCache() == true)
        var iterator = service.customerInfoStream().makeAsyncIterator()
        let stream = try await base.nextStream()
        defer { stream.finish() }

        // Fenced before a post-clear read.
        stream.yield(EntitlementSnapshot(isPro: true))
        _ = await iterator.next()
        #expect(kvStore.value(.lastKnownEntitlement) == nil)

        // Unfence with a post-clear read.
        await base.setNextRead(EntitlementSnapshot(isPro: false))
        _ = try await service.customerInfo()
        #expect(kvStore.value(.lastKnownEntitlement)?.isPro == false)

        // Consecutive events on this already-open stream must keep persisting (no deadlock).
        stream.yield(EntitlementSnapshot(isPro: true))
        _ = await iterator.next()
        #expect(kvStore.value(.lastKnownEntitlement)?.isPro == true)

        stream.yield(EntitlementSnapshot(isPro: false, hasPermanentLicense: true))
        _ = await iterator.next()
        #expect(kvStore.value(.lastKnownEntitlement)?.hasPermanentLicense == true)

        stream.finish()
    }

    @Test("concurrent restorePurchases failure does not clear an in-flight refreshCustomerInfo")
    @MainActor
    func restoreFailurePreservesConcurrentRefreshRead() async throws {
        let base = SuspendedPaywallService(suspendsRestore: true)
        defer { Task { await base.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let action) = $0 { action } else { nil } },
            service: base,
            openURL: { _ in }
        )
        let testStore = TestStore(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        try testStore.send(.paywall(.refreshCustomerInfo)) {
            $0.paywall.isLoading = true
        }
        try await base.waitForRead()

        try testStore.send(.paywall(.restorePurchases))
        try await base.waitForRestore()

        // Restore fails first: must NOT clear currentRead or drop the in-flight refresh.
        await base.finishRestore(fails: true)
        _ = try await testStore.receive(
            timeout: .seconds(10),
            description: "restore refreshFailed",
            matching: {
                if case .paywall(.refreshFailed) = $0 { return true }
                return false
            },
            assert: {
                $0.paywall.error = SuspendedPaywallService.ReadError.failed.errorDescription
            }
        )
        #expect(testStore.state.paywall.isLoading == true)

        await base.finishRead(snapshot: EntitlementSnapshot(isPro: true))
        try await testStore.receive(
            timeout: .seconds(10),
            description: "refresh completed after restore failure",
            matching: {
                if case .paywall(.customerInfoUpdated(let snapshot)) = $0 {
                    return snapshot == EntitlementSnapshot(isPro: true)
                }
                return false
            },
            assert: {
                $0.paywall.isPro = true
                $0.paywall.isLoading = false
                $0.paywall.error = nil
            }
        )
        try await testStore.finish(timeout: .seconds(10))
    }

    @Test("cancellation preserves the cache when a provider ignores cancellation")
    func cancelledReadDoesNotPersist() async throws {
        let store = InMemoryKeyValueStore()
        store.setValue(CachedEntitlement(isPro: true, hasPermanentLicense: false), for: .lastKnownEntitlement)
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store)
        let read = Task { try await service.customerInfo() }
        defer { read.cancel() }
        try await base.waitForRead()
        read.cancel()
        await base.finishRead()
        #expect(try await read.value.isPro)
        #expect(store.value(.lastKnownEntitlement)?.isPro == true)
    }

    @Test("Store.cancelEffects clears isObservingCustomerInfo synchronously and re-observing isolates the old stream")
    @MainActor
    func cancelEffectsAndImmediateReobserveIsolatesOldStream() async throws {
        let service = MultiStreamPaywallService()
        defer { Task { await service.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let a) = $0 { a } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let store = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }

        store.send(.paywall(.observeCustomerInfo))
        #expect(plugin.isObservingCustomerInfo)
        let stream1 = try await service.nextStream()
        stream1.yield(EntitlementSnapshot(isPro: true))
        try await pollUntil { store.paywall.isPro }

        // Cancel and immediately re-observe before the old stream task exits.
        store.cancelEffects()
        #expect(!plugin.isObservingCustomerInfo)

        store.send(.paywall(.observeCustomerInfo))
        #expect(plugin.isObservingCustomerInfo)
        let stream2 = try await service.nextStream()

        // Start a restore while stream 2 is active so we can verify stream 1 cannot outrank it.
        store.send(.paywall(.restorePurchases))
        try await service.waitForRestore()

        // Old stream emits a conflicting live snapshot and then exits.
        stream1.yield(EntitlementSnapshot(isPro: false))
        stream1.finish()
        try await service.waitForTermination(ofStreamAt: 0)

        #expect(plugin.isObservingCustomerInfo, "old stream exit must not clear new observation guard")
        #expect(store.paywall.isPro, "old stream update must not overwrite state")

        // Restore completes with permanent license — old stream must not have outranked it.
        await service.finishRestore(snapshot: EntitlementSnapshot(isPro: true, hasPermanentLicense: true))
        try await pollUntil { !store.paywall.isLoading }
        #expect(store.paywall.hasPermanentLicense)

        // New stream continues delivering updates and clears observation when it finishes.
        stream2.yield(EntitlementSnapshot(isPro: false, hasPermanentLicense: true))
        try await pollUntil { !store.paywall.isPro }
        #expect(plugin.isObservingCustomerInfo)

        stream2.finish()
        try await pollUntil { !plugin.isObservingCustomerInfo }
    }

    @Test("immediate cancelEffects after observeCustomerInfo prevents buffered snapshots from sticking")
    @MainActor
    func immediateCancelEffectsPreventsStuckObservation() async throws {
        let service = MultiStreamPaywallService()
        defer { Task { await service.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let a) = $0 { a } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let store = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }

        store.send(.paywall(.observeCustomerInfo))
        store.cancelEffects()
        #expect(!plugin.isObservingCustomerInfo)

        store.send(.paywall(.observeCustomerInfo))
        #expect(plugin.isObservingCustomerInfo)
        let stream = try await service.nextStream()
        stream.yield(EntitlementSnapshot(isPro: true))
        try await pollUntil { store.paywall.isPro }
        #expect(plugin.isObservingCustomerInfo)
        stream.finish()
        try await pollUntil { !plugin.isObservingCustomerInfo }
    }

    @Test("rapid observeCustomerInfo followed by cancelEffects or reset never calls customerInfoStream")
    @MainActor
    func rapidObserveAndCancelEffectsNeverCreatesSpuriousStream() async throws {
        let service = MultiStreamPaywallService()
        defer { Task { await service.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let a) = $0 { a } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let store = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        defer { store.cancelEffects() }

        for iteration in 0..<25 {
            store.send(.paywall(.observeCustomerInfo))
            if iteration.isMultiple(of: 2) {
                store.cancelEffects()
            } else {
                store.send(.paywall(.reset))
            }
            #expect(!plugin.isObservingCustomerInfo)
        }
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(service.streamCallCount == 0)
        #expect(!plugin.isObservingCustomerInfo)
    }

    @Test("cancelEffects clears in-flight refresh loading and preserves hasResolved across subsequent cacheSeed")
    @MainActor
    func cancelEffectsClearsRefreshLoadingAndPreservesHasResolved() async throws {
        let store = InMemoryKeyValueStore()
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: store, maxAttempts: 1)
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let a) = $0 { a } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let appStore = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        defer { appStore.cancelEffects() }

        // Resolve once as Pro so the cache and `hasResolved` are populated.
        appStore.send(.paywall(.refreshCustomerInfo))
        try await base.waitForRead()
        await base.finishRead(snapshot: EntitlementSnapshot(isPro: true))
        try await pollUntil { appStore.paywall.isPro && !appStore.paywall.isLoading }

        // Start a second refresh, then cancel all effects mid-flight.
        appStore.send(.paywall(.refreshCustomerInfo))
        #expect(appStore.paywall.isLoading == true)
        try await base.waitForRead()
        appStore.cancelEffects()
        #expect(appStore.paywall.isLoading == false)

        // Mutate Keychain cache behind the scenes to free, then re-observe;
        // because `hasResolved` survived `cancelEffects()`, the `.cacheSeed`
        // must not overwrite the already-resolved live Pro entitlement.
        base.updates.finish()
        _ = store.setValue(
            CachedEntitlement(isPro: false, hasPermanentLicense: false),
            for: .lastKnownEntitlement
        )
        appStore.send(.paywall(.observeCustomerInfo))
        try await pollUntil { !plugin.isObservingCustomerInfo }
        #expect(appStore.paywall.isPro == true)
        #expect(appStore.paywall.isLoading == false)
        await base.finishRead(snapshot: EntitlementSnapshot(isPro: false))
    }

    @Test("Store reset cancels in-flight observation and refresh without stranding loading")
    @MainActor
    func storeResetCancelsInFlightWork() async throws {
        let base = SuspendedPaywallService()
        defer { Task { await base.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let a) = $0 { a } else { nil } },
            service: base,
            openURL: { _ in }
        )
        let appStore = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        defer { appStore.cancelEffects() }

        appStore.send(.paywall(.observeCustomerInfo))
        appStore.send(.paywall(.refreshCustomerInfo))
        try await base.waitForRead()
        #expect(appStore.paywall.isLoading == true)
        #expect(plugin.isObservingCustomerInfo == true)

        appStore.send(.paywall(.reset))
        #expect(appStore.state.paywall == PaywallState())
        #expect(appStore.paywall.isLoading == false)
        #expect(plugin.isObservingCustomerInfo == false)

        // Old suspended read finishing later must not mutate the reset state.
        await base.finishRead(snapshot: EntitlementSnapshot(isPro: true))
        let idle = try await appStore.waitForEffects(timeout: .seconds(10))
        #expect(idle)
        #expect(appStore.paywall.isPro == false)
        #expect(appStore.paywall.isLoading == false)
    }

    @Test("back-to-back refresh then reset cancels all reads and finishes cleanly in TestStore")
    @MainActor
    func backToBackRefreshThenResetCompletesCleanly() async throws {
        let service = CancellableSleepingReadPaywallService()
        defer { Task { await service.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let action) = $0 { action } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let testStore = TestStore(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        try testStore.send(.paywall(.refreshCustomerInfo)) {
            $0.paywall.isLoading = true
        }
        try await service.waitForStarts(1)

        // Second refresh cancels the first via PaywallRefreshEffectID(cancelInFlight: true).
        try testStore.send(.paywall(.refreshCustomerInfo))
        try await service.waitForStarts(2)

        try testStore.send(.paywall(.reset)) {
            $0.paywall = PaywallState()
        }
        _ = try await testStore.receive(timeout: .seconds(10), description: "reset refreshCancelled") {
            if case .paywall(.refreshCancelled) = $0 { return true }
            return false
        }
        try await testStore.finish(timeout: .seconds(10))
    }

    @Test("re-entrant cancelEffects preserves cancelledAwaitingReport so refreshCancelled clears isLoading")
    @MainActor
    func doubleCancelEffectsPreservesCancelledAwaitingReport() async throws {
        let service = SuspendedPaywallService()
        defer { Task { await service.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let action) = $0 { action } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let reentrant = ReentrantCancelPlugin()
        let appStore = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin, reentrant]
        )
        reentrant.store = appStore

        appStore.send(.paywall(.refreshCustomerInfo))
        try await service.waitForRead()
        #expect(appStore.paywall.isLoading == true)

        appStore.cancelEffects()
        #expect(appStore.paywall.isLoading == false)

        await service.finishRead(snapshot: EntitlementSnapshot(isPro: true))
    }

    @Test("reset with synchronous didReduce re-observe keeps new observation stream alive")
    @MainActor
    func resetWithSynchronousReobserveInDidReduceKeepsNewStreamAlive() async throws {
        let service = MultiStreamPaywallService()
        defer { Task { await service.releaseAll() } }
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let action) = $0 { action } else { nil } },
            service: service,
            openURL: { _ in }
        )
        let reobserver = ReobserveOnResetPlugin()
        let appStore = Store(
            initialState: StreamLifecycleRoot(),
            reducer: { _, _ in nil },
            plugins: [plugin, reobserver]
        )
        reobserver.store = appStore
        defer { appStore.cancelEffects() }

        appStore.send(.paywall(.observeCustomerInfo))
        #expect(plugin.isObservingCustomerInfo == true)
        let stream1 = try await service.nextStream()
        stream1.yield(EntitlementSnapshot(isPro: true))
        try await pollUntil { appStore.paywall.isPro }

        appStore.send(.paywall(.reset))
        #expect(plugin.isObservingCustomerInfo == true)
        let stream2 = try await service.nextStream()

        stream2.yield(EntitlementSnapshot(isPro: false, hasPermanentLicense: true))
        try await pollUntil { appStore.paywall.hasPermanentLicense }
        #expect(plugin.isObservingCustomerInfo == true)

        // Old stream must stay isolated even after .customerInfoStreamEnded drained.
        stream1.yield(EntitlementSnapshot(isPro: true))
        stream1.finish()
        try await service.waitForTermination(ofStreamAt: 0)
        #expect(appStore.paywall.isPro == false)
        #expect(plugin.isObservingCustomerInfo == true)

        stream2.finish()
        try await pollUntil { !plugin.isObservingCustomerInfo }
    }

    @Test("pre-clear customerInfoStream cannot overwrite post-clear Keychain cache even after unfencing")
    func preClearStreamNeverWritesCacheAfterUnfencing() async throws {
        let kvStore = InMemoryKeyValueStore()
        let base = StreamFenceBaseService()
        defer { Task { await base.releaseAll() } }
        let service = ResilientPaywallService(base: base, store: kvStore, seedsFromCache: false)

        // Open pre-clear stream 1 (openedEpoch == 0) and consume one initial item so it is running.
        var iter1 = service.customerInfoStream().makeAsyncIterator()
        let stream1 = try await base.nextStream()
        defer { stream1.finish() }
        stream1.yield(EntitlementSnapshot(isPro: false))
        _ = await iter1.next()

        // Clear cache and then unfence the stream gate with a post-clear customerInfo() read.
        #expect(service.clearCache() == true)
        await base.setNextRead(EntitlementSnapshot(isPro: false))
        let postClearRead = try await service.customerInfo()
        #expect(postClearRead == EntitlementSnapshot(isPro: false))

        // Pre-clear stream 1 now emits Account A's stale isPro = true after unfencing.
        // Because stream 1 opened in epoch 0, it must never overwrite Keychain cache.
        stream1.yield(EntitlementSnapshot(isPro: true))
        _ = await iter1.next()
        let persistedAfterOldStream = kvStore.value(.lastKnownEntitlement)
        #expect(persistedAfterOldStream?.isPro == false)

        // A fresh post-clear stream opened after clearCache() persists normally after unfencing.
        var iter2 = service.customerInfoStream().makeAsyncIterator()
        let stream2 = try await base.nextStream()
        defer { stream2.finish() }
        stream2.yield(EntitlementSnapshot(isPro: true, hasPermanentLicense: true))
        _ = await iter2.next()
        #expect(kvStore.value(.lastKnownEntitlement)?.hasPermanentLicense == true)
        #expect(kvStore.value(.lastKnownEntitlement)?.isPro == true)

        stream1.finish()
        stream2.finish()
    }

    @Test("dismiss immediately followed by reset cancels dismiss refresh without leaking state")
    @MainActor
    func dismissThenResetCancelsDismissRefresh() async throws {
        let kvStore = InMemoryKeyValueStore()
        let base = MockPaywallService(isPro: true)
        let resilient = ResilientPaywallService(base: base, store: kvStore)
        let plugin = PaywallPlugin<StreamLifecycleRoot, StreamLifecycleAction>(
            state: \.paywall,
            action: StreamLifecycleAction.paywall,
            extractAction: { if case .paywall(let a) = $0 { a } else { nil } },
            service: resilient,
            openURL: { _ in }
        )
        let testStore = TestStore(
            initialState: StreamLifecycleRoot(paywall: PaywallState(requestedReason: "pro_feature")),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )

        try testStore.send(.paywall(.dismiss)) {
            $0.paywall.requestedReason = nil
        }
        try testStore.send(.paywall(.reset)) {
            $0.paywall = PaywallState()
        }
        try await testStore.finish(timeout: .seconds(10))
        #expect(testStore.state.paywall == PaywallState())
        #expect(kvStore.value(.lastKnownEntitlement) == nil)
    }

    @Test("clearCache completes base clearCache before unfencing reads")
    func clearCacheOrdersBaseClearBeforeLockRelease() async throws {
        let kvStore = InMemoryKeyValueStore()
        let base = HookedClearCachePaywallService(initialSnapshot: EntitlementSnapshot(isPro: true))
        let resilient = ResilientPaywallService(base: base, store: kvStore)
        _ = try await resilient.customerInfo()
        #expect(kvStore.value(.lastKnownEntitlement)?.isPro == true)

        let waitSucceeded = Mutex(false)
        let semaphore = DispatchSemaphore(value: 0)
        base.setOnClear {
            Task.detached {
                _ = try? await resilient.customerInfo()
                semaphore.signal()
            }
            // Wait on the detached GCD clear thread (not cooperative pool) until the concurrent read finishes.
            let waitResult = semaphore.wait(timeout: .now() + .seconds(30))
            waitSucceeded.withLock { $0 = (waitResult == .success) }
        }

        let cleared: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: resilient.clearCache())
            }
        }
        #expect(cleared == true)
        #expect(waitSucceeded.withLock { $0 } == true)
        #expect(kvStore.value(.lastKnownEntitlement) == nil)
    }

    @Test("readCache preserves in-memory high-water mark and queues pendingSync when write fails transiently")
    func readCacheFailedAdvanceTracksHighWaterAndPendingWrite() async throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(t0)
        let lockable = LockableTestKeyValueStore()
        lockable.setValue(
            CachedEntitlement(isPro: true, hasPermanentLicense: false, cachedAt: t0),
            for: .lastKnownEntitlement
        )

        let base = AlwaysFailingOrderingPaywallService()
        let resilient = ResilientPaywallService(
            base: base,
            store: lockable,
            maxAttempts: 1,
            maxCacheAge: .seconds(600),
            now: { clock.withLock { $0 } }
        )

        // Advance past writeThrottle while store writes fail (lookup still succeeds).
        clock.withLock { $0 = t0.addingTimeInterval(100) }
        lockable.failWrites = true
        let activeAt100 = try await resilient.customerInfo()
        #expect(activeAt100.isPro == true)

        // An immediate rollback within the same session must still see t0 + 100 as high-water.
        clock.withLock { $0 = t0 }
        await #expect(throws: AlwaysFailingOrderingPaywallService.ReadError.self) {
            _ = try await resilient.customerInfo()
        }

        // Once writes succeed again at t0 + 120 (within writeThrottle of t0 + 100),
        // pendingSync flushes the previously queued t0 + 100 entry to disk.
        clock.withLock { $0 = t0.addingTimeInterval(120) }
        lockable.failWrites = false
        _ = try await resilient.customerInfo()
        #expect(lockable.backing.value(.lastKnownEntitlement)?.lastSeenAt == t0.addingTimeInterval(100))
    }

    @Test("CachedEntitlement prevents sub-tolerance rollback resurrection and persists boundary crossings unthrottled")
    func subToleranceRollbackAndBoundaryPersistenceInOfflineCache() async throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(t0)

        // 1. Stale subscription cache cannot resurrect on `< skewTolerance` rollback, and crossing
        // `maxCacheAge` persists `lastSeenAt` unthrottled.
        let kv = InMemoryKeyValueStore()
        kv.setValue(
            CachedEntitlement(
                isPro: true,
                hasPermanentLicense: false,
                cachedAt: t0,
                lastSeenAt: t0.addingTimeInterval(590)
            ),
            for: .lastKnownEntitlement
        )
        let resilient = ResilientPaywallService(
            base: AlwaysFailingOrderingPaywallService(),
            store: kv,
            maxAttempts: 1,
            maxCacheAge: .seconds(600),
            now: { clock.withLock { $0 } }
        )

        // Cross `maxCacheAge` by only 15s (delta from lastSeenAt is 25s < 30s writeThrottle).
        clock.withLock { $0 = t0.addingTimeInterval(605) }
        await #expect(throws: AlwaysFailingOrderingPaywallService.ReadError.self) {
            _ = try await resilient.customerInfo()
        }
        #expect(kv.value(.lastKnownEntitlement)?.lastSeenAt == t0.addingTimeInterval(605))

        // Roll back 20s (< 60s skewTolerance) and relaunch: cache must stay unusable (`isPro == false`).
        clock.withLock { $0 = t0.addingTimeInterval(585) }
        let hydratedAfterRollback = PaywallState.hydrated(
            from: kv,
            maxCacheAge: .seconds(600),
            now: clock.withLock { $0 }
        )
        #expect(hydratedAfterRollback.isPro == false)

        // 2. Native intro trial crossing `expiresAt` within writeThrottle persists and stays expired on rollback.
        let trialExpiresAt = t0.addingTimeInterval(300)
        let trialKV = InMemoryKeyValueStore()
        trialKV.setValue(
            CachedEntitlement(
                isPro: true,
                hasPermanentLicense: false,
                trial: .active(startedAt: t0, expiresAt: trialExpiresAt),
                cachedAt: t0,
                lastSeenAt: t0.addingTimeInterval(290)
            ),
            for: .lastKnownEntitlement
        )
        let trialClock = Mutex(t0.addingTimeInterval(280))
        let trialResilient = ResilientPaywallService(
            base: AlwaysFailingOrderingPaywallService(),
            store: trialKV,
            maxAttempts: 1,
            maxCacheAge: .seconds(600),
            now: { trialClock.withLock { $0 } }
        )
        // Legitimate minor pre-expiry NTP jitter keeps trial active.
        let activeJitter = try await trialResilient.customerInfo()
        #expect(activeJitter.isPro == true)
        #expect(activeJitter.trial == .active(startedAt: t0, expiresAt: trialExpiresAt))

        // Crossing `expiresAt` by 5s (< 30s writeThrottle) persists `lastSeenAt` immediately.
        trialClock.withLock { $0 = trialExpiresAt.addingTimeInterval(5) }
        let expired = try await trialResilient.customerInfo()
        #expect(expired.isPro == false)
        #expect(expired.trial == .expired(endedAt: trialExpiresAt))
        #expect(trialKV.value(.lastKnownEntitlement)?.lastSeenAt == trialExpiresAt.addingTimeInterval(5))

        // Rolling back 20s stays expired across relaunch.
        trialClock.withLock { $0 = trialExpiresAt.addingTimeInterval(-15) }
        let hydratedTrial = PaywallState.hydrated(
            from: trialKV,
            maxCacheAge: .seconds(600),
            now: trialClock.withLock { $0 }
        )
        #expect(hydratedTrial.isPro == false)
        #expect(hydratedTrial.trial == .expired(endedAt: trialExpiresAt))

        // 3. Throttled forward read updates in-memory `highestObservedTime` for rollback checks.
        let forwardKV = InMemoryKeyValueStore()
        forwardKV.setValue(
            CachedEntitlement(
                isPro: true,
                hasPermanentLicense: false,
                cachedAt: t0,
                lastSeenAt: t0.addingTimeInterval(30)
            ),
            for: .lastKnownEntitlement
        )
        let forwardClock = Mutex(t0.addingTimeInterval(55))
        let forwardResilient = ResilientPaywallService(
            base: AlwaysFailingOrderingPaywallService(),
            store: forwardKV,
            maxAttempts: 1,
            maxCacheAge: .seconds(60),
            now: { forwardClock.withLock { $0 } }
        )
        // At t0 + 55 (delta 25s < 30s writeThrottle), read succeeds and records t0 + 55 in memory.
        #expect((try await forwardResilient.customerInfo()).isPro == true)
        #expect(forwardKV.value(.lastKnownEntitlement)?.lastSeenAt == t0.addingTimeInterval(30))
        // Roll back to t0 - 10: `-65s < -60s` relative to t0 + 55 (only `-40s` vs disk t0 + 30).
        forwardClock.withLock { $0 = t0.addingTimeInterval(-10) }
        await #expect(throws: AlwaysFailingOrderingPaywallService.ReadError.self) {
            _ = try await forwardResilient.customerInfo()
        }
    }

    @Test("ResilientPaywallService offline fallback shares one now() read between readCache and usableSnapshot")
    func offlineFallbackUsesSingleNowObservation() async throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let kv = InMemoryKeyValueStore()
        kv.setValue(
            CachedEntitlement(
                isPro: true,
                hasPermanentLicense: false,
                cachedAt: t0,
                lastSeenAt: t0.addingTimeInterval(585)
            ),
            for: .lastKnownEntitlement
        )
        let readTimes = Mutex([
            t0.addingTimeInterval(599.999),
            t0.addingTimeInterval(600.001),
        ])
        let callCount = Mutex(0)
        let resilient = ResilientPaywallService(
            base: AlwaysFailingOrderingPaywallService(),
            store: kv,
            maxAttempts: 1,
            maxCacheAge: .seconds(600),
            now: {
                callCount.withLock { $0 += 1 }
                return readTimes.withLock { times in
                    times.count > 1 ? times.removeFirst() : times[0]
                }
            }
        )

        let snapshot = try await resilient.customerInfo()
        #expect(snapshot.isPro == true)
        #expect(callCount.withLock { $0 } == 1)
    }
}

private struct AlwaysFailingOrderingPaywallService: PaywallService {
    enum ReadError: Error {
        case failed
    }

    func customerInfo() async throws -> EntitlementSnapshot {
        throw ReadError.failed
    }

    func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        AsyncStream { $0.finish() }
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        throw ReadError.failed
    }
}

private final class HookedClearCachePaywallService: PaywallService, @unchecked Sendable {
    private let currentSnapshot: Mutex<EntitlementSnapshot>
    private let onClear = Mutex<(@Sendable () -> Void)?>(nil)

    init(initialSnapshot: EntitlementSnapshot) {
        self.currentSnapshot = Mutex(initialSnapshot)
    }

    func setOnClear(_ hook: (@Sendable () -> Void)?) {
        onClear.withLock { $0 = hook }
    }

    func customerInfo() async throws -> EntitlementSnapshot {
        currentSnapshot.withLock { $0 }
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        AsyncStream { $0.finish() }
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        currentSnapshot.withLock { $0 }
    }

    @discardableResult
    func clearCache() -> Bool {
        onClear.withLock { $0 }?()
        currentSnapshot.withLock { $0 = EntitlementSnapshot() }
        return true
    }
}

private final class LockableTestKeyValueStore: SecureKeyValueStore, @unchecked Sendable {
    let backing = InMemoryKeyValueStore()
    private let lock = NSLock()
    private var failWritesStorage = false

    var failWrites: Bool {
        get { lock.withLock { failWritesStorage } }
        set { lock.withLock { failWritesStorage = newValue } }
    }

    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> {
        backing.lookup(key)
    }

    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        if failWrites { return false }
        return backing.setValue(value, for: key)
    }

    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool {
        backing.removeValue(for: key)
    }

    func contains<Value>(_ key: KVKey<Value>) -> Bool {
        backing.contains(key)
    }
}

private struct PaywallTestTimeoutError: Error {}

private actor CancellableSleepingReadPaywallService: PaywallService {
    private var isReleased = false
    private var startedCount = 0
    private var waiters: [Int: [UUID: CheckedContinuation<Void, any Error>]] = [:]

    func customerInfo() async throws -> EntitlementSnapshot {
        if isReleased { throw CancellationError() }
        startedCount += 1
        if let pendingWaiters = waiters.removeValue(forKey: startedCount) {
            for waiter in pendingWaiters.values {
                waiter.resume()
            }
        }
        try await Task.sleep(for: .seconds(60))
        return EntitlementSnapshot(isPro: true)
    }

    func waitForStarts(_ count: Int, timeout: Duration = .seconds(10)) async throws {
        if startedCount >= count { return }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitStarts(count, id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func awaitStarts(_ count: Int, id waiterID: UUID) async throws {
        if startedCount >= count { return }
        if isReleased { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if startedCount >= count {
                    continuation.resume()
                    return
                }
                waiters[count, default: [:]][waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelStartWaiter(count: count, id: waiterID) }
        }
    }

    private func cancelStartWaiter(count: Int, id waiterID: UUID) {
        waiters[count]?.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func releaseAll() {
        isReleased = true
        for countWaiters in waiters.values {
            for waiter in countWaiters.values {
                waiter.resume(throwing: CancellationError())
            }
        }
        waiters.removeAll()
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> { AsyncStream { $0.finish() } }
    func restorePurchases() async throws -> EntitlementSnapshot { EntitlementSnapshot() }
}

@MainActor
private final class ReentrantCancelPlugin: SwiduxPlugin {
    typealias State = StreamLifecycleRoot
    typealias Action = StreamLifecycleAction

    weak var store: Store<StreamLifecycleRoot, StreamLifecycleAction>?
    private var didReenter = false

    func cancel() {
        guard !didReenter else { return }
        didReenter = true
        store?.cancelEffects()
    }
}

@MainActor
private final class ReobserveOnResetPlugin: SwiduxPlugin {
    typealias State = StreamLifecycleRoot
    typealias Action = StreamLifecycleAction

    weak var store: Store<StreamLifecycleRoot, StreamLifecycleAction>?
    private var reobserved = false

    func didReduce(before: StreamLifecycleRoot, after: StreamLifecycleRoot, action: StreamLifecycleAction) {
        guard !reobserved, case .paywall(.reset) = action else { return }
        reobserved = true
        store?.send(.paywall(.observeCustomerInfo))
    }
}

@Swidux
private nonisolated struct StreamLifecycleRoot: Equatable, Sendable {
    @Slice var paywall: PaywallState = .init()
}

private enum StreamLifecycleAction: Sendable {
    case paywall(PaywallAction)
}

private actor MultiStreamPaywallService: PaywallService {
    private let streamCalls = Mutex(0)
    nonisolated var streamCallCount: Int { streamCalls.withLock { $0 } }
    private let createdContinuations = Mutex<[AsyncStream<EntitlementSnapshot>.Continuation]>([])
    private var isReleased = false
    private var issuedContinuations: [AsyncStream<EntitlementSnapshot>.Continuation] = []
    private var streamWaiters: [UUID: CheckedContinuation<AsyncStream<EntitlementSnapshot>.Continuation, any Error>] =
        [:]
    private var streamWaiterOrder: [UUID] = []
    private var nextStreamIndex = 0
    private var terminatedIndices: Set<Int> = []
    private var terminationWaiters: [Int: [UUID: CheckedContinuation<Void, any Error>]] = [:]
    private var pendingRestores: [CheckedContinuation<EntitlementSnapshot, any Error>] = []
    private var restoreWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    func customerInfo() async throws -> EntitlementSnapshot { EntitlementSnapshot() }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        streamCalls.withLock { $0 += 1 }
        let (stream, continuation) = AsyncStream<EntitlementSnapshot>.makeStream()
        Task { await self.recordStream(continuation) }
        return stream
    }

    private func recordStream(_ continuation: AsyncStream<EntitlementSnapshot>.Continuation) {
        if isReleased {
            continuation.finish()
            return
        }
        let index = nextStreamIndex
        nextStreamIndex += 1
        issuedContinuations.append(continuation)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.markTerminated(index) }
        }
        while !streamWaiterOrder.isEmpty {
            let id = streamWaiterOrder.removeFirst()
            if let waiter = streamWaiters.removeValue(forKey: id) {
                waiter.resume(returning: continuation)
                return
            }
        }
        createdContinuations.withLock { $0.append(continuation) }
    }

    private func markTerminated(_ index: Int) {
        terminatedIndices.insert(index)
        if let waiters = terminationWaiters.removeValue(forKey: index) {
            for waiter in waiters.values {
                waiter.resume()
            }
        }
    }

    func waitForTermination(ofStreamAt index: Int, timeout: Duration = .seconds(10)) async throws {
        if terminatedIndices.contains(index) { return }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitTermination(ofStreamAt: index, id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func awaitTermination(ofStreamAt index: Int, id waiterID: UUID) async throws {
        if terminatedIndices.contains(index) { return }
        if isReleased { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if terminatedIndices.contains(index) {
                    continuation.resume()
                    return
                }
                terminationWaiters[index, default: [:]][waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelTerminationWaiter(ofStreamAt: index, id: waiterID) }
        }
    }

    private func cancelTerminationWaiter(ofStreamAt index: Int, id waiterID: UUID) {
        terminationWaiters[index]?.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func nextStream(timeout: Duration = .seconds(10)) async throws -> AsyncStream<EntitlementSnapshot>.Continuation {
        if let existing = createdContinuations.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
            return existing
        }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        return try await withThrowingTaskGroup(of: AsyncStream<EntitlementSnapshot>.Continuation.self) { group in
            group.addTask { try await self.awaitNextStream(id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            guard let continuation = try await group.next() else {
                throw PaywallTestTimeoutError()
            }
            return continuation
        }
    }

    private func awaitNextStream(id waiterID: UUID) async throws -> AsyncStream<EntitlementSnapshot>.Continuation {
        if let existing = createdContinuations.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
            return existing
        }
        if isReleased { throw CancellationError() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<AsyncStream<EntitlementSnapshot>.Continuation, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let existing = createdContinuations.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
                    continuation.resume(returning: existing)
                    return
                }
                streamWaiters[waiterID] = continuation
                streamWaiterOrder.append(waiterID)
            }
        } onCancel: {
            Task { await self.cancelStreamWaiter(id: waiterID) }
        }
    }

    private func cancelStreamWaiter(id waiterID: UUID) {
        streamWaiterOrder.removeAll { $0 == waiterID }
        streamWaiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        if isReleased { throw CancellationError() }
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<EntitlementSnapshot, any Error>) in
            if isReleased {
                continuation.resume(throwing: CancellationError())
                return
            }
            pendingRestores.append(continuation)
            for waiter in restoreWaiters.values {
                waiter.resume()
            }
            restoreWaiters.removeAll()
        }
    }

    func waitForRestore(timeout: Duration = .seconds(10)) async throws {
        if !pendingRestores.isEmpty { return }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitRestore(id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func awaitRestore(id waiterID: UUID) async throws {
        if !pendingRestores.isEmpty { return }
        if isReleased { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !pendingRestores.isEmpty {
                    continuation.resume()
                    return
                }
                restoreWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelRestoreWaiter(id: waiterID) }
        }
    }

    private func cancelRestoreWaiter(id waiterID: UUID) {
        restoreWaiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func finishRestore(snapshot: EntitlementSnapshot) {
        guard !pendingRestores.isEmpty else { return }
        pendingRestores.removeFirst().resume(returning: snapshot)
    }

    func releaseAll() {
        isReleased = true
        let unissued = createdContinuations.withLock { list -> [AsyncStream<EntitlementSnapshot>.Continuation] in
            let copy = list
            list.removeAll()
            return copy
        }
        for continuation in unissued {
            continuation.finish()
        }
        for continuation in issuedContinuations {
            continuation.finish()
        }
        issuedContinuations.removeAll()
        for waiter in streamWaiters.values {
            waiter.resume(throwing: CancellationError())
        }
        streamWaiters.removeAll()
        streamWaiterOrder.removeAll()
        for indexWaiters in terminationWaiters.values {
            for waiter in indexWaiters.values {
                waiter.resume(throwing: CancellationError())
            }
        }
        terminationWaiters.removeAll()
        for continuation in pendingRestores {
            continuation.resume(throwing: CancellationError())
        }
        pendingRestores.removeAll()
        for waiter in restoreWaiters.values {
            waiter.resume(throwing: CancellationError())
        }
        restoreWaiters.removeAll()
    }
}

@MainActor
private func pollUntil(_ condition: () -> Bool, timeout: Duration = .seconds(10)) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
}

private actor ConcurrentPaywallService: PaywallService {
    private var isReleased = false
    private var callCount = 0
    private var pending: [Int: CheckedContinuation<EntitlementSnapshot, any Error>] = [:]
    private var waiters: [Int: [UUID: CheckedContinuation<Void, any Error>]] = [:]

    func customerInfo() async throws -> EntitlementSnapshot {
        if isReleased { throw CancellationError() }
        callCount += 1
        let index = callCount
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<EntitlementSnapshot, any Error>) in
            if isReleased {
                continuation.resume(throwing: CancellationError())
                return
            }
            pending[index] = continuation
            if let indexWaiters = waiters.removeValue(forKey: index) {
                for waiter in indexWaiters.values {
                    waiter.resume()
                }
            }
        }
    }

    func waitForReads(_ count: Int, timeout: Duration = .seconds(10)) async throws {
        if callCount >= count { return }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitReads(count, id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func awaitReads(_ count: Int, id waiterID: UUID) async throws {
        if callCount >= count { return }
        if isReleased { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if callCount >= count {
                    continuation.resume()
                    return
                }
                waiters[count, default: [:]][waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelReadWaiter(count: count, id: waiterID) }
        }
    }

    private func cancelReadWaiter(count: Int, id waiterID: UUID) {
        waiters[count]?.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func finishRead(_ index: Int, fails: Bool = false, cancelled: Bool = false, snapshot: EntitlementSnapshot) {
        if cancelled {
            pending.removeValue(forKey: index)?.resume(throwing: CancellationError())
        } else if fails {
            pending.removeValue(forKey: index)?.resume(throwing: ReadError.failed)
        } else {
            pending.removeValue(forKey: index)?.resume(returning: snapshot)
        }
    }

    func releaseAll() {
        isReleased = true
        for continuation in pending.values {
            continuation.resume(throwing: CancellationError())
        }
        pending.removeAll()
        for countWaiters in waiters.values {
            for waiter in countWaiters.values {
                waiter.resume(throwing: CancellationError())
            }
        }
        waiters.removeAll()
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> { AsyncStream { $0.finish() } }
    func restorePurchases() async throws -> EntitlementSnapshot { .init(isPro: true) }
    enum ReadError: LocalizedError {
        case failed
        var errorDescription: String? { "Simulated paywall read failure." }
    }
}

private actor SuspendedPaywallService: PaywallService {
    nonisolated let updates: AsyncStream<EntitlementSnapshot>.Continuation
    private nonisolated let stream: AsyncStream<EntitlementSnapshot>
    private let suspendsRestore: Bool
    private var isReleased = false
    private var pendingReads: [CheckedContinuation<EntitlementSnapshot, any Error>] = []
    private var readWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var pendingRestores: [CheckedContinuation<EntitlementSnapshot, any Error>] = []
    private var restoreWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    /// `suspendsRestore` holds `restorePurchases()` until ``finishRestore(fails:snapshot:)``;
    /// otherwise a restore returns pro immediately.
    init(suspendsRestore: Bool = false) {
        (stream, updates) = AsyncStream.makeStream()
        self.suspendsRestore = suspendsRestore
    }

    func customerInfo() async throws -> EntitlementSnapshot {
        if isReleased { throw CancellationError() }
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<EntitlementSnapshot, any Error>) in
            if isReleased {
                continuation.resume(throwing: CancellationError())
                return
            }
            pendingReads.append(continuation)
            for waiter in readWaiters.values {
                waiter.resume()
            }
            readWaiters.removeAll()
        }
    }

    func waitForRead(timeout: Duration = .seconds(10)) async throws {
        if !pendingReads.isEmpty { return }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitRead(id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func awaitRead(id waiterID: UUID) async throws {
        if !pendingReads.isEmpty { return }
        if isReleased { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !pendingReads.isEmpty {
                    continuation.resume()
                    return
                }
                readWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelReadWaiter(id: waiterID) }
        }
    }

    private func cancelReadWaiter(id waiterID: UUID) {
        readWaiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func finishRead(fails: Bool = false, snapshot: EntitlementSnapshot = .init()) {
        guard !pendingReads.isEmpty else { return }
        let continuation = pendingReads.removeFirst()
        if fails {
            continuation.resume(throwing: ReadError.failed)
        } else {
            continuation.resume(returning: snapshot)
        }
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> { stream }

    func restorePurchases() async throws -> EntitlementSnapshot {
        if isReleased { throw CancellationError() }
        guard suspendsRestore else { return .init(isPro: true) }
        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<EntitlementSnapshot, any Error>) in
            if isReleased {
                continuation.resume(throwing: CancellationError())
                return
            }
            pendingRestores.append(continuation)
            for waiter in restoreWaiters.values {
                waiter.resume()
            }
            restoreWaiters.removeAll()
        }
    }

    func waitForRestore(timeout: Duration = .seconds(10)) async throws {
        if !pendingRestores.isEmpty { return }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitRestore(id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func awaitRestore(id waiterID: UUID) async throws {
        if !pendingRestores.isEmpty { return }
        if isReleased { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !pendingRestores.isEmpty {
                    continuation.resume()
                    return
                }
                restoreWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { await self.cancelRestoreWaiter(id: waiterID) }
        }
    }

    private func cancelRestoreWaiter(id waiterID: UUID) {
        restoreWaiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func finishRestore(fails: Bool = false, snapshot: EntitlementSnapshot = .init(isPro: true)) {
        guard !pendingRestores.isEmpty else { return }
        let continuation = pendingRestores.removeFirst()
        if fails {
            continuation.resume(throwing: ReadError.failed)
        } else {
            continuation.resume(returning: snapshot)
        }
    }

    func releaseAll() {
        isReleased = true
        updates.finish()
        for continuation in pendingReads {
            continuation.resume(throwing: CancellationError())
        }
        pendingReads.removeAll()
        for waiter in readWaiters.values {
            waiter.resume(throwing: CancellationError())
        }
        readWaiters.removeAll()
        for continuation in pendingRestores {
            continuation.resume(throwing: CancellationError())
        }
        pendingRestores.removeAll()
        for waiter in restoreWaiters.values {
            waiter.resume(throwing: CancellationError())
        }
        restoreWaiters.removeAll()
    }

    enum ReadError: LocalizedError {
        case failed
        var errorDescription: String? { "Simulated paywall read failure." }
    }
}

private actor StreamFenceBaseService: PaywallService {
    private var isReleased = false
    private var nextReadSnapshot = EntitlementSnapshot()
    private var continuations: [AsyncStream<EntitlementSnapshot>.Continuation] = []
    private var issuedContinuations: [AsyncStream<EntitlementSnapshot>.Continuation] = []
    private var waiters: [UUID: CheckedContinuation<AsyncStream<EntitlementSnapshot>.Continuation, any Error>] = [:]
    private var waiterOrder: [UUID] = []

    func setNextRead(_ snapshot: EntitlementSnapshot) {
        nextReadSnapshot = snapshot
    }

    func customerInfo() async throws -> EntitlementSnapshot {
        nextReadSnapshot
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        AsyncStream { continuation in
            Task { await self.enqueueStream(continuation) }
        }
    }

    private func enqueueStream(_ continuation: AsyncStream<EntitlementSnapshot>.Continuation) {
        if isReleased {
            continuation.finish()
            return
        }
        issuedContinuations.append(continuation)
        while !waiterOrder.isEmpty {
            let id = waiterOrder.removeFirst()
            if let waiter = waiters.removeValue(forKey: id) {
                waiter.resume(returning: continuation)
                return
            }
        }
        continuations.append(continuation)
    }

    func nextStream(timeout: Duration = .seconds(10)) async throws -> AsyncStream<EntitlementSnapshot>.Continuation {
        if !continuations.isEmpty {
            return continuations.removeFirst()
        }
        if isReleased { throw CancellationError() }
        let waiterID = UUID()
        return try await withThrowingTaskGroup(of: AsyncStream<EntitlementSnapshot>.Continuation.self) { group in
            group.addTask { try await self.awaitNextStream(id: waiterID) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw PaywallTestTimeoutError()
            }
            defer { group.cancelAll() }
            guard let continuation = try await group.next() else {
                throw PaywallTestTimeoutError()
            }
            return continuation
        }
    }

    private func awaitNextStream(id waiterID: UUID) async throws -> AsyncStream<EntitlementSnapshot>.Continuation {
        if !continuations.isEmpty {
            return continuations.removeFirst()
        }
        if isReleased { throw CancellationError() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<AsyncStream<EntitlementSnapshot>.Continuation, any Error>) in
                if Task.isCancelled || isReleased {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !continuations.isEmpty {
                    continuation.resume(returning: continuations.removeFirst())
                    return
                }
                waiters[waiterID] = continuation
                waiterOrder.append(waiterID)
            }
        } onCancel: {
            Task { await self.cancelStreamWaiter(id: waiterID) }
        }
    }

    private func cancelStreamWaiter(id waiterID: UUID) {
        waiterOrder.removeAll { $0 == waiterID }
        waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    func releaseAll() {
        isReleased = true
        for continuation in continuations {
            continuation.finish()
        }
        continuations.removeAll()
        for continuation in issuedContinuations {
            continuation.finish()
        }
        issuedContinuations.removeAll()
        for waiter in waiters.values {
            waiter.resume(throwing: CancellationError())
        }
        waiters.removeAll()
        waiterOrder.removeAll()
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        nextReadSnapshot
    }
}
