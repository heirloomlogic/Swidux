//
//  Store.swift
//  Swidux
//
//  Generic store owning canonical state, the dispatch cycle, and observation layer.
//

public import Foundation
import os

/// Logs dispatch diagnostics such as deferred re-entrant sends.
private let dispatchLogger = Logger(subsystem: "swidux", category: "dispatch")

/// Logs unhandled errors thrown by effects.
private let effectLogger = Logger(subsystem: "swidux", category: "effects")

/// Monotonic per-instance store identifiers immune to heap pointer reuse.
@MainActor
private enum StoreInstanceID {
    private static var counter: UInt64 = 0

    static func next() -> UInt64 {
        counter &+= 1
        return counter
    }
}

/// Generic store that owns canonical state, the dispatch cycle, plugin lifecycle,
/// and the read-only observation projection.
///
/// Views access state through `@dynamicMemberLookup`, which forwards to the
/// observer class tree. SwiftUI observation tracks the actual `@Observable`
/// stored properties on the observer.
///
/// ```swift
/// @Environment(Store<AppState, AppAction>.self) var store
/// store.counters  // tracks `counters` on AppStateObserver
/// store.ui.selectedCounterID  // tracks `selectedCounterID` on UIStateObserver
/// store.send(.counter(.add))
/// ```
@Observable
@MainActor
@dynamicMemberLookup
public final class Store<State: SwiduxObservable, Action: Sendable> {
    // MARK: - State & Observation Layer

    /// Canonical value-type state owned by the store.
    ///
    /// Mutated synchronously in reducers and plugin hooks during `send(_:)`,
    /// then projected one-way onto ``observer``.
    @ObservationIgnored
    public private(set) var state: State

    /// The `@Observable` class tree providing per-property SwiftUI observation.
    @ObservationIgnored
    public let observer: State.Observer

    /// Monotonic identifier unique across all stores allocated in this process.
    @ObservationIgnored
    package let instanceID: UInt64 = StoreInstanceID.next()

    // MARK: - Dispatch Infrastructure

    @ObservationIgnored
    private let reduce: (inout State, Action) -> Effect<Action>?

    /// Optional undo/redo controller driven before every reduction.
    @ObservationIgnored
    private let undoPlugin: UndoPlugin<State, Action>?

    /// Registered plugins driving the dispatch lifecycle, in execution order.
    @ObservationIgnored
    package let plugins: [any SwiduxPlugin<State, Action>]

    // MARK: - Undo

    /// Whether there is a state to undo to.
    public private(set) var canUndo = false

    /// Whether there is a state to redo to.
    public private(set) var canRedo = false

    /// Platform undo manager for menu/gesture integration.
    @ObservationIgnored
    public weak var undoManager: UndoManager?

    /// Active `.bindUndoManager(to:)` registrations keyed by per-view token so
    /// outgoing views do not clear `undoManager` during shared-window navigation
    /// or tab transitions.
    @ObservationIgnored
    private var environmentUndoBinders: [(token: UUID, box: WeakUndoManagerBox)] = []

    /// Most recent `UndoManager` installed by `.bindUndoManager(to:)`, used so
    /// unbinding clears only environment-owned managers rather than manual overrides.
    @ObservationIgnored
    private weak var activeEnvironmentUndoManager: UndoManager?

    /// Active platform registrations recorded per `UndoStepTarget`, so
    /// multi-window undo/redo, eviction, clear, and `deinit` cancel stale
    /// closures and operate on the manager that owns each registration rather
    /// than whichever manager happens to be attached later.
    @ObservationIgnored
    private var stepRegistrations: [ObjectIdentifier: [StepRegistration]] = [:]

    private final class PendingEagerInverse {
        enum Kind {
            case redo
            case undo
        }

        let kind: Kind
        let target: UndoPlugin<State, Action>.UndoStepTarget
        let managerBox: WeakUndoManagerBox
        var isConsumedByPlatform = false
        var isInvalidated = false

        init(
            kind: Kind,
            target: UndoPlugin<State, Action>.UndoStepTarget,
            manager: UndoManager
        ) {
            self.kind = kind
            self.target = target
            self.managerBox = WeakUndoManagerBox(manager: manager)
        }
    }

    /// Eagerly registered undo/redo inverses queued from `performPlatformUndo` /
    /// `performPlatformRedo` during an active dispatch cycle; tracked with
    /// per-invocation tokens so interleaved undo/redo chains, `registerUndo`,
    /// evictions, and `clearUndoHistory` stay synchronized.
    @ObservationIgnored
    private var pendingEagerInverses: [PendingEagerInverse] = []

    /// Guards against re-entrant dispatch; see `send(_:)`.
    @ObservationIgnored
    private var isDispatching = false

    /// Set around each `onCancel` report delivery so `send(_:)` dispatches it
    /// inline inside the active `perform` cycle without faulting or deferring again.
    @ObservationIgnored
    private var isAcceptingCancelReport = false

    private enum PendingWork {
        case inline(@MainActor () -> Void)
        case platform(@MainActor () -> Void)
    }

    /// Actions and deferred platform undo/redo steps queued re-entrantly,
    /// drained strictly in FIFO order.
    @ObservationIgnored
    private var pendingWork: [PendingWork] = []

    @ObservationIgnored
    private var drainDepth = 0

    private var isDraining: Bool { drainDepth > 0 }

    // MARK: - Effect Lifecycle

    /// In-flight effect tasks, keyed by an internal UUID. Each entry tracks its
    /// active cancellation scopes (see ``Effect/cancellable(id:cancelInFlight:onCancel:_:)``).
    /// Entries remove themselves on completion via `effectFinished`; all are
    /// cancelled by `cancelEffects()` and on deinit.
    @ObservationIgnored
    private var effectTasks: [UUID: EffectHandle] = [:]

    /// Monotonic counter ordering launched effects and registered cancellation scopes.
    @ObservationIgnored
    private var nextRegistrationOrder: UInt64 = 0

    private func takeRegistrationOrder() -> UInt64 {
        nextRegistrationOrder &+= 1
        return nextRegistrationOrder
    }

    /// Cancelled effect task ids still unwinding cleanup work (`catch` blocks)
    /// before `waitForEffects` / `TestStore.finish()` reports idle.
    @ObservationIgnored
    private var cancellingTasks: Set<UUID> = []

    /// Continuations waiting for all in-flight effects to complete.
    @ObservationIgnored
    private var idleWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    @ObservationIgnored
    private var idleTimeoutTasks: [UUID: Task<Void, Never>] = [:]

