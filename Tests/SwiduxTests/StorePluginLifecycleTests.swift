//
//  StorePluginLifecycleTests.swift
//  SwiduxTests
//
//  Tests for Store's SwiduxPlugin lifecycle, undo ordering, flush(timeout:), and cancel().
//

import Foundation
import Swidux
import Synchronization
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
        let didFinish = await fastStore.flush(timeout: .seconds(10))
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

    @Test("cancelled flush returns false and skips subsequent plugins on both timeout and unbounded paths")
    func cancelledFlushStopsEarlyAndReturnsFalse() async throws {
        for useTimeout in [false, true] {
            let log = SendableBox<[String]>([])
            let firstEntered = AsyncStream<Void>.makeStream()
            let releaseFirst = AsyncStream<Void>.makeStream()
            defer {
                firstEntered.continuation.finish()
                releaseFirst.continuation.finish()
            }

            final class BlockingPlugin: SwiduxPlugin {
                typealias State = TestState
                typealias Action = TestAction
                let entered: AsyncStream<Void>.Continuation
                let release: AsyncStream<Void>
                let log: SendableBox<[String]>

                init(
                    entered: AsyncStream<Void>.Continuation,
                    release: AsyncStream<Void>,
                    log: SendableBox<[String]>
                ) {
                    self.entered = entered
                    self.release = release
                    self.log = log
                }

                func flush() async {
                    log.value.append("first.start")
                    entered.yield()
                    for await _ in release { break }
                    log.value.append("first.end")
                }
            }

            let first = BlockingPlugin(
                entered: firstEntered.continuation,
                release: releaseFirst.stream,
                log: log
            )
            let second = LifecycleSpy(label: "second", log: log)
            let store = Store<TestState, TestAction>(
                initialState: TestState(),
                reducer: { _, _ in nil },
                plugins: [first, second]
            )

            let flushTask = Task { @MainActor in
                if useTimeout {
                    await store.flush(timeout: .seconds(10))
                } else {
                    await store.flush()
                }
            }
            defer { flushTask.cancel() }

            try await awaitSignal(firstEntered.stream)
            flushTask.cancel()
            releaseFirst.continuation.yield()

            let finished = try await awaitTask(flushTask)
            #expect(finished == false)
            #expect(!log.value.contains("second.flush"))
        }
    }

    @Test("deinit off the main thread still cancels registered plugins")
    func offMainDeinitCancelsPlugins() async throws {
        let log = SendableBox<[String]>([])
        let spy = LifecycleSpy(label: "offmain", log: log)

        let holder = Mutex<Store<TestState, TestAction>?>(
            Store<TestState, TestAction>(
                initialState: TestState(),
                reducer: { _, _ in nil },
                plugins: [spy]
            )
        )

        await Task.detached {
            let taken = holder.withLock { slot -> Store<TestState, TestAction>? in
                let current = slot
                slot = nil
                return current
            }
            _ = taken
        }.value

        try await poll(until: { spy.cancelCount == 1 })
        #expect(spy.cancelCount == 1)
    }

    @Test("didReduce observes committed store.state, observer, and canUndo")
    func didReduceObservesCommittedStateAndUndo() {
        let entity = TestEntity(name: "committed")

        final class StoreReadPlugin: SwiduxPlugin {
            typealias State = TestState
            typealias Action = TestAction
            weak var store: Store<TestState, TestAction>?
            var observedStateItems: [TestEntity]?
            var observedObserverItems: [TestEntity]?
            var observedCanUndo: Bool?

            func didReduce(before _: TestState, after _: TestState, action _: TestAction) {
                observedStateItems = store?.state.items
                observedObserverItems = store?.items
                observedCanUndo = store?.canUndo
            }
        }

        let probe = StoreReadPlugin()
        let undo = UndoPlugin<TestState, TestAction>(isUndoable: {
            if case .insert = $0 { return true }
            return false
        })
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                if case .insert(let item) = action {
                    state.items.append(item)
                }
                return nil
            },
            undo: undo,
            plugins: [probe]
        )
        probe.store = store

        store.send(.insert(entity))

        #expect(probe.observedStateItems == [entity])
        #expect(probe.observedObserverItems == [entity])
        #expect(probe.observedCanUndo == true)
    }

    @Test("flush(timeout:) returns false when caller task is already cancelled even with fast plugins")
    func preCancelledFlushWithTimeoutReturnsFalse() async {
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, _ in nil }
        )
        let cancelledTask = Task { @MainActor in
            await Task.yield()
            return await store.flush(timeout: .seconds(10))
        }
        cancelledTask.cancel()
        let result = await cancelledTask.value
        #expect(result == false)
    }
}
