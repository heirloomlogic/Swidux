# Design Principles

The 11 rules that shape every Swidux app, and the reasoning behind them.

## Overview

Swidux's surface area looks small — a `Store`, a reducer protocol, a plugin protocol — but the API is opinionated. These principles explain *why* the API has the shape it does, so you can extend it correctly.

## 1. State is a value, observation is a class

State is a struct. Mutations go through `inout State`, which is predictable, snapshottable, and testable. SwiftUI observation needs an `@Observable` reference type. Reconciling these two requires a class that mirrors the struct.

`@Swidux` generates that class for you (`<StructName>Observer`) and wires up the `SwiduxObservable` conformance that bridges the two. Don't hand-write the observer. The `reduce → project → diff → observe` cycle is what gives you per-property re-renders without coupling reducers to a class.

`@Slice` extends this to nested struct slices: each slice gets its own observer class so observation stays granular even across composition.

## 2. Reducers are pure and synchronous

Reducers take `inout State` and an `Action`, mutate state in place, and return an optional ``Effect``. They never `await`, never `throw`, and never call I/O directly.

Why: pure synchronous mutations are trivially testable, deterministic, and snapshot-friendly. When you need async work (network, disk, timers), return an `Effect` containing a `@Sendable` async operation that runs off the MainActor and dispatches follow-up actions back through `send`.

## 3. Effects run off MainActor; sends hop back

``Effect`` is a `Sendable` value containing an async throwing operation and cancellation metadata. Construct it with `Effect { send in ... }`; use `map` to lift its actions without losing metadata. The `Store` runs effects in `Task { @concurrent in }` so they don't block UI. ``Send`` is `@MainActor @Sendable (Action) -> Void`, so dispatching from inside an effect always lands back on MainActor — no manual hops, no race conditions on state.

The split is deliberate: effects own the work, the reducer owns the state.

## 4. Your database lives in the environment

Swidux intentionally does not own a database ORM or change-tracking collection. Put your database or repository (`GRDB`, `SQLiteData`, SwiftData, or files) in `AppEnvironment`, write to it from an `Effect`, and feed changes back through an observation `Effect`. See <doc:HowToAddPersistence>.

## 5. Synchronous state, async I/O

State updates synchronously inside the reducer for instant UI feedback. Disk and network writes happen asynchronously in `Effect`s off the MainActor, keeping reducers pure and storage decoupled.

## 6. Plugins extend the dispatch cycle

Store extensions flow through ``SwiduxPlugin`` (seven lifecycle hooks: `prepare`, `willReduce`, `reduce`, `afterReduce`, `didReduce`, `flush`, and `cancel`), while undo/redo is handled by ``UndoPlugin`` via `Store`'s `undo:` slot. Killswitch, parental gate, paywall, analytics, and feature flags all use ``SwiduxPlugin`` — and you can add your own without forking Swidux.

Two structural patterns:

- **Action-agnostic infrastructure** (``LoggingPlugin`` via ``SwiduxPlugin``, and ``UndoPlugin`` via `Store(undo:)`) — never inspects your domain action enum beyond logging/filtering or undoability predicates. Couples only to generic `State`/`Action` constraints (`SwiduxObservable` for undo).
- **Domain plugins** (`AnalyticsPlugin`, `FeatureFlagsPlugin`, `KillswitchPlugin`, `ParentalGatePlugin`, `PaywallPlugin`, your own) — owns a state slice and an action enum. Wires into your root types via keypath + action lifter + extractor.

The decision rule: *does this need to know your action type?* If no, implement ``SwiduxPlugin`` in `Swidux` using `willReduce`, `afterReduce`, or `didReduce` (or use `Store(undo:)` for undo). If yes, write a domain plugin and use `reduce`.

## 7. Bind to the store, not to `@State`