    /// Whether any effects are still in flight. Test hook.
    var hasInFlightEffects: Bool { !effectTasks.isEmpty }

    /// Whether every registered active scope across in-flight effects has
    /// finished its operation (even if its main-actor unregister hop has not
    /// yet run). Test hook.
    var allActiveScopesFinished: Bool {
        effectTasks.values.allSatisfy { handle in
            handle.scopes.values.allSatisfy(\.cancellation.isFinished)
        }
    }

    private var isIdle: Bool {
        effectTasks.isEmpty && cancellingTasks.isEmpty && !isDispatching && !isDraining
    }

    // MARK: - Init

    /// Creates a store with the given initial state, reducer closure, optional
    /// undo controller, and plugins.
    ///
    /// Every snapshot `undo` takes is registered with the platform
    /// `UndoManager` as one step, so the controller's `isUndoable` predicate
    /// decides what the Edit menu and shake-to-undo offer.
    ///
    /// - Parameters:
    ///   - initialState: Initial canonical state and source for ``observer``.
    ///   - reducer: Synchronous reducer closure mutating state and returning optional effects.
    ///   - undo: Optional undo/redo controller invoked before every reduction.
    ///   - plugins: Plugins executed in array order around every dispatch.
    public init(
        initialState: State,
        reducer: @escaping (inout State, Action) -> Effect<Action>?,
        undo: UndoPlugin<State, Action>? = nil,
        plugins: [any SwiduxPlugin<State, Action>] = []
    ) {
        var prepared = initialState
        for plugin in plugins {
            plugin.prepare(state: &prepared)
        }
        self.state = prepared
        self.observer = State.makeObserver(from: prepared)
        self.reduce = reducer
        self.undoPlugin = undo
        self.plugins = plugins
    }

    /// Creates a store wired directly to a ``SwiduxReducer`` and environment.
    ///
    /// - Parameters:
    ///   - initialState: Initial canonical state and source for ``observer``.
    ///   - reducer: Root reducer conforming to ``SwiduxReducer``.
    ///   - environment: Environment passed into every `reduce` call.
    ///   - undo: Optional undo/redo controller invoked before every reduction.
    ///   - plugins: Plugins executed in array order around every dispatch.
    public convenience init<R: SwiduxReducer<State, Action, Action, Environment>, Environment>(
        initialState: State,
        reducer: R,
        environment: Environment,
        undo: UndoPlugin<State, Action>? = nil,
        plugins: [any SwiduxPlugin<State, Action>] = []
    ) {
        self.init(
            initialState: initialState,
            reducer: { state, action in reducer.reduce(state: &state, action: action, environment: environment) },
            undo: undo,
            plugins: plugins
        )
    }

    /// Creates a store wired directly to a ``SwiduxReducer`` whose `Environment` is `Void`.
    ///
    /// - Parameters:
    ///   - initialState: Initial canonical state and source for ``observer``.
    ///   - reducer: Root reducer with `Environment == Void`.
    ///   - undo: Optional undo/redo controller invoked before every reduction.
    ///   - plugins: Plugins executed in array order around every dispatch.
    public convenience init<R: SwiduxReducer<State, Action, Action, Void>>(
        initialState: State,
        reducer: R,
        undo: UndoPlugin<State, Action>? = nil,
        plugins: [any SwiduxPlugin<State, Action>] = []
    ) {
        self.init(
            initialState: initialState,
            reducer: reducer,
            environment: (),
            undo: undo,
            plugins: plugins
        )
    }

    // MARK: - @dynamicMemberLookup

    /// Forwards property access to the observer class tree.
    public subscript<T>(dynamicMember keyPath: KeyPath<State.Observer, T>) -> T {
        observer[keyPath: keyPath]
    }

    // MARK: - Dispatch

    /// Dispatches an action through the full undo → plugin → reducer → effect cycle.
    ///
    /// Re-entrant calls — a synchronous `send` from inside a reducer or plugin
    /// hook — are deferred and run as full cycles immediately after the current
    /// one, in FIFO order. Running them inline would read pre-commit state and
    /// let the outer dispatch overwrite the inner one's changes. Prefer
    /// dispatching follow-up actions from an `Effect`; deferral is a safety
    /// net, and each occurrence logs a fault.
    public func send(_ action: Action) {
        if isAcceptingCancelReport {
            isAcceptingCancelReport = false
            ScopeCancellation.$isDeliveringReport.withValue(false) {
                dispatch(action)
            }
            return
        }
        if isDispatching {
            dispatchLogger.fault("Re-entrant Store.send — deferring until the current mutation completes.")
        }
        perform { self.dispatch(action) }
    }

    /// Every mutation path uses the same FIFO. A nested mutation operates on
    /// canonical state after the outer one commits, just like a re-entrant action.
    ///
    /// When a queued `.platform` undo/redo step is draining (`!isDispatching`),
    /// external `UndoManager` callbacks run inside an isolated nested drain so
    /// synchronous follow-up work (such as `onCancel` reports or re-entrant
    /// sends) settles before returning to `NSUndoManager` and before outer
    /// queued items.
    private func perform(_ operation: @escaping @MainActor () -> Void) {
        if !isDispatching {
            enqueueAndDrain(.inline(operation))
        } else {
            pendingWork.append(.inline(operation))
        }
    }

    private func enqueueAndDrain(_ first: PendingWork) {
        let savedPendingWork = pendingWork
        pendingWork = []
        drainDepth += 1
        defer {
            pendingWork = savedPendingWork
            drainDepth -= 1
            if drainDepth == 0 {
                resumeIdleWaitersIfNeeded()
            }
        }
        runPendingWork(first)
        var index = 0
        while index < pendingWork.count {
            let item = pendingWork[index]
            index += 1
            runPendingWork(item)
        }
    }

    private func runPendingWork(_ item: PendingWork) {
        switch item {
        case .inline(let operation):
            isDispatching = true
            defer { isDispatching = false }
            operation()
        case .platform(let operation):
            operation()
        }
    }

