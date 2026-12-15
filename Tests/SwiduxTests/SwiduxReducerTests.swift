//
//  SwiduxReducerTests.swift
//  SwiduxTests
//

import Foundation
import Testing

@testable import Swidux

// MARK: - Concrete Test Reducer

/// A reducer that handles TestAction against TestState.
struct TestReducer: SwiduxReducer {
    func reduce(
        state: inout TestState,
        action: TestAction,
        environment: TestEnvironment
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

        case .rename(let id, let newName):
            if let index = state.items.firstIndex(where: { $0.id == id }) {
                state.items[index].name = newName
            }

        case .noOp:
            break

        case .effectAction:
            break
        }

        // Return an effect only for .insert (to test the effect path)
        if case .insert(let entity) = action {
            return Effect { send in
                await send(.effectAction("inserted \(entity.name)"))
            }
        }
        return nil
    }
}

// MARK: - Tests

@Suite("SwiduxReducer")
struct SwiduxReducerTests {
    @Test("Reduce inserts entity and returns an effect")
    @MainActor func reduceInsert() async throws {
        let reducer = TestReducer()
        var state = TestState()
        let entity = TestEntity(name: "Hello")

        let effect = reducer.reduce(state: &state, action: .insert(entity), environment: TestEnvironment())

        #expect(state.items.first { $0.id == entity.id }?.name == "Hello")
        let runEffect = try #require(effect)

        // Execute the effect and verify the dispatched action
        var dispatched: TestAction?
        try await runEffect { action in
            dispatched = action
        }
        #expect(dispatched == .effectAction("inserted Hello"))
    }

    @Test("Reduce deletes entity and returns nil")
    func reduceDelete() {
        let reducer = TestReducer()
        let entity = TestEntity(name: "Doomed")
        var state = TestState()
        state.items = [entity]

        let effect = reducer.reduce(state: &state, action: .delete(entity.id), environment: TestEnvironment())

        #expect(!state.items.contains { $0.id == entity.id })
        #expect(effect == nil)
    }

    @Test("Reduce renames entity and returns nil")
    func reduceRename() {
        let reducer = TestReducer()
        let entity = TestEntity(name: "Old")
        var state = TestState()
        state.items = [entity]

        let effect = reducer.reduce(
            state: &state,
            action: .rename(entity.id, "New"),
            environment: TestEnvironment()
        )

        #expect(state.items.first { $0.id == entity.id }?.name == "New")
        #expect(effect == nil)
    }

    @Test("Reduce noOp returns nil and state unchanged")
    func reduceNoOp() {
        let reducer = TestReducer()
        var state = TestState()
        let effect = reducer.reduce(state: &state, action: .noOp, environment: TestEnvironment())

        #expect(state.items.isEmpty)
        #expect(effect == nil)
    }
}
