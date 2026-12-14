//
//  StoreTests.swift
//  SwiduxTests
//
//  Tests for the generic Store with SwiduxObservable.
//

import Foundation
import Testing

@testable import Swidux

// MARK: - Test Observer

@Observable
@MainActor
final class TestStateObserver {
    var items: [TestEntity]
    var extras: [TestEntity]

    init(
        items: [TestEntity] = [],
        extras: [TestEntity] = []
    ) {
        self.items = items
        self.extras = extras
    }
}

// MARK: - SwiduxObservable Conformance

extension TestState: SwiduxObservable {
    typealias Observer = TestStateObserver

    @MainActor
    static func makeObserver(from state: TestState) -> TestStateObserver {
        TestStateObserver(items: state.items, extras: state.extras)
    }

    @MainActor
    static func apply(_ snapshot: TestState, to observer: TestStateObserver) {
        observer.items = snapshot.items
        observer.extras = snapshot.extras
    }

    static func applyRestore(from snapshot: TestState, to current: inout TestState) {
        current.items = snapshot.items
        current.extras = snapshot.extras
    }
}

// MARK: - Test Reducer

func testReducer(
    state: inout TestState,
    action: TestAction
) -> Effect<TestAction>? {
    switch action {
    case .insert(let entity):
        if let index = state.items.firstIndex(where: { $0.id == entity.id }) {
            state.items[index] = entity
        } else {
            state.items.append(entity)
        }
    case .delete(let id):
        state.items.removeAll { $0.id == id }
    case .rename(let id, let name):
        if let index = state.items.firstIndex(where: { $0.id == id }) {
            state.items[index].name = name
        }
    case .noOp:
        break
    case .effectAction:
        break
    }
    return nil
}

// MARK: - Tests

@Suite("Store")
struct StoreTests {
    @Test("send dispatches action and updates observer")
    @MainActor
    func sendUpdatesObserver() {
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer
        )

        let entity = TestEntity(name: "Hello")
        store.send(.insert(entity))

        #expect(store.observer.items.first { $0.id == entity.id } == entity)
    }

    @Test("dynamicMemberLookup forwards to observer")
    @MainActor
    func dynamicMemberLookup() {
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer
        )

        let entity = TestEntity(name: "Test")
        store.send(.insert(entity))

        #expect(store.items.first { $0.id == entity.id } == entity)
        #expect(store.items.count == 1)
    }

    @Test("noOp action does not change state")
    @MainActor
    func noOpDoesNotChange() {
        let entity = TestEntity(name: "Existing")
        var initial = TestState()
        initial.items = [entity]

        let store = Store<TestState, TestAction>(
            initialState: initial,
            reducer: testReducer
        )

        store.send(.noOp)
        #expect(store.items.count == 1)
        #expect(store.items.first { $0.id == entity.id }?.name == "Existing")
    }

    @Test("plugins receive lifecycle callbacks")
    @MainActor
    func pluginLifecycle() {
        var willReduceCalled = false
        var reduceCalled = false
        var afterReduceCalled = false

        let spy = SpyPlugin<TestState, TestAction>(
            onWillReduce: { willReduceCalled = true },
            onReduce: { reduceCalled = true },
            onAfterReduce: { afterReduceCalled = true }
        )

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            plugins: [spy]
        )

        store.send(.noOp)

        #expect(willReduceCalled)
        #expect(reduceCalled)
        #expect(afterReduceCalled)
    }

    @Test("effects dispatch follow-up actions")
    @MainActor
    func effectsDispatchFollowUp() async throws {
        let effectEntity = TestEntity(name: "From Effect")
        let (inserted, insertedIn) = AsyncStream<Void>.makeStream()
        defer { insertedIn.finish() }

        func reducer(state: inout TestState, action: TestAction) -> Effect<TestAction>? {
            switch action {
            case .noOp:
                return Effect { send in
                    await send(.insert(effectEntity))
                }
            case .insert(let entity):
                state.items.append(entity)
                insertedIn.yield()
                return nil
            default:
                return nil
            }
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: reducer
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        // Deterministic: the reducer signals when the follow-up action lands.
        try await awaitSignal(inserted)

        #expect(store.items.contains(effectEntity))
    }

    @Test("re-entrant send is deferred and runs after the current cycle")
    @MainActor
    func reentrantSendDefers() {
        let e1 = TestEntity(name: "Outer")
        let e2 = TestEntity(name: "Inner")

        let holder = StoreHolder()
        var resent = false
        let spy = SpyPlugin<TestState, TestAction>(
            onWillReduce: {
                if !resent {
                    resent = true
                    holder.store?.send(.insert(e2))
                }
            }
        )
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            plugins: [spy]
        )
        holder.store = store

        store.send(.insert(e1))

        // The inner send must be deferred, then run as a full cycle — neither
        // mutation may be lost to a stale-state clobber.
        #expect(store.items.contains(e1))
        #expect(store.items.contains(e2))
    }

    @Test("multiple re-entrant sends run in FIFO order")
    @MainActor
    func reentrantSendsAreFIFO() {
        let id = UUID()
        let holder = StoreHolder()
        var resent = false
        let spy = SpyPlugin<TestState, TestAction>(
            onWillReduce: {
                if !resent {
                    resent = true
                    holder.store?.send(.rename(id, "first"))
                    holder.store?.send(.rename(id, "second"))
                }
            }
        )
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            plugins: [spy]
        )
        holder.store = store

        store.send(.insert(TestEntity(id: id, name: "original")))

        // Deferred renames apply after the insert, in dispatch order.
        #expect(store.items.first { $0.id == id }?.name == "second")
    }

    @Test("re-entrant action that itself re-entrantly sends drains FIFO")
    @MainActor
    func reentrantSendDuringDrainAppendsFIFO() {
        let id = UUID()
        let holder = StoreHolder()
        var queuedFirst = false
        var queuedFollowUp = false
        let spy = SpyPlugin<TestState, TestAction>(
            onWillReduce: {
                if !queuedFirst {
                    // Re-entrant from the initial dispatch: queues a pending action.
                    queuedFirst = true
                    holder.store?.send(.rename(id, "first"))
                } else if !queuedFollowUp {
                    // Re-entrant from *draining* "first": appends mid-drain and
                    // must still run in this pass, after "first".
                    queuedFollowUp = true
                    holder.store?.send(.rename(id, "follow-up"))
                }
            }
        )
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            plugins: [spy]
        )
        holder.store = store

        store.send(.insert(TestEntity(id: id, name: "original")))

        // The mid-drain append is drained in the same pass, in FIFO order.
        #expect(queuedFollowUp)
        #expect(store.items.first { $0.id == id }?.name == "follow-up")
    }

    @Test("undo restores previous state")
    @MainActor
    func undoRestores() {
        let undoPlugin = UndoPlugin<TestState, TestAction>()
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            undo: undoPlugin
        )

        let entity = TestEntity(name: "Added")
        store.send(.insert(entity))
        #expect(store.items.count == 1)
        #expect(store.canUndo)

        store.undo()
        #expect(store.items.count == 0)
        #expect(store.canRedo)
    }

    @Test("redo re-applies undone state")
    @MainActor
    func redoReapplies() {
        let undoPlugin = UndoPlugin<TestState, TestAction>()
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            undo: undoPlugin
        )

        let entity = TestEntity(name: "Added")
        store.send(.insert(entity))
        store.undo()
        #expect(store.items.count == 0)

        store.redo()
        #expect(store.items.count == 1)
        #expect(store.items.first { $0.id == entity.id }?.name == "Added")
    }

    @Test("one undo does not also revert an earlier edit to a different item")
    @MainActor
    func coalescingRunEndsAtNonUndoableAction() {
        let a = TestEntity(name: "a")
        let b = TestEntity(name: "b")
        let isRename: @Sendable (TestAction) -> Bool = { if case .rename = $0 { true } else { false } }
        let undoPlugin = UndoPlugin<TestState, TestAction>(isUndoable: isRename, coalescing: isRename)
        var initial = TestState()
        initial.items = [a, b]
        let store = Store(initialState: initial, reducer: testReducer, undo: undoPlugin)

        store.send(.rename(a.id, "a2"))  // type into A's field
        store.send(.noOp)  // e.g. `.selectItem(b)` — not undoable, not coalescing
        store.send(.rename(b.id, "b2"))  // type into B's field
        store.undo()

        #expect(store.items.first { $0.id == b.id }?.name == "b")
        #expect(store.items.first { $0.id == a.id }?.name == "a2", "one undo also reverted the edit to A")
    }

    @Test("Store undo parameter drives undo and redo")
    @MainActor
    func undoPluginIsConfigured() {
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            undo: UndoPlugin<TestState, TestAction>()
        )

        let entity = TestEntity(name: "Added")
        store.send(.insert(entity))
        #expect(store.canUndo, "snapshots accumulated while canUndo stayed false")

        store.undo()
        #expect(!store.items.contains(entity), "undo() was a no-op")
        store.redo()
        #expect(store.items.contains(entity))
    }

    @Test("SwiduxReducer convenience initializers support Environment and Void")
    @MainActor
    func reducerConvenienceInitializersWork() {
        let storeWithEnv = Store(
            initialState: TestState(),
            reducer: EnvTestReducer(),
            environment: "Prefix"
        )
        let entity = TestEntity(name: "Item")
        storeWithEnv.send(.insert(entity))
        #expect(storeWithEnv.items.first?.name == "Prefix:Item")

        let voidStore = Store(
            initialState: TestState(),
            reducer: VoidTestReducer(),
            undo: UndoPlugin<TestState, TestAction>()
        )
        voidStore.send(.insert(entity))
        #expect(voidStore.items == [entity])
        voidStore.undo()
        #expect(voidStore.items.isEmpty)
    }

    @Test("flush(timeout:) returns false on hang or non-positive timeout and true on completion")
    @MainActor
    func flushWithTimeoutReturnsOnHang() async {
        final class HangingFlushPlugin: SwiduxPlugin {
            typealias State = TestState
            typealias Action = TestAction
            func flush() async {
                try? await Task.sleep(for: .seconds(60))
            }
        }
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            plugins: [HangingFlushPlugin()]
        )

        let clock = ContinuousClock()
        let start = clock.now
        let timedOut = await store.flush(timeout: .milliseconds(40))
        let elapsed = clock.now - start

        #expect(!timedOut)
        #expect(elapsed < .seconds(15))

        let zeroResult = await store.flush(timeout: .zero)
        #expect(!zeroResult)

        let cleanStore = Store<TestState, TestAction>(initialState: TestState(), reducer: testReducer)
        let cleanResult = await cleanStore.flush(timeout: .seconds(10))
        #expect(cleanResult)
    }

    @Test("multiple send calls accumulate state")
    @MainActor
    func multipleSends() {
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer
        )

        let e1 = TestEntity(name: "One")
        let e2 = TestEntity(name: "Two")
        let e3 = TestEntity(name: "Three")

        store.send(.insert(e1))
        store.send(.insert(e2))
        store.send(.insert(e3))

        #expect(store.items.count == 3)
    }

    @Test("canUndo and canRedo update after each operation")
    @MainActor
    func undoRedoFlags() {
        let undoPlugin = UndoPlugin<TestState, TestAction>()
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: testReducer,
            undo: undoPlugin
        )

        #expect(!store.canUndo)
        #expect(!store.canRedo)

        store.send(.insert(TestEntity(name: "A")))
        #expect(store.canUndo)
        #expect(!store.canRedo)

        store.undo()
        #expect(!store.canUndo)
        #expect(store.canRedo)

        store.redo()
        #expect(store.canUndo)
        #expect(!store.canRedo)
    }
}

