//
//  HistoryWatermarkTests.swift
//  SwiduxPersistenceTests
//
//  Cover for #74: `mergeChanges` narrows a remote-change tick to the rows
//  persistent history says changed, and falls back to a full re-hydration for
//  every window it cannot fully account for.
//
//  The fallbacks carry most of the weight here. A watermark consumes evidence
//  once, so anything this misses is missed for good — which is why every test
//  below that proves a fallback *ran* matters more than the ones proving the
//  fast path works.
//

import Foundation
import Swidux
import SwiftData
import Testing

@testable import SwiduxPersistence

// MARK: - Helpers

/// Runs the first tick, which has no watermark and so always re-reads
/// everything, leaving an anchor behind for the ticks the test actually cares
/// about.
@MainActor
private func establishWatermark(
    _ coordinator: PersistenceCoordinator<NotesState, NotesAction>,
    _ store: Store<NotesState, NotesAction>
) async {
    await coordinator.mergeChanges(into: store)
}

/// A coordinator and store holding one flushed note, already anchored — the
/// state almost every test here starts from.
@MainActor
private func makeAnchoredNote(
    title: String = "mine",
    container: ModelContainer? = nil,
    onDiagnostic: PersistenceDiagnosticHandler? = nil
) async throws -> (
    coordinator: PersistenceCoordinator<NotesState, NotesAction>,
    store: Store<NotesState, NotesAction>, id: UUID
) {
    let coordinator = try makeNotesCoordinator(
        container: container, debounce: .seconds(30), onDiagnostic: onDiagnostic)
    let id = UUID()
    let store = makeNotesStore(coordinator)
    store.send(.add(Note(id: id, title: title, pinned: false)))
    await coordinator.corePlugin.flush()
    await establishWatermark(coordinator, store)
    return (coordinator, store, id)
}

/// Holds `id`, lands a conflicting remote edit on it, and runs the tick that
/// defers that edit — leaving exactly one row owed and the hold still in force.
@MainActor
private func withholdARemoteEdit(
    _ coordinator: PersistenceCoordinator<NotesState, NotesAction>,
    _ store: Store<NotesState, NotesAction>,
    _ id: UUID
) async throws {
    coordinator.editing.hold(id)
    try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
    await coordinator.mergeChanges(into: store)
}

/// Every reason a scan can refuse to answer. The seam throws in place of the
/// scan, so these prove the *escalation*, not the trigger — that a window the
/// scan gave up on is still fully merged, whatever gave up on it.
private let scanFailures: [any Error] = [
    SwiftDataError.historyTokenExpired,
    HistoryScanFailure.tokenExpired,
    HistoryScanFailure.fetchFailed("the store said no"),
    HistoryScanFailure.unidentifiedDeletion(entityName: "NoteModel"),
    HistoryScanFailure.unresolvedChanges(entityName: "NoteModel"),
    HistoryScanFailure.multipleStores,
]

// MARK: - The narrow path

@Suite("PersistenceCoordinator.mergeChanges")
@MainActor
struct HistoryWatermarkTests {
    @Test("anchors and scanned windows advance to the newest of many transactions")
    func anchorsFollowTransactionOrder() async throws {
        let container = try makeNotesContainer()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let row = try NoteModel(from: Note(id: UUID(), title: "seed", pinned: false))
        context.insert(row)
        for index in 0..<64 {
            row.title = "write \(index)"
            try context.save()
        }
        let db = EntityDB(modelContainer: container)
        let transactions = try await db.transactions(since: nil)
        #expect(transactions.count == 64)
        let newest = try #require(transactions.max { $0.transactionIdentifier < $1.transactionIdentifier })
        let anchor = try await db.currentHistoryToken(recentCutoff: .distantFuture)
        let recentAnchor = try await db.currentHistoryToken(recentCutoff: .distantPast)
        let scan = try await db.changes(since: nil, readers: [])
        #expect(anchor == newest.token)
        #expect(recentAnchor == newest.token)
        #expect(scan.newWatermark == newest.token)
        #expect(try await db.transactions(since: anchor).isEmpty)

        var merged = DeletionEvidence()
        let stamp = UUID()
        for (index, transaction) in transactions.enumerated() {
            let next = DeletionEvidence(
                storeIdentifier: transaction.storeIdentifier, transactionIdentifier: transaction.transactionIdentifier,
                transaction: transaction.token == newest.token ? stamp : UUID())
            merged = index == 0 ? next : merged.merging(next)
        }
        #expect(merged.transaction == stamp)
    }

