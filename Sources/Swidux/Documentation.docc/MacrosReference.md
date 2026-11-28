# Macros

Reference for `@Swidux` and `@Slice`, the observation bridge between value-type state and SwiftUI.

## Why these macros exist

SwiftUI's `@Observable` requires a class. Reducers want a value type so mutation is predictable: a struct passed `inout` is the canonical state, easy to snapshot, easy to diff, easy to undo. The two requirements are in tension. Hand-written code resolves it by maintaining a struct *and* a parallel `@Observable` class tree, then pack-and-unpack between them on every dispatch. The boilerplate is mechanical and error-prone — every new property has to be wired in three places.

`@Swidux` writes that boilerplate for you. Applied to a struct, it peer-emits an `@Observable` companion class and an extension making the struct conform to ``SwiduxObservable``. The struct stays the source of truth; the generated class is a projection that fires per-property observation notifications when individual fields change. `@Slice` is a one-property marker that tells `@Swidux` "this property is itself a `@Swidux` struct — wire it as a nested observer instead of a leaf."

## `@Swidux`

Annotate a state struct to generate its observer class and ``SwiduxObservable`` conformance.

### Signature

```swift
@attached(peer, names: suffixed(Observer))
@attached(extension, conformances: SwiduxObservable, names: arbitrary)
public macro Swidux()
```

### What it generates

For a struct named `MyState`, the macro emits:

1. **A peer class `MyStateObserver`** — `@Observable`, `@MainActor`, `final class … : @unchecked Sendable`. One stored property per stored property of the struct.
2. **An extension `MyState: SwiduxObservable`** — providing:
   - `typealias Observer = MyStateObserver`
   - `init(observer:)` — pack: read the observer tree into a struct snapshot.
   - `static func makeObserver(from:) -> MyStateObserver` — factory.
   - `static func apply(_:to:)` — unpack: assign struct fields back onto the observer. `@Observable` only fires notifications for fields whose values actually change.
   - `static func applyRestore(from:to:)` — used during undo/redo. It rebuilds the state in a private initializer, taking each property from `SwiduxRestore.restored(_:from:)`, whose overloads choose by the property's resolved type: a ``SwiduxObservable`` value recurses into its own `applyRestore` unless its type opts out (see below), and anything else takes the snapshot's value. Because the values are assigned in an initializer, restoring never runs a property's `willSet`/`didSet`.

### Requirements on the annotated struct

- **Must be a struct.** Applying `@Swidux` to a class or enum emits a diagnostic.
- **Should declare `Equatable` and `Sendable`.** The protocol requires both. The example projects also mark the struct `nonisolated` so it can cross the `@MainActor` boundary inside ``Store``.
- **Stored `var` properties only.** Computed properties (a getter, explicit or shorthand), `let` properties, and `static` properties are ignored. A `let` must have a default, because the generated `init(observer:)` has no value to give it; a `let` without one is diagnosed. A property with only `willSet`/`didSet` observers is stored, so it is mirrored like any other; the observers run in your reducers but not when the macro packs, unpacks or restores the value, so undo reproduces the snapshot exactly instead of replaying an observer's side effects.
- **Not generic, and not `private`/`fileprivate` when nested.** The generated peer can't name a generic struct's parameters, and a nested `private` type is narrower than anything the peer can be declared with. Both are diagnosed. For generic state, hand-write the ``SwiduxObservable`` conformance. A `private` or `fileprivate` struct at file scope is fine, which is the usual shape in a test or preview file: both mean "this file" there, and the observer and conformance are emitted `fileprivate`.
- **Every stored property must be visible to the macro.** Each of these is a compile error rather than a property whose value silently resets on every dispatch: a stored property inside `#if` (declare it unconditionally and move the `#if` into its type or value), a tuple-pattern declaration (`var (a, b): (Int, Int)`), a combined declaration (`var a: Int, b: Int`), a missing type annotation, and a `lazy` property.

### Property handling rules

The macro classifies each stored property into one of two kinds and generates code accordingly:

| Property | Kind | Treatment |
|---|---|---|
| `var name: String` | leaf | Mirrored as `var name: String` on the observer; assigned directly in `apply`. |
| `var counters: [Counter]` | leaf | Mirrored as a `var` on the observer; assigned directly in `apply` and restored from snapshot during undo. |
| `@Slice var ui: UIState` | nested | Stored as `let ui: UIStateObserver` on the parent observer; recursive calls to the child's `apply` / `makeObserver` / `applyRestore`. |

Static properties, computed properties, and `let` constants are skipped entirely. Properties with `willSet`/`didSet` observers are stored and are not skipped.

### Requirements the generated code imposes

The first two rules below are compile errors if you break them. The third is a quirk of
how the observer mirrors access control.

