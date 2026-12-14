//
//  FeatureFlagsPlugin.swift
//  SwiduxFeatureFlags
//

import Dispatch
public import Foundation
public import Swidux
import Synchronization
import os

/// Logs invalid persistence attempts in the feature-flags plugin.
private let logger = Logger(subsystem: "swidux", category: "featureflags")

/// A Swidux plugin for feature flags + A/B variants + remote-tunable values.
///
/// State lives in ``FeatureFlagsState``. Reads happen via typed ``BoolFlag`` /
/// ``VariantFlag`` / ``ValueFlag`` against the store. Bucketing is a pure hash
/// of the configured identity and the flag key (see ``Bucketing``). The wire
/// format is fetched by ``FeatureFlagsService`` (default:
/// ``HTTPFeatureFlagsService``) and cached in `KeyValueStore`.
@MainActor
public final class FeatureFlagsPlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    /// Host app's root state type.
    public typealias State = RootState
    /// Host app's root action type.
    public typealias Action = RootAction

    private let stateKeyPath: WritableKeyPath<RootState, FeatureFlagsState>
    private let toRootAction: @MainActor (FeatureFlagsAction) -> RootAction
    private let extractAction: @MainActor (RootAction) -> FeatureFlagsAction?
    private let service: any FeatureFlagsService
    private let deviceIDKeyPath: KeyPath<RootState, String>
    private let userIDKeyPath: KeyPath<RootState, String?>?
    private let refreshPolicy: RefreshPolicy
    private let configWriter: ConfigWriter
    private let onExposure: (@MainActor (RootState, String, FlagValue) -> RootAction?)?
    private let fetchTimeout: Duration
    private let now: @MainActor () -> Date
    var monotonicNow: @MainActor () -> ContinuousClock.Instant = { .now }
    private var lastFetchedMonotonic: (wallDate: Date, instant: ContinuousClock.Instant)?
    private let refreshID = UUID()
    private let refreshGeneration = RefreshGeneration()
    private var exposedByIdentity: Set<ExposureKey> = []
    private var pendingExposureTokens: [UUID: ExposureDispatchToken<RootAction>] = [:]
    /// Logs failed refreshes. Internal so a test can read what it logged.
    let failureLog = FetchFailureLog(channel: "Feature flags", category: "featureflags")

    /// Creates the plugin and wires it into the host's root state and action types.
    ///
    /// Bundled fallback configs and the bucketing device ID are consumed by
    /// ``FeatureFlagsState/hydrated(from:deviceID:service:userID:defaultConfig:)``
    /// at host wiring time, not by the plugin.
    ///
    /// `deviceIDKeyPath` points at the app-owned, stable per-install identity
    /// used for bucketing when no `userIDKeyPath` resolves. Back it with a
    /// Keychain-minted value (see `KeyValueStore.deviceIdentity()`) so it
    /// survives reinstall.
    ///
    /// `fetchTimeout` bounds each `.refresh` / `.forceRefresh`: a
    /// `service.fetch()` still running after it is cancelled and reported as
    /// `.refreshFailed`, so a service that never returns can't hold
    /// `isFetching` for the session. Keep it above the service's own timeout
    /// (``HTTPFeatureFlagsService`` defaults to 10 seconds) so the service's
    /// error is the one reported. A non-positive duration disables the
    /// plugin-level timeout.
    ///
    /// Pass `onExposure` to map each newly recorded exposure (given the current
    /// root state, flag key, and rendered value) into an optional `RootAction`
    /// dispatched back through the `Store` (for example `.analytics(.track(...))`).
    /// Routing through the store eliminates the initialization cycle between
    /// `FeatureFlagsPlugin` and `Store`, and ensures exposures pass through
    /// `AnalyticsPlugin`'s opt-out consent gate, auto-identify ordering, and
    /// screen enrichment instead of calling an `AnalyticsService` directly.
    public init(
        state: WritableKeyPath<RootState, FeatureFlagsState>,
        action toRootAction: @escaping @MainActor (FeatureFlagsAction) -> RootAction,
        extractAction: @escaping @MainActor (RootAction) -> FeatureFlagsAction?,
        service: any FeatureFlagsService,
        deviceIDKeyPath: KeyPath<RootState, String>,
        keyValueStore: any KeyValueStore,
        userIDKeyPath: KeyPath<RootState, String?>? = nil,
        refreshPolicy: RefreshPolicy = .automatic,
        fetchTimeout: Duration = .seconds(30),
        onExposure: (@MainActor (RootState, String, FlagValue) -> RootAction?)? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.stateKeyPath = state
        self.toRootAction = toRootAction
        self.extractAction = extractAction
        self.service = service
        self.deviceIDKeyPath = deviceIDKeyPath
        self.userIDKeyPath = userIDKeyPath
        self.refreshPolicy = refreshPolicy
        self.configWriter = ConfigWriter(
            keyValueStore,
            cacheScope: service.cacheScope
        )
        self.fetchTimeout = fetchTimeout
        self.onExposure = onExposure
        self.now = now
    }

    /// Where the service fetches from, for the failure log. Known only for an
    /// ``HTTPFeatureFlagsService``; any other service is logged without one.
    var endpoint: URL? { (service as? HTTPFeatureFlagsService)?.url }

    /// Seeds initial bucketing identities from `deviceIDKeyPath` and
    /// `userIDKeyPath` before the store constructs its initial observer.
    public func prepare(state: inout RootState) {
        syncIdentity(into: &state)
    }

    /// Routes feature-flags actions and returns effects for service fetches,
    /// cache writes, and exposure callbacks.
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        guard let local = extractAction(action) else { return nil }
        syncIdentity(into: &state)
        let rootSnapshot = state
        return reduceLocal(
            state: &state[keyPath: stateKeyPath],
            action: local,
            rootSnapshot: rootSnapshot
        )
    }

    /// Keeps the resolved bucketing identity in sync with the host's keypaths
    /// after every dispatch, so default reads and exposure records bucket by
    /// the signed-in user when one exists (and the device ID otherwise).
    ///
    /// The device ID is seeded at hydration and is constant for the session;
    /// re-resolving it here keeps the slice authoritative if the host's value
    /// ever changes. The user ID changes on sign-in/out, so it must be tracked.
    public func afterReduce(state: inout RootState, action: RootAction) {
        syncIdentity(into: &state)
    }

    private func syncIdentity(into state: inout RootState) {
        let deviceID = FeatureFlagsState.normalizedIdentity(state[keyPath: deviceIDKeyPath]) ?? ""
        if state[keyPath: stateKeyPath].resolvedDeviceID != deviceID {
            state[keyPath: stateKeyPath].resolvedDeviceID = deviceID
        }
        if let userIDKeyPath {
            let userID = FeatureFlagsState.normalizedIdentity(state[keyPath: userIDKeyPath])
            if state[keyPath: stateKeyPath].resolvedUserID != userID {
                state[keyPath: stateKeyPath].resolvedUserID = userID
            }
        }
    }

    private func reduceLocal(
        state: inout FeatureFlagsState,
        action: FeatureFlagsAction,
        rootSnapshot: RootState
    ) -> Effect<RootAction>? {
        switch action {
        case .refresh:
            if state.isFetching || shouldDebounce(state: state) { return nil }
            return startRefresh(state: &state)

        case .forceRefresh:
            return startRefresh(state: &state)

        case .refreshSucceeded(let config, let fetchedAt):
            refreshGeneration.active &+= 1
            if !config.isValid, let errorMessage = config.validationErrorMessage() {
                logger.error("\(errorMessage, privacy: .public)")
                state.isFetching = false
                state.lastFetchError = errorMessage
                return nil
            }
            failureLog.succeeded()
            let isRedundant =
                state.lastFetchedAt != nil
                && state.config == config
                && configWriter.isPersisted(config)
            state.config = config
            state.lastFetchedAt = fetchedAt
            lastFetchedMonotonic = (wallDate: fetchedAt, instant: monotonicNow())
            state.lastFetchError = nil
            state.isFetching = false
            guard !isRedundant else { return nil }
            let writer = self.configWriter
            writer.stage(config)
            return Effect { _ in
                await writer.flush()
            }

        case .refreshFailed(let message):
            refreshGeneration.active &+= 1
            state.lastFetchError = message
            state.isFetching = false
            return nil

        case .refreshCancelled:
            refreshGeneration.active &+= 1
            state.isFetching = false
            return nil

        case .setLocalOverride(let key, let value):
            guard value.isFinite else {
                let safeKey = FeatureFlagsConfig.sanitizeDiagnostic(key)
                logger.warning(
                    "Refusing non-finite Double override for flag '\(safeKey, privacy: .public)'."
                )
                return nil
            }
            state.localOverrides[key] = value
            return nil

        case .clearLocalOverride(let key):
            state.localOverrides.removeValue(forKey: key)
            return nil

        case .clearAllLocalOverrides:
            state.localOverrides.removeAll()
            return nil

        case .recordFlagExposure(let exposure):
            let bucketingID = exposure.bucketingID ?? state.defaultBucketingID
            let value = exposure.evaluate(state.config, state.localOverrides, bucketingID)
            return fireExposure(
                rootState: rootSnapshot,
                key: exposure.key,
                bucketingID: bucketingID,
                value: value
            )

        case .resetExposures:
            rollbackPendingExposures()
            exposedByIdentity.removeAll()
            state.exposureEpoch &+= 1
            return nil
        }
    }

    private func startRefresh(state: inout FeatureFlagsState) -> Effect<RootAction> {
        state.isFetching = true
        refreshGeneration.active &+= 1
        let token = refreshGeneration.active
        let refreshGeneration = self.refreshGeneration
        let service = self.service
        let timeout = self.fetchTimeout
        let failureLog = self.failureLog
        let endpoint = self.endpoint
        let now = self.now
        return Effect<FeatureFlagsAction>.cancellable(
            id: FeatureFlagsRefreshID(id: refreshID),
            cancelInFlight: true,
            onCancel: .refreshCancelled
        ) { send in
            let guardedSend: @Sendable (FeatureFlagsAction) async -> Void = { action in
                await MainActor.run {
                    guard refreshGeneration.active == token else { return }
                    switch action {
                    case .refreshCancelled:
                        send(.refreshCancelled)
                    case .refreshSucceeded, .refreshFailed:
                        send(Task.isCancelled ? .refreshCancelled : action)
                    default:
                        guard !Task.isCancelled else { return }
                        send(action)
                    }
                }
            }
            do {
                let config = try await Self.fetch(from: service, timeout: timeout)
                if !config.isValid, let errorMessage = config.validationErrorMessage() {
                    throw InvalidFeatureFlagsConfig(message: errorMessage)
                }
                try Task.checkCancellation()
                let fetchedAt = await now()
                await guardedSend(.refreshSucceeded(config, fetchedAt: fetchedAt))
            } catch let error
                where error is CancellationError
                || (error as? URLError)?.code == .cancelled
                || Task.isCancelled
            {
                await guardedSend(.refreshCancelled)
            } catch {
                let summary = FetchFailureLog.summary(of: error)
                await MainActor.run {
                    guard refreshGeneration.active == token else { return }
                    if Task.isCancelled {
                        send(.refreshCancelled)
                    } else {
                        failureLog.failed(error, endpoint: endpoint)
                        send(.refreshFailed(summary))
                    }
                }
            }
        }
        .map(toRootAction)
    }

    /// Flushes any pending feature-flags config persistence to the key-value store.
    public func flush() async {
        await configWriter.flush()
    }

    /// Rolls back unsettled exposure-deduplication tokens synchronously and
    /// retires any active refresh token so superseded fetches cannot land after
    /// `Store.cancelEffects()`.
    public func cancel() {
        refreshGeneration.active &+= 1
        rollbackPendingExposures()
    }

    private func rollbackPendingExposures() {
        let pending = Array(pendingExposureTokens.values)
        pendingExposureTokens.removeAll()
        for token in pending {
            token.rollbackIfNeeded()
        }
    }

    /// Fires `onExposure` unless `value` is `nil` (the read rendered its default),
    /// `onExposure` is `nil`, or this `(bucketingID, key, value)` already reported
    /// this session. Deduping per bucketing identity and rendered value ensures
    /// sign-in or account switching records an exposure for the new identity even
    /// when it lands in the same arm, while alternating between already-exposed
    /// identities does not re-fire.
    private func fireExposure(
        rootState: RootState,
        key: String,
        bucketingID: String,
        value: FlagValue?
    ) -> Effect<RootAction>? {
        guard let value else { return nil }
        guard let onExposure = self.onExposure else { return nil }
        let exposureKey = ExposureKey(bucketingID: bucketingID, key: key, value: value)
        guard exposedByIdentity.insert(exposureKey).inserted else {
            return nil
        }
        let tokenID = UUID()
        let token = ExposureDispatchToken<RootAction>(
            fire: { [weak self] in
                self?.pendingExposureTokens.removeValue(forKey: tokenID)
                return onExposure(rootState, key, value)
            },
            rollback: { [weak self] in
                self?.pendingExposureTokens.removeValue(forKey: tokenID)
                self?.exposedByIdentity.remove(exposureKey)
            }
        )
        pendingExposureTokens[tokenID] = token
        return Effect { send in
            await withTaskCancellationHandler {
                guard !Task.isCancelled else {
                    await token.rollbackIfNeeded()
                    return
                }
                await MainActor.run {
                    guard !Task.isCancelled else {
                        token.rollbackIfNeeded()
                        return
                    }
                    if let action = token.fireIfNeeded() {
                        send(action)
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    token.rollbackIfNeeded()
                }
            }
        }
    }

    /// Awaits `service.fetch()` for at most `timeout`, then throws
    /// ``FetchTimedOut``. `isFetching` clears only when the effect reports a
    /// result, so an unbounded fetch — any custom service, not just the
    /// deadline-bounded HTTP one — that never returns would block every later
    /// `.refresh` for the session. The fetch runs in its own task because a
    /// child task that ignores cancellation would hold a task group open; on
    /// timeout (or cancellation of the effect) it is cancelled and its result,
    /// if one ever arrives, is dropped.
    private nonisolated static func fetch(
        from service: any FeatureFlagsService,
        timeout: Duration
    ) async throws -> FeatureFlagsConfig {
        try Task.checkCancellation()
        guard timeout > .zero else {
            let config = try await service.fetch()
            try Task.checkCancellation()
            return config
        }
        let clampedTimeout = min(timeout, .seconds(31_536_000))
        let (outcomes, outcome) = AsyncStream<Result<FeatureFlagsConfig, any Error>>.makeStream()
        let fetch = Task {
            do {
                try Task.checkCancellation()
                outcome.yield(.success(try await service.fetch()))
            } catch {
                outcome.yield(.failure(error))
            }
        }
        let timer = Task {
            try await Task.sleep(for: clampedTimeout)
            outcome.yield(.failure(FetchTimedOut(timeout: clampedTimeout)))
        }
        return try await withTaskCancellationHandler {
            defer {
                fetch.cancel()
                timer.cancel()
                outcome.finish()
            }
            var first = outcomes.makeAsyncIterator()
            guard let result = await first.next() else { throw CancellationError() }
            try Task.checkCancellation()
            return try result.get()
        } onCancel: {
            fetch.cancel()
            timer.cancel()
            outcome.finish()
        }
    }

    private func shouldDebounce(state: FeatureFlagsState) -> Bool {
        guard case .automatic(let minInterval) = refreshPolicy,
            let lastFetched = state.lastFetchedAt
        else {
            return false
        }
        // A negative elapsed means the wall clock moved backward past the last
        // fetch; refresh rather than starving fetches for the size of the skew.
        let elapsed = now().timeIntervalSince(lastFetched)
        guard elapsed >= 0 && elapsed < minInterval.timeInterval else {
            return false
        }
        if let recorded = lastFetchedMonotonic, recorded.wallDate == lastFetched {
            let monotonicElapsed = recorded.instant.duration(to: monotonicNow())
            guard monotonicElapsed >= .zero && monotonicElapsed < minInterval else {
                return false
            }
        }
        return true
    }
}

