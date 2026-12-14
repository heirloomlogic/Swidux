//
//  SwiduxMacroCompiledTests.swift
//  SwiduxTests
//
//  `@Swidux` applied in a compiled target. `SwiduxMacrosTests` asserts the text
//  the macro emits, and `assertMacroExpansion` never type-checks it — so a
//  generated call that resolves to the wrong overload, or a property the
//  generator silently skipped, passes there and fails only here.
//

import Foundation
import Observation
import Synchronization
import Testing

@testable import Swidux

// MARK: - Fixtures

typealias AliasedPinnedState = PinnedState

/// The same opted-out `SwiduxObservable` type spelled with and without an alias.
/// Only the resolved type may decide how undo restores it.
@Swidux
nonisolated struct RestoreSpellingState: Equatable, Sendable {
    var direct: PinnedState = .init()
    var aliased: AliasedPinnedState = .init()
    var aliasedOptional: AliasedPinnedState? = nil
    var aliasedArray: [AliasedPinnedState] = []
}

/// A stored property with an observer is still stored, and must survive a pack.
@Swidux
nonisolated struct ObservedPropertyState: Equatable, Sendable {
    var plain: Int = 0
    var clamped: Int = 0 {
        didSet { if clamped < 0 { clamped = 0 } }
    }
    var watched: String = "" {
        willSet {}
    }
}

/// Type-level members are not state.
@Swidux
nonisolated struct CountedState: Equatable, Sendable {
    nonisolated(unsafe) static var instances: Int = 0
    static let limit: Int = 3

    var count: Int = 0
}

/// Opts out of undo restoration, like every plugin-owned slice.
@Swidux
nonisolated struct PinnedState: Equatable, Sendable {
    static var restoresOnUndo: Bool { false }

    var value: Int = 0
}

@Swidux
nonisolated struct RestorableChild: Equatable, Sendable {
    var value: Int = 0
}

/// The opt-out holds however the type is mounted: `@Slice` or a plain leaf.
@Swidux
nonisolated struct RestoreOptOutRoot: Equatable, Sendable {
    @Slice var pinnedSlice: PinnedState = .init()
    var pinnedLeaf: PinnedState = .init()
    @Slice var child: RestorableChild = .init()
    var document: Int = 0
}

/// A state nested in another type, as a feature namespace would hold it.
enum NestingFeature {
    @Swidux
    nonisolated struct State: Equatable, Sendable {
        var count: Int = 0
    }
}

/// Members narrower than the struct stay narrow on the observer; a private one
/// must still compile, as `fileprivate`, and still round-trip.
@Swidux
public nonisolated struct AccessMixState: Equatable, Sendable {
    /// Public, so the observer mirrors it as public.
    public var shown: Int = 0
    var hidden: Int = 0
    private var secret: Int = 0

    mutating func setSecret(_ value: Int) { secret = value }
}

/// A property observer with a side effect on a sibling. Undo must reproduce the
/// snapshot exactly, so restoring `title` must not run its `didSet`.
@Swidux
nonisolated struct StampedState: Equatable, Sendable {
    var revision: Int = 0
    var title: String = "" {
        didSet { revision += 1 }
    }
    var log: [String] = [] {
        willSet { revision += 10 }
    }
}

/// An opted-out type mounted optionally or in an array is still opted out.
@Swidux
nonisolated struct WrappedPinParent: Equatable, Sendable {
    var maybePinned: PinnedState? = nil
    var pinnedList: [PinnedState] = []
    var maybeChild: RestorableChild? = nil
    var children: [RestorableChild] = []
}

/// Top-level `private` (the same scope as `fileprivate` there), the usual shape
/// of a state in a test or preview file.
@Swidux
private nonisolated struct FileScopedState: Equatable, Sendable {
    var count: Int = 0
}

/// Declares its own initializer, a defaulted `let` and property-wrapped storage.
/// The generated initializers must initialize every stored property without
/// assigning the `let` twice, and must not collide with the struct's own init.
/// (Not `nonisolated`: the compiler rejects a property wrapper there, macro or not.)
@Swidux
struct OwnInitState: Equatable, Sendable {
    let kind: String = "doc"
    var count: Int = 0
    @Clamped var level: Int = 0

    init(count: Int, level: Int = 0) {
        self.count = count
        self.level = level
    }
}

/// Clamps to 0...10.
@propertyWrapper
struct Clamped: Equatable, Sendable {
    private var value: Int

    var wrappedValue: Int {
        get { value }
        set { value = min(max(newValue, 0), 10) }
    }

    init(wrappedValue: Int) {
        value = min(max(wrappedValue, 0), 10)
    }
}

// MARK: - Tests

@Suite("@Swidux compiled expansion")
@MainActor
struct SwiduxMacroCompiledTests {
    @Test("applyRestore honors restoresOnUndo however the type is spelled")
    func observableRestoreIgnoresSpelling() {
        let snapshot = RestoreSpellingState(
            direct: .init(value: 1),
            aliased: .init(value: 1),
            aliasedOptional: .init(value: 1),
            aliasedArray: [.init(value: 1)]
        )
        var current = RestoreSpellingState(
            direct: .init(value: 2),
            aliased: .init(value: 2),
            aliasedOptional: .init(value: 2),
            aliasedArray: [.init(value: 2)]
        )

        RestoreSpellingState.applyRestore(from: snapshot, to: &current)

        #expect(current.direct.value == 2)
        #expect(current.aliased.value == 2)
        #expect(current.aliasedOptional?.value == 2)
        #expect(current.aliasedArray == [.init(value: 2)])
    }

