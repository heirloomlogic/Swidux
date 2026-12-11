import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

// Macro implementations build for the host (macOS) only; when this test
// bundle compiles for another destination (the iOS-simulator CI job), the
// whole file must drop out, not just the import.
#if canImport(SwiduxMacros)
import SwiduxMacros

// MARK: - Shapes the macros can't carry

/// Declarations `@Swidux` once accepted and then either dropped silently (the
/// value reset on every pack) or expanded into code that failed only inside
/// the expansion buffer. Each must now be a pointed error on the declaration
/// the author wrote.
final class UnsupportedShapeTests: XCTestCase {
    let swidux: [String: Macro.Type] = [
        "Swidux": SwiduxMacro.self,
        "Slice": SliceMacro.self,
    ]

    // MARK: @Swidux

    func testSwiduxStoredPropertyInIfConfigIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct FlagState: Equatable, Sendable {
                var count: Int = 0
                #if DEBUG
                var overlay: Bool = false
                static var debugOnly: Int = 0
                var computed: Int { 1 }
                #endif
            }
            """,
            expandedSource: """
                struct FlagState: Equatable, Sendable {
                    var count: Int = 0
                    #if DEBUG
                    var overlay: Bool = false
                    static var debugOnly: Int = 0
                    var computed: Int { 1 }
                    #endif
                }

                @Observable
                @MainActor
                final class FlagStateObserver: Sendable {
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension FlagState: SwiduxObservable {
                    typealias Observer = FlagStateObserver

                    @MainActor
                    init(observer: FlagStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> FlagStateObserver {
                        FlagStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FlagStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.ifConfig, line: 5, column: 5)
            ],
            macros: swidux
        )
    }

    func testSwiduxTuplePatternIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct PairState: Equatable, Sendable {
                var count: Int = 0
                var (a, b): (Int, Int) = (0, 0)
            }
            """,
            expandedSource: """
                struct PairState: Equatable, Sendable {
                    var count: Int = 0
                    var (a, b): (Int, Int) = (0, 0)
                }

                @Observable
                @MainActor
                final class PairStateObserver: Sendable {
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension PairState: SwiduxObservable {
                    typealias Observer = PairStateObserver

                    @MainActor
                    init(observer: PairStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> PairStateObserver {
                        PairStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PairStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.tuple, line: 4, column: 9)
            ],
            macros: swidux
        )
    }

    func testSwiduxLazyPropertyIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct LazyState: Equatable, Sendable {
                var count: Int = 0
                lazy var cache: [Int] = []
            }
            """,
            expandedSource: """
                struct LazyState: Equatable, Sendable {
                    var count: Int = 0
                    lazy var cache: [Int] = []
                }

                @Observable
                @MainActor
                final class LazyStateObserver: Sendable {
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension LazyState: SwiduxObservable {
                    typealias Observer = LazyStateObserver

                    @MainActor
                    init(observer: LazyStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> LazyStateObserver {
                        LazyStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: LazyStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.lazy, line: 4, column: 5)
            ],
            macros: swidux
        )
    }

