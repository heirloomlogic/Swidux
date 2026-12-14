import Foundation
import Synchronization
import os

private let effectCombinatorLogger = Logger(subsystem: "swidux", category: "effects")

/// Dispatches an action back to the store from an effect.
public typealias Send<Action: Sendable> = @MainActor @Sendable (Action) -> Void

/// Pre-registered static scope tree mirroring an `Effect` hierarchy.
indirect enum DeclaredScopeNode: Sendable {
    case single(token: UUID, scope: ActiveScope)
    case preCancelled
    case scoped(token: UUID, scope: ActiveScope, child: DeclaredScopeNode?)
    case merged([DeclaredScopeNode?])
    case concatenatedFirst(DeclaredScopeNode?)

    var rootScope: (token: UUID, scope: ActiveScope)? {
        switch self {
        case .single(let token, let scope), .scoped(let token, let scope, _):
            (token, scope)
        case .preCancelled, .merged, .concatenatedFirst:
            nil
        }
    }

    func collectTokens(into tokens: inout [UUID]) {
        switch self {
        case .single(let token, _):
            tokens.append(token)
        case .preCancelled:
            break
        case .scoped(let token, _, let child):
            tokens.append(token)
            child?.collectTokens(into: &tokens)
        case .merged(let children):
            for child in children {
                child?.collectTokens(into: &tokens)
            }
        case .concatenatedFirst(let first):
            first?.collectTokens(into: &tokens)
        }
    }
}

/// Async work with cancellation metadata declared before the store starts it.
///
/// Construct work with `Effect { send in ... }`, or combine effects with
/// ``send(_:)``, `Effect.merge(_:)`, `Effect.concatenate(_:)`,
/// ``Effect/cancellable(id:cancelInFlight:onCancel:_:)``, and ``Effect/cancel(id:)``. Effects
/// may throw; the store logs errors other than `CancellationError`. Use
/// ``map(_:)`` when lifting an effect into a root action so its cancellation
/// metadata is preserved.
public struct Effect<Action: Sendable>: Sendable {
    indirect enum Kind: Sendable {
        case single(
            operation: @Sendable (@escaping Send<Action>) async throws -> Void,
            cancellation: EffectCancellation?,
            onCancel: (@MainActor @Sendable () -> Action)?
        )
        case scoped(
            Effect<Action>,
            id: AnyHashableSendable,
            cancelInFlight: Bool,
            onCancel: (@MainActor @Sendable () -> Action)?
        )
        case merged([Effect<Action>])
        case concatenated([Effect<Action>])
    }

    let kind: Kind

    var cancellation: EffectCancellation? {
        switch kind {
        case .single(_, let cancellation, _):
            cancellation
        case .scoped(_, let id, let cancelInFlight, _):
            .scope(id, cancelInFlight: cancelInFlight)
        case .merged, .concatenated:
            nil
        }
    }

    var onCancel: (@MainActor @Sendable () -> Action)? {
        switch kind {
        case .single(_, _, let onCancel), .scoped(_, _, _, let onCancel):
            onCancel
        case .merged, .concatenated:
            nil
        }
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
        try await run(send, declaredNode: nil)
    }