Form inputs read from the store and dispatch on write. Use ``Store/binding(_:sending:)`` for the common case (read one property, dispatch one action), ``Store/binding(_:animation:sending:)`` when writes should animate, and fall back to `Binding(get:set:)` only when the read is a transformation (optional unwraps, derived values) or the setter needs branching/guard logic. Don't buffer mutable form state in `@State` and write back on a button.

Why: every mutation flows through the reducer, which means undo/redo and any plugin that watches the dispatch cycle sees every keystroke (subject to coalescing). If you stash state in `@State`, those plugins are blind to it.

The trade-off is more dispatches per keystroke. Coalescing — see ``UndoPlugin`` — collapses bursts of the same action into a single undo step.

## 8. Pass `UndoPlugin` to `Store(undo:plugins:)`

Pass ``UndoPlugin`` to `Store`'s `undo:` parameter so snapshots are always captured *before* any plugin or reducer mutates state. Domain plugins use `reduce` (and `afterReduce` / `didReduce` for observers), so their order inside `plugins:` rarely matters:

```swift
let store = Store(
    initialState: AppState(),
    reducer: { state, action in ... },
    undo: undoPlugin,
    plugins: [killswitchPlugin, paywallPlugin, parentalGatePlugin]
)
```

## 9. Strict concurrency, on purpose

Swidux is built for `swiftLanguageMode(.v6)` and assumes Swift 6 strict concurrency throughout. State must be `Sendable`. The macros mark generated code carefully. Effects use explicit isolation (`@Sendable`, `@MainActor`, `@concurrent`).

This is friction at first — you'll get warnings about `Sendable` types. Honour them. The result is a state-management layer that composes safely with `async/await` without the surprise data races you get from pre-Swift 6 designs.

## 10. The store is opinionated; your app is not

Swidux gives you a `Store`, a reducer protocol, a plugin protocol, and optional plugin modules (`SwiduxAnalytics`, `SwiduxFeatureFlags`, `SwiduxKillswitch`, `SwiduxParentalGate`, `SwiduxPaywall`, `SwiduxStoreKitPaywall`, `SwiduxDevPaywallUI`). It does not give you:

- A dependency-injection container (write your own `AppEnvironment`).
- A navigation library (use SwiftUI navigation).
- A network layer (use `URLSession`, structured concurrency, or whatever you want).
- An opinion on database (`GRDB`, `SQLiteData`, SwiftData, files — put it in `AppEnvironment` and drive it with `Effect`s).

The store owns one job: take an action, produce a new state, run effects. Everything else is yours.

## 11. Service shapes: protocol when others implement it, closures when we own it

Swidux services deliberately come in two shapes, chosen by who supplies the implementation:

- **Protocol** — when apps or vendor adapters implement the backend:
  `PaywallService` (RevenueCat, StoreKit, simulated), `AnalyticsService`
  (Mixpanel, Amplitude, console), `FeatureFlagsService` (any JSON host).
  A protocol gives conformers a stable, documented contract.
- **Struct of closures** — when the library owns the shape and apps only
  configure or mock it: `KillswitchService`, `ParentalChallengeSource`.
  Closures make the built-in `.live`/`.mock`
  factories and per-test overrides trivial without a conformance ceremony.

The split is a signal, not an accident: if you find yourself conforming to a
struct-of-closures service, that service was designed to be configured, not
replaced.

## Anti-patterns

- ❌ `await` or `try` inside a reducer — return an effect instead.
- ❌ Hand-writing the observer class when you could use `@Swidux`.
- ❌ Calling `db.save()` from inside a reducer — perform disk I/O in an `Effect`.
- ❌ Mutating state from inside an effect — effects dispatch actions; the reducer mutates.
- ❌ Owning the store with `@StateObject` — use `@State` (`Store` is `@Observable`, not `ObservableObject`).
- ❌ Buffering form state in `@State` and committing on submit — bind to the store directly.

## See Also

- <doc:ArchitectureGuide>
- <doc:PluginArchitecture>
- <doc:BuildingYourFirstApp>
