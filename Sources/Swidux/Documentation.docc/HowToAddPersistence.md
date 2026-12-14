# Add Persistence

Store domain records in the database of your choice (`GRDB`, `SQLiteData`, SwiftData, or JSON files) and drive it with Swidux `Effect`s.

## Overview

Swidux 3.0 intentionally does **not** ship a database ORM, change-tracking collection, or CloudKit mirror. Your persistence layer lives in `AppEnvironment` as the single source of truth, and state reflects what the database emits.

This keeps persistence explicit and lets you use full database features — SQL queries, migrations, relations, full-text search, or CloudKit sync — with zero framework translation layer.

## The Unidirectional Persistence Loop

Every write and observation follows the standard Swidux cycle:

```
Action
  → Reducer (returns write Effect; optional optimistic update)
  → Effect (writes to repository in AppEnvironment)
  → DB Observation Stream Effect (emits updated rows)
  → Action (e.g. .itemsLoaded([Item]))
  → Reducer (updates State)
  → View re-renders
```

Because the database is the source of truth, a write from a view, a background sync, or an extension flows through the exact same observation stream into `State`.

## Complete Example

Wrap your database (`GRDB`, `SQLiteData`, SwiftData, or a file-backed actor) in a repository inside `AppEnvironment`:

```swift
import Foundation
@_exported import Swidux

nonisolated struct Note: Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var updatedAt: Date
}

struct NotesRepository: Sendable {
    var observeAll: @Sendable () -> AsyncStream<[Note]>
    var save: @Sendable (Note) async throws -> Void
    var delete: @Sendable (UUID) async throws -> Void
}

struct AppEnvironment: Sendable {
    var notes: NotesRepository

    static func live(db: AppDatabase) -> AppEnvironment {
        AppEnvironment(
            notes: NotesRepository(
                observeAll: { db.observeNotes() },
                save: { try await db.save($0) },
                delete: { try await db.deleteNote(id: $0) }
            )
        )
    }

    static func mock(initial: [Note] = []) -> AppEnvironment {
        AppEnvironment(
            notes: NotesRepository(
                observeAll: { AsyncStream { $0.yield(initial); $0.finish() } },
                save: { _ in },
                delete: { _ in }
            )
        )
    }
}
```

### State and Actions

```swift
@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var notes: [Note] = []
    var saveError: String? = nil
}

nonisolated enum AppAction: Sendable, Equatable {
    case startObserving
    case notesUpdated([Note])
    case addNote(title: String)
    case deleteNote(UUID)
    case saveFailed(String)
}
```

### Reducer: Observation Effect + Write Effects

Start the observation stream once from your root view's `.task`, and return a write `Effect` whenever the user mutates data:

```swift
private nonisolated struct ObserveNotesID: Hashable, Sendable {}

struct AppReducer: SwiduxReducer {
    func reduce(
        state: inout AppState,
        action: AppAction,
        environment: AppEnvironment
    ) -> Effect<AppAction>? {
        switch action {
        case .startObserving:
            return Effect.cancellable(id: ObserveNotesID(), cancelInFlight: true) { send in
                for await notes in environment.notes.observeAll() {
                    await send(.notesUpdated(notes))
                }
            }

        case .notesUpdated(let notes):
            state.notes = notes
            return nil

        case .addNote(let title):
            let note = Note(id: UUID(), title: title, updatedAt: .now)
            state.notes.append(note) // Optional optimistic update
            return Effect { send in
                do {
                    try await environment.notes.save(note)
                } catch {
                    await send(.saveFailed(error.localizedDescription))
                }
            }

        case .deleteNote(let id):
            state.notes.removeAll { $0.id == id }
            return Effect { send in
                do {
                    try await environment.notes.delete(id)
                } catch {
                    await send(.saveFailed(error.localizedDescription))
                }
            }

        case .saveFailed(let message):
            state.saveError = message
            return nil
        }
    }
}
```

### Root View

```swift
struct ContentView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List(store.notes) { note in
            Text(note.title)
        }
        .task {
            store.send(.startObserving)
        }
    }
}
```

## Collections and Preferences

- **Large ID-indexed collections:** Use `[Item]` for small lists, or Point-Free's [`swift-identified-collections`](https://github.com/pointfreeco/swift-identified-collections) (`IdentifiedArrayOf<Item>`) when you need `O(1)` ID subscript lookup with stable ordering in `AppState`.
- **Lightweight preferences and device identity:** Use Swidux's built-in ``KeyValueStore`` (`UserDefaultsKeyValueStore` for preferences, `KeychainKeyValueStore` for device identity and offline entitlement caches). See <doc:KeyValueStoreGuide>.

## See Also

- <doc:KeyValueStoreGuide>
- <doc:HowToCancelEffects>
- <doc:ArchitectureGuide>