// MARK: - Platform UndoManager

/// The three ways a user reaches undo: the Edit menu and shake-to-undo drive
/// the platform `UndoManager` (`undoManager.undo()`), while an in-app button —
/// or the macOS `CommandGroup` the tutorial installs — calls `store.undo()`.
/// Whichever one they use, the other must stay in step.
@Suite("Store and the platform UndoManager")
@MainActor
struct StoreUndoManagerTests {
    private static let isRename: @Sendable (TestAction) -> Bool = { if case .rename = $0 { true } else { false } }

    private static func makeStore(
        _ entity: TestEntity,
        coalescing: Bool = false
    ) -> Store<TestState, TestAction> {
        let never: @Sendable (TestAction) -> Bool = { _ in false }
        let undoPlugin = UndoPlugin<TestState, TestAction>(
            isUndoable: isRename, coalescing: coalescing ? isRename : never)
        var initial = TestState()
        initial.items = [entity]
        return Store(initialState: initial, reducer: testReducer, undo: undoPlugin)
    }

    /// Runs `body` as one UI event. With `groupsByEvent` (the default) the
    /// manager opens a group on the first registration and closes it at the end
    /// of the run loop pass, so one pass ends the event.
    private func event(_ undoManager: UndoManager, _ body: () -> Void) {
        body()
        // A run loop with nothing scheduled returns without making a pass.
        RunLoop.current.add(Timer(timeInterval: 0, repeats: false) { _ in }, forMode: .default)
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        #expect(undoManager.groupingLevel == 0)
    }

