//
//  StoreMutateTests.swift
//  SwiduxTests
//
//  `Store.mutate(awaiting:merging:)` — the supported way to fold the result of
//  an `await` into a live store without losing whatever was dispatched while
//  the await was in flight.
//

import Foundation
import Testing

@testable import Swidux

// MARK: - Gate

/// Parks a caller until `open()` is called, so a test can interleave a dispatch
/// at an exact point rather than racing a sleep against CI scheduling.
@MainActor
private final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false

    func wait() async {
        isWaiting = true
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private func makeStore(
    initialState: TestState = TestState()
) -> Store<TestState, TestAction> {
    Store(
        initialState: initialState,
        reducer: testReducer
    )
}

// MARK: - Tests

@Suite("Store.mutate")
@MainActor
struct StoreMutateTests {
    @Test("Nested mutations and sends commit in FIFO order without losing writes")
    func nestedMutationsAreDeferred() {
        let store = makeStore()
        let outer = TestEntity(name: "outer")
        let nested = TestEntity(name: "nested")
        store.mutate { state in
            state.items.append(outer)
            store.mutate { $0.items.append(nested) }
            store.send(.rename(nested.id, "renamed"))
        }
        #expect(store.items.contains(outer))
        #expect(store.items.first { $0.id == nested.id }?.name == "renamed")
    }

    @Test("a dispatch landing during the awaited phase survives the merge")
    func concurrentDispatchSurvives() async throws {
        let store = makeStore()
        let gate = Gate()
        let merged = TestEntity(name: "from await")
        let live = TestEntity(name: "dispatched mid-await")

        let task = Task {
            await store.mutate {
                await gate.wait()
                return merged
            } merging: { entity, state in
                state.items.append(entity)
            }
        }

        try await poll(until: { gate.isWaiting })
        store.send(.insert(live))
        gate.open()
        await task.value

        #expect(store.items.contains(live), "the concurrent dispatch must not be clobbered")
        #expect(store.items.contains(merged))
        #expect(store.items.count == 2)
    }

    @Test("the hand-rolled pack/await/unpack idiom loses that dispatch — why mutate exists")
    func handRolledIdiomLosesTheDispatch() async throws {
        let store = makeStore()
        let gate = Gate()
        let live = TestEntity(name: "dispatched mid-await")

        let task = Task { @MainActor in
            // The broken shape: snapshot packed BEFORE the await.
            var snapshot = TestState(observer: store.observer)
            await gate.wait()
            let awaitedEntity = TestEntity(name: "from await")
            snapshot.items.append(awaitedEntity)
            TestState.apply(snapshot, to: store.observer)
        }

        try await poll(until: { gate.isWaiting })
        store.send(.insert(live))
        gate.open()
        await task.value

        // Pinned deliberately: this is the bug `mutate` prevents. If a future
        // change closes it elsewhere, this test fails and points here.
        #expect(!store.items.contains(live), "the stale snapshot overwrites the concurrent dispatch")
    }

    @Test("a send from inside merging is deferred, then runs after the merge commits")
    func reentrantSendIsDeferred() async throws {
        let store = makeStore()
        let merged = TestEntity(name: "merged")
        let reentrant = TestEntity(name: "reentrant")

        await store.mutate {
            merged
        } merging: { entity, state in
            state.items.append(entity)
            // Re-entrant: `mutate` holds `isDispatching`, so this is queued
            // rather than packing a pre-merge snapshot and clobbering us.
            store.send(.insert(reentrant))
        }

        #expect(store.items.contains(merged))
        #expect(store.items.contains(reentrant))
    }

    @Test("the synchronous mutate folds into store state without an await")
    func synchronousMutate() {
        let store = makeStore()
        let entity = TestEntity(name: "folded")

        store.mutate { $0.items.append(entity) }

        #expect(store.items.contains(entity))
    }

    @Test("mutate rethrows and leaves state untouched when produce throws")
    func rethrowsLeavingStateUntouched() async throws {
        struct Boom: Error {}
        let existing = TestEntity(name: "existing")
        var initial = TestState()
        initial.items = [existing]
        let store = makeStore(initialState: initial)

        await #expect(throws: Boom.self) {
            try await store.mutate { () throws -> TestEntity in
                throw Boom()
            } merging: { (_: TestEntity, _: inout TestState) in
                Issue.record("merging must not run when produce throws")
            }
        }

        #expect(store.items == [existing])
    }
}
