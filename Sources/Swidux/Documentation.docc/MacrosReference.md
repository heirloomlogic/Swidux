# Macros

Reference for `@Swidux` and `@Slice`, the observation bridge between value-type state and SwiftUI.

## Why these macros exist

SwiftUI's `@Observable` requires a class. Reducers want a value type so mutation is predictable: a struct passed `inout` is the canonical state, easy to snapshot, easy to diff, easy to undo. The two requirements are in tension. Hand-written code resolves it by maintaining a struct *and* a parallel `@Observable` class tree, then projecting changes onto the class tree on every dispatch. The boilerplate is mechanical and error-prone — every new property has to be wired in three places.

`@Swidux` writes that boilerplate for you. Applied to a struct, it peer-emits an `@Observable` companion class and an extension making the struct conform to ``SwiduxObservable``. The struct stays the source of truth; the generated class is a projection that fires per-property observation notifications when individual fields change. `@Slice` is a one-property marker that tells `@Swidux` "this property is itself a `@Swidux` struct — wire it as a nested observer instead of a leaf."

## `@Swidux`

Annotate a state struct to generate its observer class and ``SwiduxObservable`` conformance.

### Signature

```swift
@attached(peer, names: suffixed(Observer))
@attached(
    extension,
    conformances: SwiduxObservable,
    names: named(Observer),
    named(makeObserver(from:)),
    named(apply(_:to:)),
    named(applyRestore(from:to:)),
    named(init(swiduxRestoring:from:))
)
public macro Swidux()
```

### What it generates

For a struct named `MyState`, the macro emits:

1. **A peer class `MyStateObserver`** — `@Observable`, `@MainActor`, `final class … : Sendable`. One stored property per stored property of the struct.
2. **An extension `MyState: SwiduxObservable`** — providing:
   - `typealias Observer = MyStateObserver`
   - `static func makeObserver(from:) -> MyStateObserver` — factory projecting initial values onto the observer.
   - `static func apply(_:to:)` — one-way projection: assign struct fields onto the observer. `@Observable` only fires notifications for fields whose values actually change.
   - `static func applyRestore(from:to:)` — used during undo/redo. It rebuilds the state in a private initializer, taking each stored `var` and undefaulted `let` property from `_SwiduxRestore.restored(_:from:)` (omitting only `let` constants with compile-time literal defaults), whose overloads choose by the property's resolved type: a ``SwiduxObservable`` value recurses into its own `applyRestore` unless its type opts out (see below), and anything else takes the snapshot's value. Because the values are assigned in an initializer, restoring never runs a property's `willSet`/`didSet`.

### Requirements on the annotated struct

- **Must be a struct.** Applying `@Swidux` to a class or enum emits a diagnostic.
- **Should declare `Equatable` and `Sendable`.** The protocol requires both. The example projects also mark the struct `nonisolated` so it can cross the `@MainActor` boundary inside ``Store``.
- **Stored properties (`var` and typed `let`).** Computed properties (a getter, explicit or shorthand) and `static` properties are ignored. Typed `let` constants — undefaulted or with compile-time constant literal defaults — emit `fileprivate(set) var` on the observer, remaining read-only from outside the file while allowing `apply(_:to:)` and undo restoration of undefaulted `let` constants to keep the observer synchronized. A `let` with a non-literal default (such as `let id: UUID = UUID()`) is diagnosed because undo rebuilds from initializers; make it `var`, drop the default, or pass it in `init`. An untyped binding (`let x = 1` or `var x = 1`) is also diagnosed. A property with only `willSet`/`didSet` observers is stored, so it is mirrored like any other; the observers run in your reducers but not when the macro projects or restores the value, so undo reproduces the snapshot exactly instead of replaying an observer's side effects.
- **Not generic, and not `private` when nested.** The generated peer can't name a generic struct's parameters, and a nested `private` type is narrower than anything the peer can be declared with. Both are diagnosed. For generic state, hand-write the ``SwiduxObservable`` conformance. Nested `fileprivate` structs are supported, and a `private` or `fileprivate` struct at file scope works too, which is the usual shape in a test or preview file where both mean "this file" and the observer and conformance are emitted `fileprivate`.
- **Every stored property must be visible to the macro.** Each of these is a compile error rather than a property whose value silently resets on every dispatch: a stored property inside `#if` (declare it unconditionally and move the `#if` into its type or value), a tuple-pattern declaration (`var (a, b): (Int, Int)`), a combined declaration (`var a: Int, b: Int`), a missing type annotation, and a `lazy` property.