@MainActor
private final class RefreshGeneration {
    var active: UInt64 = 0
}

private struct FeatureFlagsRefreshID: Hashable, Sendable {
    let id: UUID
}

private struct InvalidFeatureFlagsConfig: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct ExposureKey: Hashable, Sendable {
    let bucketingID: String
    let key: String
    let value: FlagValue
}

@MainActor
private final class ExposureDispatchToken<RootAction: Sendable> {
    private var didSettle = false
    private let fire: @MainActor () -> RootAction?
    private let rollback: @MainActor () -> Void

    init(
        fire: @escaping @MainActor () -> RootAction?,
        rollback: @escaping @MainActor () -> Void
    ) {
        self.fire = fire
        self.rollback = rollback
    }

    func fireIfNeeded() -> RootAction? {
        guard !didSettle else { return nil }
        didSettle = true
        return fire()
    }

    func rollbackIfNeeded() {
        guard !didSettle else { return }
        didSettle = true
        rollback()
    }
}

/// Serializes config persistence off the Swift cooperative pool so concurrent
/// `.refreshSucceeded` writes drain in order and newer config is never
/// overwritten by an older write or stranded when a follow-up effect cancels.
private final class ConfigWriter: Sendable {
    private let store: any KeyValueStore
    private let cacheScope: String?
    private let queue = DispatchQueue(label: "swidux.featureflags.config-writer")
    private let state = Mutex<(staged: FeatureFlagsConfig?, lastPersisted: FeatureFlagsConfig?)>(
        (nil, nil)
    )

    init(_ store: any KeyValueStore, cacheScope: String?) {
        self.store = store
        self.cacheScope = cacheScope
    }

    func stage(_ config: FeatureFlagsConfig) {
        state.withLock { $0.staged = config }
    }

    func isPersisted(_ config: FeatureFlagsConfig) -> Bool {
        state.withLock { $0.lastPersisted == config && $0.staged == nil }
    }

    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                while let config = state.withLock({ $0.staged.take() }) {
                    let envelope = CachedFeatureFlagsConfig(cacheScope: cacheScope, config: config)
                    guard store.setValue(envelope, for: .featureFlagsConfigV3) else {
                        state.withLock {
                            if $0.staged == nil {
                                $0.staged = config
                            }
                        }
                        break
                    }
                    state.withLock { $0.lastPersisted = config }
                }
                continuation.resume()
            }
        }
    }
}

/// The plugin stopped waiting for a ``FeatureFlagsService/fetch()`` that ran
/// past its `fetchTimeout`. Surfaces as `lastFetchError`.
struct FetchTimedOut: Error, LocalizedError, CustomStringConvertible {
    let timeout: Duration
    var description: String { "Feature-flags fetch timed out after \(timeout)" }
    var errorDescription: String? { description }
}