    @Test("coalesced actions register one platform undo step")
    func coalescedActionsRegisterOnce() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a, coalescing: true)
        let undoManager = UndoManager()
        store.undoManager = undoManager

        for name in ["h", "he", "hel"] {
            event(undoManager) { store.send(.rename(a.id, name)) }
        }
        undoManager.undo()  // Edit ▸ Undo

        #expect(store.items.first { $0.id == a.id }?.name == "a")
        #expect(!store.canUndo)
        #expect(!undoManager.canUndo, "the UndoManager still offers Undo with nothing left to undo")
    }

    @Test("an action the undo plugin doesn't snapshot registers nothing")
    func unsnapshottedActionRegistersNothing() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a)
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.send(.noOp) }

        #expect(!store.canUndo)
        #expect(!undoManager.canUndo, "an Undo that would revert an older, unrelated step")
    }

    @Test("system Undo after an in-app undo does not redo")
    func systemUndoAfterInAppUndo() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a)
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.send(.rename(a.id, "b")) }
        event(undoManager) { store.undo() }  // the app's Undo button
        #expect(store.items.first { $0.id == a.id }?.name == "a")

        undoManager.undo()  // shake to undo
        #expect(
            store.items.first { $0.id == a.id }?.name == "a",
            "system Undo re-applied the change the user just undid"
        )
        #expect(!undoManager.canUndo)

        undoManager.redo()  // and system Redo redoes the in-app undo
        #expect(store.items.first { $0.id == a.id }?.name == "b")
        #expect(!store.canRedo)
    }

    @Test("in-app redo after a system undo stays in step with the UndoManager")
    func inAppRedoAfterSystemUndo() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a)
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.send(.rename(a.id, "b")) }
        undoManager.undo()
        #expect(store.items.first { $0.id == a.id }?.name == "a")

        event(undoManager) { store.redo() }  // the app's Redo button
        #expect(store.items.first { $0.id == a.id }?.name == "b")
        #expect(!undoManager.canRedo)

        undoManager.undo()
        #expect(store.items.first { $0.id == a.id }?.name == "a", "system Undo reverts the in-app redo")
    }

    @Test("UndoManager registration follows Store undo parameter")
    func undoManagerFollowsUndoParameter() {
        let a = TestEntity(name: "a")
        var initial = TestState()
        initial.items = [a]
        let store = Store<TestState, TestAction>(
            initialState: initial,
            reducer: testReducer,
            undo: UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
        )
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.send(.noOp) }
        #expect(!undoManager.canUndo)

        event(undoManager) { store.send(.rename(a.id, "b")) }
        #expect(undoManager.canUndo, "shake and Edit-menu undo never appeared")

        undoManager.undo()
        #expect(store.items.first { $0.id == a.id }?.name == "a")
    }

    @Test("on a shared UndoManager, store.undo() is the window's Undo")
    func inAppUndoOnSharedManagerIsTheWindowsUndo() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a)
        let undoManager = UndoManager()
        store.undoManager = undoManager
        final class TextField { var undone = false }
        let textField = TextField()

        event(undoManager) { store.send(.rename(a.id, "b")) }
        event(undoManager) { undoManager.registerUndo(withTarget: textField) { $0.undone = true } }

        // One history: the most recent step is the text field's, so that is
        // what the in-app button undoes, exactly as Edit ▸ Undo would.
        event(undoManager) { store.undo() }
        #expect(textField.undone)
        #expect(store.items.first { $0.id == a.id }?.name == "b")

        event(undoManager) { store.undo() }
        #expect(store.items.first { $0.id == a.id }?.name == "a")
        #expect(!undoManager.canUndo && !store.canUndo)
    }

    @Test("on a shared UndoManager, store.undo() and redo() still step non-store edits when store history is empty")
    func inAppUndoAndRedoOnSharedManagerWithOnlyExternalSteps() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a)
        let undoManager = UndoManager()
        store.undoManager = undoManager
        final class TextField {
            var value = "before"
        }
        let textField = TextField()

        event(undoManager) {
            textField.value = "after"
            undoManager.registerUndo(withTarget: textField) { target in
                let current = target.value
                target.value = "before"
                undoManager.registerUndo(withTarget: target) { $0.value = current }
            }
        }
        #expect(!store.canUndo && undoManager.canUndo)

        event(undoManager) { store.undo() }
        #expect(textField.value == "before")
        #expect(!store.canRedo && undoManager.canRedo)

        event(undoManager) { store.redo() }
        #expect(textField.value == "after")
        #expect(undoManager.canUndo && !undoManager.canRedo)
    }

    @Test("deallocating a store off the main thread still removes its steps from UndoManager")
    func offMainThreadStoreDeinitRemovesSteps() async throws {
        let undoManager = UndoManager()
        let boxed: UncheckedStoreBox<TestState, TestAction> = {
            let a = TestEntity(name: "a")
            let store = Self.makeStore(a)
            store.undoManager = undoManager
            event(undoManager) { store.send(.rename(a.id, "b")) }
            #expect(undoManager.canUndo)
            return UncheckedStoreBox(store: store)
        }()
        await Task.detached {
            _ = boxed.take()
        }.value
        try await poll(until: { !undoManager.canUndo })
        #expect(!undoManager.canUndo)
    }

    @Test("a deallocated store takes its steps off the UndoManager")
    func deallocatedStoreRemovesItsSteps() {
        let undoManager = UndoManager()
        weak var weakStore: Store<TestState, TestAction>?
        do {
            let a = TestEntity(name: "a")
            let store = Self.makeStore(a)
            store.undoManager = undoManager
            event(undoManager) { store.send(.rename(a.id, "b")) }
            weakStore = store
        }
        #expect(weakStore == nil, "premise: the manager doesn't keep the store alive")
        #expect(!undoManager.canUndo, "Edit ▸ Undo still offered for a store nobody holds")
    }

    @Test("detaching undoManager before deinit still removes steps from previously attached UndoManager")
    func detachedStoreStillRemovesStepsOnDeinit() {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        do {
            let a = TestEntity(name: "a")
            let store = Self.makeStore(a)
            store.undoManager = undoManager
            undoManager.beginUndoGrouping()
            store.send(.rename(a.id, "b"))
            undoManager.endUndoGrouping()
            #expect(undoManager.canUndo)
            store.undoManager = nil
        }
        #expect(!undoManager.canUndo)
    }

    #if os(macOS)
    @Test("Edit ▸ Undo of a step whose store is gone does not trap")
    func undoAfterStoreDeinitDoesNotTrap() async {
        await #expect(processExitsWith: .success) {
            await MainActor.run {
                let undoManager = UndoManager()
                undoManager.groupsByEvent = false
                let semaphore = DispatchSemaphore(value: 0)
                let boxed: UncheckedStoreBox<TestState, TestAction> = {
                    let a = TestEntity(name: "a")
                    var initial = TestState()
                    initial.items = [a]
                    let store = Store(
                        initialState: initial,
                        reducer: testReducer,
                        undo: UndoPlugin<TestState, TestAction>()
                    )
                    store.undoManager = undoManager
                    undoManager.beginUndoGrouping()
                    store.send(.rename(a.id, "b"))
                    undoManager.endUndoGrouping()
                    return UncheckedStoreBox(store: store)
                }()
                DispatchQueue.global().async {
                    boxed.release()
                    semaphore.signal()
                }
                semaphore.wait()
                precondition(undoManager.canUndo, "premise: the step outlived its store")
                undoManager.undo()  // must be inert, not a call into freed memory
            }
        }
    }
    #endif

    @Test("in-app undo and redo work when the UndoManager holds none of the store's steps")
    func inAppUndoWithoutPlatformSteps() {
        let a = TestEntity(name: "a")
        let store = Self.makeStore(a)
        store.send(.rename(a.id, "b"))  // before any UndoManager was attached
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.undo() }
        #expect(store.items.first { $0.id == a.id }?.name == "a")
        #expect(!undoManager.canUndo, "an inverse registered outside an undo is filed as a new undo")

        event(undoManager) { store.redo() }
        #expect(store.items.first { $0.id == a.id }?.name == "b")
        #expect(!undoManager.canUndo)
    }

    @Test("undo from afterReduce on first edit stays synchronized with UndoManager")
    func afterReduceUndoOnFirstEditStaysSynchronized() {
        let a = TestEntity(name: "a")
        let holder = StoreHolder()
        var didUndo = false
        let spy = SpyPlugin<TestState, TestAction>(
            onAfterReduce: {
                if !didUndo {
                    didUndo = true
                    holder.store?.undo()
                }
            }
        )
        let undoPlugin = UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
        var initial = TestState()
        initial.items = [a]
        let store = Store(initialState: initial, reducer: testReducer, undo: undoPlugin, plugins: [spy])
        holder.store = store
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.send(.rename(a.id, "b")) }

        #expect(store.items.first { $0.id == a.id }?.name == "a")
        #expect(!store.canUndo && !undoManager.canUndo)
        #expect(store.canRedo && undoManager.canRedo)
    }

    @Test("UndoManager step eviction on maxDepth, clearUndoHistory, and Store deinit keep external steps")
    func undoManagerSurgicalEvictionPreservesExternalTargets() {
        final class ExternalTarget {
            var undoCount = 0
        }
        let external = ExternalTarget()
        let undoManager = UndoManager()
        let entity = TestEntity(name: "v0")

        do {
            var initial = TestState()
            initial.items = [entity]
            let undo = UndoPlugin<TestState, TestAction>(maxDepth: 2, isUndoable: Self.isRename)
            let store = Store(initialState: initial, reducer: testReducer, undo: undo)
            store.undoManager = undoManager

            event(undoManager) { undoManager.registerUndo(withTarget: external) { $0.undoCount += 1 } }
            event(undoManager) { store.send(.rename(entity.id, "v1")) }
            event(undoManager) { store.send(.rename(entity.id, "v2")) }
            event(undoManager) { store.send(.rename(entity.id, "v3")) }

            // Evicting "v1" from maxDepth: 2 must preserve the external step.
            store.clearUndoHistory()
            #expect(!store.canUndo && !store.canRedo)
            #expect(undoManager.canUndo)
            undoManager.undo()
            #expect(external.undoCount == 1)
            #expect(!undoManager.canUndo)
        }

        // Verify Store deinit also removes only its own steps on a shared manager.
        do {
            let deinitManager = UndoManager()
            weak var weakStore: Store<TestState, TestAction>?
            do {
                var initial = TestState()
                initial.items = [entity]
                let store = Store(
                    initialState: initial,
                    reducer: testReducer,
                    undo: UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
                )
                store.undoManager = deinitManager
                weakStore = store

                event(deinitManager) { deinitManager.registerUndo(withTarget: external) { $0.undoCount += 1 } }
                event(deinitManager) { store.send(.rename(entity.id, "temp")) }
            }
            #expect(weakStore == nil)
            #expect(deinitManager.canUndo)
            deinitManager.undo()
            #expect(external.undoCount == 2)
            #expect(!deinitManager.canUndo)
        }
    }

    @Test("re-entrant undo followed by redo from a plugin hook runs in FIFO order")
    func reentrantUndoAndRedoRunInFIFOOrder() {
        let a = TestEntity(name: "a")
        let holder = StoreHolder()
        var triggered = false
        let spy = SpyPlugin<TestState, TestAction>(
            onAfterReduce: {
                if !triggered {
                    triggered = true
                    holder.store?.undo()
                    holder.store?.redo()
                }
            }
        )
        let undoPlugin = UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
        var initial = TestState()
        initial.items = [a]
        let store = Store(initialState: initial, reducer: testReducer, undo: undoPlugin, plugins: [spy])
        holder.store = store
        let undoManager = UndoManager()
        store.undoManager = undoManager

        event(undoManager) { store.send(.rename(a.id, "b")) }

        #expect(store.items.first { $0.id == a.id }?.name == "b")
        #expect(store.canUndo && undoManager.canUndo)
        #expect(!store.canRedo && !undoManager.canRedo)
    }

    @Test("re-entrant undo followed by send and clearUndoHistory run in FIFO order")
    func reentrantUndoThenSendAndClearRunInFIFOOrder() {
        // 1. undo() followed by send() -> undo reverts "b" to "a", then send sets "c".
        do {
            let a = TestEntity(name: "a")
            let holder = StoreHolder()
            var triggered = false
            let spy = SpyPlugin<TestState, TestAction>(
                onAfterReduce: {
                    if !triggered {
                        triggered = true
                        holder.store?.undo()
                        holder.store?.send(.rename(a.id, "c"))
                    }
                }
            )
            let undoPlugin = UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
            var initial = TestState()
            initial.items = [a]
            let store = Store(initialState: initial, reducer: testReducer, undo: undoPlugin, plugins: [spy])
            holder.store = store
            let undoManager = UndoManager()
            store.undoManager = undoManager

            event(undoManager) { store.send(.rename(a.id, "b")) }

            #expect(store.items.first { $0.id == a.id }?.name == "c")
            #expect(store.canUndo && undoManager.canUndo)
        }

        // 2. undo() followed by clearUndoHistory() -> undo reverts to "a", then history clears.
        do {
            let a = TestEntity(name: "a")
            let holder = StoreHolder()
            var triggered = false
            let spy = SpyPlugin<TestState, TestAction>(
                onAfterReduce: {
                    if !triggered {
                        triggered = true
                        holder.store?.undo()
                        holder.store?.clearUndoHistory()
                    }
                }
            )
            let undoPlugin = UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
            var initial = TestState()
            initial.items = [a]
            let store = Store(initialState: initial, reducer: testReducer, undo: undoPlugin, plugins: [spy])
            holder.store = store
            let undoManager = UndoManager()
            store.undoManager = undoManager

            event(undoManager) { store.send(.rename(a.id, "b")) }

            #expect(store.items.first { $0.id == a.id }?.name == "a")
            #expect(!store.canUndo && !store.canRedo)
            #expect(!undoManager.canUndo && !undoManager.canRedo)
        }
    }

    @Test("multi-window UndoManager preserves originating owner for undo/redo, clear, and eviction")
    func multiWindowUndoManagerPreservesOriginatingOwner() {
        let a = TestEntity(name: "v0")
        let undoA = UndoManager()
        let undoB = UndoManager()
        undoA.groupsByEvent = false
        undoB.groupsByEvent = false

        // 1. Edit on undoA, switch to empty undoB, undo/redo on undoA keeps inverse on undoA.
        do {
            let store = Self.makeStore(a)
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()
            #expect(undoA.canUndo)

            store.undoManager = undoB
            #expect(!undoB.canUndo)

            undoA.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(undoA.canRedo)
            #expect(!undoB.canRedo)

            undoA.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(undoA.canUndo)
            #expect(!undoB.canUndo)
        }

        // 2. Edit across undoA and undoB -> clearUndoHistory removes steps from both managers.
        do {
            let store = Self.makeStore(a)
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()

            store.undoManager = undoB
            undoB.beginUndoGrouping()
            store.send(.rename(a.id, "v2"))
            undoB.endUndoGrouping()

            #expect(undoA.canUndo && undoB.canUndo)
            store.clearUndoHistory()
            #expect(!undoA.canUndo && !undoB.canUndo)
        }

        // 3. Eviction at maxDepth after switching to undoB removes evicted step from undoA.
        do {
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: testReducer,
                undo: UndoPlugin<TestState, TestAction>(maxDepth: 2, isUndoable: Self.isRename)
            )
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v2"))
            undoA.endUndoGrouping()

            store.undoManager = undoB
            undoB.beginUndoGrouping()
            store.send(.rename(a.id, "v3"))
            undoB.endUndoGrouping()

            // v1 was evicted from undoA while v2 remains on undoA and v3 sits on undoB.
            #expect(undoA.canUndo && undoB.canUndo)
            undoB.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!undoB.canUndo)
            #expect(undoA.canUndo)

            undoA.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(!undoA.canUndo, "v1 step must have been evicted from undoA")
        }

        // 4. Re-entrant undoA.undo()/redo() while dispatching after switching to undoB
        // preserves stepManagers ownership for clearUndoHistory() and eviction.
        do {
            let holder = StoreHolder()
            var didReentrantUndo = false
            var didReentrantRedo = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    switch action {
                    case .rename(let id, let name):
                        if name == "trigger-undo", !didReentrantUndo {
                            didReentrantUndo = true
                            undoA.undo()
                        } else if name == "trigger-redo", !didReentrantRedo {
                            didReentrantRedo = true
                            undoA.redo()
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                        return nil
                    default:
                        return nil
                    }
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action {
                        return name != "trigger-undo" && name != "trigger-redo"
                    }
                    return false
                })
            )
            holder.store = store
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()
            store.undoManager = undoB

            store.send(.rename(a.id, "trigger-undo"))
            #expect(undoA.canRedo)
            #expect(!undoB.canRedo)
            store.clearUndoHistory()
            #expect(!undoA.canRedo, "re-entrant undo inverse on undoA must be tracked for clearUndoHistory")

            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v2"))
            undoA.endUndoGrouping()
            undoA.undo()
            store.undoManager = nil

            store.send(.rename(a.id, "trigger-redo"))
            #expect(undoA.canUndo)
            store.clearUndoHistory()
            #expect(!undoA.canUndo, "re-entrant redo inverse on undoA must be tracked for clearUndoHistory")
            _ = holder
        }

        // 5. Non-re-entrant out-of-order undo/redo across undoA and undoB keeps remaining steps usable.
        do {
            let store = Self.makeStore(a)
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()

            store.undoManager = undoB
            undoB.beginUndoGrouping()
            store.send(.rename(a.id, "v2"))
            undoB.endUndoGrouping()

            // Out-of-order undo on undoA restores one step cleanly and leaves undoB able to undo the remaining one.
            undoA.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(undoA.canRedo)
            #expect(!undoA.canUndo)
            #expect(undoB.canUndo)
            #expect(store.canUndo && store.canRedo)

            // Out-of-order redo on undoA vs undoB keeps managers aligned.
            undoB.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!undoB.canUndo && !store.canUndo)
            #expect(undoA.canRedo && undoB.canRedo)

            // Redo undoB (older redo target) first, leaving undoA's redo intact.
            undoB.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(undoB.canUndo && !undoB.canRedo)
            #expect(undoA.canRedo)

            undoA.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(undoA.canUndo && undoB.canUndo)
            #expect(!store.canRedo && !undoA.canRedo && !undoB.canRedo)
        }

        // 6. Re-entrant out-of-order undoA.undo() during dispatch followed by new edit leaves zero orphaned actions.
        do {
            let holder = StoreHolder()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    switch action {
                    case .rename(let id, let name):
                        if name == "trigger", !triggered {
                            triggered = true
                            undoA.undo()
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                        return nil
                    default:
                        return nil
                    }
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()

            store.undoManager = undoB
            undoB.beginUndoGrouping()
            store.send(.rename(a.id, "v2"))
            undoB.endUndoGrouping()

            store.send(.rename(a.id, "trigger"))
            #expect(undoA.canRedo && undoB.canUndo)

            // A new undoable edit on undoB clears redoStack including undoA's swapped target.
            undoB.beginUndoGrouping()
            store.send(.rename(a.id, "v3"))
            undoB.endUndoGrouping()
            #expect(!store.canRedo && !undoA.canRedo && !undoB.canRedo)
            _ = holder
        }

        // 7. Re-entrant undoManager.undo() during an UNDOABLE groupsByEvent == true dispatch keeps redo intact.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "v2", !triggered {
                            triggered = true
                            manager.undo()
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: Self.isRename)
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            event(manager) { store.send(.rename(a.id, "v2")) }

            // Re-entrant manager.undo() popped T2 onto redo and restored "v1" after reducer ran.
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(manager.canRedo == store.canRedo && manager.canRedo == true)
            #expect(manager.canUndo == store.canUndo && manager.canUndo == true)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            manager.undo()
            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            _ = holder
        }

        // 8. Re-entrant send(undoable) followed by undoManager.undo() during dispatch keeps canRedo aligned.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            holder.store?.send(.rename(id, "v2"))
                            manager.undo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }

            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(!store.canRedo && !manager.canRedo)
            #expect(store.canUndo && manager.canUndo)

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(store.canRedo && manager.canRedo)
            #expect(!store.canUndo && !manager.canUndo)
            _ = holder
        }

        // 9. Re-entrant clearUndoHistory() with undoA.undo() leaves no zombie inverse.
        do {
            let holder = StoreHolder()
            var mode = ""
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "clear-then-undo" {
                            holder.store?.clearUndoHistory()
                            undoA.undo()
                            return nil
                        }
                        if name == "undo-then-clear" {
                            undoA.undo()
                            holder.store?.clearUndoHistory()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    _ = mode
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action {
                        return name != "clear-then-undo" && name != "undo-then-clear"
                    }
                    return false
                })
            )
            holder.store = store
            store.undoManager = undoA

            mode = "a"
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()
            store.send(.rename(a.id, "clear-then-undo"))
            #expect(!store.canUndo && !store.canRedo && !undoA.canUndo && !undoA.canRedo)

            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v2"))
            undoA.endUndoGrouping()
            store.send(.rename(a.id, "undo-then-clear"))
            #expect(!store.canUndo && !store.canRedo && !undoA.canUndo && !undoA.canRedo)
            _ = holder
        }

        // 10. Direct store.undo()/redo() while another UndoManager isUndoing/isRedoing clears previous owner.
        #expect(!undoB.canUndo && !undoB.canRedo)
        do {
            let store = Self.makeStore(a)
            store.undoManager = undoA
            undoA.beginUndoGrouping()
            store.send(.rename(a.id, "v1"))
            undoA.endUndoGrouping()
            #expect(undoA.canUndo)

            store.undoManager = undoB
            let sentinel = NSObject()
            undoB.beginUndoGrouping()
            undoB.registerUndo(withTarget: sentinel) { _ in
                store.undo()
            }
            undoB.endUndoGrouping()
            undoB.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!undoA.canUndo, "undo() while undoB.isUndoing must clear target from previousOwner undoA")
            #expect(undoB.canRedo)

            store.undoManager = undoA
            let sentinelA = NSObject()
            undoA.beginUndoGrouping()
            undoA.registerUndo(withTarget: sentinelA) { _ in
                undoA.registerUndo(withTarget: sentinelA) { _ in
                    store.redo()
                }
            }
            undoA.endUndoGrouping()
            undoA.undo()
            undoA.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(!undoB.canRedo, "redo() while undoA.isRedoing must clear target from previousOwner undoB")
            #expect(undoA.canUndo)
        }

        // 11. Queued .platform undo()/redo() falling back to UndoPlugin preserves FIFO order during drain.
        do {
            let holder = StoreHolder()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            holder.store?.undo()
                            holder.store?.undo()
                            holder.store?.send(.rename(id, "v3"))
                            return nil
                        }
                        if name == "trigger-redo" {
                            holder.store?.redo()
                            holder.store?.redo()
                            holder.store?.send(.rename(id, "v4"))
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action {
                        return name != "trigger" && name != "trigger-redo"
                    }
                    return false
                })
            )
            holder.store = store

            store.send(.rename(a.id, "v1"))
            let triggerManager = UndoManager()
            store.undoManager = triggerManager
            event(triggerManager) { store.send(.rename(a.id, "v2")) }

            event(triggerManager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v3")

            let manager = UndoManager()
            store.undoManager = nil
            store.send(.rename(a.id, "v3a"))
            store.undoManager = manager
            event(manager) { store.send(.rename(a.id, "v3b")) }
            manager.undo()
            store.undoManager = nil
            store.undo()
            store.undoManager = manager
            event(manager) { store.send(.rename(a.id, "trigger-redo")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v4")
            _ = holder
        }

        // 12. Re-entrant undoManager.undo(); undoManager.redo() during dispatch stays synchronized.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            manager.undo()
                            manager.redo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(store.canUndo && manager.canUndo)
            #expect(!store.canRedo && !manager.canRedo)

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            _ = holder
        }

        // 13. Re-entrant undoManager.redo(); undoManager.undo() during dispatch stays synchronized.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            manager.redo()
                            manager.undo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            manager.undo()
            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo && !manager.canUndo)
            #expect(store.canRedo && manager.canRedo)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            _ = holder
        }

        // 14. Re-entrant send(undoable); undoManager.undo(); undoManager.redo() keeps all steps aligned.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            holder.store?.send(.rename(id, "v3"))
                            manager.undo()
                            manager.redo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            event(manager) { store.send(.rename(a.id, "v2")) }
            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v3")
            #expect(store.canUndo && manager.canUndo && !store.canRedo && !manager.canRedo)

            manager.undo()
            manager.undo()
            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo && !manager.canUndo)

            manager.redo()
            manager.redo()
            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v3")
            #expect(!store.canRedo && !manager.canRedo)
            _ = holder
        }

        // 15. Re-entrant send(undoable); store.undo() (and .redo()) on empty UndoManager routes via UndoManager.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var mode = ""
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger-undo" {
                            holder.store?.send(.rename(id, "b"))
                            holder.store?.undo()
                            return nil
                        }
                        if name == "trigger-undo-redo" {
                            holder.store?.send(.rename(id, "c"))
                            holder.store?.undo()
                            holder.store?.redo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    _ = mode
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action {
                        return name != "trigger-undo" && name != "trigger-undo-redo"
                    }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            mode = "a"
            event(manager) { store.send(.rename(a.id, "trigger-undo")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo && !manager.canUndo)
            #expect(store.canRedo && manager.canRedo)

            event(manager) { store.send(.rename(a.id, "trigger-undo-redo")) }
            #expect(store.items.first { $0.id == a.id }?.name == "c")
            #expect(store.canUndo && manager.canUndo)
            #expect(!store.canRedo && !manager.canRedo)
            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            _ = holder
        }

        // 16. Invalidated eager redo inverse does not leave a phantom undo step on UndoPlugin.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            holder.store?.send(.rename(id, "v2"))
                            holder.store?.undo()
                            manager.redo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")

            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!store.canUndo && !store.canRedo)
            #expect(!manager.canUndo && !manager.canRedo)
            _ = holder
        }

        // 17. External same-manager undo callback removes stale target without wedging NSUndoManager.
        do {
            let manager = UndoManager()
            let store = Self.makeStore(a)
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            event(manager) { store.send(.rename(a.id, "v2")) }
            let sentinel = NSObject()
            event(manager) {
                manager.registerUndo(withTarget: sentinel) { _ in
                    store.undo()
                }
            }

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(store.canUndo && store.canRedo)
            #expect(manager.canUndo && manager.undoCount == 1)
            #expect(manager.canRedo && manager.redoCount == 1)

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo)
            #expect(!manager.canUndo && manager.undoCount == 0)
            #expect(manager.canRedo && manager.redoCount == 2)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!manager.canRedo && manager.redoCount == 0)
            #expect(manager.canUndo && manager.undoCount == 2)
        }

        // 18. External same-manager redo callback removes stale target without wedging NSUndoManager.
        do {
            let manager = UndoManager()
            let store = Self.makeStore(a)
            store.undoManager = manager

            let sentinel = NSObject()
            event(manager) {
                manager.registerUndo(withTarget: sentinel) { _ in
                    manager.registerUndo(withTarget: sentinel) { _ in
                        store.redo()
                    }
                }
            }
            event(manager) { store.send(.rename(a.id, "v1")) }
            event(manager) { store.send(.rename(a.id, "v2")) }

            manager.undo()
            manager.undo()
            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo && !manager.canUndo)
            #expect(store.canRedo && manager.redoCount == 3)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(store.canUndo && store.canRedo)
            #expect(manager.canUndo && manager.undoCount == 1)
            #expect(manager.canRedo && manager.redoCount == 1)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!store.canRedo && !manager.canRedo && manager.redoCount == 0)
            #expect(store.canUndo && manager.canUndo && manager.undoCount == 2)
        }

        // 19. Same-group store edit + external undo callback calling store.undo() skips cancelled closure.
        do {
            let manager = UndoManager()
            let store = Self.makeStore(a)
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            let sentinel = NSObject()
            event(manager) {
                store.send(.rename(a.id, "v2"))
                manager.registerUndo(withTarget: sentinel) { _ in
                    store.undo()
                }
            }

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(store.canUndo && store.canRedo)
            #expect(manager.canUndo && manager.undoCount == 1)
            #expect(manager.canRedo && manager.redoCount == 1)

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo && !manager.canUndo && manager.undoCount == 0)
            #expect(manager.canRedo && manager.redoCount == 2)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!manager.canRedo && manager.redoCount == 0)
            #expect(manager.canUndo && manager.undoCount == 2)
        }

        // 20. Same-group store redo + external redo callback calling store.redo() skips cancelled closure.
        do {
            let manager = UndoManager()
            let store = Self.makeStore(a)
            store.undoManager = manager

            let sentinel = NSObject()
            event(manager) {
                manager.registerUndo(withTarget: sentinel) { _ in
                    manager.registerUndo(withTarget: sentinel) { _ in
                        store.redo()
                    }
                }
                store.send(.rename(a.id, "v1"))
            }
            event(manager) { store.send(.rename(a.id, "v2")) }

            manager.undo()
            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v0")
            #expect(!store.canUndo && !manager.canUndo)
            #expect(store.canRedo && manager.redoCount == 2)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v1")
            #expect(store.canUndo && store.canRedo)
            #expect(manager.canUndo && manager.undoCount == 1)
            #expect(manager.canRedo && manager.redoCount == 1)

            manager.redo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!manager.canRedo && manager.redoCount == 0)
            #expect(manager.canUndo && manager.undoCount == 2)
        }

        // 21. Same-group external undo callback calling clearUndoHistory() + new edit skips cancelled closure.
        do {
            let manager = UndoManager()
            let store = Self.makeStore(a)
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            let sentinel = NSObject()
            event(manager) {
                store.send(.rename(a.id, "v2"))
                manager.registerUndo(withTarget: sentinel) { _ in
                    store.clearUndoHistory()
                    store.send(.rename(a.id, "v3"))
                }
            }

            manager.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v3")
            #expect(!manager.canUndo && !manager.canRedo)
            #expect(store.canUndo && !store.canRedo)

            store.undo()
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
        }

        // 22. Queued .platform drain runs same-group clearUndoHistory() inline and cancels stale closure.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            holder.store?.undo()
                            return nil
                        }
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            let sentinel = NSObject()
            event(manager) {
                store.send(.rename(a.id, "v2"))
                manager.registerUndo(withTarget: sentinel) { _ in
                    store.clearUndoHistory()
                }
            }

            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(store.items.first { $0.id == a.id }?.name == "v2")
            #expect(!store.canUndo && !store.canRedo)
            #expect(!manager.canUndo && !manager.canRedo)
            _ = holder
        }

        // 23. Queued .platform drain preserves causal order for store.send inside external undo callback.
        do {
            let holder = StoreHolder()
            let manager = UndoManager()
            var triggered = false
            var renameLog: [String] = []
            var initial = TestState()
            initial.items = [a]
            let store = Store(
                initialState: initial,
                reducer: { state, action in
                    if case .rename(let id, let name) = action {
                        if name == "trigger", !triggered {
                            triggered = true
                            holder.store?.undo()
                            holder.store?.send(.rename(id, "final"))
                            return nil
                        }
                        renameLog.append(name)
                        if let i = state.items.firstIndex(where: { $0.id == id }) {
                            state.items[i].name = name
                        }
                    }
                    return nil
                },
                undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                    if case .rename(_, let name) = action { return name != "trigger" }
                    return false
                })
            )
            holder.store = store
            store.undoManager = manager

            event(manager) { store.send(.rename(a.id, "v1")) }
            let sentinel = NSObject()
            event(manager) {
                manager.registerUndo(withTarget: sentinel) { _ in
                    store.send(.rename(a.id, "during-undo"))
                }
            }

            renameLog.removeAll()
            event(manager) { store.send(.rename(a.id, "trigger")) }
            #expect(renameLog == ["during-undo", "final"])
            #expect(store.items.first { $0.id == a.id }?.name == "final")
            #expect(!manager.canRedo)
            _ = holder
        }
    }

    @Test("Queued platform undo isolates nested drain for onCancel and causal FIFO ordering")
    func queuedPlatformUndoIsolatesNestedDrainForOnCancelAndCausalOrder() async throws {
        let holder = StoreHolder()
        let manager = UndoManager()
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let a = TestEntity(name: "A")
        var triggered = false
        var actionLog: [String] = []
        var observedDuringCallback: [String] = []
        var initial = TestState()
        initial.items = [a]

        let store = Store(
            initialState: initial,
            reducer: { state, action in
                switch action {
                case .noOp:
                    return Effect.cancellable(id: "job", onCancel: .effectAction("cancelled")) { _ in
                        started.continuation.yield()
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                    }
                case .effectAction("cancel-job"):
                    actionLog.append("cancel-job")
                    return .cancel(id: "job")
                case .effectAction(let entry):
                    actionLog.append(entry)
                    return nil
                case .rename(let id, let name):
                    if name == "trigger", !triggered {
                        triggered = true
                        holder.store?.undo()
                        holder.store?.send(.effectAction("after-undo"))
                        return nil
                    }
                    if let i = state.items.firstIndex(where: { $0.id == id }) {
                        state.items[i].name = name
                    }
                    return nil
                default:
                    return nil
                }
            },
            undo: UndoPlugin<TestState, TestAction>(isUndoable: { action in
                if case .rename(_, let name) = action { return name != "trigger" }
                return false
            })
        )
        holder.store = store
        store.undoManager = manager
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(started.stream)

        event(manager) { store.send(.rename(a.id, "v1")) }
        let sentinel = NSObject()
        event(manager) {
            manager.registerUndo(withTarget: sentinel) { _ in
                store.send(.effectAction("cancel-job"))
                observedDuringCallback = actionLog
                store.send(.effectAction("second-in-callback"))
            }
        }

        event(manager) { store.send(.rename(a.id, "trigger")) }
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(observedDuringCallback == ["cancel-job", "cancelled"])
        #expect(actionLog == ["cancel-job", "cancelled", "second-in-callback", "after-undo"])
        _ = holder
    }

    @Test("Platform undo and redo inverse closures do not retain restored state")
    @MainActor
    func platformUndoAndRedoInverseClosuresDoNotRetainRestoredState() {
        let makeWitnessStore: @MainActor (UndoManager) -> Store<PlatformUndoWitnessState, PlatformUndoWitnessAction> = {
            undoManager in
            let store = Store(
                initialState: PlatformUndoWitnessState(),
                reducer: { state, action in
                    switch action {
                    case .set(let version, let payload):
                        state.version = version
                        state.payload = payload
                    case .clearPayloadNonUndoable:
                        state.payload = nil
                    }
                    return nil
                },
                undo: UndoPlugin<PlatformUndoWitnessState, PlatformUndoWitnessAction>(
                    isUndoable: { action in
                        if case .set = action { return true }
                        return false
                    }
                )
            )
            store.undoManager = undoManager
            return store
        }

        // 1. Platform undo (applyPlatformUndoStep) registers redo inverse without retaining step.state.
        do {
            weak var weakObj1: PlatformUndoWitnessObject?
            let um1 = UndoManager()
            let store1 = makeWitnessStore(um1)
            do {
                let obj1 = PlatformUndoWitnessObject()
                weakObj1 = obj1
                autoreleasepool {
                    event(um1) { store1.send(.set(version: 1, payload: obj1)) }
                    event(um1) { store1.send(.set(version: 2, payload: nil)) }
                }
            }
            autoreleasepool { um1.undo() }
            #expect(store1.state.version == 1)
            #expect(store1.state.payload != nil)
            autoreleasepool { store1.send(.clearPayloadNonUndoable) }
            #expect(weakObj1 == nil)
            #expect(um1.canRedo)
        }

        // 2. Platform redo (applyPlatformRedoStep) registers undo inverse without retaining step.state.
        do {
            weak var weakObj2: PlatformUndoWitnessObject?
            let um2 = UndoManager()
            let store2 = makeWitnessStore(um2)
            do {
                let obj2 = PlatformUndoWitnessObject()
                weakObj2 = obj2
                autoreleasepool {
                    event(um2) { store2.send(.set(version: 1, payload: obj2)) }
                }
            }
            autoreleasepool { um2.undo() }
            #expect(store2.state.version == 0)
            #expect(store2.state.payload == nil)
            autoreleasepool { um2.redo() }
            #expect(store2.state.version == 1)
            #expect(store2.state.payload != nil)
            autoreleasepool { store2.send(.clearPayloadNonUndoable) }
            #expect(weakObj2 == nil)
            #expect(um2.canUndo)
        }

        // 3. Direct store.undo() while manager.isUndoing registers redo inverse without retaining step.state.
        do {
            weak var weakObj3: PlatformUndoWitnessObject?
            let um3 = UndoManager()
            let store3 = makeWitnessStore(um3)
            do {
                let obj3 = PlatformUndoWitnessObject()
                weakObj3 = obj3
                autoreleasepool {
                    event(um3) { store3.send(.set(version: 1, payload: obj3)) }
                    event(um3) { store3.send(.set(version: 2, payload: nil)) }
                }
            }
            let sentinel = NSObject()
            autoreleasepool {
                event(um3) {
                    um3.registerUndo(withTarget: sentinel) { _ in
                        store3.undo()
                    }
                }
            }
            autoreleasepool { um3.undo() }
            #expect(store3.state.version == 1)
            #expect(store3.state.payload != nil)
            autoreleasepool { store3.send(.clearPayloadNonUndoable) }
            #expect(weakObj3 == nil)
            #expect(um3.canRedo)
            _ = sentinel
        }

        // 4. Direct store.redo() while manager.isRedoing registers undo inverse without retaining step.state.
        do {
            weak var weakObj4: PlatformUndoWitnessObject?
            let um4 = UndoManager()
            let store4 = makeWitnessStore(um4)
            do {
                let obj4 = PlatformUndoWitnessObject()
                weakObj4 = obj4
                autoreleasepool {
                    event(um4) { store4.send(.set(version: 1, payload: obj4)) }
                }
            }
            store4.undoManager = nil
            store4.undo()
            #expect(store4.state.version == 0)
            #expect(store4.state.payload == nil)
            um4.removeAllActions()
            store4.undoManager = um4

            let sentinel = NSObject()
            autoreleasepool {
                event(um4) {
                    um4.registerUndo(withTarget: sentinel) { _ in
                        um4.registerUndo(withTarget: sentinel) { _ in
                            store4.redo()
                        }
                    }
                }
            }
            autoreleasepool { um4.undo() }
            #expect(um4.canRedo)
            autoreleasepool { um4.redo() }
            #expect(store4.state.version == 1)
            #expect(store4.state.payload != nil)
            autoreleasepool { store4.send(.clearPayloadNonUndoable) }
            #expect(weakObj4 == nil)
            #expect(um4.canUndo)
            _ = sentinel
        }
    }
}

