//
//  SyncCoordinator.swift
//  SwiduxCloudKitSync
//
//  Owns the runtime sync toggle. SwiftData fixes `cloudKitDatabase` at container
//  creation, so toggling rebuilds the container and swaps the active database
//  behind the `PersistenceCoordinator`'s `DatabaseHandle` — never moving local
//  rows (both modes share the same store URL).
//

import Foundation
import Swidux
import SwiduxPersistence
import SwiftData
import os

/// Drives opt-in/opt-out iCloud sync at runtime on top of a
/// ``/SwiduxPersistence/PersistenceCoordinator``.
@MainActor
public final class SyncCoordinator<State, Action> {
    /// Builds the `ModelContainer` for a given sync mode. The default routes
    /// through `CloudContainerFactory`; inject a custom builder for app-group
    /// stores, migration options, or tests.
    public typealias ContainerBuilder = (SyncMode) throws -> ModelContainer

    private let persistence: PersistenceCoordinator<State, Action>
    private let preflight: SyncPreflightService
    private let keyValue: any KeyValueStore
    private let makeContainer: ContainerBuilder
    private let logger: Logger
    private var toggleRevision: UInt64 = 0

    /// The user's currently-chosen mode (persisted).
    public private(set) var mode: SyncMode

    /// Creates a coordinator over an existing ``/SwiduxPersistence/PersistenceCoordinator``.
    ///
    /// - Parameters:
    ///   - persistence: The coordinator whose database is swapped on toggle.
    ///   - models: The generated `{Type}Model` types for the schema.
    ///   - mode: The mode resolved at launch (see `resolveDesiredSyncMode`).
    ///   - preflight: iCloud availability probe.
    ///   - keyValue: Store for persisting the user's sync choice.
    ///   - storeURL: Shared on-disk store URL for both modes. Only needed when
    ///     the running container isn't a single on-disk store; otherwise its
    ///     URL is used, and a different one here is a programmer error.
    ///   - cloudKitContainerID: Explicit CloudKit container id, or `nil` for `.automatic`.
    ///   - makeContainer: Custom container builder. Defaults to `CloudContainerFactory`.
    ///   - logger: Logger for rebuild failures.
    public init(
        persistence: PersistenceCoordinator<State, Action>,
        models: [any PersistentModel.Type],
        mode: SyncMode,
        preflight: SyncPreflightService,
        keyValue: any KeyValueStore,
        storeURL: URL? = nil,
        cloudKitContainerID: String? = nil,
        makeContainer: ContainerBuilder? = nil,
        logger: Logger = Logger(subsystem: "swidux", category: "sync")
    ) {
        self.persistence = persistence
        self.mode = mode
        self.preflight = preflight
        self.keyValue = keyValue
        // Toggling keeps every row only because both modes open one file, so
        // the rebuild follows the store the app is running on rather than
        // trusting a second copy of its URL. A mismatch would fork the store:
        // everything written after the toggle would be gone next launch.
        let runningStore = Self.onDiskStoreURL(of: persistence.handle.db.modelContainer)
        if let storeURL, let runningStore,
            DatabaseHandle.canonicalFileURL(storeURL) != DatabaseHandle.canonicalFileURL(runningStore)
        {
            logger.fault("storeURL doesn't match the running store; rebuilding over the running store instead.")
            assertionFailure("SwiduxCloudKitSync: storeURL \(storeURL) is not the running store \(runningStore).")
        }
        let rebuildURL = runningStore ?? storeURL
        self.makeContainer =
            makeContainer
            ?? { mode in
                try CloudContainerFactory.makeContainer(
                    models: models, mode: mode, url: rebuildURL, cloudKitContainerID: cloudKitContainerID)
            }
        self.logger = logger
    }

    /// The file behind `container`, when it is exactly one on-disk store.
    private static func onDiskStoreURL(of container: ModelContainer) -> URL? {
        guard container.configurations.count == 1, let only = container.configurations.first,
            !only.isStoredInMemoryOnly
        else { return nil }
        return only.url
    }

    /// Resolves the current runtime status without changing anything.
    public func currentStatus() async -> SyncStatus {
        while true {
            let revision = toggleRevision
            let desired = mode
            let status = await preflight.resolve(desired: desired)
            if revision == toggleRevision, desired == mode { return status }
        }
    }

    /// The outcome of everything the toggle does before any state is touched.
    private enum TogglePreparation {
        case rebuildFailed
        case superseded
        case ready(SyncStatus, revision: UInt64, rebuiltGeneration: Int?)
    }

