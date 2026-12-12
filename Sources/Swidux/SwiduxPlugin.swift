//
//  SwiduxPlugin.swift
//  Swidux
//
//  Unified extension point for the dispatch cycle.
//

/// A plugin that participates in the Swidux dispatch cycle.
///
/// Plugins extend the store's `send()` method with lifecycle hooks and
/// optional action handling. All methods have default no-op implementations;
/// each plugin overrides only what it needs.
///
/// ## Lifecycle
///
/// ```
/// undoPlugin.record(state:action:)    // undo snapshots first
/// plugins.willReduce(state:action:)   // pre-reduce observation
/// appReducer.reduce(state:action:...) // core business logic
/// plugins.reduce(state:action:)       // plugin action handling
/// plugins.afterReduce(state:action:)  // post-reduce state synchronization
/// plugins.didReduce(before:after:action:) // read-only post-commit observation
/// ```
///
/// ## Built-in Plugins
///
/// - ``LoggingPlugin``: Action logging via `willReduce` and state-diff logging via `didReduce`.
///
/// ## Creating a Plugin
///
/// ```swift
/// struct AuditLoggingPlugin<State, Action: Sendable>: SwiduxPlugin {
///     func didReduce(before: State, after: State, action: Action) {
///         // log every dispatched action and final state
///     }
/// }
/// ```
@MainActor
public protocol SwiduxPlugin<State, Action>: Sendable {
    associatedtype State
    associatedtype Action: Sendable

    /// Normalizes or hydrates plugin-owned state once during `Store.init`
    /// before the initial ``SwiduxObservable/Observer`` is built.
    func prepare(state: inout State)

    /// Called before the app reducer runs.
    func willReduce(state: State, action: Action)

    /// Handle an action after the app reducer. Return an effect or `nil`.
    func reduce(state: inout State, action: Action) -> Effect<Action>?

    /// Called after all reducers run so domain plugins can synchronize derived
    /// slice fields into `state`.
    func afterReduce(state: inout State, action: Action)

    /// Called after all `afterReduce` mutations complete, with the pre-reduce
    /// and final post-reduce states.
    func didReduce(before: State, after: State, action: Action)

    /// Shutdown hook for flushing pending async work.
    func flush() async

    /// Tears down any plugin-owned background tasks or parked waiters when the
    /// owning store tears down or cancels all effects.
    func cancel()
}

extension SwiduxPlugin {
    /// No-op default implementation.
    public func prepare(state: inout State) {}
    /// No-op default implementation.
    public func willReduce(state: State, action: Action) {}
    /// No-op default implementation; returns `nil`.
    public func reduce(state: inout State, action: Action) -> Effect<Action>? { nil }
    /// No-op default implementation.
    public func afterReduce(state: inout State, action: Action) {}
    /// No-op default implementation.
    public func didReduce(before: State, after: State, action: Action) {}
    /// No-op default implementation.
    public func flush() async {}
    /// No-op default implementation.
    public func cancel() {}
}