    @Test("successive history merges install each chronological anchor")
    func successiveMergesInstallChronologicalAnchors() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let store = makeNotesStore(coordinator)
        let id = UUID()
        for index in 0..<64 {
            try await remoteWrite(coordinator, writes: [Note(id: id, title: "write \(index)", pinned: false)])
            await coordinator.mergeChanges(into: store)
            let transactions = try await coordinator.database.transactions(since: nil)
            let latest = try #require(transactions.last)
            #expect(coordinator.handle.anchor.token == latest.token, "merge \(index) did not consume its window")
            #expect(store.notes[id]?.title == "write \(index)")
        }
    }

    @Test("a handle installs chronological tokens without comparing their opaque values")
    func handleInstallsChronologicalAnchors() async throws {
        let container = try makeNotesContainer()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let row = try NoteModel(from: Note(id: UUID(), title: "seed", pinned: false))
        context.insert(row)
        for index in 0..<64 {
            row.title = "write \(index)"
            try context.save()
        }
        let handle = DatabaseHandle(EntityDB(modelContainer: container))
        let transactions = try await handle.db.transactions(since: nil)
        #expect(transactions.count == 64)
        for transaction in transactions {
            let anchor = handle.anchor
            #expect(
                handle.installAnchor(
                    watermark: transaction.token, carryOver: nil, ifGeneration: anchor.generation,
                    ifRevision: anchor.revision))
            #expect(handle.anchor.token == transaction.token)
        }
    }

    @Test("a timestamp window is completed with later transactions it omitted")
    func recentWindowIncludesTransactionsBeyondItsCandidate() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "candidate", pinned: false)], deletions: [], as: NoteModel.self)
        let recent = try await coordinator.database.transactions(since: nil)
        #expect(recent.count == 1)
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "omitted", pinned: false)], deletions: [], as: NoteModel.self)
        // Supply the subset a timestamp predicate can return after the clock moves backward.
        let completed = try await coordinator.database.historyToken(completing: recent)
        let all = try await coordinator.database.transactions(since: nil)
        #expect(all.count == 2)
        #expect(completed == all.last?.token)
        #expect(completed != recent.last?.token)
        #expect(try await coordinator.database.transactions(since: completed).isEmpty)
        #expect(try await coordinator.database.historyToken(completing: []) == nil)
    }

    @Test("deletion evidence keeps the newest stamp only within a known store")
    func deletionEvidenceUsesStoreTransactionOrder() {
        let first = DeletionEvidence(storeIdentifier: "store", transactionIdentifier: 10, transaction: UUID())
        let next = DeletionEvidence(storeIdentifier: "store", transactionIdentifier: 11, transaction: UUID())
        #expect(first.merging(next).transaction == next.transaction)
        #expect(next.merging(first).transaction == next.transaction)
        #expect(next.merging(next).transaction == next.transaction)
        #expect(first.merging(DeletionEvidence()).transaction == nil)
        #expect(DeletionEvidence().merging(first).transaction == nil)
        let foreign = DeletionEvidence(storeIdentifier: "other", transactionIdentifier: 12, transaction: UUID())
        #expect(first.merging(foreign).transaction == nil)
        #expect(foreign.merging(first).transaction == nil)
    }

    @Test("an empty store has no history anchor")
    func emptyStoreHasNoAnchor() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        #expect(try await coordinator.database.currentHistoryToken() == nil)
    }

    @Test("an expired watermark is replaced by the retained history anchor")
    func expiredAnchorUsesRetainedHistory() async throws {
        let container = try makeNotesContainer()
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let row = try NoteModel(from: Note(id: UUID(), title: "before", pinned: false))
        context.insert(row)
        try context.save()
        let db = EntityDB(modelContainer: container)
        let expired = try #require(await db.transactions(since: nil).last?.token)
        try context.deleteHistory(HistoryDescriptor<DefaultHistoryTransaction>())
        row.title = "after"
        try context.save()
        let anchor = try await db.currentHistoryToken(after: expired)
        let retained = try await db.transactions(since: nil)
        #expect(retained.count == 1)
        #expect(anchor == retained.last?.token)
        #expect(anchor != expired)
    }

    @Test("an existing watermark limits returned history to later transactions")
    func anchorLookupUsesTheExistingWatermark() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "first", pinned: false)], deletions: [], as: NoteModel.self)
        let first = try #require(await coordinator.database.currentHistoryToken())

        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "second", pinned: false)], deletions: [], as: NoteModel.self)
        let bounded = try #require(
            await coordinator.database.currentHistoryToken(
                after: first, recentCutoff: .distantFuture))
        let expected = try #require(
            await coordinator.database.transactions(since: nil).last?.token)

        #expect(bounded == expected)
        #expect(bounded != first)
        #expect(try await coordinator.database.transactions(since: bounded).isEmpty)
    }

    @Test("an unchanged watermark remains a valid current anchor")
    func anchorLookupKeepsAnUnchangedWatermark() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "only", pinned: false)], deletions: [], as: NoteModel.self)
        let watermark = try #require(await coordinator.database.currentHistoryToken())

        let bounded = try await coordinator.database.currentHistoryToken(
            after: watermark, recentCutoff: .distantFuture)

        #expect(bounded == watermark)
    }

    @Test("a recent transaction window produces the same anchor as complete history")
    func anchorLookupUsesRecentTransactions() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "older", pinned: false)], deletions: [], as: NoteModel.self)
        let cutoff = Date()
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "recent", pinned: false)], deletions: [], as: NoteModel.self)
        let recent = try await coordinator.database.recentTransactions(after: cutoff)
        let bounded = try await coordinator.database.currentHistoryToken(
            after: nil, recentCutoff: cutoff)
        let expected = try #require(
            await coordinator.database.transactions(since: nil).last?.token)

        #expect(recent.count == 1, "the concrete predicate should return only the transaction after the cutoff")
        #expect(bounded == expected)
    }

    @Test("an empty recent window falls back to complete history")
    func anchorLookupFallsBackWhenRecentHistoryIsEmpty() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        try await coordinator.database.apply(
            writes: [Note(id: UUID(), title: "retained", pinned: false)], deletions: [], as: NoteModel.self)
        let expected = try #require(await coordinator.database.currentHistoryToken())

        let fallback = try await coordinator.database.currentHistoryToken(
            after: nil, recentCutoff: .distantFuture)

        #expect(fallback == expected)
    }

    @Test("a remote edit recorded in history surfaces")
    func surfacesARemoteEdit() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote()

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "edited elsewhere")
    }

    @Test("a remote insert recorded in history surfaces")
    func surfacesARemoteInsert() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let store = makeNotesStore(coordinator)
        await establishWatermark(coordinator, store)

        let arrived = UUID()
        try await remoteWrite(coordinator, writes: [Note(id: arrived, title: "from a peer", pinned: false)])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[arrived]?.title == "from a peer")
    }

    @Test("a remote deletion surfaces from its tombstone, without echoing back")
    func surfacesARemoteDeletion() async throws {
        let (coordinator, store, doomed) = try await makeAnchoredNote(title: "doomed")

        try await remoteWrite(coordinator, deletions: [doomed])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[doomed] == nil, "a tombstone is positive evidence of deletion")
        #expect(
            store.notes.changes.isEmpty,
            "a deletion read from history must not be echoed back to storage as a local one"
        )
    }

    @Test("a deletion read from history can remove the last surviving row")
    func removesTheLastRow() async throws {
        let (coordinator, store, only) = try await makeAnchoredNote(title: "the only one")

        try await remoteWrite(coordinator, deletions: [only])
        await coordinator.mergeChanges(into: store)

        // The empty-snapshot guard blocks this on the full path, deliberately.
        // Tombstones are evidence an empty table isn't, so the narrow path can.
        #expect(store.notes.isEmpty)
    }

    @Test("a window with no transactions does nothing at all")
    func emptyWindowIsANoOp() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, kept) = try await makeAnchoredNote(
            title: "kept", onDiagnostic: onDiagnostic)
        log.clear()

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[kept]?.title == "kept")
        #expect(log.value.isEmpty, "nothing changed, so there is nothing to merge and nothing to report")
    }

    @Test("only the changed rows are read — the rest of the table is never touched")
    func readsOnlyWhatChanged() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), onDiagnostic: onDiagnostic)
        let edited = UUID()
        let duplicated = UUID()
        let store = makeNotesStore(coordinator)

        // Duplicate rows are the probe: any read that touches them collapses
        // them and says so. Seeded before the anchor, so they are behind the
        // watermark and no tick has reason to name them.
        try seedNotes(
            container,
            [
                Note(id: edited, title: "mine", pinned: false),
                Note(id: duplicated, title: "twin", pinned: false),
                Note(id: duplicated, title: "twin", pinned: true),
            ])

        await establishWatermark(coordinator, store)
        #expect(
            log.contains(.duplicateRowsCollapsed),
            "the anchoring full read must have seen the duplicates, or the probe proves nothing")
        log.clear()

        try await remoteWrite(coordinator, writes: [Note(id: edited, title: "edited elsewhere", pinned: true)])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[edited]?.title == "edited elsewhere")
        #expect(
            !log.contains(.duplicateRowsCollapsed),
            "reading the whole table again would have collapsed the duplicates a second time"
        )
        #expect(log.contains(.remoteChangesMerged))
    }

    // MARK: - Local intent still wins

    @Test("an unflushed local write outranks the remote change in the same window")
    func pendingLocalWriteWins() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote()

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        // Dispatched but never flushed: local intent the merge must not clobber.
        store.send(.add(Note(id: id, title: "typed just now", pinned: false)))

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "typed just now")
    }

    @Test("a write drained during the fetch is not overwritten by the stored row")
    func writeDrainedDuringTheFetchSurvives() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote()

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        // Lands after the flush and after the fetch was issued — the window the
        // late-bound dirty read exists to cover.
        coordinator.duringReadPhase = { store.send(.add(Note(id: id, title: "typed mid-fetch", pinned: false))) }

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "typed mid-fetch")
    }

    @Test("a write flushed during the fetch is not rolled back, and the next edit builds on it")
    func writeFlushedDuringTheFetchSurvives() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "v1")

        // An ordinary local save. Its own transaction is what makes the next tick
        // read this row back — which is every tick an on-disk store produces,
        // because local saves post the remote-change notification too.
        store.send(.add(Note(id: id, title: "v2", pinned: false)))
        await coordinator.corePlugin.flush()

        coordinator.duringReadPhase = {
            store.send(.add(Note(id: id, title: "v3", pinned: false)))
            await coordinator.corePlugin.flush()
        }
        await coordinator.mergeChanges(into: store)
        coordinator.duringReadPhase = nil

        #expect(store.notes[id]?.title == "v3", "the read of v2 predates the save of v3")

        // What the rollback costs: the user's next keystroke is built on whatever
        // memory shows, and overwrites the flushed value on disk.
        store.send(.add(Note(id: id, title: (store.notes[id]?.title ?? "") + "!", pinned: false)))
        await coordinator.corePlugin.flush()
        let disk = try await coordinator.fetchAll(of: Note.self, flushPending: false)
        #expect(disk.first?.title == "v3!")
    }

    @Test("a locally deleted row is not resurrected by its own history")
    func doesNotResurrectALocalDelete() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "doomed")

        store.send(.remove(id))
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil)
    }

    @Test("a local delete undone before the tick refutes its own tombstone")
    func anUndoneDeleteOutranksItsOwnTombstone() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "kept after all")

        // Deleted and flushed, so history holds a tombstone naming it...
        store.send(.remove(id))
        await coordinator.corePlugin.flush()
        // ...then recreated. The row is back on disk by the time the tick reads,
        // which is exactly what refutes the tombstone the same tick found.
        store.send(.add(Note(id: id, title: "kept after all", pinned: false)))

        await coordinator.mergeChanges(into: store)

        #expect(
            store.notes[id] != nil,
            "a row storage still holds must outrank a tombstone for the same ID")
    }

    // MARK: - Fallbacks

    @Test("the first tick after launch re-reads everything")
    func firstTickReReadsEverything() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), onDiagnostic: onDiagnostic)
        let store = makeNotesStore(coordinator)

        // On disk before the coordinator existed, so no transaction this session
        // names it. Only a full read can find it.
        try seedNotes(container, [Note(id: UUID(), title: "written before launch", pinned: false)])

        await coordinator.mergeChanges(into: store)

        #expect(store.notes.count == 1, "a narrow first tick would never have looked")
        #expect(log.fallbackReasons.contains("no watermark yet"))
    }

    @Test("a scan that gives up still re-reads everything", arguments: scanFailures)
    func aScanFailureReReadsEverything(error: any Error) async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, id) = try await makeAnchoredNote(onDiagnostic: onDiagnostic)
        log.clear()

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        coordinator.failNextHistoryScan = error

        await coordinator.mergeChanges(into: store)

        #expect(
            store.notes[id]?.title == "edited elsewhere",
            "the fallback is what makes losing the window survivable — it has to actually run")
        #expect(log.contains(.historyUnavailable))
        #expect(!log.contains(.remoteChangesMerged), "this tick did not narrow anything")
    }

    @Test("a scan failure is a diagnostic, not a data failure")
    func aScanFailureIsNotReportedAsAFailure() async throws {
        let failures = SendableBox<[PersistenceFailure]>([])
        let coordinator = try makeNotesCoordinator(
            debounce: .seconds(30),
            onFailure: { failure in failures.withValue { $0.append(failure) } })
        let store = makeNotesStore(coordinator)

        await establishWatermark(coordinator, store)
        coordinator.failNextHistoryScan = HistoryScanFailure.fetchFailed("nope")
        await coordinator.mergeChanges(into: store)

        #expect(
            failures.value.isEmpty,
            "a store that can't answer from history still works — that is a capability gap, not a fault"
        )
    }

    @Test("more than one store behind the container always re-reads everything")
    func multipleStoresReReadEverything() async throws {
        let schema = Schema([NoteModel.self])
        let directory = URL.temporaryDirectory.appending(path: "swidux-multi-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let container = try ModelContainer(
            for: schema,
            configurations: [
                ModelConfiguration("a", schema: schema, url: directory.appending(path: "a.store")),
                ModelConfiguration("b", schema: schema, url: directory.appending(path: "b.store")),
            ])
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), onDiagnostic: onDiagnostic)
        let id = UUID()
        let store = makeNotesStore(coordinator)

        store.send(.add(Note(id: id, title: "mine", pinned: false)))
        await coordinator.corePlugin.flush()
        await establishWatermark(coordinator, store)
        log.clear()

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "edited elsewhere")
        #expect(log.contains(.historyUnavailable))
        #expect(!log.contains(.remoteChangesMerged))
    }

    // MARK: - Withholding carries forward instead of pinning the anchor

    @Test("a fallback that withheld a row still anchors, so the next tick can narrow")
    func aWithholdingFallbackStillAnchors() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30), onDiagnostic: onDiagnostic)
        let held = UUID()
        let store = makeNotesStore(coordinator)

        // Memory and storage agree, and nothing is pending — so the hold below is
        // the *only* thing that can withhold anything. No watermark is
        // established first, deliberately: the tick that withholds has to be the
        // full-read fallback, which is the path that used to leave no anchor.
        store.send(.add(Note(id: held, title: "being edited", pinned: false)))
        await coordinator.corePlugin.flush()
        try await withholdARemoteEdit(coordinator, store, held)

        #expect(store.notes[held]?.title == "being edited", "a hold defers a remote change")
        #expect(log.fallbackReasons.contains("no watermark yet"))
        #expect(
            coordinator.handle.anchor.token != nil,
            "a withheld row is carried forward, so the window it came from is still safe to anchor"
        )
        log.clear()

        // The hold is still in force, so this tick withholds again. It must not
        // cost another full-table read to do it.
        await coordinator.mergeChanges(into: store)

        #expect(
            !log.contains(.historyUnavailable),
            "an unreleased hold used to leave the session unanchored, making every tick O(N)")
        #expect(log.contains(.remoteChangesMerged), "the carried-over row is re-offered by the narrow path")
        #expect(store.notes[held]?.title == "being edited")
    }

    @Test("a hold lifting delivers through the narrow path, though nothing new was written")
    func aCarriedOverRowNeedsNoNewTransaction() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, held) = try await makeAnchoredNote(
            title: "being edited", onDiagnostic: onDiagnostic)

        try await withholdARemoteEdit(coordinator, store, held)
        #expect(store.notes[held]?.title == "being edited")
        log.clear()

        // Nothing is written between here and the next tick. Releasing a hold
        // records no transaction, so the window this tick scans is empty and the
        // carry-over is the only thing that still names the row.
        coordinator.editing.release(held)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[held]?.title == "edited elsewhere")
        #expect(!log.contains(.historyUnavailable), "an empty window is no reason to re-read the table")
        #expect(log.contains(.remoteChangesMerged))
    }

    // MARK: - A debt that never settles is readable off one diagnostic

    @Test("a tick that only re-offers its debt is told apart from one that merged a peer's write")
    func aPureReOfferIsDistinguishable() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, held) = try await makeAnchoredNote(
            title: "being edited", onDiagnostic: onDiagnostic)

        try await withholdARemoteEdit(coordinator, store, held)
        log.clear()

        // The hold is still in force and nothing has been written since, so this
        // tick's window is empty and the debt is the only thing in it. This is
        // the shape of *every* tick a leaked hold produces.
        await coordinator.mergeChanges(into: store)

        let tick = try #require(log.merges.first)
        #expect(tick.merged == 1)
        #expect(
            tick.carried == tick.merged,
            "every row this tick merged was one it already owed — no peer wrote anything")
    }

    @Test("a tick that merged a peer's write owes nothing, and says so")
    func aFreshMergeCarriesNothing() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, id) = try await makeAnchoredNote(onDiagnostic: onDiagnostic)
        log.clear()

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        await coordinator.mergeChanges(into: store)

        let tick = try #require(log.merges.first)
        #expect(tick.merged == 1)
        #expect(tick.carried == 0, "nothing was owed, so this row is news")
    }

    @Test("a debt and a peer's write arriving together are counted apart")
    func aDebtAndNewsAreCountedApart() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, held) = try await makeAnchoredNote(
            title: "being edited", onDiagnostic: onDiagnostic)

        try await withholdARemoteEdit(coordinator, store, held)
        log.clear()

        // A different row entirely, so the window names something the debt does
        // not — the tick that must not read as a pure re-offer.
        let arrived = UUID()
        try await remoteWrite(coordinator, writes: [Note(id: arrived, title: "from a peer", pinned: false)])
        await coordinator.mergeChanges(into: store)

        let tick = try #require(log.merges.first)
        #expect(tick.merged == 2)
        #expect(tick.carried == 1, "one of the two was owed; the other is news")
        #expect(store.notes[arrived]?.title == "from a peer")
        #expect(store.notes[held]?.title == "being edited", "the hold is still in force")
    }

    @Test("the debt settles when the hold lifts, and the counts say so")
    func theDebtSettlesWhenTheHoldLifts() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, held) = try await makeAnchoredNote(
            title: "being edited", onDiagnostic: onDiagnostic)

        try await withholdARemoteEdit(coordinator, store, held)
        log.clear()

        // The tick that delivers the debt still reports it as carried — it was
        // owed when the tick started, and only settles by being applied.
        coordinator.editing.release(held)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[held]?.title == "edited elsewhere")
        #expect(try #require(log.merges.first).carried == 1)
        log.clear()

        await coordinator.mergeChanges(into: store)

        #expect(
            log.merges.isEmpty,
            "a settled debt is not re-offered — which is what makes a repeating one a leak"
        )
    }

    @Test("the counts track a debt from taken on to settled")
    func theCountsTrackADebtsWholeLife() async throws {
        let (log, onDiagnostic) = diagnosticLog()
        let (coordinator, store, held) = try await makeAnchoredNote(
            title: "being edited", onDiagnostic: onDiagnostic)

        // Every shape a tick has, in the order a leaked-then-released hold
        // produces them. The debt is folded into the scan before it is counted,
        // so what was carried is part of the total on every one of them.
        try await remoteWrite(coordinator, writes: [Note(id: held, title: "first", pinned: false)])
        await coordinator.mergeChanges(into: store)  // news, nothing owed yet
        try await withholdARemoteEdit(coordinator, store, held)  // news, and the debt is taken on
        await coordinator.mergeChanges(into: store)  // a pure re-offer
        try await remoteWrite(coordinator, writes: [Note(id: UUID(), title: "from a peer", pinned: false)])
        await coordinator.mergeChanges(into: store)  // the debt, plus a peer's write
        coordinator.editing.release(held)
        await coordinator.mergeChanges(into: store)  // the settlement

        #expect(
            log.merges.map { [$0.merged, $0.carried] } == [[1, 0], [1, 0], [1, 1], [2, 1], [1, 1]],
            "only the two 1-1 ticks brought nothing of their own, and only they may read as a leak"
        )
    }

    @Test("a carried-over deletion is refused once the row is back on disk")
    func aCarriedOverDeletionIsRefutedByALiveRow() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "being edited")

        coordinator.editing.hold(id)
        try await remoteWrite(coordinator, deletions: [id])
        await coordinator.mergeChanges(into: store)
        #expect(store.notes[id] != nil, "a hold defers a remote deletion")

        // Re-created elsewhere while the hold was in force. The deletion is
        // still owed, but the row it named is back — and a row storage holds
        // outranks a tombstone, carried over or not.
        try await remoteWrite(coordinator, writes: [Note(id: id, title: "back again", pinned: false)])
        coordinator.editing.release(id)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id]?.title == "back again")
    }

    @Test("swapping the database discards what was carried over, not just the token")
    func swappingTheDatabaseDiscardsTheCarryOver() async throws {
        let (coordinator, store, held) = try await makeAnchoredNote(title: "being edited")

        try await withholdARemoteEdit(coordinator, store, held)
        #expect(!coordinator.handle.anchor.carryOver.isEmpty, "there has to be a debt to discard")

        coordinator.handle.db = EntityDB(modelContainer: try makeNotesContainer())

        #expect(
            coordinator.handle.anchor.carryOver.isEmpty,
            "identities resolved against one store say nothing about another, exactly as its token doesn't"
        )
    }

    @Test("a deletion withheld by an editing hold is applied once the hold lifts")
    func withheldDeletionIsReOfferedAfterTheHoldLifts() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let held = UUID()
        let store = makeNotesStore(coordinator)

        store.send(.add(Note(id: held, title: "being edited", pinned: false)))
        await coordinator.corePlugin.flush()
        await establishWatermark(coordinator, store)

        coordinator.editing.hold(held)
        try await remoteWrite(coordinator, deletions: [held])

        await coordinator.mergeChanges(into: store)
        #expect(store.notes[held] != nil, "a hold defers a remote change")

        // The hold lifts, and *no new transaction is written*. Under a watermark
        // that advanced on the withheld tick, nothing would ever mention this row
        // again and the deletion would be lost for good.
        coordinator.editing.release(held)
        await coordinator.mergeChanges(into: store)

        #expect(
            store.notes[held] == nil,
            "the same window has to be re-offered, or a hold silently becomes a veto")
    }

    @Test("a draft committed as its hold lifts can ask whether a peer deleted the row")
    func aHeldDeletionIsVisibleToTheCommit() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "being edited")
        #expect(!coordinator.isRemotelyDeleted(id))

        coordinator.editing.hold(id)
        try await remoteWrite(coordinator, deletions: [id])
        await coordinator.mergeChanges(into: store)
        #expect(store.notes[id] != nil, "the premise: the hold deferred the deletion")
        #expect(coordinator.isRemotelyDeleted(id), "the one thing the app needs to know before committing")

        // The documented shape: the editor goes away, its hold with it, and its
        // draft is committed — before any merge can run. Committing would write
        // the row back, and a live row refutes the tombstone on every peer.
        coordinator.editing.release(id)
        if !coordinator.isRemotelyDeleted(id) {
            store.send(.add(Note(id: id, title: "draft", pinned: false)))
        }
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil, "the deferred deletion lands once the hold lifts")
        #expect(try await coordinator.fetchAll(of: Note.self).isEmpty, "and the draft did not resurrect it")
        #expect(!coordinator.isRemotelyDeleted(id), "a settled deletion is no longer owed")
    }

    @Test(
        "a held last row a peer deleted, first seen by a fallback, stays owed",
        arguments: [
            HistoryScanFailure.fetchFailed("transient") as any Error,
            HistoryScanFailure.unidentifiedDeletion(entityName: "NoteModel"),
        ])
    func aHeldLastRowsDeletionSurvivesAFallback(reason: any Error) async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "being edited")

        coordinator.editing.hold(id)
        try await remoteWrite(coordinator, deletions: [id])
        // The first tick to see the deletion falls back, reads an empty table,
        // and the guard refuses to infer anything from it. The hold is not an
        // answer to that question, so it must not let the watermark step past
        // the tombstone that is.
        coordinator.failNextHistoryScan = reason
        await coordinator.mergeChanges(into: store)
        #expect(store.notes[id] != nil, "the premise: the hold defers it")
        await coordinator.mergeChanges(into: store)
        #expect(coordinator.isRemotelyDeleted(id), "the deferred deletion was neither applied nor owed")

        // The documented editor close.
        coordinator.editing.release(id)
        if !coordinator.isRemotelyDeleted(id) {
            store.send(.add(Note(id: id, title: "draft", pinned: false)))
        }
        await coordinator.mergeChanges(into: store)
        await coordinator.corePlugin.flush()

        #expect(store.notes[id] == nil, "the hold vetoed the deletion")
        #expect(try await coordinator.fetchAll(of: Note.self, flushPending: false).isEmpty)
    }

    @Test("a held last row's deletion lands once the hold lifts, though a fallback saw it first")
    func aHeldLastRowsDeletionLandsAfterAFallback() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "being edited")

        coordinator.editing.hold(id)
        try await remoteWrite(coordinator, deletions: [id])
        coordinator.failNextHistoryScan = HistoryScanFailure.fetchFailed("transient")
        await coordinator.mergeChanges(into: store)
        coordinator.editing.release(id)
        await coordinator.mergeChanges(into: store)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil)
    }

    // MARK: - Unanchored windows and the empty-snapshot guard

    @Test("an owed deletion survives a fallback tick that finds the table empty")
    func aFallbackKeepsAnOwedDeletion() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "the only one")

        coordinator.editing.hold(id)
        try await remoteWrite(coordinator, deletions: [id])
        await coordinator.mergeChanges(into: store)
        #expect(coordinator.handle.anchor.carryOver.deletions(for: "NoteModel") == [id], "the premise: a debt")

        // The editor closes, and the next tick falls back. Its whole-table read
        // is empty, so the empty-snapshot guard refuses to *infer* anything —
        // but this deletion is not inferred, it is owed from a tombstone.
        coordinator.editing.release(id)
        coordinator.failNextHistoryScan = HistoryScanFailure.fetchFailed("transient")
        await coordinator.mergeChanges(into: store)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil, "the hold vetoed the deletion instead of deferring it")

        // What the veto costs: the user edits the row they can still see, which
        // re-inserts it on disk.
        if store.notes[id] != nil { store.send(.add(Note(id: id, title: "edited", pinned: false))) }
        await coordinator.corePlugin.flush()
        #expect(try await coordinator.fetchAll(of: Note.self, flushPending: false).isEmpty)
    }

    @Test("a transient fallback does not consume the tombstone of the last row")
    func aFallbackKeepsTheLastRowsTombstone() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote(title: "the only one")

        try await remoteWrite(coordinator, deletions: [id])
        coordinator.failNextHistoryScan = HistoryScanFailure.fetchFailed("transient")
        await coordinator.mergeChanges(into: store)
        #expect(store.notes[id] != nil, "the premise: the guard refuses to read an empty table as deletion")

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil, "the fallback anchored past the tombstone that would have settled it")
    }

    @Test("the documented launch hydrate anchors, so the first tick can remove the last row")
    func theLaunchHydrateAnchors() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let id = UUID()
        try await remoteWrite(coordinator, writes: [Note(id: id, title: "the only one", pinned: false)])

        // The launch sequence the guides show: hydrate a plain value, then build
        // the store from it.
        var initial = NotesState()
        await coordinator.hydrate(into: &initial)
        let store = makeNotesStore(coordinator, initialState: initial)

        try await remoteWrite(coordinator, deletions: [id])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil, "an unanchored first tick falls back, and the guard keeps the row")
    }

    @Test("hydrating a scratch value mid-session does not consume the live store's window")
    func aScratchHydrateLeavesTheWatermarkAlone() async throws {
        let (coordinator, store, id) = try await makeAnchoredNote()
        let before = coordinator.handle.anchor.token

        try await remoteWrite(coordinator, writes: [Note(id: id, title: "edited elsewhere", pinned: true)])
        // An export or a preview: rows read into a value the store never sees.
        var scratch = NotesState()
        await coordinator.hydrate(into: &scratch)
        #expect(scratch.notes[id]?.title == "edited elsewhere")
        #expect(coordinator.handle.anchor.token == before, "the scratch read moved the live watermark")

        await coordinator.mergeChanges(into: store)
        #expect(store.notes[id]?.title == "edited elsewhere", "the live store never sees the remote edit")
    }

    @Test("a re-hydration after a container rebuild anchors, so the first tick can remove the last row")
    func anUnanchoredRehydrateAnchors() async throws {
        let container = try makeNotesContainer()
        let coordinator = try makeNotesCoordinator(container: container, debounce: .seconds(30))
        let id = UUID()
        try await remoteWrite(coordinator, writes: [Note(id: id, title: "the only one", pinned: false)])
        let store = makeNotesStore(coordinator)
        await coordinator.hydrate(into: store)

        // What a sync toggle does: rebuild over the same store file, which
        // discards the anchor, then re-hydrate additively.
        coordinator.handle.db = EntityDB(modelContainer: container)
        await coordinator.rehydrate(into: store, policy: .preferRemoteAdditive)

        try await remoteWrite(coordinator, deletions: [id])
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[id] == nil)
    }

    @Test("an additive re-hydration that left an absence undecided does not anchor past it")
    func anUndecidedRehydrateDoesNotAnchor() async throws {
        let container = try makeNotesContainer()
        let coordinator = try makeNotesCoordinator(container: container, debounce: .seconds(30))
        let (kept, gone) = (UUID(), UUID())
        try await remoteWrite(
            coordinator,
            writes: [Note(id: kept, title: "kept", pinned: false), Note(id: gone, title: "gone", pinned: false)])
        let store = makeNotesStore(coordinator)
        await coordinator.hydrate(into: store)

        // Deleted elsewhere just before the rebuild, and never merged. The
        // additive read may not conclude anything from its absence — so it must
        // not anchor past the tombstone either, or nothing ever will.
        try await remoteWrite(coordinator, deletions: [gone])
        coordinator.handle.db = EntityDB(modelContainer: container)
        await coordinator.rehydrate(into: store, policy: .preferRemoteAdditive)
        #expect(store.notes[gone] != nil, "the premise: an additive read removes nothing")

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[gone] == nil)
        #expect(store.notes[kept] != nil)
    }

    @Test("a preferInMemory re-hydration that left an absence undecided does not anchor past it")
    func preferInMemoryUndecidedAbsenceDoesNotAnchor() async throws {
        let container = try makeNotesContainer()
        let coordinator = try makeNotesCoordinator(container: container, debounce: .seconds(30))
        let kept = UUID()
        let gone = UUID()
        try await remoteWrite(
            coordinator,
            writes: [Note(id: kept, title: "kept", pinned: false), Note(id: gone, title: "gone", pinned: false)]
        )
        let store = makeNotesStore(coordinator)
        await coordinator.hydrate(into: store)

        try await remoteWrite(coordinator, deletions: [gone])
        coordinator.handle.db = EntityDB(modelContainer: container)
        await coordinator.rehydrate(into: store, policy: .preferInMemory)
        #expect(store.notes[gone] != nil)
        #expect(coordinator.handle.anchor.token == nil)

        await coordinator.mergeChanges(into: store)

        #expect(store.notes[gone] == nil)
        #expect(store.notes[kept] != nil)
    }

    @Test("an edit withheld by an editing hold is applied once the hold lifts")
    func withheldEditIsReOfferedAfterTheHoldLifts() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let held = UUID()
        let store = makeNotesStore(coordinator)

        store.send(.add(Note(id: held, title: "being edited", pinned: false)))
        await coordinator.corePlugin.flush()
        await establishWatermark(coordinator, store)

        coordinator.editing.hold(held)
        try await remoteWrite(coordinator, writes: [Note(id: held, title: "edited elsewhere", pinned: true)])

        await coordinator.mergeChanges(into: store)
        #expect(store.notes[held]?.title == "being edited")

        coordinator.editing.release(held)
        await coordinator.mergeChanges(into: store)

        #expect(store.notes[held]?.title == "edited elsewhere")
    }

    @Test("swapping the database discards the watermark, and refuses to take it back")
    func swappingTheDatabaseDiscardsTheWatermark() async throws {
        // A store with no transactions has no token to anchor to, so there has
        // to be at least one write before there is a watermark to discard.
        let (coordinator, _, _) = try await makeAnchoredNote(title: "anything")
        let stale = coordinator.handle.anchor
        let token = try #require(stale.token)

        coordinator.handle.db = EntityDB(modelContainer: try makeNotesContainer())

        #expect(
            coordinator.handle.anchor.token == nil,
            "a token means nothing to a store that didn't issue it, and a stale one reads as 'nothing changed'"
        )
        // A tick suspended across the swap, arriving with the old store's answer.
        let reinstalled = coordinator.handle.installAnchor(
            watermark: token, carryOver: nil, ifGeneration: stale.generation, ifRevision: stale.revision)
        #expect(reinstalled == false)
        #expect(coordinator.handle.anchor.token == nil)
    }

    @Test("a suspended operation cannot rewind the watermark")
    func olderOperationDoesNotRewind() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        let store = makeNotesStore(coordinator)

        store.send(.add(Note(id: UUID(), title: "one", pinned: false)))
        await coordinator.corePlugin.flush()
        await establishWatermark(coordinator, store)
        let stale = coordinator.handle.anchor
        let first = try #require(stale.token)

        store.send(.add(Note(id: UUID(), title: "two", pinned: false)))
        await coordinator.corePlugin.flush()
        await coordinator.mergeChanges(into: store)
        let second = try #require(coordinator.handle.anchor.token)
        let later = try await coordinator.database.transactions(since: first)
        #expect(later.last?.token == second, "the second tick consumed a later window")
        #expect(second != first)

        // The slower of two overlapping ticks, arriving late with its older answer.
        #expect(
            coordinator.handle.installAnchor(
                watermark: first, carryOver: nil, ifGeneration: stale.generation, ifRevision: stale.revision) == false)
        #expect(coordinator.handle.anchor.token == second)
    }

    @Test("an accounting revision protects debt even when the token is unchanged", arguments: [false, true])
    func staleAccountingCannotSettleNewerDebt(includeToken: Bool) async throws {
        let (coordinator, _, id) = try await makeAnchoredNote()
        let handle = coordinator.handle
        let stale = handle.anchor
        var debt = AttributedIDs()
        debt.insert(changed: [id], for: "NoteModel")
        #expect(
            handle.installAnchor(
                watermark: nil, carryOver: debt, ifGeneration: stale.generation, ifRevision: stale.revision))
        let token = includeToken ? stale.token : nil
        #expect(
            !handle.installAnchor(
                watermark: token, carryOver: AttributedIDs(), ifGeneration: stale.generation,
                ifRevision: stale.revision))
        #expect(handle.anchor.carryOver.reading(for: "NoteModel") == [id])
        #expect(handle.anchor.token == stale.token)

        let current = handle.anchor
        #expect(
            handle.installAnchor(
                watermark: token, carryOver: AttributedIDs(), ifGeneration: current.generation,
                ifRevision: current.revision))
        #expect(handle.anchor.carryOver.isEmpty)
        #expect(handle.anchor.token == stale.token)
    }

    // MARK: - Pruning

    @Test("hydration prunes transactions older than the retention window")
    func hydrationPrunesOldHistory() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        // A negative window puts the cutoff in the future, so everything already
        // recorded counts as expired. Transactions can't be backdated, and this
        // is the automatic path — the point is that nobody had to call anything.
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), historyRetention: .seconds(-60),
            onDiagnostic: onDiagnostic)
        let store = makeNotesStore(coordinator)

        // Two transactions: the older one is prunable, the newer one is what
        // hydration anchors on, and is kept whatever its age.
        try seedNotes(container, [Note(id: UUID(), title: "old news", pinned: false)])
        try seedNotes(container, [Note(id: UUID(), title: "newer news", pinned: false)])
        #expect(
            try await coordinator.database.historyTransactionCount() == 2,
            "there must be something to prune, or the test proves nothing")

        await coordinator.hydrate(into: store)
        // Pruning is detached so it can't sit on the launch path, so this waits
        // for it rather than assuming it already ran.
        try await poll(until: { log.contains(.historyPruned) })

        #expect(try await coordinator.database.historyTransactionCount() == 1)
        #expect(log.contains(.historyPruned))
    }

    @Test("the documented launch hydrate prunes too")
    func theLaunchHydratePrunes() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), historyRetention: .seconds(-60),
            onDiagnostic: onDiagnostic)
        try seedNotes(container, [Note(id: UUID(), title: "old news", pinned: false)])
        try seedNotes(container, [Note(id: UUID(), title: "newer news", pinned: false)])

        // Hydrating a plain value before the store exists is what both guides
        // show, so it is the launch path nearly every app takes.
        var initial = NotesState()
        await coordinator.hydrate(into: &initial)
        try await poll(until: { log.contains(.historyPruned) })

        #expect(log.contains(.historyPruned), "retention was inert for every app following the guides")
        #expect(try await coordinator.database.historyTransactionCount() == 1, "all but the anchor")
    }

    @Test("pruning a quiet store keeps the anchor, so the first tick still narrows")
    func pruningKeepsTheAnchorsTransaction() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        // Every transaction is older than the retention window: a store nobody
        // has written to for longer than that.
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), historyRetention: .seconds(-60),
            onDiagnostic: onDiagnostic)
        let id = UUID()
        try seedNotes(container, [Note(id: id, title: "the only one", pinned: false)])
        var initial = NotesState()
        await coordinator.hydrate(into: &initial)
        try await poll(until: { log.contains(.historyPruned) })
        let store = makeNotesStore(coordinator, initialState: initial)
        log.clear()

        try await EntityDB(modelContainer: container).delete(id: id, as: NoteModel.self)
        await coordinator.mergeChanges(into: store)

        #expect(!log.contains(.historyUnavailable), "\(log.fallbackReasons)")
        #expect(store.notes[id] == nil, "the prune expired the anchor, and the fallback kept the last row")
    }

    @Test("history is pruned once per session, not on every hydration")
    func pruningRunsOncePerSession() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), historyRetention: .seconds(-60),
            onDiagnostic: onDiagnostic)
        let store = makeNotesStore(coordinator)

        try seedNotes(container, [Note(id: UUID(), title: "old news", pinned: false)])
        try seedNotes(container, [Note(id: UUID(), title: "the anchor", pinned: false)])
        await coordinator.hydrate(into: store)
        try await poll(until: { log.contains(.historyPruned) })
        #expect(log.contains(.historyPruned), "the premise: the first hydration pruned")
        log.clear()

        try seedNotes(container, [Note(id: UUID(), title: "newer", pinned: false)])
        await coordinator.hydrate(into: store)
        // A negative assertion, so it has to wait rather than poll: give the
        // detached prune every chance to fire before concluding it didn't.
        try await Task.sleep(for: .milliseconds(120))

        #expect(!log.contains(.historyPruned))
        #expect(try await coordinator.database.historyTransactionCount() > 0)
    }

    @Test("pruning keeps transactions newer than the cutoff")
    func pruningKeepsRecentHistory() async throws {
        let container = try makeNotesContainer()
        let coordinator = try makeNotesCoordinator(container: container, debounce: .seconds(30))

        try seedNotes(container, [Note(id: UUID(), title: "recent", pinned: false)])
        let before = try await coordinator.database.historyTransactionCount()

        let removed = await coordinator.pruneHistory(before: Date(timeIntervalSinceNow: -60))

        #expect(removed == 0)
        #expect(try await coordinator.database.historyTransactionCount() == before)
    }

    @Test("a tick never prunes on its own")
    func aTickNeverPrunes() async throws {
        let container = try makeNotesContainer()
        let (log, onDiagnostic) = diagnosticLog()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), onDiagnostic: onDiagnostic)
        let store = makeNotesStore(coordinator)

        try seedNotes(container, [Note(id: UUID(), title: "recent", pinned: false)])
        await establishWatermark(coordinator, store)
        let before = try await coordinator.database.historyTransactionCount()

        try await remoteWrite(coordinator, writes: [Note(id: UUID(), title: "newer", pinned: false)])
        await coordinator.mergeChanges(into: store)

        #expect(try await coordinator.database.historyTransactionCount() >= before)
        #expect(!log.contains(.historyPruned), "pruning belongs to launch, not to the tick")
    }

    @Test("opting out of retention leaves history alone")
    func retentionCanBeDisabled() async throws {
        let container = try makeNotesContainer()
        let coordinator = try makeNotesCoordinator(
            container: container, debounce: .seconds(30), historyRetention: nil)
        let store = makeNotesStore(coordinator)

        try seedNotes(container, [Note(id: UUID(), title: "kept forever", pinned: false)])
        await coordinator.hydrate(into: store)

        #expect(try await coordinator.database.historyTransactionCount() > 0)
    }

    @Test("a local store is not mistaken for a CloudKit-mirrored one")
    func localStoresArePrunable() async throws {
        let coordinator = try makeNotesCoordinator(debounce: .seconds(30))
        #expect(
            await coordinator.database.isCloudKitBacked == false,
            "a false positive here would silently disable pruning for every local app")
    }
}

extension EntityDB {
    /// How many transactions retained history currently holds.
    fileprivate func historyTransactionCount() throws -> Int {
        try transactions(since: nil).count
    }
}
