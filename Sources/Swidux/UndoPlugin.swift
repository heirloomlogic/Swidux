//
//  UndoPlugin.swift
//  Swidux
//
//  Stack-based undo/redo for state snapshots.
//

/// Snapshot-based undo/redo plugin.
///
/// Captures state before the reducer runs for actions matching the
/// `isUndoable` predicate. Supports coalescing rapid consecutive
/// actions (e.g. per-keystroke edits) into a single undo step.
///
/// Memory-based — undo history does not survive app relaunch.
///
/// ```swift
/// let undo = UndoPlugin<AppState, AppAction>(
///     isUndoable: { action in
///         if case .editor = action { return true }
///         return false
///     },
///     coalescing: { action in
///         if case .editor(.textChanged) = action { return true }
///         return false
///     }
/// )
/// plugins.register(undo)
///
/// // Direct calls for user-initiated undo/redo:
/// if let restored = undo.undo(current: state) { ... }
/// if let restored = undo.redo(current: state) { ... }
/// ```
@MainActor
public final class UndoPlugin<State: Equatable & Sendable, Action>: SwiduxPlugin {
    private var undoStack: [State] = []
    private var undoHead = 0
    private var redoStack: [State] = []
    private var lastWasCoalescing = false
    private let maxDepth: Int

    private let isUndoable: @Sendable (Action) -> Bool
    private let isCoalescing: @Sendable (Action) -> Bool
    private let actionNameProvider: (@Sendable (Action) -> String?)?

    /// Creates an undo plugin.
    ///
    /// - Parameters:
    ///   - maxDepth: Maximum number of undo steps to retain. Each step holds a
    ///     full `State` snapshot (copy-on-write keeps them cheap, but they pin
    ///     whatever they reference), so the default is a bounded 100 rather
    ///     than unlimited. Pass `.max` if you truly want unbounded history.
    ///   - isUndoable: Predicate that decides which actions trigger a snapshot.
    ///     Defaults to all actions.
    ///   - coalescing: Predicate that decides which actions coalesce with the
    ///     previous snapshot. Consecutive coalescing actions share one undo entry;
    ///     any action it doesn't match ends the run, including a non-undoable
    ///     one. Match a non-undoable action here to let it pass through a run
    ///     without ending it. Defaults to no coalescing.
    public init(
        maxDepth: Int = 100,
        isUndoable: @escaping @Sendable (Action) -> Bool = { _ in true },
        coalescing: @escaping @Sendable (Action) -> Bool = { _ in false }
    ) {
        self.maxDepth = maxDepth
        self.isUndoable = isUndoable
        self.isCoalescing = coalescing
        self.actionNameProvider = nil
    }

    /// Creates an undo plugin that also provides localized menu titles for
    /// platform `UndoManager` steps ("Undo <name>").
    ///
    /// - Parameters:
    ///   - maxDepth: Maximum number of undo steps to retain.
    ///   - isUndoable: Predicate that decides which actions trigger a snapshot.
    ///   - coalescing: Predicate that decides which actions coalesce with the
    ///     previous snapshot.
    ///   - actionName: Optional title for the platform Undo/Redo menu item.
    public init(
        maxDepth: Int = 100,
        isUndoable: @escaping @Sendable (Action) -> Bool = { _ in true },
        coalescing: @escaping @Sendable (Action) -> Bool = { _ in false },
        actionName: @escaping @Sendable (Action) -> String?
    ) {
        self.maxDepth = maxDepth
        self.isUndoable = isUndoable
        self.isCoalescing = coalescing
        self.actionNameProvider = actionName
    }

    /// Whether there is a state to undo to.
    public var canUndo: Bool { undoHead < undoStack.count }

    /// Whether there is a state to redo to.
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Snapshots pushed so far. The store compares it across a dispatch to
    /// learn whether that dispatch opened a new undo step — `canUndo` can't
    /// tell, and neither can the stack's depth once it's capped at `maxDepth`.
    private(set) var snapshotCount = 0

    func actionName(for action: Action) -> String? {
        actionNameProvider?(action)
    }

    /// Discards all recorded undo and redo history.
    public func clear() {
        undoStack.removeAll()
        undoHead = 0
        redoStack.removeAll()
        lastWasCoalescing = false
    }

    // MARK: - SwiduxPlugin

    /// Snapshots state when `isUndoable(action)` returns `true`.
    ///
    /// Any action the `coalescing` predicate doesn't match ends a coalescing
    /// run, undoable or not. Selecting another item between two edits is what
    /// tells the edits apart, so letting a non-undoable action through would
    /// merge edits to different items into one undo step.
    public func willReduce(state: State, action: Action) {
        let coalescing = isCoalescing(action)
        guard isUndoable(action) else {
            if !coalescing { lastWasCoalescing = false }
            return
        }

        if maxDepth <= 0 {
            // Undo is disabled: clear redo and track coalescing without
            // keeping a snapshot or advancing `snapshotCount`.
        } else if coalescing && lastWasCoalescing {
            // Skip — keep the original pre-coalesce snapshot
        } else {
            undoStack.append(state)
            snapshotCount += 1
            if (undoStack.count - undoHead) > maxDepth {
                undoHead += 1
                compactUndoStackIfNeeded()
            }
        }
        redoStack.removeAll()
        lastWasCoalescing = coalescing
    }

    // MARK: - Direct Undo/Redo

    /// Restores the previous state.
    ///
    /// Pops the undo stack and pushes the current state onto the redo stack.
    ///
    /// - Parameter current: The current state (will be pushed to redo).
    /// - Returns: The restored state, or `nil` if nothing to undo.
    public func undo(current: State) -> State? {
        guard canUndo, let previous = undoStack.popLast() else { return nil }
        if undoHead >= undoStack.count {
            undoStack.removeAll()
            undoHead = 0
        } else {
            compactUndoStackIfNeeded()
        }
        redoStack.append(current)
        lastWasCoalescing = false
        return previous
    }

    /// Re-applies a previously undone state.
    ///
    /// Pops the redo stack and pushes the current state onto the undo stack.
    ///
    /// - Parameter current: The current state (will be pushed to undo).
    /// - Returns: The restored state, or `nil` if nothing to redo.
    public func redo(current: State) -> State? {
        guard let next = redoStack.popLast() else { return nil }
        if maxDepth > 0 {
            undoStack.append(current)
            if (undoStack.count - undoHead) > maxDepth {
                undoHead += 1
                compactUndoStackIfNeeded()
            }
        }
        lastWasCoalescing = false
        return next
    }

    private func compactUndoStackIfNeeded() {
        guard undoHead > 32, undoHead * 2 >= undoStack.count else { return }
        undoStack.removeFirst(undoHead)
        undoHead = 0
    }
}
