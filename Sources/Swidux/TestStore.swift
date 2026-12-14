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
    case stateMismatch(expected: String, actual: String, differences: [String])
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
        case .stateMismatch(let expected, let actual, let differences):
            if differences.isEmpty {
                "State mismatch.\nExpected: \(expected)\nActual:   \(actual)"
            } else {
                """
                State mismatch.
                Differences:
                \(differences.map { "  • \($0)" }.joined(separator: "\n"))
                Expected: \(expected)
                Actual:   \(actual)
                """
            }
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
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:differences:)`` if the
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
                actual: String(describing: actual),
                differences: describeStateDifferences(expected: expected, actual: actual)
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
                actual: String(describing: event.stateAfter),
                differences: describeStateDifferences(expected: expected, actual: event.stateAfter)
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
    ///   elapsed, `timeout` was non-positive, or the task was cancelled.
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
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:differences:)`` if the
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
                actual: String(describing: actual),
                differences: describeStateDifferences(expected: expected, actual: actual)
            )
        }
    }

    /// Triggers redo on the underlying store and verifies the resulting state.
    ///
    /// - Parameter assert: Optional closure mutating `expected` into the
    ///   expected post-redo state.
    /// - Throws: ``TestStoreError/stateMismatch(expected:actual:differences:)`` if the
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
                actual: String(describing: actual),
                differences: describeStateDifferences(expected: expected, actual: actual)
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

    deinit {
        for task in timeoutTasks.values { task.cancel() }
        let pending = Array(waiters.values)
        for waiter in pending {
            waiter.resume(returning: nil)
        }
    }
}

private func describeStateDifferences(
    expected: Any,
    actual: Any,
    maxDepth: Int = 8,
    maxDifferences: Int = 20
) -> [String] {
    var differences: [String] = []
    collectDifferences(
        expected: expected,
        actual: actual,
        path: "",
        depth: 0,
        maxDepth: maxDepth,
        maxDifferences: maxDifferences,
        into: &differences
    )
    return differences
}