    /// Runs one complete dispatch cycle. Callers must hold `isDispatching`.
    private func dispatch(_ action: Action) {
        let before = self.state
        var next = before
        let undoPlugin = self.undoPlugin
        if let recordResult = undoPlugin?.recordStep(state: before, action: action) {
            removePlatformActions(for: recordResult.evicted)
            if let opened = recordResult.opened,
                self.undoManager?.isUndoing != true,
                self.undoManager?.isRedoing != true
            {
                registerPlatformStep(
                    target: opened,
                    actionName: undoPlugin?.actionName(for: action)
                ) { store, manager in
                    store.performPlatformUndo(target: opened, from: manager)
                }
            }
        }

        for plugin in plugins {
            plugin.willReduce(state: before, action: action)
        }

        let effect = reduce(&next, action)
        var firstPluginEffect: Effect<Action>?
        var extraPluginEffects: [Effect<Action>] = []
        for plugin in plugins {
            guard let pluginEffect = plugin.reduce(state: &next, action: action) else { continue }
            if firstPluginEffect == nil {
                firstPluginEffect = pluginEffect
            } else {
                extraPluginEffects.append(pluginEffect)
            }
        }
        for plugin in plugins {
            plugin.afterReduce(state: &next, action: action)
        }

        self.state = next
        State.apply(next, to: observer)
        syncUndoState()

        for plugin in plugins {
            plugin.didReduce(before: before, after: next, action: action)
        }

        guard effect != nil || firstPluginEffect != nil else { return }

        let send: Send<Action> = { [weak self] action in
            self?.send(action)
        }
        if let effect {
            launchEffect(effect, send: send)
        }
        if let firstPluginEffect {
            launchEffect(firstPluginEffect, send: send)
        }
        for eff in extraPluginEffects {
            launchEffect(eff, send: send)
        }
    }

    private func launchEffect(_ eff: Effect<Action>, send: @escaping Send<Action>) {
        if let children = eff.mergedChildren {
            for child in children {
                launchEffect(child, send: send)
            }
            return
        }
        if case .cancel(let key) = eff.cancellation {
            cancelCancellable(id: key)
            return
        }
        // `send` is synchronous on the MainActor, so all static scopes in the
        // subtree are registered before the completion hop below can possibly run.
        let id = UUID()
        let handleOrder = takeRegistrationOrder()
        var emptyScopes: [UUID: ActiveScope] = [:]
        var reports: [@MainActor @Sendable () -> Void] = []
        // Build the pre-registered scope tree before spawning the task so its
        // `cancelInFlight` sweeps and nested `.cancel(id:)` happen synchronously in dispatch order.
        let declaredNode = preRegisterScopes(
            for: eff,
            enclosing: [],
            scopes: &emptyScopes,
            reports: &reports,
            send: send
        )
        let rootScope = declaredNode?.rootScope
        let context = EffectContext(
            registrar: self,
            taskID: id,
            rootScopeToken: rootScope?.token,
            enclosingScopes: rootScope.map { [$0.token] } ?? []
        )
        let task = ScopeCancellation.$isDeliveringReport.withValue(false) {
            Task { @concurrent [weak self, declaredNode] in
                await EffectContext.$current.withValue(context) {
                    do {
                        try await eff.run(send, declaredNode: declaredNode)
                    } catch is CancellationError {
                        // Expected on teardown / cancelEffects() / cancel(id:) — not an error.
                    } catch {
                        effectLogger.error("Unhandled effect error: \(String(describing: error))")
                    }
                }
                await self?.effectFinished(id)
            }
        }
        let handle = EffectHandle(task: task, registrationOrder: handleOrder, scopes: emptyScopes)
        if let rootScope {
            rootScope.scope.cancellation.attach(task)
        }
        effectTasks[id] = handle
        dispatchReports(reports)
    }

    private func preRegisterScopes(
        for eff: Effect<Action>,
        enclosing: Set<UUID>,
        scopes: inout [UUID: ActiveScope],
        reports: inout [@MainActor @Sendable () -> Void],
        send: @escaping Send<Action>
    ) -> DeclaredScopeNode? {
        guard enclosing.allSatisfy({ scopes[$0]?.cancellation.isCancelled == false }) else {
            return nil
        }
        switch eff.kind {
        case .single(_, let cancellation, let onCancel):
            switch cancellation {
            case .cancel(let key):
                reports.append(contentsOf: cancelScopes(reporting: true) { scope, _ in scope.id == key })
                reports.append(
                    contentsOf: cancelLocalScopes(
                        for: key,
                        reporting: true,
                        sparing: [],
                        localScopes: &scopes
                    )
                )
                return .preCancelled
            case .scope(let key, let cancelInFlight):
                if cancelInFlight {
                    cancelInFlightMatches(for: key, sparing: enclosing, localScopes: &scopes)
                }
                let token = UUID()
                let scope = Effect<Action>.makeActiveScope(
                    id: key,
                    onCancel: onCancel,
                    send: send,
                    enclosedBy: enclosing,
                    registrationOrder: takeRegistrationOrder()
                )
                scopes[token] = scope
                return .single(token: token, scope: scope)
            case nil:
                return nil
            }

        case .scoped(let inner, let key, let cancelInFlight, let onCancel):
            if cancelInFlight {
                cancelInFlightMatches(for: key, sparing: enclosing, localScopes: &scopes)
            }
            let token = UUID()
            let scope = Effect<Action>.makeActiveScope(
                id: key,
                onCancel: onCancel,
                send: send,
                enclosedBy: enclosing,
                registrationOrder: takeRegistrationOrder()
            )
            scopes[token] = scope
            var nextEnclosing = enclosing
            nextEnclosing.insert(token)
            let childNode = preRegisterScopes(
                for: inner,
                enclosing: nextEnclosing,
                scopes: &scopes,
                reports: &reports,
                send: send
            )
            return .scoped(token: token, scope: scope, child: childNode)

        case .merged(let children):
            var nodes: [DeclaredScopeNode?] = []
            nodes.reserveCapacity(children.count)
            for child in children {
                nodes.append(
                    preRegisterScopes(
                        for: child,
                        enclosing: enclosing,
                        scopes: &scopes,
                        reports: &reports,
                        send: send
                    )
                )
            }
            return .merged(nodes)

        case .concatenated(let children):
            guard let first = children.first else { return nil }
            guard
                let firstNode = preRegisterScopes(
                    for: first,
                    enclosing: enclosing,
                    scopes: &scopes,
                    reports: &reports,
                    send: send
                )
            else { return nil }
            return .concatenatedFirst(firstNode)
        }
    }

    private func cancelInFlightMatches(
        for key: AnyHashableSendable,
        sparing: Set<UUID>,
        localScopes: inout [UUID: ActiveScope]
    ) {
        cancelScopes(reporting: false) { scope, token in
            scope.id == key && !sparing.contains(token)
        }
        _ = cancelLocalScopes(for: key, reporting: false, sparing: sparing, localScopes: &localScopes)
    }

