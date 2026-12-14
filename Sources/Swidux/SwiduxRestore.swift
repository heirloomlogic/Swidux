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
///   matching keys when its value type participates in undo, an array of
///   `Identifiable` elements recurses for matching IDs, and non-`Identifiable`
///   arrays/sets take the snapshot's elements.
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

    /// The restored optional array of nested state — honors `State.restoresOnUndo`.
    public static func restored<State: SwiduxObservable>(_ current: [State]?, from snapshot: [State]?) -> [State]? {
        guard State.restoresOnUndo else { return current }
        guard let current, let snapshot else { return snapshot }
        return restored(current, from: snapshot)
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
        var firstIndexByID: [State.ID: Int] = [:]
        firstIndexByID.reserveCapacity(current.count)
        var overflowIndicesByID: [State.ID: [Int]] = [:]
        var consumedOverflowIndex: [State.ID: Int] = [:]
        for (index, element) in current.enumerated() {
            let id = element.id
            if firstIndexByID[id] == nil {
                firstIndexByID[id] = index
            } else {
                overflowIndicesByID[id, default: []].append(index)
            }
        }
        var result: [State] = []
        result.reserveCapacity(snapshot.count)
        for snapshotElement in snapshot {
            let id = snapshotElement.id
            if let firstIndex = firstIndexByID.removeValue(forKey: id) {
                result.append(restored(current[firstIndex], from: snapshotElement))
            } else if let overflow = overflowIndicesByID[id] {
                let offset = consumedOverflowIndex[id, default: 0]
                if offset < overflow.count {
                    consumedOverflowIndex[id] = offset + 1
                    result.append(restored(current[overflow[offset]], from: snapshotElement))
                } else {
                    result.append(snapshotElement)
                }
            } else {
                result.append(snapshotElement)
            }
        }
        return result
    }

    /// The restored optional array of identifiable nested state — preserves any
    /// opted-out properties on elements matched by `id`.
    public static func restored<State: SwiduxObservable & Identifiable>(
        _ current: [State]?,
        from snapshot: [State]?
    ) -> [State]? {
        guard State.restoresOnUndo else { return current }
        guard let current, let snapshot else { return snapshot }
        return restored(current, from: snapshot)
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

    /// The restored optional dictionary of nested state — honors `State.restoresOnUndo`
    /// and recursively preserves opted-out fields inside matching entries.
    public static func restored<Key: Hashable, State: SwiduxObservable>(
        _ current: [Key: State]?,
        from snapshot: [Key: State]?
    ) -> [Key: State]? {
        guard State.restoresOnUndo else { return current }
        guard let current, let snapshot else { return snapshot }
        return restored(current, from: snapshot)
    }

    /// The restored set of nested state — `current` unchanged when the element
    /// type opts out of undo restoration, else the snapshot's elements.
    public static func restored<State: SwiduxObservable & Hashable>(
        _ current: Set<State>,
        from snapshot: Set<State>
    ) -> Set<State> {
        State.restoresOnUndo ? snapshot : current
    }

    /// Whether an observer property assignment from `lhs` to `rhs` should
    /// emit an observation mutation.
    public static func shouldNotifyObservers<T>(_ lhs: T, _ rhs: T) -> Bool { true }

    /// Whether an `Equatable` observer property assignment should emit an
    /// observation mutation.
    public static func shouldNotifyObservers<T: Equatable>(_ lhs: T, _ rhs: T) -> Bool { lhs != rhs }

    /// Whether a reference-type observer property assignment should emit an
    /// observation mutation.
    public static func shouldNotifyObservers<T: AnyObject>(_ lhs: T, _ rhs: T) -> Bool { lhs !== rhs }

    /// Whether an `Equatable` reference-type observer property assignment
    /// should emit an observation mutation.
    public static func shouldNotifyObservers<T: Equatable & AnyObject>(_ lhs: T, _ rhs: T) -> Bool {
        lhs != rhs
    }

    /// The restored optional set of nested state — honors `State.restoresOnUndo`.
    public static func restored<State: SwiduxObservable & Hashable>(
        _ current: Set<State>?,
        from snapshot: Set<State>?
    ) -> Set<State>? {
        guard State.restoresOnUndo else { return current }
        guard let current, let snapshot else { return snapshot }
        return restored(current, from: snapshot)
    }

    /// Creates the observer for a nested `@Slice` property without referencing
    /// the `Swift` module identifier in macro-expanded code.
    @MainActor
    public static func makeObserver<Slice: SwiduxObservable>(for slice: Slice) -> Slice.Observer {
        Slice.makeObserver(from: slice)
    }

    /// Applies `snapshot` to a nested `@Slice`'s `observer` without referencing
    /// the `Swift` module identifier in macro-expanded code.
    @MainActor
    public static func apply<Slice: SwiduxObservable>(_ snapshot: Slice, to observer: Slice.Observer) {
        Slice.apply(snapshot, to: observer)
    }
}
