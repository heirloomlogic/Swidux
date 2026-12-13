//
//  StoreBinding.swift
//  Swidux
//
//  Convenience helper for creating SwiftUI bindings that dispatch actions.
//

public import SwiftUI

extension Store {
    /// Creates a SwiftUI `Binding` that reads a property through the
    /// observer tree and dispatches an action when written.
    ///
    /// Use this for the common case where a form control writes a single
    /// value to a single action:
    ///
    /// ```swift
    /// Slider(value: store.binding(\.ui.projector.slideDuration) {
    ///     .projector(.setSlideDuration($0))
    /// }, in: 5...60, step: 1)
    /// ```
    ///
    /// The keypath is resolved against ``SwiduxObservable/Observer``, so
    /// `\.ui.projector.slideDuration` traverses the generated observer tree.
    /// This preserves per-property observation: SwiftUI only invalidates the
    /// view when the read property actually changes.
    ///
    /// For transformed reads (optional unwraps, dictionary lookups,
    /// negated booleans) or setters that need branching, fall back to
    /// `Binding(get:set:)`. Use ``binding(_:animation:sending:)`` when writes
    /// should animate.
    ///
    /// - Parameters:
    ///   - keyPath: A keypath into the observer tree identifying the property
    ///     to read.
    ///   - action: A closure mapping the new value to an `Action` that the
    ///     store will dispatch on change.
    /// - Returns: A binding suitable for any SwiftUI control.
    public func binding<Value>(
        _ keyPath: KeyPath<State.Observer, Value>,
        sending action: @escaping (Value) -> Action
    ) -> Binding<Value> {
        Binding(
            get: { self.observer[keyPath: keyPath] },
            set: { self.send(action($0)) }
        )
    }

    /// Creates an animated SwiftUI `Binding` that reads a property through the
    /// observer tree and dispatches an action inside `withAnimation(_:_:)`.
    ///
    /// - Parameters:
    ///   - keyPath: A keypath into the observer tree identifying the property
    ///     to read.
    ///   - animation: The animation applied when writing the binding.
    ///   - action: A closure mapping the new value to an `Action`.
    /// - Returns: An animated binding suitable for any SwiftUI control.
    public func binding<Value>(
        _ keyPath: KeyPath<State.Observer, Value>,
        animation: Animation?,
        sending action: @escaping (Value) -> Action
    ) -> Binding<Value> {
        Binding(
            get: { self.observer[keyPath: keyPath] },
            set: { newValue in
                withAnimation(animation) {
                    self.send(action(newValue))
                }
            }
        )
    }

    /// Creates a SwiftUI presentation `Binding<Bool>` from a boolean observer
    /// property, dispatching `dismiss` when SwiftUI sets the binding to `false`.
    ///
    /// - Parameters:
    ///   - keyPath: A keypath to a boolean presentation flag on the observer.
    ///   - action: The action dispatched when SwiftUI dismisses the presentation.
    /// - Returns: A boolean binding suitable for `.sheet(isPresented:)`,
    ///   `.popover(isPresented:)`, or `.alert(isPresented:)`.
    public func binding(
        isPresented keyPath: KeyPath<State.Observer, Bool>,
        dismiss action: @autoclosure @escaping () -> Action
    ) -> Binding<Bool> {
        Binding(
            get: { self.observer[keyPath: keyPath] },
            set: { isPresented in
                if !isPresented, self.observer[keyPath: keyPath] {
                    self.send(action())
                }
            }
        )
    }

    /// Creates a SwiftUI presentation `Binding<Bool>` that is `true` while an
    /// optional observer property is non-`nil`, dispatching `dismiss` when SwiftUI
    /// sets the binding to `false`.
    ///
    /// - Parameters:
    ///   - keyPath: A keypath to an optional property on the observer.
    ///   - action: The action dispatched when SwiftUI dismisses the presentation.
    /// - Returns: A boolean binding suitable for `.sheet(isPresented:)` or
    ///   `.alert(isPresented:)`.
    public func binding<Value>(
        isPresented keyPath: KeyPath<State.Observer, Value?>,
        dismiss action: @autoclosure @escaping () -> Action
    ) -> Binding<Bool> {
        Binding(
            get: { self.observer[keyPath: keyPath] != nil },
            set: { isPresented in
                if !isPresented, self.observer[keyPath: keyPath] != nil {
                    self.send(action())
                }
            }
        )
    }

