# Undo / Redo

Add stack-based undo/redo to your app with ``UndoPlugin``.

## Overview

``UndoPlugin`` captures state snapshots before each undoable action. Undo history lives in memory (lost on relaunch).

If you don't use ``UndoPlugin``, nothing changes. It's fully opt-in.

## Adding Undo to Your App

### 1. Create the plugin

Pass declarative `@MainActor` predicates to classify which actions are undoable and which coalesce:

```swift
let isUndoable: @MainActor (AppAction) -> Bool = { action in
    switch action {
    case .items(.create), .items(.delete), .items(.rename): true
    case .selectItem, .toggleSidebar: false
    }
}

let undoPlugin = UndoPlugin<AppState, AppAction>(
    isUndoable: isUndoable,
    coalescing: { action in
        if case .items(.rename) = action { return true }
        return false
    }
)
```

### 2. Wire it into the Store

Pass the plugin to `Store`'s `undo:` parameter so ``Store`` snapshots before any reducer or plugin touches state:

```swift
return Store(
    initialState: AppState(),
    reducer: { state, action in
        reducer.reduce(state: &state, action: action, environment: environment)
    },
    undo: undoPlugin,
    plugins: [...]
)
```

`Store` handles the rest internally: snapshotting state before undoable actions, restoring via `applyRestore` on undo/redo, updating `canUndo`/`canRedo`, and registering each undo step with the platform `UndoManager`.

The Edit menu offers exactly the steps the plugin snapshotted, in the same order, so the two can't disagree about which step is next. Put the predicate on `UndoPlugin(isUndoable:)`.

### 3. Wire platform UI

**macOS** — replace the Edit menu:

```swift
WindowGroup { ... }
.commands {
    CommandGroup(replacing: .undoRedo) {
        Button("Undo") { store.undo() }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!store.canUndo)
        Button("Redo") { store.redo() }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!store.canRedo)
    }
}
```

**iOS & macOS** — bridge the system `UndoManager` in one modifier call for shake-to-undo and standard menu bar integration:

```swift
ContentView()
    .bindUndoManager(to: store)
```

`Store` registers one step with the `UndoManager` for each undo snapshot, so a coalesced run of keystrokes is one step in the Edit menu too.

Once an `UndoManager` is attached, calling ``Store/undo()`` or ``Store/redo()`` directly — from an in-app button, or from the macOS `CommandGroup` above — routes through it. The Edit menu, shake-to-undo, and your own buttons then walk one history, and each can undo or redo what another did. If the manager holds none of the store's steps (it was attached after the edits were made), the store steps its own history instead and leaves the manager alone.

That history is the manager's, not the store's alone. A window's manager is shared — text fields register their typing on it, and so can a SwiftData `ModelContext` — so when another client's step is the most recent one, the in-app button undoes *that*, exactly as Edit ▸ Undo would, and the store is left as it is until the next press. `store.canUndo` describes only the store's own steps; to enable a button that matches the Edit menu, read the manager's `canUndo`. For a store-only history, give the store an `UndoManager` of its own rather than the window's — at the cost of the Edit menu and shake-to-undo, which use the window's.

A store may be shorter-lived than the window's manager — a per-sheet or per-document store, or one rebuilt on account switch. Each step tracks the `UndoManager` it was registered with, so `clearUndoHistory()` and `deinit` take the store's steps off every originating manager even if `store.undoManager` was later swapped or set to `nil`; any step invoked before an off-main `deinit` cleanup finishes does nothing.

## Coalescing

The `coalescing` predicate groups consecutive matching actions into a single undo step. The first coalescing action captures a snapshot; subsequent consecutive coalescing actions share that snapshot. A non-coalescing action or undo/redo resets the flag. Typing "hello" produces one undo entry, not five.

"Non-coalescing" includes actions that aren't undoable. With the predicates above, renaming item A, selecting item B, then renaming item B is two undo steps: `.selectItem` isn't undoable, but it still ends the run, so one undo can't revert both renames.

That also means an action dispatched *between* keystrokes splits the run — for example an effect that sends `.nameValidated` after every `.rename`. If such an action should pass through a run without ending it, match it in the `coalescing` predicate as well. For an action that isn't undoable, that has no effect beyond keeping the run open.

## What undo restores

Two separate decisions govern undo. `isUndoable` decides *when* a snapshot is taken. ``SwiduxObservable/restoresOnUndo`` decides *what* is restored from it.

A snapshot is the whole root state, so restoring it reverts every change made since, including changes from actions you classified as non-undoable. In the example above, undoing a rename also reverts a later `.selectItem`. Keep state that must survive an undo in a type that opts out.

A type opts out by returning `false`:

```swift
@Swidux
nonisolated struct SessionState: Equatable, Sendable {
    static var restoresOnUndo: Bool { false }

    var lastSyncedAt: Date? = nil
}
```

A parent's generated `applyRestore` then keeps the current value of every property of that type, through undo and redo alike. This holds whether the property is marked `@Slice` or held as a plain value, and when it is held as an optional (`SessionState?`), an array (`[SessionState]` / `[SessionState]?`), a set (`Set<SessionState>` / `Set<SessionState>?`), or dictionary values (`[Key: SessionState]` / `[Key: SessionState]?`) — including recursively preserving any opted-out nested fields inside non-opted-out `[T]` / `[T]?` elements (`T: Identifiable`, matched by `id`) and `[Key: T]` / `[Key: T]?` values present in both current state and the snapshot.

Plugin-owned slices are never restored. `KillswitchState`, `AnalyticsState`, `ParentalGateState`, `FeatureFlagsState`, and `PaywallState` all opt out. Their values mirror something outside the state, such as a server verdict, a consent decision, a cooldown or an in-flight request, and only the plugin's own reducer keeps the two in step. Restoring them from a snapshot would lift a killswitch block, reverse an analytics opt-out without running the consent hook, hand back a revoked parental-gate pass, or latch a flag refresh that no request is left to clear.

## Memory

Each snapshot is a value-type copy of your state. Cost is proportional to the size of your state. Use `maxDepth` to bound memory for large state:

```swift
let undoPlugin = UndoPlugin<AppState, AppAction>(maxDepth: 50, ...)
```
