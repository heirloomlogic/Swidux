//
//  TestStore.swift
//  Swidux
//
//  Dependency-free test harness for verifying Store actions, state mutations,
//  and async effect follow-ups deterministically without polling.
//

public import Foundation

/// Failures reported by ``TestStore`` assertions.
public enum TestStoreError: Error, LocalizedError, CustomStringConvertible, Sendable, Equatable, Hashable {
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

/// Controls whether ``TestStore`` checks state equality and unreceived actions
/// when assertions are omitted.
public enum Exhaustivity: Sendable, Equatable, Hashable {
    /// Verifies that every `send`, `receive`, `undo`, and `redo` matches
    /// expected state (unchanged when no `assert` closure is provided) and that
    /// `finish` consumes all received actions by default.
    case on
    /// Checks state only when an `assert` closure is passed and allows
    /// `finish()` to leave unreceived actions unless overridden.
    case off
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
/// let store = TestStore(initialState: AppState(), reducer: AppReducer(), environment: .mock)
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

    /// Whether omitted `assert` closures verify unchanged state and `finish()`
    /// checks for unreceived actions.
    public var exhaustivity: Exhaustivity

    private let recorder: TestStoreRecorder<State, Action>

    /// Current canonical snapshot of the store's state.
    public var state: State { store.state }

    /// Follow-up actions dispatched by effects (or re-entrantly) that have not
    /// yet been consumed via ``receive(timeout:description:matching:assert:)``
    /// or ``receive(_:timeout:assert:)``.
    public var receivedActions: [Action] { recorder.receivedQueue.map(\.action) }

    /// Every action dispatched through the store in execution order.
    public var dispatchedActions: [Action] { recorder.allDispatched }

    /// Creates a test store wrapping a real ``Store``.
    ///
    /// - Parameters:
    ///   - initialState: Initial canonical state.
    ///   - reducer: Reducer closure under test.
    ///   - undo: Optional undo/redo controller under test.
    ///   - plugins: Plugins executed alongside the internal test recorder.
    ///   - exhaustivity: Assertion strictness; defaults to ``Exhaustivity/on``.
    public init(
        initialState: State,
        reducer: @escaping (inout State, Action) -> Effect<Action>?,
        undo: UndoPlugin<State, Action>? = nil,
        plugins: [any SwiduxPlugin<State, Action>] = [],
        exhaustivity: Exhaustivity = .on
    ) {
        let recorder = TestStoreRecorder<State, Action>()
        self.recorder = recorder
        self.exhaustivity = exhaustivity
        self.store = Store(
            initialState: initialState,
            reducer: reducer,
            undo: undo,
            plugins: plugins + [recorder]
        )
    }

    /// Creates a test store wired directly to a ``SwiduxReducer`` and environment.
    ///
    /// - Parameters:
    ///   - initialState: Initial canonical state.
    ///   - reducer: Root reducer under test.
    ///   - environment: Environment injected into `reduce`.
    ///   - undo: Optional undo/redo controller under test.
    ///   - plugins: Plugins executed alongside the internal test recorder.
    ///   - exhaustivity: Assertion strictness; defaults to ``Exhaustivity/on``.
    public convenience init<R: SwiduxReducer<State, Action, Action, Environment>, Environment>(
        initialState: State,
        reducer: R,
        environment: Environment,
        undo: UndoPlugin<State, Action>? = nil,
        plugins: [any SwiduxPlugin<State, Action>] = [],
        exhaustivity: Exhaustivity = .on
    ) {
        self.init(
            initialState: initialState,
            reducer: { state, action in reducer.reduce(state: &state, action: action, environment: environment) },
            undo: undo,
            plugins: plugins,
            exhaustivity: exhaustivity
        )
    }

    /// Creates a test store wired directly to a ``SwiduxReducer`` whose `Environment` is `Void`.
    ///
    /// - Parameters:
    ///   - initialState: Initial canonical state.
    ///   - reducer: Root reducer with `Environment == Void`.
    ///   - undo: Optional undo/redo controller under test.
    ///   - plugins: Plugins executed alongside the internal test recorder.
    ///   - exhaustivity: Assertion strictness; defaults to ``Exhaustivity/on``.
    public convenience init<R: SwiduxReducer<State, Action, Action, Void>>(
        initialState: State,
        reducer: R,
        undo: UndoPlugin<State, Action>? = nil,
        plugins: [any SwiduxPlugin<State, Action>] = [],
        exhaustivity: Exhaustivity = .on
    ) {
        self.init(
            initialState: initialState,
            reducer: reducer,
            environment: (),
            undo: undo,
            plugins: plugins,
            exhaustivity: exhaustivity
        )
    }

    /// Forwards property reads to the store's observer tree.
    public subscript<T>(dynamicMember keyPath: KeyPath<State.Observer, T>) -> T {
        store.observer[keyPath: keyPath]
    }

