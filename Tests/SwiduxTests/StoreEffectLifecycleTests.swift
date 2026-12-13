//
//  StoreEffectLifecycleTests.swift
//  SwiduxTests
//
//  Verifies the store's effect-task registry: self-removal on completion,
//  cancellation on deinit and cancelEffects(), and throwing-effect containment.
//

import Foundation
import Testing

@testable import Swidux

@Suite("Store Effect Lifecycle")
struct StoreEffectLifecycleTests {
    /// Reducer whose `.noOp` returns a streaming effect that parks until
    /// cancelled, signalling `started` once running and `cancelled` on cancel.
    private static func streamingReducer(
        started: AsyncStream<Void>.Continuation,
        cancelled: AsyncStream<Void>.Continuation
    ) -> (inout TestState, TestAction) -> Effect<TestAction>? {
        { state, action in
            switch action {
            case .noOp:
                return Effect { _ in
                    await withTaskCancellationHandler {
                        started.yield()
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                    } onCancel: {
                        cancelled.yield()
                    }
                }
            case .insert(let entity):
                state.items.append(entity)
                return nil
            default:
                return nil
            }
        }
    }

    @Test("deinit cancels in-flight streaming effects")
    @MainActor
    func deinitCancelsEffects() async {
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        let (cancelledStream, cancelled) = AsyncStream<Void>.makeStream()

        var store: Store<TestState, TestAction>? = Store(
            initialState: TestState(),
            reducer: Self.streamingReducer(started: started, cancelled: cancelled)
        )
        store?.send(.noOp)

        var startedSignals = startedStream.makeAsyncIterator()
        await startedSignals.next()

        store = nil

        // Reaching the cancellation signal is the assertion: without deinit
        // cancellation the streaming effect parks forever and the test times out.
        var cancelledSignals = cancelledStream.makeAsyncIterator()
        await cancelledSignals.next()
    }

    @Test("cancelEffects stops a streaming effect while the store lives")
    @MainActor
    func cancelEffectsStopsStream() async {
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        let (cancelledStream, cancelled) = AsyncStream<Void>.makeStream()

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: Self.streamingReducer(started: started, cancelled: cancelled)
        )
        store.send(.noOp)

        var startedSignals = startedStream.makeAsyncIterator()
        await startedSignals.next()
        #expect(store.hasInFlightEffects)

        store.cancelEffects()

        var cancelledSignals = cancelledStream.makeAsyncIterator()
        await cancelledSignals.next()
        #expect(!store.hasInFlightEffects)

