//
//  SwiduxRestore.swift
//  Swidux
//
//  Undo/redo restore support for macro-generated `applyRestore` bodies.
//

// swift-format-ignore: NoLeadingUnderscores
/// Computes the restored value of one stored property of a `@Swidux` struct
/// during undo/redo. Emitted into every generated
/// ``SwiduxObservable/applyRestore(from:to:)``; not meant to be called directly.
///
/// ## Why overloads rather than the macro deciding
///
/// How a property restores depends on its *type*, and a macro only sees
/// spelling: a typealias or module-qualified name still resolves to the same
/// underlying type. So the generator emits the same call for every property and
/// overload resolution, which runs on the resolved type, picks the behavior:
///
/// - A ``SwiduxObservable`` value recurses into its own `applyRestore`, unless
///   its type opts out through ``SwiduxObservable/restoresOnUndo`` — with or
///   without `@Slice`.
/// - An optional, array, dictionary, or set of a ``SwiduxObservable`` type
///   honors the same opt-out: an opted-out type is kept whole. Otherwise an
///   optional recurses when both sides hold a value, a dictionary recurses for
///   matching keys when its value type participates in undo, and arrays/sets take
///   the snapshot's elements.
/// - Anything else is the snapshot's value.
///
/// ## Why values rather than `inout`
///
/// Each overload returns the restored value, and the generated code assigns it
/// inside an initializer. Swift runs a property's `willSet`/`didSet` whenever
/// the property is mutated in place or passed `inout`, but not when an
/// initializer assigns it — and undo must reproduce the snapshot, not replay
/// the side effects of an edit.
@_documentation(visibility: private)
public enum _SwiduxRestore {
    /// The restored value of a plain property: the snapshot's.
    public static func restored<Value>(_ current: Value, from snapshot: Value) -> Value {
        snapshot
    }

    /// The restored nested state, through its own `applyRestore` — or `current`
    /// unchanged when the type opts out of undo restoration.
    public static func restored<State: SwiduxObservable>(_ current: State, from snapshot: State) -> State {
        guard State.restoresOnUndo else { return current }
        var restored = current
        State.applyRestore(from: snapshot, to: &restored)
        return restored
    }

    /// The restored optional nested state — `current` unchanged when the type
    /// opts out of undo restoration, whichever side is `nil`.
    public static func restored<State: SwiduxObservable>(_ current: State?, from snapshot: State?) -> State? {
        guard State.restoresOnUndo else { return current }
        guard let current, let snapshot else { return snapshot }
        return restored(current, from: snapshot)
    }

    /// The restored array of nested state — `current` unchanged when the element
    /// type opts out of undo restoration, else the snapshot's elements.
    public static func restored<State: SwiduxObservable>(_ current: [State], from snapshot: [State]) -> [State] {
        State.restoresOnUndo ? snapshot : current
    }

    /// The restored array of identifiable nested state — `current` unchanged when
    /// the element type opts out of undo restoration; otherwise preserves any
    /// opted-out properties on elements matched by `id`.
    public static func restored<State: SwiduxObservable & Identifiable>(
        _ current: [State],
        from snapshot: [State]
    ) -> [State] {
        guard State.restoresOnUndo else { return current }
        if current == snapshot { return current }
        var currentByID: [State.ID: ArraySlice<State>] = [:]
        currentByID.reserveCapacity(current.count)
        var grouped: [State.ID: [State]] = [:]
        grouped.reserveCapacity(current.count)
        for element in current {
            grouped[element.id, default: []].append(element)
        }
        for (id, elements) in grouped {
            currentByID[id] = elements[...]
        }
        var result: [State] = []
        result.reserveCapacity(snapshot.count)
        for snapshotElement in snapshot {
            if var slice = currentByID[snapshotElement.id], let currentElement = slice.popFirst() {
                currentByID[snapshotElement.id] = slice.isEmpty ? nil : slice
                result.append(restored(currentElement, from: snapshotElement))
            } else {
                result.append(snapshotElement)
            }
        }
        return result
    }

    /// The restored dictionary of nested state — `current` unchanged when the
    /// value type opts out of undo restoration; otherwise restores snapshot
    /// entries while recursively preserving any opted-out fields inside values
    /// present in both `current` and `snapshot`.
    public static func restored<Key: Hashable, State: SwiduxObservable>(
        _ current: [Key: State],
        from snapshot: [Key: State]
    ) -> [Key: State] {
        guard State.restoresOnUndo else { return current }
        if current == snapshot { return current }
        var result: [Key: State] = [:]
        result.reserveCapacity(snapshot.count)
        for (key, snapshotValue) in snapshot {
            if let currentValue = current[key] {
                result[key] = restored(currentValue, from: snapshotValue)
            } else {
                result[key] = snapshotValue
            }
        }
        return result
    }

    /// The restored set of nested state — `current` unchanged when the element
    /// type opts out of undo restoration, else the snapshot's elements.
    public static func restored<State: SwiduxObservable & Hashable>(
        _ current: Set<State>,
        from snapshot: Set<State>
    ) -> Set<State> {
        State.restoresOnUndo ? snapshot : current
    }
}