### Property handling rules

The macro classifies each stored property into one of two kinds and generates code accordingly:

| Property | Kind | Treatment |
|---|---|---|
| `var name: String` | leaf | Mirrored as `var name: String` on the observer; assigned directly in `apply`. |
| `var counters: [Counter]` | leaf | Mirrored as a `var` on the observer; assigned directly in `apply` and restored from snapshot during undo. |
| `@Slice var ui: UIState` | nested | Stored as `let ui: UIState.Observer` on the parent observer; recursive calls to the child's `apply` / `makeObserver` / `applyRestore`. |

Static properties and computed properties are skipped. Properties with `willSet`/`didSet` observers are stored and are not skipped.

### Supported patterns & observer rules

- **Typed `let` constants work when undefaulted or using compile-time constant literal defaults.** They emit `fileprivate(set) var` on the generated observer (read-only externally) so `apply(_:to:)` and undo restoration keep them synchronized; non-literal defaults are rejected at compile time.
- **Backtick-escaped leaf names and implicitly unwrapped optionals (`T!`) work.** Leaf identifiers escaped with backticks (such as escaped Swift keywords like `switch` or `default`) and `T!` stored properties are bridged cleanly on the observer.
- **`@Slice` structs work with inline defaults OR custom initializers.** A `@Slice` child struct does not need a zero-argument `init()` — `makeObserver(from:)` initializes child observers by calling `Child.makeObserver(from: state.child)` and passing the result to the parent observer's `fileprivate init`.
- **Unqualified nested types work.** You can write `var phase: Phase = .idle` directly for an enum declared inside the state struct (`Phase?`, `[Phase]`, etc.); `@Swidux` qualifies nested types automatically in the generated peer observer.

**All leaf `var` observer properties use `fileprivate(set)`** (preserving read visibility), because projection is one-way from ``Store`` to UI views. Reducers mutate the value-type ``Store/state`` inside ``Store/send(_:)``, and `@dynamicMemberLookup` on ``Store`` exposes read-only key paths, so `store.someSlice.field = …` doesn't compile.

**A member's own access level is preserved.** Each observer property takes the narrower of the struct's access and the property's, so an internal or `package` field of a `public` struct stays internal or `package` on the observer instead of becoming a public, settable property reachable through `store.observer` from other modules. A `private` property becomes `fileprivate` on the observer, because the generated extension that reads it is a separate declaration in the same file. The observer's initializer itself is emitted `fileprivate init`, so a `public` struct can hold `internal` or `package` property types while keeping them invisible outside their defining scope.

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
final class AppStateObserver: Sendable {
    fileprivate(set) var counters: [Counter]
    let ui: UIState.Observer

    fileprivate init(_ _swiduxValue0: @autoclosure () -> [Counter], _ _swiduxValue1: UIState.Observer) {
        self.counters = _swiduxValue0()
        self.ui = _swiduxValue1
    }
}

extension AppState: SwiduxObservable {
    typealias Observer = AppStateObserver

    @MainActor
    static func makeObserver(from state: Self) -> AppStateObserver {
        AppStateObserver(
            state.counters,
            Swift.type(of: state.ui).makeObserver(from: state.ui)
        )
    }

    @MainActor
    static func apply(_ snapshot: Self, to observer: AppStateObserver) {
        observer.counters = snapshot.counters
        Swift.type(of: snapshot.ui).apply(snapshot.ui, to: observer.ui)
    }

    static func applyRestore(from snapshot: Self, to current: inout Self) {
        guard self.restoresOnUndo else { return }
        current = self.init(swiduxRestoring: current, from: snapshot)
    }