    @Test("applyRestore keeps a type that opts out, @Slice or not, and restores the rest")
    func restoreSkipsOptedOutTypes() {
        let snapshot = RestoreOptOutRoot(
            pinnedSlice: .init(value: 1),
            pinnedLeaf: .init(value: 1),
            child: .init(value: 1),
            document: 1
        )
        var current = RestoreOptOutRoot(
            pinnedSlice: .init(value: 2),
            pinnedLeaf: .init(value: 2),
            child: .init(value: 2),
            document: 2
        )

        RestoreOptOutRoot.applyRestore(from: snapshot, to: &current)

        #expect(current.pinnedSlice.value == 2)
        #expect(current.pinnedLeaf.value == 2)
        #expect(current.child.value == 1)
        #expect(current.document == 1)
    }

    @Test("A property with willSet/didSet survives dispatch")
    func observedPropertySurvivesDispatch() {
        let store = Store<ObservedPropertyState, Int>(
            initialState: .init(),
            reducer: { state, value in
                state.clamped = value
                state.watched = "\(value)"
                return nil
            }
        )

        store.send(5)
        store.send(5)

        #expect(store.state.clamped == 5)
        #expect(store.state.watched == "5")
        #expect(store.clamped == 5)
        #expect(store.watched == "5")
    }

    @Test("Static members are not mirrored onto the observer")
    func staticMembersAreSkipped() {
        let state = CountedState(count: CountedState.limit)
        let observer = CountedState.makeObserver(from: state)

        #expect(observer.count == CountedState.limit)
    }

    @Test("A state nested in another type conforms under its qualified name")
    func nestedStateConforms() {
        var state = NestingFeature.State(count: 3)
        let observer: NestingFeature.StateObserver = NestingFeature.State.makeObserver(from: state)
        #expect(observer.count == 3)

        state.count = 9
        NestingFeature.State.apply(state, to: observer)
        #expect(observer.count == 9)
    }

    @Test("Narrower members, private included, project onto the observer and restore")
    func narrowMembersRoundTrip() {
        // Built field by field: before Swift 6.4, a private stored property
        // makes the memberwise initializer private.
        var state = AccessMixState()
        state.shown = 1
        state.hidden = 2
        state.setSecret(3)

        let observer = AccessMixState.makeObserver(from: state)
        #expect(observer.shown == 1)
        #expect(observer.hidden == 2)
        #expect(observer.secret == 3)

        var restored = AccessMixState()
        AccessMixState.applyRestore(from: state, to: &restored)
        #expect(restored == state)
    }

    @Test("applyRestore reproduces the snapshot without running property observers")
    func restoreDoesNotRunObservers() {
        let snapshot = StampedState(revision: 5, title: "before", log: ["a"])
        var current = StampedState(revision: 9, title: "after", log: ["a", "b"])

        StampedState.applyRestore(from: snapshot, to: &current)

        #expect(current == snapshot, "restored revision \(current.revision), snapshot had 5")
    }

    @Test("An opted-out type is kept through Optional and Array; a restorable one is restored")
    func optOutHoldsThroughWrappers() {
        let snapshot = WrappedPinParent(maybeChild: .init(value: 1), children: [.init(value: 1)])
        var current = WrappedPinParent(
            maybePinned: .init(value: 7),
            pinnedList: [.init(value: 7)],
            maybeChild: .init(value: 2),
            children: [.init(value: 2), .init(value: 3)]
        )

        WrappedPinParent.applyRestore(from: snapshot, to: &current)

        #expect(current.maybePinned == .init(value: 7), "opted-out state rolled back through Optional")
        #expect(current.pinnedList == [.init(value: 7)], "opted-out state rolled back through Array")
        #expect(current.maybeChild == .init(value: 1))
        #expect(current.children == [.init(value: 1)])
    }

    @Test("A top-level fileprivate state works through a store")
    func fileprivateStateDispatches() {
        let store = Store<FileScopedState, Int>(
            initialState: .init(),
            reducer: { state, value in
                state.count += value
                return nil
            }
        )

        store.send(2)

        #expect(store.state.count == 2)
        #expect(store.count == 2)
    }

    @Test("A state declared in a file importing only Swidux works")
    func swiduxOnlyImportState() {
        let state = SwiduxOnlyImportState(count: 4)
        let observer = SwiduxOnlyImportState.makeObserver(from: state)

        #expect(observer.count == 4)
    }

    @Test("A state with its own init, a defaulted let and wrapped storage restores and projects")
    func ownInitStateRestoresAndPacks() {
        let snapshot = OwnInitState(count: 1, level: 3)
        var current = OwnInitState(count: 2, level: 7)

        OwnInitState.applyRestore(from: snapshot, to: &current)
        #expect(current == snapshot)

        let observer = OwnInitState.makeObserver(from: snapshot)
        #expect(observer.kind == "doc")
        #expect(observer.count == 1)
        #expect(observer.level == 3)
    }

