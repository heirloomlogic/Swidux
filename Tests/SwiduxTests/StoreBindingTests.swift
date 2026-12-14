//
//  StoreBindingTests.swift
//  SwiduxTests
//
//  Tests for Store.binding(_:sending:).
//

import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing

@testable import Swidux

/// Sendable flag for capturing observation-tracking fires from a non-isolated
/// `onChange` closure.
private final class TrackingFlag: Sendable {
    let storage = Mutex(false)
    func mark() { storage.withLock { $0 = true } }
    var fired: Bool { storage.withLock { $0 } }
}

// MARK: - Fixture state

/// Two-property state so we can verify per-property observation: changing
/// `extras` must not invalidate observation of `items`.
private struct BindingTestState: Sendable, Equatable {
    var items: [TestEntity] = []
    var extras: [TestEntity] = []
    var isSheetPresented = false
    var selectedID: UUID? = nil
}

@Observable
@MainActor
private final class BindingTestStateObserver {
    var items: [TestEntity]
    var extras: [TestEntity]
    var isSheetPresented: Bool
    var selectedID: UUID?

    init(
        items: [TestEntity] = [],
        extras: [TestEntity] = [],
        isSheetPresented: Bool = false,
        selectedID: UUID? = nil
    ) {
        self.items = items
        self.extras = extras
        self.isSheetPresented = isSheetPresented
        self.selectedID = selectedID
    }
}

extension BindingTestState: SwiduxObservable {
    typealias Observer = BindingTestStateObserver

    @MainActor
    static func makeObserver(from state: BindingTestState) -> BindingTestStateObserver {
        BindingTestStateObserver(
            items: state.items,
            extras: state.extras,
            isSheetPresented: state.isSheetPresented,
            selectedID: state.selectedID
        )
    }

    @MainActor
    static func apply(_ snapshot: BindingTestState, to observer: BindingTestStateObserver) {
        observer.items = snapshot.items
        observer.extras = snapshot.extras
        observer.isSheetPresented = snapshot.isSheetPresented
        observer.selectedID = snapshot.selectedID
    }

    static func applyRestore(from snapshot: BindingTestState, to current: inout BindingTestState) {
        current.items = snapshot.items
        current.extras = snapshot.extras
        current.isSheetPresented = snapshot.isSheetPresented
        current.selectedID = snapshot.selectedID
    }
}

private enum BindingTestAction: Sendable, Equatable {
    case replaceItems([TestEntity])
    case replaceExtras([TestEntity])
    case setSheetPresented(Bool)
    case setSelectedID(UUID?)
}

private func bindingTestReducer(
    state: inout BindingTestState,
    action: BindingTestAction
) -> Effect<BindingTestAction>? {
    switch action {
    case .replaceItems(let next):
        state.items = next
    case .replaceExtras(let next):
        state.extras = next
    case .setSheetPresented(let presented):
        state.isSheetPresented = presented
    case .setSelectedID(let id):
        state.selectedID = id
    }
    return nil
}

// MARK: - Tests