    /// Creates a SwiftUI item-presentation `Binding<Value?>` from an optional
    /// observer property, dispatching `dismiss` when SwiftUI sets the binding
    /// back to `nil`.
    ///
    /// - Parameters:
    ///   - keyPath: A keypath to an optional presentation item on the observer.
    ///   - action: The action dispatched when SwiftUI clears the item.
    /// - Returns: An optional binding suitable for `.sheet(item:)`,
    ///   `.fullScreenCover(item:)`, `.popover(item:)`, or `.navigationDestination(item:)`.
    public func binding<Value>(
        item keyPath: KeyPath<State.Observer, Value?>,
        dismiss action: @autoclosure @escaping () -> Action
    ) -> Binding<Value?> {
        Binding(
            get: { self.observer[keyPath: keyPath] },
            set: { item in
                if item == nil, self.observer[keyPath: keyPath] != nil {
                    self.send(action())
                }
            }
        )
    }
}

extension View {
    /// Automatically binds the SwiftUI environment's `undoManager` to `store`
    /// while this view is mounted.
    ///
    /// Replaces boilerplate `.onAppear` / `.onChange(of: undoManager)` wiring
    /// and clears the store's reference on disappear if no other view replaced it.
    ///
    /// - Parameter store: The store whose ``Store/undoManager`` should track the
    ///   view's environment undo manager.
    /// - Returns: A view that synchronizes `EnvironmentValues.undoManager` with `store`.
    public func bindUndoManager<State: SwiduxObservable, Action: Sendable>(
        to store: Store<State, Action>
    ) -> some View {
        modifier(UndoManagerBindingModifier(store: store))
    }
}

private struct UndoManagerBindingModifier<
    RootState: SwiduxObservable,
    RootAction: Sendable
>: ViewModifier {
    let store: Store<RootState, RootAction>
    @Environment(\.undoManager) private var undoManager
    @SwiftUI.State private var tracker = BoundStoreTracker<RootState, RootAction>()

    func body(content: Content) -> some View {
        content
            .onAppear {
                tracker.appear(store: store, undoManager: undoManager)
            }
            .onChange(of: ObjectIdentifier(store)) { _, _ in
                tracker.update(store: store, undoManager: undoManager)
            }
            .onChange(of: undoManager) { _, newValue in
                tracker.update(store: store, undoManager: newValue)
            }
            .onDisappear {
                tracker.detach(store: store, undoManager: undoManager)
            }
    }
}

private struct WeakStoreBox<State: SwiduxObservable, Action: Sendable>: @unchecked Sendable {
    weak var store: Store<State, Action>?
}

@MainActor
final class BoundStoreTracker<State: SwiduxObservable, Action: Sendable> {
    private let token = UUID()
    private var isAppeared = false
    weak var store: Store<State, Action>?

    func appear(store: Store<State, Action>, undoManager: UndoManager?) {
        isAppeared = true
        bind(store: store, undoManager: undoManager)
    }

    func update(store: Store<State, Action>, undoManager: UndoManager?) {
        guard isAppeared else { return }
        bind(store: store, undoManager: undoManager)
    }

    func bind(store: Store<State, Action>, undoManager: UndoManager?) {
        if let previous = self.store, previous !== store {
            previous.unbindEnvironmentUndoManager(token: token)
        }
        store.bindEnvironmentUndoManager(undoManager, token: token)
        self.store = store
    }

    func detach(store: Store<State, Action>, undoManager _: UndoManager?) {
        isAppeared = false
        if let previous = self.store, previous !== store {
            previous.unbindEnvironmentUndoManager(token: token)
        }
        store.unbindEnvironmentUndoManager(token: token)
        self.store = nil
    }

    deinit {
        let token = self.token
        let box = WeakStoreBox(store: self.store)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                box.store?.unbindEnvironmentUndoManager(token: token)
            }
        } else {
            Task { @MainActor in
                box.store?.unbindEnvironmentUndoManager(token: token)
            }
        }
    }
}