    @Test("The memberwise initializer survives the generated initializers")
    func memberwiseInitIsAvailable() {
        let state = ObservedPropertyState(plain: 1, clamped: 2, watched: "w")

        #expect(state.plain == 1)
        #expect(state.clamped == 2)
        #expect(state.watched == "w")
    }

    @Test("withObservationTracking fires only for mutated leaf and isolated slice properties")
    func observationTrackingGranularity() {
        let state = ObservationFixtureState(
            count: 1,
            label: "a",
            child: ObservationChildState(flag: false, step: 10)
        )
        let observer = ObservationFixtureState.makeObserver(from: state)

        let countHit = Mutex(0)
        let labelHit = Mutex(0)
        let childFlagHit = Mutex(0)

        withObservationTracking {
            _ = observer.count
        } onChange: {
            countHit.withLock { $0 += 1 }
        }

        withObservationTracking {
            _ = observer.label
        } onChange: {
            labelHit.withLock { $0 += 1 }
        }

        withObservationTracking {
            _ = observer.child.flag
        } onChange: {
            childFlagHit.withLock { $0 += 1 }
        }

        var updated = state
        updated.count = 2
        updated.child.step = 20
        ObservationFixtureState.apply(updated, to: observer)

        #expect(countHit.withLock { $0 } == 1)
        #expect(labelHit.withLock { $0 } == 0)
        #expect(childFlagHit.withLock { $0 } == 0)

        updated.child.flag = true
        ObservationFixtureState.apply(updated, to: observer)
        #expect(childFlagHit.withLock { $0 } == 1)
    }

    @Test("_SwiduxRestore skips undo for opted-out values inside Dictionary and Set and recurses nested values")
    func restoreSkipsOptedOutValuesInCollections() {
        let currentDict = ["k": EphemeralBox(value: "live")]
        let snapshotDict = ["k": EphemeralBox(value: "old"), "m": EphemeralBox(value: "other")]
        #expect(_SwiduxRestore.restored(currentDict, from: snapshotDict) == currentDict)

        let restoredNestedDict = _SwiduxRestore.restored(
            [
                "kept": NestedDictEntry(count: 9, pinned: PinnedState(value: 99)),
                "extra": NestedDictEntry(count: 5, pinned: PinnedState(value: 55)),
            ],
            from: [
                "kept": NestedDictEntry(count: 1, pinned: PinnedState(value: 11)),
                "removed": NestedDictEntry(count: 2, pinned: PinnedState(value: 22)),
            ]
        )
        #expect(
            restoredNestedDict == [
                "kept": NestedDictEntry(count: 1, pinned: PinnedState(value: 99)),
                "removed": NestedDictEntry(count: 2, pinned: PinnedState(value: 22)),
            ])

        let currentSet: Set<EphemeralBox> = [EphemeralBox(value: "live")]
        let snapshotSet: Set<EphemeralBox> = [EphemeralBox(value: "old")]
        #expect(_SwiduxRestore.restored(currentSet, from: snapshotSet) == currentSet)

        var pinned = OptedOutPinnedState(token: 99)
        OptedOutPinnedState.applyRestore(from: OptedOutPinnedState(token: 1), to: &pinned)
        #expect(pinned.token == 99)

