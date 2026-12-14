//
//  EffectCombinatorTests.swift
//  SwiduxTests
//

import Foundation
import Synchronization
import Testing

@testable import Swidux

@Suite("Effect combinators")
struct EffectCombinatorTests {
    @Test("Effect.send dispatches an action and respects cancellation")
    @MainActor
    func sendCombinator() async throws {
        let log = SendableBox<[String]>([])
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return Effect.send(.effectAction("dispatched"))
                case .effectAction(let s):
                    log.value.append(s)
                    return nil
                default:
                    return nil
                }
            }
        )

        store.send(.noOp)
        try await poll(until: { log.value == ["dispatched"] })
        #expect(log.value == ["dispatched"])

        // Cancelled task before running does not send.
        let directLog = SendableBox<[String]>([])
        let sendEffect: Effect<TestAction> = .send(.effectAction("should-not-run"))
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let task = Task { @concurrent in
            for await _ in gate.stream { break }
            try await sendEffect { action in
                if case .effectAction(let s) = action {
                    directLog.value.append(s)
                }
            }
        }
        defer { task.cancel() }
        task.cancel()
        gate.continuation.finish()
        _ = await task.result
        #expect(directLog.value.isEmpty)
    }

    @Test("Effect.merge unwraps nil, empty, and single effects cleanly")
    @MainActor
    func mergeDegenerateCases() async throws {
        let empty: Effect<TestAction>? = Effect.merge([])
        #expect(empty == nil)

        let allNil: Effect<TestAction>? = Effect.merge(nil, nil)
        #expect(allNil == nil)

        let log = SendableBox<[String]>([])
        let single = Effect<TestAction>.send(.effectAction("one"))
        let unwrapped = try #require(Effect.merge(nil, single, nil))
        try await unwrapped { action in
            if case .effectAction(let s) = action {
                log.value.append(s)
            }
        }
        #expect(log.value == ["one"])
    }

    @Test("Effect.merge runs children concurrently and preserves per-child cancellable scopes")
    @MainActor
    func mergePreservesStaticCancellation() async throws {
        let startedA = AsyncStream<Void>.makeStream()
        let startedB = AsyncStream<Void>.makeStream()
        let releaseB = AsyncStream<Void>.makeStream()
        let log = SendableBox<[String]>([])
        defer {
            startedA.continuation.finish()
            startedB.continuation.finish()
            releaseB.continuation.finish()
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return Effect.merge(
                        Effect.cancellable(id: "jobA", onCancel: .effectAction("cancelled-A")) { _ in
                            startedA.continuation.yield()
                            try await Task.sleep(for: .seconds(60))
                        },
                        Effect.cancellable(id: "jobB") { send in
                            startedB.continuation.yield()
                            for await _ in releaseB.stream { break }
                            try Task.checkCancellation()
                            await send(.effectAction("finished-B"))
                        }
                    )
                case .delete:
                    return .cancel(id: "jobA")
                case .effectAction(let s):
                    log.value.append(s)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(startedA.stream)
        try await awaitSignal(startedB.stream)

        // Cancelling jobA must not cancel jobB.
        store.send(.delete(UUID()))
        #expect(log.value == ["cancelled-A"])

        releaseB.continuation.yield()
        try await poll(until: { log.value.contains("finished-B") })

        #expect(log.value == ["cancelled-A", "finished-B"])
    }

    @Test("Effect.merge supports synchronous cancel followed by cancellable on same ID")
    @MainActor
    func mergeCancelThenCancellable() async throws {
        let log = SendableBox<[String]>([])
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return Effect.cancellable(id: "stream", onCancel: .effectAction("cancelled-old")) { _ in
                        started.continuation.yield()
                        try await Task.sleep(for: .seconds(60))
                    }
                case .insert:
                    return Effect.merge(
                        Effect.cancel(id: "stream"),
                        Effect.send(.effectAction("restarted"))
                    )
                case .effectAction(let s):
                    log.value.append(s)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(started.stream)

        store.send(.insert(TestEntity()))
        try await poll(until: { log.value.contains("restarted") })
        #expect(log.value == ["cancelled-old", "restarted"])
    }

    @Test("Effect.concatenate runs effects sequentially and stops on cancellation")
    @MainActor
    func concatenateSequentialAndCancellation() async throws {
        let log = SendableBox<[String]>([])
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return Effect.concatenate(
                        Effect { send in
                            try await Task.sleep(for: .milliseconds(25))
                            await send(.effectAction("first"))
                        },
                        nil,
                        Effect.send(.effectAction("second")),
                        Effect { send in
                            try await Task.sleep(for: .milliseconds(5))
                            await send(.effectAction("third"))
                        }
                    )
                case .effectAction(let s):
                    log.value.append(s)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await poll(until: { log.value.count == 3 })
        #expect(log.value == ["first", "second", "third"])
    }

    @Test("Effect.map preserves merge and concatenate structures and cancellation")
    @MainActor
    func mapPreservesCombinators() async throws {
        enum ChildAction: Sendable {
            case step1
            case step2
            case cancelled
        }

        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let log = SendableBox<[String]>([])

        let childEffect: Effect<ChildAction>? = Effect.concatenate(
            Effect.send(.step1),
            Effect.cancellable(id: "mapped-child", onCancel: .cancelled) { send in
                started.continuation.yield()
                try await Task.sleep(for: .seconds(60))
                await send(.step2)
            }
        )
        let lifted = try #require(
            childEffect?.map { child -> TestAction in
                switch child {
                case .step1: .effectAction("step1")
                case .step2: .effectAction("step2")
                case .cancelled: .effectAction("cancelled")
                }
            })

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return lifted
                case .delete:
                    return .cancel(id: "mapped-child")
                case .effectAction(let s):
                    log.value.append(s)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(started.stream)
        store.send(.delete(UUID()))
        try await poll(until: { log.value.contains("cancelled") })
        #expect(log.value == ["step1", "cancelled"])
    }

    @Test("Instance cancellable(id:) cancels a composite merged effect and dispatches onCancel")
    @MainActor
    func instanceCancellableWrapsCompositeEffect() async throws {
        let log = SendableBox<[String]>([])
        let started = AsyncStream.makeStream(of: Void.self)
        defer { started.continuation.finish() }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    let child1 = Effect<TestAction>.send(.effectAction("part1"))
                    let child2 = Effect<TestAction> { _ in
                        started.continuation.yield()
                        try await Task.sleep(for: .seconds(60))
                    }
                    return Effect.merge(child1, child2)?.cancellable(
                        id: "composite",
                        cancelInFlight: true,
                        onCancel: .effectAction("composite-cancelled")
                    )
                case .delete:
                    return .cancel(id: "composite")
                case .effectAction(let message):
                    log.value.append(message)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(started.stream)
        try await poll(until: { log.value.contains("part1") })
        store.send(.delete(UUID()))
        try await poll(until: { log.value.contains("composite-cancelled") })
        #expect(log.value == ["part1", "composite-cancelled"])
    }

    @Test("Cancelling one child inside a nested Effect.merge leaves siblings and outer scope intact")
    @MainActor
    func nestedMergeIsolatesSingleChildCancellation() async throws {
        let log = SendableBox<[String]>([])
        let startedA = AsyncStream<Void>.makeStream()
        let startedB = AsyncStream<Void>.makeStream()
        let releaseB = AsyncStream<Void>.makeStream()
        defer {
            startedA.continuation.finish()
            startedB.continuation.finish()
            releaseB.continuation.finish()
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    let childA = Effect<TestAction>.cancellable(
                        id: "nestedA",
                        onCancel: .effectAction("cancelled-A")
                    ) { _ in
                        startedA.continuation.yield()
                        try await Task.sleep(for: .seconds(60))
                    }
                    let childB = Effect<TestAction>.cancellable(
                        id: "nestedB",
                        onCancel: .effectAction("cancelled-B")
                    ) { send in
                        startedB.continuation.yield()
                        for await _ in releaseB.stream { break }
                        try Task.checkCancellation()
                        await send(.effectAction("finished-B"))
                    }
                    return Effect.merge(childA, childB)?.cancellable(
                        id: "outer",
                        onCancel: .effectAction("cancelled-outer")
                    )
                case .delete:
                    return .cancel(id: "nestedA")
                case .insert:
                    return .cancel(id: "outer")
                case .effectAction(let msg):
                    log.value.append(msg)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(startedA.stream)
        try await awaitSignal(startedB.stream)

        // Cancelling only nestedA must not cancel nestedB or outer.
        store.send(.delete(UUID()))
        try await poll(until: { log.value.contains("cancelled-A") })
        #expect(log.value == ["cancelled-A"])

        releaseB.continuation.yield()
        try await poll(until: { log.value.contains("finished-B") })
        #expect(log.value == ["cancelled-A", "finished-B"])
    }

    @Test("Cancelling outer cancellable wrapper over Effect.merge cancels all children and fires every onCancel")
    @MainActor
    func nestedMergeOuterCancelFiresAllOnCancels() async throws {
        let log = SendableBox<[String]>([])
        let startedA = AsyncStream<Void>.makeStream()
        let startedB = AsyncStream<Void>.makeStream()
        defer {
            startedA.continuation.finish()
            startedB.continuation.finish()
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    let childA = Effect<TestAction>.cancellable(
                        id: "nestedA",
                        onCancel: .effectAction("cancelled-A")
                    ) { _ in
                        startedA.continuation.yield()
                        try await Task.sleep(for: .seconds(60))
                    }
                    let childB = Effect<TestAction>.cancellable(
                        id: "nestedB",
                        onCancel: .effectAction("cancelled-B")
                    ) { _ in
                        startedB.continuation.yield()
                        try await Task.sleep(for: .seconds(60))
                    }
                    return Effect.merge(childA, childB)?.cancellable(
                        id: "outer",
                        onCancel: .effectAction("cancelled-outer")
                    )
                case .delete:
                    return .cancel(id: "outer")
                case .effectAction(let msg):
                    log.value.append(msg)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(startedA.stream)
        try await awaitSignal(startedB.stream)

        store.send(.delete(UUID()))
        try await poll(until: { log.value.count == 3 })
        #expect(Set(log.value) == ["cancelled-outer", "cancelled-A", "cancelled-B"])
    }

    @Test("A non-cancellation error inside nested Effect.merge does not abort sibling effects")
    @MainActor
    func nestedMergeErrorDoesNotAbortSibling() async throws {
        struct Boom: Error {}
        let log = SendableBox<[String]>([])
        let releaseB = AsyncStream<Void>.makeStream()
        let failedA = AsyncStream<Void>.makeStream()
        defer {
            releaseB.continuation.finish()
            failedA.continuation.finish()
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    let throwingA = Effect<TestAction> { _ in
                        failedA.continuation.yield()
                        throw Boom()
                    }
                    let siblingB = Effect<TestAction>.cancellable(
                        id: "siblingB",
                        onCancel: .effectAction("cancelled-B")
                    ) { send in
                        for await _ in releaseB.stream { break }
                        try Task.checkCancellation()
                        await send(.effectAction("finished-B"))
                    }
                    return Effect.merge(throwingA, siblingB)?.cancellable(id: "outer")
                case .effectAction(let msg):
                    log.value.append(msg)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(failedA.stream)
        try await Task.sleep(for: .milliseconds(20))
        releaseB.continuation.yield()
        try await poll(until: { log.value.contains("finished-B") })
        #expect(log.value == ["finished-B"])
    }

    @Test("Composite cancellable Effect.merge cancels prior inner cancelInFlight scope synchronously")
    @MainActor
    func compositeCancellableSynchronizesInnerCancelInFlight() async throws {
        let log = SendableBox<[String]>([])
        let gate1 = AsyncStream<Void>.makeStream()
        let gate2 = AsyncStream<Void>.makeStream()
        defer {
            gate1.continuation.finish()
            gate2.continuation.finish()
        }
        var dispatchCount = 0

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    dispatchCount += 1
                    let current = dispatchCount
                    let gate = current == 1 ? gate1 : gate2
                    let inner = Effect<TestAction>.cancellable(
                        id: "shared-inner",
                        cancelInFlight: true,
                        onCancel: .effectAction("cancelled-\(current)")
                    ) { send in
                        for await _ in gate.stream { break }
                        await send(.effectAction("finished-\(current)"))
                    }
                    return Effect.merge(inner, Effect { _ in })?.cancellable(id: "outer-\(current)")
                case .effectAction(let msg):
                    log.value.append(msg)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        store.send(.noOp)
        gate1.continuation.yield()
        gate2.continuation.yield()
        try await poll(until: { !store.hasInFlightEffects })

        #expect(log.value == ["finished-2"])
    }

    @Test("A non-cancellation error in a later merged child leaves earlier siblings running")
    @MainActor
    func laterMergedChildErrorDoesNotAbortEarlierSibling() async throws {
        struct Boom: Error {}
        let log = SendableBox<[String]>([])
        let releaseA = AsyncStream<Void>.makeStream()
        let failedB = AsyncStream<Void>.makeStream()
        defer {
            releaseA.continuation.finish()
            failedB.continuation.finish()
        }

        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    let siblingA = Effect<TestAction>.cancellable(id: "siblingA") { send in
                        for await _ in releaseA.stream { break }
                        try Task.checkCancellation()
                        await send(.effectAction("finished-A"))
                    }
                    let throwingB = Effect<TestAction> { _ in
                        failedB.continuation.yield()
                        throw Boom()
                    }
                    return Effect.merge(siblingA, throwingB)?.cancellable(id: "outer")
                case .effectAction(let msg):
                    log.value.append(msg)
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(failedB.stream)
        try await Task.sleep(for: .milliseconds(20))
        releaseA.continuation.yield()
        try await poll(until: { log.value == ["finished-A"] })
        #expect(log.value == ["finished-A"])
    }
}