    /// Dispatches `action` synchronously and verifies the resulting state.
    ///
    /// When ``exhaustivity`` is ``Exhaustivity/on`` (the default), omitting
    /// `assert` verifies that state did not change. When ``exhaustivity`` is
    /// ``Exhaustivity/off``, state equality is checked only when `assert` is
    /// provided.
    ///
    /// If `action` triggers synchronous re-entrant or `onCancel` follow-ups,
    /// `assert` checks the state immediately after `action` itself reduced,
    /// while those follow-up actions remain queued for ``receive(_:timeout:assert:)``.
    ///
    /// - Parameters:
    ///   - action: Action to send into the store.
    ///   - assert: Optional closure mutating `expected` into the expected
    ///     post-reduction state.
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:)`` if the
    ///   actual state differs from `expected`, or any error thrown by `assert`.
    public func send(
        _ action: Action,
        assert: ((inout State) throws -> Void)? = nil
    ) throws {
        var expected = state
        recorder.beginDirectSend()
        store.send(action)
        let actual = recorder.endDirectSend() ?? state
        if let assert {
            try assert(&expected)
        } else if exhaustivity == .off {
            return
        }
        guard actual == expected else {
            throw TestStoreError.stateMismatch(
                expected: String(describing: expected),
                actual: String(describing: actual)
            )
        }
    }

    /// Waits for the next effect-dispatched (or follow-up) action matching
    /// `predicate`, verifying the state produced by that action.
    ///
    /// When ``exhaustivity`` is ``Exhaustivity/on`` (the default), omitting
    /// `assert` verifies that state did not change.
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
        if assert == nil, exhaustivity == .off {
            return event.action
        }
        var expected = event.stateBefore
        if let assert {
            try assert(&expected)
        }
        guard event.stateAfter == expected else {
            throw TestStoreError.stateMismatch(
                expected: String(describing: expected),
                actual: String(describing: event.stateAfter)
            )
        }
        return event.action
    }

    /// Waits for the next effect-dispatched action equal to `expected`,
    /// verifying the state produced by that action.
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

    /// Waits for all in-flight effects to finish and optionally asserts that no
    /// unreceived follow-up actions remain.
    ///
    /// - Parameters:
    ///   - timeout: Maximum duration to wait for in-flight effects.
    ///   - assertNoUnreceivedActions: Overrides whether remaining queued
    ///     actions fail `finish()`; `nil` defaults to `exhaustivity == .on`.
    /// - Throws: ``TestStoreError`` if effects remain active past `timeout` or
    ///   unreceived actions remain, or `CancellationError` if cancelled.
    public func finish(
        timeout: Duration = .seconds(2),
        assertNoUnreceivedActions: Bool? = nil
    ) async throws {
        let completed = try await store.waitForEffects(timeout: timeout)
        guard completed else {
            throw TestStoreError.inFlightEffectsRemaining(timeout: timeout)
        }
        let shouldAssertUnreceived = assertNoUnreceivedActions ?? (exhaustivity == .on)
        if shouldAssertUnreceived, !recorder.receivedQueue.isEmpty {
            throw TestStoreError.unreceivedActionsRemaining(
                count: recorder.receivedQueue.count,
                actions: String(describing: recorder.receivedQueue.map(\.action))
            )
        }
    }

    /// Flushes all registered plugins on the underlying store.
    ///
    /// - Parameter timeout: Optional timeout budget; `nil` waits unconditionally.
    /// - Returns: `true` if all plugins finished flushing, or `false` if `timeout`
    ///   elapsed or the task was cancelled.
    @discardableResult
    public func flush(timeout: Duration? = nil) async -> Bool {
        await store.flush(timeout: timeout)
    }

    /// Cancels all in-flight effects on the underlying store.
    public func cancelEffects() {
        store.cancelEffects()
    }

    /// Cancels every in-flight effect tagged with `id` on the underlying store.
    ///
    /// - Parameter id: Cancellation identity passed to ``Effect/cancellable(id:cancelInFlight:onCancel:_:)``.
    public func cancel(id: some Hashable & Sendable) {
        store.cancel(id: id)
    }

    /// Triggers undo on the underlying store and verifies the resulting state.
    ///
    /// - Parameter assert: Optional closure mutating `expected` into the
    ///   expected post-undo state.
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:)`` if the
    ///   restored state differs from `expected`, or any error thrown by `assert`.
    public func undo(assert: ((inout State) throws -> Void)? = nil) throws {
        var expected = state
        store.undo()
        let actual = state
        if let assert {
            try assert(&expected)
        } else if exhaustivity == .off {
            return
        }
        guard actual == expected else {
            throw TestStoreError.stateMismatch(
                expected: String(describing: expected),
                actual: String(describing: actual)
            )
        }
    }

    /// Triggers redo on the underlying store and verifies the resulting state.
    ///
    /// - Parameter assert: Optional closure mutating `expected` into the
    ///   expected post-redo state.
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:)`` if the
    ///   re-applied state differs from `expected`, or any error thrown by `assert`.
    public func redo(assert: ((inout State) throws -> Void)? = nil) throws {
        var expected = state
        store.redo()
        let actual = state
        if let assert {
            try assert(&expected)
        } else if exhaustivity == .off {
            return
        }
        guard actual == expected else {
            throw TestStoreError.stateMismatch(
                expected: String(describing: expected),
                actual: String(describing: actual)
            )
        }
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

    private var awaitingDirectSend = false
    private var directSendStateAfter: State?
    private var waiters: [UUID: CheckedContinuation<Event?, Never>] = [:]
    private var waiterOrder: [UUID] = []
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]

    func beginDirectSend() {
        awaitingDirectSend = true
        directSendStateAfter = nil
    }

    func endDirectSend() -> State? {
        awaitingDirectSend = false
        defer { directSendStateAfter = nil }
        return directSendStateAfter
    }

    func didReduce(before: State, after: State, action: Action) {
        allDispatched.append(action)
        if awaitingDirectSend {
            awaitingDirectSend = false
            directSendStateAfter = after
            return
        }
        let event = Event(action: action, stateBefore: before, stateAfter: after)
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
