//
//  TestStore.swift
//  Swidux
//
//  Dependency-free test harness for verifying Store actions, state mutations,
//  and async effect follow-ups deterministically without polling.
//

import Foundation

/// Failures reported by ``TestStore`` assertions.
public enum TestStoreError: Error, LocalizedError, CustomStringConvertible, Sendable, Equatable {
    /// State after reduction did not match the expected mutation closure.
    case stateMismatch(expected: String, actual: String)
    /// The next received action did not match the expected action or predicate.
    case unexpectedAction(expected: String, actual: String)
    /// No effect-dispatched action arrived before `timeout`.
    case timedOutWaitingForAction(description: String, timeout: Duration)
    /// Effects remained in flight past `finish(timeout:)`.
    case inFlightEffectsRemaining(timeout: Duration)
    /// Effect-dispatched actions remained unasserted when `finish()` ran.
    case unreceivedActionsRemaining(count: Int, actions: String)

    /// Human-readable description of the failure.
    public var description: String {
        switch self {
        case .stateMismatch(let expected, let actual):
            "State mismatch.\nExpected: \(expected)\nActual:   \(actual)"
        case .unexpectedAction(let expected, let actual):
            "Expected action \(expected), but received \(actual)."
        case .timedOutWaitingForAction(let description, let timeout):
            "Timed out after \(timeout) waiting for action (\(description))."
        case .inFlightEffectsRemaining(let timeout):
            "In-flight effects did not finish within \(timeout)."
        case .unreceivedActionsRemaining(let count, let actions):
            "\(count) unreceived action(s) remaining at finish: \(actions)."
        }
    }

    /// Localized description mirroring ``description``.
    public var errorDescription: String? { description }
}

/// Deterministic test harness around ``Store`` that captures follow-up actions
/// from effects (including `onCancel` reports and re-entrant sends) so tests
/// can assert synchronous mutations and asynchronous follow-ups without
/// `Task.sleep` polling loops.
///
/// `TestStore` has no dependency on `XCTest` or Swift `Testing` — use `try` /
/// `#expect(throws:)` or `XCTAssertNoThrow` in whichever test framework you use.
///
/// ```swift
/// let store = TestStore(initialState: AppState(), reducer: ...)
/// try store.send(.loadItems) { $0.isLoading = true }
/// try await store.receive(.itemsLoaded([item])) {
///     $0.isLoading = false
///     $0.items = [item]
/// }
/// try await store.finish()
/// ```
@MainActor
@dynamicMemberLookup
public final class TestStore<State: SwiduxObservable, Action: Sendable> {
    /// The underlying store under test.
    public let store: Store<State, Action>

    private let recorder: TestStoreRecorder<State, Action>

    /// Current snapshot of the store's state.
    public var state: State { State(observer: store.observer) }

    /// Follow-up actions dispatched by effects (or re-entrantly) that have not
    /// yet been consumed via ``receive(timeout:description:matching:assert:)``
    /// or ``receive(_:timeout:assert:)``.
    public var receivedActions: [Action] { recorder.receivedQueue.map(\.action) }

    /// Every action dispatched through the store in execution order.
    public var dispatchedActions: [Action] { recorder.allDispatched }

    /// Creates a test store wrapping a real ``Store``.
    ///
    /// - Parameters:
    ///   - initialState: Initial state value.
    ///   - reducer: Reducer under test.
    ///   - plugins: Optional plugin host. `TestStore` appends an internal
    ///     recording plugin so all registered plugins participate normally.
    public init(
        initialState: State,
        reducer: @escaping (inout State, Action) -> Effect<Action>?,
        plugins: PluginHost<State, Action> = PluginHost()
    ) {
        let recorder = TestStoreRecorder<State, Action>(initialState: initialState)
        self.recorder = recorder
        plugins.register(recorder)
        self.store = Store(initialState: initialState, reducer: reducer, plugins: plugins)
    }

    /// Forwards property reads to the store's observer tree.
    public subscript<T>(dynamicMember keyPath: KeyPath<State.Observer, T>) -> T {
        store.observer[keyPath: keyPath]
    }

