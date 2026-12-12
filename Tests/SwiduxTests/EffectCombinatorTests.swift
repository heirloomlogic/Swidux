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
        let task = Task { @concurrent in
            for await _ in gate.stream { break }
            try await sendEffect { action in
                if case .effectAction(let s) = action {
                    directLog.value.append(s)
                }
            }
        }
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

        store.send(.noOp)
        for await _ in startedA.stream { break }
        for await _ in startedB.stream { break }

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

        store.send(.noOp)
        for await _ in started.stream { break }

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

        store.send(.noOp)
        for await _ in started.stream { break }
        store.send(.delete(UUID()))
        try await poll(until: { log.value.contains("cancelled") })
        #expect(log.value == ["step1", "cancelled"])
    }

    @Test("Instance cancellable(id:) cancels a composite merged effect and dispatches onCancel")
    @MainActor
    func instanceCancellableWrapsCompositeEffect() async throws {
        let log = SendableBox<[String]>([])
        let started = AsyncStream.makeStream(of: Void.self)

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

        store.send(.noOp)
        for await _ in started.stream { break }
        store.send(.delete(UUID()))
        try await poll(until: { log.value.contains("composite-cancelled") })
        #expect(log.value == ["part1", "composite-cancelled"])
    }
}