@Suite("Store.binding")
struct StoreBindingTests {
    @Test("get reads current value through the observer tree")
    @MainActor
    func getReadsCurrentValue() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )

        let entity = TestEntity(name: "Initial")
        store.send(.replaceItems([entity]))

        let binding = store.binding(\.items) { .replaceItems($0) }

        #expect(binding.wrappedValue.first { $0.id == entity.id }?.name == "Initial")
    }

    @Test("set dispatches the constructed action")
    @MainActor
    func setDispatchesAction() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )

        let binding = store.binding(\.items) { .replaceItems($0) }

        let entity = TestEntity(name: "FromBinding")
        binding.wrappedValue = [entity]

        #expect(store.items.first { $0.id == entity.id }?.name == "FromBinding")
    }

    @Test("get sees updates after subsequent dispatches")
    @MainActor
    func getReflectsLaterDispatches() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )

        let binding = store.binding(\.items) { .replaceItems($0) }

        let first = TestEntity(name: "First")
        store.send(.replaceItems([first]))
        #expect(binding.wrappedValue.count == 1)

        let second = TestEntity(name: "Second")
        store.send(.replaceItems([first, second]))
        #expect(binding.wrappedValue.count == 2)
    }

    @Test("reads register Observation tracking for the bound property only")
    @MainActor
    func bindingReadIsTracked() async {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )

        let binding = store.binding(\.items) { .replaceItems($0) }

        let trackingFired = TrackingFlag()
        withObservationTracking {
            _ = binding.wrappedValue
        } onChange: {
            trackingFired.mark()
        }

        let entity = TestEntity(name: "Tracked")
        store.send(.replaceItems([entity]))

        // Observation callbacks fire asynchronously on the next runloop tick.
        await Task.yield()
        #expect(trackingFired.fired)
    }

    @Test("mutating an unrelated property does not invalidate the bound read")
    @MainActor
    func unrelatedMutationDoesNotInvalidate() async {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )

        let binding = store.binding(\.items) { .replaceItems($0) }

        let trackingFired = TrackingFlag()
        withObservationTracking {
            _ = binding.wrappedValue
        } onChange: {
            trackingFired.mark()
        }

        // Mutate the *other* property. Per-property observation means the
        // tracker registered for `items` should NOT fire.
        store.send(.replaceExtras([TestEntity(name: "Unrelated")]))

        await Task.yield()
        #expect(!trackingFired.fired)
    }

    @Test("isPresented boolean and optional bindings dispatch only on dismiss")
    @MainActor
    func presentationBindings() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(isSheetPresented: true, selectedID: UUID()),
            reducer: bindingTestReducer
        )

        let boolBinding = store.binding(isPresented: \.isSheetPresented, dismiss: .setSheetPresented(false))
        #expect(boolBinding.wrappedValue == true)
        boolBinding.wrappedValue = true
        #expect(store.isSheetPresented == true)
        boolBinding.wrappedValue = false
        #expect(store.isSheetPresented == false)

        let optBinding = store.binding(isPresented: \.selectedID, dismiss: .setSelectedID(nil))
        #expect(optBinding.wrappedValue == true)
        optBinding.wrappedValue = false
        #expect(store.selectedID == nil)
    }

    @Test("animated binding dispatches action and updates observer")
    @MainActor
    func animatedBinding() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let entity = TestEntity(name: "Animated")
        let binding = store.binding(\.items, animation: .default) { .replaceItems($0) }
        binding.wrappedValue = [entity]
        #expect(store.items == [entity])
    }

    @Test("bindUndoManager tracker detaches previous store when store instance swaps and on disappear")
    @MainActor
    func undoManagerTrackerSwapsAndDetachesStores() {
        let storeA = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let storeB = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let manager1 = UndoManager()
        let manager2 = UndoManager()
        let tracker = BoundStoreTracker<BindingTestState, BindingTestAction>()

        tracker.bind(store: storeA, undoManager: manager1)
        #expect(storeA.undoManager === manager1)

        // Swapping to storeB detaches storeA and binds storeB.
        tracker.bind(store: storeB, undoManager: manager1)
        #expect(storeA.undoManager == nil)
        #expect(storeB.undoManager === manager1)

        // Swapping environment undoManager updates storeB.
        tracker.bind(store: storeB, undoManager: manager2)
        #expect(storeB.undoManager === manager2)

        // Another view taking over storeB is preserved on disappear.
        let externalManager = UndoManager()
        storeB.undoManager = externalManager
        tracker.detach(store: storeB, undoManager: manager2)
        #expect(storeB.undoManager === externalManager)

        // Matching undoManager is cleared on disappear.
        tracker.bind(store: storeA, undoManager: manager1)
        tracker.detach(store: storeA, undoManager: manager1)
        #expect(storeA.undoManager == nil)
    }

    @Test("bind does not clear another view's UndoManager on nil transition or store swap")
    @MainActor
    func bindDoesNotClobberAnotherViewsUndoManager() {
        let storeA = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let storeB = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let manager1 = UndoManager()
        let manager2 = UndoManager()
        let tracker1 = BoundStoreTracker<BindingTestState, BindingTestAction>()
        let tracker2 = BoundStoreTracker<BindingTestState, BindingTestAction>()

        // View 1 binds manager1, then View 2 takes over storeA with manager2.
        tracker1.bind(store: storeA, undoManager: manager1)
        tracker2.bind(store: storeA, undoManager: manager2)
        #expect(storeA.undoManager === manager2)

        // View 1's environment undoManager transitioning to nil during teardown must not clear manager2.
        tracker1.bind(store: storeA, undoManager: nil)
        #expect(storeA.undoManager === manager2)

        // Swapping tracker1 from storeA (manager1) to storeB (manager2) after tracker2 took storeA
        // with manager2 must not clear storeA.undoManager either.
        tracker1.bind(store: storeA, undoManager: manager1)
        tracker2.bind(store: storeA, undoManager: manager2)
        tracker1.bind(store: storeB, undoManager: manager2)
        #expect(storeA.undoManager === manager2)
        #expect(storeB.undoManager === manager2)
    }

    @Test("boundUndoManager restores surviving view manager on disappear")
    @MainActor
    func boundUndoManagerRestoresSurvivingViewOnDisappear() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let manager1 = UndoManager()
        let manager2 = UndoManager()
        let tracker1 = BoundStoreTracker<BindingTestState, BindingTestAction>()
        let tracker2 = BoundStoreTracker<BindingTestState, BindingTestAction>()

        tracker1.bind(store: store, undoManager: manager1)
        tracker2.bind(store: store, undoManager: manager2)
        #expect(store.undoManager === manager2)

        tracker2.detach(store: store, undoManager: manager2)
        #expect(store.undoManager === manager1)

        tracker1.detach(store: store, undoManager: manager1)
        #expect(store.undoManager == nil)
    }

    @Test("manual UndoManager matching a previously detached binder is not cleared by a nil binder")
    @MainActor
    func manualUndoManagerReusingDetachedManagerIsNotClearedByNilBinder() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let um1 = UndoManager()
        let externalManager = UndoManager()
        let tracker = BoundStoreTracker<BindingTestState, BindingTestAction>()

        // Bind um1 from view 1, manually override before view 1 detaches, then reassign um1 manually.
        tracker.bind(store: store, undoManager: um1)
        #expect(store.undoManager === um1)
        store.undoManager = externalManager
        tracker.detach(store: store, undoManager: um1)
        #expect(store.undoManager === externalManager)

        store.undoManager = um1
        let nilBinder = BoundStoreTracker<BindingTestState, BindingTestAction>()
        nilBinder.bind(store: store, undoManager: nil)
        #expect(store.undoManager === um1)
        nilBinder.detach(store: store, undoManager: nil)
        #expect(store.undoManager === um1)

        // Also cover bind(nil) leaving no surviving binder after manual override.
        let store2 = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let tracker2 = BoundStoreTracker<BindingTestState, BindingTestAction>()
        tracker2.bind(store: store2, undoManager: um1)
        store2.undoManager = externalManager
        tracker2.bind(store: store2, undoManager: nil)
        store2.undoManager = um1
        tracker2.detach(store: store2, undoManager: nil)
        #expect(store2.undoManager === um1)
    }

    @Test("isPresented and item bindings ignore redundant dismiss writes and support non-nil writes")
    @MainActor
    func isPresentedAndItemBindingsDeduplicateDismiss() {
        var dispatchCount = 0
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: { state, action in
                dispatchCount += 1
                return bindingTestReducer(state: &state, action: action)
            }
        )

        let boolBinding = store.binding(isPresented: \.isSheetPresented, dismiss: .setSheetPresented(false))
        boolBinding.wrappedValue = false
        boolBinding.wrappedValue = true
        #expect(dispatchCount == 0)

        store.send(.setSheetPresented(true))
        #expect(dispatchCount == 1)
        boolBinding.wrappedValue = false
        boolBinding.wrappedValue = false
        #expect(dispatchCount == 2)

        let firstID = UUID()
        let secondID = UUID()
        let itemBinding = store.binding(item: \.selectedID, dismiss: .setSelectedID(nil))
        itemBinding.wrappedValue = nil
        itemBinding.wrappedValue = firstID
        #expect(dispatchCount == 2)

        store.send(.setSelectedID(firstID))
        #expect(itemBinding.wrappedValue == firstID)
        itemBinding.wrappedValue = secondID
        #expect(dispatchCount == 3)
        itemBinding.wrappedValue = nil
        itemBinding.wrappedValue = nil
        #expect(dispatchCount == 4)
        #expect(store.selectedID == nil)
    }

    @Test("update after detach does not re-bind, and deinit without detach unbinds UndoManager")
    @MainActor
    func detachGatesUpdateAndDeinitUnbinds() {
        let store = Store<BindingTestState, BindingTestAction>(
            initialState: BindingTestState(),
            reducer: bindingTestReducer
        )
        let manager = UndoManager()

        let tracker = BoundStoreTracker<BindingTestState, BindingTestAction>()
        tracker.appear(store: store, undoManager: manager)
        #expect(store.undoManager === manager)

        tracker.detach(store: store, undoManager: manager)
        #expect(store.undoManager == nil)

        tracker.update(store: store, undoManager: manager)
        #expect(store.undoManager == nil, "stale update after disappear must not re-bind")

        do {
            let scopedTracker = BoundStoreTracker<BindingTestState, BindingTestAction>()
            scopedTracker.appear(store: store, undoManager: manager)
            #expect(store.undoManager === manager)
        }
        #expect(store.undoManager == nil, "tracker deinit without detach must clean up UndoManager")
    }

    @Test("sequentially allocated stores after deallocation receive distinct instanceIDs")
    @MainActor
    func sequentialStoreDeallocationsProduceDistinctInstanceIDs() {
        func allocateReleasedID() -> UInt64 {
            let store = Store<BindingTestState, BindingTestAction>(
                initialState: BindingTestState(),
                reducer: bindingTestReducer
            )
            return store.instanceID
        }
        var ids: Set<UInt64> = []
        for _ in 0..<16 {
            ids.insert(allocateReleasedID())
        }
        #expect(ids.count == 16)
    }
}
