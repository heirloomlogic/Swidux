import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

// Macro implementations build for the host (macOS) only; when this test
// bundle compiles for another destination (the iOS-simulator CI job), the
// whole file must drop out, not just the import.
#if canImport(SwiduxMacros)
import SwiduxMacros

// MARK: - @Slice Marker

final class SliceMacroTests: XCTestCase {
    let macroSpecs: [String: MacroSpec] = [
        "Slice": MacroSpec(type: SliceMacro.self)
    ]

    func testNestedGeneratesNothing() throws {
        assertMacroExpansion(
            """
            struct Parent {
                @Slice var ui: UIState = .init()
            }
            """,
            expandedSource: """
                struct Parent {
                    var ui: UIState = .init()
                }
                """,
            macroSpecs: macroSpecs
        )
    }
}

// MARK: - @Swidux

final class SwiduxMacroTests: XCTestCase {
    let macroSpecs: [String: MacroSpec] = [
        "Swidux": MacroSpec(type: SwiduxMacro.self, conformances: ["SwiduxObservable"]),
        "Slice": MacroSpec(type: SliceMacro.self),
    ]

    // MARK: Leaf Properties

    func testSingleLeafProperty() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct SimpleState: Equatable, Sendable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                struct SimpleState: Equatable, Sendable {
                    var count: Int = 0
                }

                @Observable
                @MainActor
                final class SimpleStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension SimpleState: SwiduxObservable {
                    typealias Observer = SimpleStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SimpleStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SimpleStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testMultipleLeafProperties() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct MultiState: Equatable, Sendable {
                var name: String = ""
                var age: Int = 0
                var isActive: Bool = false
            }
            """,
            expandedSource: """
                struct MultiState: Equatable, Sendable {
                    var name: String = ""
                    var age: Int = 0
                    var isActive: Bool = false
                }

                @Observable
                @MainActor
                final class MultiStateObserver: Sendable {
                    fileprivate(set) var name: String
                    fileprivate(set) var age: Int
                    fileprivate(set) var isActive: Bool

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> String, \
                _ _swiduxValue1: @autoclosure () -> Int, _ _swiduxValue2: @autoclosure () -> Bool) {
                        self.name = _swiduxValue0()
                        self.age = _swiduxValue1()
                        self.isActive = _swiduxValue2()
                    }
                }