    @discardableResult
    private func cancelLocalScopes(
        for key: AnyHashableSendable,
        reporting: Bool,
        sparing: Set<UUID>,
        localScopes: inout [UUID: ActiveScope]
    ) -> [@MainActor @Sendable () -> Void] {
        let matched = Set(localScopes.filter { $0.value.id == key && !sparing.contains($0.key) }.keys)
        guard !matched.isEmpty else { return [] }
        let cancelled =
            localScopes
            .filter { matched.contains($0.key) || !$0.value.enclosingScopes.isDisjoint(with: matched) }
            .map(\.value)
            .sorted {
                ($0.enclosingScopes.count, $0.registrationOrder)
                    < ($1.enclosingScopes.count, $1.registrationOrder)
            }
        var reports: [@MainActor @Sendable () -> Void] = []
        for scope in cancelled {
            if let cancel = scope.cancellation.prepareCancellation() {
                if reporting, let report = scope.onCancel {
                    reports.append(report)
                }
                cancel()
            }
        }
        return reports
    }

    private func effectFinished(_ id: UUID) {
        effectTasks.removeValue(forKey: id)
        cancellingTasks.remove(id)
        resumeIdleWaitersIfNeeded()
    }

    /// Cancels all in-flight effects and tears down plugin workers.
    ///
    /// Streaming effects (`for await …`) end at their next suspension point.
    /// Called automatically when the store deinitializes; call it directly to
    /// tear down long-lived effects earlier (for example on scene teardown).
    ///
    /// Each running `cancellable(id:onCancel:_:)` scope's `onCancel` action is
    /// dispatched afterwards, as for ``Effect/cancel(id:)``.
    public func cancelEffects() {
        let reports = cancelScopes(reporting: true) { _, _ in true }
        for (id, handle) in effectTasks {
            cancellingTasks.insert(id)
            handle.task.cancel()
        }
        effectTasks.removeAll()
        for plugin in plugins { plugin.cancel() }
        dispatchReports(reports)
        resumeIdleWaitersIfNeeded()
    }

    /// Cancels every in-flight effect tagged with `id` via
    /// ``Effect/cancellable(id:cancelInFlight:onCancel:_:)``.
    ///
    /// Safe to call from view or scene lifecycle code (e.g. `.onDisappear`);
    /// ids with nothing running are ignored. To cancel from *inside* a reducer,
    /// return the ``Effect/cancel(id:)`` effect instead.
    ///
    /// A cancelled keyed effect's own sends are dropped, including one from a
    /// `catch` block, so it can't clear an in-flight flag itself. Give it an
    /// `onCancel:` action, which this dispatches before returning.
    public func cancel(id: some Hashable & Sendable) {
        cancelCancellable(id: AnyHashableSendable(id))
    }

    deinit {
        for handle in effectTasks.values { handle.task.cancel() }
        for task in idleTimeoutTasks.values { task.cancel() }
        let waiters = Array(idleWaiters.values)
        for waiter in waiters {
            waiter.resume(returning: false)
        }
        // Take the store's steps out of the Edit menu and cancel plugin tasks.
        // `UndoManager` belongs to the main thread; plugin cancellation hops to
        // `@MainActor` if a store is released on a background thread.
        let undoPlugin = self.undoPlugin
        let plugins = self.plugins
        let stepRegistrations = self.stepRegistrations
        if Thread.isMainThread {
            let manager = undoManager
            MainActor.assumeIsolated {
                for plugin in plugins { plugin.cancel() }
                for registrations in stepRegistrations.values {
                    for registration in registrations {
                        registration.isCancelled = true
                    }
                }
                for target in undoPlugin?.activeTargets ?? [] {
                    Self.removeRegisteredActions(
                        for: target,
                        registrations: stepRegistrations[ObjectIdentifier(target)],
                        fallbackManager: manager
                    )
                }
            }
        } else {
            let undoBox = WeakUndoManagerBox(manager: undoManager)
            Task { @MainActor in
                for plugin in plugins { plugin.cancel() }
                for registrations in stepRegistrations.values {
                    for registration in registrations {
                        registration.isCancelled = true
                    }
                }
                for target in undoPlugin?.activeTargets ?? [] {
                    Self.removeRegisteredActions(
                        for: target,
                        registrations: stepRegistrations[ObjectIdentifier(target)],
                        fallbackManager: undoBox.manager
                    )
                }
            }
        }
    }

    // MARK: - Undo / Redo

    /// Restores the previous state from the undo stack — or, with an
    /// ``undoManager`` attached, performs the window's Undo.
    ///
    /// A direct call — an in-app Undo button, or a menu command that calls
    /// this — is routed through an attached platform manager, so the Edit
    /// menu, shake-to-undo, and the button all walk one history. That history
    /// is the manager's, not just the store's: if a text field or a SwiftData
    /// context sharing the manager registered the most recent step, that step
    /// is what this undoes, and the store is left as it is. `canUndo` still
    /// describes only the store's own history; enable a button that should
    /// match the Edit menu from the manager's `canUndo` instead.
    public func undo() {
        if isDispatching {
            pendingWork.append(.platform { [weak self] in self?.undo() })
            return
        }
        if let undoManager,
            routesThroughUndoManager(undoManager, canStep: undoManager.canUndo)
        {
            undoManager.undo()
            return
        }
        perform {
            guard let undoPlugin = self.undoPlugin else { return }
            let isPlatformUndoing = self.undoManager?.isUndoing == true
            let freshTarget: UndoPlugin<State, Action>.UndoStepTarget? = isPlatformUndoing ? .init() : nil
            guard
                let step = undoPlugin.undoStep(
                    current: self.state,
                    preferredTarget: freshTarget
                )
            else { return }
            if let orphaned = step.orphanedTarget {
                self.removePlatformActions(for: [orphaned])
            }
            if !isPlatformUndoing {
                self.removePlatformActions(for: [step.target])
            }
            self.applyRestored(step.state)
            // Only an undo the manager is running files the inverse on its redo
            // stack. Registered from anywhere else it becomes a new *undo*, and
            // the next system Undo would redo what the user just undid.
            if isPlatformUndoing, let manager = self.undoManager, manager.isUndoing {
                let target = step.target
                self.registerPlatformStep(target: target, on: manager) { store, redoManager in
                    store.performPlatformRedo(target: target, from: redoManager)
                }
            }
        }
    }