        let obsNamed = Observer(count: 3)
        #expect(Observer.makeObserver(from: obsNamed).count == 3)
    }

    @Test("@Swidux auto-qualifies bare nested types, Self defaults, undefaulted let constants, and undefaulted slices")
    func modernErgonomicsCompileAndRestore() {
        let store = Store<ModernErgonomicState, Bool>(
            initialState: ModernErgonomicState(
                deviceID: "dev-42",
                slice: NoDefaultSlice(label: "before")
            ),
            reducer: { state, flag in
                if flag {
                    state.phase = .ready
                    state.limit = 10
                    state.slice.label = "after"
                }
                return nil
            },
            undo: UndoPlugin<ModernErgonomicState, Bool>()
        )

        #expect(store.deviceID == "dev-42")
        #expect(store.kind == "doc")
        #expect(store.phase == .idle)
        #expect(store.limit == ModernErgonomicState.defaultLimit)
        #expect(store.slice.label == "before")

        store.send(true)
        #expect(store.phase == .ready)
        #expect(store.limit == 10)
        #expect(store.slice.label == "after")

        store.undo()
        #expect(store.deviceID == "dev-42")
        #expect(store.kind == "doc")
        #expect(store.phase == .idle)
        #expect(store.limit == ModernErgonomicState.defaultLimit)
        #expect(store.slice.label == "before")
    }

    @Test("Replacing slice or root state syncs leaf let observers and Undo restores undefaulted lets")
    func leafLetsSyncObserverAndRestoreOnUndo() {
        let store = Store<LetSyncRootState, String>(
            initialState: LetSyncRootState(
                id: "root-1",
                pinned: PinnedState(value: 10),
                child: LetSyncSlice(tag: "v1")
            ),
            reducer: { state, nextTag in
                state = LetSyncRootState(
                    id: "root-2",
                    pinned: PinnedState(value: 99),
                    child: LetSyncSlice(tag: nextTag)
                )
                return nil
            },
            undo: UndoPlugin<LetSyncRootState, String>()
        )

        let rootIDHits = Mutex(0)
        let sliceTagHits = Mutex(0)
        withObservationTracking {
            _ = store.id
        } onChange: {
            rootIDHits.withLock { $0 += 1 }
        }
        withObservationTracking {
            _ = store.child.tag
        } onChange: {
            sliceTagHits.withLock { $0 += 1 }
        }

        store.send("v2")
        #expect(store.id == "root-2")
        #expect(store.child.tag == "v2")
        #expect(rootIDHits.withLock { $0 } == 1)
        #expect(sliceTagHits.withLock { $0 } == 1)

        // Undo restores undefaulted `id` and `child`, while keeping `pinned` (restoresOnUndo == false).
        store.undo()
        #expect(store.state.id == "root-1")
        #expect(store.id == "root-1")
        #expect(store.child.tag == "v1")
        #expect(store.state.pinned.value == 99)
    }

    @Test("Private extension and @Slice underscore-sibling compile and project cleanly")
    func privateExtensionAndSliceUnderscoreCompile() {
        let extStore = Store<PrivateExtHost.State, Int>(
            initialState: PrivateExtHost.State(),
            reducer: { state, delta in
                state.count += delta
                return nil
            }
        )
        extStore.send(4)
        #expect(extStore.count == 4)

        let underscoreStore = Store<SliceUnderscoreSiblingState, Int>(
            initialState: SliceUnderscoreSiblingState(),
            reducer: { state, delta in
                state._foo += delta
                state.foo.value += delta
                return nil
            }
        )
        underscoreStore.send(2)
        #expect(underscoreStore._foo == 2)
        #expect(underscoreStore.foo.value == 2)
    }

    @Test("Parenthesized function-typed properties compile and project cleanly")
    func parenthesizedFunctionTypedPropertiesCompile() {
        let called = SendableBox(0)
        let directStore = Store<ParenthesizedClosureState, Int>(
            initialState: ParenthesizedClosureState(
                onStep: { called.value = $0 },
                onSendable: { called.value += 10 },
                onOptional: { called.value += 100 }
            ),
            reducer: { state, delta in
                let prev = state.onStep
                state.onStep = { value in prev(value + delta) }
                return nil
            }
        )
        directStore.send(2)
        directStore.onStep(5)
        #expect(called.value == 7)
        directStore.onSendable()
        #expect(called.value == 17)
        directStore.onOptional?()
        #expect(called.value == 117)

        let defaultStore = Store<ParenthesizedClosureState, Int>(
            initialState: ParenthesizedClosureState(),
            reducer: { _, _ in nil }
        )
        #expect(defaultStore.onOptional == nil)
        defaultStore.onStep(1)
        defaultStore.onSendable()
    }

    @Test("Namespaced sibling and inner @Slice types compile, project, and restore cleanly")
    func namespacedSiblingAndInnerSlicesCompile() {
        let store = Store<NamespacedFeature.State, Int>(
            initialState: NamespacedFeature.State(),
            reducer: { state, delta in
                state.sibling.count += delta
                state.inner.value += delta * 10
                return nil
            },
            undo: UndoPlugin<NamespacedFeature.State, Int>()
        )

        store.send(2)
        #expect(store.sibling.count == 2)
        #expect(store.inner.value == 20)

        store.undo()
        #expect(store.sibling.count == 0)
        #expect(store.inner.value == 0)
    }

    @Test("Nested function typealias leaf properties compile and project cleanly")
    func nestedFunctionTypeAliasPropertiesCompile() {
        let hits = SendableBox(0)
        let store = Store<AliasClosureState, Int>(
            initialState: AliasClosureState(
                onDone: { hits.value += 1 },
                onSelfDone: { hits.value += 10 },
                onWrapped: { hits.value += 100 },
                onOptional: { hits.value += 1000 }
            ),
            reducer: { _, _ in nil }
        )

        store.onDone()
        store.onSelfDone()
        store.onWrapped()
        store.onOptional?()
        #expect(hits.value == 1111)
    }

    @Test("Generic and outer-qualified nested function typealias properties compile and run")
    func genericAndOuterQualifiedNestedFunctionTypeAliasesCompile() {
        let sum = SendableBox(0)
        let store = Store<OuterAliasNamespace.State, Int>(
            initialState: OuterAliasNamespace.State(
                onInt: { sum.value += $0 },
                onQualified: { sum.value += $0 * 10 }
            ),
            reducer: { _, _ in nil }
        )

        store.onInt(2)
        store.onQualified(3)
        #expect(sum.value == 32)
    }

    @Test("@Slice properties matching type or qualifier names compile and observe")
    func sliceShadowingTypeOrQualifierCompiles() {
        let sameNameStore = Store<SliceSameNameHostState, Int>(
            initialState: SliceSameNameHostState(),
            reducer: { state, delta in
                state.SliceChildState.count += delta
                return nil
            }
        )
        sameNameStore.send(4)
        #expect(sameNameStore.SliceChildState.count == 4)

        let shadowStore = Store<SliceFeatureHostState, Int>(
            initialState: SliceFeatureHostState(),
            reducer: { state, delta in
                state.child.count += delta
                return nil
            }
        )
        shadowStore.send(7)
        #expect(shadowStore.child.count == 7)
    }

    @Test("File-scope, outer-enum, module-qualified closure types, and keyword @Slice names compile")
    func externalClosureAliasesAndKeywordSlicesCompile() {
        let log = SendableBox(0)
        let closureStore = Store<ExternalClosureAliasState, Int>(
            initialState: ExternalClosureAliasState(
                onFile: { log.value += $0 },
                onOuter: { log.value += 100 },
                onSend: { log.value += $0 * 10 }
            ),
            reducer: { _, _ in nil }
        )
        closureStore.onFile(3)
        closureStore.onOuter()
        closureStore.onSend(2)
        #expect(log.value == 123)

        let keywordStore = Store<KeywordSliceHostState, Int>(
            initialState: KeywordSliceHostState(),
            reducer: { state, delta in
                state.`inout`.count += delta
                state.`self`.count += delta * 2
                return nil
            },
            undo: UndoPlugin<KeywordSliceHostState, Int>()
        )
        keywordStore.send(3)
        #expect(keywordStore.`inout`.count == 3)
        #expect(keywordStore.`self`.count == 6)
        keywordStore.undo()
        #expect(keywordStore.`inout`.count == 0)
        #expect(keywordStore.`self`.count == 0)
    }

    @Test("_SwiduxRestore restores Identifiable arrays by ID while skipping opted-out child slices")
    func restoreIdentifiableArrayByIDFifo() {
        let current = [
            IdentifiableEntry(id: 1, title: "live-1", pinned: PinnedState(value: 91)),
            IdentifiableEntry(id: 1, title: "live-1b", pinned: PinnedState(value: 92)),
            IdentifiableEntry(id: 3, title: "extra", pinned: PinnedState(value: 93)),
        ]
        let snapshot = [
            IdentifiableEntry(id: 2, title: "added-2", pinned: PinnedState(value: 12)),
            IdentifiableEntry(id: 1, title: "old-1", pinned: PinnedState(value: 11)),
            IdentifiableEntry(id: 1, title: "old-1b", pinned: PinnedState(value: 13)),
        ]

        let restored = _SwiduxRestore.restored(current, from: snapshot)
        #expect(
            restored == [
                IdentifiableEntry(id: 2, title: "added-2", pinned: PinnedState(value: 12)),
                IdentifiableEntry(id: 1, title: "old-1", pinned: PinnedState(value: 91)),
                IdentifiableEntry(id: 1, title: "old-1b", pinned: PinnedState(value: 92)),
            ])
        #expect(_SwiduxRestore.restored(current, from: current) == current)

        // Optional identifiable array preserves opted-out fields per ID and handles nil edges.
        let optRestored = _SwiduxRestore.restored(Optional(current), from: Optional(snapshot))
        #expect(optRestored == restored)
        #expect(_SwiduxRestore.restored([IdentifiableEntry]?.none, from: Optional(snapshot)) == snapshot)
        #expect(_SwiduxRestore.restored(Optional(current), from: nil) == nil)
    }

    @Test("_SwiduxRestore handles optional collections across restorable and opted-out elements")
    func restoreOptionalCollections() {
        let optedOutCurrent: [PinnedState]? = [PinnedState(value: 9)]
        let optedOutSnapshot: [PinnedState]? = [PinnedState(value: 1)]
        #expect(_SwiduxRestore.restored(optedOutCurrent, from: optedOutSnapshot) == optedOutCurrent)
        #expect(_SwiduxRestore.restored([PinnedState]?.none, from: optedOutSnapshot) == nil)

        let childCurrent: [RestorableChild]? = [RestorableChild(value: 9)]
        let childSnapshot: [RestorableChild]? = [RestorableChild(value: 1)]
        #expect(_SwiduxRestore.restored(childCurrent, from: childSnapshot) == childSnapshot)
        #expect(_SwiduxRestore.restored(childCurrent, from: nil) == nil)

        let dictCurrent: [String: NestedDictEntry]? = [
            "a": NestedDictEntry(count: 9, pinned: PinnedState(value: 99))
        ]
        let dictSnapshot: [String: NestedDictEntry]? = [
            "a": NestedDictEntry(count: 1, pinned: PinnedState(value: 11))
        ]
        #expect(
            _SwiduxRestore.restored(dictCurrent, from: dictSnapshot) == [
                "a": NestedDictEntry(count: 1, pinned: PinnedState(value: 99))
            ]
        )

        let setCurrent: Set<EphemeralBox>? = [EphemeralBox(value: "live")]
        let setSnapshot: Set<EphemeralBox>? = [EphemeralBox(value: "old")]
        #expect(_SwiduxRestore.restored(setCurrent, from: setSnapshot) == setCurrent)

        let restorableSetCurrent: Set<RestorableHashableChild>? = [RestorableHashableChild(value: 2)]
        let restorableSetSnapshot: Set<RestorableHashableChild>? = [RestorableHashableChild(value: 1)]
        #expect(_SwiduxRestore.restored(restorableSetCurrent, from: restorableSetSnapshot) == restorableSetSnapshot)
    }

    @Test("Backticked leaf properties, IUO leaves, _swiduxBacking0, and shouldNotifyObservers compile and observe")
    func backtickedLeafPropertiesAndCollisionsCompileAndObserve() {
        let store = Store<BacktickLeafCollisionState, Int>(
            initialState: BacktickLeafCollisionState(),
            reducer: { state, delta in
                if delta == 0 {
                    // Equal write: should not fire observation tracking.
                    state.`default` = state.`default`
                } else {
                    state.`default` += delta
                    state._swiduxBacking0 += delta * 10
                    state.`switch` = delta > 1 ? "updated-\(delta)" : nil
                }
                return nil
            }
        )

        let hits = Mutex(0)
        withObservationTracking {
            _ = store.`default`
        } onChange: {
            hits.withLock { $0 += 1 }
        }

        store.send(0)
        #expect(hits.withLock { $0 } == 0)

        store.send(2)
        #expect(hits.withLock { $0 } == 1)
        #expect(store.`default` == 2)
        #expect(store._swiduxBacking0 == 119)
        #expect(store.`switch` == "updated-2")
        #expect(store.`class` == "a")

        store.send(1)
        #expect(store.`switch` == nil)
    }

    @Test("Explicit SwiduxObservable conformances (inline and extension) compile and honor restoresOnUndo")
    func explicitSwiduxObservableConformancesCompileAndRestore() {
        let undo = UndoPlugin<ExplicitConformanceHostState, Int>(isUndoable: { _ in true })
        let store = Store<ExplicitConformanceHostState, Int>(
            initialState: ExplicitConformanceHostState(),
            reducer: { state, delta in
                state.inline.count += delta
                if delta > 0 {
                    state.optedOut.token = "updated-\(delta)"
                }
                return nil
            },
            undo: undo
        )

        store.send(2)
        #expect(store.inline.count == 2)
        #expect(store.optedOut.token == "updated-2")

        store.undo()
        #expect(store.inline.count == 0)
        #expect(store.optedOut.token == "updated-2")
    }

    @Test("Backtick-escaped Self and self stored properties compile, project, and restore cleanly")
    func backtickSelfStoredPropertyCompilesProjectsAndRestores() {
        let undo = UndoPlugin<BacktickSelfPropertyState, Int>(isUndoable: { _ in true })
        let store = Store<BacktickSelfPropertyState, Int>(
            initialState: BacktickSelfPropertyState(),
            reducer: { state, delta in
                state.`Self` += delta
                state.`self` += delta * 10
                return nil
            },
            undo: undo
        )

        store.send(3)
        #expect(store.`Self` == 3)
        #expect(store.`self` == 30)

        store.undo()
        #expect(store.`Self` == 0)
        #expect(store.`self` == 0)
    }

    @Test(
        "Stored properties matching enclosing namespace, observer class name, or Observer compile and project cleanly"
    )
    func propertiesMatchingNamespaceOrObserverNameCompile() {
        let nestedUndo = UndoPlugin<ShadowedNamespace.State, String>(isUndoable: { _ in true })
        let nestedStore = Store<ShadowedNamespace.State, String>(
            initialState: ShadowedNamespace.State(),
            reducer: { state, next in
                state.ShadowedNamespace = next
                state.StateObserver += 1
                state.Observer += 10
                return nil
            },
            undo: nestedUndo
        )
        nestedStore.send("updated")
        #expect(nestedStore.ShadowedNamespace == "updated")
        #expect(nestedStore.StateObserver == 1)
        #expect(nestedStore.Observer == 10)
        nestedStore.undo()
        #expect(nestedStore.ShadowedNamespace == "initial")
        #expect(nestedStore.StateObserver == 0)
        #expect(nestedStore.Observer == 0)

        let topUndo = UndoPlugin<ShadowedObserverPeerState, String>(isUndoable: { _ in true })
        let topStore = Store<ShadowedObserverPeerState, String>(
            initialState: ShadowedObserverPeerState(),
            reducer: { state, next in
                state.ShadowedObserverPeerStateObserver = next
                state.Observer += 5
                return nil
            },
            undo: topUndo
        )
        topStore.send("updated")
        #expect(topStore.ShadowedObserverPeerStateObserver == "updated")
        #expect(topStore.Observer == 5)
        topStore.undo()
        #expect(topStore.ShadowedObserverPeerStateObserver == "initial")
        #expect(topStore.Observer == 0)
    }

    @Test("Members and nested types named Swift do not break @Slice observation or undo")
    func swiftNamedMembersWithSliceCompileAndRestore() {
        let propertyUndo = UndoPlugin<SwiftPropertyShadowState, Int>(isUndoable: { _ in true })
        let propertyStore = Store<SwiftPropertyShadowState, Int>(
            initialState: SwiftPropertyShadowState(),
            reducer: { state, delta in
                state.Swift = "step-\(delta)"
                state.child.count += delta
                return nil
            },
            undo: propertyUndo
        )
        propertyStore.send(1)
        #expect(propertyStore.Swift == "step-1")
        #expect(propertyStore.child.count == 1)
        propertyStore.undo()
        #expect(propertyStore.Swift == "initial")
        #expect(propertyStore.child.count == 0)

        let staticStore = Store<SwiftStaticShadowState, Int>(
            initialState: SwiftStaticShadowState(),
            reducer: { state, delta in
                state.child.count += delta
                return nil
            }
        )
        staticStore.send(2)
        #expect(staticStore.child.count == 2)
        #expect(SwiftStaticShadowState.Swift == "shadow")

        let nestedStore = Store<SwiftNestedTypeShadowState, Int>(
            initialState: SwiftNestedTypeShadowState(),
            reducer: { state, delta in
                state.child.count += delta
                return nil
            }
        )
        nestedStore.send(3)
        #expect(nestedStore.child.count == 3)
        #expect(SwiftNestedTypeShadowState.Swift.marker == "type-shadow")

        let methodStore = Store<SwiftMethodShadowState, Int>(
            initialState: SwiftMethodShadowState(),
            reducer: { state, delta in
                state.child.count += delta
                return nil
            }
        )
        methodStore.send(4)
        #expect(methodStore.child.count == 4)
        #expect(methodStore.state.Swift() == "method-shadow")
    }

    @Test("Empty @Swidux struct compiles and works with Store and makeObserver")
    func emptySwiduxStructCompilesAndRuns() {
        let store = Store<EmptyCompiledState, Int>(
            initialState: EmptyCompiledState(),
            reducer: { _, _ in nil }
        )
        defer { store.cancelEffects() }
        store.send(1)
        #expect(store.state == EmptyCompiledState())

        let observer = EmptyCompiledState.makeObserver(from: EmptyCompiledState())
        EmptyCompiledState.apply(EmptyCompiledState(), to: observer)
    }
}

