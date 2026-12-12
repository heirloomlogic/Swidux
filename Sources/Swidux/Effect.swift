import Foundation
import Synchronization

/// Dispatches an action back to the store from an effect.
public typealias Send<Action: Sendable> = @MainActor @Sendable (Action) -> Void

/// Async work with cancellation metadata declared before the store starts it.
///
/// Construct work with `Effect { send in ... }`, or combine effects with
/// ``send(_:)``, `Effect.merge(_:)`, `Effect.concatenate(_:)`,
/// ``Effect/cancellable(id:cancelInFlight:onCancel:_:)``, and ``Effect/cancel(id:)``. Effects
/// may throw; the store logs errors other than `CancellationError`. Use
/// ``map(_:)`` when lifting an effect into a root action so its cancellation
/// metadata is preserved.
public struct Effect<Action: Sendable>: Sendable {
    private indirect enum Kind: Sendable {
        case single(
            operation: @Sendable (@escaping Send<Action>) async throws -> Void,
            cancellation: EffectCancellation?,
            onCancel: (@MainActor @Sendable () -> Action)?
        )
        case merged([Effect<Action>])
        case concatenated([Effect<Action>])
    }

    private let kind: Kind

    var cancellation: EffectCancellation? {
        if case .single(_, let cancellation, _) = kind { return cancellation }
        return nil
    }

    var onCancel: (@MainActor @Sendable () -> Action)? {
        if case .single(_, _, let onCancel) = kind { return onCancel }
        return nil
    }

    var mergedChildren: [Effect<Action>]? {
        if case .merged(let children) = kind { return children }
        return nil
    }

    /// Creates an effect whose operation runs on the store’s background task.
    public init(_ operation: @escaping @Sendable (@escaping Send<Action>) async throws -> Void) {
        self.kind = .single(operation: operation, cancellation: nil, onCancel: nil)
    }

    init(
        cancellation: EffectCancellation,
        onCancel: (@MainActor @Sendable () -> Action)? = nil,
        operation: @escaping @Sendable (@escaping Send<Action>) async throws -> Void
    ) {
        self.kind = .single(operation: operation, cancellation: cancellation, onCancel: onCancel)
    }

    private init(kind: Kind) {
        self.kind = kind
    }

    // MARK: - Combinators

    /// Creates an effect that immediately dispatches a single follow-up action.
    ///
    /// Respects task cancellation before dispatching.
    public static func send(_ action: Action) -> Effect<Action> {
        Effect { send in
            try Task.checkCancellation()
            await send(action)
        }
    }

    /// Runs non-nil effects concurrently, preserving each child's top-level
    /// cancellation metadata (`cancellable(id:)` / `cancel(id:)`).
    ///
    /// Returns `nil` when all inputs are `nil`, or unwraps the single effect
    /// directly when only one is non-nil.
    public static func merge(_ effects: Effect<Action>?...) -> Effect<Action>? {
        merge(effects.compactMap { $0 })
    }

    /// Runs `effects` concurrently, preserving each child's top-level
    /// cancellation metadata (`cancellable(id:)` / `cancel(id:)`).
    ///
    /// Returns `nil` when `effects` is empty, or unwraps the single effect
    /// directly when `effects.count == 1`.
    public static func merge(_ effects: [Effect<Action>]) -> Effect<Action>? {
        var flattened: [Effect<Action>] = []
        for effect in effects {
            if case .merged(let children) = effect.kind {
                flattened.append(contentsOf: children)
            } else {
                flattened.append(effect)
            }
        }
        if flattened.isEmpty { return nil }
        if flattened.count == 1 { return flattened[0] }
        return Effect(kind: .merged(flattened))
    }

    /// Runs non-nil effects sequentially in order, waiting for each to finish
    /// before starting the next.
    ///
    /// Returns `nil` when all inputs are `nil`, or unwraps the single effect
    /// directly when only one is non-nil.
    public static func concatenate(_ effects: Effect<Action>?...) -> Effect<Action>? {
        concatenate(effects.compactMap { $0 })
    }

