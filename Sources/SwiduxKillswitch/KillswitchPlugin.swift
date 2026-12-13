//
//  KillswitchPlugin.swift
//  SwiduxKillswitch
//
//  Swidux plugin for remote killswitch enforcement.
//

import Dispatch
public import Foundation
public import Swidux
import Synchronization

#if !os(watchOS) && canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A Swidux plugin that evaluates a remote killswitch configuration
/// against the current app version and blocks usage when required.
@MainActor
public final class KillswitchPlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    /// Root state type of the host app.
    public typealias State = RootState
    /// Root action type of the host app.
    public typealias Action = RootAction

    private let stateKeyPath: WritableKeyPath<RootState, KillswitchState>
    private let toRootAction: @MainActor (KillswitchAction) -> RootAction
    private let extractAction: @MainActor (RootAction) -> KillswitchAction?
    private let service: KillswitchService
    private let appVersion: @MainActor () -> String
    private let openURL: @MainActor (URL) async -> Void
    private let hasCustomURLOpener: Bool
    private let now: @MainActor () -> Date
    var monotonicNow: @MainActor () -> ContinuousClock.Instant = { .now }
    private var lastFetchedMonotonic: (wallDate: Date, instant: ContinuousClock.Instant)?
    private let fetchID = UUID()
    private let fetchGeneration = FetchGeneration()
    private let cacheWriter = CacheWriter()
    /// Logs failed network fetches. Internal so a test can read what it logged.
    let failureLog = FetchFailureLog(channel: "Killswitch", category: "killswitch")

    /// Creates a killswitch plugin wired into the host app's state and action types.
    ///
    /// - Parameters:
    ///   - state: WritableKeyPath into the root state where the plugin's
    ///     ``KillswitchState`` slice lives.
    ///   - toRootAction: Lifts a ``KillswitchAction`` into the host's root
    ///     action enum (e.g. `AppAction.killswitch`).
    ///   - extractAction: Unwraps a ``KillswitchAction`` from the host's root
    ///     action when present, returning `nil` for unrelated actions.
    ///   - service: Fetches and caches the remote killswitch config.
    ///   - appVersion: Returns a version string (`"1.2.3"`, marketing versions
    ///     such as `"2.0"`, or 4-part Apple versions tolerated) — defaults to
    ///     `Bundle.main.infoDictionary?["CFBundleShortVersionString"]`.
    ///     **Fail-open policy:** if the returned string is unparseable, evaluation
    ///     yields `.allowed`; on a fresh install if the config can't be fetched
    ///     and no cache exists, the verdict stays `.unknown` — neither blocks the
    ///     app — while a failed fetch after an earlier verdict falls back to any
    ///     valid cached config (or leaves that prior verdict unchanged when no
    ///     cache exists) so a broken config channel never newly locks users out.
    ///   - openURL: Opens the blocked verdict's update URL. Defaults to an
    ///     app-extension-safe platform opener (`UIApplication` via dynamic
    ///     lookup or `NSWorkspace`). On watchOS, `WKApplication.openSystemURL`
    ///     only handles `tel:`/`sms:`, so the default store-wired blocker hides
    ///     the Update button unless a custom `openURL` handler is provided. On
    ///     tvOS, `UIApplication.open` supports `itms-apps://` store links rather
    ///     than `https://`.
    ///   - now: Wall-clock source used for cache freshness checks and
    ///     ``KillswitchState/lastFetchedAt`` timestamps.
    public init(
        state: WritableKeyPath<RootState, KillswitchState>,
        action toRootAction: @escaping @MainActor (KillswitchAction) -> RootAction,
        extractAction: @escaping @MainActor (RootAction) -> KillswitchAction?,
        service: KillswitchService,
        appVersion: @escaping @MainActor () -> String = {
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        },
        openURL: (@MainActor (URL) async -> Void)? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.stateKeyPath = state
        self.toRootAction = toRootAction
        self.extractAction = extractAction
        self.service = service
        self.appVersion = appVersion
        self.openURL = openURL ?? Self.defaultOpenURL
        self.hasCustomURLOpener = openURL != nil
        self.now = now
    }

    private static func defaultOpenURL(_ url: URL) async {
        #if !os(watchOS) && canImport(UIKit)
        let selector = NSSelectorFromString("sharedApplication")
        guard UIApplication.responds(to: selector),
            let application = UIApplication.perform(selector)?
                .takeUnretainedValue() as? UIApplication
        else { return }
        _ = await application.open(url)
        #elseif canImport(AppKit)
        _ = NSWorkspace.shared.open(url)
        #endif
    }

    /// Seeds initial ``KillswitchState/canOpenUpdateURL`` capability into the slice.
    public func prepare(state: inout RootState) {
        syncURLOpener(into: &state)
    }

    /// Routes killswitch actions and returns effects for async work.
    public func reduce(
        state: inout RootState,
        action: RootAction
    ) -> Effect<RootAction>? {
        syncURLOpener(into: &state)
        guard let local = extractAction(action) else { return nil }
        let localEffect = reduceLocal(
            state: &state[keyPath: stateKeyPath],
            action: local
        )
        guard let localEffect else { return nil }
        return localEffect.map(toRootAction)
    }

    /// Re-synchronizes custom URL opener capability after external slice mutations.
    public func afterReduce(state: inout RootState, action: RootAction) {
        syncURLOpener(into: &state)
    }

    /// Clears active fetch generation tracking when effects are cancelled externally.
    public func cancel() {
        fetchGeneration.clear()
    }

    private func syncURLOpener(into state: inout RootState) {
        if state[keyPath: stateKeyPath].hasCustomURLOpener != hasCustomURLOpener {
            state[keyPath: stateKeyPath].hasCustomURLOpener = hasCustomURLOpener
        }
    }

    private func reduceLocal(
        state: inout KillswitchState,
        action: KillswitchAction
    ) -> Effect<KillswitchAction>? {
        switch action {
        case .fetch:
            guard !state.isFetching else { return nil }
            // A negative age means the wall clock moved backward past the
            // last fetch; treat the cache as expired rather than letting a
            // clock change pin this install to a stale verdict.
            let cacheAge = state.lastFetchedAt.map { now().timeIntervalSince($0) }
            let isMonotonicFresh: Bool
            if let recorded = lastFetchedMonotonic, recorded.wallDate == state.lastFetchedAt {
                let elapsed = recorded.instant.duration(to: monotonicNow())
                isMonotonicFresh = elapsed >= .zero && elapsed < service.cacheLifetime
            } else {
                isMonotonicFresh = true
            }
            // Expired, or fresh with nothing on disk (the write failed): go to
            // the network.
            guard let cacheAge, cacheAge >= 0, cacheAge < service.cacheLifetime.timeInterval,
                isMonotonicFresh,
                let cached = service.loadCached(), cached.version == 1
            else {
                return startNetworkFetch(state: &state)
            }
            // Read and applied here rather than by an effect's later action.
            // A read in flight isn't covered by the in-flight guard, so a
            // `.forceFetch` dispatched just after could land its newer network
            // verdict first and then be overwritten by this older one. The
            // read is one small local file. A cache-served verdict leaves
            // `lastFetchedAt` alone, as `.verdictReceived(_, fromNetwork: false)`
            // does.
            state.verdict = KillswitchVerdict.evaluate(cached, against: appVersion())
            state.lastFetchError = nil

        case .forceFetch:
            return startNetworkFetch(state: &state)

        case .verdictReceived(let verdict, let fromNetwork):
            state.verdict = verdict
            state.lastFetchError = nil
            // Only a live fetch refreshes the freshness window. A cache-served
            // verdict re-stamping `lastFetchedAt` would slide the window forever
            // and starve the network path for the rest of the session. Nor
            // does it end a fetch: the cold-launch preview lands while the
            // request is still in flight.
            if fromNetwork {
                fetchGeneration.clear()
                let fetchedAt = now()
                state.lastFetchedAt = fetchedAt
                lastFetchedMonotonic = (wallDate: fetchedAt, instant: monotonicNow())
                state.isFetching = false
            }

        case .fetchFailed(let message):
            fetchGeneration.clear()
            state.lastFetchError = message
            state.isFetching = false

        case .fetchCancelled:
            fetchGeneration.clear()
            state.isFetching = false

        case .openUpdateURL:
            let url =
                hasCustomURLOpener
                ? state.verdict.openableUpdateURL
                : state.verdict.defaultPlatformOpenableUpdateURL
            guard let url else { return nil }
            let openURL = self.openURL
            return Effect { _ in
                guard !Task.isCancelled else { return }
                await Self.openURLIfNotCancelled(openURL, url: url)
            }
        }
        return nil
    }

    private static func openURLIfNotCancelled(
        _ openURL: @MainActor (URL) async -> Void,
        url: URL
    ) async {
        guard !Task.isCancelled else { return }
        await openURL(url)
    }

    /// Marks a network fetch in flight and returns it. The fetch ends in
    /// `.verdictReceived(_, fromNetwork: true)`, `.fetchFailed`, or
    /// `.fetchCancelled`, each of which clears ``KillswitchState/isFetching``.
    private func startNetworkFetch(
        state: inout KillswitchState
    ) -> Effect<KillswitchAction> {
        state.isFetching = true
        let service = self.service
        let failureLog = self.failureLog
        let appVersion = self.appVersion()
        // Nothing has decided the verdict yet: a cold launch. If a cached
        // config exists, evaluate it synchronously right here so blocked builds
        // cannot stay usable while awaiting the network response.
        let previewedCache: Bool
        if state.verdict == .unknown, let preview = service.loadCached(), preview.version == 1 {
            state.verdict = KillswitchVerdict.evaluate(preview, against: appVersion)
            state.lastFetchError = nil
            previewedCache = true
        } else {
            previewedCache = false
        }
        let token = UUID()
        fetchGeneration.set(token)
        let fetchGeneration = self.fetchGeneration
        let cacheWriter = self.cacheWriter
        return Effect.cancellable(
            id: KillswitchFetchID(id: fetchID),
            cancelInFlight: true,
            onCancel: .fetchCancelled
        ) { send in
            await Self.fetchFromNetwork(
                service: service,
                appVersion: appVersion,
                fallsBackToCache: !previewedCache,
                failureLog: failureLog,
                fetchGeneration: fetchGeneration,
                cacheWriter: cacheWriter,
                token: token,
                send: { action in
                    guard fetchGeneration.isCurrent(token) else { return }
                    switch action {
                    case .fetchCancelled:
                        send(.fetchCancelled)
                    case .verdictReceived(_, fromNetwork: false):
                        guard !Task.isCancelled else { return }
                        send(action)
                    case .verdictReceived(_, fromNetwork: true), .fetchFailed:
                        send(Task.isCancelled ? .fetchCancelled : action)
                    case .fetch, .forceFetch, .openUpdateURL:
                        guard !Task.isCancelled else { return }
                        send(action)
                    }
                }
            )
        }
    }

    nonisolated private static func fetchFromNetwork(
        service: KillswitchService,
        appVersion: String,
        fallsBackToCache: Bool,
        failureLog: FetchFailureLog,
        fetchGeneration: FetchGeneration,
        cacheWriter: CacheWriter,
        token: UUID,
        send: @escaping Send<KillswitchAction>
    ) async {
        do {
            let config = try await boundedFetch(from: service)
            guard config.version == 1 else {
                throw UnsupportedKillswitchConfigVersion(version: config.version)
            }
            let stillActive = await MainActor.run {
                guard !Task.isCancelled, fetchGeneration.isCurrent(token) else { return false }
                failureLog.succeeded()
                return true
            }
            guard stillActive else {
                if Task.isCancelled { await send(.fetchCancelled) }
                return
            }
            guard
                await cacheWriter.save(
                    config,
                    token: token,
                    generation: fetchGeneration,
                    using: service.saveCached
                )
            else {
                if Task.isCancelled { await send(.fetchCancelled) }
                return
            }
            let verdict = KillswitchVerdict.evaluate(
                config, against: appVersion
            )
            await send(.verdictReceived(verdict, fromNetwork: true))
        } catch let error
            where error is CancellationError
            || (error as? URLError)?.code == .cancelled
            || Task.isCancelled
        {
            await send(.fetchCancelled)
        } catch {
            let fallbackVerdict: KillswitchVerdict? =
                if fallsBackToCache,
                    !Task.isCancelled,
                    fetchGeneration.isCurrent(token),
                    let cached = service.loadCached(),
                    cached.version == 1
                {
                    KillswitchVerdict.evaluate(cached, against: appVersion)
                } else {
                    nil
                }
            let summary = FetchFailureLog.summary(of: error)
            await MainActor.run {
                guard fetchGeneration.isCurrent(token) else { return }
                if Task.isCancelled {
                    send(.fetchCancelled)
                } else {
                    failureLog.failed(error, endpoint: service.endpoint)
                    if let fallbackVerdict {
                        send(.verdictReceived(fallbackVerdict, fromNetwork: false))
                    }
                    send(.fetchFailed(summary))
                }
            }
        }
    }

    /// Runs `service.fetch()` for at most `service.fetchTimeout`.
    ///
    /// Past the bound the fetch is abandoned, not awaited: a custom fetch
    /// that ignores cancellation would otherwise hold ``KillswitchState/isFetching``,
    /// and with it every later fetch, for as long as it runs. It is cancelled
    /// and left to finish on its own; its result is discarded.
    nonisolated private static func boundedFetch(
        from service: KillswitchService
    ) async throws -> KillswitchConfig {
        try Task.checkCancellation()
        guard let rawLimit = BoundedResponse.deadline(forTimeout: service.fetchTimeout.timeInterval)
        else {
            let config = try await service.fetch()
            try Task.checkCancellation()
            return config
        }
        let limit = min(rawLimit, .seconds(31_536_000))
        let (outcomes, outcome) = AsyncStream<Result<KillswitchConfig, any Error>>.makeStream()
        let work = Task {
            do {
                try Task.checkCancellation()
                outcome.yield(.success(try await service.fetch()))
            } catch {
                outcome.yield(.failure(error))
            }
        }
        let timer = Task {
            try await Task.sleep(for: limit)
            outcome.yield(.failure(URLError(.timedOut)))
        }
        return try await withTaskCancellationHandler {
            defer {
                work.cancel()
                timer.cancel()
                outcome.finish()
            }
            var first = outcomes.makeAsyncIterator()
            guard let result = await first.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            work.cancel()
            timer.cancel()
            outcome.finish()
        }
    }
}

