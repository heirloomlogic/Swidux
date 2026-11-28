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
        let plugins = PluginHost<PaywallUndoRoot, PaywallUndoAction>()
        plugins.register(undo)
        plugins.register(
            PaywallPlugin<PaywallUndoRoot, PaywallUndoAction>(
                state: \.paywall,
                action: PaywallUndoAction.paywall,
                extractAction: { if case .paywall(let action) = $0 { action } else { nil } },
                service: service,
                openURL: { _ in }
            ))
        return Store(
            initialState: PaywallUndoRoot(),
            reducer: { state, action in
                if case .edit = action { state.document += 1 }
                return nil
            },
            plugins: plugins,
            undoPlugin: undo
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
    func undoDoesNotLatchLoadingOrPresentation() async {
        let service = SuspendedUndoPaywallService()
        let store = makeStore(service: service)
        defer { store.cancelEffects() }

        store.send(.paywall(.request(reason: "export")))
        store.send(.paywall(.refreshCustomerInfo))
        #expect(store.paywall.isLoading)
        #expect(store.paywall.isPresented)

        // Snapshot taken while loading and presented.
        store.send(.edit)

        await service.waitForRead()
        await service.finishRead(snapshot: EntitlementSnapshot(isPro: true))
        try? await poll(until: { !store.paywall.isLoading })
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

private actor SuspendedUndoPaywallService: PaywallService {
    private var pendingRead: CheckedContinuation<EntitlementSnapshot, Never>?
    private var readStarted: CheckedContinuation<Void, Never>?

    func customerInfo() async throws -> EntitlementSnapshot {
        await withCheckedContinuation { continuation in
            pendingRead = continuation
            readStarted?.resume()
            readStarted = nil
        }
    }

    func waitForRead() async {
        guard pendingRead == nil else { return }
        await withCheckedContinuation { readStarted = $0 }
    }

    func finishRead(snapshot: EntitlementSnapshot) {
        pendingRead?.resume(returning: snapshot)
        pendingRead = nil
    }

    nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        AsyncStream { $0.finish() }
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        EntitlementSnapshot(isPro: true)
    }
}

@MainActor
private func poll(until condition: () -> Bool, timeout: Duration = .seconds(2)) async throws {
    var waited = Duration.zero
    while !condition(), waited < timeout {
        try await Task.sleep(for: .milliseconds(5))
        waited += .milliseconds(5)
    }
}