@Swidux
private nonisolated struct NestedDictEntry: Equatable, Sendable {
    var count: Int = 0
    @Slice var pinned: PinnedState = .init()
}

@Swidux
private nonisolated struct NoDefaultSlice: Equatable, Sendable {
    var label: String
}

@Swidux
private nonisolated struct ModernErgonomicState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case ready
    }

    static let defaultLimit: Int = 5

    let deviceID: String
    let kind: String = "doc"
    var phase: Phase = .idle
    var limit: Int = Self.defaultLimit
    @Slice var slice: NoDefaultSlice
}

@Swidux
private nonisolated struct ObservationChildState: Equatable, Sendable {
    var flag: Bool = false
    var step: Int = 0
}

@Swidux
private nonisolated struct ObservationFixtureState: Equatable, Sendable {
    var count: Int = 0
    var label: String = ""
    @Slice var child: ObservationChildState = .init()
}

@Swidux
private nonisolated struct OptedOutPinnedState: Equatable, Sendable {
    static var restoresOnUndo: Bool { false }
    var token: Int = 0
}

@Swidux
private nonisolated struct Observer: Equatable, Sendable {
    var count: Int = 0
}

private nonisolated struct EphemeralBox: Hashable, Sendable, SwiduxObservable {
    final class Observer: Sendable {}
    static var restoresOnUndo: Bool { false }
    var value: String
    @MainActor static func makeObserver(from _: Self) -> Observer { Observer() }
    @MainActor static func apply(_: Self, to _: Observer) {}
    static func applyRestore(from _: Self, to _: inout Self) {}
}

