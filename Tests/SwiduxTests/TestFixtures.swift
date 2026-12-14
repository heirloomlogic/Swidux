//
//  TestFixtures.swift
//  SwiduxTests
//
//  Shared test infrastructure for all Swidux tests.
//

import Foundation
import Swidux
import Synchronization

// MARK: - Test Entity

/// Minimal entity for testing stores, reducers, and plugins.
struct TestEntity: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String

    init(id: UUID = UUID(), name: String = "default") {
        self.id = id
        self.name = name
    }
}

// MARK: - Test State

/// Root state containing item collections for store and plugin tests.
struct TestState: Sendable, Equatable {
    var items: [TestEntity] = []
    var extras: [TestEntity] = []
}

// MARK: - Test Action

/// Simple action enum for reducer/dispatcher tests.
enum TestAction: Sendable, Equatable {
    case insert(TestEntity)
    case delete(UUID)
    case rename(UUID, String)
    case noOp
    case effectAction(String)
}

// MARK: - Sendable Box

/// Thread-safe mutable box for capturing values across concurrency boundaries in tests.
final class SendableBox<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>

    init(_ value: Value) {
        self.storage = Mutex(value)
    }

    var value: Value {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

// MARK: - Waiting

/// Polls `condition` on the main actor until it holds or `timeout` elapses.
///
/// Debounce timers, flush tasks and notification delivery all complete on their
/// own schedule, so tests wait for an observable state rather than sleeping a
/// fixed span and hoping. A sleep that is generous on an idle machine is not
/// generous on a loaded CI runner, and the failure it produces looks like a
/// product bug rather than a scheduling one.
///
/// Returns as soon as the condition holds; on timeout it returns too, leaving
/// the caller's `#expect` to report the failure with a useful message.
@MainActor
func poll(until condition: () -> Bool, timeout: Duration = .seconds(10)) async throws {
    var waited = Duration.zero
    while !condition(), waited < timeout {
        try await Task.sleep(for: .milliseconds(5))
        waited += .milliseconds(5)
    }
}

struct TestTimeoutError: Error {}

func awaitSignal(
    _ stream: AsyncStream<Void>,
    timeout: Duration = .seconds(10)
) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            guard await iterator.next() != nil else {
                throw TestTimeoutError()
            }
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw TestTimeoutError()
        }
        defer { group.cancelAll() }
        _ = try await group.next()
    }
}

func awaitTask<T: Sendable>(
    _ task: Task<T, Never>,
    timeout: Duration = .seconds(10)
) async throws -> T {
    let (stream, continuation) = AsyncStream<Result<T, TestTimeoutError>>.makeStream()
    let watcher = Task {
        continuation.yield(.success(await task.value))
        continuation.finish()
    }
    let timer = Task {
        try await Task.sleep(for: timeout)
        task.cancel()
        continuation.yield(.failure(TestTimeoutError()))
        continuation.finish()
    }
    defer {
        watcher.cancel()
        timer.cancel()
        continuation.finish()
    }
    let outcome = await withTaskCancellationHandler {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    } onCancel: {
        task.cancel()
        watcher.cancel()
        timer.cancel()
        continuation.finish()
    }
    try Task.checkCancellation()
    guard let outcome else {
        throw TestTimeoutError()
    }
    return try outcome.get()
}

final class TestSignalChannel<Element: Sendable>: Sendable {
    private struct State {
        var buffered: [Element] = []
        var finished = false
        var waiters: [UUID: CheckedContinuation<Element, any Error>] = [:]
        var waiterOrder: [UUID] = []
    }

    private let state = Mutex(State())

    func yield(_ value: Element) {
        let waiter = state.withLock { state -> CheckedContinuation<Element, any Error>? in
            guard !state.finished else { return nil }
            while !state.waiterOrder.isEmpty {
                let id = state.waiterOrder.removeFirst()
                if let continuation = state.waiters.removeValue(forKey: id) {
                    return continuation
                }
            }
            state.buffered.append(value)
            return nil
        }
        waiter?.resume(returning: value)
    }

    func finish() {
        let waitersToResume = state.withLock { state -> [CheckedContinuation<Element, any Error>] in
            state.finished = true
            let pending = state.waiterOrder.compactMap { state.waiters.removeValue(forKey: $0) }
            let extras = Array(state.waiters.values)
            state.waiters.removeAll()
            state.waiterOrder.removeAll()
            return pending + extras
        }
        for continuation in waitersToResume {
            continuation.resume(throwing: TestTimeoutError())
        }
    }

    func next(timeout: Duration = .seconds(10)) async throws -> Element {
        let waiterID = UUID()
        return try await withThrowingTaskGroup(of: Element.self) { group in
            group.addTask {
                try await self.awaitNext(id: waiterID)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TestTimeoutError()
            }
            defer { group.cancelAll() }
            guard let element = try await group.next() else {
                throw TestTimeoutError()
            }
            return element
        }
    }

    func drain(_ count: Int, timeout: Duration = .seconds(10)) async throws -> [Element] {
        var values: [Element] = []
        values.reserveCapacity(count)
        for _ in 0..<count {
            values.append(try await next(timeout: timeout))
        }
        return values
    }

    private func awaitNext(id waiterID: UUID) async throws -> Element {
        let immediate = state.withLock { state -> Result<Element, any Error>? in
            if !state.buffered.isEmpty {
                return .success(state.buffered.removeFirst())
            }
            if state.finished {
                return .failure(TestTimeoutError())
            }
            return nil
        }
        if let immediate {
            return try immediate.get()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Element, any Error>) in
                let outcome = state.withLock { state -> Result<Element, any Error>? in
                    if Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if !state.buffered.isEmpty {
                        return .success(state.buffered.removeFirst())
                    }
                    if state.finished {
                        return .failure(TestTimeoutError())
                    }
                    state.waiters[waiterID] = continuation
                    state.waiterOrder.append(waiterID)
                    return nil
                }
                if let outcome {
                    continuation.resume(with: outcome)
                }
            }
        } onCancel: {
            cancelWaiter(id: waiterID)
        }
    }

    private func cancelWaiter(id waiterID: UUID) {
        let waiter = state.withLock { state -> CheckedContinuation<Element, any Error>? in
            state.waiterOrder.removeAll { $0 == waiterID }
            return state.waiters.removeValue(forKey: waiterID)
        }
        waiter?.resume(throwing: CancellationError())
    }
}

extension TestSignalChannel where Element == Void {
    func yield() {
        yield(())
    }
}

// MARK: - Test Environment

/// Minimal environment for reducer tests.
///
/// Includes a shared `InMemoryKeyValueStore` so tests that exercise effects
/// touching preferences can assert against the same instance.
struct TestEnvironment: Sendable {
    var keyValue: any KeyValueStore = InMemoryKeyValueStore()
}
