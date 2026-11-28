import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

// Macro implementations build for the host (macOS) only; when this test
// bundle compiles for another destination (the iOS-simulator CI job), the
// whole file must drop out, not just the import.
#if canImport(SwiduxMacros)
import SwiduxMacros

// MARK: - @Persisted

final class PersistedMacroTests: XCTestCase {
    let macros: [String: Macro.Type] = [
        "Persisted": PersistedMacro.self,
        "ForeignKey": MarkerMacro.self,
        "Inline": MarkerMacro.self,
        "Ignored": MarkerMacro.self,
    ]

    func testSimpleEntity() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Counter: Identifiable, Equatable, Sendable {
                var id: UUID
                var name: String
                var count: Int
            }
            """,
            expandedSource: """
                struct Counter: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var name: String
                    var count: Int
                }

                @Model
                final class CounterModel: PersistableModel {
                    typealias Domain = Counter

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var name: String = ""
                    var count: Int = 0

                    init(from domain: Counter) throws {
                        self.id = domain.id
                        self.name = domain.name
                        self.count = domain.count
                    }

                    func toDomain() throws -> Counter {
                        Counter(
                            id: id,
                            name: name,
                            count: count
                        )
                    }

                    func update(from domain: Counter) throws {
                        self.name = domain.name
                        self.count = domain.count
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<CounterModel> {
                        FetchDescriptor<CounterModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<CounterModel> {
                        FetchDescriptor<CounterModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Counter: PersistableEntity {
                    typealias Model = CounterModel
                }
                """,
            macros: macros
        )
    }

    // An observed property is still stored, so it must be mirrored; a static one
    // is not instance state, so it must not be.
    func testObservedPropertyIsMirroredAndStaticIsSkipped() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Note: Identifiable, Equatable, Sendable {
                var id: UUID
                var rating: Int = 0 {
                    didSet { rating = min(rating, 5) }
                }
                nonisolated(unsafe) static var schemaVersion: Int = 1
                static let kind: String = "note"
            }
            """,
            expandedSource: """
                struct Note: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var rating: Int = 0 {
                        didSet { rating = min(rating, 5) }
                    }
                    nonisolated(unsafe) static var schemaVersion: Int = 1
                    static let kind: String = "note"
                }

                @Model
                final class NoteModel: PersistableModel {
                    typealias Domain = Note

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var rating: Int = 0

                    init(from domain: Note) throws {
                        self.id = domain.id
                        self.rating = domain.rating
                    }

                    func toDomain() throws -> Note {
                        Note(
                            id: id,
                            rating: rating
                        )
                    }

                    func update(from domain: Note) throws {
                        self.rating = domain.rating
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<NoteModel> {
                        FetchDescriptor<NoteModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<NoteModel> {
                        FetchDescriptor<NoteModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Note: PersistableEntity {
                    typealias Model = NoteModel
                }
                """,
            macros: macros
        )
    }

    // The extension names the struct as the compiler does — `Library.Book` — and
    // so the model beside it, `Library.BookModel`.
    func testNestedStructExtendsQualifiedName() throws {
        assertMacroExpansion(
            """
            enum Library {
                @Persisted
                struct Book: Identifiable, Equatable, Sendable {
                    var id: UUID
                }
            }
            """,
            expandedSource: """
                enum Library {
                    struct Book: Identifiable, Equatable, Sendable {
                        var id: UUID
                    }

                    @Model
                    final class BookModel: PersistableModel {
                        typealias Domain = Book

                        @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                        init(from domain: Book) throws {
                            self.id = domain.id
                        }

                        func toDomain() throws -> Book {
                            Book(
                                id: id
                            )
                        }

                        func update(from domain: Book) throws {

                        }

                        static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<BookModel> {
                            FetchDescriptor<BookModel>(predicate: #Predicate {
                                    ids.contains($0.id)
                                })
                        }

                        static func swiduxBatchFetchDescriptor(
                            persistentIDs: [PersistentIdentifier]
                        ) -> FetchDescriptor<BookModel> {
                            FetchDescriptor<BookModel>(predicate: #Predicate {
                                persistentIDs.contains($0.persistentModelID)
                            })
                        }
                    }
                }

                extension Library.Book: PersistableEntity {
                    typealias Model = Library.BookModel
                }
                """,
            macros: macros
        )
    }

    // The model never republishes a member wider than the domain declares it.
    func testModelMemberAccessIsNeverWidened() throws {
        assertMacroExpansion(
            """
            @Persisted
            public struct Account: Identifiable, Equatable, Sendable {
                public var id: UUID
                var internalNote: String = ""
                fileprivate var localFlag: Bool = false
            }
            """,
            expandedSource: """
                public struct Account: Identifiable, Equatable, Sendable {
                    public var id: UUID
                    var internalNote: String = ""
                    fileprivate var localFlag: Bool = false
                }

                @Model
                public final class AccountModel: PersistableModel {
                    public typealias Domain = Account

                    @Attribute(.preserveValueOnDeletion) public var id: UUID = UUID()
                    var internalNote: String = ""
                    fileprivate var localFlag: Bool = false

                    public init(from domain: Account) throws {
                        self.id = domain.id
                        self.internalNote = domain.internalNote
                        self.localFlag = domain.localFlag
                    }

                    public func toDomain() throws -> Account {
                        Account(
                            id: id,
                            internalNote: internalNote,
                            localFlag: localFlag
                        )
                    }

                    public func update(from domain: Account) throws {
                        self.internalNote = domain.internalNote
                        self.localFlag = domain.localFlag
                    }

                    public static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<AccountModel> {
                        FetchDescriptor<AccountModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    public static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<AccountModel> {
                        FetchDescriptor<AccountModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Account: PersistableEntity {
                    public typealias Model = AccountModel
                }
                """,
            macros: macros
        )
    }

    func testInlineForeignKeyAndIgnored() throws {
        assertMacroExpansion(
            """
            @Persisted
            public struct Profile: Identifiable, Equatable, Sendable {
                public var id: UUID
                @Inline public var settings: Settings = Settings()
                @ForeignKey public var ownerID: UUID
                @Ignored public var badge: String?
            }
            """,
            expandedSource: """
                public struct Profile: Identifiable, Equatable, Sendable {
                    public var id: UUID
                    public var settings: Settings = Settings()
                    public var ownerID: UUID
                    public var badge: String?
                }

                @Model
                public final class ProfileModel: PersistableModel {
                    public typealias Domain = Profile

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) public var id: UUID = UUID()
                    private var _swidux_settingsData: Data = Data()
                    public var settings: Settings {
                        get throws {
                            try SwiduxInlineCodec.decode(Settings.self, from: _swidux_settingsData, decoder: \
                Self.swiduxInlineDecoder, model: "ProfileModel", property: "settings") ?? Settings()
                        }
                    }
                    public var ownerID: UUID = UUID()

                    public init(from domain: Profile) throws {
                        self.id = domain.id
                        self._swidux_settingsData = try Self.swiduxInlineEncoder.encode(domain.settings)
                        self.ownerID = domain.ownerID
                    }

                    public func toDomain() throws -> Profile {
                        Profile(
                            id: id,
                            settings: try settings,
                            ownerID: ownerID,
                            badge: nil
                        )
                    }

                    public func update(from domain: Profile) throws {
                        self._swidux_settingsData = try Self.swiduxInlineEncoder.encode(domain.settings)
                        self.ownerID = domain.ownerID
                    }

                    public static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ProfileModel> {
                        FetchDescriptor<ProfileModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    public static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ProfileModel> {
                        FetchDescriptor<ProfileModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Profile: PersistableEntity {
                    public typealias Model = ProfileModel
                }
                """,
            macros: macros
        )
    }

    func testOptionalInline() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Doc: Identifiable, Equatable, Sendable {
                var id: UUID
                @Inline var meta: Meta?
            }
            """,
            expandedSource: """
                struct Doc: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var meta: Meta?
                }

                @Model
                final class DocModel: PersistableModel {
                    typealias Domain = Doc

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    private var _swidux_metaData: Data = Data()
                    var meta: Meta? {
                        get throws {
                            try SwiduxInlineCodec.decode(Meta?.self, from: _swidux_metaData, decoder: \
                Self.swiduxInlineDecoder, \
                model: "DocModel", property: "meta") ?? nil
                        }
                    }

                    init(from domain: Doc) throws {
                        self.id = domain.id
                        self._swidux_metaData = try Self.swiduxInlineEncoder.encode(domain.meta)
                    }

                    func toDomain() throws -> Doc {
                        Doc(
                            id: id,
                            meta: try meta
                        )
                    }

                    func update(from domain: Doc) throws {
                        self._swidux_metaData = try Self.swiduxInlineEncoder.encode(domain.meta)
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<DocModel> {
                        FetchDescriptor<DocModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<DocModel> {
                        FetchDescriptor<DocModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Doc: PersistableEntity {
                    typealias Model = DocModel
                }
                """,
            macros: macros
        )
    }

    func testRejectsNonStruct() throws {
        assertMacroExpansion(
            """
            @Persisted
            enum Color {
                case red
            }
            """,
            expandedSource: """
                enum Color {
                    case red
                }
                """,
            diagnostics: [
                DiagnosticSpec(message: "@Persisted can only be applied to structs", line: 1, column: 1)
            ],
            macros: macros
        )
    }

    func testInferredTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Note: Identifiable, Equatable, Sendable {
                var id: UUID
                var pinned = false
            }
            """,
            expandedSource: """
                struct Note: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var pinned = false
                }

                @Model
                final class NoteModel: PersistableModel {
                    typealias Domain = Note

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Note) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Note {
                        Note(
                            id: id
                        )
                    }

                    func update(from domain: Note) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<NoteModel> {
                        FetchDescriptor<NoteModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<NoteModel> {
                        FetchDescriptor<NoteModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Note: PersistableEntity {
                    typealias Model = NoteModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Stored properties need an explicit type annotation (var name: Type = …); a property with an inferred type is invisible to the macro, so its value would silently reset instead of being observed/persisted",
                    line: 4,
                    column: 9
                )
            ],
            macros: macros
        )
    }

    func testIgnoredMustBeOptional() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Foo: Identifiable, Equatable, Sendable {
                var id: UUID
                @Ignored var tag: String
            }
            """,
            expandedSource: """
                struct Foo: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var tag: String
                }

                @Model
                final class FooModel: PersistableModel {
                    typealias Domain = Foo

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Foo) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Foo {
                        Foo(
                            id: id,
                            tag: nil
                        )
                    }

                    func update(from domain: Foo) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<FooModel> {
                        FetchDescriptor<FooModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<FooModel> {
                        FetchDescriptor<FooModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Foo: PersistableEntity {
                    typealias Model = FooModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "@Ignored properties must be optional so they can be reconstructed as nil when loading from storage",
                    line: 4,
                    column: 18
                )
            ],
            macros: macros
        )
    }

    // MARK: - CloudKit-safe defaults

    func testUserDefaultPropagated() throws {
        // A default the user wrote on the domain property is propagated onto the
        // model verbatim, taking precedence over the canonical primitive default.
        assertMacroExpansion(
            """
            @Persisted
            struct Counter: Identifiable, Equatable, Sendable {
                var id: UUID
                var count: Int = 5
            }
            """,
            expandedSource: """
                struct Counter: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var count: Int = 5
                }

                @Model
                final class CounterModel: PersistableModel {
                    typealias Domain = Counter

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var count: Int = 5

                    init(from domain: Counter) throws {
                        self.id = domain.id
                        self.count = domain.count
                    }

                    func toDomain() throws -> Counter {
                        Counter(
                            id: id,
                            count: count
                        )
                    }

                    func update(from domain: Counter) throws {
                        self.count = domain.count
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<CounterModel> {
                        FetchDescriptor<CounterModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<CounterModel> {
                        FetchDescriptor<CounterModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Counter: PersistableEntity {
                    typealias Model = CounterModel
                }
                """,
            macros: macros
        )
    }

    func testOptionalPrimitiveNeedsNoDefault() throws {
        // Optional attributes are CloudKit-safe with no default and no diagnostic.
        assertMacroExpansion(
            """
            @Persisted
            struct Person: Identifiable, Equatable, Sendable {
                var id: UUID
                var nickname: String?
            }
            """,
            expandedSource: """
                struct Person: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var nickname: String?
                }

                @Model
                final class PersonModel: PersistableModel {
                    typealias Domain = Person

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var nickname: String?

                    init(from domain: Person) throws {
                        self.id = domain.id
                        self.nickname = domain.nickname
                    }

                    func toDomain() throws -> Person {
                        Person(
                            id: id,
                            nickname: nickname
                        )
                    }

                    func update(from domain: Person) throws {
                        self.nickname = domain.nickname
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<PersonModel> {
                        FetchDescriptor<PersonModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<PersonModel> {
                        FetchDescriptor<PersonModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Person: PersistableEntity {
                    typealias Model = PersonModel
                }
                """,
            macros: macros
        )
    }

    func testNonPrimitiveRequiresDefault() throws {
        // A non-optional, non-primitive mirrored property with no user default
        // and no @Inline cannot be made CloudKit-safe: the macro diagnoses it.
        assertMacroExpansion(
            """
            @Persisted
            struct Task: Identifiable, Equatable, Sendable {
                var id: UUID
                var status: Status
            }
            """,
            expandedSource: """
                struct Task: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var status: Status
                }

                @Model
                final class TaskModel: PersistableModel {
                    typealias Domain = Task

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var status: Status

                    init(from domain: Task) throws {
                        self.id = domain.id
                        self.status = domain.status
                    }

                    func toDomain() throws -> Task {
                        Task(
                            id: id,
                            status: status
                        )
                    }

                    func update(from domain: Task) throws {
                        self.status = domain.status
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<TaskModel> {
                        FetchDescriptor<TaskModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<TaskModel> {
                        FetchDescriptor<TaskModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Task: PersistableEntity {
                    typealias Model = TaskModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Persisted properties of a non-primitive type must provide a default value (= …), be optional, or be marked @Inline to be CloudKit-safe",
                    line: 4,
                    column: 9
                )
            ],
            macros: macros
        )
    }

    func testNonOptionalInlineRequiresDefault() throws {
        // A non-optional @Inline blob is backed by `Data()`, which is never
        // decodable; without a domain default the getter cannot recover.
        assertMacroExpansion(
            """
            @Persisted
            struct Profile: Identifiable, Equatable, Sendable {
                var id: UUID
                @Inline var settings: Settings
            }
            """,
            expandedSource: """
                struct Profile: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var settings: Settings
                }

                @Model
                final class ProfileModel: PersistableModel {
                    typealias Domain = Profile

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    private var _swidux_settingsData: Data = Data()
                    var settings: Settings {
                        get throws {
                            try Self.swiduxInlineDecoder.decode(Settings.self, from: _swidux_settingsData)
                        }
                    }

                    init(from domain: Profile) throws {
                        self.id = domain.id
                        self._swidux_settingsData = try Self.swiduxInlineEncoder.encode(domain.settings)
                    }

                    func toDomain() throws -> Profile {
                        Profile(
                            id: id,
                            settings: try settings
                        )
                    }

                    func update(from domain: Profile) throws {
                        self._swidux_settingsData = try Self.swiduxInlineEncoder.encode(domain.settings)
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ProfileModel> {
                        FetchDescriptor<ProfileModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ProfileModel> {
                        FetchDescriptor<ProfileModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Profile: PersistableEntity {
                    typealias Model = ProfileModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Non-optional @Inline properties must provide a default value (= …) or be optional, so a missing or undecodable blob can be recovered instead of crashing",
                    line: 4,
                    column: 17
                )
            ],
            macros: macros
        )
    }

    // MARK: - Identity column

    // Only `id` is preserved on deletion, and only `id`. A tombstone outlives the
    // row, so every column listed here is data that deletion doesn't delete —
    // meanwhile, without the identity there is nothing to tell a peer device
    // *which* entity went away. Declaration order is the author's, so the
    // attribute has to follow the property rather than a fixed position.

    func testIdCarriesPreserveValueOnDeletionWhereverItIsDeclared() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Tag: Identifiable, Equatable, Sendable {
                var label: String
                var id: UUID
            }
            """,
            expandedSource: """
                struct Tag: Identifiable, Equatable, Sendable {
                    var label: String
                    var id: UUID
                }

                @Model
                final class TagModel: PersistableModel {
                    typealias Domain = Tag

                    var label: String = ""
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Tag) throws {
                        self.label = domain.label
                        self.id = domain.id
                    }

                    func toDomain() throws -> Tag {
                        Tag(
                            label: label,
                            id: id
                        )
                    }

                    func update(from domain: Tag) throws {
                        self.label = domain.label
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<TagModel> {
                        FetchDescriptor<TagModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<TagModel> {
                        FetchDescriptor<TagModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Tag: PersistableEntity {
                    typealias Model = TagModel
                }
                """,
            macros: macros
        )
    }

    // MARK: Nested Type Qualification

    // The `@Model` shadow class is a peer at *file* scope, so a property typed with
    // one of the domain struct's own nested types by its bare name generates an
    // unresolvable reference — the same failure mode `@Swidux` has with its observer.

    func testUnqualifiedNestedMirrorTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Entry: Identifiable, Equatable, Sendable {
                enum Kind: Codable, Sendable, Equatable {
                    case note
                }
                var id: UUID
                var kind: Kind = .note
            }
            """,
            expandedSource: """
                struct Entry: Identifiable, Equatable, Sendable {
                    enum Kind: Codable, Sendable, Equatable {
                        case note
                    }
                    var id: UUID
                    var kind: Kind = .note
                }

                @Model
                final class EntryModel: PersistableModel {
                    typealias Domain = Entry

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var kind: Kind = .note

                    init(from domain: Entry) throws {
                        self.id = domain.id
                        self.kind = domain.kind
                    }

                    func toDomain() throws -> Entry {
                        Entry(
                            id: id,
                            kind: kind
                        )
                    }

                    func update(from domain: Entry) throws {
                        self.kind = domain.kind
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<EntryModel> {
                        FetchDescriptor<EntryModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<EntryModel> {
                        FetchDescriptor<EntryModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Entry: PersistableEntity {
                    typealias Model = EntryModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Kind' must be written with its qualified name 'Entry.Kind'; the generated model class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 7,
                    column: 15
                )
            ],
            macros: macros
        )
    }

    func testQualifiedNestedTypeIsNotDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Entry: Identifiable, Equatable, Sendable {
                enum Kind: Codable, Sendable, Equatable {
                    case note
                }
                var id: UUID
                var kind: Entry.Kind = .note
            }
            """,
            expandedSource: """
                struct Entry: Identifiable, Equatable, Sendable {
                    enum Kind: Codable, Sendable, Equatable {
                        case note
                    }
                    var id: UUID
                    var kind: Entry.Kind = .note
                }

                @Model
                final class EntryModel: PersistableModel {
                    typealias Domain = Entry

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var kind: Entry.Kind = .note

                    init(from domain: Entry) throws {
                        self.id = domain.id
                        self.kind = domain.kind
                    }

                    func toDomain() throws -> Entry {
                        Entry(
                            id: id,
                            kind: kind
                        )
                    }

                    func update(from domain: Entry) throws {
                        self.kind = domain.kind
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<EntryModel> {
                        FetchDescriptor<EntryModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<EntryModel> {
                        FetchDescriptor<EntryModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Entry: PersistableEntity {
                    typealias Model = EntryModel
                }
                """,
            macros: macros
        )
    }

    func testUnqualifiedNestedInlineTypeIsDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Profile: Identifiable, Equatable, Sendable {
                struct Settings: Codable, Sendable, Equatable {
                    var theme: Int = 0
                }
                var id: UUID
                @Inline var settings: Settings = Settings()
            }
            """,
            expandedSource: """
                struct Profile: Identifiable, Equatable, Sendable {
                    struct Settings: Codable, Sendable, Equatable {
                        var theme: Int = 0
                    }
                    var id: UUID
                    var settings: Settings = Settings()
                }

                @Model
                final class ProfileModel: PersistableModel {
                    typealias Domain = Profile

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    private var _swidux_settingsData: Data = Data()
                    var settings: Settings {
                        get throws {
                            try SwiduxInlineCodec.decode(Settings.self, from: _swidux_settingsData, decoder: \
                Self.swiduxInlineDecoder, model: "ProfileModel", property: "settings") ?? Settings()
                        }
                    }

                    init(from domain: Profile) throws {
                        self.id = domain.id
                        self._swidux_settingsData = try Self.swiduxInlineEncoder.encode(domain.settings)
                    }

                    func toDomain() throws -> Profile {
                        Profile(
                            id: id,
                            settings: try settings
                        )
                    }

                    func update(from domain: Profile) throws {
                        self._swidux_settingsData = try Self.swiduxInlineEncoder.encode(domain.settings)
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ProfileModel> {
                        FetchDescriptor<ProfileModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ProfileModel> {
                        FetchDescriptor<ProfileModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Profile: PersistableEntity {
                    typealias Model = ProfileModel
                }
                """,
            diagnostics: [
                DiagnosticSpec(
                    message:
                        "Nested type 'Settings' must be written with its qualified name 'Profile.Settings'; the generated model class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 7,
                    column: 27
                ),
                // The default is copied into the getter's fallback, outside the
                // struct, so the bare name fails there too.
                DiagnosticSpec(
                    message:
                        "Nested type 'Settings' must be written with its qualified name 'Profile.Settings'; the generated model class is emitted as a peer outside the struct, where the bare name doesn't resolve",
                    line: 7,
                    column: 38
                ),
            ],
            macros: macros
        )
    }

    func testUnqualifiedNestedIgnoredTypeIsNotDiagnosed() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Badge: Identifiable, Equatable, Sendable {
                struct Detail: Sendable, Equatable {
                    var note: String = ""
                }
                var id: UUID
                @Ignored var detail: Detail? = nil
            }
            """,
            expandedSource: """
                struct Badge: Identifiable, Equatable, Sendable {
                    struct Detail: Sendable, Equatable {
                        var note: String = ""
                    }
                    var id: UUID
                    var detail: Detail? = nil
                }

                @Model
                final class BadgeModel: PersistableModel {
                    typealias Domain = Badge

                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                    init(from domain: Badge) throws {
                        self.id = domain.id
                    }

                    func toDomain() throws -> Badge {
                        Badge(
                            id: id,
                            detail: nil
                        )
                    }

                    func update(from domain: Badge) throws {

                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<BadgeModel> {
                        FetchDescriptor<BadgeModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<BadgeModel> {
                        FetchDescriptor<BadgeModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Badge: PersistableEntity {
                    typealias Model = BadgeModel
                }
                """,
            macros: macros
        )
    }

    // MARK: - Audit Regressions

    func testInlineTernaryAndOperatorFallbackAreParenthesized() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Config: Identifiable, Equatable, Sendable {
                var id: UUID
                @Inline var mode: Mode = useFast ? .fast : .safe
                @Inline var sum: Int = 1 + 2
                @Inline var grouped: Mode = (useFast ? .fast : .safe)
            }
            """,
            expandedSource: """
                struct Config: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var mode: Mode = useFast ? .fast : .safe
                    var sum: Int = 1 + 2
                    var grouped: Mode = (useFast ? .fast : .safe)
                }

                @Model
                final class ConfigModel: PersistableModel {
                    typealias Domain = Config

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    private var _swidux_modeData: Data = Data()
                    var mode: Mode {
                        get throws {
                            try SwiduxInlineCodec.decode(Mode.self, from: _swidux_modeData, decoder: \
                Self.swiduxInlineDecoder, model: "ConfigModel", property: "mode") ?? (useFast ? .fast : .safe)
                        }
                    }
                    private var _swidux_sumData: Data = Data()
                    var sum: Int {
                        get throws {
                            try SwiduxInlineCodec.decode(Int.self, from: _swidux_sumData, decoder: \
                Self.swiduxInlineDecoder, model: "ConfigModel", property: "sum") ?? (1 + 2)
                        }
                    }
                    private var _swidux_groupedData: Data = Data()
                    var grouped: Mode {
                        get throws {
                            try SwiduxInlineCodec.decode(Mode.self, from: _swidux_groupedData, decoder: \
                Self.swiduxInlineDecoder, model: "ConfigModel", property: "grouped") ?? (useFast ? .fast : .safe)
                        }
                    }

                    init(from domain: Config) throws {
                        self.id = domain.id
                        self._swidux_modeData = try Self.swiduxInlineEncoder.encode(domain.mode)
                        self._swidux_sumData = try Self.swiduxInlineEncoder.encode(domain.sum)
                        self._swidux_groupedData = try Self.swiduxInlineEncoder.encode(domain.grouped)
                    }

                    func toDomain() throws -> Config {
                        Config(
                            id: id,
                            mode: try mode,
                            sum: try sum,
                            grouped: try grouped
                        )
                    }

                    func update(from domain: Config) throws {
                        self._swidux_modeData = try Self.swiduxInlineEncoder.encode(domain.mode)
                        self._swidux_sumData = try Self.swiduxInlineEncoder.encode(domain.sum)
                        self._swidux_groupedData = try Self.swiduxInlineEncoder.encode(domain.grouped)
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ConfigModel> {
                        FetchDescriptor<ConfigModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ConfigModel> {
                        FetchDescriptor<ConfigModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Config: PersistableEntity {
                    typealias Model = ConfigModel
                }
                """,
            macros: macros
        )
    }

    func testOptionalInlinePreservesNonNilDefault() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct Doc: Identifiable, Equatable, Sendable {
                var id: UUID
                @Inline var meta: Meta? = Meta(title: "default")
                @Inline var conditional: Meta? = flag ? Meta(title: "a") : nil
            }
            """,
            expandedSource: """
                struct Doc: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var meta: Meta? = Meta(title: "default")
                    var conditional: Meta? = flag ? Meta(title: "a") : nil
                }

                @Model
                final class DocModel: PersistableModel {
                    typealias Domain = Doc

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    private var _swidux_metaData: Data = Data()
                    var meta: Meta? {
                        get throws {
                            try SwiduxInlineCodec.decode(Meta?.self, from: _swidux_metaData, decoder: \
                Self.swiduxInlineDecoder, model: "DocModel", property: "meta") ?? Meta(title: "default")
                        }
                    }
                    private var _swidux_conditionalData: Data = Data()
                    var conditional: Meta? {
                        get throws {
                            try SwiduxInlineCodec.decode(Meta?.self, from: _swidux_conditionalData, decoder: \
                Self.swiduxInlineDecoder, model: "DocModel", property: "conditional") \
                ?? (flag ? Meta(title: "a") : nil)
                        }
                    }

                    init(from domain: Doc) throws {
                        self.id = domain.id
                        self._swidux_metaData = try Self.swiduxInlineEncoder.encode(domain.meta)
                        self._swidux_conditionalData = try Self.swiduxInlineEncoder.encode(domain.conditional)
                    }

                    func toDomain() throws -> Doc {
                        Doc(
                            id: id,
                            meta: try meta,
                            conditional: try conditional
                        )
                    }

                    func update(from domain: Doc) throws {
                        self._swidux_metaData = try Self.swiduxInlineEncoder.encode(domain.meta)
                        self._swidux_conditionalData = try Self.swiduxInlineEncoder.encode(domain.conditional)
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<DocModel> {
                        FetchDescriptor<DocModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<DocModel> {
                        FetchDescriptor<DocModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension Doc: PersistableEntity {
                    typealias Model = DocModel
                }
                """,
            macros: macros
        )
    }

    func testModuleQualifiedPrimitiveTypesAndMarkers() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct QualifiedRecord: Identifiable, Equatable, Sendable {
                var id: Foundation.UUID
                var createdAt: Foundation.Date
                var blob: Foundation.Data
                var title: Swift.String
                var count: Swift.Int
                var enabled: Swift.Bool
                var score: Swift.Double
                var ratio: Swift.Float
                @SwiduxPersistence.Inline var payload: Payload = Payload()
                @SwiduxPersistence.Ignored var cache: Swift.String?
                @SwiduxPersistence.ForeignKey var parentID: Foundation.UUID
            }
            """,
            expandedSource: """
                struct QualifiedRecord: Identifiable, Equatable, Sendable {
                    var id: Foundation.UUID
                    var createdAt: Foundation.Date
                    var blob: Foundation.Data
                    var title: Swift.String
                    var count: Swift.Int
                    var enabled: Swift.Bool
                    var score: Swift.Double
                    var ratio: Swift.Float
                    @SwiduxPersistence.Inline var payload: Payload = Payload()
                    @SwiduxPersistence.Ignored var cache: Swift.String?
                    @SwiduxPersistence.ForeignKey var parentID: Foundation.UUID
                }

                @Model
                final class QualifiedRecordModel: PersistableModel {
                    typealias Domain = QualifiedRecord

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: Foundation.UUID = UUID()
                    var createdAt: Foundation.Date = Date.distantPast
                    var blob: Foundation.Data = Data()
                    var title: Swift.String = ""
                    var count: Swift.Int = 0
                    var enabled: Swift.Bool = false
                    var score: Swift.Double = 0
                    var ratio: Swift.Float = 0
                    private var _swidux_payloadData: Data = Data()
                    var payload: Payload {
                        get throws {
                            try SwiduxInlineCodec.decode(Payload.self, from: _swidux_payloadData, decoder: \
                Self.swiduxInlineDecoder, model: "QualifiedRecordModel", property: "payload") ?? Payload()
                        }
                    }
                    var parentID: Foundation.UUID = UUID()

                    init(from domain: QualifiedRecord) throws {
                        self.id = domain.id
                        self.createdAt = domain.createdAt
                        self.blob = domain.blob
                        self.title = domain.title
                        self.count = domain.count
                        self.enabled = domain.enabled
                        self.score = domain.score
                        self.ratio = domain.ratio
                        self._swidux_payloadData = try Self.swiduxInlineEncoder.encode(domain.payload)
                        self.parentID = domain.parentID
                    }

                    func toDomain() throws -> QualifiedRecord {
                        QualifiedRecord(
                            id: id,
                            createdAt: createdAt,
                            blob: blob,
                            title: title,
                            count: count,
                            enabled: enabled,
                            score: score,
                            ratio: ratio,
                            payload: try payload,
                            cache: nil,
                            parentID: parentID
                        )
                    }

                    func update(from domain: QualifiedRecord) throws {
                        self.createdAt = domain.createdAt
                        self.blob = domain.blob
                        self.title = domain.title
                        self.count = domain.count
                        self.enabled = domain.enabled
                        self.score = domain.score
                        self.ratio = domain.ratio
                        self._swidux_payloadData = try Self.swiduxInlineEncoder.encode(domain.payload)
                        self.parentID = domain.parentID
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<QualifiedRecordModel> {
                        FetchDescriptor<QualifiedRecordModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<QualifiedRecordModel> {
                        FetchDescriptor<QualifiedRecordModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension QualifiedRecord: PersistableEntity {
                    typealias Model = QualifiedRecordModel
                }
                """,
            macros: macros
        )
    }

    func testBacktickedKeywordIdentifiers() throws {
        assertMacroExpansion(
            """
            @Persisted
            struct `Class`: Identifiable, Equatable, Sendable {
                var id: UUID
                var `default`: String = ""
                @Inline var `import`: Payload = Payload()
            }
            """,
            expandedSource: """
                struct `Class`: Identifiable, Equatable, Sendable {
                    var id: UUID
                    var `default`: String = ""
                    var `import`: Payload = Payload()
                }

                @Model
                final class ClassModel: PersistableModel {
                    typealias Domain = `Class`

                    private static let swiduxInlineEncoder = JSONEncoder()
                    private static let swiduxInlineDecoder = JSONDecoder()
                    @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()
                    var `default`: String = ""
                    private var _swidux_importData: Data = Data()
                    var `import`: Payload {
                        get throws {
                            try SwiduxInlineCodec.decode(Payload.self, from: _swidux_importData, decoder: \
                Self.swiduxInlineDecoder, model: "ClassModel", property: "import") ?? Payload()
                        }
                    }

                    init(from domain: `Class`) throws {
                        self.id = domain.id
                        self.`default` = domain.`default`
                        self._swidux_importData = try Self.swiduxInlineEncoder.encode(domain.`import`)
                    }

                    func toDomain() throws -> `Class` {
                        `Class`(
                            id: id,
                            `default`: `default`,
                            `import`: try `import`
                        )
                    }

                    func update(from domain: `Class`) throws {
                        self.`default` = domain.`default`
                        self._swidux_importData = try Self.swiduxInlineEncoder.encode(domain.`import`)
                    }

                    static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<ClassModel> {
                        FetchDescriptor<ClassModel>(predicate: #Predicate {
                                ids.contains($0.id)
                            })
                    }

                    static func swiduxBatchFetchDescriptor(
                        persistentIDs: [PersistentIdentifier]
                    ) -> FetchDescriptor<ClassModel> {
                        FetchDescriptor<ClassModel>(predicate: #Predicate {
                            persistentIDs.contains($0.persistentModelID)
                        })
                    }
                }

                extension `Class`: PersistableEntity {
                    typealias Model = ClassModel
                }
                """,
            macros: macros
        )
    }

    func testEnclosingInternalContainerCapsPublicEntityToInternal() throws {
        assertMacroExpansion(
            """
            enum Library {
                @Persisted
                public struct Book: Identifiable, Equatable, Sendable {
                    public var id: UUID
                }
            }
            """,
            expandedSource: """
                enum Library {
                    public struct Book: Identifiable, Equatable, Sendable {
                        public var id: UUID
                    }

                    @Model
                    final class BookModel: PersistableModel {
                        typealias Domain = Book

                        @Attribute(.preserveValueOnDeletion) var id: UUID = UUID()

                        init(from domain: Book) throws {
                            self.id = domain.id
                        }

                        func toDomain() throws -> Book {
                            Book(
                                id: id
                            )
                        }

                        func update(from domain: Book) throws {

                        }

                        static func swiduxBatchFetchDescriptor(ids: [UUID]) -> FetchDescriptor<BookModel> {
                            FetchDescriptor<BookModel>(predicate: #Predicate {
                                    ids.contains($0.id)
                                })
                        }

                        static func swiduxBatchFetchDescriptor(
                            persistentIDs: [PersistentIdentifier]
                        ) -> FetchDescriptor<BookModel> {
                            FetchDescriptor<BookModel>(predicate: #Predicate {
                                persistentIDs.contains($0.persistentModelID)
                            })
                        }
                    }
                }

                extension Library.Book: PersistableEntity {
                    typealias Model = Library.BookModel
                }
                """,
            macros: macros
        )
    }
}
#endif