    /// Dispatches `action` synchronously and optionally verifies the resulting
    /// state by mutating a copy of pre-dispatch state and comparing equality.
    ///
    /// If `action` triggers synchronous re-entrant or `onCancel` follow-ups,
    /// `assert` checks the state immediately after `action` itself reduced,
    /// while those follow-up actions remain queued for ``receive(_:timeout:assert:)``.
    ///
    /// - Parameters:
    ///   - action: Action to send into the store.
    ///   - assert: Optional closure mutating `expected` into the expected
    ///     post-reduction state.
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:)`` if `assert`
    ///   is provided and the actual state after reducing `action` differs, or
    ///   any error thrown by `assert`.
    public func send(
        _ action: Action,
        assert: ((inout State) throws -> Void)? = nil
    ) throws {
        var expected = state
        recorder.beginDirectSend()
        store.send(action)
        let actual = recorder.endDirectSend() ?? state
        guard let assert else { return }
        try assert(&expected)
        guard actual == expected else {
            throw TestStoreError.stateMismatch(
                expected: String(describing: expected),
                actual: String(describing: actual)
            )
        }
    }

    /// Waits for the next effect-dispatched (or follow-up) action matching
    /// `predicate`, optionally verifying the state produced by that action.
    ///
    /// - Parameters:
    ///   - timeout: Maximum duration to wait when no action is queued yet.
    ///   - description: Label used in timeout/mismatch diagnostics.
    ///   - predicate: Predicate checked against the next received action.
    ///   - assert: Optional closure mutating `expected` (seeded from the state
    ///     prior to that action) into the expected post-action state.
    /// - Returns: The received action.
    /// - Throws: ``TestStoreError`` on timeout, predicate mismatch, or state
    ///   mismatch, or `CancellationError` if cancelled.
    @discardableResult
    public func receive(
        timeout: Duration = .seconds(2),
        description: String = "matching predicate",
        matching predicate: (Action) -> Bool = { _ in true },
        assert: ((inout State) throws -> Void)? = nil
    ) async throws -> Action {
        let event = try await recorder.dequeue(timeout: timeout, description: description)
        guard predicate(event.action) else {
            throw TestStoreError.unexpectedAction(
                expected: description,
                actual: String(describing: event.action)
            )
        }
        guard let assert else { return event.action }
        var expected = event.stateBefore
        try assert(&expected)
        guard event.stateAfter == expected else {
            throw TestStoreError.stateMismatch(
                expected: String(describing: expected),
                actual: String(describing: event.stateAfter)
            )
        }
        return event.action
    }

    /// Waits for the next effect-dispatched action equal to `expected`,
    /// optionally verifying the state produced by that action.
    ///
    /// - Parameters:
    ///   - expected: Expected `Action` value.
    ///   - timeout: Maximum duration to wait when no action is queued yet.
    ///   - assert: Optional closure mutating `expected` (seeded from the state
    ///     prior to that action) into the expected post-action state.
    /// - Throws: ``TestStoreError`` on timeout, action mismatch, or state
    ///   mismatch, or `CancellationError` if cancelled.
    public func receive(
        _ expected: Action,
        timeout: Duration = .seconds(2),
        assert: ((inout State) throws -> Void)? = nil
    ) async throws where Action: Equatable {
        try await receive(
            timeout: timeout,
            description: String(describing: expected),
            matching: { $0 == expected },
            assert: assert
        )
    }

    /// Waits for all in-flight effects to finish and asserts that no
    /// unreceived follow-up actions remain.
    ///
    /// - Parameters:
    ///   - timeout: Maximum duration to wait for in-flight effects.
    ///   - assertNoUnreceivedActions: When `true` (default), throws
    ///     ``TestStoreError/unreceivedActionsRemaining(count:actions:)`` if any
    ///     received actions were not consumed by `receive`.
    /// - Throws: ``TestStoreError`` if effects remain active past `timeout` or
    ///   unreceived actions remain, or `CancellationError` if cancelled.
    public func finish(
        timeout: Duration = .seconds(2),
        assertNoUnreceivedActions: Bool = true
    ) async throws {
        let completed = try await store.waitForEffects(timeout: timeout)
        guard completed else {
            throw TestStoreError.inFlightEffectsRemaining(timeout: timeout)
        }
        if assertNoUnreceivedActions, !recorder.receivedQueue.isEmpty {
            throw TestStoreError.unreceivedActionsRemaining(
                count: recorder.receivedQueue.count,
                actions: String(describing: recorder.receivedQueue.map(\.action))
            )
        }
    }

    /// Flushes all registered plugins on the underlying store.
    ///
    /// - Parameter timeout: Optional timeout budget; `nil` waits unconditionally.
    public func flush(timeout: Duration? = nil) async {
        if let timeout {
            await store.flush(timeout: timeout)
        } else {
            await store.flush()
        }
    }

    /// Cancels all in-flight effects on the underlying store.
    public func cancelEffects() {
        store.cancelEffects()
    }

    /// Triggers undo on the underlying store.
    public func undo() {
        store.undo()
    }

    /// Triggers redo on the underlying store.
    public func redo() {
        store.redo()
    }

    /// Clears all undo and redo history on the underlying store.
    public func clearUndoHistory() {
        store.clearUndoHistory()
    }
}

