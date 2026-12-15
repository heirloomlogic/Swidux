//
//  UndoPluginTests.swift
//  SwiduxTests
//

import Foundation
import Testing

@testable import Swidux

@Suite("UndoPlugin")
struct UndoPluginTests {
    // MARK: - Basic Undo/Redo

    @MainActor
    @Test("Undo restores previous state")
    func basicUndo() {
        let undo = UndoPlugin<TestState, TestAction>()
        let s0 = TestState()
        var s1 = TestState()
        let s1Entity = TestEntity(name: "added")
        s1.items.append(s1Entity)

        undo.record(state: s0, action: .insert(TestEntity()))

        let restored = undo.undo(current: s1)
        #expect(restored == s0)
    }

    @MainActor
    @Test("Redo restores undone state")
    func basicRedo() {
        let undo = UndoPlugin<TestState, TestAction>()
        let s0 = TestState()
        var s1 = TestState()
        let s1Entity = TestEntity(name: "added")
        s1.items.append(s1Entity)

        undo.record(state: s0, action: .insert(TestEntity()))

        let _ = undo.undo(current: s1)
        let restored = undo.redo(current: s0)
        #expect(restored == s1)
    }

    @MainActor
    @Test("Undo on empty stack returns nil")
    func undoEmpty() {
        let undo = UndoPlugin<TestState, TestAction>()
        #expect(undo.undo(current: TestState()) == nil)
        #expect(!undo.canUndo)
    }

    @MainActor
    @Test("Redo on empty stack returns nil")
    func redoEmpty() {
        let undo = UndoPlugin<TestState, TestAction>()
        #expect(undo.redo(current: TestState()) == nil)
        #expect(!undo.canRedo)
    }

    // MARK: - Multiple Steps

    @MainActor
    @Test("Multiple undos walk back through history")
    func multipleUndos() throws {
        let undo = UndoPlugin<TestState, TestAction>()
        var states: [TestState] = [TestState()]

        for i in 1...3 {
            let previous = try #require(states.last)
            undo.record(state: previous, action: .insert(TestEntity(name: "step \(i)")))
            var next = previous
            let nextEntity = TestEntity(name: "step \(i)")
            next.items.append(nextEntity)
            states.append(next)
        }

        var current = states[3]
        for i in stride(from: 2, through: 0, by: -1) {
            let restored = try #require(undo.undo(current: current))
            #expect(restored == states[i])
            current = restored
        }

        #expect(!undo.canUndo)
    }

    @MainActor
    @Test("Multiple redos walk forward through history")
    func multipleRedos() throws {
        let undo = UndoPlugin<TestState, TestAction>()
        var states: [TestState] = [TestState()]

        for i in 1...3 {
            let previous = try #require(states.last)
            undo.record(state: previous, action: .insert(TestEntity(name: "step \(i)")))
            var next = previous
            let nextEntity = TestEntity(name: "step \(i)")
            next.items.append(nextEntity)
            states.append(next)
        }

        var current = states[3]
        for _ in 0..<3 {
            current = try #require(undo.undo(current: current))
        }
        #expect(current == states[0])

        for i in 1...3 {
            let restored = try #require(undo.redo(current: current))
            #expect(restored == states[i])
            current = restored
        }

        #expect(!undo.canRedo)
    }

    // MARK: - Redo Cleared on New Action

    @MainActor
    @Test("New action clears redo stack")
    func newActionClearsRedo() {
        let undo = UndoPlugin<TestState, TestAction>()
        let s0 = TestState()
        var s1 = TestState()
        let s1Entity = TestEntity(name: "first")
        s1.items.append(s1Entity)

        undo.record(state: s0, action: .insert(TestEntity()))
        let _ = undo.undo(current: s1)
        #expect(undo.canRedo)

        undo.record(state: s0, action: .insert(TestEntity()))
        #expect(!undo.canRedo)
    }

    // MARK: - canUndo / canRedo

