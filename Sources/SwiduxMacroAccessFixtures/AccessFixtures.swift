import Swidux

private let internalDefault = 7

struct InternalDetail: Equatable, Sendable {
    var value = 11
}

/// A public state with defaults and property types that are not public.
@Swidux
public nonisolated struct PublicMixedAccessState: Equatable, Sendable {
    /// A public value whose default is private to this module.
    public var count: Int = internalDefault
    var detail: InternalDetail = .init()
}

/// A package-scoped state with module-private implementation details.
@Swidux
package nonisolated struct PackageMixedAccessState: Equatable, Sendable {
    package var count: Int = internalDefault
    var detail: InternalDetail = .init()
}

/// A public child used to check observer construction from another module.
@Swidux
public nonisolated struct PublicChildState: Equatable, Sendable {
    /// The value carried by the child observer.
    public var value: Int = 0
}

/// A public state whose observer owns another public observer.
@Swidux
public nonisolated struct PublicParentState: Equatable, Sendable {
    /// The sliced child state.
    @Slice public var child: PublicChildState = .init()
}

/// A public child state whose property has no inline default.
@Swidux
public nonisolated struct PublicCustomDefaultChildState: Equatable, Sendable {
    /// The value carried by the child observer.
    public var value: Int

    /// Creates a child state with an explicit value.
    public init(value: Int) {
        self.value = value
    }
}

/// A public state with a module-qualified `@Swidux.Slice` and a custom child default.
@Swidux
public nonisolated struct PublicCustomSliceParentState: Equatable, Sendable {
    /// The sliced child state initialized with a custom argument.
    @Swidux.Slice public var child: PublicCustomDefaultChildState = .init(value: 42)
}

/// A public state with an undefaulted `@Slice` child requiring explicit initialization.
@Swidux
public nonisolated struct PublicRequiredSliceParentState: Equatable, Sendable {
    /// The required sliced child state.
    @Slice public var child: PublicCustomDefaultChildState
}

/// A public state whose name uses a backticked Swift keyword.
@Swidux
public nonisolated struct `Default`: Equatable, Sendable {
    /// A stored property inside the backticked state.
    public var value: Int = 12
}

/// A public parent state slicing a backticked child state under a backticked property name.
@Swidux
public nonisolated struct BacktickSliceParentState: Equatable, Sendable {
    /// The sliced child state with a keyword property identifier.
    @Slice public var `switch`: `Default` = .init()
}

private enum PrivateContainer {
    /// A public state inside a private container, capped to fileprivate.
    @Swidux
    public nonisolated struct CappedState: Equatable, Sendable {
        /// A count field inside a private container.
        public var count: Int = 5
    }
}

enum InternalContainer {
    /// A public state inside an internal container, capped to internal.
    @Swidux
    public nonisolated struct CappedState: Equatable, Sendable {
        /// A count field inside an internal container.
        public var count: Int = 6
    }
}

/// Exercises container-capped `@Swidux` observers declared inside `private` and `internal` enums.
@MainActor
public func makeContainerCappedObserverCounts() -> (privateCapped: Int, internalCapped: Int) {
    let privateObserver = PrivateContainer.CappedState.makeObserver(from: .init())
    let internalObserver = InternalContainer.CappedState.makeObserver(from: .init())
    return (privateObserver.count, internalObserver.count)
}
