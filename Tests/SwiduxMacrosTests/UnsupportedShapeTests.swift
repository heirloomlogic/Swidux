import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

// Macro implementations build for the host (macOS) only; when this test
// bundle compiles for another destination (the iOS-simulator CI job), the
// whole file must drop out, not just the import.
#if canImport(SwiduxMacros)
import SwiduxMacros

// MARK: - Shapes the macros can't carry

/// Declarations each macro once accepted and then either dropped silently (the
/// value reset on every pack, or never persisted) or expanded into code that
/// failed only inside the expansion buffer. Each must now be a pointed error on
/// the declaration the author wrote.
final class UnsupportedShapeTests: XCTestCase {
    let swidux: [String: Macro.Type] = [
        "Swidux": SwiduxMacro.self,
        "Slice": SliceMacro.self,
    ]

    let persisted: [String: Macro.Type] = [
        "Persisted": PersistedMacro.self,
        "ForeignKey": MarkerMacro.self,
        "Inline": MarkerMacro.self,
        "Ignored": MarkerMacro.self,
        "BelongsTo": MarkerMacro.self,
        "HasMany": MarkerMacro.self,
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
                DiagnosticSpec(message: Message.restrictedAccess("Swidux"), line: 3, column: 5)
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
                    message: Message.nested("Phase", in: "PhaseState", "observer class"), line: 5, column: 35),
                DiagnosticSpec(message: Message.selfDefault("PhaseState", "observer class"), line: 6, column: 22),
            ],
            macros: swidux
        )
    }

    // MARK: @Persisted

    func testPersistedStoredPropertyInIfConfigIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Pin: Identifiable, Equatable, Sendable {
                var id: UUID
                #if os(iOS)
                var pinned: Bool = false
                #endif
            }
            """,
            expandedSource: """
                struct Pin: Identifiable, Equatable, Sendable {
                    var id: UUID
                    #if os(iOS)
                    var pinned: Bool = false
                    #endif
                }

                @Model
                final class PinModel: PersistableModel {
                    typealias Domain = Pin

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Pin) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Pin {
                        Pin(
                            id: id
                        )
                    }

                    func update(from domain: Pin) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<PinModel> {
                        FetchDescriptor<PinModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<PinModel> {
                        FetchDescriptor<PinModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Pin: PersistableEntity {
                    typealias Model = PinModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.ifConfig, line: 5, column: 5)
            ],
            macros: persisted
        )
    }

    // An optional `@Ignored` has no column and loads as `nil` either way, so a
    // surrounding `#if` changes nothing; computed and static members under `#if`
    // are never generated from. Only a non-optional `@Ignored` is still an error,
    // the same one it gets unconditionally.
    func testPersistedIfConfigAllowsSkippedMembers() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Memo: Identifiable, Equatable, Sendable {
                var id: UUID
                #if DEBUG
                @Ignored var debugTrace: String? = nil
                @Ignored var badge: String
                var shouted: String { "" }
                static var count: Int = 0
                #endif
            }
            """,
            expandedSource: """
                struct Memo: Identifiable, Equatable, Sendable {
                    var id: UUID
                    #if DEBUG
                    var debugTrace: String? = nil
                    var badge: String
                    var shouted: String { "" }
                    static var count: Int = 0
                    #endif
                }

                @Model
                final class MemoModel: PersistableModel {
                    typealias Domain = Memo

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Memo) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Memo {
                        Memo(
                            id: id
                        )
                    }

                    func update(from domain: Memo) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<MemoModel> {
                        FetchDescriptor<MemoModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<MemoModel> {
                        FetchDescriptor<MemoModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Memo: PersistableEntity {
                    typealias Model = MemoModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.ignoredOptional, line: 6, column: 18)
            ],
            macros: persisted
        )
    }

    func testPersistedInitializedLetIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Tagged: Identifiable, Equatable, Sendable {
                var id: UUID
                let kind: String = "note"
            }
            """,
            expandedSource: """
                struct Tagged: Identifiable, Equatable, Sendable {
                    var id: UUID
                    let kind: String = "note"
                }

                @Model
                final class TaggedModel: PersistableModel {
                    typealias Domain = Tagged

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Tagged) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Tagged {
                        Tagged(
                            id: id
                        )
                    }

                    func update(from domain: Tagged) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<TaggedModel> {
                        FetchDescriptor<TaggedModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<TaggedModel> {
                        FetchDescriptor<TaggedModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Tagged: PersistableEntity {
                    typealias Model = TaggedModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.initializedLet, line: 4, column: 5)
            ],
            macros: persisted
        )
    }

    func testPersistedPrivatePropertyIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Secret: Identifiable, Equatable, Sendable {
                var id: UUID
                private var token: String = ""
                private(set) var visible: String = ""
            }
            """,
            expandedSource: """
                struct Secret: Identifiable, Equatable, Sendable {
                    var id: UUID
                    private var token: String = ""
                    private(set) var visible: String = ""
                }

                @Model
                final class SecretModel: PersistableModel {
                    typealias Domain = Secret

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    fileprivate var token: String = ""
                    var visible: String = ""

                    init(from domain: Secret) throws {
                        self.id = domain.id
                        self.token = domain.token
                        self.visible = domain.visible
                    }

                    func toDomain() throws -> Secret {
                        Secret(
                            id: id,
                            token: token,
                            visible: visible
                        )
                    }

                    func update(from domain: Secret) throws {
                        self.token = domain.token
                        self.visible = domain.visible
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<SecretModel> {
                        FetchDescriptor<SecretModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<SecretModel> {
                        FetchDescriptor<SecretModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Secret: PersistableEntity {
                    typealias Model = SecretModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.privateProperty, line: 4, column: 17)
            ],
            macros: persisted
        )
    }

    func testPersistedGenericAndFileprivateStructsAreDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            fileprivate struct Wrapper<Value: Codable>: Identifiable, Equatable, Sendable {
                var id: UUID
            }
            """,
            expandedSource: """
                fileprivate struct Wrapper<Value: Codable>: Identifiable, Equatable, Sendable {
                    var id: UUID
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.genericPersisted, line: 2, column: 27),
                DiagnosticSpec(message: Message.restrictedAccess("Persisted"), line: 2, column: 1),
            ],
            macros: persisted
        )
    }

    // `Optional<T>` is as optional as `T?`: no default is required, and
    // `@Ignored` accepts it.
    func testOptionalGenericSpellingIsOptional() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Link: Identifiable, Equatable, Sendable {
                var id: UUID
                var url: Optional<URL>
                @Ignored var cache: Optional<String>
            }
            """,
            expandedSource: """
                struct Link: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var url: Optional<URL>
                    var cache: Optional<String>
                }

                @Model
                final class LinkModel: PersistableModel {
                    typealias Domain = Link

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var url: Optional<URL>

                    init(from domain: Link) throws {
                        self.id = domain.id
                        self.url = domain.url
                    }

                    func toDomain() throws -> Link {
                        Link(
                            id: id,
                            url: url,
                            cache: nil
                        )
                    }

                    func update(from domain: Link) throws {
                        self.url = domain.url
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<LinkModel> {
                        FetchDescriptor<LinkModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<LinkModel> {
                        FetchDescriptor<LinkModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Link: PersistableEntity {
                    typealias Model = LinkModel
                }
                """,
            macros: persisted
        )
    }

    func testInlineColumnCollisionIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Blob: Identifiable, Equatable, Sendable {
                var id: UUID
                @Inline var payload: Payload = Payload()
                var _swidux_payloadData: Data = Data()
            }
            """,
            expandedSource: """
                struct Blob: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var payload: Payload = Payload()
                    var _swidux_payloadData: Data = Data()
                }

                @Model
                final class BlobModel: PersistableModel {
                    typealias Domain = Blob

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    private var _swidux_payloadData: Data = Data()
                    var payload: Payload {
                        get throws {
                            try SwiduxInlineCodec.decode(Payload.self, from: _swidux_payloadData, decoder: \
                Self.swiduxInlineDecoder, model: "BlobModel", property: "payload") ?? Payload()
                        }
                    }
                    var _swidux_payloadData: Data = Data()

                    init(from domain: Blob) throws {
                        self.id = domain.id
                        self._swidux_payloadData = try Self.swiduxInlineEncoder.encode(domain.payload)
                        self._swidux_payloadData = domain._swidux_payloadData
                    }

                    func toDomain() throws -> Blob {
                        Blob(
                            id: id,
                            payload: try payload,
                            _swidux_payloadData: _swidux_payloadData
                        )
                    }

                    func update(from domain: Blob) throws {
                        self._swidux_payloadData = try Self.swiduxInlineEncoder.encode(domain.payload)
                        self._swidux_payloadData = domain._swidux_payloadData
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<BlobModel> {
                        FetchDescriptor<BlobModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<BlobModel> {
                        FetchDescriptor<BlobModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Blob: PersistableEntity {
                    typealias Model = BlobModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.inlineCollision, line: 4, column: 17)
            ],
            macros: persisted
        )
    }

    // Several offenders in one struct each get their own location.
    func testPropertyDiagnosticsAreAnchoredOnEachProperty() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Messy: Identifiable, Equatable, Sendable {
                var id: UUID
                var link: URL
                @Ignored var badge: String
            }
            """,
            expandedSource: """
                struct Messy: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var link: URL
                    var badge: String
                }

                @Model
                final class MessyModel: PersistableModel {
                    typealias Domain = Messy

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var link: URL

                    init(from domain: Messy) throws {
                        self.id = domain.id
                        self.link = domain.link
                    }

                    func toDomain() throws -> Messy {
                        Messy(
                            id: id,
                            link: link,
                            badge: nil
                        )
                    }

                    func update(from domain: Messy) throws {
                        self.link = domain.link
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<MessyModel> {
                        FetchDescriptor<MessyModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<MessyModel> {
                        FetchDescriptor<MessyModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Messy: PersistableEntity {
                    typealias Model = MessyModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.mirrorDefault, line: 4, column: 9),
                DiagnosticSpec(message: Message.ignoredOptional, line: 5, column: 18),
            ],
            macros: persisted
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
                DiagnosticSpec(message: Message.restrictedContainer("Swidux"), line: 4, column: 16)
            ],
            macros: swidux
        )
    }

    func testPersistedInsidePrivateInnerContainerIsDiagnosed() throws {
        assertMacroExpansion(
            """
            enum Outer {
                private enum Inner {
                    @Persisted
                    struct Item: Identifiable, Equatable, Sendable {
                        var id: UUID
                    }
                }
            }
            """,
            expandedSource: """
                enum Outer {
                    private enum Inner {
                        struct Item: Identifiable, Equatable, Sendable {
                            var id: UUID
                        }
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.restrictedContainer("Persisted"), line: 4, column: 9)
            ],
            macros: persisted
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
                    message: Message.nested("Phase", in: "SliceDefaultState", "observer class"), line: 8, column: 55),
                DiagnosticSpec(
                    message: Message.selfDefault("SliceDefaultState", "observer class"), line: 7, column: 36),
            ],
            macros: swidux
        )
    }

    func testImplicitlyUnwrappedOptionalsOnInlineAndBelongsToAreDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct IUOEntity: Identifiable, Equatable, Sendable {
                var id: UUID
                @Inline var payload: Payload!
                @BelongsTo(Parent.self, inverse: "childIDs") var parentID: UUID!
            }
            """,
            expandedSource: """
                struct IUOEntity: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var payload: Payload!
                    var parentID: UUID!
                }

                @Model
                final class IUOEntityModel: PersistableModel {
                    typealias Domain = IUOEntity

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: IUOEntity) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> IUOEntity {
                        IUOEntity(
                            id: id
                        )
                    }

                    func update(from domain: IUOEntity) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<IUOEntityModel> {
                        FetchDescriptor<IUOEntityModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<IUOEntityModel> {
                        FetchDescriptor<IUOEntityModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension IUOEntity: PersistableEntity {
                    typealias Model = IUOEntityModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.inlineIUO, line: 4, column: 17),
                DiagnosticSpec(message: Message.belongsToShape, line: 5, column: 54),
            ],
            macros: persisted
        )
    }

    func testUndefaultedHasManyUsesDedicatedDiagnostic() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Parent: Identifiable, Equatable, Sendable {
                var id: UUID
                @HasMany(Child.self, inverse: "parentID") var childIDs: [UUID]
            }
            """,
            expandedSource: """
                struct Parent: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var childIDs: [UUID]
                }

                @Model
                final class ParentModel: PersistableModel {
                    typealias Domain = Parent

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var childIDs: [UUID]
                    @Relationship(deleteRule: .nullify, inverse: associationInverse(Child.self, "parentID")) \
                var _swidux_childIDsReference: [ChildModel]? = nil
                    static var swiduxAssociations: [SwiduxAssociationDescriptor<ParentModel>] {
                        [
                            .hasMany(property: "childIDs", inverse: "parentID", destination: Child.self, \
                ids: \\ParentModel.childIDs, reference: \\ParentModel._swidux_childIDsReference)
                        ]
                    }

                    init(from domain: Parent) throws {
                        self.id = domain.id
                        self.childIDs = domain.childIDs
                    }

                    func toDomain() throws -> Parent {
                        Parent(
                            id: id,
                            childIDs: childIDs
                        )
                    }

                    func update(from domain: Parent) throws {
                        self.childIDs = domain.childIDs
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ParentModel> {
                        FetchDescriptor<ParentModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ParentModel> {
                        FetchDescriptor<ParentModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Parent: PersistableEntity {
                    typealias Model = ParentModel
                    static func swiduxAssociationInverse(_ property: String) -> AnyKeyPath? {
                        switch property {
                        case "childIDs":
                            return \\ParentModel._swidux_childIDsReference
                        default:
                            return nil
                        }
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.hasManyDefault, line: 4, column: 51)
            ],
            macros: persisted
        )
    }

    func testConflictingPersistenceMarkersAreDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Conflicted: Identifiable, Equatable, Sendable {
                var id: UUID
                @Ignored @Inline var payload: Payload = Payload()
                @BelongsTo(Parent.self, inverse: "childIDs") @Inline var parentID: UUID?
                @Ignored @BelongsTo(Parent.self, inverse: "otherIDs") var otherID: UUID?
            }
            """,
            expandedSource: """
                struct Conflicted: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var payload: Payload = Payload()
                    var parentID: UUID?
                    var otherID: UUID?
                }

                @Model
                final class ConflictedModel: PersistableModel {
                    typealias Domain = Conflicted

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Conflicted) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Conflicted {
                        Conflicted(
                            id: id
                        )
                    }

                    func update(from domain: Conflicted) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ConflictedModel> {
                        FetchDescriptor<ConflictedModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ConflictedModel> {
                        FetchDescriptor<ConflictedModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Conflicted: PersistableEntity {
                    typealias Model = ConflictedModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.conflictingMarkers(["Ignored", "Inline"]), line: 4, column: 26),
                DiagnosticSpec(message: Message.conflictingMarkers(["BelongsTo", "Inline"]), line: 5, column: 62),
                DiagnosticSpec(message: Message.conflictingMarkers(["Ignored", "BelongsTo"]), line: 6, column: 63),
            ],
            macros: persisted
        )
    }

    func testAssociationSelfAndNestedDestinationOrDefaultAreDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Node: Identifiable, Equatable, Sendable {
                struct LocalChild: Identifiable, Equatable, Sendable {
                    var id: UUID
                }
                static let defaultIDs: [UUID] = []
                var id: UUID
                @BelongsTo(Self.self, inverse: "childIDs") var parentID: UUID?
                @HasMany(LocalChild.self, inverse: "parentID") var childIDs: [UUID] = Self.defaultIDs
            }
            """,
            expandedSource: """
                struct Node: Identifiable, Equatable, Sendable {
                    struct LocalChild: Identifiable, Equatable, Sendable {
                        var id: UUID
                    }
                    static let defaultIDs: [UUID] = []
                    var id: UUID
                    var parentID: UUID?
                    var childIDs: [UUID] = Self.defaultIDs
                }

                @Model
                final class NodeModel: PersistableModel {
                    typealias Domain = Node

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var parentID: UUID?
                    @Relationship(deleteRule: .nullify, inverse: associationInverse(Self.self, "childIDs")) \
                var _swidux_parentIDReference: SelfModel? = nil
                    var childIDs: [UUID] = Self.defaultIDs
                    @Relationship(deleteRule: .nullify, inverse: associationInverse(LocalChild.self, "parentID")) \
                var _swidux_childIDsReference: [LocalChildModel]? = nil
                    static var swiduxAssociations: [SwiduxAssociationDescriptor<NodeModel>] {
                        [
                            .belongsTo(property: "parentID", inverse: "childIDs", destination: Self.self, \
                id: \\NodeModel.parentID, reference: \\NodeModel._swidux_parentIDReference),
                            .hasMany(property: "childIDs", inverse: "parentID", destination: LocalChild.self, \
                ids: \\NodeModel.childIDs, reference: \\NodeModel._swidux_childIDsReference)
                        ]
                    }

                    init(from domain: Node) throws {
                        self.id = domain.id
                        self.parentID = domain.parentID
                        self.childIDs = domain.childIDs
                    }

                    func toDomain() throws -> Node {
                        Node(
                            id: id,
                            parentID: parentID,
                            childIDs: childIDs
                        )
                    }

                    func update(from domain: Node) throws {
                        self.parentID = domain.parentID
                        self.childIDs = domain.childIDs
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<NodeModel> {
                        FetchDescriptor<NodeModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<NodeModel> {
                        FetchDescriptor<NodeModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Node: PersistableEntity {
                    typealias Model = NodeModel
                    static func swiduxAssociationInverse(_ property: String) -> AnyKeyPath? {
                        switch property {
                        case "parentID":
                            return \\NodeModel._swidux_parentIDReference
                        case "childIDs":
                            return \\NodeModel._swidux_childIDsReference
                        default:
                            return nil
                        }
                    }
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: Message.nested("LocalChild", in: "Node", "model class"), line: 9, column: 14),
                DiagnosticSpec(message: Message.selfDefault("Node", "model class"), line: 9, column: 75),
                DiagnosticSpec(message: Message.selfDefault("Node", "model class"), line: 8, column: 16),
            ],
            macros: persisted
        )
    }
}