    /// Re-applies a previously undone state from the redo stack — or, with an
    /// ``undoManager`` attached, performs the window's Redo.
    ///
    /// Routed through an attached ``undoManager`` exactly as ``undo()`` is,
    /// with the same one-history contract.
    public func redo() {
        if isDispatching {
            pendingWork.append(.platform { [weak self] in self?.redo() })
            return
        }
        if let undoManager,
            routesThroughUndoManager(undoManager, canStep: undoManager.canRedo)
        {
            undoManager.redo()
            return
        }
        perform {
            guard let undoPlugin = self.undoPlugin else { return }
            let isPlatformRedoing = self.undoManager?.isRedoing == true
            let freshTarget: UndoPlugin<State, Action>.UndoStepTarget? = isPlatformRedoing ? .init() : nil
            guard
                let step = undoPlugin.redoStep(
                    current: self.state,
                    preferredTarget: freshTarget
                )
            else { return }
            if let evicted = step.evicted {
                self.removePlatformActions(for: [evicted])
            }
            if let orphaned = step.orphanedTarget {
                self.removePlatformActions(for: [orphaned])
            }
            if !isPlatformRedoing {
                self.removePlatformActions(for: [step.target])
            }
            self.applyRestored(step.state)
            if isPlatformRedoing, let manager = self.undoManager, manager.isRedoing {
                let target = step.target
                self.registerPlatformStep(target: target, on: manager) { store, undoManager in
                    store.performPlatformUndo(target: target, from: undoManager)
                }
            }
        }
    }

    /// Clears all recorded undo and redo history on the undo controller
    /// and removes this store's steps from each originating ``undoManager``.
    public func clearUndoHistory() {
        perform {
            let targets = self.undoPlugin?.activeTargets ?? []
            self.undoPlugin?.clear()
            self.removePlatformActions(for: targets)
            for entry in self.pendingEagerInverses {
                entry.isInvalidated = true
                self.cancelAndRemoveActions(for: entry.target, on: entry.managerBox.manager)
            }
            self.pendingEagerInverses.removeAll()
            self.syncUndoState()
        }
    }

    private enum InverseRegistration {
        case none
        case registerNow
        case alreadyRegistered(PendingEagerInverse)
    }

    private func effectiveUndoRedoCounts() -> (undo: Int, redo: Int) {
        guard let undoPlugin else { return (0, 0) }
        var undo = undoPlugin.undoCount
        var redo = undoPlugin.redoCount
        for entry in pendingEagerInverses {
            switch entry.kind {
            case .redo:
                undo -= 1
                if !entry.isInvalidated { redo += 1 }
            case .undo:
                redo -= 1
                if !entry.isInvalidated { undo += 1 }
            }
        }
        return (undo, redo)
    }

    private func performPlatformUndo(
        target: UndoPlugin<State, Action>.UndoStepTarget,
        from originatingManager: UndoManager?
    ) {
        if !isDispatching {
            let inverse: InverseRegistration = originatingManager?.isUndoing == true ? .registerNow : .none
            perform {
                self.applyPlatformUndoStep(target: target, from: originatingManager, inverse: inverse)
            }
            return
        }
        let counts = effectiveUndoRedoCounts()
        var registeredToken: PendingEagerInverse?
        if let originatingManager, originatingManager.isUndoing, counts.undo > 0 {
            if let matchingUndo = pendingEagerInverses.first(where: { entry in
                entry.kind == .undo
                    && !entry.isConsumedByPlatform
                    && !entry.isInvalidated
                    && entry.target === target
                    && entry.managerBox.manager === originatingManager
            }) {
                matchingUndo.isConsumedByPlatform = true
            }
            registerPlatformStep(target: target, on: originatingManager) { store, redoManager in
                store.performPlatformRedo(target: target, from: redoManager)
            }
            let token = PendingEagerInverse(kind: .redo, target: target, manager: originatingManager)
            pendingEagerInverses.append(token)
            registeredToken = token
        }
        pendingWork.append(
            .inline { [weak self, weak originatingManager] in
                guard let self else { return }
                let inverse: InverseRegistration =
                    if let registeredToken {
                        .alreadyRegistered(registeredToken)
                    } else if originatingManager?.isUndoing == true {
                        .registerNow
                    } else {
                        .none
                    }
                self.applyPlatformUndoStep(target: target, from: originatingManager, inverse: inverse)
            })
    }

    private func performPlatformRedo(
        target: UndoPlugin<State, Action>.UndoStepTarget,
        from originatingManager: UndoManager?
    ) {
        if !isDispatching {
            let inverse: InverseRegistration = originatingManager?.isRedoing == true ? .registerNow : .none
            perform {
                self.applyPlatformRedoStep(target: target, from: originatingManager, inverse: inverse)
            }
            return
        }
        let counts = effectiveUndoRedoCounts()
        var registeredToken: PendingEagerInverse?
        if let originatingManager, originatingManager.isRedoing, counts.redo > 0 {
            if let matchingRedo = pendingEagerInverses.first(where: { entry in
                entry.kind == .redo
                    && !entry.isConsumedByPlatform
                    && !entry.isInvalidated
                    && entry.target === target
                    && entry.managerBox.manager === originatingManager
            }) {
                matchingRedo.isConsumedByPlatform = true
            }
            registerPlatformStep(target: target, on: originatingManager) { store, undoManager in
                store.performPlatformUndo(target: target, from: undoManager)
            }
            let token = PendingEagerInverse(kind: .undo, target: target, manager: originatingManager)
            pendingEagerInverses.append(token)
            registeredToken = token
        }
        pendingWork.append(
            .inline { [weak self, weak originatingManager] in
                guard let self else { return }
                let inverse: InverseRegistration =
                    if let registeredToken {
                        .alreadyRegistered(registeredToken)
                    } else if originatingManager?.isRedoing == true {
                        .registerNow
                    } else {
                        .none
                    }
                self.applyPlatformRedoStep(target: target, from: originatingManager, inverse: inverse)
            })
    }

