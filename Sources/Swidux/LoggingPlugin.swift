//
//  LoggingPlugin.swift
//  Swidux
//
//  Swidux plugin that logs dispatched actions and optional state diffs.
//

public import Foundation
import os

/// A built-in ``SwiduxPlugin`` that observes every dispatched action (and
/// optionally pre/post-reduce state diffs).
///
/// Action-mode logging runs in `willReduce`; diff-mode logging runs in
/// `didReduce` after all plugin `afterReduce` mutations commit, so the logged
/// `after` state always reflects the final committed state regardless of plugin
/// array order.
///
/// ```swift
/// let store = Store(
///     initialState: AppState(),
///     reducer: AppReducer(),
///     environment: environment,
///     undo: undoPlugin,
///     plugins: [LoggingPlugin(), ...]
/// )
/// ```
@MainActor
public final class LoggingPlugin<State, Action: Sendable>: SwiduxPlugin {
    private enum Sink {
        case action(@MainActor (Action) -> Void)
        case diff(@MainActor (Action, State, State) -> Void)
    }

    private let filter: (@MainActor (Action) -> Bool)?
    private let sink: Sink

    /// Creates a logging plugin that forwards matching actions to a custom sink.
    ///
    /// - Parameters:
    ///   - filter: Optional predicate selecting which actions to log. Defaults
    ///     to logging every action.
    ///   - log: Sink invoked in `willReduce` for each matching action.
    public init(
        filter: (@MainActor (Action) -> Bool)? = nil,
        log: @escaping @MainActor (Action) -> Void
    ) {
        self.filter = filter
        self.sink = .action(log)
    }

    /// Creates a logging plugin that writes action names to `os.Logger` at
    /// debug level.
    ///
    /// - Parameters:
    ///   - subsystem: Unified logging subsystem (defaults to the main bundle
    ///     identifier or `"swidux"`).
    ///   - category: Unified logging category (defaults to `"dispatch"`).
    ///   - filter: Optional predicate selecting which actions to log.
    public convenience init(
        subsystem: String = Bundle.main.bundleIdentifier ?? "swidux",
        category: String = "dispatch",
        filter: (@MainActor (Action) -> Bool)? = nil
    ) {
        let logger = Logger(subsystem: subsystem, category: category)
        self.init(filter: filter) { action in
            logger.debug("dispatch: \(String(describing: action), privacy: .private)")
        }
    }

    /// Creates a logging plugin that receives both pre-reduce and final
    /// post-reduce state snapshots for matching actions.
    ///
    /// - Parameters:
    ///   - filter: Optional predicate selecting which actions to log.
    ///   - logDiff: Sink invoked in `didReduce` with `(action, before, after)`.
    public init(
        filter: (@MainActor (Action) -> Bool)? = nil,
        logDiff: @escaping @MainActor (Action, State, State) -> Void
    ) {
        self.filter = filter
        self.sink = .diff(logDiff)
    }

    /// Logs matching actions before reduction when configured in action mode.
    public func willReduce(state: State, action: Action) {
        guard case .action(let log) = sink else { return }
        if filter?(action) ?? true {
            log(action)
        }
    }

    /// Emits `(action, before, after)` after all `afterReduce` mutations complete
    /// when configured in diff mode.
    public func didReduce(before: State, after: State, action: Action) {
        guard case .diff(let logDiff) = sink else { return }
        if filter?(action) ?? true {
            logDiff(action, before, after)
        }
    }
}