    @MainActor
    @Test("canUndo and canRedo reflect stack state")
    func canUndoCanRedo() {
        let undo = UndoPlugin<TestState, TestAction>()
        #expect(!undo.canUndo)
        #expect(!undo.canRedo)

        undo.record(state: TestState(), action: .noOp)
        #expect(undo.canUndo)
        #expect(!undo.canRedo)

        let _ = undo.undo(current: TestState())
        #expect(!undo.canUndo)
        #expect(undo.canRedo)
    }

    // MARK: - Max Depth

    @MainActor
    @Test("Max depth limits undo stack size")
    func maxDepth() {
        let undo = UndoPlugin<TestState, TestAction>(maxDepth: 2)

        for i in 0..<5 {
            var state = TestState()
            let stateEntity = TestEntity(name: "step \(i)")
            state.items.append(stateEntity)
            undo.record(state: state, action: .noOp)
        }

        #expect(undo.undo(current: TestState()) != nil)
        #expect(undo.undo(current: TestState()) != nil)
        #expect(undo.undo(current: TestState()) == nil)
    }

    // MARK: - Coalescing via Predicate

    @MainActor
    @Test("Consecutive coalescing actions share one undo entry")
    func coalescingGroupsKeystrokes() {
        let undo = UndoPlugin<TestState, TestAction>(
            coalescing: {
                if case .rename = $0 { return true }
                return false
            }
        )
        let s0 = TestState()
        let id = UUID()

        undo.record(state: s0, action: .rename(id, "a"))
        undo.record(state: s0, action: .rename(id, "ab"))
        undo.record(state: s0, action: .rename(id, "abc"))

        #expect(undo.undo(current: s0) != nil)
        #expect(undo.undo(current: s0) == nil)
    }

    @MainActor
    @Test("Non-coalescing action after coalescing starts new entry")
    func coalescingThenNormal() {
        let id = UUID()
        let undo = UndoPlugin<TestState, TestAction>(
            coalescing: {
                if case .rename = $0 { return true }
                return false
            }
        )
        let s0 = TestState()
        var s1 = TestState()
        let s1Entity = TestEntity(name: "typed")
        s1.items.append(s1Entity)
        var s2 = TestState()
        let s2Entity = TestEntity(name: "incremented")
        s2.items.append(s2Entity)

        // Coalescing keystrokes
        undo.record(state: s0, action: .rename(id, "a"))
        undo.record(state: s0, action: .rename(id, "ab"))
        // Normal action
        undo.record(state: s1, action: .insert(TestEntity()))

        #expect(undo.undo(current: s2) != nil)
        #expect(undo.undo(current: s1) != nil)
        #expect(undo.undo(current: s0) == nil)
    }

    @MainActor
    @Test("Coalescing after non-coalescing starts new coalesced entry")
    func normalThenCoalescing() {
        let id = UUID()
        let undo = UndoPlugin<TestState, TestAction>(
            coalescing: {
                if case .rename = $0 { return true }
                return false
            }
        )
        let s0 = TestState()
        var s1 = TestState()
        let s1Entity = TestEntity(name: "action")
        s1.items.append(s1Entity)

        undo.record(state: s0, action: .insert(TestEntity()))
        undo.record(state: s1, action: .rename(id, "a"))
        undo.record(state: s1, action: .rename(id, "ab"))

        #expect(undo.undo(current: s1) != nil)
        #expect(undo.undo(current: s1) != nil)
        #expect(undo.undo(current: s0) == nil)
    }

    @MainActor
    @Test("Undo resets coalescing flag")
    func undoResetsCoalescing() {
        let id = UUID()
        let undo = UndoPlugin<TestState, TestAction>(
            coalescing: {
                if case .rename = $0 { return true }
                return false
            }
        )
        let s0 = TestState()

        undo.record(state: s0, action: .rename(id, "a"))
        let _ = undo.undo(current: s0)

        undo.record(state: s0, action: .rename(id, "b"))
        #expect(undo.canUndo)
    }

