//
//  LoggingPlugin.swift
//  Swidux
//
//  Swidux plugin that logs dispatched actions and optional state diffs.
//

import Foundation
import os

/// A built-in ``SwiduxPlugin`` that observes every dispatched action (and
/// optionally pre/post-reduce state diffs).
///
/// Register `LoggingPlugin` **before** ``UndoPlugin`` or other plugins so log
/// lines precede undo snapshots and reducer side effects.
///
/// ```swift
/// let plugins = PluginHost<AppState, AppAction>()
/// plugins.register(LoggingPlugin())
/// plugins.register(undoPlugin)
/// ```
@MainActor
public final class LoggingPlugin<State, Action>: SwiduxPlugin {
    private enum Sink {
        case action(@Sendable (Action) -> Void)
        case diff(@Sendable (Action, State, State) -> Void)
    }

    private let filter: (@Sendable (Action) -> Bool)?
    private let sink: Sink
    private var preReduceStates: [State?] = []

    /// Creates a logging plugin that forwards matching actions to a custom sink.
    ///
    /// - Parameters:
    ///   - filter: Optional predicate selecting which actions to log. Defaults
    ///     to logging every action.
    ///   - log: Sink invoked in `willReduce` for each matching action.
    public init(
        filter: (@Sendable (Action) -> Bool)? = nil,
        log: @escaping @Sendable (Action) -> Void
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
        filter: (@Sendable (Action) -> Bool)? = nil
    ) {
        let logger = Logger(subsystem: subsystem, category: category)
        self.init(filter: filter) { action in
            logger.debug("dispatch: \(String(describing: action), privacy: .private)")
        }
    }

    /// Creates a logging plugin that receives both pre-reduce and post-reduce
    /// state snapshots for matching actions.
    ///
    /// - Parameters:
    ///   - filter: Optional predicate selecting which actions to log.
    ///   - logDiff: Sink invoked in `afterReduce` with `(action, before, after)`.
    public init(
        filter: (@Sendable (Action) -> Bool)? = nil,
        logDiff: @escaping @Sendable (Action, State, State) -> Void
    ) {
        self.filter = filter
        self.sink = .diff(logDiff)
    }

    /// Logs the action (action mode) or snapshots `state` before reduction (diff mode).
    public func willReduce(state: State, action: Action) {
        let matches = filter?(action) ?? true
        switch sink {
        case .action(let log):
            if matches {
                log(action)
            }
        case .diff:
            preReduceStates.append(matches ? state : nil)
        }
    }

    /// Emits `(action, before, state)` when configured in diff mode.
    public func afterReduce(state: inout State, action: Action) {
        guard case .diff(let logDiff) = sink else { return }
        guard let before = preReduceStates.popLast() else { return }
        if let before {
            logDiff(action, before, state)
        }
    }
}