private func collectDifferences(
    expected: Any,
    actual: Any,
    path: String,
    depth: Int,
    maxDepth: Int,
    maxDifferences: Int,
    into differences: inout [String]
) {
    guard differences.count < maxDifferences else { return }

    let label = path.isEmpty ? "state" : path
    func appendLeafDifference() {
        if areEquatableValuesEqual(expected, actual) == true { return }
        let lhs = describeLeafValue(expected)
        let rhs = describeLeafValue(actual)
        if lhs != rhs {
            differences.append("\(label): expected \(lhs), actual \(rhs)")
        } else if areEquatableValuesEqual(expected, actual) == false {
            if let lhsDate = expected as? Date, let rhsDate = actual as? Date {
                differences.append(
                    "\(label): expected \(lhsDate.timeIntervalSinceReferenceDate)s, actual \(rhsDate.timeIntervalSinceReferenceDate)s"
                )
            } else if let lhsData = expected as? Data, let rhsData = actual as? Data {
                if let (offset, (lhsByte, rhsByte)) = zip(lhsData, rhsData).enumerated().first(where: {
                    $0.element.0 != $0.element.1
                }) {
                    differences.append(
                        "\(label): expected \(lhsData.count) bytes, actual \(rhsData.count) bytes (first difference at byte \(offset): 0x\(hexByte(lhsByte)) vs 0x\(hexByte(rhsByte)))"
                    )
                } else {
                    differences.append(
                        "\(label): expected \(lhsData.count) bytes, actual \(rhsData.count) bytes (values differ)"
                    )
                }
            } else {
                differences.append("\(label): values differ (\(lhs))")
            }
        }
    }

    guard depth < maxDepth else {
        appendLeafDifference()
        return
    }

    let expectedMirror = Mirror(reflecting: expected)
    let actualMirror = Mirror(reflecting: actual)

    if expectedMirror.subjectType != actualMirror.subjectType {
        appendLeafDifference()
        return
    }

    if isAtomicMirrorValue(expected) {
        appendLeafDifference()
        return
    }

    if areEquatableValuesEqual(expected, actual) == true {
        return
    }

    switch expectedMirror.displayStyle {
    case .optional:
        let expectedValue = expectedMirror.children.first?.value
        let actualValue = actualMirror.children.first?.value
        switch (expectedValue, actualValue) {
        case (nil, nil):
            return
        case (.some(let lhs), .some(let rhs)):
            collectDifferences(
                expected: lhs,
                actual: rhs,
                path: path,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxDifferences: maxDifferences,
                into: &differences
            )
        default:
            appendLeafDifference()
        }

    case .collection:
        let expectedElements = Array(expectedMirror.children.map(\.value))
        let actualElements = Array(actualMirror.children.map(\.value))
        if expectedElements.count != actualElements.count {
            differences.append(
                "\(label).count: expected \(expectedElements.count), actual \(actualElements.count)"
            )
        }
        let sharedCount = min(expectedElements.count, actualElements.count)
        for index in 0..<sharedCount {
            guard differences.count < maxDifferences else { return }
            let itemPath = path.isEmpty ? "[\(index)]" : "\(path)[\(index)]"
            collectDifferences(
                expected: expectedElements[index],
                actual: actualElements[index],
                path: itemPath,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxDifferences: maxDifferences,
                into: &differences
            )
        }

    case .set:
        var expectedCounts: [String: Int] = [:]
        for child in expectedMirror.children {
            expectedCounts[describeLeafValue(child.value), default: 0] += 1
        }
        var actualCounts: [String: Int] = [:]
        for child in actualMirror.children {
            actualCounts[describeLeafValue(child.value), default: 0] += 1
        }
        let allElements = Set(expectedCounts.keys).union(actualCounts.keys).sorted()
        var reported = false
        for element in allElements {
            guard differences.count < maxDifferences else { return }
            let expectedCount = expectedCounts[element, default: 0]
            let actualCount = actualCounts[element, default: 0]
            if expectedCount > actualCount {
                differences.append("\(label): missing \(element)")
                reported = true
            } else if actualCount > expectedCount {
                differences.append("\(label): unexpected \(element)")
                reported = true
            }
        }
        if !reported, areEquatableValuesEqual(expected, actual) == false {
            differences.append("\(label): set contents differ")
        }

    case .dictionary:
        var expectedByKey: [String: Any] = [:]
        var actualByKey: [String: Any] = [:]
        for child in expectedMirror.children {
            let pair = Array(Mirror(reflecting: child.value).children)
            if pair.count == 2 {
                expectedByKey[describeLeafValue(pair[0].value)] = pair[1].value
            }
        }
        for child in actualMirror.children {
            let pair = Array(Mirror(reflecting: child.value).children)
            if pair.count == 2 {
                actualByKey[describeLeafValue(pair[0].value)] = pair[1].value
            }
        }
        let allKeys = Set(expectedByKey.keys).union(actualByKey.keys).sorted()
        for key in allKeys {
            guard differences.count < maxDifferences else { return }
            let entryPath = path.isEmpty ? "[\(key)]" : "\(path)[\(key)]"
            switch (expectedByKey[key], actualByKey[key]) {
            case (let lhs?, let rhs?):
                collectDifferences(
                    expected: lhs,
                    actual: rhs,
                    path: entryPath,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    maxDifferences: maxDifferences,
                    into: &differences
                )
            case (let lhs?, nil):
                differences.append("\(entryPath): expected \(describeLeafValue(lhs)), actual missing")
            case (nil, let rhs?):
                differences.append("\(entryPath): expected missing, actual \(describeLeafValue(rhs))")
            case (nil, nil):
                break
            }
        }

    case .struct, .tuple:
        let expectedChildren = Array(expectedMirror.children)
        let actualChildren = Array(actualMirror.children)
        guard expectedChildren.count == actualChildren.count, !expectedChildren.isEmpty else {
            appendLeafDifference()
            return
        }
        for (index, (lhs, rhs)) in zip(expectedChildren, actualChildren).enumerated() {
            guard differences.count < maxDifferences else { return }
            let fieldName = lhs.label ?? ".\(index)"
            let childPath = path.isEmpty ? fieldName : "\(path).\(fieldName)"
            collectDifferences(
                expected: lhs.value,
                actual: rhs.value,
                path: childPath,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxDifferences: maxDifferences,
                into: &differences
            )
        }

    case .enum:
        let expectedChildren = Array(expectedMirror.children)
        let actualChildren = Array(actualMirror.children)
        if expectedChildren.count == 1,
            actualChildren.count == 1,
            expectedChildren[0].label == actualChildren[0].label
        {
            let caseLabel = expectedChildren[0].label ?? "value"
            let childPath = path.isEmpty ? caseLabel : "\(path).\(caseLabel)"
            collectDifferences(
                expected: expectedChildren[0].value,
                actual: actualChildren[0].value,
                path: childPath,
                depth: depth + 1,
                maxDepth: maxDepth,
                maxDifferences: maxDifferences,
                into: &differences
            )
        } else {
            appendLeafDifference()
        }

    default:
        appendLeafDifference()
    }
}

private func areEquatableValuesEqual(_ lhs: Any, _ rhs: Any) -> Bool? {
    func open<T: Equatable>(_ lhs: T, _ rhsAny: Any) -> Bool? {
        guard let rhs = rhsAny as? T else { return nil }
        return lhs == rhs
    }
    guard let equatable = lhs as? any Equatable else { return nil }
    return open(equatable, rhs)
}

private func hexByte(_ byte: UInt8) -> String {
    byte < 16 ? "0\(String(byte, radix: 16))" : String(byte, radix: 16)
}

private func describeLeafValue(_ value: Any) -> String {
    if let date = value as? Date {
        return date.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true))
    }
    if let data = value as? Data {
        let previewLimit = 32
        var hex = ""
        hex.reserveCapacity(min(data.count, previewLimit) * 2)
        for byte in data.prefix(previewLimit) {
            hex.append(hexByte(byte))
        }
        let suffix = data.count > previewLimit ? "\u{2026}" : ""
        return "\(data.count) bytes (0x\(hex)\(suffix))"
    }
    return String(describing: value)
}

private func isAtomicMirrorValue(_ value: Any) -> Bool {
    value is Date
        || value is UUID
        || value is URL
        || value is Data
        || value is Decimal
        || value is String
        || value is Substring
}