@Swidux
private nonisolated struct LetSyncSlice: Equatable, Sendable {
    let tag: String
}

@Swidux
private nonisolated struct LetSyncRootState: Equatable, Sendable {
    let id: String
    let pinned: PinnedState
    @Slice var child: LetSyncSlice
}

private enum PrivateExtHost {}

// swift-format-ignore: NoAccessLevelOnExtensionDeclaration
private extension PrivateExtHost {
    @Swidux
    nonisolated struct State: Equatable, Sendable {
        var count: Int = 0
    }
}

@Swidux
private nonisolated struct SliceUnderscoreSiblingState: Equatable, Sendable {
    @Slice var foo: PinnedState = .init()
    // swift-format-ignore: NoLeadingUnderscores
    var _foo: Int = 0
}

@Swidux
private nonisolated struct ParenthesizedClosureState: Equatable, Sendable {
    var id: Int = 0
    var onStep: ((@Sendable (Int) -> Void)) = { _ in }
    var onSendable: (@Sendable () -> Void) = {}
    var onOptional: (@Sendable () -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && (lhs.onOptional == nil) == (rhs.onOptional == nil)
    }
}

private enum NamespacedFeature {
    @Swidux
    nonisolated struct ChildState: Equatable, Sendable {
        var count: Int = 0
    }