extension StoreTests {
    @Test("onCancel report runs inline in FIFO order without double-deferral")
    @MainActor
    func onCancelReportOrderIsPreserved() async throws {
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let log = SendableBox<[String]>([])
        let holder = StoreHolder()
        var armed = false
        var queuedOuter = false
        var queuedAfterFirst = false
        var sentFromCancel = false

        let spy = SpyPlugin<TestState, TestAction>(
            onWillReduce: {
                guard armed else { return }
                if !queuedOuter {
                    queuedOuter = true
                    holder.store?.send(.effectAction("queued1"))
                } else if !queuedAfterFirst {
                    queuedAfterFirst = true
                    holder.store?.send(.effectAction("queued2"))
                } else if log.value == ["queued1"], !sentFromCancel {
                    // Runs while dispatching `cancelled`: must reset `isAcceptingCancelReport`
                    // so genuine re-entrant sends still defer after `"queued2"`.
                    sentFromCancel = true
                    holder.store?.send(.effectAction("from-cancel"))
                }
            }
        )
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return .cancellable(id: "job", onCancel: .effectAction("cancelled")) { _ in
                        started.continuation.yield()
                        try await Task.sleep(for: .seconds(60))
                    }
                case .delete:
                    return .cancel(id: "job")
                case .effectAction(let entry):
                    log.value.append(entry)
                    return nil
                default:
                    return nil
                }
            },
            plugins: [spy]
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(started.stream)

        holder.store = store
        armed = true
        store.send(.delete(UUID()))

        #expect(log.value == ["queued1", "cancelled", "queued2", "from-cancel"])
    }

    @Test("SwiduxPlugin.prepare mutates initial state before observer construction")
    @MainActor
    func pluginPrepareRunsBeforeObserverConstruction() {
        @MainActor
        final class PreparePlugin: SwiduxPlugin {
            typealias State = TestState
            typealias Action = TestAction

            func prepare(state: inout TestState) {
                state.extras = [TestEntity(name: "prepared")]
            }
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, _ in nil },
            plugins: [PreparePlugin()]
        )

        #expect(store.state.extras.map(\.name) == ["prepared"])
        #expect(store.extras.map(\.name) == ["prepared"])
    }

    @Test("Cancelled waitForEffects releases Store cleanly while effects are running")
    @MainActor
    func cancelledWaitForEffectsReleasesStore() async throws {
        weak var weakStore: Store<TestState, TestAction>?
        var waiter: Task<Bool, any Error>?
        do {
            let store = Store<TestState, TestAction>(
                initialState: TestState(),
                reducer: { _, action in
                    if case .noOp = action {
                        return Effect { _ in try await Task.sleep(for: .seconds(60)) }
                    }
                    return nil
                }
            )
            weakStore = store
            store.send(.noOp)
            #expect(await (try? store.waitForEffects(timeout: .milliseconds(10))) == false)
            waiter = Task { @MainActor in
                try await store.waitForEffects(timeout: .seconds(60))
            }
            await Task.yield()
        }
        waiter?.cancel()
        _ = await waiter?.result
        waiter = nil
        try await poll(until: { weakStore == nil })
        #expect(weakStore == nil)
    }
}