private struct KillswitchFetchID: Hashable, Sendable {
    let id: UUID
}

private final class FetchGeneration: Sendable {
    private let active = Mutex<UUID?>(nil)

    func set(_ token: UUID) {
        active.withLock { $0 = token }
    }

    func clear() {
        active.withLock { $0 = nil }
    }

    func isCurrent(_ token: UUID) -> Bool {
        active.withLock { $0 == token }
    }
}

private final class CacheWriter: Sendable {
    private final class CancellationFlag: Sendable {
        private let cancelled = Mutex(false)
        var isCancelled: Bool { cancelled.withLock { $0 } }
        func cancel() { cancelled.withLock { $0 = true } }
    }

    private let queue = DispatchQueue(label: "swidux.killswitch.cache-writer")

    func save(
        _ config: KillswitchConfig,
        token: UUID,
        generation: FetchGeneration,
        using saveCached: @escaping @Sendable (KillswitchConfig) -> Void
    ) async -> Bool {
        guard !Task.isCancelled, generation.isCurrent(token) else { return false }
        let flag = CancellationFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !flag.isCancelled, generation.isCurrent(token) else {
                        continuation.resume(returning: false)
                        return
                    }
                    saveCached(config)
                    continuation.resume(returning: true)
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }
}

private struct UnsupportedKillswitchConfigVersion: Error, LocalizedError {
    let version: Int
    var errorDescription: String? { "Unsupported killswitch config version \(version)." }
}
