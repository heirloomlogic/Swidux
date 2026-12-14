//
//  UndoPlugin.swift
//  Swidux
//
//  Stack-based undo/redo for state snapshots.
//

/// Snapshot-based undo/redo controller passed directly to ``Store``.
///
/// Captures state before the reducer runs for actions matching the
/// `isUndoable` predicate. Supports coalescing rapid consecutive
/// actions (e.g. per-keystroke edits) into a single undo step, and honors
/// ``SwiduxObservable/restoresOnUndo`` whenever steps are undone or redone.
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
/// let store = Store(
///     initialState: AppState(),
///     reducer: AppReducer(),
///     environment: environment,
///     undo: undo
/// )
/// ```
@MainActor
public final class UndoPlugin<State: SwiduxObservable, Action: Sendable> {
    /// Per-step target token registered with platform `UndoManager` so individual
    /// steps evicted past `maxDepth` can be removed cleanly without disturbing
    /// newer steps or external edits sharing the same `UndoManager`.
    package final class UndoStepTarget: Sendable {
        package init() {}
    }

    package struct RecordResult: Sendable {
        package let opened: UndoStepTarget?
        package let evicted: [UndoStepTarget]
    }

    package struct StepResult: Sendable {
        package let state: State
        package let target: UndoStepTarget
        package let evicted: UndoStepTarget?
        package let orphanedTarget: UndoStepTarget?

        package init(
            state: State,
            target: UndoStepTarget,
            evicted: UndoStepTarget?,
            orphanedTarget: UndoStepTarget? = nil
        ) {
            self.state = state
            self.target = target
            self.evicted = evicted
            self.orphanedTarget = orphanedTarget
        }
    }

    private struct SnapshotEntry {
        let state: State
        var target: UndoStepTarget
    }

    private var undoStack: [SnapshotEntry?] = []
    private var undoHead = 0
    private var redoStack: [SnapshotEntry] = []
    private var lastWasCoalescing = false
    private let maxDepth: Int

    private let isUndoable: @MainActor (Action) -> Bool
    private let isCoalescing: @MainActor (Action) -> Bool
    private let actionNameProvider: (@MainActor (Action) -> String?)?

