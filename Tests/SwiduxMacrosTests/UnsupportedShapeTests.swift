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
                    fileprivate(set) var count: Int

                    fileprivate init(count: Int) {
                        self.count = count
                    }
                }

                extension FlagState: SwiduxObservable {
                    typealias Observer = FlagStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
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
                    fileprivate(set) var count: Int

                    fileprivate init(count: Int) {
                        self.count = count
                    }
                }

                extension PairState: SwiduxObservable {
                    typealias Observer = PairStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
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
                    fileprivate(set) var count: Int

                    fileprivate init(count: Int) {
                        self.count = count
                    }
                }

                extension LazyState: SwiduxObservable {
                    typealias Observer = LazyStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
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

                    fileprivate init(count: Int) {
                        self.count = count
                    }
                }

                extension HiddenState: SwiduxObservable {
                    fileprivate typealias Observer = HiddenStateObserver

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

                    fileprivate static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macros: swidux
        )
    }

    // Leaf `let` properties emit `fileprivate(set) var` on the observer so
    // replacing the parent slice or root struct updates observation. The
    // restoring initializer restores undefaulted `let`s via `_SwiduxRestore`,
    // while skipping `let`s that have an inline default value.
    func testSwiduxTypedLetsExpandWithoutDiagnosticsAndUntypedLetIsDiagnosed() throws {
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
                    fileprivate(set) var id: UUID
                    fileprivate(set) var kind: String
                    fileprivate(set) var count: Int

                    fileprivate init(id: UUID, kind: String, count: Int) {
                        self.id = id
                        self.kind = kind
                        self.count = count
                    }
                }

                extension KeyedState: SwiduxObservable {
                    typealias Observer = KeyedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> KeyedStateObserver {
                        KeyedStateObserver(
                            id: state.id,
                            kind: state.kind,
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: KeyedStateObserver) {
                        observer.id = snapshot.id
                        observer.kind = snapshot.kind
                        observer.count = snapshot.count
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.id = _SwiduxRestore.restored(current.id, from: snapshot.id)
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macros: swidux
        )

        assertMacroExpansion(
            """
            @Swidux
            struct UntypedLetState: Equatable, Sendable {
                let inferred = 1
            }
            """,
            expandedSource: """
                struct UntypedLetState: Equatable, Sendable {
                    let inferred = 1
                }

                @Observable
                @MainActor
                final class UntypedLetStateObserver: Sendable {

                }

                extension UntypedLetState: SwiduxObservable {
                    typealias Observer = UntypedLetStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> UntypedLetStateObserver {
                        UntypedLetStateObserver(

                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: UntypedLetStateObserver) {

                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {

                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would not be observed or restored on undo",
                    line: 3,
                    column: 9
                )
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
                    fileprivate(set) var child: ChildState?

                    fileprivate init(child: ChildState?) {
                        self.child = child
                    }
                }

                extension HostState: SwiduxObservable {
                    typealias Observer = HostStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceType, line: 3, column: 23)
            ],
            macros: swidux
        )
    }

    // Defaults are never copied into the generated observer initializer, so bare
    // nested names and `Self` in default expressions need no diagnostics.
    func testNestedNameAndSelfInDefaultExpandCleanly() throws {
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
                    fileprivate(set) var phase: PhaseState.Phase
                    fileprivate(set) var limit: Int
                    fileprivate(set) var other: PhaseState.Phase

                    fileprivate init(phase: PhaseState.Phase, limit: Int, other: PhaseState.Phase) {
                        self.phase = phase
                        self.limit = limit
                        self.other = other
                    }
                }

                extension PhaseState: SwiduxObservable {
                    typealias Observer = PhaseStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = _SwiduxRestore.restored(current.phase, from: snapshot.phase)
                        self.limit = _SwiduxRestore.restored(current.limit, from: snapshot.limit)
                        self.other = _SwiduxRestore.restored(current.other, from: snapshot.other)
                    }
                }
                """,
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
                    fileprivate(set) var count: Int

                    fileprivate init(count: Int) {
                        self.count = count
                    }
                }

                extension FlagState: SwiduxObservable {
                    typealias Observer = FlagStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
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

    func testSlicePropertyMatchingTypeNameExpandsCleanly() throws {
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

                    fileprivate init(ChildState: ChildState.Observer) {
                        self.ChildState = ChildState
                    }
                }

                extension HostState: SwiduxObservable {
                    typealias Observer = HostStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> HostStateObserver {
                        HostStateObserver(
                            ChildState: Swift.type(of: state.ChildState).makeObserver(from: state.ChildState)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HostStateObserver) {
                        Swift.type(of: snapshot.ChildState).apply(snapshot.ChildState, to: observer.ChildState)
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.ChildState = _SwiduxRestore.restored(current.ChildState, from: snapshot.ChildState)
                    }
                }
                """,
            diagnostics: [],
            macros: swidux
        )
    }

    func testSliceDefaultReferencingSelfOrNestedTypeExpandsCleanly() throws {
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

                    fileprivate init(first: ChildState.Observer, second: ChildState.Observer) {
                        self.first = first
                        self.second = second
                    }
                }

                extension SliceDefaultState: SwiduxObservable {
                    typealias Observer = SliceDefaultStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SliceDefaultStateObserver {
                        SliceDefaultStateObserver(
                            first: Swift.type(of: state.first).makeObserver(from: state.first),
                            second: Swift.type(of: state.second).makeObserver(from: state.second)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SliceDefaultStateObserver) {
                        Swift.type(of: snapshot.first).apply(snapshot.first, to: observer.first)
                        Swift.type(of: snapshot.second).apply(snapshot.second, to: observer.second)
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.first = _SwiduxRestore.restored(current.first, from: snapshot.first)
                        self.second = _SwiduxRestore.restored(current.second, from: snapshot.second)
                    }
                }
                """,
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

    func testBareStaticMemberInDefaultExpandsCleanly() throws {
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
                    fileprivate(set) var count: Int

                    fileprivate init(count: Int) {
                        self.count = count
                    }
                }

                extension StaticDefaultState: SwiduxObservable {
                    typealias Observer = StaticDefaultStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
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
                    fileprivate(set) var phase: OuterState.Phase

                    fileprivate init(phase: OuterState.Phase) {
                        self.phase = phase
                    }
                }

                extension OuterState: SwiduxObservable {
                    typealias Observer = OuterStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = _SwiduxRestore.restored(current.phase, from: snapshot.phase)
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

        assertMacroExpansion(
            """
            @Swidux
            struct SelfQualifiedPrivateState: Equatable, Sendable {
                private enum Phase: Equatable, Sendable {
                    case idle
                }
                var phase: Self.Phase = .idle
            }
            """,
            expandedSource: """
                struct SelfQualifiedPrivateState: Equatable, Sendable {
                    private enum Phase: Equatable, Sendable {
                        case idle
                    }
                    var phase: Self.Phase = .idle
                }

                @Observable
                @MainActor
                final class SelfQualifiedPrivateStateObserver: Sendable {
                    fileprivate(set) var phase: SelfQualifiedPrivateState.Phase

                    fileprivate init(phase: SelfQualifiedPrivateState.Phase) {
                        self.phase = phase
                    }
                }

                extension SelfQualifiedPrivateState: SwiduxObservable {
                    typealias Observer = SelfQualifiedPrivateStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SelfQualifiedPrivateStateObserver {
                        SelfQualifiedPrivateStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SelfQualifiedPrivateStateObserver) {
                        observer.phase = snapshot.phase
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = _SwiduxRestore.restored(current.phase, from: snapshot.phase)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Phase' is private and inaccessible from the generated 'SelfQualifiedPrivateStateObserver' peer in the same file; widen 'Phase' to fileprivate or internal",
                    line: 6,
                    column: 16
                )
            ],
            macros: swidux
        )

        assertMacroExpansion(
            """
            enum Outer {
                @Swidux
                struct InnerState: Equatable, Sendable {
                    private enum Phase: Equatable, Sendable {
                        case idle
                    }
                    var phase: Outer.InnerState.Phase = .idle
                }
            }
            """,
            expandedSource: """
                enum Outer {
                    struct InnerState: Equatable, Sendable {
                        private enum Phase: Equatable, Sendable {
                            case idle
                        }
                        var phase: Outer.InnerState.Phase = .idle
                    }

                    @Observable
                    @MainActor
                    final class InnerStateObserver: Sendable {
                        fileprivate(set) var phase: Outer.InnerState.Phase

                        fileprivate init(phase: Outer.InnerState.Phase) {
                            self.phase = phase
                        }
                    }
                }

                extension Outer.InnerState: SwiduxObservable {
                    typealias Observer = Outer.InnerStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Outer.InnerStateObserver {
                        Outer.InnerStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Outer.InnerStateObserver) {
                        observer.phase = snapshot.phase
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = _SwiduxRestore.restored(current.phase, from: snapshot.phase)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Phase' is private and inaccessible from the generated 'InnerStateObserver' peer in the same file; widen 'Phase' to fileprivate or internal",
                    line: 7,
                    column: 20
                )
            ],
            macros: swidux
        )
    }

    func testNestedTypeInsideIfConfigIsAutoQualified() throws {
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
                    fileprivate(set) var mode: ConditionalTypeState.Mode

                    fileprivate init(mode: ConditionalTypeState.Mode) {
                        self.mode = mode
                    }
                }

                extension ConditionalTypeState: SwiduxObservable {
                    typealias Observer = ConditionalTypeStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.mode = _SwiduxRestore.restored(current.mode, from: snapshot.mode)
                    }
                }
                """,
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
            struct SwiduxLetSliceState: Equatable, Sendable {
                @Slice let fixed: ChildState = .init()
            }
            """,
            expandedSource: """
                struct SwiduxLetSliceState: Equatable, Sendable {
                    let fixed: ChildState = .init()
                }

                @Observable
                @MainActor
                final class SwiduxLetSliceStateObserver: Sendable {
                    fileprivate(set) var fixed: ChildState

                    fileprivate init(fixed: ChildState) {
                        self.fixed = fixed
                    }
                }

                extension SwiduxLetSliceState: SwiduxObservable {
                    typealias Observer = SwiduxLetSliceStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SwiduxLetSliceStateObserver {
                        SwiduxLetSliceStateObserver(
                            fixed: state.fixed
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SwiduxLetSliceStateObserver) {
                        observer.fixed = snapshot.fixed
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {

                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceMisused, line: 3, column: 5)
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
                    fileprivate(set) var child: ChildState

                    fileprivate init(child: ChildState) {
                        self.child = child
                    }
                }

                extension ForeignSliceState: SwiduxObservable {
                    typealias Observer = ForeignSliceStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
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

                    fileprivate init(Feature: OtherState.Observer, sub: Feature.ChildState.Observer) {
                        self.Feature = Feature
                        self.sub = sub
                    }
                }

                extension ShadowQualifierState: SwiduxObservable {
                    typealias Observer = ShadowQualifierStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ShadowQualifierStateObserver {
                        ShadowQualifierStateObserver(
                            Feature: Swift.type(of: state.Feature).makeObserver(from: state.Feature),
                            sub: Swift.type(of: state.sub).makeObserver(from: state.sub)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ShadowQualifierStateObserver) {
                        Swift.type(of: snapshot.Feature).apply(snapshot.Feature, to: observer.Feature)
                        Swift.type(of: snapshot.sub).apply(snapshot.sub, to: observer.sub)
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.Feature = _SwiduxRestore.restored(current.Feature, from: snapshot.Feature)
                        self.sub = _SwiduxRestore.restored(current.sub, from: snapshot.sub)
                    }
                }
                """,
            diagnostics: [],
            macros: swidux
        )
    }

    func testSwiftPropertyWithSliceIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct SwiftModuleShadowState: Equatable, Sendable {
                var Swift: String = ""
                @Slice var child: ChildState = .init()
            }
            """,
            expandedSource: """
                struct SwiftModuleShadowState: Equatable, Sendable {
                    var Swift: String = ""
                    var child: ChildState = .init()
                }

                @Observable
                @MainActor
                final class SwiftModuleShadowStateObserver: Sendable {
                    fileprivate(set) var Swift: String
                    let child: ChildState.Observer

                    fileprivate init(Swift: String, child: ChildState.Observer) {
                        self.Swift = Swift
                        self.child = child
                    }
                }

                extension SwiftModuleShadowState: SwiduxObservable {
                    typealias Observer = SwiftModuleShadowStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SwiftModuleShadowStateObserver {
                        SwiftModuleShadowStateObserver(
                            Swift: state.Swift,
                            child: Swift.type(of: state.child).makeObserver(from: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SwiftModuleShadowStateObserver) {
                        observer.Swift = snapshot.Swift
                        Swift.type(of: snapshot.child).apply(snapshot.child, to: observer.child)
                    }

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.Swift = _SwiduxRestore.restored(current.Swift, from: snapshot.Swift)
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Property 'Swift' shadows the 'Swift' module inside generated '@Slice' methods ('Swift.type(of:)'); rename 'Swift'",
                    line: 3,
                    column: 9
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
                    fileprivate(set) var _count: Int
                    fileprivate(set) var count: Int
                    fileprivate(set) var `_$observationRegistrar`: Int

                    fileprivate init(_count: Int, count: Int, `_$observationRegistrar`: Int) {
                        self._count = _count
                        self.count = count
                        self.`_$observationRegistrar` = `_$observationRegistrar`
                    }
                }

                extension CollisionState: SwiduxObservable {
                    typealias Observer = CollisionStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self._count = _SwiduxRestore.restored(current._count, from: snapshot._count)
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                        self.`_$observationRegistrar` = _SwiduxRestore.restored(current.`_$observationRegistrar`, \
                from: \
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

                        fileprivate init(count: Int) {
                            self.count = count
                        }
                    }
                }

                extension Container.Inner: SwiduxObservable {
                    fileprivate typealias Observer = Container.InnerObserver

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

                    fileprivate static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macros: swidux
        )
    }

    func testGenericNestedTypeAutoQualificationPreservesGenericArguments() throws {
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
                    fileprivate(set) var item: BoxedState.Box<Int>

                    fileprivate init(item: BoxedState.Box<Int>) {
                        self.item = item
                    }
                }

                extension BoxedState: SwiduxObservable {
                    typealias Observer = BoxedStateObserver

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

                    static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.item = _SwiduxRestore.restored(current.item, from: snapshot.item)
                    }
                }
                """,
            macros: swidux
        )
    }
}

/// The diagnostic texts, spelled once so each test reads as its shape.
private enum Message {
    static let ifConfig =
        "Stored properties inside #if are not supported; they are invisible to the macro, so their values would not be observed or restored on undo. Declare the property unconditionally and move the #if into its type or value"
    static let tuple =
        "Declare each stored property with a plain name (var a: Int); a tuple-pattern property is invisible to the macro, so its values would not be observed or restored on undo"
    static let lazy =
        "lazy stored properties are not supported; the generated code reads every stored property from an immutable value, which can't run a lazy initializer. Store the value eagerly or make it computed"
    static let genericSwidux =
        "@Swidux can't be applied to a generic struct; the generated peer is a separate declaration that can't name the struct's generic parameters. Hand-write the SwiduxObservable conformance instead"
    static let sliceType =
        "@Slice requires the property's type to name a @Swidux struct directly (UIState or Feature.UIState), not an optional, collection, or generic type"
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
}
#endif