    private func applyPlatformUndoStep(
        target: UndoPlugin<State, Action>.UndoStepTarget,
        from originatingManager: UndoManager?,
        inverse: InverseRegistration
    ) {
        let shouldRecordRedo: Bool
        let dropInverseTarget: Bool
        switch inverse {
        case .alreadyRegistered(let token):
            pendingEagerInverses.removeAll { $0 === token }
            shouldRecordRedo = !token.isInvalidated
            dropInverseTarget = token.isInvalidated
        case .none:
            shouldRecordRedo = true
            dropInverseTarget = true
        case .registerNow:
            shouldRecordRedo = true
            dropInverseTarget = false
        }
        guard let undoPlugin = self.undoPlugin,
            let step = undoPlugin.undoStep(
                current: self.state,
                preferredTarget: target,
                recordRedo: shouldRecordRedo
            )
        else {
            if case .alreadyRegistered = inverse {
                cancelAndRemoveActions(for: target, on: originatingManager)
            }
            return
        }
        if let orphaned = step.orphanedTarget {
            removePlatformActions(for: [orphaned])
        }
        cancelAndRemoveActions(for: step.target, excluding: originatingManager)
        if dropInverseTarget {
            cancelRegistrations(for: step.target, on: originatingManager)
            if step.target !== target {
                cancelRegistrations(for: target, on: originatingManager)
            }
        }
        applyRestored(step.state)
        if case .registerNow = inverse, let originatingManager {
            let stepTarget = step.target
            registerPlatformStep(target: stepTarget, on: originatingManager) { store, redoManager in
                store.performPlatformRedo(target: stepTarget, from: redoManager)
            }
        }
    }

    private func applyPlatformRedoStep(
        target: UndoPlugin<State, Action>.UndoStepTarget,
        from originatingManager: UndoManager?,
        inverse: InverseRegistration
    ) {
        let shouldRecordUndo: Bool
        let dropInverseTarget: Bool
        switch inverse {
        case .alreadyRegistered(let token):
            pendingEagerInverses.removeAll { $0 === token }
            shouldRecordUndo = !token.isInvalidated
            dropInverseTarget = token.isInvalidated
        case .none:
            shouldRecordUndo = true
            dropInverseTarget = true
        case .registerNow:
            shouldRecordUndo = true
            dropInverseTarget = false
        }
        guard let undoPlugin = self.undoPlugin,
            let step = undoPlugin.redoStep(
                current: self.state,
                preferredTarget: target,
                recordUndo: shouldRecordUndo
            )
        else {
            if case .alreadyRegistered = inverse {
                cancelAndRemoveActions(for: target, on: originatingManager)
            }
            return
        }
        if let orphaned = step.orphanedTarget {
            removePlatformActions(for: [orphaned])
        }
        if let evicted = step.evicted {
            removePlatformActions(for: [evicted])
        }
        cancelAndRemoveActions(for: step.target, excluding: originatingManager)
        if dropInverseTarget {
            cancelRegistrations(for: step.target, on: originatingManager)
            if step.target !== target {
                cancelRegistrations(for: target, on: originatingManager)
            }
        }
        applyRestored(step.state)
        if case .registerNow = inverse, let originatingManager {
            let stepTarget = step.target
            registerPlatformStep(target: stepTarget, on: originatingManager) { store, undoManager in
                store.performPlatformUndo(target: stepTarget, from: undoManager)
            }
        }
    }

    private func pruneRegistrations(for id: ObjectIdentifier) {
        guard var list = stepRegistrations[id] else { return }
        list.removeAll { $0.isCancelled || $0.manager == nil }
        if list.isEmpty {
            stepRegistrations.removeValue(forKey: id)
        } else {
            stepRegistrations[id] = list
        }
    }

    private func removeRegistration(
        _ registration: StepRegistration,
        for target: UndoPlugin<State, Action>.UndoStepTarget
    ) {
        registration.isCancelled = true
        pruneRegistrations(for: ObjectIdentifier(target))
    }

    private func cancelRegistrations(
        for target: UndoPlugin<State, Action>.UndoStepTarget,
        on manager: UndoManager?
    ) {
        let id = ObjectIdentifier(target)
        guard let list = stepRegistrations[id] else { return }
        for entry in list where entry.manager == nil || entry.manager === manager {
            entry.isCancelled = true
        }
        pruneRegistrations(for: id)
    }

    private func cancelAndRemoveActions(
        for target: UndoPlugin<State, Action>.UndoStepTarget,
        on manager: UndoManager?
    ) {
        cancelRegistrations(for: target, on: manager)
        Self.removeActions(withTarget: target, from: manager)
    }

    private func cancelAndRemoveActions(
        for target: UndoPlugin<State, Action>.UndoStepTarget,
        excluding excludedManager: UndoManager?
    ) {
        let id = ObjectIdentifier(target)
        guard let list = stepRegistrations[id] else { return }
        var seenIDs = Set<ObjectIdentifier>()
        var owners: [UndoManager] = []
        for entry in list where entry.manager !== excludedManager {
            entry.isCancelled = true
            if let owner = entry.manager, seenIDs.insert(ObjectIdentifier(owner)).inserted {
                owners.append(owner)
            }
        }
        pruneRegistrations(for: id)
        for owner in owners {
            Self.removeActions(withTarget: target, from: owner)
        }
    }

    private static func removeRegisteredActions(
        for target: UndoPlugin<State, Action>.UndoStepTarget,
        registrations: [StepRegistration]?,
        fallbackManager: UndoManager?
    ) {
        if let registrations, !registrations.isEmpty {
            var seenIDs = Set<ObjectIdentifier>()
            for registration in registrations {
                guard let owner = registration.manager,
                    seenIDs.insert(ObjectIdentifier(owner)).inserted
                else { continue }
                removeActions(withTarget: target, from: owner)
            }
        } else {
            removeActions(withTarget: target, from: fallbackManager)
        }
    }

    private func removePlatformActions(for targets: [UndoPlugin<State, Action>.UndoStepTarget]) {
        for target in targets {
            for entry in pendingEagerInverses where entry.target === target {
                entry.isInvalidated = true
            }
            pendingEagerInverses.removeAll { $0.target === target }
            let id = ObjectIdentifier(target)
            if let registrations = stepRegistrations.removeValue(forKey: id), !registrations.isEmpty {
                for registration in registrations {
                    registration.isCancelled = true
                }
                Self.removeRegisteredActions(
                    for: target,
                    registrations: registrations,
                    fallbackManager: nil
                )
            } else {
                Self.removeActions(withTarget: target, from: undoManager)
            }
        }
    }