                extension MultiState: SwiduxObservable {
                    typealias Observer = MultiStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> MultiStateObserver {
                        self.Observer(
                            state.name,
                            state.age,
                            state.isActive
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MultiStateObserver) {
                        observer.name = snapshot.name
                        observer.age = snapshot.age
                        observer.isActive = snapshot.isActive
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.name = _SwiduxRestore.restored(current.name, from: snapshot.name)
                        self.age = _SwiduxRestore.restored(current.age, from: snapshot.age)
                        self.isActive = _SwiduxRestore.restored(current.isActive, from: snapshot.isActive)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // MARK: Collection Properties

    func testGenericCollectionProperty() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct StoreState: Equatable, Sendable {
                var items: IdentifiedArrayOf<Item> = .init()
            }
            """,
            expandedSource: """
                struct StoreState: Equatable, Sendable {
                    var items: IdentifiedArrayOf<Item> = .init()
                }

                @Observable
                @MainActor
                final class StoreStateObserver: Sendable {
                    fileprivate(set) var items: IdentifiedArrayOf<Item>

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> IdentifiedArrayOf<Item>) {
                        self.items = _swiduxValue0()
                    }
                }

                extension StoreState: SwiduxObservable {
                    typealias Observer = StoreStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> StoreStateObserver {
                        self.Observer(
                            state.items
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: StoreStateObserver) {
                        observer.items = snapshot.items
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.items = _SwiduxRestore.restored(current.items, from: snapshot.items)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testMultipleCollections() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct MultiCollectionState: Equatable, Sendable {
                var decks: [Deck] = []
                var cards: [Card] = []
            }
            """,
            expandedSource: """
                struct MultiCollectionState: Equatable, Sendable {
                    var decks: [Deck] = []
                    var cards: [Card] = []
                }

                @Observable
                @MainActor
                final class MultiCollectionStateObserver: Sendable {
                    fileprivate(set) var decks: [Deck]
                    fileprivate(set) var cards: [Card]

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> [Deck], \
                _ _swiduxValue1: @autoclosure () -> [Card]) {
                        self.decks = _swiduxValue0()
                        self.cards = _swiduxValue1()
                    }
                }

                extension MultiCollectionState: SwiduxObservable {
                    typealias Observer = MultiCollectionStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> MultiCollectionStateObserver {
                        self.Observer(
                            state.decks,
                            state.cards
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MultiCollectionStateObserver) {
                        observer.decks = snapshot.decks
                        observer.cards = snapshot.cards
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.decks = _SwiduxRestore.restored(current.decks, from: snapshot.decks)
                        self.cards = _SwiduxRestore.restored(current.cards, from: snapshot.cards)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // MARK: Nested Properties

    func testNestedProperty() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ParentState: Equatable, Sendable {
                var count: Int = 0
                @Slice var child: ChildState = .init()
            }
            """,
            expandedSource: """
                struct ParentState: Equatable, Sendable {
                    var count: Int = 0
                    var child: ChildState = .init()
                }

                @Observable
                @MainActor
                final class ParentStateObserver: Sendable {
                    fileprivate(set) var count: Int
                    let child: ChildState.Observer

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: ChildState.Observer) {
                        self.count = _swiduxValue0()
                        self.child = _swiduxValue1
                    }
                }

                extension ParentState: SwiduxObservable {
                    typealias Observer = ParentStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ParentStateObserver {
                        self.Observer(
                            state.count,
                            _SwiduxRestore.makeObserver(for: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ParentStateObserver) {
                        observer.count = snapshot.count
                        _SwiduxRestore.apply(snapshot.child, to: observer.child)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                        self.child = _SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // MARK: Mixed (Full AppState Pattern)

    func testMixedProperties_fullAppStatePattern() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct AppState: Equatable, Sendable {
                var counters: IdentifiedArrayOf<Counter> = .init()
                @Slice var ui: UIState = .init()
            }
            """,
            expandedSource: """
                struct AppState: Equatable, Sendable {
                    var counters: IdentifiedArrayOf<Counter> = .init()
                    var ui: UIState = .init()
                }

                @Observable
                @MainActor
                final class AppStateObserver: Sendable {
                    fileprivate(set) var counters: IdentifiedArrayOf<Counter>
                    let ui: UIState.Observer

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> IdentifiedArrayOf<Counter>, \
                _ _swiduxValue1: UIState.Observer) {
                        self.counters = _swiduxValue0()
                        self.ui = _swiduxValue1
                    }
                }

                extension AppState: SwiduxObservable {
                    typealias Observer = AppStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> AppStateObserver {
                        self.Observer(
                            state.counters,
                            _SwiduxRestore.makeObserver(for: state.ui)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: AppStateObserver) {
                        observer.counters = snapshot.counters
                        _SwiduxRestore.apply(snapshot.ui, to: observer.ui)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.counters = _SwiduxRestore.restored(current.counters, from: snapshot.counters)
                        self.ui = _SwiduxRestore.restored(current.ui, from: snapshot.ui)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // MARK: Diagnostics

    func testNonStructEmitsDiagnostic() throws {
        assertMacroExpansion(
            """
            @Swidux
            class BadClass {}
            """,
            expandedSource: """
                class BadClass {}
                """,
            diagnostics: [
                DiagnosticSpec(
                    message: "@Swidux can only be applied to structs",
                    line: 1,
                    column: 1
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testInferredTypeEmitsDiagnostic() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct SkippedState: Equatable, Sendable {
                var count: Int = 0
                var flag = false
            }
            """,
            expandedSource: """
                struct SkippedState: Equatable, Sendable {
                    var count: Int = 0
                    var flag = false
                }

                @Observable
                @MainActor
                final class SkippedStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension SkippedState: SwiduxObservable {
                    typealias Observer = SkippedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SkippedStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SkippedStateObserver) {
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
                DiagnosticSpec(
                    message:
                        "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would not be observed or restored on undo",
                    line: 4,
                    column: 9
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testMultipleBindingsEmitDiagnostic() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct CombinedState: Equatable, Sendable {
                var count: Int = 0
                var a, b: Int
            }
            """,
            expandedSource: """
                struct CombinedState: Equatable, Sendable {
                    var count: Int = 0
                    var a, b: Int
                }

                @Observable
                @MainActor
                final class CombinedStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension CombinedState: SwiduxObservable {
                    typealias Observer = CombinedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> CombinedStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CombinedStateObserver) {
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
                DiagnosticSpec(
                    message:
                        "Declare each stored property separately (var a: Int; var b: Int); combined declarations are skipped by the macro, so their values would not be observed or restored on undo",
                    line: 4,
                    column: 5
                )
            ],
            macroSpecs: macroSpecs
        )

        assertMacroExpansion(
            """
            @Swidux
            struct MixedCombinedState: Equatable, Sendable {
                var a: Int { 1 }, b: Int = 2
            }
            """,
            expandedSource: """
                struct MixedCombinedState: Equatable, Sendable {
                    var a: Int { 1 }, b: Int = 2
                }

                @Observable
                @MainActor
                final class MixedCombinedStateObserver: Sendable {
                    fileprivate init() {
                    }
                }

                extension MixedCombinedState: SwiduxObservable {
                    typealias Observer = MixedCombinedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> MixedCombinedStateObserver {
                        self.Observer(

                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MixedCombinedStateObserver) {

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
                        "Declare each stored property separately (var a: Int; var b: Int); combined declarations are skipped by the macro, so their values would not be observed or restored on undo",
                    line: 3,
                    column: 5
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testComputedAndStaticPropertiesAreNotDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct QuietState: Equatable, Sendable {
                var count: Int = 0
                static let shared = QuietState()
                nonisolated(unsafe) static var instances: Int = 0
                var doubled: Int { count * 2 }
                var tripled: Int {
                    get { count * 3 }
                }
            }
            """,
            expandedSource: """
                struct QuietState: Equatable, Sendable {
                    var count: Int = 0
                    static let shared = QuietState()
                    nonisolated(unsafe) static var instances: Int = 0
                    var doubled: Int { count * 2 }
                    var tripled: Int {
                        get { count * 3 }
                    }
                }

                @Observable
                @MainActor
                final class QuietStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension QuietState: SwiduxObservable {
                    typealias Observer = QuietStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> QuietStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: QuietStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    // MARK: Property Observers

    // `willSet`/`didSet` don't make a property computed. It still has storage,
    // so it has to reach the observer, or every pack resets it to its default.
    func testObservedStoredPropertiesAreMirrored() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ObservedState: Equatable, Sendable {
                var clamped: Int = 0 {
                    didSet { if clamped < 0 { clamped = 0 } }
                }
                var watched: String = "" {
                    willSet {}
                    didSet {}
                }
            }
            """,
            expandedSource: """
                struct ObservedState: Equatable, Sendable {
                    var clamped: Int = 0 {
                        didSet { if clamped < 0 { clamped = 0 } }
                    }
                    var watched: String = "" {
                        willSet {}
                        didSet {}
                    }
                }

                @Observable
                @MainActor
                final class ObservedStateObserver: Sendable {
                    fileprivate(set) var clamped: Int
                    fileprivate(set) var watched: String

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, \
                _ _swiduxValue1: @autoclosure () -> String) {
                        self.clamped = _swiduxValue0()
                        self.watched = _swiduxValue1()
                    }
                }

                extension ObservedState: SwiduxObservable {
                    typealias Observer = ObservedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ObservedStateObserver {
                        self.Observer(
                            state.clamped,
                            state.watched
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ObservedStateObserver) {
                        observer.clamped = snapshot.clamped
                        observer.watched = snapshot.watched
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.clamped = _SwiduxRestore.restored(current.clamped, from: snapshot.clamped)
                        self.watched = _SwiduxRestore.restored(current.watched, from: snapshot.watched)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // An observed property with an inferred type is as invisible as any other,
    // so it gets the same diagnostic instead of being mistaken for computed.
    func testObservedPropertyWithInferredTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ObservedInferState: Equatable, Sendable {
                var count: Int = 0
                var flag = false {
                    didSet {}
                }
            }
            """,
            expandedSource: """
                struct ObservedInferState: Equatable, Sendable {
                    var count: Int = 0
                    var flag = false {
                        didSet {}
                    }
                }

                @Observable
                @MainActor
                final class ObservedInferStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension ObservedInferState: SwiduxObservable {
                    typealias Observer = ObservedInferStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ObservedInferStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ObservedInferStateObserver) {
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
                DiagnosticSpec(
                    message:
                        "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would not be observed or restored on undo",
                    line: 4,
                    column: 9
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    // MARK: Nesting

    // The extension names the struct as the compiler does — `Feature.State` — and
    // so the observer beside it, `Feature.StateObserver`. A bare `State` would
    // extend some other type, or none.
    func testNestedStructExtendsQualifiedName() throws {
        assertMacroExpansion(
            """
            enum Feature {
                @Swidux
                struct State: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                enum Feature {
                    struct State: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    final class StateObserver: Sendable {
                        fileprivate(set) var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    typealias Observer = Feature.StateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Feature.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    // MARK: Edge Cases

    func testPropertyWithNoDefault() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct NoDefaultState: Equatable, Sendable {
                var name: String
            }
            """,
            expandedSource: """
                struct NoDefaultState: Equatable, Sendable {
                    var name: String
                }

                @Observable
                @MainActor
                final class NoDefaultStateObserver: Sendable {
                    fileprivate(set) var name: String

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> String) {
                        self.name = _swiduxValue0()
                    }
                }

                extension NoDefaultState: SwiduxObservable {
                    typealias Observer = NoDefaultStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> NoDefaultStateObserver {
                        self.Observer(
                            state.name
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: NoDefaultStateObserver) {
                        observer.name = snapshot.name
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.name = _SwiduxRestore.restored(current.name, from: snapshot.name)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // Each observer member takes the narrower of the struct's and the member's
    // own access, so an internal or private field of a public struct is never
    // republished as a public, settable property of the observer. `private` becomes
    // `fileprivate`: the extension that reads it is another declaration in the file.
    // A setter-only modifier (`internal(set)`) doesn't narrow the member.
    func testMemberAccessIsNeverWidened() throws {
        assertMacroExpansion(
            """
            @Swidux
            public struct MixedAccess: Equatable, Sendable {
                public var shown: Int = 0
                public internal(set) var readOnly: Int = 0
                package var shared: Int = 0
                var hidden: Int = 0
                private var secret: Int = 0
            }
            """,
            expandedSource: """
                public struct MixedAccess: Equatable, Sendable {
                    public var shown: Int = 0
                    public internal(set) var readOnly: Int = 0
                    package var shared: Int = 0
                    var hidden: Int = 0
                    private var secret: Int = 0
                }

                @Observable
                @MainActor
                public final class MixedAccessObserver: Sendable {
                    public fileprivate(set) var shown: Int
                    public fileprivate(set) var readOnly: Int
                    package fileprivate(set) var shared: Int
                    fileprivate(set) var hidden: Int
                    fileprivate var secret: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: @autoclosure () -> Int, \
                _ _swiduxValue2: @autoclosure () -> Int, _ _swiduxValue3: @autoclosure () -> Int, \
                _ _swiduxValue4: @autoclosure () -> Int) {
                        self.shown = _swiduxValue0()
                        self.readOnly = _swiduxValue1()
                        self.shared = _swiduxValue2()
                        self.hidden = _swiduxValue3()
                        self.secret = _swiduxValue4()
                    }
                }

                extension MixedAccess: SwiduxObservable {
                    public typealias Observer = MixedAccessObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> MixedAccessObserver {
                        self.Observer(
                            state.shown,
                            state.readOnly,
                            state.shared,
                            state.hidden,
                            state.secret
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: MixedAccessObserver) {
                        observer.shown = snapshot.shown
                        observer.readOnly = snapshot.readOnly
                        observer.shared = snapshot.shared
                        observer.hidden = snapshot.hidden
                        observer.secret = snapshot.secret
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.shown = _SwiduxRestore.restored(current.shown, from: snapshot.shown)
                        self.readOnly = _SwiduxRestore.restored(current.readOnly, from: snapshot.readOnly)
                        self.shared = _SwiduxRestore.restored(current.shared, from: snapshot.shared)
                        self.hidden = _SwiduxRestore.restored(current.hidden, from: snapshot.hidden)
                        self.secret = _SwiduxRestore.restored(current.secret, from: snapshot.secret)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testPublicAccessControl() throws {
        assertMacroExpansion(
            """
            @Swidux
            public struct PublicState: Equatable, Sendable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                public struct PublicState: Equatable, Sendable {
                    var count: Int = 0
                }

                @Observable
                @MainActor
                public final class PublicStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension PublicState: SwiduxObservable {
                    public typealias Observer = PublicStateObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> PublicStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: PublicStateObserver) {
                        observer.count = snapshot.count
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macroSpecs: macroSpecs
        )
    }

    // MARK: Nested Type Qualification

    // The observer is a peer at *file* scope, so a property typed with one of the
    // struct's own nested types by its bare name generates an unresolvable
    // reference. Without these diagnostics the error surfaces inside the macro
    // expansion buffer instead of on the property the author wrote.

    func testUnqualifiedNestedTypeIsAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct PersistenceState: Equatable, Sendable {
                enum HydrationPhase: Sendable, Equatable {
                    case loading, ready
                }
                var phase: HydrationPhase = .loading
            }
            """,
            expandedSource: """
                struct PersistenceState: Equatable, Sendable {
                    enum HydrationPhase: Sendable, Equatable {
                        case loading, ready
                    }
                    var phase: HydrationPhase = .loading
                }

                @Observable
                @MainActor
                final class PersistenceStateObserver: Sendable {
                    fileprivate(set) var phase: PersistenceState.HydrationPhase

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> PersistenceState.HydrationPhase) {
                        self.phase = _swiduxValue0()
                    }
                }

                extension PersistenceState: SwiduxObservable {
                    typealias Observer = PersistenceStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> PersistenceStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PersistenceStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testQualifiedNestedTypeIsNotDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct PersistenceState: Equatable, Sendable {
                enum HydrationPhase: Sendable, Equatable {
                    case loading, ready
                }
                var phase: PersistenceState.HydrationPhase = .loading
            }
            """,
            expandedSource: """
                struct PersistenceState: Equatable, Sendable {
                    enum HydrationPhase: Sendable, Equatable {
                        case loading, ready
                    }
                    var phase: PersistenceState.HydrationPhase = .loading
                }

                @Observable
                @MainActor
                final class PersistenceStateObserver: Sendable {
                    fileprivate(set) var phase: PersistenceState.HydrationPhase

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> PersistenceState.HydrationPhase) {
                        self.phase = _swiduxValue0()
                    }
                }

                extension PersistenceState: SwiduxObservable {
                    typealias Observer = PersistenceStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> PersistenceStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PersistenceStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testUnqualifiedNestedTypeInOptionalIsAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct OptionalPhaseState: Equatable, Sendable {
                enum HydrationPhase: Sendable, Equatable {
                    case loading, ready
                }
                var phase: HydrationPhase? = nil
            }
            """,
            expandedSource: """
                struct OptionalPhaseState: Equatable, Sendable {
                    enum HydrationPhase: Sendable, Equatable {
                        case loading, ready
                    }
                    var phase: HydrationPhase? = nil
                }

                @Observable
                @MainActor
                final class OptionalPhaseStateObserver: Sendable {
                    fileprivate(set) var phase: OptionalPhaseState.HydrationPhase?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> OptionalPhaseState.HydrationPhase?) {
                        self.phase = _swiduxValue0()
                    }
                }

                extension OptionalPhaseState: SwiduxObservable {
                    typealias Observer = OptionalPhaseStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> OptionalPhaseStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: OptionalPhaseStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testUnqualifiedNestedTypeInGenericArgumentsIsAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct GenericPhaseState: Equatable, Sendable {
                enum HydrationPhase: Sendable, Equatable {
                    case loading, ready
                }
                var boxed: Optional<HydrationPhase> = nil
                var phases: Set<HydrationPhase> = []
            }
            """,
            expandedSource: """
                struct GenericPhaseState: Equatable, Sendable {
                    enum HydrationPhase: Sendable, Equatable {
                        case loading, ready
                    }
                    var boxed: Optional<HydrationPhase> = nil
                    var phases: Set<HydrationPhase> = []
                }

                @Observable
                @MainActor
                final class GenericPhaseStateObserver: Sendable {
                    fileprivate(set) var boxed: Optional<GenericPhaseState.HydrationPhase>
                    fileprivate(set) var phases: Set<GenericPhaseState.HydrationPhase>

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Optional<GenericPhaseState.HydrationPhase>, \
                _ _swiduxValue1: @autoclosure () -> Set<GenericPhaseState.HydrationPhase>) {
                        self.boxed = _swiduxValue0()
                        self.phases = _swiduxValue1()
                    }
                }

                extension GenericPhaseState: SwiduxObservable {
                    typealias Observer = GenericPhaseStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> GenericPhaseStateObserver {
                        self.Observer(
                            state.boxed,
                            state.phases
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: GenericPhaseStateObserver) {
                        observer.boxed = snapshot.boxed
                        observer.phases = snapshot.phases
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.boxed = _SwiduxRestore.restored(current.boxed, from: snapshot.boxed)
                        self.phases = _SwiduxRestore.restored(current.phases, from: snapshot.phases)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testUnqualifiedNestedTypeInCollectionsIsAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct CollectionState: Equatable, Sendable {
                enum HydrationPhase: Sendable, Equatable {
                    case loading, ready
                }
                var phases: [HydrationPhase] = []
                var map: [HydrationPhase: HydrationPhase] = [:]
            }
            """,
            expandedSource: """
                struct CollectionState: Equatable, Sendable {
                    enum HydrationPhase: Sendable, Equatable {
                        case loading, ready
                    }
                    var phases: [HydrationPhase] = []
                    var map: [HydrationPhase: HydrationPhase] = [:]
                }

                @Observable
                @MainActor
                final class CollectionStateObserver: Sendable {
                    fileprivate(set) var phases: [CollectionState.HydrationPhase]
                    fileprivate(set) var map: [CollectionState.HydrationPhase: CollectionState.HydrationPhase]

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> [CollectionState.HydrationPhase], \
                _ _swiduxValue1: @autoclosure () -> [CollectionState.HydrationPhase: CollectionState.HydrationPhase]) {
                        self.phases = _swiduxValue0()
                        self.map = _swiduxValue1()
                    }
                }

                extension CollectionState: SwiduxObservable {
                    typealias Observer = CollectionStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> CollectionStateObserver {
                        self.Observer(
                            state.phases,
                            state.map
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CollectionStateObserver) {
                        observer.phases = snapshot.phases
                        observer.map = snapshot.map
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.phases = _SwiduxRestore.restored(current.phases, from: snapshot.phases)
                        self.map = _SwiduxRestore.restored(current.map, from: snapshot.map)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testUnqualifiedNestedStructClassAndTypealiasAreAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct MixedNestedState: Equatable, Sendable {
                struct Config: Sendable, Equatable {
                    var limit: Int = 0
                }
                final class Handle: Sendable {
                    let token: Int = 0
                }
                typealias Count = Int
                var config: Config = .init()
                var handle: Handle? = nil
                var count: Count = 0
            }
            """,
            expandedSource: """
                struct MixedNestedState: Equatable, Sendable {
                    struct Config: Sendable, Equatable {
                        var limit: Int = 0
                    }
                    final class Handle: Sendable {
                        let token: Int = 0
                    }
                    typealias Count = Int
                    var config: Config = .init()
                    var handle: Handle? = nil
                    var count: Count = 0
                }

                @Observable
                @MainActor
                final class MixedNestedStateObserver: Sendable {
                    fileprivate(set) var config: MixedNestedState.Config
                    fileprivate(set) var handle: MixedNestedState.Handle?
                    fileprivate(set) var count: MixedNestedState.Count

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> MixedNestedState.Config, \
                _ _swiduxValue1: @autoclosure () -> MixedNestedState.Handle?, \
                _ _swiduxValue2: @autoclosure () -> MixedNestedState.Count) {
                        self.config = _swiduxValue0()
                        self.handle = _swiduxValue1()
                        self.count = _swiduxValue2()
                    }
                }

                extension MixedNestedState: SwiduxObservable {
                    typealias Observer = MixedNestedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> MixedNestedStateObserver {
                        self.Observer(
                            state.config,
                            state.handle,
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MixedNestedStateObserver) {
                        observer.config = snapshot.config
                        observer.handle = snapshot.handle
                        observer.count = snapshot.count
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.config = _SwiduxRestore.restored(current.config, from: snapshot.config)
                        self.handle = _SwiduxRestore.restored(current.handle, from: snapshot.handle)
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testUnqualifiedNestedTypeAsMemberBaseIsAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct MemberBaseState: Equatable, Sendable {
                struct Wrapper: Sendable, Equatable {
                    struct Inner: Sendable, Equatable {
                        var limit: Int = 0
                    }
                }
                var value: Wrapper.Inner = .init()
            }
            """,
            expandedSource: """
                struct MemberBaseState: Equatable, Sendable {
                    struct Wrapper: Sendable, Equatable {
                        struct Inner: Sendable, Equatable {
                            var limit: Int = 0
                        }
                    }
                    var value: Wrapper.Inner = .init()
                }

                @Observable
                @MainActor
                final class MemberBaseStateObserver: Sendable {
                    fileprivate(set) var value: MemberBaseState.Wrapper.Inner

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> MemberBaseState.Wrapper.Inner) {
                        self.value = _swiduxValue0()
                    }
                }

                extension MemberBaseState: SwiduxObservable {
                    typealias Observer = MemberBaseStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> MemberBaseStateObserver {
                        self.Observer(
                            state.value
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MemberBaseStateObserver) {
                        observer.value = snapshot.value
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.value = _SwiduxRestore.restored(current.value, from: snapshot.value)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    // A file-scope type of the same name is the *worst* case, so inside the struct
    // body the nested type shadows it and `@Swidux` auto-qualifies it with the
    // enclosing struct's name.
    func testNestedTypeShadowingFileScopeTypeIsAutoQualified() throws {
        assertMacroExpansion(
            """
            enum Phase: Sendable, Equatable {
                case idle
            }

            @Swidux
            struct ShadowState: Equatable, Sendable {
                enum Phase: Sendable, Equatable {
                    case loading
                }
                var phase: Phase = .loading
            }
            """,
            expandedSource: """
                enum Phase: Sendable, Equatable {
                    case idle
                }
                struct ShadowState: Equatable, Sendable {
                    enum Phase: Sendable, Equatable {
                        case loading
                    }
                    var phase: Phase = .loading
                }

                @Observable
                @MainActor
                final class ShadowStateObserver: Sendable {
                    fileprivate(set) var phase: ShadowState.Phase

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> ShadowState.Phase) {
                        self.phase = _swiduxValue0()
                    }
                }

                extension ShadowState: SwiduxObservable {
                    typealias Observer = ShadowStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ShadowStateObserver {
                        self.Observer(
                            state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ShadowStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    // `@Slice` auto-qualifies bare nested slice types across the observer and
    // generated `makeObserver`/`apply` calls.
    func testUnqualifiedNestedSliceTypeIsAutoQualified() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct SliceParentState: Equatable, Sendable {
                struct ChildState: Equatable, Sendable {
                    var count: Int = 0
                }
                @Slice var child: ChildState = .init()
            }
            """,
            expandedSource: """
                struct SliceParentState: Equatable, Sendable {
                    struct ChildState: Equatable, Sendable {
                        var count: Int = 0
                    }
                    var child: ChildState = .init()
                }

                @Observable
                @MainActor
                final class SliceParentStateObserver: Sendable {
                    let child: SliceParentState.ChildState.Observer

                    fileprivate init(_ _swiduxValue0: SliceParentState.ChildState.Observer) {
                        self.child = _swiduxValue0
                    }
                }

                extension SliceParentState: SwiduxObservable {
                    typealias Observer = SliceParentStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> SliceParentStateObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SliceParentStateObserver) {
                        _SwiduxRestore.apply(snapshot.child, to: observer.child)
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
            macroSpecs: macroSpecs
        )
    }

    // The diagnostic tracks what the classifier actually emits. A nested type used
    // only by a computed property never reaches the observer, so flagging it would
    // be a false positive.
    func testNestedTypeUsedOnlyByComputedPropertyIsNotDiagnosed() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ComputedOnlyState: Equatable, Sendable {
                enum Phase: Sendable, Equatable {
                    case loading
                }
                var count: Int = 0
                var phase: Phase { .loading }
            }
            """,
            expandedSource: """
                struct ComputedOnlyState: Equatable, Sendable {
                    enum Phase: Sendable, Equatable {
                        case loading
                    }
                    var count: Int = 0
                    var phase: Phase { .loading }
                }

                @Observable
                @MainActor
                final class ComputedOnlyStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension ComputedOnlyState: SwiduxObservable {
                    typealias Observer = ComputedOnlyStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ComputedOnlyStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ComputedOnlyStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    // MARK: Audit Regressions

    func testSliceCustomDefaultsAndUndefaultedSlice() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct CustomSliceParent: Equatable, Sendable {
                @Slice var customized: ChildState = ChildState(count: 42)
                @Slice var inferredInit: DetailState = .init(title: "Hi")
                @Slice var required: RequiredState
            }
            """,
            expandedSource: """
                struct CustomSliceParent: Equatable, Sendable {
                    var customized: ChildState = ChildState(count: 42)
                    var inferredInit: DetailState = .init(title: "Hi")
                    var required: RequiredState
                }

                @Observable
                @MainActor
                final class CustomSliceParentObserver: Sendable {
                    let customized: ChildState.Observer
                    let inferredInit: DetailState.Observer
                    let required: RequiredState.Observer

                    fileprivate init(_ _swiduxValue0: ChildState.Observer, _ _swiduxValue1: DetailState.Observer, \
                _ _swiduxValue2: RequiredState.Observer) {
                        self.customized = _swiduxValue0
                        self.inferredInit = _swiduxValue1
                        self.required = _swiduxValue2
                    }
                }

                extension CustomSliceParent: SwiduxObservable {
                    typealias Observer = CustomSliceParentObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> CustomSliceParentObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.customized),
                            _SwiduxRestore.makeObserver(for: state.inferredInit),
                            _SwiduxRestore.makeObserver(for: state.required)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CustomSliceParentObserver) {
                        _SwiduxRestore.apply(snapshot.customized, to: observer.customized)
                        _SwiduxRestore.apply(snapshot.inferredInit, to: observer.inferredInit)
                        _SwiduxRestore.apply(snapshot.required, to: observer.required)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.customized = _SwiduxRestore.restored(current.customized, from: snapshot.customized)
                        self.inferredInit = _SwiduxRestore.restored(current.inferredInit, from: snapshot.inferredInit)
                        self.required = _SwiduxRestore.restored(current.required, from: snapshot.required)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testPublicStructWithUndefaultedSliceOmitsZeroArgInit() throws {
        assertMacroExpansion(
            """
            @Swidux
            public struct PublicRequiredSliceParent: Equatable, Sendable {
                @Slice public var required: ChildState
            }
            """,
            expandedSource: """
                public struct PublicRequiredSliceParent: Equatable, Sendable {
                    public var required: ChildState
                }

                @Observable
                @MainActor
                public final class PublicRequiredSliceParentObserver: Sendable {
                    public let required: ChildState.Observer

                    fileprivate init(_ _swiduxValue0: ChildState.Observer) {
                        self.required = _swiduxValue0
                    }
                }

                extension PublicRequiredSliceParent: SwiduxObservable {
                    public typealias Observer = PublicRequiredSliceParentObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> PublicRequiredSliceParentObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.required)
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: PublicRequiredSliceParentObserver) {
                        _SwiduxRestore.apply(snapshot.required, to: observer.required)
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.required = _SwiduxRestore.restored(current.required, from: snapshot.required)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testModuleQualifiedSliceAttributeIsRecognized() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct QualifiedSliceParent: Equatable, Sendable {
                @Swidux.Slice var child: ChildState = ChildState(count: 7)
            }
            """,
            expandedSource: """
                struct QualifiedSliceParent: Equatable, Sendable {
                    @Swidux.Slice var child: ChildState = ChildState(count: 7)
                }

                @Observable
                @MainActor
                final class QualifiedSliceParentObserver: Sendable {
                    let child: ChildState.Observer

                    fileprivate init(_ _swiduxValue0: ChildState.Observer) {
                        self.child = _swiduxValue0
                    }
                }

                extension QualifiedSliceParent: SwiduxObservable {
                    typealias Observer = QualifiedSliceParentObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> QualifiedSliceParentObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: QualifiedSliceParentObserver) {
                        _SwiduxRestore.apply(snapshot.child, to: observer.child)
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
            macroSpecs: macroSpecs
        )
    }

    func testBacktickedKeywordIdentifiers() throws {
        assertMacroExpansion(
            """
            enum `enum` {
                @Swidux
                struct `Type`: Equatable, Sendable {
                    var `default`: Int = 0
                    @Slice var `switch`: `Child` = .init()
                }
            }
            """,
            expandedSource: """
                enum `enum` {
                    struct `Type`: Equatable, Sendable {
                        var `default`: Int = 0
                        var `switch`: `Child` = .init()
                    }

                    @Observable
                    @MainActor
                    final class TypeObserver: Sendable {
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
                        let `switch`: `Child`.Observer

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: `Child`.Observer) {
                            self._swiduxBacking0 = _swiduxValue0()
                            self.`switch` = _swiduxValue1
                        }
                    }
                }

                extension `enum`.`Type`: SwiduxObservable {
                    typealias Observer = `enum`.TypeObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> `enum`.TypeObserver {
                        self.Observer(
                            state.`default`,
                            _SwiduxRestore.makeObserver(for: state.`switch`)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: `enum`.TypeObserver) {
                        observer.`default` = snapshot.`default`
                        _SwiduxRestore.apply(snapshot.`switch`, to: observer.`switch`)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.`default` = _SwiduxRestore.restored(current.`default`, from: snapshot.`default`)
                        self.`switch` = _SwiduxRestore.restored(current.`switch`, from: snapshot.`switch`)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testEnclosingPrivateContainerCapsPublicStateToFileprivate() throws {
        assertMacroExpansion(
            """
            private enum Outer {
                @Swidux
                public struct State: Equatable, Sendable {
                    public var count: Int = 0
                }
            }
            """,
            expandedSource: """
                private enum Outer {
                    public struct State: Equatable, Sendable {
                        public var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    fileprivate final class StateObserver: Sendable {
                        fileprivate var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Outer.State: SwiduxObservable {
                    fileprivate typealias Observer = Outer.StateObserver

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> Outer.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: Outer.StateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testEnclosingInternalContainerCapsPublicStateToInternal() throws {
        assertMacroExpansion(
            """
            enum Outer {
                @Swidux
                public struct State: Equatable, Sendable {
                    public var count: Int = 0
                }
            }
            """,
            expandedSource: """
                enum Outer {
                    public struct State: Equatable, Sendable {
                        public var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    final class StateObserver: Sendable {
                        fileprivate(set) var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Outer.State: SwiduxObservable {
                    typealias Observer = Outer.StateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Outer.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Outer.StateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testPublicExtensionInheritsAccessLevel() throws {
        assertMacroExpansion(
            """
            public extension Feature {
                @Swidux
                struct State: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                public extension Feature {
                    struct State: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    final class StateObserver: Sendable {
                        fileprivate(set) var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    public typealias Observer = Feature.StateObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> Feature.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
                        observer.count = snapshot.count
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macroSpecs: macroSpecs
        )
    }

    func testPackageExtensionInheritsAccessLevel() throws {
        assertMacroExpansion(
            """
            package extension Feature {
                @Swidux
                struct State: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                package extension Feature {
                    struct State: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    final class StateObserver: Sendable {
                        fileprivate(set) var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    package typealias Observer = Feature.StateObserver

                    @MainActor
                    package static func makeObserver(from state: Self) -> Feature.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    package static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
                        observer.count = snapshot.count
                    }

                    package nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macroSpecs: macroSpecs
        )
    }

    func testPrivateExtensionInheritsFileprivateWithoutRedundantModifier() throws {
        assertMacroExpansion(
            """
            private extension Feature {
                @Swidux
                struct State: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                private extension Feature {
                    struct State: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    final class StateObserver: Sendable {
                        fileprivate var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    fileprivate typealias Observer = Feature.StateObserver

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> Feature.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testFunctionTypedPropertiesUseAutoclosureParameters() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct HandlerState {
                var onStep: (Int) -> Void = { _ in }
                var onSendable: @Sendable () -> Void = {}
            }
            """,
            expandedSource: """
                struct HandlerState {
                    var onStep: (Int) -> Void = { _ in }
                    var onSendable: @Sendable () -> Void = {}
                }

                @Observable
                @MainActor
                final class HandlerStateObserver: Sendable {
                    fileprivate(set) var onStep: (Int) -> Void
                    fileprivate(set) var onSendable: @Sendable () -> Void

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> (Int) -> Void, \
                _ _swiduxValue1: @autoclosure () -> @Sendable () -> Void) {
                        self.onStep = _swiduxValue0()
                        self.onSendable = _swiduxValue1()
                    }
                }

                extension HandlerState: SwiduxObservable {
                    typealias Observer = HandlerStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> HandlerStateObserver {
                        self.Observer(
                            state.onStep,
                            state.onSendable
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HandlerStateObserver) {
                        observer.onStep = snapshot.onStep
                        observer.onSendable = snapshot.onSendable
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.onStep = _SwiduxRestore.restored(current.onStep, from: snapshot.onStep)
                        self.onSendable = _SwiduxRestore.restored(current.onSendable, from: snapshot.onSendable)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testParenthesizedAndOptionalFunctionTypedPropertiesUseAutoclosureParameters() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct ParenHandlerState {
                var fn: ((Int) -> Void) = { _ in }
                var opt: (() -> Void)? = nil
            }
            """,
            expandedSource: """
                struct ParenHandlerState {
                    var fn: ((Int) -> Void) = { _ in }
                    var opt: (() -> Void)? = nil
                }

                @Observable
                @MainActor
                final class ParenHandlerStateObserver: Sendable {
                    fileprivate(set) var fn: ((Int) -> Void)
                    fileprivate(set) var opt: (() -> Void)?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> ((Int) -> Void), \
                _ _swiduxValue1: @autoclosure () -> (() -> Void)?) {
                        self.fn = _swiduxValue0()
                        self.opt = _swiduxValue1()
                    }
                }

                extension ParenHandlerState: SwiduxObservable {
                    typealias Observer = ParenHandlerStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ParenHandlerStateObserver {
                        self.Observer(
                            state.fn,
                            state.opt
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ParenHandlerStateObserver) {
                        observer.fn = snapshot.fn
                        observer.opt = snapshot.opt
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.fn = _SwiduxRestore.restored(current.fn, from: snapshot.fn)
                        self.opt = _SwiduxRestore.restored(current.opt, from: snapshot.opt)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )

        assertMacroExpansion(
            """
            @Swidux
            struct ParenSendableState {
                var cb: (@Sendable () -> Void) = {}
            }
            """,
            expandedSource: """
                struct ParenSendableState {
                    var cb: (@Sendable () -> Void) = {}
                }

                @Observable
                @MainActor
                final class ParenSendableStateObserver: Sendable {
                    fileprivate(set) var cb: (@Sendable () -> Void)

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> (@Sendable () -> Void)) {
                        self.cb = _swiduxValue0()
                    }
                }

                extension ParenSendableState: SwiduxObservable {
                    typealias Observer = ParenSendableStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ParenSendableStateObserver {
                        self.Observer(
                            state.cb
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ParenSendableStateObserver) {
                        observer.cb = snapshot.cb
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.cb = _SwiduxRestore.restored(current.cb, from: snapshot.cb)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testInternalStructWithFileScopeIdentifierDefaultSeparatesInits() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct FileDefaultState: Equatable, Sendable {
                var count: Int = defaultCount
            }
            """,
            expandedSource: """
                struct FileDefaultState: Equatable, Sendable {
                    var count: Int = defaultCount
                }

                @Observable
                @MainActor
                final class FileDefaultStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension FileDefaultState: SwiduxObservable {
                    typealias Observer = FileDefaultStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> FileDefaultStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FileDefaultStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testAvailabilityAttributesPropagateToObserverAndExtension() throws {
        assertMacroExpansion(
            """
            @available(macOS 15.0, *)
            enum Feature {
                @available(iOS 18.0, *)
                @Swidux
                struct GatedState: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                @available(macOS 15.0, *)
                enum Feature {
                    @available(iOS 18.0, *)
                    struct GatedState: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @available(iOS 18.0, *)
                    @Observable
                    @MainActor
                    final class GatedStateObserver: Sendable {
                        fileprivate(set) var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                @available(macOS 15.0, *)
                @available(iOS 18.0, *)
                extension Feature.GatedState: SwiduxObservable {
                    typealias Observer = Feature.GatedStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Feature.GatedStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Feature.GatedStateObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testPropertyNamedSwiduxRestoreExpandsAndUnderscoreCollides() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct RestoreShadowState: Equatable, Sendable {
                var SwiduxRestore: Int = 0
            }
            """,
            expandedSource: """
                struct RestoreShadowState: Equatable, Sendable {
                    var SwiduxRestore: Int = 0
                }

                @Observable
                @MainActor
                final class RestoreShadowStateObserver: Sendable {
                    fileprivate(set) var SwiduxRestore: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.SwiduxRestore = _swiduxValue0()
                    }
                }

                extension RestoreShadowState: SwiduxObservable {
                    typealias Observer = RestoreShadowStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> RestoreShadowStateObserver {
                        self.Observer(
                            state.SwiduxRestore
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: RestoreShadowStateObserver) {
                        observer.SwiduxRestore = snapshot.SwiduxRestore
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.SwiduxRestore = _SwiduxRestore.restored(current.SwiduxRestore, from: \
                snapshot.SwiduxRestore)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )

        assertMacroExpansion(
            """
            @Swidux
            struct InternalRestoreShadowState: Equatable, Sendable {
                var _SwiduxRestore: Int = 0
            }
            """,
            expandedSource: """
                struct InternalRestoreShadowState: Equatable, Sendable {
                    var _SwiduxRestore: Int = 0
                }

                @Observable
                @MainActor
                final class InternalRestoreShadowStateObserver: Sendable {
                    fileprivate(set) var _SwiduxRestore: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self._SwiduxRestore = _swiduxValue0()
                    }
                }

                extension InternalRestoreShadowState: SwiduxObservable {
                    typealias Observer = InternalRestoreShadowStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> InternalRestoreShadowStateObserver {
                        self.Observer(
                            state._SwiduxRestore
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: InternalRestoreShadowStateObserver) {
                        observer._SwiduxRestore = snapshot._SwiduxRestore
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self._SwiduxRestore = _SwiduxRestore.restored(current._SwiduxRestore, from: \
                snapshot._SwiduxRestore)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Property '_SwiduxRestore' collides with storage synthesized by @Observable on the generated observer class; rename '_SwiduxRestore'",
                    line: 3,
                    column: 9
                )
            ],
            macroSpecs: macroSpecs
        )
    }

    func testSetterRestrictionsAndImplicitOptionalNilDefaults() throws {
        assertMacroExpansion(
            """
            @Swidux
            public struct SetterState: Equatable, Sendable {
                public private(set) var secret: Int = 0
                public fileprivate(set) var fileLocal: Int = 0
                public package(set) var pkg: Int = 0
                public var note: String?
            }
            """,
            expandedSource: """
                public struct SetterState: Equatable, Sendable {
                    public private(set) var secret: Int = 0
                    public fileprivate(set) var fileLocal: Int = 0
                    public package(set) var pkg: Int = 0
                    public var note: String?
                }

                @Observable
                @MainActor
                public final class SetterStateObserver: Sendable {
                    public fileprivate(set) var secret: Int
                    public fileprivate(set) var fileLocal: Int
                    public fileprivate(set) var pkg: Int
                    public fileprivate(set) var note: String?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: @autoclosure () -> Int, \
                _ _swiduxValue2: @autoclosure () -> Int, _ _swiduxValue3: @autoclosure () -> String?) {
                        self.secret = _swiduxValue0()
                        self.fileLocal = _swiduxValue1()
                        self.pkg = _swiduxValue2()
                        self.note = _swiduxValue3()
                    }
                }

                extension SetterState: SwiduxObservable {
                    public typealias Observer = SetterStateObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> SetterStateObserver {
                        self.Observer(
                            state.secret,
                            state.fileLocal,
                            state.pkg,
                            state.note
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: SetterStateObserver) {
                        observer.secret = snapshot.secret
                        observer.fileLocal = snapshot.fileLocal
                        observer.pkg = snapshot.pkg
                        observer.note = snapshot.note
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.secret = _SwiduxRestore.restored(current.secret, from: snapshot.secret)
                        self.fileLocal = _SwiduxRestore.restored(current.fileLocal, from: snapshot.fileLocal)
                        self.pkg = _SwiduxRestore.restored(current.pkg, from: snapshot.pkg)
                        self.note = _SwiduxRestore.restored(current.note, from: snapshot.note)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testObserverNamedStructExpandsCleanly() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct Observer: Equatable, Sendable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                struct Observer: Equatable, Sendable {
                    var count: Int = 0
                }

                @Observable
                @MainActor
                final class ObserverObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension Observer: SwiduxObservable {
                    typealias Observer = ObserverObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> ObserverObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ObserverObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testNamespacedSiblingAndInnerSlicesUseTypeOfInExtension() throws {
        assertMacroExpansion(
            """
            enum Feature {
                @Swidux
                struct State: Equatable, Sendable {
                    @Swidux
                    struct Inner: Equatable, Sendable {
                        var value: Int = 0
                    }
                    @Slice var sibling: ChildState = .init()
                    @Slice var inner: Inner = .init()
                }
            }
            """,
            expandedSource: """
                enum Feature {
                    struct State: Equatable, Sendable {
                        struct Inner: Equatable, Sendable {
                            var value: Int = 0
                        }

                        @Observable
                        @MainActor
                        final class InnerObserver: Sendable {
                            fileprivate(set) var value: Int

                            fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                                self.value = _swiduxValue0()
                            }
                        }
                        var sibling: ChildState = .init()
                        var inner: Inner = .init()
                    }

                    @Observable
                    @MainActor
                    final class StateObserver: Sendable {
                        let sibling: ChildState.Observer
                        let inner: State.Inner.Observer

                        fileprivate init(_ _swiduxValue0: ChildState.Observer, _ _swiduxValue1: State.Inner.Observer) {
                            self.sibling = _swiduxValue0
                            self.inner = _swiduxValue1
                        }
                    }
                }

                extension Feature.State.Inner: SwiduxObservable {
                    typealias Observer = Feature.State.InnerObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Feature.State.InnerObserver {
                        self.Observer(
                            state.value
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Feature.State.InnerObserver) {
                        observer.value = snapshot.value
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.value = _SwiduxRestore.restored(current.value, from: snapshot.value)
                    }
                }

                extension Feature.State: SwiduxObservable {
                    typealias Observer = Feature.StateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> Feature.StateObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.sibling),
                            _SwiduxRestore.makeObserver(for: state.inner)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
                        _SwiduxRestore.apply(snapshot.sibling, to: observer.sibling)
                        _SwiduxRestore.apply(snapshot.inner, to: observer.inner)
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.sibling = _SwiduxRestore.restored(current.sibling, from: snapshot.sibling)
                        self.inner = _SwiduxRestore.restored(current.inner, from: snapshot.inner)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testNestedFunctionTypeAliasPropertiesUseAutoclosureParameters() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct AliasClosureState: Equatable, Sendable {
                typealias Callback = @Sendable () -> Void
                typealias WrappedCallback = (Callback)
                var onDone: Callback = {}
                var onSelfDone: Self.Callback = {}
                var onWrapped: WrappedCallback = {}
                var onOptional: Callback? = nil
            }
            """,
            expandedSource: """
                struct AliasClosureState: Equatable, Sendable {
                    typealias Callback = @Sendable () -> Void
                    typealias WrappedCallback = (Callback)
                    var onDone: Callback = {}
                    var onSelfDone: Self.Callback = {}
                    var onWrapped: WrappedCallback = {}
                    var onOptional: Callback? = nil
                }

                @Observable
                @MainActor
                final class AliasClosureStateObserver: Sendable {
                    fileprivate(set) var onDone: AliasClosureState.Callback
                    fileprivate(set) var onSelfDone: AliasClosureState.Callback
                    fileprivate(set) var onWrapped: AliasClosureState.WrappedCallback
                    fileprivate(set) var onOptional: AliasClosureState.Callback?

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> AliasClosureState.Callback, \
                _ _swiduxValue1: @autoclosure () -> AliasClosureState.Callback, \
                _ _swiduxValue2: @autoclosure () -> AliasClosureState.WrappedCallback, \
                _ _swiduxValue3: @autoclosure () -> AliasClosureState.Callback?) {
                        self.onDone = _swiduxValue0()
                        self.onSelfDone = _swiduxValue1()
                        self.onWrapped = _swiduxValue2()
                        self.onOptional = _swiduxValue3()
                    }
                }

                extension AliasClosureState: SwiduxObservable {
                    typealias Observer = AliasClosureStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> AliasClosureStateObserver {
                        self.Observer(
                            state.onDone,
                            state.onSelfDone,
                            state.onWrapped,
                            state.onOptional
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: AliasClosureStateObserver) {
                        observer.onDone = snapshot.onDone
                        observer.onSelfDone = snapshot.onSelfDone
                        observer.onWrapped = snapshot.onWrapped
                        observer.onOptional = snapshot.onOptional
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.onDone = _SwiduxRestore.restored(current.onDone, from: snapshot.onDone)
                        self.onSelfDone = _SwiduxRestore.restored(current.onSelfDone, from: snapshot.onSelfDone)
                        self.onWrapped = _SwiduxRestore.restored(current.onWrapped, from: snapshot.onWrapped)
                        self.onOptional = _SwiduxRestore.restored(current.onOptional, from: snapshot.onOptional)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testGenericAndOuterQualifiedNestedFunctionTypeAliasesUseAutoclosureParameters() throws {
        assertMacroExpansion(
            """
            enum OuterNS {
                @Swidux
                struct NestedAliasState: Equatable, Sendable {
                    typealias Handler<T> = @Sendable (T) -> Void
                    typealias IntHandler = Handler<Int>
                    var onInt: Handler<Int> = { _ in }
                    var onIntAlias: IntHandler = { _ in }
                    var onQualified: OuterNS.NestedAliasState.Handler<Int> = { _ in }
                }
            }
            """,
            expandedSource: """
                enum OuterNS {
                    struct NestedAliasState: Equatable, Sendable {
                        typealias Handler<T> = @Sendable (T) -> Void
                        typealias IntHandler = Handler<Int>
                        var onInt: Handler<Int> = { _ in }
                        var onIntAlias: IntHandler = { _ in }
                        var onQualified: OuterNS.NestedAliasState.Handler<Int> = { _ in }
                    }

                    @Observable
                    @MainActor
                    final class NestedAliasStateObserver: Sendable {
                        fileprivate(set) var onInt: NestedAliasState.Handler<Int>
                        fileprivate(set) var onIntAlias: NestedAliasState.IntHandler
                        fileprivate(set) var onQualified: OuterNS.NestedAliasState.Handler<Int>

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> NestedAliasState.Handler<Int>, \
                _ _swiduxValue1: @autoclosure () -> NestedAliasState.IntHandler, \
                _ _swiduxValue2: @autoclosure () -> OuterNS.NestedAliasState.Handler<Int>) {
                            self.onInt = _swiduxValue0()
                            self.onIntAlias = _swiduxValue1()
                            self.onQualified = _swiduxValue2()
                        }
                    }
                }

                extension OuterNS.NestedAliasState: SwiduxObservable {
                    typealias Observer = OuterNS.NestedAliasStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> OuterNS.NestedAliasStateObserver {
                        self.Observer(
                            state.onInt,
                            state.onIntAlias,
                            state.onQualified
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: OuterNS.NestedAliasStateObserver) {
                        observer.onInt = snapshot.onInt
                        observer.onIntAlias = snapshot.onIntAlias
                        observer.onQualified = snapshot.onQualified
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.onInt = _SwiduxRestore.restored(current.onInt, from: snapshot.onInt)
                        self.onIntAlias = _SwiduxRestore.restored(current.onIntAlias, from: snapshot.onIntAlias)
                        self.onQualified = _SwiduxRestore.restored(current.onQualified, from: snapshot.onQualified)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testBacktickedBackingCollisionAvoidanceAndIUOAutoclosure() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct BackingCollisionAndIUOState: Equatable, Sendable {
                var `default`: Int = 0
                var _swiduxBacking0: Int = 1
                var title: String! = nil
            }
            """,
            expandedSource: """
                struct BackingCollisionAndIUOState: Equatable, Sendable {
                    var `default`: Int = 0
                    var _swiduxBacking0: Int = 1
                    var title: String! = nil
                }

                @Observable
                @MainActor
                final class BackingCollisionAndIUOStateObserver: Sendable {
                    @ObservationIgnored
                    private var _swiduxBacking0_: Int

                    fileprivate(set) var `default`: Int {
                        get {
                            access(keyPath: \\.`default`)
                            return _swiduxBacking0_
                        }
                        set {
                            guard _SwiduxRestore.shouldNotifyObservers(_swiduxBacking0_, newValue) else {
                                _swiduxBacking0_ = newValue
                                return
                            }
                            withMutation(keyPath: \\.`default`) {
                                _swiduxBacking0_ = newValue
                            }
                        }
                    }
                    fileprivate(set) var _swiduxBacking0: Int
                    fileprivate(set) var title: String!

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, \
                _ _swiduxValue1: @autoclosure () -> Int, _ _swiduxValue2: @autoclosure () -> String?) {
                        self._swiduxBacking0_ = _swiduxValue0()
                        self._swiduxBacking0 = _swiduxValue1()
                        self.title = _swiduxValue2()
                    }
                }

                extension BackingCollisionAndIUOState: SwiduxObservable {
                    typealias Observer = BackingCollisionAndIUOStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> BackingCollisionAndIUOStateObserver {
                        self.Observer(
                            state.`default`,
                            state._swiduxBacking0,
                            state.title
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: BackingCollisionAndIUOStateObserver) {
                        observer.`default` = snapshot.`default`
                        observer._swiduxBacking0 = snapshot._swiduxBacking0
                        observer.title = snapshot.title
                    }

                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.`default` = _SwiduxRestore.restored(current.`default`, from: snapshot.`default`)
                        self._swiduxBacking0 = _SwiduxRestore.restored(current._swiduxBacking0, from: \
                snapshot._swiduxBacking0)
                        self.title = _SwiduxRestore.restored(current.title, from: snapshot.title)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testPublicAndPackageExtensionNestedNamespaceInheritance() throws {
        assertMacroExpansion(
            """
            public extension Outer {
                enum Middle {
                    @Swidux
                    public nonisolated struct State: Equatable, Sendable {
                        public var count: Int = 0
                    }
                }
            }
            """,
            expandedSource: """
                public extension Outer {
                    enum Middle {
                        public nonisolated struct State: Equatable, Sendable {
                            public var count: Int = 0
                        }

                        @Observable
                        @MainActor
                        public final class StateObserver: Sendable {
                            public fileprivate(set) var count: Int

                            fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                                self.count = _swiduxValue0()
                            }
                        }
                    }
                }

                extension Outer.Middle.State: SwiduxObservable {
                    public typealias Observer = Outer.Middle.StateObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> Outer.Middle.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: Outer.Middle.StateObserver) {
                        observer.count = snapshot.count
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macroSpecs: macroSpecs
        )

        assertMacroExpansion(
            """
            package extension Outer {
                enum Middle {
                    @Swidux
                    package nonisolated struct State: Equatable, Sendable {
                        package var count: Int = 0
                    }
                }
            }
            """,
            expandedSource: """
                package extension Outer {
                    enum Middle {
                        package nonisolated struct State: Equatable, Sendable {
                            package var count: Int = 0
                        }

                        @Observable
                        @MainActor
                        package final class StateObserver: Sendable {
                            package fileprivate(set) var count: Int

                            fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                                self.count = _swiduxValue0()
                            }
                        }
                    }
                }

                extension Outer.Middle.State: SwiduxObservable {
                    package typealias Observer = Outer.Middle.StateObserver

                    @MainActor
                    package static func makeObserver(from state: Self) -> Outer.Middle.StateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    package static func apply(_ snapshot: Self, to observer: Outer.Middle.StateObserver) {
                        observer.count = snapshot.count
                    }

                    package nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macroSpecs: macroSpecs
        )
    }

    func testAlreadyConformingTypeOmitsRedundantConformanceClause() throws {
        assertMacroExpansion(
            """
            @Swidux
            struct AppState: SwiduxObservable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                struct AppState: SwiduxObservable {
                    var count: Int = 0
                }

                @Observable
                @MainActor
                final class AppStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension AppState {
                    typealias Observer = AppStateObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> AppStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: AppStateObserver) {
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
            macroSpecs: [
                "Swidux": MacroSpec(type: SwiduxMacro.self, conformances: [])
            ]
        )
    }

    func testUsableFromInlinePropagatesToPeerAndConformance() throws {
        assertMacroExpansion(
            """
            @Swidux
            @usableFromInline
            struct InlineState: Equatable, Sendable {
                var count: Int = 0
            }
            """,
            expandedSource: """
                @usableFromInline
                struct InlineState: Equatable, Sendable {
                    var count: Int = 0
                }

                @Observable
                @MainActor
                @usableFromInline
                final class InlineStateObserver: Sendable {
                    fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension InlineState: SwiduxObservable {
                    @usableFromInline
                    typealias Observer = InlineStateObserver

                    @MainActor
                    @usableFromInline
                    static func makeObserver(from state: Self) -> InlineStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    @usableFromInline
                    static func apply(_ snapshot: Self, to observer: InlineStateObserver) {
                        observer.count = snapshot.count
                    }

                    @usableFromInline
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
            macroSpecs: macroSpecs
        )
    }

    func testUsableFromInlinePackagePropagatesToPeerAndConformance() throws {
        assertMacroExpansion(
            """
            @Swidux
            @usableFromInline
            package struct PkgState: Equatable, Sendable {
                package var count: Int = 0
            }
            """,
            expandedSource: """
                @usableFromInline
                package struct PkgState: Equatable, Sendable {
                    package var count: Int = 0
                }

                @Observable
                @MainActor
                @usableFromInline
                package final class PkgStateObserver: Sendable {
                    package fileprivate(set) var count: Int

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self.count = _swiduxValue0()
                    }
                }

                extension PkgState: SwiduxObservable {
                    @usableFromInline
                    package typealias Observer = PkgStateObserver

                    @MainActor
                    @usableFromInline
                    package static func makeObserver(from state: Self) -> PkgStateObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    @usableFromInline
                    package static func apply(_ snapshot: Self, to observer: PkgStateObserver) {
                        observer.count = snapshot.count
                    }

                    @usableFromInline
                    package nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macroSpecs: macroSpecs
        )
    }

    func testPublicStructInsideUsableFromInlineContainerPropagatesUsableFromInline() throws {
        assertMacroExpansion(
            """
            @usableFromInline
            enum NS {
                @Swidux
                public struct Child: Equatable, Sendable {
                    public var count: Int = 0
                }
            }
            """,
            expandedSource: """
                @usableFromInline
                enum NS {
                    public struct Child: Equatable, Sendable {
                        public var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    @usableFromInline
                    final class ChildObserver: Sendable {
                        @ObservationIgnored
                        private var _swiduxBacking0: Int

                        @usableFromInline
                        fileprivate(set) var count: Int {
                            get {
                                access(keyPath: \\.count)
                                return _swiduxBacking0
                            }
                            set {
                                guard _SwiduxRestore.shouldNotifyObservers(_swiduxBacking0, newValue) else {
                                    _swiduxBacking0 = newValue
                                    return
                                }
                                withMutation(keyPath: \\.count) {
                                    _swiduxBacking0 = newValue
                                }
                            }
                        }

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self._swiduxBacking0 = _swiduxValue0()
                        }
                    }
                }

                extension NS.Child: SwiduxObservable {
                    @usableFromInline
                    typealias Observer = NS.ChildObserver

                    @MainActor
                    @usableFromInline
                    static func makeObserver(from state: Self) -> NS.ChildObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    @usableFromInline
                    static func apply(_ snapshot: Self, to observer: NS.ChildObserver) {
                        observer.count = snapshot.count
                    }

                    @usableFromInline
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
            macroSpecs: macroSpecs
        )
    }

    func testPlainStructInsideUsableFromInlineContainerDoesNotEmitUsableFromInline() throws {
        assertMacroExpansion(
            """
            @usableFromInline
            enum NS {
                @Swidux
                struct Plain: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                @usableFromInline
                enum NS {
                    struct Plain: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    final class PlainObserver: Sendable {
                        fileprivate(set) var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension NS.Plain: SwiduxObservable {
                    typealias Observer = NS.PlainObserver

                    @MainActor
                    static func makeObserver(from state: Self) -> NS.PlainObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: NS.PlainObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testUsableFromInlineInRestrictedContainerDoesNotEmitUsableFromInline() throws {
        assertMacroExpansion(
            """
            fileprivate enum Host {
                @Swidux
                @usableFromInline
                struct Hidden: Equatable, Sendable {
                    var count: Int = 0
                }
            }
            """,
            expandedSource: """
                fileprivate enum Host {
                    @usableFromInline
                    struct Hidden: Equatable, Sendable {
                        var count: Int = 0
                    }

                    @Observable
                    @MainActor
                    fileprivate final class HiddenObserver: Sendable {
                        fileprivate var count: Int

                        fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                            self.count = _swiduxValue0()
                        }
                    }
                }

                extension Host.Hidden: SwiduxObservable {
                    fileprivate typealias Observer = Host.HiddenObserver

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> Host.HiddenObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: Host.HiddenObserver) {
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
            macroSpecs: macroSpecs
        )
    }

    func testUsableFromInlineMembersPropagateToObserverProperties() throws {
        assertMacroExpansion(
            """
            @Swidux
            @usableFromInline
            struct S: Equatable, Sendable {
                @usableFromInline
                var count: Int = 0
                @usableFromInline
                @Slice var sub: Sub = .init()
            }
            """,
            expandedSource: """
                @usableFromInline
                struct S: Equatable, Sendable {
                    @usableFromInline
                    var count: Int = 0
                    @usableFromInline
                    var sub: Sub = .init()
                }

                @Observable
                @MainActor
                @usableFromInline
                final class SObserver: Sendable {
                    @ObservationIgnored
                    private var _swiduxBacking0: Int

                    @usableFromInline
                    fileprivate(set) var count: Int {
                        get {
                            access(keyPath: \\.count)
                            return _swiduxBacking0
                        }
                        set {
                            guard _SwiduxRestore.shouldNotifyObservers(_swiduxBacking0, newValue) else {
                                _swiduxBacking0 = newValue
                                return
                            }
                            withMutation(keyPath: \\.count) {
                                _swiduxBacking0 = newValue
                            }
                        }
                    }
                    @usableFromInline
                    let sub: Sub.Observer

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int, _ _swiduxValue1: Sub.Observer) {
                        self._swiduxBacking0 = _swiduxValue0()
                        self.sub = _swiduxValue1
                    }
                }

                extension S: SwiduxObservable {
                    @usableFromInline
                    typealias Observer = SObserver

                    @MainActor
                    @usableFromInline
                    static func makeObserver(from state: Self) -> SObserver {
                        self.Observer(
                            state.count,
                            _SwiduxRestore.makeObserver(for: state.sub)
                        )
                    }

                    @MainActor
                    @usableFromInline
                    static func apply(_ snapshot: Self, to observer: SObserver) {
                        observer.count = snapshot.count
                        _SwiduxRestore.apply(snapshot.sub, to: observer.sub)
                    }

                    @usableFromInline
                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
                        self.sub = _SwiduxRestore.restored(current.sub, from: snapshot.sub)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )

        assertMacroExpansion(
            """
            @Swidux
            @usableFromInline
            struct Mixed: Equatable, Sendable {
                @usableFromInline
                @Slice var sub: Sub = .init()
                var secret: Int = 1
            }
            """,
            expandedSource: """
                @usableFromInline
                struct Mixed: Equatable, Sendable {
                    @usableFromInline
                    var sub: Sub = .init()
                    var secret: Int = 1
                }

                @Observable
                @MainActor
                @usableFromInline
                final class MixedObserver: Sendable {
                    @usableFromInline
                    let sub: Sub.Observer
                    fileprivate(set) var secret: Int

                    fileprivate init(_ _swiduxValue0: Sub.Observer, _ _swiduxValue1: @autoclosure () -> Int) {
                        self.sub = _swiduxValue0
                        self.secret = _swiduxValue1()
                    }
                }

                extension Mixed: SwiduxObservable {
                    @usableFromInline
                    typealias Observer = MixedObserver

                    @MainActor
                    @usableFromInline
                    static func makeObserver(from state: Self) -> MixedObserver {
                        self.Observer(
                            _SwiduxRestore.makeObserver(for: state.sub),
                            state.secret
                        )
                    }

                    @MainActor
                    @usableFromInline
                    static func apply(_ snapshot: Self, to observer: MixedObserver) {
                        _SwiduxRestore.apply(snapshot.sub, to: observer.sub)
                        observer.secret = snapshot.secret
                    }

                    @usableFromInline
                    nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.sub = _SwiduxRestore.restored(current.sub, from: snapshot.sub)
                        self.secret = _SwiduxRestore.restored(current.secret, from: snapshot.secret)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testPublicStructWithUsableFromInlineMemberPropagatesToProperty() throws {
        assertMacroExpansion(
            """
            @Swidux
            public struct AppState: Equatable, Sendable {
                @usableFromInline
                var secretCount: Int = 0
            }
            """,
            expandedSource: """
                public struct AppState: Equatable, Sendable {
                    @usableFromInline
                    var secretCount: Int = 0
                }

                @Observable
                @MainActor
                public final class AppStateObserver: Sendable {
                    @ObservationIgnored
                    private var _swiduxBacking0: Int

                    @usableFromInline
                    fileprivate(set) var secretCount: Int {
                        get {
                            access(keyPath: \\.secretCount)
                            return _swiduxBacking0
                        }
                        set {
                            guard _SwiduxRestore.shouldNotifyObservers(_swiduxBacking0, newValue) else {
                                _swiduxBacking0 = newValue
                                return
                            }
                            withMutation(keyPath: \\.secretCount) {
                                _swiduxBacking0 = newValue
                            }
                        }
                    }

                    fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                        self._swiduxBacking0 = _swiduxValue0()
                    }
                }

                extension AppState: SwiduxObservable {
                    public typealias Observer = AppStateObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> AppStateObserver {
                        self.Observer(
                            state.secretCount
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: AppStateObserver) {
                        observer.secretCount = snapshot.secretCount
                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.secretCount = _SwiduxRestore.restored(current.secretCount, from: snapshot.secretCount)
                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }

    func testPublicExtensionNestedUnmarkedContainerPropagatesUsableFromInline() throws {
        assertMacroExpansion(
            """
            public extension Outer {
                enum Mid {
                    @Swidux
                    @usableFromInline
                    struct S: Equatable, Sendable {
                        var count: Int = 0
                    }
                }
            }
            """,
            expandedSource: """
                public extension Outer {
                    enum Mid {
                        @usableFromInline
                        struct S: Equatable, Sendable {
                            var count: Int = 0
                        }

                        @Observable
                        @MainActor
                        @usableFromInline
                        final class SObserver: Sendable {
                            fileprivate(set) var count: Int

                            fileprivate init(_ _swiduxValue0: @autoclosure () -> Int) {
                                self.count = _swiduxValue0()
                            }
                        }
                    }
                }

                extension Outer.Mid.S: SwiduxObservable {
                    @usableFromInline
                    typealias Observer = Outer.Mid.SObserver

                    @MainActor
                    @usableFromInline
                    static func makeObserver(from state: Self) -> Outer.Mid.SObserver {
                        self.Observer(
                            state.count
                        )
                    }

                    @MainActor
                    @usableFromInline
                    static func apply(_ snapshot: Self, to observer: Outer.Mid.SObserver) {
                        observer.count = snapshot.count
                    }

                    @usableFromInline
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
            macroSpecs: macroSpecs
        )
    }

    func testEmptyStructEmitsFileprivateInit() throws {
        assertMacroExpansion(
            """
            @Swidux
            public nonisolated struct EmptyState: Equatable, Sendable {
            }
            """,
            expandedSource: """
                public nonisolated struct EmptyState: Equatable, Sendable {
                }

                @Observable
                @MainActor
                public final class EmptyStateObserver: Sendable {
                    fileprivate init() {
                    }
                }

                extension EmptyState: SwiduxObservable {
                    public typealias Observer = EmptyStateObserver

                    @MainActor
                    public static func makeObserver(from state: Self) -> EmptyStateObserver {
                        self.Observer(

                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: EmptyStateObserver) {

                    }

                    public nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard self.restoresOnUndo else {
                            return
                        }
                        current = self.init(swiduxRestoring: current, from: snapshot)
                    }

                    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {

                    }
                }
                """,
            macroSpecs: macroSpecs
        )
    }
}
#endif