// MARK: - Store Holder

/// Lets a plugin closure reference the store that owns it (set after init).
@MainActor
private final class StoreHolder {
    weak var store: Store<TestState, TestAction>?
}

// MARK: - Spy Plugin

@MainActor
private final class SpyPlugin<State, Action: Sendable>: SwiduxPlugin {
    let onWillReduce: () -> Void
    let onReduce: () -> Void
    let onAfterReduce: () -> Void
    let onFlush: () -> Void

    init(
        onWillReduce: @escaping () -> Void = {},
        onReduce: @escaping () -> Void = {},
        onAfterReduce: @escaping () -> Void = {},
        onFlush: @escaping () -> Void = {}
    ) {
        self.onWillReduce = onWillReduce
        self.onReduce = onReduce
        self.onAfterReduce = onAfterReduce
        self.onFlush = onFlush
    }

    func willReduce(state: State, action: Action) {
        onWillReduce()
    }

    func reduce(state: inout State, action: Action) -> Effect<Action>? {
        onReduce()
        return nil
    }

    func afterReduce(state: inout State, action: Action) {
        onAfterReduce()
    }

    func flush() async {
        onFlush()
    }
}

private struct EnvTestReducer: SwiduxReducer {
    func reduce(
        state: inout TestState,
        action: TestAction,
        environment prefix: String
    ) -> Effect<TestAction>? {
        if case .insert(let entity) = action {
            var named = entity
            named.name = "\(prefix):\(entity.name)"
            state.items.append(named)
        }
        return nil
    }
}