    private static func removeActions(
        withTarget target: UndoPlugin<State, Action>.UndoStepTarget,
        from manager: UndoManager?
    ) {
        guard let manager else { return }
        guard manager.isUndoing || manager.isRedoing, manager.groupingLevel > 0 else {
            manager.removeAllActions(withTarget: target)
            return
        }
        let managerBox = WeakUndoManagerBox(manager: manager)
        let observerBox = DeferredUndoRemovalObserver()
        let name: Notification.Name = manager.isUndoing ? .NSUndoManagerDidUndoChange : .NSUndoManagerDidRedoChange
        let token = NotificationCenter.default.addObserver(
            forName: name,
            object: manager,
            queue: nil
        ) { _ in
            observerBox.removeObserver()
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    managerBox.manager?.removeAllActions(withTarget: target)
                }
            } else {
                Task { @MainActor in
                    managerBox.manager?.removeAllActions(withTarget: target)
                }
            }
        }
        observerBox.install(token)
    }

    package func bindEnvironmentUndoManager(_ manager: UndoManager?, token: UUID) {
        environmentUndoBinders.removeAll { $0.token == token || $0.box.manager == nil }
        if let manager {
            environmentUndoBinders.append((token: token, box: WeakUndoManagerBox(manager: manager)))
            undoManager = manager
            activeEnvironmentUndoManager = manager
        } else if let surviving = environmentUndoBinders.last?.box.manager {
            if undoManager == nil || undoManager === activeEnvironmentUndoManager {
                undoManager = surviving
            }
            activeEnvironmentUndoManager = surviving
        } else {
            if undoManager === activeEnvironmentUndoManager {
                undoManager = nil
            }
            activeEnvironmentUndoManager = nil
        }
    }

    package func unbindEnvironmentUndoManager(token: UUID) {
        environmentUndoBinders.removeAll { $0.token == token || $0.box.manager == nil }
        if let surviving = environmentUndoBinders.last?.box.manager {
            if undoManager == nil || undoManager === activeEnvironmentUndoManager {
                undoManager = surviving
            }
            activeEnvironmentUndoManager = surviving
        } else {
            if undoManager === activeEnvironmentUndoManager {
                undoManager = nil
            }
            activeEnvironmentUndoManager = nil
        }
    }

    /// Registers `step` on the platform manager against a per-step `target` token
    /// so evicted steps can be pruned individually and lingering closures never
    /// keep `State` or `Store` alive.
    private func registerPlatformStep(
        target: UndoPlugin<State, Action>.UndoStepTarget,
        actionName: String? = nil,
        on explicitManager: UndoManager? = nil,
        _ step: @escaping @MainActor (Store, UndoManager?) -> Void
    ) {
        let manager = explicitManager ?? self.undoManager
        guard let manager else { return }
        if !manager.isUndoing && !manager.isRedoing {
            for entry in pendingEagerInverses
            where entry.kind == .redo
                && !entry.isConsumedByPlatform
                && (entry.managerBox.manager == nil || entry.managerBox.manager === manager)
            {
                entry.isInvalidated = true
                cancelRegistrations(for: entry.target, on: manager)
            }
            pendingEagerInverses.removeAll { $0.isInvalidated }
        }
        let id = ObjectIdentifier(target)
        pruneRegistrations(for: id)
        let registration = StepRegistration(manager: manager)
        stepRegistrations[id, default: []].append(registration)
        manager.registerUndo(withTarget: target) { [weak self, weak manager] _ in
            withExtendedLifetime(target) {
                guard !registration.isCancelled, let self else { return }
                self.removeRegistration(registration, for: target)
                step(self, manager)
            }
        }
        if let actionName {
            manager.setActionName(actionName)
        }
    }

    /// Whether a direct ``undo()`` / ``redo()`` should drive the platform
    /// manager instead of the plugin: the manager then calls back into the
    /// store with `isUndoing` / `isRedoing` set, which is the only way the
    /// inverse lands on the right stack.
    ///
    /// Falls back to stepping the plugin alone, registering nothing, when the
    /// store or the manager has no step to take (the manager was attached
    /// after the edits, say), when
    /// the call is the manager's own callback, and when
    /// a group other than the current event's is open — `UndoManager` raises
    /// if asked to undo inside one.
    private func routesThroughUndoManager(_ undoManager: UndoManager, canStep: Bool) -> Bool {
        guard canStep, !undoManager.isUndoing, !undoManager.isRedoing else { return false }
        return undoManager.groupingLevel == 0 || (undoManager.groupsByEvent && undoManager.groupingLevel == 1)
    }

    private func applyRestored(_ restored: State) {
        self.state = restored
        State.apply(restored, to: observer)
        syncUndoState()
    }

    private func syncUndoState() {
        canUndo = undoPlugin?.canUndo ?? false
        canRedo = undoPlugin?.canRedo ?? false
    }

    // MARK: - Shutdown

    /// Flushes all registered plugins, optionally giving up once `timeout` elapses.
    ///
    /// Pass a `timeout` on shutdown paths (`scenePhase == .background`,
    /// `applicationWillTerminate`) so a hung service cannot stall indefinitely.
    ///
    /// - Parameter timeout: Maximum time to wait for plugins to finish flushing,
    ///   or `nil` to wait unconditionally.
    /// - Returns: `true` if all plugins finished flushing, or `false` if
    ///   `timeout` elapsed, `timeout` was non-positive, or the task was cancelled.
    @discardableResult
    public func flush(timeout: Duration? = nil) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard let timeout else {
            for plugin in plugins {
                if Task.isCancelled { return false }
                await plugin.flush()
            }
            return !Task.isCancelled
        }
        guard timeout > .zero else { return false }
        let clampedTimeout = min(timeout, .seconds(31_536_000))
        let plugins = self.plugins
        let (winner, finishLine) = AsyncStream<Bool>.makeStream()
        let flushTask = Task { @MainActor in
            for plugin in plugins {
                if Task.isCancelled { return }
                await plugin.flush()
            }
            if !Task.isCancelled {
                finishLine.yield(true)
            }
        }
        let timerTask = Task { @concurrent in
            try await Task.sleep(for: clampedTimeout)
            finishLine.yield(false)
        }
        defer {
            flushTask.cancel()
            timerTask.cancel()
            finishLine.finish()
        }
        let completed = await withTaskCancellationHandler {
            var signals = winner.makeAsyncIterator()
            return await signals.next() ?? false
        } onCancel: {
            flushTask.cancel()
            timerTask.cancel()
            finishLine.finish()
        }
        return completed && !Task.isCancelled
    }

    // MARK: - Effect Waiting

    /// Waits until all in-flight effects complete, returning `true` when idle or
    /// `false` if `timeout` elapsed first.
    @discardableResult
    package func waitForEffects(timeout: Duration? = nil) async throws -> Bool {
        try Task.checkCancellation()
        if isIdle { return true }
        if let timeout, timeout <= .zero { return false }
        let id = UUID()
        let becameIdle = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, !isIdle else {
                    continuation.resume(returning: isIdle)
                    return
                }
                idleWaiters[id] = continuation
                if let timeout {
                    let clampedTimeout = min(timeout, .seconds(31_536_000))
                    idleTimeoutTasks[id] = Task { @MainActor [weak self] in
                        do {
                            try await Task.sleep(for: clampedTimeout)
                            self?.resumeIdleWaiter(id, becameIdle: false)
                        } catch {
                            // Cancelled when effects completed early.
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeIdleWaiter(id, becameIdle: false)
            }
        }
        try Task.checkCancellation()
        return becameIdle
    }

    private func resumeIdleWaitersIfNeeded() {
        guard isIdle else { return }
        for task in idleTimeoutTasks.values { task.cancel() }
        idleTimeoutTasks.removeAll()
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume(returning: true)
        }
    }

    private func resumeIdleWaiter(_ id: UUID, becameIdle: Bool) {
        idleTimeoutTasks.removeValue(forKey: id)?.cancel()
        guard let waiter = idleWaiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: becameIdle)
    }
}