/// The diagnostic texts, spelled once so each test reads as its shape.
private enum Message {
    static let ifConfig =
        "Stored properties inside #if are not supported; they are invisible to the macro, so their values would silently reset instead of being observed/persisted. Declare the property unconditionally and move the #if into its type or value"
    static let tuple =
        "Declare each stored property with a plain name (var a: Int); a tuple-pattern property is invisible to the macro, so its values would silently reset instead of being observed/persisted"
    static let lazy =
        "lazy stored properties are not supported; the generated code reads every stored property from an immutable value, which can't run a lazy initializer. Store the value eagerly or make it computed"
    static let genericSwidux =
        "@Swidux can't be applied to a generic struct; the generated peer is a separate declaration that can't name the struct's generic parameters. Hand-write the SwiduxObservable conformance instead"
    static let genericPersisted =
        "@Persisted can't be applied to a generic struct; the generated peer is a separate declaration that can't name the struct's generic parameters"
    static let sliceType =
        "@Slice requires the property's type to name a @Swidux struct directly (UIState or Feature.UIState), not an optional, collection, or generic type"
    static let initializedLet =
        "A let with an initial value can't be persisted: the memberwise initializer has no parameter for it, so the generated model can't load it. Make it a var, or static if it is a constant"
    static let privateProperty =
        "@Persisted can't mirror a private property; the generated model reads and rebuilds it from outside the struct. Make it fileprivate or wider, or mark it @Ignored"
    static let letDefault =
        "A let without a default can't be rebuilt by the generated init(observer:), which reads only the var properties the observer mirrors; give it a default, or make it a var"
    static let inlineCollision =
        "@Inline property 'payload' stores its blob in a generated '_swidux_payloadData' column, which collides with the property '_swidux_payloadData'; rename one of them"
    static let mirrorDefault =
        "Persisted properties of a non-primitive type must provide a default value (= …), be optional, or be marked @Inline to be CloudKit-safe"
    static let ignoredOptional =
        "@Ignored properties must be optional so they can be reconstructed as nil when loading from storage"
    static let inlineIUO =
        "@Inline cannot be used with implicitly unwrapped optionals (T!); declare the property as an explicit optional (T?) instead"
    static let belongsToShape =
        "@BelongsTo requires a UUID? property, a directly named destination type, and an inverse property name string"
    static let hasManyDefault = "@HasMany properties must provide a default value (= []) to be CloudKit-safe"