    @MainActor
    @Test("Redo resets coalescing flag")
    func redoResetsCoalescing() {
        let id = UUID()
        let undo = UndoPlugin<TestState, TestAction>(
            coalescing: {
                if case .rename = $0 { return true }
                return false
            }
        )
        let s0 = TestState()

        undo.record(state: s0, action: .rename(id, "a"))
        let _ = undo.undo(current: s0)
        let _ = undo.redo(current: s0)

        undo.record(state: s0, action: .rename(id, "b"))
        #expect(undo.undo(current: s0) != nil)
        #expect(undo.undo(current: s0) != nil)
    }

    @MainActor
    @Test("A non-undoable action ends a coalescing run")
    func nonUndoableActionEndsCoalescing() {
        let undo = UndoPlugin<TestState, TestAction>(
            isUndoable: {
                if case .noOp = $0 { return false }
                return true
            },
            coalescing: {
                if case .rename = $0 { return true }
                return false
            }
        )
        let s0 = TestState()

        undo.record(state: s0, action: .rename(UUID(), "a2"))  // typing into A
        undo.record(state: s0, action: .noOp)  // e.g. selecting B
        undo.record(state: s0, action: .rename(UUID(), "b2"))  // typing into B

        #expect(undo.undo(current: s0) != nil)
        #expect(undo.undo(current: s0) != nil, "the two renames must be separate undo steps")
    }

    @MainActor
    @Test("A non-undoable action the coalescing predicate matches does not end the run")
    func nonUndoableCoalescingActionKeepsRun() {
        let undo = UndoPlugin<TestState, TestAction>(
            isUndoable: {
                if case .effectAction = $0 { return false }
                return true
            },
            coalescing: {
                switch $0 {
                case .rename, .effectAction: true
                default: false
                }
            }
        )
        let s0 = TestState()
        let id = UUID()

        undo.record(state: s0, action: .rename(id, "a"))
        undo.record(state: s0, action: .effectAction("validated"))  // an effect's echo of each keystroke
        undo.record(state: s0, action: .rename(id, "ab"))

        #expect(undo.undo(current: s0) != nil)
        #expect(undo.undo(current: s0) == nil)
    }

    // MARK: - isUndoable Predicate

    @MainActor
    @Test("Non-undoable actions are ignored")
    func isUndoableFilter() {
        let undo = UndoPlugin<TestState, TestAction>(
            isUndoable: {
                if case .noOp = $0 { return false }
                return true
            }
        )
        let s0 = TestState()

        undo.record(state: s0, action: .noOp)
        #expect(!undo.canUndo)

        undo.record(state: s0, action: .insert(TestEntity()))
        #expect(undo.canUndo)
    }

    @MainActor
    @Test("Store records and drives undo and redo")
    func storeUndoIntegration() {
        let undo = UndoPlugin<TestState, TestAction>()
        let s0 = TestState()
        let store = Store<TestState, TestAction>(
            initialState: s0,
            reducer: testReducer,
            undo: undo
        )

        store.send(.insert(TestEntity()))

        #expect(undo.canUndo)
        #expect(store.canUndo)
        store.undo()
        #expect(store.state == s0)
        #expect(store.canRedo)
        store.redo()
        #expect(store.state.items.count == 1)
    }

    @MainActor
    @Test("undo(current:) and redo(current:) honor restoresOnUndo == false")
    func directUndoAndRedoHonorRestoresOnUndoFalse() throws {
        let undo = UndoPlugin<PartialRestoreUndoState, PartialRestoreUndoAction>()
        let s0 = PartialRestoreUndoState(count: 0, session: ExcludedSessionSlice(token: "t0"))
        var s1 = s0
        s1.count = 1
        s1.session.token = "t1"

        undo.record(state: s0, action: .increment)

        let afterUndo = try #require(undo.undo(current: s1))
        #expect(afterUndo.count == 0)
        #expect(afterUndo.session.token == "t1")

        var s0MutatedSession = afterUndo
        s0MutatedSession.session.token = "t2"

        let afterRedo = undo.redo(current: s0MutatedSession)
        #expect(afterRedo?.count == 1)
        #expect(afterRedo?.session.token == "t2")
    }