/// Weak wrapper carrying `UndoManager` across `Store.deinit`'s off-main-thread
/// teardown hop to `@MainActor`.
private struct WeakUndoManagerBox: @unchecked Sendable {
    weak var manager: UndoManager?
}

/// Per-registration cancellation flag so stale closures still queued inside an
/// open `NSUndoManager` group become immediate no-ops while target removal is
/// deferred until the group closes.
private final class StepRegistration: @unchecked Sendable {
    weak var manager: UndoManager?
    var isCancelled = false

    init(manager: UndoManager) {
        self.manager = manager
    }
}

/// Holds a one-shot `NotificationCenter` observer token for deferred target
/// removal after `NSUndoManager` finishes an active undo/redo group.
private final class DeferredUndoRemovalObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var token: (any NSObjectProtocol)?

    func install(_ token: any NSObjectProtocol) {
        lock.withLock { self.token = token }
    }

    func removeObserver() {
        let token = lock.withLock { () -> (any NSObjectProtocol)? in
            let current = self.token
            self.token = nil
            return current
        }
        if let token {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

// MARK: - Effect Cancellation Registry

/// Only active scopes are retained. UUID tokens distinguish nested same-key scopes.
private struct EffectHandle {
    let task: Task<Void, Never>
    let registrationOrder: UInt64
    var scopes: [UUID: ActiveScope] = [:]
}

extension Store: EffectCancellationRegistrar {
    func syncDispatch() {}

    func register(_ scope: ActiveScope, token: UUID, in taskID: UUID, cancelInFlight: Bool, sparing: Set<UUID>) {
        guard !Task.isCancelled,
            let handle = effectTasks[taskID],
            !handle.task.isCancelled,
            sparing.allSatisfy({ handle.scopes[$0]?.cancellation.isCancelled == false })
        else {
            scope.cancellation.prepareCancellation()?()
            return
        }
        if cancelInFlight {
            // Concurrent same-id scopes in this effect are replaced like any
            // other; only the scopes enclosing the new one are spared.
            cancelScopes(reporting: false) { $0.id == scope.id && !sparing.contains($1) }
        }
        var registeredScope = scope
        registeredScope.registrationOrder = takeRegistrationOrder()
        effectTasks[taskID]?.scopes[token] = registeredScope
    }

    func unregister(_ taskID: UUID, scope: UUID) {
        effectTasks[taskID]?.scopes.removeValue(forKey: scope)
    }

    func cancelCancellable(id: AnyHashableSendable) {
        dispatchReports(cancelScopes(reporting: true) { scope, _ in scope.id == id })
    }

    func cancelCancellable(id: AnyHashableSendable, in taskID: UUID, enclosing: Set<UUID>) -> Bool {
        guard !Task.isCancelled,
            let handle = effectTasks[taskID],
            !handle.task.isCancelled,
            enclosing.allSatisfy({ handle.scopes[$0]?.cancellation.isCancelled == false })
        else {
            return false
        }
        cancelCancellable(id: id)
        return true
    }

    /// Cancels every registered scope matching `predicate`, and every scope
    /// nested in one, and returns the `onCancel` reports of those it newly
    /// cancelled when `reporting` — outermost first.
    ///
    /// Nested scopes are cancelled here explicitly, not left to their host
    /// task's cancellation reaching them: that way each reports its own
    /// `onCancel`, whether or not an enclosing scope has one.
    ///
    /// A `cancelInFlight` replacement passes `false`: the action that started
    /// the replacement is already handling the state the report would reset.
    @discardableResult
    private func cancelScopes(
        reporting: Bool,
        where predicate: (ActiveScope, UUID) -> Bool
    ) -> [@MainActor @Sendable () -> Void] {
        var reports: [@MainActor @Sendable () -> Void] = []
        var cancellations: [@Sendable () -> Void] = []
        for handle in effectTasks.values.sorted(by: { $0.registrationOrder < $1.registrationOrder }) {
            let matched = Set(handle.scopes.filter { predicate($0.value, $0.key) }.keys)
            guard !matched.isEmpty else { continue }
            let cancelled = handle.scopes
                .filter { matched.contains($0.key) || !$0.value.enclosingScopes.isDisjoint(with: matched) }
                .map(\.value)
                .sorted {
                    ($0.enclosingScopes.count, $0.registrationOrder)
                        < ($1.enclosingScopes.count, $1.registrationOrder)
                }
            for scope in cancelled {
                guard let cancel = scope.cancellation.prepareCancellation() else { continue }
                cancellations.append(cancel)
                if reporting, let report = scope.onCancel { reports.append(report) }
            }
        }
        // Task cancellation can synchronously invoke handlers and finish other
        // scopes. Claim every affected report before allowing that work to run.
        for cancel in cancellations { cancel() }
        return reports
    }

    /// Dispatches `onCancel` reports once every cancellation is in place, so an
    /// action a report triggers can't have its own effects swept up by it.
    private func dispatchReports(_ reports: [@MainActor @Sendable () -> Void]) {
        guard !reports.isEmpty else { return }
        perform {
            // A nested scope reports through its enclosing scopes' guards,
            // which were just flagged along with it.
            ScopeCancellation.$isDeliveringReport.withValue(true) {
                for report in reports {
                    self.isAcceptingCancelReport = true
                    defer { self.isAcceptingCancelReport = false }
                    report()
                }
            }
        }
    }
}
