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
                final class FlagStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: FlagState) -> FlagStateObserver {
                        FlagStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: FlagState, to observer: FlagStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: FlagState, to current: inout FlagState) {
                        current = FlagState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: FlagState, from snapshot: FlagState) {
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
                final class PairStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: PairState) -> PairStateObserver {
                        PairStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: PairState, to observer: PairStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: PairState, to current: inout PairState) {
                        current = PairState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: PairState, from snapshot: PairState) {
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
                final class LazyStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: LazyState) -> LazyStateObserver {
                        LazyStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: LazyState, to observer: LazyStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: LazyState, to current: inout LazyState) {
                        current = LazyState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: LazyState, from snapshot: LazyState) {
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
                DiagnosticSpec(message: Message.restrictedAccess, line: 3, column: 5)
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
                fileprivate final class HiddenStateObserver: @unchecked Sendable {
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
                    fileprivate static func makeObserver(from state: HiddenState) -> HiddenStateObserver {
                        HiddenStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: HiddenState, to observer: HiddenStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    fileprivate static func applyRestore(from snapshot: HiddenState, to current: inout HiddenState) {
                        current = HiddenState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: HiddenState, from snapshot: HiddenState) {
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
                final class KeyedStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: KeyedState) -> KeyedStateObserver {
                        KeyedStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: KeyedState, to observer: KeyedStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: KeyedState, to current: inout KeyedState) {
                        current = KeyedState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: KeyedState, from snapshot: KeyedState) {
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
                final class HostStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: HostState) -> HostStateObserver {
                        HostStateObserver(
                            child: state.child
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: HostState, to observer: HostStateObserver) {
                        observer.child = snapshot.child
                    }

                    @MainActor
                    static func applyRestore(from snapshot: HostState, to current: inout HostState) {
                        current = HostState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: HostState, from snapshot: HostState) {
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
                final class PhaseStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: PhaseState) -> PhaseStateObserver {
                        PhaseStateObserver(
                            phase: state.phase,
                            limit: state.limit,
                            other: state.other
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: PhaseState, to observer: PhaseStateObserver) {
                        observer.phase = snapshot.phase
                        observer.limit = snapshot.limit
                        observer.other = snapshot.other
                    }

                    @MainActor
                    static func applyRestore(from snapshot: PhaseState, to current: inout PhaseState) {
                        current = PhaseState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: PhaseState, from snapshot: PhaseState) {
                        self.phase = SwiduxRestore.restored(current.phase, from: snapshot.phase)
                        self.limit = SwiduxRestore.restored(current.limit, from: snapshot.limit)
                        self.other = SwiduxRestore.restored(current.other, from: snapshot.other)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.nested("Phase", in: "PhaseState"), line: 5, column: 35),
                DiagnosticSpec(message: Message.selfDefault("PhaseState"), line: 6, column: 22),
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
                final class FlagStateObserver: @unchecked Sendable {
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
                    static func makeObserver(from state: FlagState) -> FlagStateObserver {
                        FlagStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: FlagState, to observer: FlagStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    static func applyRestore(from snapshot: FlagState, to current: inout FlagState) {
                        current = FlagState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: FlagState, from snapshot: FlagState) {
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
                final class HostStateObserver: @unchecked Sendable {
                    let ChildState: ChildStateObserver

                    init(ChildState: ChildStateObserver = ChildState.makeObserver(from: .init())) {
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
                    static func makeObserver(from state: HostState) -> HostStateObserver {
                        HostStateObserver(
                            ChildState: ChildState.makeObserver(from: state.ChildState)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: HostState, to observer: HostStateObserver) {
                        ChildState.apply(snapshot.ChildState, to: observer.ChildState)
                    }

                    @MainActor
                    static func applyRestore(from snapshot: HostState, to current: inout HostState) {
                        current = HostState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: HostState, from snapshot: HostState) {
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
                final class SliceDefaultStateObserver: @unchecked Sendable {
                    let first: ChildStateObserver
                    let second: ChildStateObserver

                    init(first: ChildStateObserver = ChildState.makeObserver(from: Self.fallback), \
                second: ChildStateObserver = ChildState.makeObserver(from: ChildState(phase: Phase.idle))) {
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
                    static func makeObserver(from state: SliceDefaultState) -> SliceDefaultStateObserver {
                        SliceDefaultStateObserver(
                            first: ChildState.makeObserver(from: state.first),
                            second: ChildState.makeObserver(from: state.second)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: SliceDefaultState, to observer: SliceDefaultStateObserver) {
                        ChildState.apply(snapshot.first, to: observer.first)
                        ChildState.apply(snapshot.second, to: observer.second)
                    }

                    @MainActor
                    static func applyRestore(from snapshot: SliceDefaultState, to current: inout SliceDefaultState) {
                        current = SliceDefaultState(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: SliceDefaultState, from snapshot: SliceDefaultState) {
                        self.first = SwiduxRestore.restored(current.first, from: snapshot.first)
                        self.second = SwiduxRestore.restored(current.second, from: snapshot.second)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: Message.nested("Phase", in: "SliceDefaultState"), line: 8, column: 55),
                DiagnosticSpec(
                    message: Message.selfDefault("SliceDefaultState"), line: 7, column: 36),
            ],
            macros: swidux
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
        "@Swidux can't be applied to a private or fileprivate struct; the generated peer declarations must name its type from outside it. Make the struct internal or wider"
    static let restrictedContainer =
        "@Swidux can't be applied inside a private nested type; the generated extension must name it from file scope. Make the enclosing type fileprivate or wider"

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
