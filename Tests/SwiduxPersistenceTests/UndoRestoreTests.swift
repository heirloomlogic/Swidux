//
//  UndoRestoreTests.swift
//  SwiduxPersistenceTests
//
//  Verifies that `PersistenceState.restoresOnUndo == false` prevents
//  `Store.undo()` and `Store.redo()` from rolling back hydration or sync
//  posture, whether mounted via `@Slice` or as a plain property.
//

import Foundation
import Swidux
import SwiftData
import Testing

@testable import SwiduxPersistence

@Swidux
nonisolated struct UndoPersistenceRoot: Equatable, Sendable {
    @Slice var persistence: PersistenceState = .init()
    var rawPersistence: PersistenceState = .init()
    var notes: EntityStore<Note> = EntityStore()
    var label: String = "initial"
}

private enum UndoPersistenceAction: Equatable, Sendable {
    case addNote(Note)
    case setLabel(String)
    case setPersistence(PersistenceState)
    case setRawPersistence(PersistenceState)
}

@MainActor
private func undoPersistenceReducer(
    state: inout UndoPersistenceRoot,
    action: UndoPersistenceAction
) -> Effect<UndoPersistenceAction>? {
    switch action {
    case .addNote(let note):
        state.notes[note.id] = note
    case .setLabel(let label):
        state.label = label
    case .setPersistence(let persistence):
        state.persistence = persistence
    case .setRawPersistence(let persistence):
        state.rawPersistence = persistence
    }
    return nil
}

@Suite("PersistenceState undo restoration")
@MainActor
struct UndoRestoreTests {
    @Test("PersistenceState opts out of undo restoration")
    func optsOutOfUndo() {
        #expect(PersistenceState.restoresOnUndo == false)
    }

    @Test("Store.undo() and Store.redo() preserve PersistenceState across @Slice and plain properties")
    func storeUndoRedoPreservesPersistenceState() {
        let undo = UndoPlugin<UndoPersistenceRoot, UndoPersistenceAction>(
            isUndoable: { action in
                switch action {
                case .addNote, .setLabel: true
                case .setPersistence, .setRawPersistence: false
                }
            }
        )
        let plugins = PluginHost<UndoPersistenceRoot, UndoPersistenceAction>()
        plugins.register(undo)
        let store = Store(
            initialState: UndoPersistenceRoot(),
            reducer: undoPersistenceReducer,
            plugins: plugins,
            undoPlugin: undo
        )

        let note = Note(id: UUID(), title: "first", pinned: false)
        store.send(.addNote(note))
        store.send(.setLabel("edited"))

        let livePersistence = PersistenceState(
            hydrationPhase: .ready,
            syncMode: .iCloud,
            syncStatus: .syncing
        )
        store.send(.setPersistence(livePersistence))
        store.send(.setRawPersistence(livePersistence))

        store.undo()
        #expect(store.label == "initial")
        #expect(store.notes[note.id] == note)
        #expect(PersistenceState(observer: store.persistence) == livePersistence)
        #expect(store.rawPersistence == livePersistence)

        store.undo()
        #expect(store.notes.isEmpty)
        #expect(PersistenceState(observer: store.persistence) == livePersistence)
        #expect(store.rawPersistence == livePersistence)

        let updatedWhileUndone = PersistenceState(
            hydrationPhase: .ready,
            syncMode: .iCloud,
            syncStatus: .unavailableNotSignedIn
        )
        store.send(.setPersistence(updatedWhileUndone))
        store.send(.setRawPersistence(updatedWhileUndone))

        store.redo()
        #expect(store.notes[note.id] == note)
        #expect(PersistenceState(observer: store.persistence) == updatedWhileUndone)
        #expect(store.rawPersistence == updatedWhileUndone)

        store.redo()
        #expect(store.label == "edited")
        #expect(PersistenceState(observer: store.persistence) == updatedWhileUndone)
        #expect(store.rawPersistence == updatedWhileUndone)
    }

    @Test("Store.undo() after coordinator hydration keeps hydrationPhase ready")
    func undoAfterHydrationKeepsReadyPhase() async throws {
        let container = try makeNotesContainer()
        let coordinator = PersistenceCoordinator<UndoPersistenceRoot, UndoPersistenceAction>(
            entities: [.entity(\.notes)],
            container: container,
            debounce: .seconds(30)
        )
        let undo = UndoPlugin<UndoPersistenceRoot, UndoPersistenceAction>(
            isUndoable: { action in
                if case .setPersistence = action { return false }
                return true
            }
        )
        let plugins = PluginHost<UndoPersistenceRoot, UndoPersistenceAction>()
        plugins.register(undo)
        plugins.register(coordinator.corePlugin)
        let store = Store(
            initialState: UndoPersistenceRoot(),
            reducer: undoPersistenceReducer,
            plugins: plugins,
            undoPlugin: undo,
            persistencePlugin: coordinator.corePlugin
        )

        // Snapshot before hydration holds `.loading` on the undo stack.
        store.send(.setLabel("before hydrate"))
        await coordinator.hydrate(into: store)
        store.send(
            .setPersistence(
                PersistenceState(hydrationPhase: .ready, syncMode: .localOnly, syncStatus: .localOnlyByChoice)
            )
        )

        let note = Note(id: UUID(), title: "created", pinned: false)
        store.send(.addNote(note))
        #expect(store.notes[note.id] == note)

        store.undo()
        #expect(store.notes[note.id] == nil)
        #expect(store.persistence.hydrationPhase == .ready)

        store.undo()
        #expect(store.label == "initial")
        #expect(store.persistence.hydrationPhase == .ready)
    }
}