@MainActor
private final class TestStoreRecorder<State: SwiduxObservable, Action: Sendable>: SwiduxPlugin {
    struct Event {
        let action: Action
        let stateBefore: State
        let stateAfter: State
    }

    var receivedQueue: [Event] = []
    var allDispatched: [Action] = []

    private var preReduceStack: [State] = []
    private var awaitingDirectSend = false
    private var directSendStateAfter: State?
    private var waiters: [UUID: CheckedContinuation<Event?, Never>] = [:]
    private var waiterOrder: [UUID] = []
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]

    init(initialState _: State) {}

    func beginDirectSend() {
        awaitingDirectSend = true
        directSendStateAfter = nil
    }

    func endDirectSend() -> State? {
        awaitingDirectSend = false
        defer { directSendStateAfter = nil }
        return directSendStateAfter
    }

    func willReduce(state: State, action _: Action) {
        preReduceStack.append(state)
    }

    func afterReduce(state: inout State, action: Action) {
        allDispatched.append(action)
        let stateBefore = preReduceStack.popLast() ?? state
        if awaitingDirectSend {
            awaitingDirectSend = false
            directSendStateAfter = state
            return
        }
        let event = Event(action: action, stateBefore: stateBefore, stateAfter: state)
        while !waiterOrder.isEmpty {
            let nextID = waiterOrder.removeFirst()
            timeoutTasks.removeValue(forKey: nextID)?.cancel()
            if let waiter = waiters.removeValue(forKey: nextID) {
                waiter.resume(returning: event)
                return
            }
        }
        receivedQueue.append(event)
    }

    func dequeue(timeout: Duration, description: String) async throws -> Event {
        try Task.checkCancellation()
        if !receivedQueue.isEmpty {
            return receivedQueue.removeFirst()
        }
        guard timeout > .zero else {
            throw TestStoreError.timedOutWaitingForAction(description: description, timeout: timeout)
        }
        let id = UUID()
        let event = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Event?, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if !receivedQueue.isEmpty {
                    continuation.resume(returning: receivedQueue.removeFirst())
                    return
                }
                waiters[id] = continuation
                waiterOrder.append(id)
                let clampedTimeout = min(timeout, .seconds(31_536_000))
                timeoutTasks[id] = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(for: clampedTimeout)
                        self?.cancelWaiter(id)
                    } catch {
                        // Cancelled when action arrived.
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(id)
            }
        }
        try Task.checkCancellation()
        guard let event else {
            throw TestStoreError.timedOutWaitingForAction(description: description, timeout: timeout)
        }
        return event
    }

    private func cancelWaiter(_ id: UUID) {
        timeoutTasks.removeValue(forKey: id)?.cancel()
        waiterOrder.removeAll { $0 == id }
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: nil)
    }
}
