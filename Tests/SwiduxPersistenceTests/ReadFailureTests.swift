//
//  ReadFailureTests.swift
//  SwiduxPersistenceTests
//
//  Cover for #87: what every read path does when the fetch behind it throws.
//
//  Four `catch` blocks in `PersistedEntity` and the `allReadsSucceeded` guard in
//  `PersistenceCoordinator.merge` all exist to keep one confusion from happening —
//  a database that could not be read must never present as a database with
//  nothing in it. Until `EntityDB.failNextFetch(with:)` there was no way to reach
//  any of them: `allowsSave: false` fails saves and leaves reads working, an
//  in-memory store does not fail at all, and `failNextHistoryScan` covers the
//  scan rather than the read.
//
//  Like the `scanFailures` suite next door, these prove the **escalation** — that
//  a read which threw is reported and applies nothing — not that a real SwiftData
//  fetch throws rather than trapping. That trade was judged acceptable there and
//  is the same one here.
//

import Foundation
import Swidux
import SwiftData
import Testing

@testable import SwiduxPersistence

// MARK: - Helpers

/// Stands in for a store that cannot answer: a revoked file handle, a container
/// yanked mid-tick, a corrupt store. What it is matters less than that it throws
/// out of the fetch, which is the only thing every caller under test can see.
private let unreadable = CocoaError(.fileReadCorruptFile)

/// A coordinator and store holding one flushed note, already anchored.
///
/// The same starting point `HistoryWatermarkTests` builds, plus the failure
/// handler these tests need — a read failure is delivered there, not to
/// `onDiagnostic`.
@MainActor
private func makeAnchoredNote(
    title: String = "mine"
) async throws -> (
    coordinator: PersistenceCoordinator<NotesState, NotesAction>,
    store: Store<NotesState, NotesAction>, id: UUID,
    failures: SendableBox<[PersistenceFailure]>
) {
    let (failures, onFailure) = failureLog()
    let coordinator = try makeNotesCoordinator(debounce: .seconds(30), onFailure: onFailure)
    let id = UUID()
    let store = makeNotesStore(coordinator)
    store.send(.add(Note(id: id, title: title, pinned: false)))
    await coordinator.corePlugin.flush()
    // The first tick has no watermark, so it re-reads everything and leaves the
    // anchor the tests below actually care about.
    await coordinator.mergeChanges(into: store)
    return (coordinator, store, id, failures)
}

// MARK: - The seam itself

@Suite("EntityDB.failNextFetch")
struct FetchFailureSeamTests {
    @Test("the armed read throws and the one after it succeeds")
    @MainActor
    func theSeamFailsExactlyOneRead() async throws {
        let db = EntityDB(modelContainer: try makeNotesContainer())
        try await db.upsert(Note(id: UUID(), title: "A", pinned: false), as: NoteModel.self)

        await db.failNextFetch(with: unreadable)
        await #expect(throws: CocoaError.self) { try await db.fetchAll(NoteModel.self) }

        // One-shot, like `failNextHistoryScan`. Every test that asserts a window
        // is re-read on the *next* tick depends on this.
        let recovered = try await db.fetchAll(NoteModel.self)
        #expect(recovered.count == 1, "arming once must not poison every later read")
    }

    @Test("a by-ID read is armed by the same seam as a whole-table one")
    @MainActor
    func theSeamCoversTheByIDRead() async throws {
        let db = EntityDB(modelContainer: try makeNotesContainer())
        let id = UUID()
        try await db.upsert(Note(id: id, title: "A", pinned: false), as: NoteModel.self)

        await db.failNextFetch(with: unreadable)
        await #expect(throws: CocoaError.self) { try await db.fetch(ids: [id], of: Note.self) }

        #expect(try await db.fetch(ids: [id], of: Note.self).count == 1)
    }

    @Test("arming a read does not fail the write path")
    @MainActor
    func theSeamLeavesWritesAlone() async throws {
        // `apply` fetches the rows it is about to touch, through the same
        // chunked by-ID query a read uses. Seaming that shared helper rather
        // than the two read entry points would make "the read failed" and "the
        // save failed" the same event.
        let db = EntityDB(modelContainer: try makeNotesContainer())
        let id = UUID()

        await db.failNextFetch(with: unreadable)
        try await db.upsert(Note(id: id, title: "written anyway", pinned: false), as: NoteModel.self)

        await #expect(throws: CocoaError.self) { try await db.fetchAll(NoteModel.self) }
        #expect(try await db.fetchAll(NoteModel.self).first?.title == "written anyway")
    }
}