    /// Flush, preflight, container rebuild, preference write — the whole
    /// toggle except the re-hydration. Holds no state across its `await`s.
    private func prepareToggle(_ enabled: Bool) async -> TogglePreparation {
        toggleRevision &+= 1
        let revision = toggleRevision
        let target: SyncMode = enabled ? .iCloud : .localOnly

        // 1. Drain the debounce window so no buffered write is lost on rebuild.
        await persistence.corePlugin.flush()
        guard revision == toggleRevision else { return .superseded }

        // 2. Resolve availability for the requested mode. An opt-out consults no
        //    probe, so it never waits on a CloudKit round trip with the mirrored
        //    container still live.
        let status = await preflight.resolve(desired: target)
        guard revision == toggleRevision else { return .superseded }

        // Only a definitive signal gets here — the process's own entitlements,
        // or CloudKit rejecting them — never a user's device settings.
        if status == .misconfiguredNoEntitlement {
            logger.error("iCloud sync requested but the app is not entitled; staying local-only.")
            guard mode != .localOnly else {
                return .ready(.misconfiguredNoEntitlement, revision: revision, rebuiltGeneration: nil)
            }
            await persistence.corePlugin.flush()
            guard revision == toggleRevision else { return .superseded }
            guard let rebuiltGeneration = rebuildDatabase(mode: .localOnly) else {
                return .rebuildFailed
            }
            mode = .localOnly
            return .ready(.misconfiguredNoEntitlement, revision: revision, rebuiltGeneration: rebuiltGeneration)
        }

        // 3. Flush again after preflight so writes made while preflight was in
        //    flight reach the outgoing store before opening the new container.
        await persistence.corePlugin.flush()
        guard revision == toggleRevision else { return .superseded }

        // 4. Attach the mirror for `.iCloud` — the same container launch builds
        //    from the same preference. A mirrored container tolerates a missing
        //    account and starts syncing on sign-in; a local fallback would stay
        //    local until relaunch while `currentStatus()` reported `.syncing`.
        guard let rebuiltGeneration = rebuildDatabase(mode: target) else {
            // The old database stays active. Don't persist the choice or
            // report the preflight status — the toggle did not take effect.
            return .rebuildFailed
        }

        // 5. Persist the user's choice for next launch.
        if !keyValue.setValue(target, for: .syncMode) {
            logger.warning(
                "Failed to persist sync mode \(String(describing: target), privacy: .public) to KeyValueStore."
            )
        }
        mode = target

        return .ready(enabled ? status : .localOnlyByChoice, revision: revision, rebuiltGeneration: rebuiltGeneration)
    }

    /// Swaps the active database to a freshly built container.
    ///
    /// Returns the new database generation, or `nil` (leaving the previous
    /// database active) when the container cannot be built.
    private func rebuildDatabase(mode: SyncMode) -> Int? {
        do {
            persistence.handle.db = EntityDB(modelContainer: try makeContainer(mode))
            let generation = persistence.handle.currentGeneration
            persistence.pendingRebuildAdditiveGeneration = generation
            return generation
        } catch {
            logger.error(
                "Failed to rebuild \(String(describing: mode)) container: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }
}

extension SyncCoordinator where State: SwiduxObservable {
    /// Turns iCloud sync on or off.
    ///
    /// Flushes pending writes, rebuilds the container — CloudKit-mirrored for
    /// `true` unless the build isn't entitled, so a signed-out user starts
    /// syncing on sign-in without another toggle — swaps the active database,
    /// persists the preference, and re-hydrates via `merge` (never replace).
    /// Returns the resolved ``/SwiduxPersistence/SyncStatus``.
    ///
    /// The flush, preflight, and rebuild all complete before any state is
    /// packed, so an edit made while the toggle is in flight survives it.
    /// A newer toggle supersedes an older request still awaiting I/O. A
    /// superseded call returns the current status without restoring its choice.
    ///
    /// Record the result with a normal dispatch afterwards — nothing can
    /// interleave on the main actor in between:
    ///
    /// ```swift
    /// let status = await sync.setSyncEnabled(isOn, into: store)
    /// store.send(.syncSettingsChanged(mode: sync.mode, status: status))
    /// ```
    @discardableResult
    public func setSyncEnabled(_ enabled: Bool, into store: Store<State, Action>) async -> SyncStatus {
        let status: SyncStatus
        let revision: UInt64
        let rebuiltGeneration: Int?
        switch await prepareToggle(enabled) {
        case .rebuildFailed:
            return .unavailableRebuildFailed
        case .superseded:
            return await currentStatus()
        case .ready(let preparedStatus, let preparedRevision, let preparedGeneration):
            status = preparedStatus
            revision = preparedRevision
            rebuiltGeneration = preparedGeneration
        }

        guard let rebuiltGeneration else { return status }
        defer {
            if persistence.pendingRebuildAdditiveGeneration == rebuiltGeneration {
                persistence.pendingRebuildAdditiveGeneration = nil
            }
        }

        // Absorb anything the rebuilt store has without clobbering live edits.
        //
        // Additive: this is a *different* container, so a row's absence from it
        // says nothing about whether the user deleted it. Without the override,
        // toggling sync would wipe every entity the new store hasn't got yet.
        await persistence.rehydrate(into: store, policy: .preferRemoteAdditive)
        guard revision == toggleRevision else { return await currentStatus() }
        return status
    }
}
