//
//  StorePluginLifecycleTests.swift
//  SwiduxTests
//
//  Tests for Store's SwiduxPlugin lifecycle, undo ordering, flush(timeout:), and cancel().
//

import Foundation
import Swidux
import Testing

@Suite("Store plugin lifecycle")
@MainActor
struct StorePluginLifecycleTests {
    private final class LifecycleSpy: SwiduxPlugin {
        let label: String
        let log: SendableBox<[String]>
        var effectToReturn: Effect<TestAction>?
        var afterReduceMutation: ((inout TestState) -> Void)?
        var flushDelay: Duration?
        var cancelCount = 0
        var lastDiff: (before: TestState, after: TestState, action: TestAction)?

        init(
            label: String,
            log: SendableBox<[String]>,
            effect: Effect<TestAction>? = nil,
            afterReduceMutation: ((inout TestState) -> Void)? = nil,
            flushDelay: Duration? = nil
        ) {
            self.label = label
            self.log = log
            self.effectToReturn = effect
            self.afterReduceMutation = afterReduceMutation
            self.flushDelay = flushDelay
        }

        func willReduce(state _: TestState, action _: TestAction) {
            log.value.append("\(label).willReduce")
        }

        func reduce(state _: inout TestState, action _: TestAction) -> Effect<TestAction>? {
            log.value.append("\(label).reduce")
            return effectToReturn
        }

        func afterReduce(state: inout TestState, action _: TestAction) {
            afterReduceMutation?(&state)
            log.value.append("\(label).afterReduce")
        }

        func didReduce(before: TestState, after: TestState, action: TestAction) {
            lastDiff = (before, after, action)
            log.value.append("\(label).didReduce")
        }

        func flush() async {
            if let flushDelay {
                try? await Task.sleep(for: flushDelay)
            }
            log.value.append("\(label).flush")
        }

        func cancel() {
            cancelCount += 1
            log.value.append("\(label).cancel")
        }
    }

    @Test("Hooks run in order: willReduce -> reducer -> plugin.reduce -> afterReduce -> didReduce")
    func lifecycleOrder() {
        let log = SendableBox<[String]>([])
        let pluginA = LifecycleSpy(label: "a", log: log)
        let pluginB = LifecycleSpy(
            label: "b",
            log: log,
            afterReduceMutation: { $0.extras.append(TestEntity(name: "derived")) }
        )

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                log.value.append("app.reduce")
                if case .insert(let entity) = action {
                    state.items.append(entity)
                }
                return nil
            },
            plugins: [pluginA, pluginB]
        )

        let entity = TestEntity(name: "primary")
        store.send(.insert(entity))

        #expect(
            log.value == [
                "a.willReduce", "b.willReduce",
                "app.reduce",
                "a.reduce", "b.reduce",
                "a.afterReduce", "b.afterReduce",
                "a.didReduce", "b.didReduce",
            ])
        // `pluginA.didReduce` ran AFTER `pluginB.afterReduce`, so it saw `extras`.
        #expect(pluginA.lastDiff?.before.items.isEmpty == true)
        #expect(pluginA.lastDiff?.after.items == [entity])
        #expect(pluginA.lastDiff?.after.extras.count == 1)
    }

    @Test("flush returns true when plugins complete and false when timeout elapses")
    func flushTimeoutReturnValue() async {
        let log = SendableBox<[String]>([])
        let fast = LifecycleSpy(label: "fast", log: log)
        let slow = LifecycleSpy(label: "slow", log: log, flushDelay: .seconds(60))

        let fastStore = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, _ in nil },
            plugins: [fast]
        )
        let didFinish = await fastStore.flush(timeout: .seconds(1))
        #expect(didFinish == true)
        #expect(log.value == ["fast.flush"])

        let slowStore = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, _ in nil },
            plugins: [slow]
        )
        let timedOut = await slowStore.flush(timeout: .milliseconds(30))
        #expect(timedOut == false)
    }

    @Test("cancelEffects and deinit invoke plugin.cancel()")
    func cancelInvokedOnCancelEffectsAndDeinit() {
        let log = SendableBox<[String]>([])
        let spy = LifecycleSpy(label: "p", log: log)

        do {
            let store = Store<TestState, TestAction>(
                initialState: TestState(),
                reducer: { _, _ in nil },
                plugins: [spy]
            )
            store.cancelEffects()
            #expect(spy.cancelCount == 1)
        }

        // Deinit also calls `plugin.cancel()`.
        #expect(spy.cancelCount == 2)
    }
}