// MARK: - Hydration

@Suite("Reads that throw")
@MainActor
struct ReadFailureTests {
    @Test("first-load hydration leaves the store untouched rather than empty")
    func hydrationLeavesTheStoreUntouched() async throws {
        let (failures, onFailure) = failureLog()
        let container = try makeNotesContainer()
        let onDisk = Note(id: UUID(), title: "on disk", pinned: false)
        try seedNotes(container, [onDisk])
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), onFailure: onFailure)

        // Something already in memory, so "left untouched" and "emptied" are
        // distinguishable outcomes. This is the data-loss guard: a store that
        // hydrates to empty would have a later flush write that empty world view
        // over whatever was still recoverable on disk.
        var state = NotesState()
        let local = Note(id: UUID(), title: "already in memory", pinned: false)
        state.notes[local.id] = local

        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.hydrate(into: &state)

        #expect(state.notes[local.id] == local, "an unreadable database must not present as no data")
        #expect(state.notes[onDisk.id] == nil, "the disk row was never read")
        #expect(state.notes.count == 1)
        #expect(failures.failures(.fetch).count == 1, "a fetch that failed is reported, not swallowed")
        #expect(failures.failures(.fetch).first?.entityType == "Note")
        #expect((failures.failures(.fetch).first?.underlying as? CocoaError) == unreadable)
        #expect(failures.failures(.fetch).first?.isFinal == false, "a fetch is not retried")
    }

    @Test("a hydration whose read threw does not anchor, so the first tick still reads everything")
    func aFailedHydrationDoesNotAnchor() async throws {
        let container = try makeNotesContainer()
        let existing = Note(id: UUID(), title: "on disk before launch", pinned: false)
        try seedNotes(container, [existing])
        let coordinator = try makeNotesCoordinator(container: container, debounce: .seconds(30))
        let store = makeNotesStore(coordinator)

        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.hydrate(into: store)
        #expect(store.notes.isEmpty, "the premise: the read threw and applied nothing")

        // Nothing has changed on disk since launch, so a narrow tick would read
        // nothing — and the rows the failed read missed would stay hidden.
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[existing.id] != nil, "an anchor over a window nobody read hides it for the session")
    }

    @Test("the launch hydrate does not anchor past a read that threw, either")
    func aFailedLaunchHydrationDoesNotAnchor() async throws {
        let container = try makeNotesContainer()
        let existing = Note(id: UUID(), title: "on disk before launch", pinned: false)
        try seedNotes(container, [existing])
        let coordinator = try makeNotesCoordinator(container: container, debounce: .seconds(30))

        await coordinator.database.failNextFetch(with: unreadable)
        var initial = NotesState()
        await coordinator.hydrate(into: &initial)
        let store = makeNotesStore(coordinator, initialState: initial)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[existing.id] != nil)
    }

    @Test("re-hydration leaves live state untouched rather than empty")
    func rehydrationLeavesLiveStateUntouched() async throws {
        let (coordinator, store, id, failures) = try await makeAnchoredNote()

        // A peer's edit that the whole-table read would otherwise surface, so
        // "applied nothing" is an observable outcome rather than a coincidence.
        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])

        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.rehydrate(into: store)

        #expect(store.notes[id]?.title == "mine", "a read that threw applies nothing")
        #expect(store.notes.count == 1, "and removes nothing either")
        #expect(failures.failures(.fetch).count == 1)
        #expect(failures.failures(.fetch).first?.entityType == "Note")
    }

    // MARK: - The watermark guard

    @Test("a read that threw does not advance the watermark past the window it missed")
    func aFailedReadDoesNotConsumeTheWindow() async throws {
        let (coordinator, store, id, failures) = try await makeAnchoredNote()
        let before = coordinator.handle.anchor.token
        #expect(before != nil, "the premise: there is an anchor to hold still")

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])

        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "mine", "a read that threw applies nothing")
        #expect(
            coordinator.handle.anchor.token == before,
            """
            a watermark consumes its evidence once, so advancing past a window that was \
            never read loses the change in it for good
            """)
        #expect(failures.failures(.fetch).count == 1)

        // The seam is spent, so this tick reads for real — and it can only see
        // the peer's edit because the window above was left unconsumed.
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "edited elsewhere", "the window was re-offered, not lost")
        #expect(coordinator.handle.anchor.token != before, "a tick that read everything moves on")
    }

    @Test("a tick whose read threw does not report itself as merged")
    func aFailedReadIsNotReportedAsMerged() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30), onDiagnostic: onDiagnostic)
        let store = makeNotesStore(coordinator)
        let id = UUID()
        store.send(.add(Note(id: id, title: "mine", pinned: false)))
        await coordinator.corePlugin.flush()
        await coordinator.mergeChanges(into: store)
        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        log.clear()

        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.mergeChanges(into: store)

        #expect(
            !log.contains(.remoteChangesMerged),
            "the healthy-merge signal must not describe a tick that merged nothing")
    }

    @Test("one entity's failed read pins the window even though the other was read")
    func oneFailedReadOfTwoPinsTheWindow() async throws {
        let coordinator = try makeTaggedCoordinator()
        let store = makeTaggedStore(coordinator)
        await coordinator.mergeChanges(into: store)
        let before = coordinator.handle.anchor.token

        let note = UUID()
        let tag = UUID()
        try await remoteWriteNotes(coordinator, writes: [Note(id: note, title: "from a peer", pinned: false)])
        try await remoteWriteTags(coordinator, writes: [Tag(id: tag, label: "also from a peer")])

        // `notes` is registered first, so the one-shot seam takes its read and
        // leaves `tags`' intact. That asymmetry is the whole point: a phase that
        // read *most* of its entities is still a phase that cannot account for
        // the window.
        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[note] == nil, "the entity whose read threw applied nothing")
        #expect(store.tags[tag]?.label == "also from a peer", "the entity that was read still applied")
        #expect(
            coordinator.handle.anchor.token == before,
            "one unread entity is enough to hold the whole window open")

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[note]?.title == "from a peer", "the re-offer delivers what the failed read missed")
        #expect(coordinator.handle.anchor.token != before)
    }

    // MARK: - The caller-fed path

    @Test("a caller-fed merge whose read threw leaves the existing debt standing")
    func aFailedReadKeepsTheDebtItCannotRecompute() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let store = makeNotesStore(coordinator)
        let held = UUID()
        store.send(.add(Note(id: held, title: "being edited", pinned: false)))
        await coordinator.corePlugin.flush()

        // A hold defers the peer's edit, which is what records the debt. Without
        // one there is nothing for the failed tick to lose.
        coordinator.editing.hold(held)
        try await remoteWrite(coordinator, writes: [Note(id: held, title: "edited elsewhere", pinned: true)])
        await coordinator.mergeRemote(into: store, ids: [held])
        let owed = coordinator.handle.anchor.carryOver.reading(for: "NoteModel")
        #expect(!owed.isEmpty, "the premise: there is a debt to lose")

        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.mergeRemote(into: store, ids: [held])

        #expect(
            coordinator.handle.anchor.carryOver.reading(for: "NoteModel") == owed,
            """
            the debt is replaced rather than accumulated, so a tick that read nothing \
            must not report an empty one — that would drop the row for good
            """)

        // Releasing the hold and reading for real settles it, which is only
        // possible because the identity survived the failed tick.
        coordinator.editing.release(held)
        await coordinator.mergeRemote(into: store, ids: [])

        #expect(store.notes[held]?.title == "edited elsewhere", "the carried-over row is still delivered")
        #expect(coordinator.handle.anchor.carryOver.reading(for: "NoteModel").isEmpty)
    }

    @Test("a caller-fed merge whose read threw keeps the identities it was handed")
    func aFailedReadKeepsTheCallersSignal() async throws {
        let (coordinator, store, id, _) = try await makeAnchoredNote()
        let gone = UUID()
        store.send(.add(Note(id: gone, title: "doomed", pinned: false)))
        await coordinator.corePlugin.flush()
        try await remoteWrite(
            coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)], deletions: [gone])

        // A sync signal names what changed. It is usually spent once read, and
        // this read throws.
        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.mergeRemote(into: store, ids: [id], deleted: [gone])
        #expect(store.notes[id]?.title == "mine", "the premise: the read threw and applied nothing")

        // A later call that names nothing still delivers the signal.
        await coordinator.mergeRemote(into: store, ids: [])

        #expect(store.notes[id]?.title == "edited elsewhere", "the caller's signal was dropped with the read")
        #expect(store.notes[gone] == nil, "so was the deletion it declared")
    }

    @Test("a partial read that threw is not mistaken for a row that vanished")
    func aFailedPartialReadRemovesNothing() async throws {
        let (coordinator, store, id, failures) = try await makeAnchoredNote()

        // A tombstone the caller declares, against a read that never happens.
        // An empty result from a by-ID read is already not evidence of deletion;
        // a read that *threw* must be even less so.
        await coordinator.database.failNextFetch(with: unreadable)
        await coordinator.mergeRemote(into: store, ids: [id], deleted: [id])

        #expect(store.notes[id]?.title == "mine", "a read that threw cannot authorise a removal")
        #expect(failures.failures(.fetch).count == 1)
    }

    @Test("partial failure clears settled debt for succeeded entities and preserves unread deletion evidence")
    func partialFailureClearsSucceededDebtAndPreservesUnreadEvidence() async throws {
        let container = try ContainerFactory.makeInMemoryContainer(models: [
            TagModel.self, ScalarOwnedModel.self,
        ])
        let source = PersistenceCoordinator<ScalarAssociationState, Int>(
            entities: [.entity(\.children), .entity(\.parents)],
            container: container,
            historyRetention: nil
        )
        let peer = PersistenceCoordinator<ScalarAssociationState, Int>(
            entities: [.entity(\.children), .entity(\.parents)],
            container: container,
            historyRetention: nil
        )
        let parent = Tag(id: UUID(), label: "Parent")
        let otherParent = Tag(id: UUID(), label: "Other")
        let child = ScalarOwned(id: UUID(), ownerID: parent.id)
        try await source.database.upsert(parent, as: TagModel.self)
        try await source.database.upsert(otherParent, as: TagModel.self)
        try await source.database.upsert(child, as: ScalarOwnedModel.self)

        let sourceStore = Store<ScalarAssociationState, Int>(
            initialState: ScalarAssociationState(),
            reducer: { _, _ in nil }
        )
        let peerStore = Store<ScalarAssociationState, Int>(
            initialState: ScalarAssociationState(),
            reducer: { _, _ in nil }
        )
        await source.hydrate(into: sourceStore)
        await peer.hydrate(into: peerStore)

        // Seed carry-over debt on `parents` (second entity) via an editing hold.
        peer.editing.hold(otherParent.id)
        var editedParent = otherParent
        editedParent.label = "Edited elsewhere"
        try await source.database.upsert(editedParent, as: TagModel.self)
        await peer.mergeRemote(into: peerStore, ids: [otherParent.id])
        #expect(peer.handle.anchor.carryOver.reading(for: "TagModel") == [otherParent.id])

        // Commit a grouped deletion on `children` (first entity) with `child.id` held on `peer`,
        // stamping `DeletionEvidence` into `peer`'s carry-over debt.
        let edge = try EntityAssociation(
            name: "children",
            parents: \ScalarAssociationState.parents,
            children: \ScalarAssociationState.children,
            owner: \ScalarOwned.ownerID,
            requiredness: .optional,
            removal: .delete,
            parentDeletion: .delete
        )
        var catalog = EntityAssociationCatalog<ScalarAssociationState>()
        try catalog.register(edge)
        let deletion = EntityEditSession(
            state: ScalarAssociationState(observer: sourceStore.observer),
            associations: catalog
        )
        try deletion.remove(child.id, from: parent.id, through: edge)
        let writer = try EntityEditPersistence<ScalarAssociationState>(
            container: container,
            entities: [.entity(\.parents), .entity(\.children)]
        )
        sourceStore.mutate { state in
            do { #expect(try writer.commit(deletion, to: &state).wasApplied) } catch { Issue.record(error) }
        }
        let deletionTx = try #require(sourceStore.children.acknowledgedDeletionTransactions[child.id])

        peer.editing.hold(child.id)
        await peer.mergeChanges(into: peerStore)
        #expect(peer.handle.anchor.carryOver.deletions(for: "ScalarOwnedModel") == [child.id])
        #expect(
            peer.handle.anchor.carryOver.deletionEvidence["ScalarOwnedModel"]?[child.id]?.transaction == deletionTx
        )

        // Release `Tag`'s hold, keep `child` held, and fail `ScalarOwned`'s read only.
        peer.editing.release(otherParent.id)
        await peer.database.failNextFetch(with: unreadable)
        await peer.mergeRemote(into: peerStore, ids: [])

        #expect(peerStore.parents[otherParent.id]?.label == "Edited elsewhere")
        #expect(
            peer.handle.anchor.carryOver.reading(for: "TagModel").isEmpty,
            "settled debt for succeeded entity must be cleared even when a sibling entity failed"
        )
        #expect(peer.handle.anchor.carryOver.deletions(for: "ScalarOwnedModel") == [child.id])
        #expect(
            peer.handle.anchor.carryOver.deletionEvidence["ScalarOwnedModel"]?[child.id]?.transaction == deletionTx,
            "DeletionEvidence on unread entities must survive a partial-failure mergeRemote"
        )
    }
}
