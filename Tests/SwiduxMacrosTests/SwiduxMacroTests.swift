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
    let macros: [String: Macro.Type] = [
        "Slice": SliceMacro.self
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
            macros: macros
        )
    }
}

// MARK: - @Swidux

final class SwiduxMacroTests: XCTestCase {
    let macros: [String: Macro.Type] = [
        "Swidux": SwiduxMacro.self,
        "Slice": SliceMacro.self,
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension SimpleState: SwiduxObservable {
                    typealias Observer = SimpleStateObserver

                    @MainActor
                    init(observer: SimpleStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> SimpleStateObserver {
                        SimpleStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SimpleStateObserver) {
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
            macros: macros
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
                    var name: String
                    var age: Int
                    var isActive: Bool

                    init(name: String = "", age: Int = 0, isActive: Bool = false) {
                        self.name = name
                        self.age = age
                        self.isActive = isActive
                    }
                }

                extension MultiState: SwiduxObservable {
                    typealias Observer = MultiStateObserver

                    @MainActor
                    init(observer: MultiStateObserver) {
                        self.name = observer.name
                        self.age = observer.age
                        self.isActive = observer.isActive
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> MultiStateObserver {
                        MultiStateObserver(
                            name: state.name,
                            age: state.age,
                            isActive: state.isActive
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MultiStateObserver) {
                        observer.name = snapshot.name
                        observer.age = snapshot.age
                        observer.isActive = snapshot.isActive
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
                        self.name = SwiduxRestore.restored(current.name, from: snapshot.name)
                        self.age = SwiduxRestore.restored(current.age, from: snapshot.age)
                        self.isActive = SwiduxRestore.restored(current.isActive, from: snapshot.isActive)
                    }
                }
                """,
            macros: macros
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
                    var items: IdentifiedArrayOf<Item>

                    init(items: IdentifiedArrayOf<Item> = .init()) {
                        self.items = items
                    }
                }

                extension StoreState: SwiduxObservable {
                    typealias Observer = StoreStateObserver

                    @MainActor
                    init(observer: StoreStateObserver) {
                        self.items = observer.items
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> StoreStateObserver {
                        StoreStateObserver(
                            items: state.items
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: StoreStateObserver) {
                        observer.items = snapshot.items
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
                        self.items = SwiduxRestore.restored(current.items, from: snapshot.items)
                    }
                }
                """,
            macros: macros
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
                    var decks: [Deck]
                    var cards: [Card]

                    init(decks: [Deck] = [], cards: [Card] = []) {
                        self.decks = decks
                        self.cards = cards
                    }
                }

                extension MultiCollectionState: SwiduxObservable {
                    typealias Observer = MultiCollectionStateObserver

                    @MainActor
                    init(observer: MultiCollectionStateObserver) {
                        self.decks = observer.decks
                        self.cards = observer.cards
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> MultiCollectionStateObserver {
                        MultiCollectionStateObserver(
                            decks: state.decks,
                            cards: state.cards
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MultiCollectionStateObserver) {
                        observer.decks = snapshot.decks
                        observer.cards = snapshot.cards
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
                        self.decks = SwiduxRestore.restored(current.decks, from: snapshot.decks)
                        self.cards = SwiduxRestore.restored(current.cards, from: snapshot.cards)
                    }
                }
                """,
            macros: macros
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
                    var count: Int
                    let child: ChildState.Observer

                    init(count: Int = 0, child: ChildState.Observer = ChildState.makeObserver(from: .init())) {
                        self.count = count
                        self.child = child
                    }
                }

                extension ParentState: SwiduxObservable {
                    typealias Observer = ParentStateObserver

                    @MainActor
                    init(observer: ParentStateObserver) {
                        self.count = observer.count
                        self.child = ChildState(observer: observer.child)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ParentStateObserver {
                        ParentStateObserver(
                            count: state.count,
                            child: ChildState.makeObserver(from: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ParentStateObserver) {
                        observer.count = snapshot.count
                        ChildState.apply(snapshot.child, to: observer.child)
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
                        self.child = SwiduxRestore.restored(current.child, from: snapshot.child)
                    }
                }
                """,
            macros: macros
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
                    var counters: IdentifiedArrayOf<Counter>
                    let ui: UIState.Observer

                    init(counters: IdentifiedArrayOf<Counter> = .init(), \
                ui: UIState.Observer = UIState.makeObserver(from: .init())) {
                        self.counters = counters
                        self.ui = ui
                    }
                }

                extension AppState: SwiduxObservable {
                    typealias Observer = AppStateObserver

                    @MainActor
                    init(observer: AppStateObserver) {
                        self.counters = observer.counters
                        self.ui = UIState(observer: observer.ui)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> AppStateObserver {
                        AppStateObserver(
                            counters: state.counters,
                            ui: UIState.makeObserver(from: state.ui)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: AppStateObserver) {
                        observer.counters = snapshot.counters
                        UIState.apply(snapshot.ui, to: observer.ui)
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
                        self.counters = SwiduxRestore.restored(current.counters, from: snapshot.counters)
                        self.ui = SwiduxRestore.restored(current.ui, from: snapshot.ui)
                    }
                }
                """,
            macros: macros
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
            macros: macros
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension SkippedState: SwiduxObservable {
                    typealias Observer = SkippedStateObserver

                    @MainActor
                    init(observer: SkippedStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> SkippedStateObserver {
                        SkippedStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SkippedStateObserver) {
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
                        "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would silently reset instead of being observed",
                    line: 4,
                    column: 9
                )
            ],
            macros: macros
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension CombinedState: SwiduxObservable {
                    typealias Observer = CombinedStateObserver

                    @MainActor
                    init(observer: CombinedStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> CombinedStateObserver {
                        CombinedStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CombinedStateObserver) {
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
                        "Declare each stored property separately (var a: Int; var b: Int); only the first binding of a combined declaration is visible to the macro, so the rest would silently reset instead of being observed",
                    line: 4,
                    column: 5
                )
            ],
            macros: macros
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension QuietState: SwiduxObservable {
                    typealias Observer = QuietStateObserver

                    @MainActor
                    init(observer: QuietStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> QuietStateObserver {
                        QuietStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: QuietStateObserver) {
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
            macros: macros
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
                    var clamped: Int
                    var watched: String

                    init(clamped: Int = 0, watched: String = "") {
                        self.clamped = clamped
                        self.watched = watched
                    }
                }

                extension ObservedState: SwiduxObservable {
                    typealias Observer = ObservedStateObserver

                    @MainActor
                    init(observer: ObservedStateObserver) {
                        self.clamped = observer.clamped
                        self.watched = observer.watched
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ObservedStateObserver {
                        ObservedStateObserver(
                            clamped: state.clamped,
                            watched: state.watched
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ObservedStateObserver) {
                        observer.clamped = snapshot.clamped
                        observer.watched = snapshot.watched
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
                        self.clamped = SwiduxRestore.restored(current.clamped, from: snapshot.clamped)
                        self.watched = SwiduxRestore.restored(current.watched, from: snapshot.watched)
                    }
                }
                """,
            macros: macros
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension ObservedInferState: SwiduxObservable {
                    typealias Observer = ObservedInferStateObserver

                    @MainActor
                    init(observer: ObservedInferStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ObservedInferStateObserver {
                        ObservedInferStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ObservedInferStateObserver) {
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
                        "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would silently reset instead of being observed",
                    line: 4,
                    column: 9
                )
            ],
            macros: macros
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
                        var count: Int

                        init(count: Int = 0) {
                            self.count = count
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    typealias Observer = Feature.StateObserver

                    @MainActor
                    init(observer: Feature.StateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> Feature.StateObserver {
                        Feature.StateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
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
            macros: macros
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
                    var name: String

                    init(name: String) {
                        self.name = name
                    }
                }

                extension NoDefaultState: SwiduxObservable {
                    typealias Observer = NoDefaultStateObserver

                    @MainActor
                    init(observer: NoDefaultStateObserver) {
                        self.name = observer.name
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> NoDefaultStateObserver {
                        NoDefaultStateObserver(
                            name: state.name
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: NoDefaultStateObserver) {
                        observer.name = snapshot.name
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
                        self.name = SwiduxRestore.restored(current.name, from: snapshot.name)
                    }
                }
                """,
            macros: macros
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
                    public var shown: Int
                    public internal(set) var readOnly: Int
                    package var shared: Int
                    var hidden: Int
                    fileprivate var secret: Int

                    public init() {
                        self.shown = 0
                        self.readOnly = 0
                        self.shared = 0
                        self.hidden = 0
                        self.secret = 0
                    }

                    fileprivate init(shown: Int, readOnly: Int, shared: Int, hidden: Int, secret: Int) {
                        self.shown = shown
                        self.readOnly = readOnly
                        self.shared = shared
                        self.hidden = hidden
                        self.secret = secret
                    }
                }

                extension MixedAccess: SwiduxObservable {
                    public typealias Observer = MixedAccessObserver

                    @MainActor
                    public init(observer: MixedAccessObserver) {
                        self.shown = observer.shown
                        self.readOnly = observer.readOnly
                        self.shared = observer.shared
                        self.hidden = observer.hidden
                        self.secret = observer.secret
                    }

                    @MainActor
                    public static func makeObserver(from state: Self) -> MixedAccessObserver {
                        MixedAccessObserver(
                            shown: state.shown,
                            readOnly: state.readOnly,
                            shared: state.shared,
                            hidden: state.hidden,
                            secret: state.secret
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

                    @MainActor
                    public static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.shown = SwiduxRestore.restored(current.shown, from: snapshot.shown)
                        self.readOnly = SwiduxRestore.restored(current.readOnly, from: snapshot.readOnly)
                        self.shared = SwiduxRestore.restored(current.shared, from: snapshot.shared)
                        self.hidden = SwiduxRestore.restored(current.hidden, from: snapshot.hidden)
                        self.secret = SwiduxRestore.restored(current.secret, from: snapshot.secret)
                    }
                }
                """,
            macros: macros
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
                    var count: Int

                    public init() {
                        self.count = 0
                    }

                    init(count: Int) {
                        self.count = count
                    }
                }

                extension PublicState: SwiduxObservable {
                    public typealias Observer = PublicStateObserver

                    @MainActor
                    public init(observer: PublicStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    public static func makeObserver(from state: Self) -> PublicStateObserver {
                        PublicStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: PublicStateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    public static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macros: macros
        )
    }

    // MARK: Nested Type Qualification

    // The observer is a peer at *file* scope, so a property typed with one of the
    // struct's own nested types by its bare name generates an unresolvable
    // reference. Without these diagnostics the error surfaces inside the macro
    // expansion buffer instead of on the property the author wrote.

    func testUnqualifiedNestedTypeEmitsDiagnostic() throws {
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
                    var phase: HydrationPhase

                    init(phase: HydrationPhase = .loading) {
                        self.phase = phase
                    }
                }

                extension PersistenceState: SwiduxObservable {
                    typealias Observer = PersistenceStateObserver

                    @MainActor
                    init(observer: PersistenceStateObserver) {
                        self.phase = observer.phase
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> PersistenceStateObserver {
                        PersistenceStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PersistenceStateObserver) {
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
                        "Nested type 'HydrationPhase' must be written with its qualified name 'PersistenceState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 6,
                    column: 16,
                    fixIts: [FixItSpec(message: "Qualify with 'PersistenceState.HydrationPhase'")]
                )
            ],
            macros: macros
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
                    var phase: PersistenceState.HydrationPhase

                    init(phase: PersistenceState.HydrationPhase = .loading) {
                        self.phase = phase
                    }
                }

                extension PersistenceState: SwiduxObservable {
                    typealias Observer = PersistenceStateObserver

                    @MainActor
                    init(observer: PersistenceStateObserver) {
                        self.phase = observer.phase
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> PersistenceStateObserver {
                        PersistenceStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: PersistenceStateObserver) {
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
            macros: macros
        )
    }

    func testUnqualifiedNestedTypeInOptionalEmitsDiagnostic() throws {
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
                    var phase: HydrationPhase?

                    init(phase: HydrationPhase? = nil) {
                        self.phase = phase
                    }
                }

                extension OptionalPhaseState: SwiduxObservable {
                    typealias Observer = OptionalPhaseStateObserver

                    @MainActor
                    init(observer: OptionalPhaseStateObserver) {
                        self.phase = observer.phase
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> OptionalPhaseStateObserver {
                        OptionalPhaseStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: OptionalPhaseStateObserver) {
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
                        "Nested type 'HydrationPhase' must be written with its qualified name 'OptionalPhaseState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 6,
                    column: 16,
                    fixIts: [FixItSpec(message: "Qualify with 'OptionalPhaseState.HydrationPhase'")]
                )
            ],
            macros: macros
        )
    }

    func testUnqualifiedNestedTypeInGenericArgumentsEmitsDiagnostic() throws {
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
                    var boxed: Optional<HydrationPhase>
                    var phases: Set<HydrationPhase>

                    init(boxed: Optional<HydrationPhase> = nil, phases: Set<HydrationPhase> = []) {
                        self.boxed = boxed
                        self.phases = phases
                    }
                }

                extension GenericPhaseState: SwiduxObservable {
                    typealias Observer = GenericPhaseStateObserver

                    @MainActor
                    init(observer: GenericPhaseStateObserver) {
                        self.boxed = observer.boxed
                        self.phases = observer.phases
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> GenericPhaseStateObserver {
                        GenericPhaseStateObserver(
                            boxed: state.boxed,
                            phases: state.phases
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: GenericPhaseStateObserver) {
                        observer.boxed = snapshot.boxed
                        observer.phases = snapshot.phases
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
                        self.boxed = SwiduxRestore.restored(current.boxed, from: snapshot.boxed)
                        self.phases = SwiduxRestore.restored(current.phases, from: snapshot.phases)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'HydrationPhase' must be written with its qualified name 'GenericPhaseState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 6,
                    column: 25,
                    fixIts: [FixItSpec(message: "Qualify with 'GenericPhaseState.HydrationPhase'")]
                ),
                DiagnosticSpec(
                    message:
                        "Nested type 'HydrationPhase' must be written with its qualified name 'GenericPhaseState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 7,
                    column: 21,
                    fixIts: [FixItSpec(message: "Qualify with 'GenericPhaseState.HydrationPhase'")]
                ),
            ],
            macros: macros
        )
    }

    func testUnqualifiedNestedTypeInCollectionsEmitsDiagnostics() throws {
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
                    var phases: [HydrationPhase]
                    var map: [HydrationPhase: HydrationPhase]

                    init(phases: [HydrationPhase] = [], map: [HydrationPhase: HydrationPhase] = [:]) {
                        self.phases = phases
                        self.map = map
                    }
                }

                extension CollectionState: SwiduxObservable {
                    typealias Observer = CollectionStateObserver

                    @MainActor
                    init(observer: CollectionStateObserver) {
                        self.phases = observer.phases
                        self.map = observer.map
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> CollectionStateObserver {
                        CollectionStateObserver(
                            phases: state.phases,
                            map: state.map
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CollectionStateObserver) {
                        observer.phases = snapshot.phases
                        observer.map = snapshot.map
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
                        self.phases = SwiduxRestore.restored(current.phases, from: snapshot.phases)
                        self.map = SwiduxRestore.restored(current.map, from: snapshot.map)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'HydrationPhase' must be written with its qualified name 'CollectionState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 6,
                    column: 18,
                    fixIts: [FixItSpec(message: "Qualify with 'CollectionState.HydrationPhase'")]
                ),
                DiagnosticSpec(
                    message:
                        "Nested type 'HydrationPhase' must be written with its qualified name 'CollectionState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 7,
                    column: 15,
                    fixIts: [FixItSpec(message: "Qualify with 'CollectionState.HydrationPhase'")]
                ),
                DiagnosticSpec(
                    message:
                        "Nested type 'HydrationPhase' must be written with its qualified name 'CollectionState.HydrationPhase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 7,
                    column: 31,
                    fixIts: [FixItSpec(message: "Qualify with 'CollectionState.HydrationPhase'")]
                ),
            ],
            macros: macros
        )
    }

    func testUnqualifiedNestedStructClassAndTypealiasAreDiagnosed() throws {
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
                    var config: Config
                    var handle: Handle?
                    var count: Count

                    init(config: Config = .init(), handle: Handle? = nil, count: Count = 0) {
                        self.config = config
                        self.handle = handle
                        self.count = count
                    }
                }

                extension MixedNestedState: SwiduxObservable {
                    typealias Observer = MixedNestedStateObserver

                    @MainActor
                    init(observer: MixedNestedStateObserver) {
                        self.config = observer.config
                        self.handle = observer.handle
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> MixedNestedStateObserver {
                        MixedNestedStateObserver(
                            config: state.config,
                            handle: state.handle,
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MixedNestedStateObserver) {
                        observer.config = snapshot.config
                        observer.handle = snapshot.handle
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
                        self.config = SwiduxRestore.restored(current.config, from: snapshot.config)
                        self.handle = SwiduxRestore.restored(current.handle, from: snapshot.handle)
                        self.count = SwiduxRestore.restored(current.count, from: snapshot.count)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Config' must be written with its qualified name 'MixedNestedState.Config'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 10,
                    column: 17,
                    fixIts: [FixItSpec(message: "Qualify with 'MixedNestedState.Config'")]
                ),
                DiagnosticSpec(
                    message:
                        "Nested type 'Handle' must be written with its qualified name 'MixedNestedState.Handle'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 11,
                    column: 17,
                    fixIts: [FixItSpec(message: "Qualify with 'MixedNestedState.Handle'")]
                ),
                DiagnosticSpec(
                    message:
                        "Nested type 'Count' must be written with its qualified name 'MixedNestedState.Count'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 12,
                    column: 16,
                    fixIts: [FixItSpec(message: "Qualify with 'MixedNestedState.Count'")]
                ),
            ],
            macros: macros
        )
    }

    func testUnqualifiedNestedTypeAsMemberBaseEmitsDiagnostic() throws {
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
                    var value: Wrapper.Inner

                    init(value: Wrapper.Inner = .init()) {
                        self.value = value
                    }
                }

                extension MemberBaseState: SwiduxObservable {
                    typealias Observer = MemberBaseStateObserver

                    @MainActor
                    init(observer: MemberBaseStateObserver) {
                        self.value = observer.value
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> MemberBaseStateObserver {
                        MemberBaseStateObserver(
                            value: state.value
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: MemberBaseStateObserver) {
                        observer.value = snapshot.value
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
                        self.value = SwiduxRestore.restored(current.value, from: snapshot.value)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Wrapper' must be written with its qualified name 'MemberBaseState.Wrapper'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 8,
                    column: 16,
                    fixIts: [FixItSpec(message: "Qualify with 'MemberBaseState.Wrapper'")]
                )
            ],
            macros: macros
        )
    }

    // A file-scope type of the same name is the *worst* case, not an excuse to stay
    // quiet: inside the struct body the nested type shadows it, so the property's
    // real type is the nested one while the peer observer silently binds the
    // file-scope one — a type mismatch even further from the cause.
    func testNestedTypeShadowingFileScopeTypeIsDiagnosed() throws {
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
                    var phase: Phase

                    init(phase: Phase = .loading) {
                        self.phase = phase
                    }
                }

                extension ShadowState: SwiduxObservable {
                    typealias Observer = ShadowStateObserver

                    @MainActor
                    init(observer: ShadowStateObserver) {
                        self.phase = observer.phase
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ShadowStateObserver {
                        ShadowStateObserver(
                            phase: state.phase
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ShadowStateObserver) {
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
                        "Nested type 'Phase' must be written with its qualified name 'ShadowState.Phase'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 10,
                    column: 16,
                    fixIts: [FixItSpec(message: "Qualify with 'ShadowState.Phase'")]
                )
            ],
            macros: macros
        )
    }

    // `@Slice` builds the observer's type as `<baseTypeName>Observer`, which is
    // equally unresolvable at file scope when the slice type is spelled bare.
    func testUnqualifiedNestedSliceTypeEmitsDiagnostic() throws {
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
                    let child: ChildState.Observer

                    init(child: ChildState.Observer = ChildState.makeObserver(from: .init())) {
                        self.child = child
                    }
                }

                extension SliceParentState: SwiduxObservable {
                    typealias Observer = SliceParentStateObserver

                    @MainActor
                    init(observer: SliceParentStateObserver) {
                        self.child = ChildState(observer: observer.child)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> SliceParentStateObserver {
                        SliceParentStateObserver(
                            child: ChildState.makeObserver(from: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: SliceParentStateObserver) {
                        ChildState.apply(snapshot.child, to: observer.child)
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
                DiagnosticSpec(
                    message:
                        "Nested type 'ChildState' must be written with its qualified name 'SliceParentState.ChildState'; the generated observer class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 6,
                    column: 23,
                    fixIts: [FixItSpec(message: "Qualify with 'SliceParentState.ChildState'")]
                )
            ],
            macros: macros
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension ComputedOnlyState: SwiduxObservable {
                    typealias Observer = ComputedOnlyStateObserver

                    @MainActor
                    init(observer: ComputedOnlyStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ComputedOnlyStateObserver {
                        ComputedOnlyStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ComputedOnlyStateObserver) {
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
            macros: macros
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

                    init(customized: ChildState.Observer = ChildState.makeObserver(from: ChildState(count: 42)), \
                inferredInit: DetailState.Observer = DetailState.makeObserver(from: .init(title: "Hi")), \
                required: RequiredState.Observer) {
                        self.customized = customized
                        self.inferredInit = inferredInit
                        self.required = required
                    }
                }

                extension CustomSliceParent: SwiduxObservable {
                    typealias Observer = CustomSliceParentObserver

                    @MainActor
                    init(observer: CustomSliceParentObserver) {
                        self.customized = ChildState(observer: observer.customized)
                        self.inferredInit = DetailState(observer: observer.inferredInit)
                        self.required = RequiredState(observer: observer.required)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> CustomSliceParentObserver {
                        CustomSliceParentObserver(
                            customized: ChildState.makeObserver(from: state.customized),
                            inferredInit: DetailState.makeObserver(from: state.inferredInit),
                            required: RequiredState.makeObserver(from: state.required)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: CustomSliceParentObserver) {
                        ChildState.apply(snapshot.customized, to: observer.customized)
                        DetailState.apply(snapshot.inferredInit, to: observer.inferredInit)
                        RequiredState.apply(snapshot.required, to: observer.required)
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
                        self.customized = SwiduxRestore.restored(current.customized, from: snapshot.customized)
                        self.inferredInit = SwiduxRestore.restored(current.inferredInit, from: snapshot.inferredInit)
                        self.required = SwiduxRestore.restored(current.required, from: snapshot.required)
                    }
                }
                """,
            macros: macros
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

                    public init(required: ChildState.Observer) {
                        self.required = required
                    }
                }

                extension PublicRequiredSliceParent: SwiduxObservable {
                    public typealias Observer = PublicRequiredSliceParentObserver

                    @MainActor
                    public init(observer: PublicRequiredSliceParentObserver) {
                        self.required = ChildState(observer: observer.required)
                    }

                    @MainActor
                    public static func makeObserver(from state: Self) -> PublicRequiredSliceParentObserver {
                        PublicRequiredSliceParentObserver(
                            required: ChildState.makeObserver(from: state.required)
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: PublicRequiredSliceParentObserver) {
                        ChildState.apply(snapshot.required, to: observer.required)
                    }

                    @MainActor
                    public static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.required = SwiduxRestore.restored(current.required, from: snapshot.required)
                    }
                }
                """,
            macros: macros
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

                    init(child: ChildState.Observer = ChildState.makeObserver(from: ChildState(count: 7))) {
                        self.child = child
                    }
                }

                extension QualifiedSliceParent: SwiduxObservable {
                    typealias Observer = QualifiedSliceParentObserver

                    @MainActor
                    init(observer: QualifiedSliceParentObserver) {
                        self.child = ChildState(observer: observer.child)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> QualifiedSliceParentObserver {
                        QualifiedSliceParentObserver(
                            child: ChildState.makeObserver(from: state.child)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: QualifiedSliceParentObserver) {
                        ChildState.apply(snapshot.child, to: observer.child)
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
            macros: macros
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
                        var `default`: Int
                        let `switch`: `Child`.Observer

                        init(`default`: Int = 0, `switch`: `Child`.Observer = `Child`.makeObserver(from: .init())) {
                            self.`default` = `default`
                            self.`switch` = `switch`
                        }
                    }
                }

                extension `enum`.`Type`: SwiduxObservable {
                    typealias Observer = `enum`.TypeObserver

                    @MainActor
                    init(observer: `enum`.TypeObserver) {
                        self.`default` = observer.`default`
                        self.`switch` = `Child`(observer: observer.`switch`)
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> `enum`.TypeObserver {
                        `enum`.TypeObserver(
                            default: state.`default`,
                            switch: `Child`.makeObserver(from: state.`switch`)
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: `enum`.TypeObserver) {
                        observer.`default` = snapshot.`default`
                        `Child`.apply(snapshot.`switch`, to: observer.`switch`)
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
                        self.`default` = SwiduxRestore.restored(current.`default`, from: snapshot.`default`)
                        self.`switch` = SwiduxRestore.restored(current.`switch`, from: snapshot.`switch`)
                    }
                }
                """,
            macros: macros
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

                        fileprivate init(count: Int = 0) {
                            self.count = count
                        }
                    }
                }

                extension Outer.State: SwiduxObservable {
                    fileprivate typealias Observer = Outer.StateObserver

                    @MainActor
                    fileprivate init(observer: Outer.StateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    fileprivate static func makeObserver(from state: Self) -> Outer.StateObserver {
                        Outer.StateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    fileprivate static func apply(_ snapshot: Self, to observer: Outer.StateObserver) {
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
            macros: macros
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
                        var count: Int

                        init(count: Int = 0) {
                            self.count = count
                        }
                    }
                }

                extension Outer.State: SwiduxObservable {
                    typealias Observer = Outer.StateObserver

                    @MainActor
                    init(observer: Outer.StateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> Outer.StateObserver {
                        Outer.StateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Outer.StateObserver) {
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
            macros: macros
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
                        var count: Int

                        public init() {
                            self.count = 0
                        }

                        init(count: Int) {
                            self.count = count
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    public typealias Observer = Feature.StateObserver

                    @MainActor
                    public init(observer: Feature.StateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    public static func makeObserver(from state: Self) -> Feature.StateObserver {
                        Feature.StateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    public static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macros: macros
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
                        var count: Int

                        package init() {
                            self.count = 0
                        }

                        init(count: Int) {
                            self.count = count
                        }
                    }
                }

                extension Feature.State: SwiduxObservable {
                    package typealias Observer = Feature.StateObserver

                    @MainActor
                    package init(observer: Feature.StateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    package static func makeObserver(from state: Self) -> Feature.StateObserver {
                        Feature.StateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    package static func apply(_ snapshot: Self, to observer: Feature.StateObserver) {
                        observer.count = snapshot.count
                    }

                    @MainActor
                    package static func applyRestore(from snapshot: Self, to current: inout Self) {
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
            macros: macros
        )
    }

    func testFunctionTypedPropertiesReceiveEscapingParameter() throws {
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
                    var onStep: (Int) -> Void
                    var onSendable: @Sendable () -> Void

                    init(onStep: @escaping (Int) -> Void = { _ in
                        }, onSendable: @escaping @Sendable () -> Void = {
                        }) {
                        self.onStep = onStep
                        self.onSendable = onSendable
                    }
                }

                extension HandlerState: SwiduxObservable {
                    typealias Observer = HandlerStateObserver

                    @MainActor
                    init(observer: HandlerStateObserver) {
                        self.onStep = observer.onStep
                        self.onSendable = observer.onSendable
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> HandlerStateObserver {
                        HandlerStateObserver(
                            onStep: state.onStep,
                            onSendable: state.onSendable
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: HandlerStateObserver) {
                        observer.onStep = snapshot.onStep
                        observer.onSendable = snapshot.onSendable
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
                        self.onStep = SwiduxRestore.restored(current.onStep, from: snapshot.onStep)
                        self.onSendable = SwiduxRestore.restored(current.onSendable, from: snapshot.onSendable)
                    }
                }
                """,
            macros: macros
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
                    var count: Int

                    init() {
                        self.count = defaultCount
                    }

                    init(count: Int) {
                        self.count = count
                    }
                }

                extension FileDefaultState: SwiduxObservable {
                    typealias Observer = FileDefaultStateObserver

                    @MainActor
                    init(observer: FileDefaultStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> FileDefaultStateObserver {
                        FileDefaultStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: FileDefaultStateObserver) {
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
            macros: macros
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
                        var count: Int

                        init(count: Int = 0) {
                            self.count = count
                        }
                    }
                }

                @available(macOS 15.0, *)
                @available(iOS 18.0, *)
                extension Feature.GatedState: SwiduxObservable {
                    typealias Observer = Feature.GatedStateObserver

                    @MainActor
                    init(observer: Feature.GatedStateObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> Feature.GatedStateObserver {
                        Feature.GatedStateObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: Feature.GatedStateObserver) {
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
            macros: macros
        )
    }

    func testPropertyNamedSwiduxRestoreIsDiagnosed() throws {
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
                    var SwiduxRestore: Int

                    init(SwiduxRestore: Int = 0) {
                        self.SwiduxRestore = SwiduxRestore
                    }
                }

                extension RestoreShadowState: SwiduxObservable {
                    typealias Observer = RestoreShadowStateObserver

                    @MainActor
                    init(observer: RestoreShadowStateObserver) {
                        self.SwiduxRestore = observer.SwiduxRestore
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> RestoreShadowStateObserver {
                        RestoreShadowStateObserver(
                            SwiduxRestore: state.SwiduxRestore
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: RestoreShadowStateObserver) {
                        observer.SwiduxRestore = snapshot.SwiduxRestore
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
                        self.SwiduxRestore = SwiduxRestore.restored(current.SwiduxRestore, from: snapshot.SwiduxRestore)
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Property 'SwiduxRestore' collides with storage synthesized by @Observable on the generated observer class; rename 'SwiduxRestore'",
                    line: 3,
                    column: 9
                )
            ],
            macros: macros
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
                    public package(set) var pkg: Int
                    public var note: String?

                    public init() {
                        self.secret = 0
                        self.fileLocal = 0
                        self.pkg = 0
                        self.note = nil
                    }

                    public init(secret: Int, fileLocal: Int, pkg: Int, note: String?) {
                        self.secret = secret
                        self.fileLocal = fileLocal
                        self.pkg = pkg
                        self.note = note
                    }
                }

                extension SetterState: SwiduxObservable {
                    public typealias Observer = SetterStateObserver

                    @MainActor
                    public init(observer: SetterStateObserver) {
                        self.secret = observer.secret
                        self.fileLocal = observer.fileLocal
                        self.pkg = observer.pkg
                        self.note = observer.note
                    }

                    @MainActor
                    public static func makeObserver(from state: Self) -> SetterStateObserver {
                        SetterStateObserver(
                            secret: state.secret,
                            fileLocal: state.fileLocal,
                            pkg: state.pkg,
                            note: state.note
                        )
                    }

                    @MainActor
                    public static func apply(_ snapshot: Self, to observer: SetterStateObserver) {
                        observer.secret = snapshot.secret
                        observer.fileLocal = snapshot.fileLocal
                        observer.pkg = snapshot.pkg
                        observer.note = snapshot.note
                    }

                    @MainActor
                    public static func applyRestore(from snapshot: Self, to current: inout Self) {
                        guard Self.restoresOnUndo else {
                            return
                        }
                        current = Self(swiduxRestoring: current, from: snapshot)
                    }

                    @MainActor
                    private init(swiduxRestoring current: Self, from snapshot: Self) {
                        self.secret = SwiduxRestore.restored(current.secret, from: snapshot.secret)
                        self.fileLocal = SwiduxRestore.restored(current.fileLocal, from: snapshot.fileLocal)
                        self.pkg = SwiduxRestore.restored(current.pkg, from: snapshot.pkg)
                        self.note = SwiduxRestore.restored(current.note, from: snapshot.note)
                    }
                }
                """,
            macros: macros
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
                    var count: Int

                    init(count: Int = 0) {
                        self.count = count
                    }
                }

                extension Observer: SwiduxObservable {
                    typealias Observer = ObserverObserver

                    @MainActor
                    init(observer: ObserverObserver) {
                        self.count = observer.count
                    }

                    @MainActor
                    static func makeObserver(from state: Self) -> ObserverObserver {
                        ObserverObserver(
                            count: state.count
                        )
                    }

                    @MainActor
                    static func apply(_ snapshot: Self, to observer: ObserverObserver) {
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
            macros: macros
        )
    }
}
#endif
