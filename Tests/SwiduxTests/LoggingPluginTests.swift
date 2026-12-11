//
//  LoggingPluginTests.swift
//  SwiduxTests
//
//  Tests for LoggingPlugin action and diff logging.
//

import Foundation
import Testing

@testable import Swidux

@Suite("LoggingPlugin")
@MainActor
struct LoggingPluginTests {
    private final class AfterReduceMutator: SwiduxPlugin {
        func afterReduce(state: inout TestState, action _: TestAction) {
            state.extras.append(TestEntity(name: "after-reduce"))
        }
    }

    @Test("action sink logs matching actions and filters non-matching ones")
    func actionSinkAndFilter() {
        let logged = SendableBox<[TestAction]>([])
        let plugin = LoggingPlugin<TestState, TestAction>(
            filter: { action in
                if case .noOp = action { return false }
                return true
            },
            log: { action in
                logged.value.append(action)
            }
        )

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                if case .insert(let entity) = action {
                    state.items.append(entity)
                }
                return nil
            },
            plugins: [plugin]
        )

        let entity = TestEntity(name: "Logged")
        store.send(.noOp)
        store.send(.insert(entity))

        #expect(logged.value == [.insert(entity)])
    }

    @Test("diff mode captures pre-reduce and final post-afterReduce state regardless of plugin order")
    func diffModeSeesPostAfterReduceState() {
        let captured = SendableBox<[(TestAction, Int, Int, Int)]>([])
        let plugin = LoggingPlugin<TestState, TestAction> { action, before, after in
            captured.value.append((action, before.items.count, after.items.count, after.extras.count))
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                if case .insert(let entity) = action {
                    state.items.append(entity)
                }
                return nil
            },
            plugins: [plugin, AfterReduceMutator()]
        )

        let entity = TestEntity(name: "One")
        store.send(.insert(entity))

        #expect(captured.value.count == 1)
        #expect(captured.value.first?.0 == .insert(entity))
        #expect(captured.value.first?.1 == 0)
        #expect(captured.value.first?.2 == 1)
        #expect(captured.value.first?.3 == 1)
    }
}