**Give every stored property an inline default if the struct is used as a `@Slice`.**
The parent's generated initializer defaults a nested slice to `ChildObserver()`, so the
child's observer must be constructible with no arguments, which means every one of its
init parameters needs a default. Those defaults are read off the *property declaration*.
A value supplied by a hand-written `init` doesn't count:

```swift
@Swidux
nonisolated struct UIState: Equatable, Sendable {
    var selectedID: UUID? = nil    // ✅ inline
    var zoom: Double               // ❌ "missing argument for parameter 'zoom' in call"
    init(zoom: Double = 1.0) { … } //    …even with this
}
```

Keep the hand-written `init` if you have one — inline defaults are additive, not a
replacement.

**Spell nested types with their qualified name.** The observer is emitted as a *peer* beside your struct, not nested inside it, so a bare inner name won't resolve there:

```swift
@Swidux
nonisolated struct AuthState: Equatable, Sendable {
    enum Phase: Sendable, Equatable { case signedOut, signedIn }

    var phase: AuthState.Phase = .signedOut  // ✅
    var other: Phase = .signedOut            // ❌ diagnosed on the property
}
```

The macro reports the bare spelling itself, on the property you wrote, naming the qualified form to use. Wrappers are seen through — `Phase?`, `[Phase]`, `[String: Phase]` and `Set<Phase>` are all caught, and so is a default value that names a nested type.

The struct itself may be nested in another type (`enum Feature { @Swidux struct State { … } }`). The peer is declared beside it, as `Feature.StateObserver`, and the generated extension names both by their qualified names.

**`private(set)` and `internal(set)` are not preserved on the observer.** Every stored
property is mirrored as a plain settable `var`, because ``SwiduxObservable/init(observer:)``
packs a snapshot by reading all of them back — a property missing from the observer would
reset to its default on every dispatch. The narrowed setter still guards the reducer
path, and ``Store``'s `@dynamicMemberLookup` exposes read-only key paths, so
`store.someSlice.field = …` doesn't compile. That leaves `store.observer` as the only
way in. A write through it is overwritten by the next dispatch's `apply`.

**A member's own access level is preserved.** Each observer property takes the narrower of the struct's access and the property's, so an internal field of a `public` struct stays internal on the observer instead of becoming a public, settable property reachable through `store.observer` from other modules. A `private` property becomes `fileprivate` on the observer, because the generated extension that reads it is a separate declaration in the same file. The observer's initializer still takes every property at the struct's access level, so in a `public` struct each stored property's *type* must be public.

### Example expansion

Given:

```swift
@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var counters: [Counter] = []
    @Slice var ui: UIState = .init()
}
```

The macro generates:

```swift
@Observable
@MainActor
final class AppStateObserver: @unchecked Sendable {
    var counters: [Counter]
    let ui: UIStateObserver

    init(counters: [Counter] = [], ui: UIStateObserver = UIStateObserver()) {
        self.counters = counters
        self.ui = ui
    }
}

extension AppState: SwiduxObservable {
    typealias Observer = AppStateObserver

    @MainActor
    init(observer: AppStateObserver) {
        self.counters = observer.counters
        self.ui = UIState(observer: observer.ui)
    }

    @MainActor
    static func makeObserver(from state: AppState) -> AppStateObserver {
        AppStateObserver(
            counters: state.counters,
            ui: UIState.makeObserver(from: state.ui)
        )
    }

    @MainActor
    static func apply(_ snapshot: AppState, to observer: AppStateObserver) {
        observer.counters = snapshot.counters
        UIState.apply(snapshot.ui, to: observer.ui)
    }

    @MainActor
    static func applyRestore(from snapshot: AppState, to current: inout AppState) {
        current = AppState(swiduxRestoring: current, from: snapshot)
    }

    @MainActor
    private init(swiduxRestoring current: AppState, from snapshot: AppState) {
        self.counters = SwiduxRestore.restored(current.counters, from: snapshot.counters)
        self.ui = SwiduxRestore.restored(current.ui, from: snapshot.ui)
    }
}
```

Two things worth noticing. First, the nested `ui` property is `let` on the observer — the child observer instance never changes, only its properties do. That's how SwiftUI gets per-field granularity across the boundary. Second, the restore emits the same `SwiduxRestore.restored` call for both properties. Overload resolution takes the snapshot value for `counters` (a leaf array) and sends `ui` to `UIState.applyRestore`. The results are assigned inside an initializer rather than to `current`'s properties in place, because an in-place write, or an `inout` argument, runs the property's observers. `SwiduxRestore` exists only for generated code; don't call it directly.

### What undo restores