    func testSwiduxGenericStructIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct BoxState<Value: Equatable & Sendable>: Equatable, Sendable {
                var value: Value
            }
            """,
            expandedSource: """
                struct BoxState<Value: Equatable & Sendable>: Equatable, Sendable {
                    var value: Value
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.genericSwidux, line: 2, column: 16)
            ],
            macros: swidux
        )
    }

    // Nested, `private` is narrower than anything the peer can be declared
    // with. (At file scope it is supported: see `testSwiduxFileScopedPrivateStruct`.)
    func testSwiduxNestedPrivateStructIsDiagnosed() throws {
        assertMacroExpansion(
            """
            enum Feature {
                @Swidux
                private struct HiddenState: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                enum Feature {
                    private struct HiddenState: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.restrictedAccess,
                    line: 3,
                    column: 5,
                    fixIts: [FixItSpec(message: "Change 'private' to 'fileprivate'")]
                )
            ],
            macros: swidux
        )
    }

    // At file scope `private` and `fileprivate` both mean "this file", so the
    // peers are emitted `fileprivate` beside the struct.
    func testSwiduxFileScopedPrivateStruct() throws {
        assertMacroExpansion(
            """
            @Swidux
            private struct HiddenState: Equatable, Sendable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                private struct HiddenState: Equatable, Sendable {
                    var count: Int = 0
                }

                @Observable
                @MainActor
                fileprivate final class HiddenStateObserver: Sendable {
                    fileprivate var count: Int

                    fileprivate init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension HiddenState: SwiduxObservable {
                    fileprivate typealias Observer = HiddenStateObserver

                    @MainActor
                    fileprivate init(observer: HiddenStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> HiddenStateObserver {
                        HiddenStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: HiddenStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    fileprivate static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macros: swidux
        )
    }

    // `init(observer:)` has nothing to give a `let` without a default, so it is
    // diagnosed. The restoring initializer still initializes it, from `current`,
    // and never assigns a `let` that has a default.
    func testSwiduxUndefaultedLetIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct KeyedState: Equatable, Sendable {
                let id: UUID
                let kind: String = "doc"
                var count: Int = 0
            }
            """,
            expandedSource: """
                struct KeyedState: Equatable, Sendable {
                    let id: UUID
                    let kind: String = "doc"
                    var count: Int = 0
                }

                @Observable
                @MainActor
                final class KeyedStateObserver: Sendable {
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension KeyedState: SwiduxObservable {
                    typealias Observer = KeyedStateObserver

                    @MainActor
                    init(observer: KeyedStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> KeyedStateObserver {
                        KeyedStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: KeyedStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                        self.id = current.id
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.letDefault, line: 3, column: 9)
            ],
            macros: swidux
        )
    }

    func testSliceOnUnnamedTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct HostState: Equatable, Sendable {
                @Slice var child: ChildState? = nil
            }
            """,
            expandedSource: """
                struct HostState: Equatable, Sendable {
                    var child: ChildState? = nil
                }

                @Observable
                @MainActor
                final class HostStateObserver: Sendable {
                    var child: ChildState?

                    init(child: ChildState? = nil) {
                        self.child = child
                    }
                }

                extension HostState: SwiduxObservable {
                    typealias Observer = HostStateObserver

                    @MainActor
                    init(observer: HostStateObserver) {
                        self.child = observer.child
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> HostStateObserver {
                        HostStateObserver(
                            child: state.child
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HostStateObserver) {
                        observer.child = snapshot.child
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.child = SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceType, line: 3, column: 23)
            ],
            macros: swidux
        )
    }

    // A default is copied into the observer's initializer, outside the struct:
    // a bare nested name doesn't resolve there, and `Self` names the observer.
    func testNestedNameAndSelfInDefaultAreDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct PhaseState: Equatable, Sendable {
                enum Phase: Equatable, Sendable { case idle }
                static let defaultLimit: Int = 3
                var phase: PhaseState.Phase = Phase.idle
                var limit: Int = Self.defaultLimit
                var other: PhaseState.Phase = PhaseState.Phase.idle
            }
            """,
            expandedSource: """
                struct PhaseState: Equatable, Sendable {
                    enum Phase: Equatable, Sendable { case idle 
                }
                    static let defaultLimit: Int = 3
                    var phase: PhaseState.Phase = Phase.idle
                    var limit: Int = Self.defaultLimit
                    var other: PhaseState.Phase = PhaseState.Phase.idle
                }

                @Observable
                @MainActor
                final class PhaseStateObserver: Sendable {
                    var phase: PhaseState.Phase
                    var limit: Int
                    var other: PhaseState.Phase

                    init(phase: PhaseState.Phase = Phase.idle, limit: Int = Self.defaultLimit, \
                other: PhaseState.Phase = PhaseState.Phase.idle) {
                        self.phase = phase
                        self.limit = limit
                        self.other = other
                    }
                }

                extension PhaseState: SwiduxObservable {
                    typealias Observer = PhaseStateObserver

                    @MainActor
                    init(observer: PhaseStateObserver) {
                        self.phase = observer.phase
                        self.limit = observer.limit
                        self.other = observer.other
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> PhaseStateObserver {
                        PhaseStateObserver(
                            phase: state.phase,
                            limit: state.limit,
                            other: state.other
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PhaseStateObserver) {
                        observer.phase = snapshot.phase
                        observer.limit = snapshot.limit
                        observer.other = snapshot.other
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = SwiduxRestore.restored(current.phase, from: snapshot.phase)
                        self.limit = SwiduxRestore.restored(current.limit, from: snapshot.limit)
                        self.other = SwiduxRestore.restored(current.other, from: snapshot.other)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.nested("Phase", in: "PhaseState"),
                    line: 5,
                    column: 35,
                    fixIts: [FixItSpec(message: "Qualify with 'PhaseState.Phase'")]
                ),
                DiagnosticSpec(
                    message: Message.selfDefault("PhaseState"),
                    line: 6,
                    column: 22,
                    fixIts: [FixItSpec(message: "Replace 'Self' with 'PhaseState'")]
                ),
            ],
            macros: swidux
        )
    }

    // MARK: Audit Regressions

    func testSwiduxInsidePrivateInnerContainerIsDiagnosed() throws {
        assertMacroExpansion(
            """
            enum Outer {
                private enum Inner {
                    @Swidux
                    public struct State: Equatable, Sendable {
                        public var count: Int = 0
                    }
                }
            }
            """,
            expandedSource: """
                enum Outer {
                    private enum Inner {
                        public struct State: Equatable, Sendable {
                            public var count: Int = 0
                        }
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.restrictedContainer, line: 4, column: 16)
            ],
            macros: swidux
        )
    }

    func testSwiduxLetBindingInIfConfigIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct FlagState: Equatable, Sendable {
                var count: Int = 0
                #if DEBUG
                let token: String
                let debugTag: String = "dbg"
                #endif
            }
            """,
            expandedSource: """
                struct FlagState: Equatable, Sendable {
                    var count: Int = 0
                    #if DEBUG
                    let token: String
                    let debugTag: String = "dbg"
                    #endif
                }

                @Observable
                @MainActor
                final class FlagStateObserver: Sendable {
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension FlagState: SwiduxObservable {
                    typealias Observer = FlagStateObserver

                    @MainActor
                    init(observer: FlagStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> FlagStateObserver {
                        FlagStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FlagStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.ifConfig, line: 5, column: 5),
                DiagnosticSpec(message: Message.ifConfig, line: 6, column: 5),
            ],
            macros: swidux
        )
    }

    func testSlicePropertyShadowingTypeNameIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct HostState: Equatable, Sendable {
                @Slice var ChildState: ChildState = .init()
            }
            """,
            expandedSource: """
                struct HostState: Equatable, Sendable {
                    var ChildState: ChildState = .init()
                }

                @Observable
                @MainActor
                final class HostStateObserver: Sendable {
                    let ChildState: ChildState.Observer

                    init(ChildState: ChildState.Observer = ChildState.makeObserver(from: .init())) {
                        self.ChildState = ChildState
                    }
                }

                extension HostState: SwiduxObservable {
                    typealias Observer = HostStateObserver

                    @MainActor
                    init(observer: HostStateObserver) {
                        self.ChildState = ChildState(observer: observer.ChildState)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> HostStateObserver {
                        HostStateObserver(
                            ChildState: ChildState.makeObserver(from: state.ChildState)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HostStateObserver) {
                        ChildState.apply(snapshot.ChildState, to: observer.ChildState)
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.ChildState = SwiduxRestore.restored(current.ChildState, from: snapshot.ChildState)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceShadows("ChildState"), line: 3, column: 16)
            ],
            macros: swidux
        )
    }

    func testSliceDefaultReferencingSelfOrNestedTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct SliceDefaultState: Equatable, Sendable {
                enum Phase: Equatable, Sendable {
                    case idle
                }
                static let fallback: ChildState = .init()
                @Slice var first: ChildState = Self.fallback
                @Slice var second: ChildState = ChildState(phase: Phase.idle)
            }
            """,
            expandedSource: """
                struct SliceDefaultState: Equatable, Sendable {
                    enum Phase: Equatable, Sendable {
                        case idle
                    }
                    static let fallback: ChildState = .init()
                    var first: ChildState = Self.fallback
                    var second: ChildState = ChildState(phase: Phase.idle)
                }

                @Observable
                @MainActor
                final class SliceDefaultStateObserver: Sendable {
                    let first: ChildState.Observer
                    let second: ChildState.Observer

                    init(first: ChildState.Observer = ChildState.makeObserver(from: Self.fallback), \
                second: ChildState.Observer = ChildState.makeObserver(from: ChildState(phase: Phase.idle))) {
                        self.first = first
                        self.second = second
                    }
                }

                extension SliceDefaultState: SwiduxObservable {
                    typealias Observer = SliceDefaultStateObserver

                    @MainActor
                    init(observer: SliceDefaultStateObserver) {
                        self.first = ChildState(observer: observer.first)
                        self.second = ChildState(observer: observer.second)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> SliceDefaultStateObserver {
                        SliceDefaultStateObserver(
                            first: ChildState.makeObserver(from: state.first),
                            second: ChildState.makeObserver(from: state.second)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SliceDefaultStateObserver) {
                        ChildState.apply(snapshot.first, to: observer.first)
                        ChildState.apply(snapshot.second, to: observer.second)
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.first = SwiduxRestore.restored(current.first, from: snapshot.first)
                        self.second = SwiduxRestore.restored(current.second, from: snapshot.second)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.nested("Phase", in: "SliceDefaultState"),
                    line: 8,
                    column: 55,
                    fixIts: [FixItSpec(message: "Qualify with 'SliceDefaultState.Phase'")]
                ),
                DiagnosticSpec(
                    message: Message.selfDefault("SliceDefaultState"),
                    line: 7,
                    column: 36,
                    fixIts: [FixItSpec(message: "Replace 'Self' with 'SliceDefaultState'")]
                ),
            ],
            macros: swidux
        )
    }

    func testEnclosingGenericContainersAreDiagnosed() throws {
        assertMacroExpansion(
            """
            struct GenericBox<T> {
                @Swidux
                struct Inner: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                struct GenericBox<T> {
                    struct Inner: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.enclosingGeneric, line: 1, column: 18)
            ],
            macros: swidux
        )

        assertMacroExpansion(
            """
            enum GenericSpace<T> {
                @Swidux
                struct Inner: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                enum GenericSpace<T> {
                    struct Inner: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.enclosingGeneric, line: 1, column: 18)
            ],
            macros: swidux
        )

        assertMacroExpansion(
            """
            actor GenericWorker<T> {
                @Swidux
                struct Inner: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                actor GenericWorker<T> {
                    struct Inner: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.enclosingGeneric, line: 1, column: 20)
            ],
            macros: swidux
        )

        assertMacroExpansion(
            """
            extension Box where Value: Equatable {
                @Swidux
                struct Inner: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                extension Box where Value: Equatable {
                    struct Inner: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.enclosingGeneric, line: 1, column: 15)
            ],
            macros: swidux
        )
    }

    func testLocalScopeStructIsDiagnosed() throws {
        assertMacroExpansion(
            """
            func makeState() {
                @Swidux
                struct LocalState: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                func makeState() {
                    struct LocalState: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.localScope, line: 3, column: 5)
            ],
            macros: swidux
        )
    }

    func testMainActorIsolatedStructIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @MainActor
            @Swidux
            struct ActorState: Equatable, Sendable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                @MainActor
                struct ActorState: Equatable, Sendable {
                    var count: Int = 0
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.mainActor, line: 1, column: 1)
            ],
            macros: swidux
        )
    }

    func testBareStaticMemberInDefaultIsDiagnosedWithFixIt() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct StaticDefaultState: Equatable, Sendable {
                static let initial: Int = 42
                var count: Int = initial
            }
            """,
            expandedSource: """
                struct StaticDefaultState: Equatable, Sendable {
                    static let initial: Int = 42
                    var count: Int = initial
                }

                @Observable
                @MainActor
                final class StaticDefaultStateObserver: Sendable {
                    var count: Int

                    init() {
                        self.count = initial
                    }

                    init(count: Int) {
                        self.count = count
                    }
                }

                extension StaticDefaultState: SwiduxObservable {
                    typealias Observer = StaticDefaultStateObserver

                    @MainActor
                    init(observer: StaticDefaultStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> StaticDefaultStateObserver {
                        StaticDefaultStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: StaticDefaultStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Static member 'initial' in a default value must be written as 'StaticDefaultState.initial'; the generated observer's initializer is emitted outside 'StaticDefaultState'",
                    line: 4,
                    column: 22,
                    fixIts: [FixItSpec(message: "Qualify with 'StaticDefaultState.initial'")]
                )
            ],
            macros: swidux
        )
    }

    func testPrivateNestedTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct OuterState: Equatable, Sendable {
                private enum Phase: Equatable, Sendable {
                    case idle
                }
                var phase: OuterState.Phase = .idle
            }
            """,
            expandedSource: """
                struct OuterState: Equatable, Sendable {
                    private enum Phase: Equatable, Sendable {
                        case idle
                    }
                    var phase: OuterState.Phase = .idle
                }

                @Observable
                @MainActor
                final class OuterStateObserver: Sendable {
                    var phase: OuterState.Phase

                    init(phase: OuterState.Phase = .idle) {
                        self.phase = phase
                    }
                }

                extension OuterState: SwiduxObservable {
                    typealias Observer = OuterStateObserver

                    @MainActor
                    init(observer: OuterStateObserver) {
                        self.phase = observer.phase
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> OuterStateObserver {
                        OuterStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: OuterStateObserver) {
                        observer.phase = snapshot.phase
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = SwiduxRestore.restored(current.phase, from: snapshot.phase)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Phase' is private and inaccessible from the generated 'OuterStateObserver' peer in the same file; widen 'Phase' to fileprivate or internal",
                    line: 6,
                    column: 16
                )
            ],
            macros: swidux
        )
    }

    func testNestedTypeInsideIfConfigIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ConditionalTypeState: Equatable, Sendable {
                #if DEBUG
                enum Mode: Equatable, Sendable {
                    case fast
                }
                #endif
                var mode: Mode = .fast
            }
            """,
            expandedSource: """
                struct ConditionalTypeState: Equatable, Sendable {
                    #if DEBUG
                    enum Mode: Equatable, Sendable {
                        case fast
                    }
                    #endif
                    var mode: Mode = .fast
                }

                @Observable
                @MainActor
                final class ConditionalTypeStateObserver: Sendable {
                    var mode: Mode

                    init(mode: Mode = .fast) {
                        self.mode = mode
                    }
                }

                extension ConditionalTypeState: SwiduxObservable {
                    typealias Observer = ConditionalTypeStateObserver

                    @MainActor
                    init(observer: ConditionalTypeStateObserver) {
                        self.mode = observer.mode
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ConditionalTypeStateObserver {
                        ConditionalTypeStateObserver(
                            mode: state.mode
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ConditionalTypeStateObserver) {
                        observer.mode = snapshot.mode
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.mode = SwiduxRestore.restored(current.mode, from: snapshot.mode)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.nested("Mode", in: "ConditionalTypeState"),
                    line: 8,
                    column: 15,
                    fixIts: [FixItSpec(message: "Qualify with 'ConditionalTypeState.Mode'")]
                )
            ],
            macros: swidux
        )
    }

    func testSliceMisuseAndOtherModuleSliceAndShadowing() throws {
        assertMacroExpansion(
            """
            struct MisusedSliceHolder {
                @Slice let fixed: ChildState = .init()
                @Slice static var shared: ChildState = .init()
                @Slice var computed: ChildState { ChildState() }
            }
            """,
            expandedSource: """
                struct MisusedSliceHolder {
                    let fixed: ChildState = .init()
                    static var shared: ChildState = .init()
                    var computed: ChildState { ChildState() }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceMisused, line: 2, column: 5),
                DiagnosticSpec(message: Message.sliceMisused, line: 3, column: 5),
                DiagnosticSpec(message: Message.sliceMisused, line: 4, column: 5),
            ],
            macros: swidux
        )

        assertMacroExpansion(
            """
            @Swidux
            struct ForeignSliceState: Equatable, Sendable {
                @Other.Slice var child: ChildState = .init()
            }
            """,
            expandedSource: """
                struct ForeignSliceState: Equatable, Sendable {
                    @Other.Slice var child: ChildState = .init()
                }

                @Observable
                @MainActor
                final class ForeignSliceStateObserver: Sendable {
                    var child: ChildState

                    init(child: ChildState = .init()) {
                        self.child = child
                    }
                }

                extension ForeignSliceState: SwiduxObservable {
                    typealias Observer = ForeignSliceStateObserver

                    @MainActor
                    init(observer: ForeignSliceStateObserver) {
                        self.child = observer.child
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ForeignSliceStateObserver {
                        ForeignSliceStateObserver(
                            child: state.child
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ForeignSliceStateObserver) {
                        observer.child = snapshot.child
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.child = SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            macros: swidux
        )

        assertMacroExpansion(
            """
            @Swidux
            struct ShadowQualifierState: Equatable, Sendable {
                @Slice var Feature: OtherState = .init()
                @Slice var sub: Feature.ChildState = .init()
            }
            """,
            expandedSource: """
                struct ShadowQualifierState: Equatable, Sendable {
                    var Feature: OtherState = .init()
                    var sub: Feature.ChildState = .init()
                }

                @Observable
                @MainActor
                final class ShadowQualifierStateObserver: Sendable {
                    let Feature: OtherState.Observer
                    let sub: Feature.ChildState.Observer

                    init(Feature: OtherState.Observer = OtherState.makeObserver(from: .init()), sub: \
                Feature.ChildState.Observer = Feature.ChildState.makeObserver(from: .init())) {
                        self.Feature = Feature
                        self.sub = sub
                    }
                }

                extension ShadowQualifierState: SwiduxObservable {
                    typealias Observer = ShadowQualifierStateObserver

                    @MainActor
                    init(observer: ShadowQualifierStateObserver) {
                        self.Feature = OtherState(observer: observer.Feature)
                        self.sub = Feature.ChildState(observer: observer.sub)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ShadowQualifierStateObserver {
                        ShadowQualifierStateObserver(
                            Feature: OtherState.makeObserver(from: state.Feature),
                            sub: Feature.ChildState.makeObserver(from: state.sub)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ShadowQualifierStateObserver) {
                        OtherState.apply(snapshot.Feature, to: observer.Feature)
                        Feature.ChildState.apply(snapshot.sub, to: observer.sub)
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.Feature = SwiduxRestore.restored(current.Feature, from: snapshot.Feature)
                        self.sub = SwiduxRestore.restored(current.sub, from: snapshot.sub)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Property 'Feature' shadows 'Feature.ChildState' inside generated observer initializers and methods; rename 'Feature'",
                    line: 3,
                    column: 16
                )
            ],
            macros: swidux
        )
    }

    func testObservableStorageCollisionsAreDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct CollisionState: Equatable, Sendable {
                var _count: Int = 0
                var count: Int = 0
                var `_$observationRegistrar`: Int = 0
            }
            """,
            expandedSource: """
                struct CollisionState: Equatable, Sendable {
                    var _count: Int = 0
                    var count: Int = 0
                    var `_$observationRegistrar`: Int = 0
                }

                @Observable
                @MainActor
                final class CollisionStateObserver: Sendable {
                    var _count: Int
                    var count: Int
                    var `_$observationRegistrar`: Int

                    init(_count: Int = 0, count: Int = 0, `_$observationRegistrar`: Int = 0) {
                        self._count = _count
                        self.count = count
                        self.`_$observationRegistrar` = `_$observationRegistrar`
                    }
                }

                extension CollisionState: SwiduxObservable {
                    typealias Observer = CollisionStateObserver

                    @MainActor
                    init(observer: CollisionStateObserver) {
                        self._count = observer._count
                        self.count = observer.count
                        self.`_$observationRegistrar` = observer.`_$observationRegistrar`
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> CollisionStateObserver {
                        CollisionStateObserver(
                            _count: state._count,
                            count: state.count,
                            _$observationRegistrar: state.`_$observationRegistrar`
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CollisionStateObserver) {
                        observer._count = snapshot._count
                        observer.count = snapshot.count
                        observer.`_$observationRegistrar` = snapshot.`_$observationRegistrar`
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self._count = SwiduxRestore.restored(current._count, from: snapshot._count)
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                        self.`_$observationRegistrar` = SwiduxRestore.restored(current.`_$observationRegistrar`, from: \
                snapshot.`_$observationRegistrar`)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Property '_$observationRegistrar' collides with storage synthesized by @Observable on the generated observer class; rename '_$observationRegistrar'",
                    line: 5,
                    column: 9
                ),
                DiagnosticSpec(
                    message:
                        "Property '_count' collides with storage synthesized by @Observable on the generated observer class; rename '_count'",
                    line: 4,
                    column: 9
                ),
            ],
            macros: swidux
        )
    }

    func testNestedFileprivateStructGeneratesFileprivatePeers() throws {
        assertMacroExpansion(
            """
            enum Container {
                @Swidux
                fileprivate struct Inner: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                enum Container {
                    fileprivate struct Inner: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    fileprivate final class InnerObserver: Sendable {
                        fileprivate var count: Int

                        fileprivate init(count: Int = 0) {
                            self.count = count
                        }
                    }
                }

                extension Container.Inner: SwiduxObservable {
                    fileprivate typealias Observer = Container.InnerObserver

                    @MainActor
                    fileprivate init(observer: Container.InnerObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> Container.InnerObserver {
                        Container.InnerObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: Container.InnerObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    fileprivate static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macros: swidux
        )
    }

    func testGenericNestedTypeFixItPreservesGenericArguments() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct BoxedState: Equatable, Sendable {
                struct Box<T: Equatable & Sendable>: Equatable, Sendable {
                    var value: T
                }
                var item: Box<Int> = .init(value: 1)
            }
            """,
            expandedSource: """
                struct BoxedState: Equatable, Sendable {
                    struct Box<T: Equatable & Sendable>: Equatable, Sendable {
                        var value: T
                    }
                    var item: Box<Int> = .init(value: 1)
                }

                @Observable
                @MainActor
                final class BoxedStateObserver: Sendable {
                    var item: Box<Int>

                    init(item: Box<Int> = .init(value: 1)) {
                        self.item = item
                    }
                }

                extension BoxedState: SwiduxObservable {
                    typealias Observer = BoxedStateObserver

                    @MainActor
                    init(observer: BoxedStateObserver) {
                        self.item = observer.item
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> BoxedStateObserver {
                        BoxedStateObserver(
                            item: state.item
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: BoxedStateObserver) {
                        observer.item = snapshot.item
                    }

                    @MainActor
                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.item = SwiduxRestore.restored(current.item, from: snapshot.item)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.nested("Box", in: "BoxedState"),
                    line: 6,
                    column: 15,
                    fixIts: [FixItSpec(message: "Qualify with 'BoxedState.Box'")]
                )
            ],
            macros: swidux,
            fixedSource: """
                @Swidux
                struct BoxedState: Equatable, Sendable {
                    struct Box<T: Equatable & Sendable>: Equatable, Sendable {
                        var value: T
                    }
                    var item: BoxedState.Box<Int> = .init(value: 1)
                }
                """
        )
    }
}

/// The diagnostic texts, spelled once so each test reads as its shape.
private enum Message {
    static let ifConfig =
        "Stored properties inside #if are not supported; they are invisible to the macro, so their values would silently reset instead of being observed. Declare the property unconditionally and move the #if into its type or value"
    static let tuple =
        "Declare each stored property with a plain name (var a: Int); a tuple-pattern property is invisible to the macro, so its values would silently reset instead of being observed"
    static let lazy =
        "lazy stored properties are not supported; the generated code reads every stored property from an immutable value, which can't run a lazy initializer. Store the value eagerly or make it computed"
    static let genericSwidux =
        "@Swidux can't be applied to a generic struct; the generated peer is a separate declaration that can't name the struct's generic parameters. Hand-write the SwiduxObservable conformance instead"
    static let sliceType =
        "@Slice requires the property's type to name a @Swidux struct directly (UIState or Feature.UIState), not an optional, collection, or generic type"
    static let letDefault =
        "A let without a default can't be rebuilt by the generated init(observer:), which reads only the var properties the observer mirrors; give it a default, or make it a var"
    static let restrictedAccess =
        "@Swidux can't be applied to a nested private struct; the generated peer declarations must name its type from outside it. Make the struct fileprivate or wider"
    static let restrictedContainer =
        "@Swidux can't be applied inside a private nested type; the generated extension must name it from file scope. Make the enclosing type fileprivate or wider"
    static let enclosingGeneric =
        "@Swidux can't be applied inside a generic container; the generated extension can't name the enclosing type's generic parameters. Hand-write the SwiduxObservable conformance instead"
    static let localScope =
        "@Swidux can only be applied to types declared at file scope or nested inside another type, not inside a function or closure"
    static let mainActor =
        "@Swidux state structs cannot be marked @MainActor; mark the struct 'nonisolated' so it can cross the MainActor boundary in Store"
    static let sliceMisused = "@Slice can only be applied to a stored instance 'var' property"

    static func sliceShadows(_ name: String) -> String {
        "@Slice property '\(name)' cannot share the same name as its type '\(name)'; the generated init(observer:) refers to the type by name. Rename the property"
    }

    static func nested(_ name: String, in enclosing: String) -> String {
        "Nested type '\(name)' must be written with its qualified name '\(enclosing).\(name)'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve"
    }

    static func selfDefault(_ enclosing: String) -> String {
        "'Self' in a property's type or default value must be written as '\(enclosing)'; the generated observer class is emitted outside the struct, where Self doesn't refer to it"
    }
}
#endif