    @Swidux
    nonisolated struct State: Equatable, Sendable {
        @Swidux
        nonisolated struct Inner: Equatable, Sendable {
            var value: Int = 0
        }

        @Slice var sibling: ChildState = .init()
        @Slice var inner: Inner = .init()
    }
}

@Swidux
private nonisolated struct AliasClosureState: Equatable, Sendable {
    typealias Callback = @Sendable () -> Void
    typealias WrappedCallback = (Callback)

    var id: Int = 0
    var onDone: Callback = {}
    var onSelfDone: Self.Callback = {}
    var onWrapped: WrappedCallback = {}
    var onOptional: Callback? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && (lhs.onOptional == nil) == (rhs.onOptional == nil)
    }
}

private enum OuterAliasNamespace {
    @Swidux
    nonisolated struct State: Equatable, Sendable {
        typealias Handler<T> = @Sendable (T) -> Void

        var id: Int = 0
        var onInt: Handler<Int> = { _ in }
        var onQualified: OuterAliasNamespace.State.Handler<Int> = { _ in }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id
        }
    }
}

@Swidux
private nonisolated struct SliceChildState: Equatable, Sendable {
    var count: Int = 0
}

@Swidux
private nonisolated struct SliceSameNameHostState: Equatable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    @Slice var SliceChildState: SliceChildState = .init()
}

