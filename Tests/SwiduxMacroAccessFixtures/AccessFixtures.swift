public import Swidux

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

    /// Creates a default mixed-access state.
    public init() {}
}

/// A package-scoped state with module-private implementation details.
@Swidux
package nonisolated struct PackageMixedAccessState: Equatable, Sendable {
    package var count: Int = internalDefault
    var detail: InternalDetail = .init()

    package init() {}
}

/// A public child used to check cross-module observer projection.
@Swidux
public nonisolated struct PublicChildState: Equatable, Sendable {
    /// The value carried by the child observer.
    public var value: Int = 0

    /// Creates a child state.
    public init(value: Int = 0) {
        self.value = value
    }
}

/// A public state whose observer owns another public observer.
@Swidux
public nonisolated struct PublicParentState: Equatable, Sendable {
    /// The sliced child state.
    @Slice public var child: PublicChildState = .init()

    /// Creates a parent state.
    public init(child: PublicChildState = .init()) {
        self.child = child
    }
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

/// A public state with a module-qualified `@Swidux.Slice` and an undefaulted child.
@Swidux
public nonisolated struct PublicCustomSliceParentState: Equatable, Sendable {
    /// The sliced child state initialized with a custom argument.
    @Swidux.Slice public var child: PublicCustomDefaultChildState = .init(value: 42)

    /// Creates a custom slice parent state.
    public init(child: PublicCustomDefaultChildState = .init(value: 42)) {
        self.child = child
    }
}

/// A public state with an undefaulted `@Slice` child requiring explicit initialization.
@Swidux
public nonisolated struct PublicRequiredSliceParentState: Equatable, Sendable {
    /// The required sliced child state.
    @Slice public var child: PublicCustomDefaultChildState

    /// Creates a parent state with an explicit child slice.
    public init(child: PublicCustomDefaultChildState) {
        self.child = child
    }
}

/// A public state with an undefaulted `let`, `Self` in a default, and an unqualified nested enum.
@Swidux
public nonisolated struct PublicIdiomaticState: Equatable, Sendable {
    /// Lifecycle phase nested inside the state struct.
    public enum Phase: Equatable, Sendable {
        case idle
        case ready
    }

    /// Default limit referenced via `Self`.
    public static let defaultLimit: Int = 5

    /// Undefaulted immutable constant.
    public let deviceID: String
    /// Property typed with bare nested type name.
    public var phase: Phase = .idle
    /// Property whose default references `Self`.
    public var limit: Int = Self.defaultLimit

    /// Creates an idiomatic state.
    public init(deviceID: String, phase: Phase = .idle, limit: Int = Self.defaultLimit) {
        self.deviceID = deviceID
        self.phase = phase
        self.limit = limit
    }
}

/// A public state whose name uses a backticked Swift keyword.
@Swidux
public nonisolated struct `Default`: Equatable, Sendable {
    /// A stored property inside the backticked state.
    public var value: Int = 12

    /// Creates a default backticked state.
    public init(value: Int = 12) {
        self.value = value
    }
}

/// A public parent state slicing a backticked child state under a backticked property name.
@Swidux
public nonisolated struct BacktickSliceParentState: Equatable, Sendable {
    /// The sliced child state with a keyword property identifier.
    @Slice public var `switch`: `Default` = .init()

    /// Creates a backticked slice parent state.
    public init(switch: `Default` = .init()) {
        self.switch = `switch`
    }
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

/// Fixture verifying explicit `public extension` access inheritance.
public enum ExtendedFixture {}

// swift-format-ignore: NoAccessLevelOnExtensionDeclaration
public extension ExtendedFixture {
    /// A `@Swidux` struct declared inside a `public extension` without its own access keyword.
    @Swidux
    nonisolated struct InheritedState: Equatable, Sendable {
        /// Exposed publicly with fileprivate setter.
        public private(set) var token: Int = 9
        /// Exposed publicly with fileprivate setter.
        public var secret: String = "a"
        /// Implicitly `= nil` defaulted optional property.
        public var subtitle: String?

        /// Creates a default inherited state for cross-module fixture assertions.
        public init() {}
    }

    /// Unmarked intermediate namespace inheriting `public` from the enclosing `public extension`.
    enum Middle {
        /// A public `@Swidux` struct nested under an unmarked enum inside a `public extension`.
        @Swidux
        public nonisolated struct NestedState: Equatable, Sendable {
            /// Publicly observable counter.
            public var count: Int = 4

            /// Creates a default nested state.
            public init() {}
        }
    }
}

/// Fixture verifying `package extension` nested namespace access inheritance.
package enum PackageExtendedFixture {}

// swift-format-ignore: NoAccessLevelOnExtensionDeclaration
package extension PackageExtendedFixture {
    /// Unmarked intermediate namespace inheriting `package` from the enclosing `package extension`.
    enum Middle {
        /// A package `@Swidux` struct nested under an unmarked enum inside a `package extension`.
        @Swidux
        package nonisolated struct NestedState: Equatable, Sendable {
            package var count: Int = 8

            package init() {}
        }
    }
}

/// Internal `@usableFromInline` child state referenced from `@inlinable` helpers.
@Swidux
@usableFromInline
nonisolated struct UsableFromInlineChildState: Equatable, Sendable {
    @usableFromInline
    var value: Int = 3

    @usableFromInline
    init() {}
}

/// Internal `@usableFromInline` state with a `@Slice` child, used across modules by `@inlinable` helpers.
@Swidux
@usableFromInline
nonisolated struct UsableFromInlineParentState: Equatable, Sendable {
    @usableFromInline
    var count: Int = 5
    @usableFromInline
    @Slice var child: UsableFromInlineChildState = .init()
    var internalDetail: InternalDetail = .init()

    @usableFromInline
    init() {}
}

/// Package-scoped `@usableFromInline` state referenced from `@inlinable` package helpers.
@Swidux
@usableFromInline
package nonisolated struct PackageUsableFromInlineState: Equatable, Sendable {
    @usableFromInline
    package var count: Int = 11
    var internalDetail: InternalDetail = .init()

    @usableFromInline
    package init() {}
}

/// Container testing `@usableFromInline` propagation when a public struct lives inside an
/// `@usableFromInline` namespace.
@usableFromInline
enum UsableFromInlineNamespace {
    /// A public state inside an `@usableFromInline` container.
    @Swidux
    public nonisolated struct PublicInInlineNamespaceState: Equatable, Sendable {
        /// A public counter inside the namespace state.
        public var count: Int = 17

        /// Creates a default namespace state.
        public init() {}
    }
}

/// A public state carrying an `@usableFromInline` internal stored property.
@Swidux
public nonisolated struct PublicWithUsableFromInlineMemberState: Equatable, Sendable {
    /// An internal counter accessible from `@inlinable` helpers across modules.
    @usableFromInline
    var secretCount: Int = 21

    /// Creates a default state with an `@usableFromInline` member.
    public init() {}
}

/// Runs a store over `@usableFromInline` state from an `@inlinable` public function across modules.
@MainActor
@inlinable
public func runUsableFromInlineStoreAcrossModules() -> (count: Int, childValue: Int, observerCount: Int) {
    let store = Store<UsableFromInlineParentState, Int>(
        initialState: UsableFromInlineParentState(),
        reducer: { state, delta in
            state.count += delta
            state.child.value += delta * 2
            return nil
        }
    )
    store.send(4)
    let observer = UsableFromInlineParentState.makeObserver(from: store.state)
    return (store.count, store.child.value, observer.count)
}

/// Runs a store over a public `@Swidux` struct inside an `@usableFromInline` namespace from an
/// `@inlinable` helper across modules.
@MainActor
@inlinable
public func runInlineNamespaceStateStoreAcrossModules() -> Int {
    let store = Store<UsableFromInlineNamespace.PublicInInlineNamespaceState, Int>(
        initialState: UsableFromInlineNamespace.PublicInInlineNamespaceState(),
        reducer: { state, delta in
            state.count += delta
            return nil
        }
    )
    store.send(3)
    return store.count
}

/// Runs a store over `@usableFromInline package` state from an `@inlinable package` function across modules.
@MainActor
@inlinable
package func runPackageUsableFromInlineStoreAcrossModules() -> Int {
    let store = Store<PackageUsableFromInlineState, Int>(
        initialState: PackageUsableFromInlineState(),
        reducer: { state, delta in
            state.count += delta
            return nil
        }
    )
    store.send(6)
    return store.count
}

/// Runs a store over a public state with an `@usableFromInline` internal member across modules.
@MainActor
@inlinable
public func runPublicWithUsableFromInlineMemberAcrossModules() -> Int {
    let store = Store<PublicWithUsableFromInlineMemberState, Int>(
        initialState: PublicWithUsableFromInlineMemberState(),
        reducer: { state, delta in
            state.secretCount += delta
            return nil
        }
    )
    store.send(4)
    return store.secretCount
}