        // The store remains fully usable afterwards.
        let entity = TestEntity(name: "After cancel")
        store.send(.insert(entity))
        #expect(store.items.first { $0.id == entity.id } == entity)
    }

    @Test("a cancelled effect can still dispatch from its catch block")
    @MainActor
    func cancelledEffectCanStillSend() async throws {
        let marker = TestEntity(name: "cleanup")
        let (startedStream, started) = AsyncStream<Void>.makeStream()

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                switch action {
                case .noOp:
                    return Effect { send in
                        started.yield()
                        do {
                            try await Task.sleep(for: .seconds(60))
                        } catch {
                            // The cleanup path every plugin's async effect
                            // relies on to clear its own in-flight flag.
                            await send(.insert(marker))
                            throw error
                        }
                    }
                case .insert(let entity):
                    state.items.append(entity)
                    return nil
                default:
                    return nil
                }
            }
        )
        store.send(.noOp)
        var startedSignals = startedStream.makeAsyncIterator()
        await startedSignals.next()

        store.cancelEffects()

        // Cancellation stops the *sleep*; hopping to the main actor to dispatch
        // afterwards is not itself cancellable. This is why a plugin that sets
        // an `isFetching`-style flag and clears it in `catch` does not strand
        // the flag on teardown — pinned here because the alternative is a
        // spinner that never stops, and nothing else would notice.
        try await poll(until: { store.items.contains(marker) })
        #expect(store.items.contains(marker))
    }

    @Test("completed effects remove themselves from the registry")
    @MainActor
    func completedEffectsSelfRemove() async throws {
        let (finishedStream, finished) = AsyncStream<Void>.makeStream()

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                guard case .noOp = action else { return nil }
                return Effect { _ in finished.yield() }
            }
        )
        store.send(.noOp)

        var finishedSignals = finishedStream.makeAsyncIterator()
        await finishedSignals.next()

        // The registry entry is removed on a MainActor hop right after the
        // effect body returns; await idle deterministically with a timeout.
        #expect(try await store.waitForEffects(timeout: .seconds(2)))
        #expect(!store.hasInFlightEffects)
    }

    @Test("throwing effect is contained; store keeps dispatching")
    @MainActor
    func throwingEffectContained() async throws {
        struct EffectError: Error {}
        let (ranStream, ran) = AsyncStream<Void>.makeStream()

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                switch action {
                case .noOp:
                    return Effect { _ in
                        ran.yield()
                        throw EffectError()
                    }
                case .insert(let entity):
                    state.items.append(entity)
                    return nil
                default:
                    return nil
                }
            }
        )
        store.send(.noOp)

        var ranSignals = ranStream.makeAsyncIterator()
        await ranSignals.next()
        #expect(try await store.waitForEffects(timeout: .seconds(2)))

        // The error is logged, not propagated — dispatch keeps working.
        let entity = TestEntity(name: "Still alive")
        store.send(.insert(entity))
        #expect(store.items.first { $0.id == entity.id } == entity)
        #expect(!store.hasInFlightEffects)
    }

    @Test("cancelEffects keeps waitForEffects and TestStore.finish suspended until async catch cleanup finishes")
    @MainActor
    func cancelEffectsWaitsForCatchCleanup() async throws {
        struct SignalTimeoutError: Error {}

        func awaitSignal(_ stream: AsyncStream<Void>, timeout: Duration = .seconds(5)) async throws {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    var iterator = stream.makeAsyncIterator()
                    guard await iterator.next() != nil else {
                        throw SignalTimeoutError()
                    }
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw SignalTimeoutError()
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        }

        actor CleanupGate {
            private var released = false
            private var waiters: [CheckedContinuation<Void, Never>] = []

            func waitForCleanupRelease() async {
                if released { return }
                await withCheckedContinuation { continuation in
                    if released {
                        continuation.resume()
                        return
                    }
                    waiters.append(continuation)
                }
            }

            func release() {
                released = true
                for waiter in waiters {
                    waiter.resume()
                }
                waiters.removeAll()
            }
        }

        let started = AsyncStream<Void>.makeStream()
        let enteredCatch = AsyncStream<Void>.makeStream()
        let gate1 = CleanupGate()
        defer {
            started.continuation.finish()
            enteredCatch.continuation.finish()
            Task { await gate1.release() }
        }
        let cleaned = TestEntity(name: "async-cleaned")

        let reducer: @Sendable (inout TestState, TestAction) -> Effect<TestAction>? = { state, action in
            switch action {
            case .noOp:
                return Effect { send in
                    started.continuation.yield()
                    do {
                        try await Task.sleep(for: .seconds(60))
                    } catch {
                        enteredCatch.continuation.yield()
                        await gate1.waitForCleanupRelease()
                        await send(.insert(cleaned))
                    }
                }
            case .insert(let entity):
                state.items.append(entity)
                return nil
            default:
                return nil
            }
        }

        // 1. Direct Store.waitForEffects
        let store = Store<TestState, TestAction>(initialState: TestState(), reducer: reducer)
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)
        store.cancelEffects()
        try await awaitSignal(enteredCatch.stream)

        let waiter = Task { @MainActor in
            try await store.waitForEffects(timeout: .seconds(5))
        }
        defer { waiter.cancel() }
        #expect(await (try? store.waitForEffects(timeout: .milliseconds(25))) == false)
        await gate1.release()
        #expect(try await waiter.value == true)
        #expect(store.items == [cleaned])

        // 2. TestStore.finish waits for catch cleanup before completing
        let started2 = AsyncStream<Void>.makeStream()
        let enteredCatch2 = AsyncStream<Void>.makeStream()
        let gate2 = CleanupGate()
        defer {
            started2.continuation.finish()
            enteredCatch2.continuation.finish()
            Task { await gate2.release() }
        }
        let testStore = TestStore<TestState, TestAction>(
            initialState: TestState(),
            reducer: { state, action in
                switch action {
                case .noOp:
                    return Effect { send in
                        started2.continuation.yield()
                        do {
                            try await Task.sleep(for: .seconds(60))
                        } catch {
                            enteredCatch2.continuation.yield()
                            await gate2.waitForCleanupRelease()
                            await send(.insert(cleaned))
                        }
                    }
                case .insert(let entity):
                    state.items.append(entity)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { testStore.cancelEffects() }
        try testStore.send(.noOp)
        try await awaitSignal(started2.stream)
        testStore.cancelEffects()
        try await awaitSignal(enteredCatch2.stream)
        await #expect(throws: TestStoreError.self) {
            try await testStore.finish(timeout: .milliseconds(25))
        }
        await gate2.release()
        try await testStore.receive(.insert(cleaned)) {
            $0.items = [cleaned]
        }
        try await testStore.finish()
    }
}