private enum SliceFeature {
    @Swidux
    nonisolated struct Child: Equatable, Sendable {
        var count: Int = 0
    }
}

@Swidux
private nonisolated struct SliceFeatureHostState: Equatable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    var SliceFeature: String = "ok"
    @Slice var child: SliceFeature.Child = .init()
}

private typealias FileScopeIntCallback = @Sendable (Int) -> Void

private enum OuterClosureHost {
    typealias VoidHandler = @Sendable () -> Void
}

@Swidux
private nonisolated struct ExternalClosureAliasState: Equatable, Sendable {
    var tag: Int = 0
    var onFile: FileScopeIntCallback = { _ in }
    var onOuter: OuterClosureHost.VoidHandler = {}
    var onSend: Swidux.Send<Int> = { _ in }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tag == rhs.tag
    }
}

@Swidux
private nonisolated struct KeywordSliceHostState: Equatable, Sendable {
    @Slice var `inout`: SliceChildState = .init()
    @Slice var `self`: SliceChildState = .init()
}

@Swidux
private nonisolated struct IdentifiableEntry: Identifiable, Equatable, Sendable {
    let id: Int
    var title: String = ""
    @Slice var pinned: PinnedState = .init()
}

@Swidux
private nonisolated struct RestorableHashableChild: Hashable, Sendable {
    var value: Int = 0
}

@Swidux
private nonisolated struct BacktickLeafCollisionState: Equatable, Sendable {
    var `default`: Int = 0
    var `class`: String = "a"
    // swift-format-ignore: NeverUseImplicitlyUnwrappedOptionals
    var `switch`: String! = "u"
    // swift-format-ignore: NoLeadingUnderscores
    var _swiduxBacking0: Int = 99
    var shouldNotifyObservers: @Sendable (Int, Int) -> Bool = { _, _ in true }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.`default` == rhs.`default`
            && lhs.`class` == rhs.`class`
            && lhs.`switch` == rhs.`switch`
            && lhs._swiduxBacking0 == rhs._swiduxBacking0
    }
}

@Swidux
private nonisolated struct InlineConformingState: SwiduxObservable, Equatable, Sendable {
    var count: Int = 0
}

@Swidux
private nonisolated struct ExtensionConformingOptOutState: Equatable, Sendable {
    var token: String = "initial"
}

extension ExtensionConformingOptOutState: SwiduxObservable {
    static var restoresOnUndo: Bool { false }
}

@Swidux
private nonisolated struct ExplicitConformanceHostState: Equatable, Sendable {
    @Slice var inline: InlineConformingState = .init()
    @Slice var optedOut: ExtensionConformingOptOutState = .init()
}

@Swidux
private nonisolated struct BacktickSelfPropertyState: Equatable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    var `Self`: Int = 0
    var `self`: Int = 0
}

private enum ShadowedNamespace {
    @Swidux
    nonisolated struct State: Equatable, Sendable {
        // swift-format-ignore: AlwaysUseLowerCamelCase
        var ShadowedNamespace: String = "initial"
        // swift-format-ignore: AlwaysUseLowerCamelCase
        var StateObserver: Int = 0
        // swift-format-ignore: AlwaysUseLowerCamelCase
        var Observer: Int = 0
    }
}

@Swidux
private nonisolated struct ShadowedObserverPeerState: Equatable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    var ShadowedObserverPeerStateObserver: String = "initial"
    // swift-format-ignore: AlwaysUseLowerCamelCase
    var Observer: Int = 0
}

@Swidux
private nonisolated struct SwiftPropertyShadowState: Equatable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    var Swift: String = "initial"
    @Slice var child: SliceChildState = .init()
}

@Swidux
private nonisolated struct SwiftStaticShadowState: Equatable, Sendable {
    // swift-format-ignore: AlwaysUseLowerCamelCase
    static let Swift = "shadow"
    @Slice var child: SliceChildState = .init()
}

@Swidux
private nonisolated struct SwiftNestedTypeShadowState: Equatable, Sendable {
    enum Swift: Equatable, Sendable {
        static let marker = "type-shadow"
    }
    @Slice var child: SliceChildState = .init()
}

@Swidux
private nonisolated struct SwiftMethodShadowState: Equatable, Sendable {
    @Slice var child: SliceChildState = .init()

    // swift-format-ignore: AlwaysUseLowerCamelCase
    func Swift() -> String { "method-shadow" }
}

@Swidux
private nonisolated struct EmptyCompiledState: Equatable, Sendable {}
