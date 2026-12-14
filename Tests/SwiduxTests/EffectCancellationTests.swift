//
//  EffectCancellationTests.swift
//  SwiduxTests
//
//  Verifies keyed effect cancellation: cancel(id:) targets only the matching
//  effect, cancelInFlight replaces the prior effect under an id, ids are
//  released on natural completion, the imperative Store.cancel(id:) works from
//  outside a reducer, and cancelEffects() clears the id registry.
//

import Foundation
import Synchronization
import Testing

@testable import Swidux

@Suite("Effect Cancellation")
struct EffectCancellationTests {
    /// Actions for a reducer that returns keyed effects. Ids are `String`.
    private enum CancelAction: Sendable {
        /// A `cancellable(id:)` stream that parks until cancelled.
        case startStream(String)
        /// A `cancellable(id:, cancelInFlight: true)` stream that parks until cancelled.
        case startDebounced(String)
        /// A `cancel(id:)` effect.
        case stop(String)
        /// A `cancellable(id:)` effect that completes immediately.
        case finishQuick(String)
    }

    /// Builds a store wired to signal every effect's lifecycle, alongside the
    /// streams those signals arrive on. Signals are tagged with the effect's id
    /// so callers can tell effects apart. Streams (not iterators) are returned
    /// so each test makes its own iterator in a fresh isolation region.
    @MainActor
    private static func makeHarness() -> (
        store: Store<TestState, CancelAction>,
        started: TestSignalChannel<String>,
        cancelled: TestSignalChannel<String>,
        finished: TestSignalChannel<String>
    ) {
        let started = TestSignalChannel<String>()
        let cancelled = TestSignalChannel<String>()
        let finished = TestSignalChannel<String>()
        let store = Store<TestState, CancelAction>(
            initialState: TestState(),
            reducer: reducer(started: started, cancelled: cancelled, finished: finished)
        )
        return (store, started, cancelled, finished)
    }

    /// A reducer whose effects signal their lifecycle on the given channels.
    private static func reducer(
        started: TestSignalChannel<String>,
        cancelled: TestSignalChannel<String>,
        finished: TestSignalChannel<String>
    ) -> (inout TestState, CancelAction) -> Effect<CancelAction>? {
        { _, action in
            switch action {
            case .startStream(let id):
                return .cancellable(id: id) { _ in
                    await parkUntilCancelled(id: id, started: started, cancelled: cancelled)
                }
            case .startDebounced(let id):
                return .cancellable(id: id, cancelInFlight: true) { _ in
                    await parkUntilCancelled(id: id, started: started, cancelled: cancelled)
                }
            case .stop(let id):
                return .cancel(id: id)
            case .finishQuick(let id):
                return .cancellable(id: id) { _ in finished.yield(id) }
            }
        }
    }

    /// Signals `started`, parks until the task is cancelled, then signals `cancelled`.
    private static func parkUntilCancelled(
        id: String,
        started: TestSignalChannel<String>,
        cancelled: TestSignalChannel<String>
    ) async {
        await withTaskCancellationHandler {
            started.yield(id)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
        } onCancel: {
            cancelled.yield(id)
        }
    }

    @Test("cancel(id:) cancels only the matching effect")
    @MainActor
    func cancelTargetsOneEffect() async throws {
        let (store, started, cancelled, finished) = Self.makeHarness()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
            store.cancelEffects()
        }

        store.send(.startStream("a"))
        store.send(.startStream("b"))
        // Both effects register before they signal `started`, so once both have
        // started, both are cancellable. Order between them is unspecified.
        #expect(Set(try await started.drain(2)) == ["a", "b"])

        store.send(.stop("a"))
        #expect(try await cancelled.next() == "a")
        #expect(store.hasInFlightEffects)  // "b" is untouched.