    /// Runs `effects` sequentially in order, waiting for each to finish before
    /// starting the next.
    ///
    /// Returns `nil` when `effects` is empty, or unwraps the single effect
    /// directly when `effects.count == 1`.
    public static func concatenate(_ effects: [Effect<Action>]) -> Effect<Action>? {
        var flattened: [Effect<Action>] = []
        for effect in effects {
            if case .concatenated(let children) = effect.kind {
                flattened.append(contentsOf: children)
            } else {
                flattened.append(effect)
            }
        }
        if flattened.isEmpty { return nil }
        if flattened.count == 1 { return flattened[0] }
        return Effect(kind: .concatenated(flattened))
    }

    // MARK: - Execution

    /// Runs an effect directly. Dynamically invoked cancellation scopes become
    /// active at this call; cancellation never applies to future undeclared work.
    public func callAsFunction(_ send: @escaping Send<Action>) async throws {
        try await run(send, declaredScope: nil)
    }

    /// The registry entry for this effect's scope, reporting through `send`.
    func activeScope(
        id: AnyHashableSendable,
        send: @escaping Send<Action>,
        enclosedBy enclosingScopes: Set<UUID> = []
    ) -> ActiveScope {
        var report: (@MainActor @Sendable () -> Void)?
        if let onCancel {
            report = { send(onCancel()) }
        }
        return ActiveScope(
            id: id, cancellation: ScopeCancellation(), onCancel: report, enclosingScopes: enclosingScopes)
    }

    /// Runs the operation. `declaredScope` is the scope the store registered
    /// for a top-level effect at dispatch; a scope invoked inside another
    /// effect registers itself here.
    func run(_ send: @escaping Send<Action>, declaredScope: (token: UUID, scope: ActiveScope)?) async throws {
        switch kind {
        case .merged(let children):
            let firstError = await withTaskGroup(of: (any Error)?.self) { group -> (any Error)? in
                for child in children {
                    group.addTask {
                        do {
                            try await child.run(send, declaredScope: nil)
                            return nil
                        } catch is CancellationError {
                            return nil
                        } catch {
                            return error
                        }
                    }
                }
                var captured: (any Error)?
                for await error in group {
                    if captured == nil, let error {
                        captured = error
                    }
                }
                return captured
            }
            try Task.checkCancellation()
            if let firstError { throw firstError }

        case .concatenated(let children):
            for child in children {
                try Task.checkCancellation()
                try await child.run(send, declaredScope: nil)
            }

        case .single(let operation, let cancellation, _):
            guard let cancellation, let context = EffectContext.current else {
                try await operation(send)
                return
            }
            switch cancellation {
            case .cancel(let id):
                await context.registrar?.cancelCancellable(id: id)
            case .scope(let id, let cancelInFlight):
                let (token, scope) =
                    declaredScope ?? (UUID(), activeScope(id: id, send: send, enclosedBy: context.enclosingScopes))
                // This actor hop also prevents a declared scope from running before
                // the synchronous dispatch cycle has finished registering its tasks.
                await context.registrar?.register(
                    scope, token: token, in: context.taskID,
                    cancelInFlight: declaredScope == nil && cancelInFlight,
                    sparing: context.enclosingScopes
                )
                do {
                    try Task.checkCancellation()
                    guard !scope.cancellation.isCancelled else { throw CancellationError() }
                    if declaredScope != nil {
                        // The store's task for this effect is the scope's unit of work.
                        defer { scope.cancellation.finish() }
                        try await operation(scope.cancellation.guarding(send))
                    } else {
                        try await runInChildTask(scope, token: token, context: context, send: send)
                    }
                } catch {
                    scope.cancellation.finish()
                    await context.registrar?.unregister(context.taskID, scope: token)
                    throw error
                }
                await context.registrar?.unregister(context.taskID, scope: token)
            }
        }
    }