    /// The registry entry for a scope with an explicit `onCancel` builder,
    /// reporting through `send`.
    static func makeActiveScope(
        id: AnyHashableSendable,
        onCancel: (@MainActor @Sendable () -> Action)?,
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

    /// Runs the operation. `declaredNode` carries pre-registered static scopes
    /// created by `Store.launchEffect` at dispatch; dynamically invoked scopes
    /// register themselves here.
    func run(_ send: @escaping Send<Action>, declaredNode: DeclaredScopeNode?) async throws {
        switch kind {
        case .merged(let children):
            let childNodes: [DeclaredScopeNode?] =
                if case .merged(let nodes) = declaredNode {
                    nodes
                } else {
                    Array(repeating: nil, count: children.count)
                }
            let firstError = await withTaskGroup(of: (any Error)?.self) { group -> (any Error)? in
                for (index, child) in children.enumerated() {
                    let childNode = index < childNodes.count ? childNodes[index] : nil
                    group.addTask {
                        do {
                            try await child.run(send, declaredNode: childNode)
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
                    guard let error else { continue }
                    if captured == nil {
                        captured = error
                    } else {
                        effectCombinatorLogger.error(
                            "Unhandled effect error: \(String(describing: error))"
                        )
                    }
                }
                return captured
            }
            try Task.checkCancellation()
            if let firstError { throw firstError }

        case .concatenated(let children):
            let firstNode: DeclaredScopeNode? =
                if case .concatenatedFirst(let node) = declaredNode { node } else { nil }
            for (index, child) in children.enumerated() {
                let node = index == 0 ? firstNode : nil
                if Task.isCancelled {
                    if let node, let context = EffectContext.current {
                        await unregisterSubtree(node, fallbackToken: nil, in: context)
                    }
                    throw CancellationError()
                }
                try await child.run(send, declaredNode: node)
            }

        case .scoped(let inner, let id, let cancelInFlight, let onCancel):
            guard let context = EffectContext.current else {
                try await inner.run(send, declaredNode: nil)
                return
            }
            let token: UUID
            let scope: ActiveScope
            let childNode: DeclaredScopeNode?
            let isPreRegistered: Bool
            if case .scoped(let preToken, let preScope, let preChild) = declaredNode {
                token = preToken
                scope = preScope
                childNode = preChild
                isPreRegistered = true
            } else {
                token = UUID()
                scope = Self.makeActiveScope(
                    id: id,
                    onCancel: onCancel,
                    send: send,
                    enclosedBy: context.enclosingScopes
                )
                childNode = nil
                isPreRegistered = false
            }

            do {
                try await syncOrRegister(
                    scope,
                    token: token,
                    isPreRegistered: isPreRegistered,
                    cancelInFlight: cancelInFlight,
                    in: context
                )
                try Task.checkCancellation()
                guard !scope.cancellation.isCancelled else { throw CancellationError() }
                if context.rootScopeToken == token {
                    var nested = context
                    nested.enclosingScopes.insert(token)
                    defer { scope.cancellation.finish() }
                    try await EffectContext.$current.withValue(nested) {
                        try await inner.run(scope.cancellation.guarding(send), declaredNode: childNode)
                    }
                } else {
                    try await runChildTask(
                        scope: scope,
                        token: token,
                        context: context,
                        send: send
                    ) { nestedSend in
                        try await inner.run(nestedSend, declaredNode: childNode)
                    }
                }
            } catch {
                scope.cancellation.finish()
                await unregisterSubtree(declaredNode, fallbackToken: token, in: context)
                throw error
            }
            await context.registrar?.unregister(context.taskID, scope: token)

        case .single(let operation, let cancellation, let onCancel):
            if case .preCancelled = declaredNode {
                return
            }
            guard let cancellation, let context = EffectContext.current else {
                try await operation(send)
                return
            }
            switch cancellation {
            case .cancel(let id):
                try Task.checkCancellation()
                guard let registrar = context.registrar else {
                    throw CancellationError()
                }
                let cancelled = await registrar.cancelCancellable(
                    id: id,
                    in: context.taskID,
                    enclosing: context.enclosingScopes
                )
                guard cancelled else {
                    throw CancellationError()
                }
            case .scope(let id, let cancelInFlight):
                let token: UUID
                let scope: ActiveScope
                let isPreRegistered: Bool
                if case .single(let preToken, let preScope) = declaredNode {
                    token = preToken
                    scope = preScope
                    isPreRegistered = true
                } else {
                    token = UUID()
                    scope = Self.makeActiveScope(
                        id: id,
                        onCancel: onCancel,
                        send: send,
                        enclosedBy: context.enclosingScopes
                    )
                    isPreRegistered = false
                }

                do {
                    try await syncOrRegister(
                        scope,
                        token: token,
                        isPreRegistered: isPreRegistered,
                        cancelInFlight: cancelInFlight,
                        in: context
                    )
                    try Task.checkCancellation()
                    guard !scope.cancellation.isCancelled else { throw CancellationError() }
                    if context.rootScopeToken == token {
                        // The store's task for this effect is the scope's unit of work.
                        defer { scope.cancellation.finish() }
                        try await operation(scope.cancellation.guarding(send))
                    } else {
                        try await runChildTask(
                            scope: scope,
                            token: token,
                            context: context,
                            send: send
                        ) { nestedSend in
                            try await operation(nestedSend)
                        }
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

    /// Strongly binds the weak registrar for the duration of dispatch
    /// synchronization or scope registration so store teardown cannot leave a
    /// cancellable scope unregistered and uncancelled before running its body.
    private func syncOrRegister(
        _ scope: ActiveScope,
        token: UUID,
        isPreRegistered: Bool,
        cancelInFlight: Bool,
        in context: EffectContext
    ) async throws {
        if !isPreRegistered {
            try Task.checkCancellation()
        }
        guard let registrar = context.registrar else {
            throw CancellationError()
        }
        if isPreRegistered {
            await registrar.syncDispatch()
        } else {
            await registrar.register(
                scope,
                token: token,
                in: context.taskID,
                cancelInFlight: cancelInFlight,
                sparing: context.enclosingScopes
            )
        }
    }

    private func unregisterSubtree(
        _ node: DeclaredScopeNode?,
        fallbackToken: UUID?,
        in context: EffectContext
    ) async {
        guard let registrar = context.registrar else { return }
        if let node {
            var tokens: [UUID] = []
            node.collectTokens(into: &tokens)
            for token in tokens {
                await registrar.unregister(context.taskID, scope: token)
            }
        } else if let fallbackToken {
            await registrar.unregister(context.taskID, scope: fallbackToken)
        }
    }

    /// Runs a scope invoked inside another effect as its own unit of work, so
    /// cancelling its id cancels only this scope — not the effect hosting it,
    /// nor that effect's other scopes. The host's cancellation still reaches it.
    func runChildTask(
        scope: ActiveScope,
        token: UUID,
        context: EffectContext,
        send: @escaping Send<Action>,
        body: @escaping @Sendable (@escaping Send<Action>) async throws -> Void
    ) async throws {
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
                try await body(guardedSend)
            }
        }
        scope.cancellation.attach(child)
        try await withTaskCancellationHandler {
            gate.open()
            try await child.value
        } onCancel: {
            child.cancel()
            gate.open()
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
        case .scoped(let inner, let id, let cancelInFlight, let onCancel):
            var mappedOnCancel: (@MainActor @Sendable () -> MappedAction)?
            if let onCancel {
                mappedOnCancel = { transform(onCancel()) }
            }
            return Effect<MappedAction>(
                kind: .scoped(
                    inner.map(transform),
                    id: id,
                    cancelInFlight: cancelInFlight,
                    onCancel: mappedOnCancel
                )
            )
        case .single(let operation, let cancellation, let onCancel):
            let mapped: @Sendable (@escaping Send<MappedAction>) async throws -> Void = { send in
                try await operation { action in
                    send(transform(action))
                }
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
            kind: .scoped(
                self,
                id: id,
                cancelInFlight: cancelInFlight,
                onCancel: onCancel
            )
        )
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
