//
//  EffectThreadingTests.swift
//  SwiduxTests
//
//  Verifies that effects dispatched with Task { @concurrent in }
//  execute off the MainActor.
//

import Foundation
import Synchronization
import Testing

@testable import Swidux

// MARK: - Tests

@Suite("Effect Threading")
struct EffectThreadingTests {
    @Test("Effect dispatches actions back via send")
    @MainActor
    func effectDispatchesActions() async throws {
        let store = ActionRecorder()
        let (dispatched, dispatchedIn) = AsyncStream<Void>.makeStream()
        defer { dispatchedIn.finish() }

        let effect: Effect<TestAction> = Effect { send in
            await send(.effectAction("from background"))
        }

        let send: Send<TestAction> = { action in
            store.send(action)
            dispatchedIn.yield()
        }
        let task = Task { @concurrent in
            try? await effect(send)
        }
        defer { task.cancel() }

        // Deterministic: the send closure signals when the action lands.
        try await awaitSignal(dispatched)
        await task.value

        #expect(store.dispatched.count == 1)
        #expect(store.dispatched.first == TestAction.effectAction("from background"))
    }

    @Test("@concurrent runs Store effects off the MainActor")
    @MainActor
    func effectRunsOffMainActor() async throws {
        let wasOnMainThread = Mutex<Bool?>(nil)
        let completed = TestEntity(name: "off-main")
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                switch action {
                case .noOp:
                    return Effect { send in
                        wasOnMainThread.withLock { $0 = Thread.isMainThread }
                        await send(.insert(completed))
                    }
                case .insert(let entity):
                    state.items.append(entity)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(store.items == [completed])
        #expect(wasOnMainThread.withLock { $0 } == false, "Effect body should NOT run on the main thread")
    }
}

@MainActor
private final class ActionRecorder {
    var dispatched: [TestAction] = []

    func send(_ action: TestAction) {
        dispatched.append(action)
    }
}
