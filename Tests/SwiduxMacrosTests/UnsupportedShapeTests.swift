import SwiftSyntaxMacroExpansion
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
    let swidux: [String: MacroSpec] = [
        "Swidux": MacroSpec(type: SwiduxMacro.self, conformances: ["SwiduxObservable"]),
        "Slice": MacroSpec(type: SliceMacro.self),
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension FlagState: SwiduxObservable {
                    typealias Observer = FlagStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> FlagStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FlagStateObserver) {
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.ifConfig, line: 5, column: 5)
            ],
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension PairState: SwiduxObservable {
                    typealias Observer = PairStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> PairStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PairStateObserver) {
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.tuple, line: 4, column: 9)
            ],
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension LazyState: SwiduxObservable {
                    typealias Observer = LazyStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> LazyStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: LazyStateObserver) {
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.lazy, line: 4, column: 5)
            ],
            macroSpecs: swidux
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
            macroSpecs: swidux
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
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension HiddenState: SwiduxObservable {
                    fileprivate typealias Observer = HiddenStateObserver

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> HiddenStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: HiddenStateObserver) {
                        observer.count = snapshot.count
                    }

                    fileprivate nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> UUID, \
                _ _swiduxValue1: @autoclosure () -> String, _ _swiduxValue2: @autoclosure () -> Int) {
                        self.id = _swiduxValue0()
                        self.kind = _swiduxValue1()
                        self.count = _swiduxValue2()
                    }
                }

                extension KeyedState: SwiduxObservable {
                    typealias Observer = KeyedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> KeyedStateObserver {
                        self.Observer(
                            state.id,
                            state.kind,
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: KeyedStateObserver) {
                        observer.id = snapshot.id
                        observer.kind = snapshot.kind
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.id = _SwiduxRestore.restored(current.id, from: snapshot.id)
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macroSpecs: swidux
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
                    fileprivate init() {
                    }
                }

                extension UntypedLetState: SwiduxObservable {
                    typealias Observer = UntypedLetStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> UntypedLetStateObserver {
                        self.Observer(

                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: UntypedLetStateObserver) {

                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {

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
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> ChildState?) {
                        self.child = _swiduxValue0()
                    }
                }

                extension HostState: SwiduxObservable {
                    typealias Observer = HostStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> HostStateObserver {
                        self.Observer(
                            state.child
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HostStateObserver) {
                        observer.child = snapshot.child
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceType, line: 3, column: 23)
            ],
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> PhaseState.Phase, \
                _ _swiduxValue1: @autoclosure () -> Int, _ _swiduxValue2: @autoclosure () -> PhaseState.Phase) {
                        self.phase = _swiduxValue0()
                        self.limit = _swiduxValue1()
                        self.other = _swiduxValue2()
                    }
                }

                extension PhaseState: SwiduxObservable {
                    typealias Observer = PhaseStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> PhaseStateObserver {
                        self.Observer(
                            state.phase,
                            state.limit,
                            state.other
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PhaseStateObserver) {
                        observer.phase = snapshot.phase
                        observer.limit = snapshot.limit
                        observer.other = snapshot.other
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phase = _SwiduxRestore.restored(current.phase, from: snapshot.phase)
                        self.limit = _SwiduxRestore.restored(current.limit, from: snapshot.limit)
                        self.other = _SwiduxRestore.restored(current.other, from: snapshot.other)
                    }
                }
                """,
            macroSpecs: swidux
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
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension FlagState: SwiduxObservable {
                    typealias Observer = FlagStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> FlagStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FlagStateObserver) {
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.ifConfig, line: 5, column: 5),
                DiagnosticSpec(message: Message.ifConfig, line: 6, column: 5),
            ],
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: ChildState.Observer) {
                        self.ChildState = _swiduxValue0
                    }
                }

                extension HostState: SwiduxObservable {
                    typealias Observer = HostStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> HostStateObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.ChildState)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HostStateObserver) {
                        _SwiduxRestore.apply(snapshot.ChildState, to: observer.ChildState)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.ChildState = _SwiduxRestore.restored(current.ChildState, from: snapshot.ChildState)
                    }
                }
                """,
            diagnostics: [],
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: ChildState.Observer, _ _swiduxValue1: ChildState.Observer) {
                        self.first = _swiduxValue0
                        self.second = _swiduxValue1
                    }
                }

                extension SliceDefaultState: SwiduxObservable {
                    typealias Observer = SliceDefaultStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SliceDefaultStateObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.first),
                            _SwiduxRestore.makeObserver(for: state.second)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SliceDefaultStateObserver) {
                        _SwiduxRestore.apply(snapshot.first, to: observer.first)
                        _SwiduxRestore.apply(snapshot.second, to: observer.second)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.first = _SwiduxRestore.restored(current.first, from: snapshot.first)
                        self.second = _SwiduxRestore.restored(current.second, from: snapshot.second)
                    }
                }
                """,
            macroSpecs: swidux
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
            macroSpecs: swidux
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
            macroSpecs: swidux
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
            macroSpecs: swidux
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
            macroSpecs: swidux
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
            macroSpecs: swidux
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
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension StaticDefaultState: SwiduxObservable {
                    typealias Observer = StaticDefaultStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> StaticDefaultStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: StaticDefaultStateObserver) {
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> OuterState.Phase) {
                        self.phase = _swiduxValue0()
                    }
                }

                extension OuterState: SwiduxObservable {
                    typealias Observer = OuterStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> OuterStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: OuterStateObserver) {
                        observer.phase = snapshot.phase
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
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
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> SelfQualifiedPrivateState.Phase) {
                        self.phase = _swiduxValue0()
                    }
                }

                extension SelfQualifiedPrivateState: SwiduxObservable {
                    typealias Observer = SelfQualifiedPrivateStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SelfQualifiedPrivateStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SelfQualifiedPrivateStateObserver) {
                        observer.phase = snapshot.phase
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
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
            macroSpecs: swidux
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

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Outer.InnerState.Phase) {
                            self.phase = _swiduxValue0()
                        }
                    }
                }

                extension Outer.InnerState: SwiduxObservable {
                    typealias Observer = Outer.InnerStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Outer.InnerStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Outer.InnerStateObserver) {
                        observer.phase = snapshot.phase
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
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
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> ConditionalTypeState.Mode) {
                        self.mode = _swiduxValue0()
                    }
                }

                extension ConditionalTypeState: SwiduxObservable {
                    typealias Observer = ConditionalTypeStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ConditionalTypeStateObserver {
                        self.Observer(
                            state.mode
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ConditionalTypeStateObserver) {
                        observer.mode = snapshot.mode
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.mode = _SwiduxRestore.restored(current.mode, from: snapshot.mode)
                    }
                }
                """,
            macroSpecs: swidux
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
            macroSpecs: swidux
        )

        assertMacroExpansion(
            """
            @Swidux
            struct SwiduxLetSliceState: Equatable, Sendable {
                @Slice let fixed: ChildState
            }
            """,
            expandedSource: """
                struct SwiduxLetSliceState: Equatable, Sendable {
                    let fixed: ChildState
                }

                @Observable
                @MainActor
                final class SwiduxLetSliceStateObserver: Sendable {
                    fileprivate(set) var fixed: ChildState

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> ChildState) {
                        self.fixed = _swiduxValue0()
                    }
                }

                extension SwiduxLetSliceState: SwiduxObservable {
                    typealias Observer = SwiduxLetSliceStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SwiduxLetSliceStateObserver {
                        self.Observer(
                            state.fixed
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SwiduxLetSliceStateObserver) {
                        observer.fixed = snapshot.fixed
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.fixed = _SwiduxRestore.restored(current.fixed, from: snapshot.fixed)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.sliceMisused, line: 3, column: 5)
            ],
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> ChildState) {
                        self.child = _swiduxValue0()
                    }
                }

                extension ForeignSliceState: SwiduxObservable {
                    typealias Observer = ForeignSliceStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ForeignSliceStateObserver {
                        self.Observer(
                            state.child
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ForeignSliceStateObserver) {
                        observer.child = snapshot.child
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: OtherState.Observer, \
                _ _swiduxValue1: Feature.ChildState.Observer) {
                        self.Feature = _swiduxValue0
                        self.sub = _swiduxValue1
                    }
                }

                extension ShadowQualifierState: SwiduxObservable {
                    typealias Observer = ShadowQualifierStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ShadowQualifierStateObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.Feature),
                            _SwiduxRestore.makeObserver(for: state.sub)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ShadowQualifierStateObserver) {
                        _SwiduxRestore.apply(snapshot.Feature, to: observer.Feature)
                        _SwiduxRestore.apply(snapshot.sub, to: observer.sub)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.Feature = _SwiduxRestore.restored(current.Feature, from: snapshot.Feature)
                        self.sub = _SwiduxRestore.restored(current.sub, from: snapshot.sub)
                    }
                }
                """,
            diagnostics: [],
            macroSpecs: swidux
        )
    }

    func testSwiftPropertyWithSliceExpandsWithoutDiagnostics() throws {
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> String, _ _swiduxValue1: ChildState.Observer) {
                        self.Swift = _swiduxValue0()
                        self.child = _swiduxValue1
                    }
                }

                extension SwiftModuleShadowState: SwiduxObservable {
                    typealias Observer = SwiftModuleShadowStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SwiftModuleShadowStateObserver {
                        self.Observer(
                            state.Swift,
                            _SwiduxRestore.makeObserver(for: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SwiftModuleShadowStateObserver) {
                        observer.Swift = snapshot.Swift
                        _SwiduxRestore.apply(snapshot.child, to: observer.child)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.Swift = _SwiduxRestore.restored(current.Swift, from: snapshot.Swift)
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            diagnostics: [],
            macroSpecs: swidux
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
                    @ObservationIgnored
                    private var _swiduxBacking2: Int

                    fileprivate(set) var `_$observationRegistrar`: Int {
                        get {
                            access(keyPath: \\.`_$observationRegistrar`)
                            return _swiduxBacking2
                        }
                        set {
                            guard _SwiduxRestore.shouldNotifyObservers(_swiduxBacking2, newValue) else {
                                _swiduxBacking2 = newValue
                                return
                            }
                            withMutation(keyPath: \\.`_$observationRegistrar`) {
                                _swiduxBacking2 = newValue
                            }
                        }
                    }

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: @autoclosure () -> Int, \
                _ _swiduxValue2: @autoclosure () -> Int) {
                        self._count = _swiduxValue0()
                        self.count = _swiduxValue1()
                        self._swiduxBacking2 = _swiduxValue2()
                    }
                }

                extension CollisionState: SwiduxObservable {
                    typealias Observer = CollisionStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> CollisionStateObserver {
                        self.Observer(
                            state._count,
                            state.count,
                            state.`_$observationRegistrar`
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CollisionStateObserver) {
                        observer._count = snapshot._count
                        observer.count = snapshot.count
                        observer.`_$observationRegistrar` = snapshot.`_$observationRegistrar`
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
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
            macroSpecs: swidux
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

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Container.Inner: SwiduxObservable {
                    fileprivate typealias Observer = Container.InnerObserver

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> Container.InnerObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: Container.InnerObserver) {
                        observer.count = snapshot.count
                    }

                    fileprivate nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macroSpecs: swidux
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

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> BoxedState.Box<Int>) {
                        self.item = _swiduxValue0()
                    }
                }

                extension BoxedState: SwiduxObservable {
                    typealias Observer = BoxedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> BoxedStateObserver {
                        self.Observer(
                            state.item
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: BoxedStateObserver) {
                        observer.item = snapshot.item
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.item = _SwiduxRestore.restored(current.item, from: snapshot.item)
                    }
                }
                """,
            macroSpecs: swidux
        )
    }

    func testNonLiteralConstantDefaultIsDiagnosedAndLiteralLetsAreAllowed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct NonLiteralLetState: Equatable, Sendable {
                let id: UUID = UUID()
                let stamp: Date = .now
                let child: Child = .init()
                var count: Int = 0
            }
            """,
            expandedSource: """
                struct NonLiteralLetState: Equatable, Sendable {
                    let id: UUID = UUID()
                    let stamp: Date = .now
                    let child: Child = .init()
                    var count: Int = 0
                }

                @Observable
                @MainActor
                final class NonLiteralLetStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension NonLiteralLetState: SwiduxObservable {
                    typealias Observer = NonLiteralLetStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> NonLiteralLetStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: NonLiteralLetStateObserver) {
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.nonLiteralConstantDefault("id"), line: 3, column: 20),
                DiagnosticSpec(message: Message.nonLiteralConstantDefault("stamp"), line: 4, column: 23),
                DiagnosticSpec(message: Message.nonLiteralConstantDefault("child"), line: 5, column: 24),
            ],
            macroSpecs: swidux
        )

        assertMacroExpansion(
            """
            @Swidux
            struct LiteralLetsState: Equatable, Sendable {
                let offset: Int = -1
                let label: String = "a"
                let tags: [String] = []
                let map: [String: Int] = [:]
                let note: String? = nil
            }
            """,
            expandedSource: """
                struct LiteralLetsState: Equatable, Sendable {
                    let offset: Int = -1
                    let label: String = "a"
                    let tags: [String] = []
                    let map: [String: Int] = [:]
                    let note: String? = nil
                }

                @Observable
                @MainActor
                final class LiteralLetsStateObserver: Sendable {
                    fileprivate(set) var offset: Int
                    fileprivate(set) var label: String
                    fileprivate(set) var tags: [String]
                    fileprivate(set) var map: [String: Int]
                    fileprivate(set) var note: String?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, \
                _ _swiduxValue1: @autoclosure () -> String, _ _swiduxValue2: @autoclosure () -> [String], \
                _ _swiduxValue3: @autoclosure () -> [String: Int], _ _swiduxValue4: @autoclosure () -> String?) {
                        self.offset = _swiduxValue0()
                        self.label = _swiduxValue1()
                        self.tags = _swiduxValue2()
                        self.map = _swiduxValue3()
                        self.note = _swiduxValue4()
                    }
                }

                extension LiteralLetsState: SwiduxObservable {
                    typealias Observer = LiteralLetsStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> LiteralLetsStateObserver {
                        self.Observer(
                            state.offset,
                            state.label,
                            state.tags,
                            state.map,
                            state.note
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: LiteralLetsStateObserver) {
                        observer.offset = snapshot.offset
                        observer.label = snapshot.label
                        observer.tags = snapshot.tags
                        observer.map = snapshot.map
                        observer.note = snapshot.note
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {

                    }
                }
                """,
            macroSpecs: swidux
        )
    }

    func testSiblingEnclosingPathPrivateNestedTypeNoFalsePositive() throws {
        assertMacroExpansion(
            """
            enum FeatureB {
                @Swidux
                struct Target: Equatable, Sendable {
                    private enum State: Equatable, Sendable {
                        case idle
                    }
                    var sibling: FeatureA.Target.State = .init()
                }
            }
            """,
            expandedSource: """
                enum FeatureB {
                    struct Target: Equatable, Sendable {
                        private enum State: Equatable, Sendable {
                            case idle
                        }
                        var sibling: FeatureA.Target.State = .init()
                    }

                    @Observable
                    @MainActor
                    final class TargetObserver: Sendable {
                        fileprivate(set) var sibling: FeatureA.Target.State

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> FeatureA.Target.State) {
                            self.sibling = _swiduxValue0()
                        }
                    }
                }

                extension FeatureB.Target: SwiduxObservable {
                    typealias Observer = FeatureB.TargetObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> FeatureB.TargetObserver {
                        self.Observer(
                            state.sibling
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FeatureB.TargetObserver) {
                        observer.sibling = snapshot.sibling
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.sibling = _SwiduxRestore.restored(current.sibling, from: snapshot.sibling)
                    }
                }
                """,
            macroSpecs: swidux
        )
    }

    func testFileScopeExternalPathWithPrivateNestedTypeNoFalsePositive() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct Target: Equatable, Sendable {
                private enum State: Equatable, Sendable {
                    case idle
                }
                var sibling: FeatureA.Target.State = .init()
            }
            """,
            expandedSource: """
                struct Target: Equatable, Sendable {
                    private enum State: Equatable, Sendable {
                        case idle
                    }
                    var sibling: FeatureA.Target.State = .init()
                }

                @Observable
                @MainActor
                final class TargetObserver: Sendable {
                    fileprivate(set) var sibling: FeatureA.Target.State

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> FeatureA.Target.State) {
                        self.sibling = _swiduxValue0()
                    }
                }

                extension Target: SwiduxObservable {
                    typealias Observer = TargetObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> TargetObserver {
                        self.Observer(
                            state.sibling
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: TargetObserver) {
                        observer.sibling = snapshot.sibling
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.sibling = _SwiduxRestore.restored(current.sibling, from: snapshot.sibling)
                    }
                }
                """,
            macroSpecs: swidux
        )
    }

    func testNestedProtocolIsAutoQualifiedAndPrivateProtocolDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ProtocolOwner: Sendable {
                protocol Tag: Sendable {}
                var tag: (any Tag)? = nil
            }
            """,
            expandedSource: """
                struct ProtocolOwner: Sendable {
                    protocol Tag: Sendable {}
                    var tag: (any Tag)? = nil
                }

                @Observable
                @MainActor
                final class ProtocolOwnerObserver: Sendable {
                    fileprivate(set) var tag: (any ProtocolOwner.Tag)?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> (any ProtocolOwner.Tag)?) {
                        self.tag = _swiduxValue0()
                    }
                }

                extension ProtocolOwner: SwiduxObservable {
                    typealias Observer = ProtocolOwnerObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ProtocolOwnerObserver {
                        self.Observer(
                            state.tag
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ProtocolOwnerObserver) {
                        observer.tag = snapshot.tag
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.tag = _SwiduxRestore.restored(current.tag, from: snapshot.tag)
                    }
                }
                """,
            macroSpecs: swidux
        )

        assertMacroExpansion(
            """
            @Swidux
            struct PrivateProtocolOwner: Sendable {
                private protocol SecretTag: Sendable {}
                var tag: (any SecretTag)? = nil
            }
            """,
            expandedSource: """
                struct PrivateProtocolOwner: Sendable {
                    private protocol SecretTag: Sendable {}
                    var tag: (any SecretTag)? = nil
                }

                @Observable
                @MainActor
                final class PrivateProtocolOwnerObserver: Sendable {
                    fileprivate(set) var tag: (any PrivateProtocolOwner.SecretTag)?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> (any PrivateProtocolOwner.SecretTag)?) {
                        self.tag = _swiduxValue0()
                    }
                }

                extension PrivateProtocolOwner: SwiduxObservable {
                    typealias Observer = PrivateProtocolOwnerObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> PrivateProtocolOwnerObserver {
                        self.Observer(
                            state.tag
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PrivateProtocolOwnerObserver) {
                        observer.tag = snapshot.tag
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.tag = _SwiduxRestore.restored(current.tag, from: snapshot.tag)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'SecretTag' is private and inaccessible from the generated 'PrivateProtocolOwnerObserver' peer in the same file; widen 'SecretTag' to fileprivate or internal",
                    line: 4,
                    column: 19
                )
            ],
            macroSpecs: swidux
        )
    }

    func testBacktickedLeafCoexistsWithUnderscoreSibling() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct BacktickSiblingState: Equatable, Sendable {
                var `default`: Int = 0
                var _default: Int = 1
            }
            """,
            expandedSource: """
                struct BacktickSiblingState: Equatable, Sendable {
                    var `default`: Int = 0
                    var _default: Int = 1
                }

                @Observable
                @MainActor
                final class BacktickSiblingStateObserver: Sendable {
                    @ObservationIgnored
                    private var _swiduxBacking0: Int

                    fileprivate(set) var `default`: Int {
                        get {
                            access(keyPath: \\.`default`)
                            return _swiduxBacking0
                        }
                        set {
                            guard _SwiduxRestore.shouldNotifyObservers(_swiduxBacking0, newValue) else {
                                _swiduxBacking0 = newValue
                                return
                            }
                            withMutation(keyPath: \\.`default`) {
                                _swiduxBacking0 = newValue
                            }
                        }
                    }
                    fileprivate(set) var _default: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: @autoclosure () -> Int) {
                        self._swiduxBacking0 = _swiduxValue0()
                        self._default = _swiduxValue1()
                    }
                }

                extension BacktickSiblingState: SwiduxObservable {
                    typealias Observer = BacktickSiblingStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> BacktickSiblingStateObserver {
                        self.Observer(
                            state.`default`,
                            state._default
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: BacktickSiblingStateObserver) {
                        observer.`default` = snapshot.`default`
                        observer._default = snapshot._default
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.`default` = _SwiduxRestore.restored(current.`default`, from: snapshot.`default`)
                        self._default = _SwiduxRestore.restored(current._default, from: snapshot._default)
                    }
                }
                """,
            macroSpecs: swidux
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
    static func nonLiteralConstantDefault(_ name: String) -> String {
        "Constant stored property '\(name)' has a non-literal default value; each restore creates a new instance from the initializer rather than copying '\(name)', so use a literal default, drop the initializer, or make it 'var'"
    }
}
#endif