    @MainActor
    @Test("maxDepth <= 0 neither retains snapshots nor advances snapshotCount or UndoManager")
    func nonPositiveMaxDepthDisablesSnapshots() {
        for depth in [0, -3] {
            let undo = UndoPlugin<TestState, TestAction>(maxDepth: depth)
            let store = Store<TestState, TestAction>(
                initialState: TestState(), reducer: testReducer, undo: undo)
            let undoManager = UndoManager()
            store.undoManager = undoManager

            store.send(.insert(TestEntity(name: "first")))
            store.send(.insert(TestEntity(name: "second")))

            #expect(!undo.canUndo)
            #expect(undo.snapshotCount == 0)
            #expect(!store.canUndo)
            #expect(!undoManager.canUndo)
        }
    }

    @MainActor
    @Test("clear resets undo and redo stacks")
    func clearResetsStacks() {
        let undo = UndoPlugin<TestState, TestAction>()
        let store = Store<TestState, TestAction>(initialState: TestState(), reducer: testReducer, undo: undo)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager

        undoManager.beginUndoGrouping()
        store.send(.insert(TestEntity(name: "first")))
        undoManager.endUndoGrouping()

        undoManager.beginUndoGrouping()
        store.send(.insert(TestEntity(name: "second")))
        undoManager.endUndoGrouping()

        store.undo()
        #expect(store.canUndo)
        #expect(store.canRedo)

        store.clearUndoHistory()
        #expect(!store.canUndo)
        #expect(!store.canRedo)
        #expect(!undo.canUndo)
        #expect(!undo.canRedo)
        #expect(!undoManager.canUndo)
    }

    @MainActor
    @Test("actionName names platform UndoManager steps")
    func actionNameRegistersTitle() {
        let undo = UndoPlugin<TestState, TestAction>(
            actionName: { action in
                if case .insert = action { return "Add Item" }
                return nil
            }
        )
        let store = Store<TestState, TestAction>(initialState: TestState(), reducer: testReducer, undo: undo)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        store.undoManager = undoManager

        undoManager.beginUndoGrouping()
        store.send(.insert(TestEntity(name: "Item")))
        undoManager.endUndoGrouping()

        #expect(undoManager.undoActionName == "Add Item")
    }

    @MainActor
    @Test("evicted snapshots release memory immediately without waiting for compaction")
    func evictedSnapshotsReleaseImmediately() {
        let undo = UndoPlugin<EvictionWitnessState, PartialRestoreUndoAction>(maxDepth: 2)
        var current = EvictionWitnessState()
        weak var weakWitness: EvictionWitnessObject?
        do {
            let first = EvictionWitnessObject()
            weakWitness = first
            let snapshot0 = EvictionWitnessState(tag: 0, ref: first)
            undo.record(state: snapshot0, action: .increment)
            current = EvictionWitnessState(tag: 1, ref: nil)
        }
        #expect(weakWitness != nil, "premise: stack still retains step 1 before eviction")

        for tag in 1...2 {
            let snapshot = EvictionWitnessState(tag: tag, ref: nil)
            undo.record(state: snapshot, action: .increment)
        }
        #expect(weakWitness == nil, "evicted slot must drop snapshot immediately before stack compacts")
        _ = current
    }
}

private final class EvictionWitnessObject: @unchecked Sendable {}

@Swidux
nonisolated private struct EvictionWitnessState: Equatable, Sendable {
    var tag: Int = 0
    var ref: EvictionWitnessObject? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tag == rhs.tag && lhs.ref === rhs.ref
    }
}

@Swidux
nonisolated private struct ExcludedSessionSlice: Equatable, Sendable {
    var token: String = "initial"

    static var restoresOnUndo: Bool { false }
}

@Swidux
nonisolated private struct PartialRestoreUndoState: Equatable, Sendable {
    var count: Int = 0
    @Slice var session: ExcludedSessionSlice = .init()
}

private enum PartialRestoreUndoAction: Sendable, Equatable {
    case increment
}