    static func restrictedAccess(_ macro: String) -> String {
        "@\(macro) can't be applied to a private or fileprivate struct; the generated peer declarations must name its type from outside it. Make the struct internal or wider"
    }

    static func restrictedContainer(_ macro: String) -> String {
        "@\(macro) can't be applied inside a private nested type; the generated extension must name it from file scope. Make the enclosing type fileprivate or wider"
    }

    static func sliceShadows(_ name: String) -> String {
        "@Slice property '\(name)' cannot share the same name as its type '\(name)'; the generated init(observer:) refers to the type by name. Rename the property"
    }

    static func conflictingMarkers(_ markers: [String]) -> String {
        let formatted = markers.map { "@\($0)" }.joined(separator: ", ")
        return "Property can have at most one persistence marker; found \(formatted)"
    }

    static func nested(_ name: String, in enclosing: String, _ declaration: String) -> String {
        "Nested type '\(name)' must be written with its qualified name '\(enclosing).\(name)'; the generated \(declaration) is emitted as a peer outside the struct, where the bare name doesn't resolve"
    }

    static func selfDefault(_ enclosing: String, _ declaration: String) -> String {
        "'Self' in a property's type or default value must be written as '\(enclosing)'; the generated \(declaration) is emitted outside the struct, where Self doesn't refer to it"
    }
}
#endif
