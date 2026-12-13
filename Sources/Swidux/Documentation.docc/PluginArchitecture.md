# Plugin Architecture

Extend the dispatch cycle with lifecycle hooks — from invisible infrastructure to domain-specific features.

## Overview

Swidux's plugin system centers on ``SwiduxPlugin`` with seven lifecycle hooks (`prepare`, `willReduce`, `reduce`, `afterReduce`, `didReduce`, `flush`, and `cancel`) called in order by ``Store``. All store extensibility flows through this contract, while undo/redo is handled directly by ``UndoPlugin`` via `Store`'s `undo:` parameter.

## The Dispatch Lifecycle

Every call to `store.send()` drives plugins through the dispatch lifecycle:

```
undo?.record(state:action:)               // 1. Snapshot before mutation (if UndoPlugin provided)
plugins.willReduce(state:action:)         // 2. Pre-reduce (read-only state)
appReducer.reduce(state:action:...)       // 3. App reducer runs
pluginEffects = plugins.reduce(...)       // 4. Plugin reducers run
plugins.afterReduce(state:action:)        // 5. Post-reduce hooks (e.g. identity sync)
plugins.didReduce(before:after:action:)   // 6. Final diff & observation (after == final state)
```

The generic ``Store`` implements this lifecycle internally. You don't write `send()` by hand — `Store.send()` handles reducing, plugin hooks, projecting changed fields onto the observer, and effect dispatch.

At `Store` initialization (`prepare(state:)`) plugins seed or synchronize initial state before `makeObserver(from:)`, and two shutdown/lifecycle methods — `flush()` and `cancel()` — drain async buffers at shutdown and tear down background tasks when `Store` cancels effects or deinitializes.

All protocol hooks have default no-op implementations. Each plugin overrides only what it needs.

## Core Plugins vs Domain Plugins

The plugin system serves two structurally different roles. Recognizing which one a plugin fills determines where it lives, which hooks it uses, and how it couples to the host app.

### Core Plugins

Core infrastructure plugins never inspect the `Action` type, never dispatch actions, and never return effects:

- ``UndoPlugin`` handles undo/redo snapshots and couples only to state (`State: SwiduxObservable`), wired via `Store`'s `undo:` parameter.
- ``LoggingPlugin`` conforms directly to ``SwiduxPlugin`` with no state constraint, logging actions and optional state diffs.

Because they don't touch specific app actions, they work with any app that uses Swidux — no action wiring required beyond construction.

### Domain Plugins

Analytics, feature flags, killswitch, parental gate, and paywall plugins are **domain-specific modules** that ship as separate library targets (`SwiduxAnalytics`, `SwiduxFeatureFlags`, `SwiduxKillswitch`, `SwiduxParentalGate`, `SwiduxPaywall`). They own their own state slices and action enums, dispatch effects, and must be explicitly wired into the host app's root types.

Each domain plugin stores three wiring pieces:

```swift
private let stateKeyPath: WritableKeyPath<RootState, FeatureState>
private let toRootAction: @MainActor (FeatureAction) -> RootAction
private let extractAction: @MainActor (RootAction) -> FeatureAction?
```

The host app provides these at init — the plugin never assumes a specific root type.

### Importing at call sites

Because each domain plugin ships as a **separate library target**, its state and action types are defined in that module — not in `Swidux`. A common convention is to re-export core Swidux from `AppState.swift` with `@_exported import Swidux`, but that re-exports **core Swidux only**; it does not re-export the plugin modules.

So any file that reads a plugin-owned slice (`store.analytics.*`, `store.paywall.*`, `store.killswitch.*`, …) or dispatches a plugin action (`AnalyticsAction`, `PaywallAction`, …) must import that plugin's module in **that** file:

- touches `store.analytics.*` / `AnalyticsAction` → `import SwiduxAnalytics`
- touches `store.paywall.*` / `PaywallAction` → `import SwiduxPaywall`
- touches only `store.ui` / `.ui(...)` (app-module types) → nothing extra

The easy case to forget is a **View** that reads the slice for display — `AppState.swift` and `AppAction.swift` already import the module, but the View is a different file. Without the import you get:

```
property 'isOptedOut' is not available due to missing import of defining module 'SwiduxAnalytics'
property 'isPro' is not available due to missing import of defining module 'SwiduxPaywall'
```

The fix is to add `import Swidux<Plugin>` to that file.

### Comparison