private struct VoidTestReducer: SwiduxReducer {
    func reduce(
        state: inout TestState,
        action: TestAction,
        environment _: Void
    ) -> Effect<TestAction>? {
        if case .insert(let entity) = action {
            state.items.append(entity)
        }
        return nil
    }
}

private final class UncheckedStoreBox<State: SwiduxObservable, Action: Sendable>: @unchecked Sendable {
    private var store: Store<State, Action>?

    init(store: Store<State, Action>) {
        self.store = store
    }

    func take() -> Store<State, Action>? {
        defer { store = nil }
        return store
    }

    func release() {
        store = nil
    }
}

private final class PlatformUndoWitnessObject: @unchecked Sendable, Equatable {
    let id = UUID()

    nonisolated static func == (lhs: PlatformUndoWitnessObject, rhs: PlatformUndoWitnessObject) -> Bool {
        lhs.id == rhs.id
    }
}

@Swidux
private nonisolated struct PlatformUndoWitnessState: Equatable, Sendable {
    var version: Int = 0
    var payload: PlatformUndoWitnessObject? = nil
}

private nonisolated enum PlatformUndoWitnessAction: Sendable, Equatable {
    case set(version: Int, payload: PlatformUndoWitnessObject?)
    case clearPayloadNonUndoable
}
