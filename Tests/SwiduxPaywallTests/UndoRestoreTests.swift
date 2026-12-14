//
//  UndoRestoreTests.swift
//  SwiduxPaywallTests
//
//  Undo must never roll the paywall slice back. Entitlements and purchase
//  progress reflect the store/provider, not user edits; restoring `isPro` or
//  `isLoading` from a snapshot taken before an unrelated edit would revoke a
//  purchase or latch loading forever.
//

import Foundation
import Swidux
import Testing

@testable import SwiduxPaywall

@Swidux
nonisolated struct PaywallUndoRoot: Equatable, Sendable {
    @Slice var paywall: PaywallState = .init()
    var document: Int = 0
}

enum PaywallUndoAction: Sendable {
    case paywall(PaywallAction)
    case edit
}

@Suite("Paywall under undo")
@MainActor
struct PaywallUndoRestoreTests {
    private func makeStore(
        service: any PaywallService = MockPaywallService(),
        isUndoable: @escaping @Sendable (PaywallUndoAction) -> Bool = {
            if case .edit = $0 { true } else { false }
        }
    ) -> Store<PaywallUndoRoot, PaywallUndoAction> {
        let undo = UndoPlugin<PaywallUndoRoot, PaywallUndoAction>(isUndoable: isUndoable)
        let paywallPlugin = PaywallPlugin<PaywallUndoRoot, PaywallUndoAction>(
            state: \.paywall,
            action: PaywallUndoAction.paywall,
            extractAction: { if case .paywall(let action) = $0 { action } else { nil } },
            service: service,
            openURL: { _ in }
        )
        return Store(
            initialState: PaywallUndoRoot(),
            reducer: { state, action in
                if case .edit = action { state.document += 1 }
                return nil
            },
            undo: undo,
            plugins: [paywallPlugin]
        )
    }

    @Test("PaywallState opts out of undo restoration")
    func restoresOnUndoIsFalse() {
        #expect(PaywallState.restoresOnUndo == false)
    }

    @Test("Undo and redo do not roll back entitlements")
    func undoAndRedoKeepEntitlements() {
        let store = makeStore()
        defer { store.cancelEffects() }

        store.send(.edit)
        store.send(.paywall(.customerInfoUpdated(EntitlementSnapshot(isPro: true, hasPermanentLicense: true))))

        store.undo()
        #expect(store.document == 0, "the app's own edit is still undone")
        #expect(store.paywall.isPro, "undo revoked pro entitlement")
        #expect(store.paywall.hasPermanentLicense, "undo revoked permanent license")
        #expect(store.paywall.isGateSatisfied)

        store.redo()
        #expect(store.document == 1)
        #expect(store.paywall.isPro)
        #expect(store.paywall.hasPermanentLicense)
        #expect(store.paywall.isGateSatisfied)
    }

    @Test("Undo and redo do not latch in-flight loading or re-present dismissed paywall")
    func undoDoesNotLatchLoadingOrPresentation() async throws {
        let service = SuspendedUndoPaywallService()
        defer { Task { await service.releaseAll() } }
        let store = makeStore(service: service)
        defer { store.cancelEffects() }

        store.send(.paywall(.request(reason: "export")))
        store.send(.paywall(.refreshCustomerInfo))
        #expect(store.paywall.isLoading)
        #expect(store.paywall.isPresented)

        // Snapshot taken while loading and presented.
        store.send(.edit)

        try await service.waitForRead()
        await service.finishRead(snapshot: EntitlementSnapshot(isPro: true))
        try #require(await poll(until: { !store.paywall.isLoading }))
        store.send(.paywall(.dismiss))
        #expect(!store.paywall.isLoading)
        #expect(!store.paywall.isPresented)

        store.undo()
        #expect(store.document == 0)
        #expect(!store.paywall.isLoading, "undo latched isLoading")
        #expect(!store.paywall.isPresented, "undo re-presented dismissed paywall")
        #expect(store.paywall.isPro)

        store.redo()
        #expect(store.document == 1)
        #expect(!store.paywall.isLoading)
        #expect(!store.paywall.isPresented)
        #expect(store.paywall.isPro)
    }
}

private struct UndoRestoreTimeoutError: Error {}

private actor SuspendedUndoPaywallService: PaywallService {
    private var isReleased = false
    private var pendingReads: [CheckedContinuation<EntitlementSnapshot, any Error>] = []
    private var readWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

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
                throw UndoRestoreTimeoutError()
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

    func finishRead(snapshot: EntitlementSnapshot) {
        guard !pendingReads.isEmpty else { return }
        pendingReads.removeFirst().resume(returning: snapshot)
    }

    func releaseAll() {
        isReleased = true
        for continuation in pendingReads {
            continuation.resume(throwing: CancellationError())
        }
        pendingReads.removeAll()
        for waiter in readWaiters.values {
            waiter.resume(throwing: CancellationError())
        }
        readWaiters.removeAll()
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        AsyncStream { $0.finish() }
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        EntitlementSnapshot(isPro: true)
    }
}

@MainActor
@discardableResult
private func poll(until condition: () -> Bool, timeout: Duration = .seconds(10)) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}