| | Core Plugins | Domain Plugins |
|---|---|---|
| **Action knowledge** | None | Full — extracts and lifts actions |
| **Lifecycle hooks** | `willReduce`, `afterReduce`, or `didReduce` | `reduce`, plus `afterReduce` / `didReduce` to react to every dispatch |
| **Returns effects** | No | Yes |
| **State coupling** | None (`LoggingPlugin`) or `SwiduxObservable` (`UndoPlugin`) | Keypath to plugin's own state slice |
| **Wiring** | Construction only | Keypath + action lifter + action extractor |
| **Target** | Core `Swidux` library | Separate library target |
| **Opt-in** | Instantiate and register | Add state, action case, and register |

## The Decision Rule

> Important: Does the plugin need to know your action type? If **no**, it's a core plugin — put it in `Swidux` and use `willReduce`, `afterReduce`, or `didReduce`. If **yes**, it's a domain plugin — give it its own target and handle its own actions in `reduce`. A domain plugin that must also react to every dispatch adds `afterReduce` or `didReduce` (for example `AnalyticsPlugin` syncs identity in `afterReduce` and runs mappers in `didReduce`, and `FeatureFlagsPlugin` keeps its bucketing identity in sync in `afterReduce`).

## Hook Selection Guide

- **`prepare(state:)`** — Synchronize or prepare initial plugin state during `Store.init` before the initial observer snapshot is built.

- **`willReduce(state:action:)`** — Observe state *before* reducers mutate it. State is read-only. Use for action logging (`UndoPlugin` snapshots automatically via `Store`'s `undo:` parameter).
- **`reduce(state:action:) -> Effect?`** — Handle domain-specific actions *after* the app reducer. Mutate the plugin's state slice and return effects. This is the only hook that can dispatch actions or do async work.
- **`afterReduce(state:action:)`** — Observe or normalize state *after* all reducing is done. Cannot return effects.
- **`didReduce(before:after:action:)`** — Compare pre-reduce `before` state against the final committed `after` state once all `afterReduce` hooks have finished (used by `AnalyticsPlugin` mappers and diff-mode `LoggingPlugin`).
- **`flush() async`** — Shutdown hook. Flush pending async buffers (analytics batches, lockout persistence, etc.).
- **`cancel()`** — Teardown hook invoked on `Store.cancelEffects()` / deinit to cancel internal tasks.

## Configuring Plugins and Undo

``Store`` snapshots undo history before any plugin hook or reducer runs, and executes `plugins` in array order:

```swift
let store = Store(
    initialState: AppState(),
    reducer: { state, action in ... },
    undo: undoPlugin,
    plugins: [killswitchPlugin, paywallPlugin]
)
```

Passing ``UndoPlugin`` to `Store.init(initialState:reducer:undo:plugins:)` ensures snapshots capture the state before any reducer or plugin modifies it, while domain plugins handle their own actions in `reduce` and observe post-reduction state in `afterReduce` / `didReduce`.

## Service-Result Actions and Transition Observation

A *service-result action* — `PaywallPlugin`'s `customerInfoUpdated`,
`KillswitchPlugin`'s `verdictReceived`, `FeatureFlagsPlugin`'s
`refreshSucceeded` — fires on **every** fetch, refresh, or stream tick, not
only when the value changed, and unconditionally writes its payload to the
state slice. The payload is frequently identical to what is already there
(a re-delivered entitlement, an unchanged remote config).

Do **not** map analytics or side effects to the raw service-result action:
it fires duplicates by design. Observe the **state slice** — or a value
derived from it — instead.

State observation is already deduplicated by the framework. `Store.send`
runs reducers against the canonical value-type snapshot, then projects it
back via `State.apply`. For a leaf slice that write
is a plain assignment whose `@Observable` setter equality-gates `Equatable`
values, so a slice whose value did not change emits no notification — and a
value-diffing consumer such as `AnalyticsIdentity.userProperties` (which
`AnalyticsPlugin` re-evaluates and diffs on non-analytics dispatches, before
explicit `.track`/`.screenView`/`.screenEntered`, and on opt-in) sees exactly the
real transitions. This dedup is a property of the `Store`, not of any
per-plugin guard, so a no-op service-result cycle is silent to state
observers without any extra reducer logic.

## Next Steps

- <doc:BuildingADomainPlugin> — Step-by-step guide to creating a domain plugin
- <doc:HowToAddPersistence> — Persist domain data with your own database and `Effect`s
- <doc:UndoRedo> — Add undo/redo with the built-in undo plugin