    /// Creates an undo controller.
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
    ///   - actionName: Optional localized title provider for platform
    ///     `UndoManager` steps ("Undo <name>"). Defaults to `nil`.
    public init(
        maxDepth: Int = 100,
        isUndoable: @escaping @MainActor (Action) -> Bool = { _ in true },
        coalescing: @escaping @MainActor (Action) -> Bool = { _ in false },
        actionName: (@MainActor (Action) -> String?)? = nil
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

    package var undoCount: Int { undoStack.count - undoHead }
    package var redoCount: Int { redoStack.count }

    /// Snapshots pushed so far. The store compares it across a dispatch to
    /// learn whether that dispatch opened a new undo step — `canUndo` can't
    /// tell, and neither can the stack's depth once it's capped at `maxDepth`.
    private(set) var snapshotCount = 0

    func actionName(for action: Action) -> String? {
        actionNameProvider?(action)
    }

    /// All active platform `UndoManager` target tokens currently held in the
    /// undo or redo stacks.
    package var activeTargets: [UndoStepTarget] {
        undoStack[undoHead...].compactMap { $0?.target } + redoStack.map(\.target)
    }

    /// Discards all recorded undo and redo history.
    package func clear() {
        undoStack.removeAll()
        undoHead = 0
        redoStack.removeAll()
        lastWasCoalescing = false
    }

    // MARK: - Dispatch & Restore

    /// Snapshots `state` when `isUndoable(action)` returns `true`.
    ///
    /// Any action the `coalescing` predicate doesn't match ends a coalescing
    /// run, undoable or not. Selecting another item between two edits is what
    /// tells the edits apart, so letting a non-undoable action through would
    /// merge edits to different items into one undo step.
    package func record(state: State, action: Action) {
        _ = recordStep(state: state, action: action)
    }

    /// Snapshots `state` when `isUndoable(action)` returns `true`, returning any
    /// newly opened step token and any step tokens evicted from the undo ring or
    /// cleared redo stack.
    package func recordStep(state: State, action: Action) -> RecordResult {
        let coalescing = isCoalescing(action)
        guard isUndoable(action) else {
            if !coalescing { lastWasCoalescing = false }
            return RecordResult(opened: nil, evicted: [])
        }

        var opened: UndoStepTarget?
        var evicted = redoStack.map(\.target)
        if maxDepth <= 0 {
            // Undo is disabled: clear redo and track coalescing without
            // keeping a snapshot or advancing `snapshotCount`.
        } else if coalescing && lastWasCoalescing {
            // Skip — keep the original pre-coalesce snapshot
        } else {
            let target = UndoStepTarget()
            undoStack.append(SnapshotEntry(state: state, target: target))
            snapshotCount += 1
            opened = target
            if (undoStack.count - undoHead) > maxDepth {
                if let evictedEntry = undoStack[undoHead] {
                    evicted.append(evictedEntry.target)
                    undoStack[undoHead] = nil
                }
                undoHead += 1
                compactUndoStackIfNeeded()
            }
        }
        redoStack.removeAll()
        lastWasCoalescing = coalescing
        return RecordResult(opened: opened, evicted: evicted)
    }

    /// Restores the previous state, honoring `SwiduxObservable.restoresOnUndo`.
    ///
    /// Pops the undo stack and pushes `current` onto the redo stack.
    ///
    /// - Parameter current: The current state (pushed to redo and preserved for
    ///   opted-out slices).
    /// - Returns: The restored state, or `nil` if nothing to undo.
    package func undo(current: State) -> State? {
        undoStep(current: current)?.state
    }

    /// Restores the previous state along with the step's `UndoStepTarget`.
    package func undoStep(
        current: State,
        preferredTarget: UndoStepTarget? = nil,
        recordRedo: Bool = true
    ) -> StepResult? {
        guard canUndo else { return nil }
        var popped: SnapshotEntry?
        while undoStack.count > undoHead {
            if let entry = undoStack.popLast() ?? nil {
                popped = entry
                break
            }
        }
        guard let previous = popped else {
            undoStack.removeAll()
            undoHead = 0
            return nil
        }
        var resultTarget = previous.target
        var orphanedTarget: UndoStepTarget?
        if let preferredTarget, preferredTarget !== previous.target {
            var matchedIndex: Int?
            for index in undoHead..<undoStack.count where undoStack[index]?.target === preferredTarget {
                matchedIndex = index
                break
            }
            if let matchedIndex {
                undoStack[matchedIndex]?.target = previous.target
            } else {
                orphanedTarget = previous.target
            }
            resultTarget = preferredTarget
        }
        if undoHead >= undoStack.count {
            undoStack.removeAll()
            undoHead = 0
        } else {
            compactUndoStackIfNeeded()
        }
        if recordRedo {
            redoStack.append(SnapshotEntry(state: current, target: resultTarget))
        }
        lastWasCoalescing = false
        var restored = current
        State.applyRestore(from: previous.state, to: &restored)
        return StepResult(
            state: restored,
            target: resultTarget,
            evicted: nil,
            orphanedTarget: orphanedTarget
        )
    }

    /// Re-applies a previously undone state, honoring `SwiduxObservable.restoresOnUndo`.
    ///
    /// Pops the redo stack and pushes `current` onto the undo stack.
    ///
    /// - Parameter current: The current state (pushed to undo and preserved for
    ///   opted-out slices).
    /// - Returns: The restored state, or `nil` if nothing to redo.
    package func redo(current: State) -> State? {
        redoStep(current: current)?.state
    }

    /// Re-applies a previously undone state along with the step's
    /// `UndoStepTarget` and any step evicted past `maxDepth`.
    package func redoStep(
        current: State,
        preferredTarget: UndoStepTarget? = nil,
        recordUndo: Bool = true
    ) -> StepResult? {
        guard let next = redoStack.popLast() else { return nil }
        var resultTarget = next.target
        var orphanedTarget: UndoStepTarget?
        if let preferredTarget, preferredTarget !== next.target {
            if let matchedIndex = redoStack.firstIndex(where: { $0.target === preferredTarget }) {
                redoStack[matchedIndex].target = next.target
            } else {
                orphanedTarget = next.target
            }
            resultTarget = preferredTarget
        }
        var evicted: UndoStepTarget?
        if recordUndo, maxDepth > 0 {
            undoStack.append(SnapshotEntry(state: current, target: resultTarget))
            if (undoStack.count - undoHead) > maxDepth {
                if let evictedEntry = undoStack[undoHead] {
                    evicted = evictedEntry.target
                    undoStack[undoHead] = nil
                }
                undoHead += 1
                compactUndoStackIfNeeded()
            }
        }
        lastWasCoalescing = false
        var restored = current
        State.applyRestore(from: next.state, to: &restored)
        return StepResult(
            state: restored,
            target: resultTarget,
            evicted: evicted,
            orphanedTarget: orphanedTarget
        )
    }

    private func compactUndoStackIfNeeded() {
        let compactThreshold = max(32, maxDepth)
        guard undoHead >= compactThreshold || (undoHead > 32 && undoHead * 2 >= undoStack.count) else {
            return
        }
        undoStack.removeFirst(undoHead)
        undoHead = 0
    }
}