    /// Runs a scope invoked inside another effect as its own unit of work, so
    /// cancelling its id cancels only this scope — not the effect hosting it,
    /// nor that effect's other scopes. The host's cancellation still reaches it.
    func runInChildTask(
        _ scope: ActiveScope,
        token: UUID,
        context: EffectContext,
        send: @escaping Send<Action>
    ) async throws {
        guard case .single(let operation, _, _) = kind else { return }
        var nested = context
        nested.enclosingScopes.insert(token)
        let guardedSend = scope.cancellation.guarding(send)
        // An unstructured task inherits task-locals, so scopes nested in this
        // one see `nested` and spare this scope from `cancelInFlight`.
        let cancellation = scope.cancellation
        let gate = ChildTaskGate()
        let child = EffectContext.$current.withValue(nested) {
            Task {
                await gate.wait()
                defer { cancellation.finish() }
                try Task.checkCancellation()
                guard !cancellation.isCancelled else { throw CancellationError() }
                try await operation(guardedSend)
            }
        }
        scope.cancellation.attach(child)
        gate.open()
        try await withTaskCancellationHandler {
            try await child.value
        } onCancel: {
            child.cancel()
        }
    }

    /// Transforms dispatched actions while preserving cancellation metadata
    /// and combinator structure.
    public func map<MappedAction: Sendable>(
        _ transform: @escaping @MainActor @Sendable (Action) -> MappedAction
    ) -> Effect<MappedAction> {
        switch kind {
        case .merged(let children):
            return Effect<MappedAction>(kind: .merged(children.map { $0.map(transform) }))
        case .concatenated(let children):
            return Effect<MappedAction>(kind: .concatenated(children.map { $0.map(transform) }))
        case .single(let operation, let cancellation, let onCancel):
            let mapped: @Sendable (@escaping Send<MappedAction>) async throws -> Void = { send in
                try await operation { action in send(transform(action)) }
            }
            guard let cancellation else { return Effect<MappedAction>(mapped) }
            var mappedOnCancel: (@MainActor @Sendable () -> MappedAction)?
            if let onCancel {
                mappedOnCancel = { transform(onCancel()) }
            }
            return Effect<MappedAction>(
                cancellation: cancellation, onCancel: mappedOnCancel, operation: mapped)
        }
    }
    func wrappingCancellable(
        id: AnyHashableSendable,
        cancelInFlight: Bool,
        onCancel: (@MainActor @Sendable () -> Action)?
    ) -> Effect<Action> {
        if case .single(let operation, nil, nil) = kind {
            return Effect(
                cancellation: .scope(id, cancelInFlight: cancelInFlight),
                onCancel: onCancel,
                operation: operation
            )
        }
        return Effect(
            cancellation: .scope(id, cancelInFlight: cancelInFlight),
            onCancel: onCancel
        ) { send in
            try await self.run(send, declaredScope: nil)
        }
    }
}

/// Static metadata lets a store register top-level work before scheduling it.
enum EffectCancellation: Sendable {
    case scope(AnyHashableSendable, cancelInFlight: Bool)
    case cancel(AnyHashableSendable)
}

/// Holds a child task until `ScopeCancellation.attach(_:)` has run so the
/// child's operation never starts unattached or after cancellation.
private final class ChildTaskGate: Sendable {
    private struct State {
        var isOpen = false
        var continuation: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    func wait() async {
        if state.withLock({ $0.isOpen }) { return }
        await withCheckedContinuation { continuation in
            let shouldResume = state.withLock { state in
                if state.isOpen { return true }
                state.continuation = continuation
                return false
            }
            if shouldResume { continuation.resume() }
        }
    }

    func open() {
        let continuation = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.isOpen = true
            let pending = state.continuation
            state.continuation = nil
            return pending
        }
        continuation?.resume()
    }
}