`UndoPlugin`'s `isUndoable` decides *when* a snapshot is taken. ``SwiduxObservable/restoresOnUndo`` decides *what* is restored from it. A snapshot is the whole state, so without an opt-out, undo reverts every change since the snapshot, including state an undoable action never touched.

A `@Swidux` type that returns `false` from `static var restoresOnUndo` is left at its current value by its parent's `applyRestore`, whether or not the property is marked `@Slice`, and also when the property holds it as an optional or an array. Every plugin-owned slice Swidux ships opts out (`KillswitchState`, `AnalyticsState`, `ParentalGateState`, `FeatureFlagsState`, `PaywallState`), so plugin slices are never restored. See <doc:UndoRedo>.

## `@Slice`

Marks a property whose type is itself a `@Swidux` struct.

> Note for Redux users: `@Slice` is not the same as Redux Toolkit's `createSlice`. In Redux, a slice owns its own reducer; in Swidux, all reducers operate on the full `AppState` and `@Slice` is purely a structural marker telling the parent's `@Swidux` macro to embed the child as an observer class for per-property observation. Apologies for the term overload — we picked it for memorability and conceptual proximity, not literal equivalence.

### Signature

```swift
@attached(peer)
public macro Slice()
```

### Purpose

`@Slice` is a syntactic marker — it generates no code on its own. The parent's `@Swidux` macro reads the marker and changes how it generates the parent observer. Without the marker, a nested struct would be treated as a leaf: copied wholesale on every dispatch, firing notifications even when only one inner field changed. With the marker, the parent observer holds the child's observer class instance and recurses into it. SwiftUI observers attached to the inner field only fire when that inner field changes.

### When to use

Use `@Slice` on any property whose type is also annotated `@Swidux`. Typical case: a UI-state slice nested inside `AppState`.

```swift
@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var counters: [Counter] = []
    @Slice var ui: UIState = .init()
}

@Swidux
nonisolated struct UIState: Equatable, Sendable {
    var selectedCounterID: UUID? = nil
}
```

### When NOT to use

- On plain value types (`Int`, `String`, `Date`, `Set<UUID>`, arrays, custom `Equatable` value types). These are correctly treated as leaves.
- On any type that isn't itself `@Swidux`. The parent will fail to compile because it expects the child to provide `Observer`, `apply`, `makeObserver`, and `applyRestore`.

## Common errors

If you see **"@Swidux can only be applied to structs"**, you've put the macro on a class or enum. The generated extension assumes value-type semantics (snapshot, mutate, copy back); classes break that. Convert the type to a struct.

If you see **"cannot find 'ChildStateObserver' in scope"** in the generated code for a parent struct, the property's type isn't annotated `@Swidux`, but you marked it `@Slice`. Either annotate the child type or remove the marker.

If you see **"Type 'X' does not conform to protocol 'Sendable'"** or **"… 'Equatable'"** in the generated extension, the protocol requires both. Add the conformances on the struct.

If your view doesn't update when you change a nested field, you probably forgot `@Slice`. Without it, the nested struct is treated as an opaque leaf and observers higher up the tree fire on every dispatch instead of only when their own slice changes.

If you see **"call to main actor-isolated initializer … in a synchronous nonisolated context"** pointing at a `@Swidux` struct, your target is building in **Swift 5 language mode** with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. In that combination the struct's synthesized memberwise init is treated as MainActor-isolated, so the macro's nonisolated reconstruction code can't call it. Adding an explicit `nonisolated init` does **not** fix it — set `SWIFT_VERSION = 6.0` (both Debug and Release). Under Swift 6 language mode, a `nonisolated struct` gets a nonisolated synthesized init automatically. (See the `nonisolated` restriction below.)

## Restrictions

- **The struct must be `nonisolated`** in practice. The generated extension methods are `@MainActor`, but reducers run with the struct passed `inout` from non-isolated contexts inside ``Store``. Marking the struct `nonisolated` lets it cross that boundary.
- **Properties must be `Sendable`.** The struct itself declares `Sendable`, so the compiler will reject any non-`Sendable` field.
- **Computed properties are not observed.** If you want a derived value to participate in observation, store it (and update it inside the reducer) — or compute it inline in the view.
- **Default values are copied into the generated code.** A leaf's default becomes the observer initializer's default argument. So a default that names one of the struct's nested types (`= Phase.idle`) or `Self` (`= Self.limit`) fails outside the struct just as a type annotation does. Both are diagnosed on the default; write `MyState.Phase.idle` or `MyState.limit`.
- **You can opt out.** For exotic shapes (collections of state slices, generic state), hand-write conformance to ``SwiduxObservable`` instead of using the macro. The protocol requires four methods; the macro just removes the boilerplate.

## See Also

- ``SwiduxObservable``
- <doc:BuildingYourFirstApp>
- <doc:ArchitectureGuide>