        store.send(.stop("b"))
        #expect(try await cancelled.next() == "b")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!store.hasInFlightEffects)
    }

    @Test("cancelInFlight replaces the prior effect under the same id")
    @MainActor
    func cancelInFlightReplaces() async throws {
        let (store, started, cancelled, finished) = Self.makeHarness()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
            store.cancelEffects()
        }

        store.send(.startDebounced("s"))
        #expect(try await started.next() == "s")  // first registered + running

        store.send(.startDebounced("s"))  // cancels the first, starts the second
        #expect(try await cancelled.next() == "s")  // first was cancelled
        #expect(try await started.next() == "s")  // second is running
        #expect(store.hasInFlightEffects)
    }

    @Test("an effect's id is released when it completes normally")
    @MainActor
    func idReleasedOnCompletion() async throws {
        let (store, started, cancelled, finished) = Self.makeHarness()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
            store.cancelEffects()
        }

        // An effect that finishes on its own frees its id.
        store.send(.finishQuick("q"))
        #expect(try await finished.next() == "q")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))

        // Cancelling the now-freed id is a harmless no-op.
        store.send(.stop("q"))

        // The id can be reused cleanly by a later effect.
        store.send(.startStream("q"))
        #expect(try await started.next() == "q")
        store.send(.stop("q"))
        #expect(try await cancelled.next() == "q")
    }

    @Test("Store.cancel(id:) cancels from outside a reducer")
    @MainActor
    func imperativeCancel() async throws {
        let (store, started, cancelled, finished) = Self.makeHarness()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
            store.cancelEffects()
        }

        store.send(.startStream("x"))
        #expect(try await started.next() == "x")

        store.cancel(id: "x")  // imperative, e.g. from .onDisappear
        #expect(try await cancelled.next() == "x")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!store.hasInFlightEffects)
    }

    @Test("cancelEffects() clears the registry; the store stays usable")
    @MainActor
    func cancelEffectsClearsRegistry() async throws {
        let (store, started, cancelled, finished) = Self.makeHarness()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
            store.cancelEffects()
        }

        store.send(.startStream("y"))
        #expect(try await started.next() == "y")

        store.cancelEffects()
        #expect(try await cancelled.next() == "y")
        #expect(!store.hasInFlightEffects)

        // The same id works again afterwards — the registry was cleared.
        store.send(.startStream("y"))
        #expect(try await started.next() == "y")
        store.cancel(id: "y")
        #expect(try await cancelled.next() == "y")
    }

    @Test("cancellable outside a store simply runs the operation")
    func cancellableWithoutStoreRuns() async throws {
        let ran = Mutex(false)
        let effect: Effect<CancelAction> = Effect.cancellable(id: "z") { _ in
            ran.withLock { $0 = true }
        }
        // No task-local context is bound, so it just runs.
        try await effect { _ in }
        #expect(ran.withLock { $0 })
    }

    @Test("scoped merge of cancel and new cancellable cancels prior work without cancelling new sibling")
    @MainActor
    func scopedMergeCancelDoesNotCancelNewSibling() async throws {
        let started = TestSignalChannel<String>()
        let cancelled = TestSignalChannel<String>()
        let finished = TestSignalChannel<String>()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
        }
        let generation = Mutex(0)
        let store = Store<TestState, CancelAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .startStream(let id):
                    return .cancellable(id: id) { _ in
                        await Self.parkUntilCancelled(id: "old", started: started, cancelled: cancelled)
                    }
                case .stop(let id):
                    let step = generation.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    let cancelPrior = Effect<CancelAction>.cancel(id: id)
                    let replacement = Effect<CancelAction>.cancellable(id: id) { _ in
                        finished.yield("new-\(step)")
                    }
                    return Effect.merge(cancelPrior, replacement)?.cancellable(id: "outer")
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.startStream("x"))
        #expect(try await started.next() == "old")

        store.send(.stop("x"))
        #expect(try await cancelled.next() == "old")
        #expect(try await finished.next() == "new-1")
    }

    @Test("concatenate pre-registers first child cancel and cancelInFlight synchronously")
    @MainActor
    func concatenatePreRegistersFirstChildCancellations() async throws {
        let started = TestSignalChannel<String>()
        let cancelled = TestSignalChannel<String>()
        let finished = TestSignalChannel<String>()
        defer {
            started.finish()
            cancelled.finish()
            finished.finish()
        }
        let store = Store<TestState, TestAction>(
            initialState: TestState(),
            reducer: { _, action in
                switch action {
                case .noOp:
                    return .cancellable(id: "x", cancelInFlight: true) { _ in
                        await Self.parkUntilCancelled(id: "prior", started: started, cancelled: cancelled)
                    }
                case .effectAction("concat-cancel"):
                    return Effect.concatenate(
                        .cancel(id: "x"),
                        Effect { _ in finished.yield("after-cancel") }
                    )
                case .effectAction("concat-in-flight"):
                    return Effect.concatenate(
                        .cancellable(id: "x", cancelInFlight: true) { _ in
                            finished.yield("first-step")
                        },
                        Effect { _ in finished.yield("second-step") }
                    )
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.noOp)
        #expect(try await started.next() == "prior")

        // Synchronously cancelled before returning from send.
        store.send(.effectAction("concat-cancel"))
        #expect(try await cancelled.next() == "prior")
        #expect(try await finished.next() == "after-cancel")

        store.send(.noOp)
        #expect(try await started.next() == "prior")

        store.send(.effectAction("concat-in-flight"))
        #expect(try await cancelled.next() == "prior")
        #expect(try await finished.next() == "first-step")
        #expect(try await finished.next() == "second-step")
    }
}