    private init(swiduxRestoring current: Self, from snapshot: Self) {
        self.counters = _SwiduxRestore.restored(current.counters, from: snapshot.counters)
        self.ui = _SwiduxRestore.restored(current.ui, from: snapshot.ui)
    }
}
```

Two things worth noticing. First, the nested `ui` property is `let` on the observer — the child observer instance never changes, only its properties do. That's how SwiftUI gets per-field granularity across the boundary. Second, the restore emits the same `_SwiduxRestore.restored` call for both properties. Overload resolution takes the snapshot value for `counters` (a leaf array) and sends `ui` to `UIState.applyRestore`. The results are assigned inside an initializer rather than to `current`'s properties in place, because an in-place write, or an `inout` argument, runs the property's observers. `_SwiduxRestore` exists only for generated code; don't call it directly.

### What undo restores

`UndoPlugin`'s `isUndoable` decides *when* a snapshot is taken. ``SwiduxObservable/restoresOnUndo`` decides *what* is restored from it. A snapshot is the whole state, so without an opt-out, undo reverts every change since the snapshot, including state an undoable action never touched.

A `@Swidux` type that returns `false` from `static var restoresOnUndo` is left at its current value by its parent's `applyRestore`, whether or not the property is marked `@Slice`, and also when held as an optional (`T?`), an array (`[T]` / `[T]?`), a set (`Set<T>` / `Set<T>?`), or dictionary values (`[Key: T]` / `[Key: T]?`). When a collection element or value type opts into undo (`restoresOnUndo == true`), `applyRestore` also recursively preserves any opted-out nested fields inside `[T]` / `[T]?` elements (`T: Identifiable`, matched by `id`) and `[Key: T]` / `[Key: T]?` values present in both current and snapshot states. Every plugin-owned slice Swidux ships opts out (`KillswitchState`, `AnalyticsState`, `ParentalGateState`, `FeatureFlagsState`, `PaywallState`), so plugin slices are never restored. See <doc:UndoRedo>.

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

If you see **`'Observer' is not a member type of struct 'ChildState'`** in the generated code for a parent struct, the property's type isn't annotated `@Swidux`, but you marked it `@Slice`. Either annotate the child type or remove the marker.

If you see **"Type 'X' does not conform to protocol 'Sendable'"** or **"… 'Equatable'"** in the generated extension, the protocol requires both. Add the conformances on the struct.

If your views re-render excessively when unrelated fields inside a nested sub-state change, you probably forgot `@Slice`. Without it, the nested struct is treated as an opaque `Equatable` leaf property rather than its own per-property observer tree, causing coarse over-invalidation of any view reading sibling fields on that nested struct.

If you see **"call to main actor-isolated initializer … in a synchronous nonisolated context"** pointing at a `@Swidux` struct, your target is building in **Swift 5 language mode** with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`. In that combination the macro-generated `private init(swiduxRestoring:from:)` inside the `SwiduxObservable` extension (as well as the struct's synthesized memberwise init) is treated as MainActor-isolated, so `applyRestore(from:to:)` can't call it. Adding an explicit `nonisolated init` on the struct does **not** fix it — set `SWIFT_VERSION = 6.0` (both Debug and Release). Under Swift 6 language mode, the extension's restoring init is `nonisolated` automatically. (See the `nonisolated` restriction below.)

## Restrictions

- **The struct must be `nonisolated`** when building with `@MainActor` default isolation. ``Store`` and reducers run on `@MainActor`, while `Equatable`, `Sendable`, `applyRestore(from:to:)`, and the struct's synthesized initializer are `nonisolated` — marking the struct `nonisolated struct` keeps those conformances and initializers usable across isolation boundaries.
- **Properties must be `Sendable`.** The struct itself declares `Sendable`, so the compiler will reject any non-`Sendable` field.
- **Computed properties are not observed.** If you want a derived value to participate in observation, store it (and update it inside the reducer) — or compute it inline in the view.
- **Observer properties receive initial values via `makeObserver(from:)`.** Nested types are qualified automatically, and static members referencing `Self` should use the struct's name when needed.
- **You can opt out.** For exotic shapes (custom containers of state slices, generic state), hand-write conformance to ``SwiduxObservable`` instead of using the macro. The protocol requires `typealias Observer` and three static methods (`makeObserver(from:)`, `apply(_:to:)`, and `applyRestore(from:to:)`), plus optional `restoresOnUndo` (defaulting to `true`).

## See Also

- ``SwiduxObservable``
- <doc:BuildingYourFirstApp>
- <doc:ArchitectureGuide>
