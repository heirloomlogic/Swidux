//
//  FeatureFlagsPlugin.swift
//  SwiduxFeatureFlags
//

import Foundation
import Swidux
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

    let stateKeyPath: WritableKeyPath<RootState, FeatureFlagsState>
    private let toRootAction: @Sendable (FeatureFlagsAction) -> RootAction
    private let extractAction: @Sendable (RootAction) -> FeatureFlagsAction?
    private let service: any FeatureFlagsService
    private let deviceIDKeyPath: KeyPath<RootState, String>
    private let userIDKeyPath: KeyPath<RootState, String?>?
    private let refreshPolicy: RefreshPolicy
    private let configWriter: ConfigWriter
    private let onExposure: (@Sendable (String, FlagValue) -> Void)?
    private let onExposureAction: (@Sendable (String, FlagValue) -> RootAction?)?
    private let fetchTimeout: Duration
    private var exposedByIdentity: Set<ExposureKey> = []
    /// Logs failed refreshes. Internal so a test can read what it logged.
    let failureLog = FetchFailureLog(channel: "Feature flags", category: "featureflags")

    /// Creates the plugin and wires it into the host's root state and action types.
    ///
    /// Bundled fallback configs and the bucketing device ID are consumed by
    /// ``FeatureFlagsState/hydrated(from:deviceID:defaultConfig:)`` at host
    /// wiring time, not by the plugin.
    ///
    /// `deviceIDKeyPath` points at the app-owned, stable per-install identity
    /// used for bucketing when no `userIDKeyPath` resolves. Back it with a
    /// Keychain-minted value (see `KeyValueStore.deviceIdentity()`) so it
    /// survives reinstall.
    ///
    /// `fetchTimeout` bounds each `.refresh`: a `service.fetch()` still
    /// running after it is cancelled and reported as `.refreshFailed`, so a
    /// service that never returns can't hold `isFetching` for the session.
    /// Keep it above the service's own timeout (``HTTPFeatureFlagsService``
    /// defaults to 10 seconds) so the service's error is the one reported.
    ///
    /// Pass `onExposureAction` to map each newly recorded exposure into an
    /// optional `RootAction` dispatched back through the `Store` (for example
    /// `.analytics(.track(...))`). Routing through the store eliminates the
    /// initialization cycle between `FeatureFlagsPlugin` and `Store`, and
    /// ensures exposures pass through `AnalyticsPlugin`'s opt-out consent gate,
    /// auto-identify ordering, and screen enrichment instead of calling an
    /// `AnalyticsService` directly.
    public init(
        state: WritableKeyPath<RootState, FeatureFlagsState>,
        action toRootAction: @escaping @Sendable (FeatureFlagsAction) -> RootAction,
        extractAction: @escaping @Sendable (RootAction) -> FeatureFlagsAction?,
        service: any FeatureFlagsService,
        deviceIDKeyPath: KeyPath<RootState, String>,
        userIDKeyPath: KeyPath<RootState, String?>? = nil,
        refreshPolicy: RefreshPolicy = .automatic,
        keyValueStore: any KeyValueStore,
        onExposure: (@Sendable (String, FlagValue) -> Void)? = nil,
        fetchTimeout: Duration = .seconds(30),
        onExposureAction: (@Sendable (String, FlagValue) -> RootAction?)? = nil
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
            endpoint: (service as? HTTPFeatureFlagsService)?.url
        )
        self.onExposure = onExposure
        self.fetchTimeout = fetchTimeout
        self.onExposureAction = onExposureAction
    }

    /// Where the service fetches from, for the failure log. Known only for an
    /// ``HTTPFeatureFlagsService``; any other service is logged without one.
    var endpoint: URL? { (service as? HTTPFeatureFlagsService)?.url }

    /// Routes feature-flags actions and returns effects for service fetches,
    /// cache writes, and exposure callbacks.
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        guard let local = extractAction(action) else { return nil }
        syncIdentity(into: &state)
        return reduceLocal(state: &state[keyPath: stateKeyPath], action: local)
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
        sync(deviceIDKeyPath, into: \.resolvedDeviceID, of: &state)
        if let userIDKeyPath {
            sync(userIDKeyPath, into: \.resolvedUserID, of: &state)
        }
    }

    /// Copies a host-state value into the flags slice, writing only on change so
    /// `@Observable` doesn't fire a spurious notification when it's unchanged.
    private func sync<Value: Equatable>(
        _ source: KeyPath<RootState, Value>,
        into target: WritableKeyPath<FeatureFlagsState, Value>,
        of state: inout RootState
    ) {
        let resolved = state[keyPath: source]
        if state[keyPath: stateKeyPath][keyPath: target] != resolved {
            state[keyPath: stateKeyPath][keyPath: target] = resolved
        }
    }

    private func reduceLocal(
        state: inout FeatureFlagsState,
        action: FeatureFlagsAction
    ) -> Effect<RootAction>? {
        switch action {
        case .refresh:
            if state.isFetching || shouldDebounce(state: state) { return nil }
            state.isFetching = true
            let service = self.service
            let lift = self.toRootAction
            let timeout = self.fetchTimeout
            let failureLog = self.failureLog
            let endpoint = self.endpoint
            return Effect { send in
                do {
                    let config = try await Self.fetch(from: service, timeout: timeout)
                    failureLog.succeeded()
                    await send(lift(.refreshSucceeded(config, fetchedAt: Date())))
                } catch {
                    failureLog.failed(error, endpoint: endpoint)
                    // Deliberately unfiltered, cancellation included:
                    // `isFetching` is cleared by `.refreshSucceeded` or
                    // `.refreshFailed` and by nothing else, so an effect torn
                    // down mid-flight — `Store.cancelEffects()` on scene
                    // teardown is the ordinary way — has to land here or the
                    // flag stays latched for the session. Dispatching from a
                    // cancelled effect works; `StoreEffectLifecycleTests` pins
                    // that, because this depends on it.
                    await send(lift(.refreshFailed(FetchFailureLog.summary(of: error))))
                }
            }

        case .refreshSucceeded(let config, let fetchedAt):
            let isRedundant = state.lastFetchedAt != nil && state.config == config
            state.config = config
            state.lastFetchedAt = fetchedAt
            state.lastFetchError = nil
            state.isFetching = false
            guard !isRedundant else { return nil }
            guard config.version == 1 else {
                logger.error(
                    "Refusing to persist feature-flags config with unsupported version \(config.version)."
                )
                return nil
            }
            guard config.hasOnlyFiniteDoubles else {
                logger.error("Refusing to persist feature-flags config containing a non-finite Double.")
                return nil
            }
            let writer = self.configWriter
            writer.stage(config)
            return Effect { _ in
                await writer.flush()
            }

        case .refreshFailed(let message):
            state.lastFetchError = message
            state.isFetching = false
            return nil

        case .setLocalOverride(let key, let value):
            guard value.isFinite else {
                logger.warning("Refusing non-finite Double override for flag '\(key, privacy: .public)'.")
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
            return fireExposure(key: exposure.key, bucketingID: bucketingID, value: value, in: &state)
        }
    }

    /// Flushes any pending feature-flags config persistence to the key-value store.
    public func flush() async {
        await configWriter.flush()
    }

    /// Fires `onExposure` and `onExposureAction` unless `value` is `nil` (the
    /// read rendered its default) or this `(bucketingID, key, value)` already
    /// reported this session. Deduping per bucketing identity and rendered
    /// value ensures sign-in or account switching records an exposure for the new
    /// identity even when it lands in the same arm, while alternating between
    /// already-exposed identities does not re-fire.
    private func fireExposure(
        key: String,
        bucketingID: String,
        value: FlagValue?,
        in state: inout FeatureFlagsState
    ) -> Effect<RootAction>? {
        guard let value,
            exposedByIdentity.insert(
                ExposureKey(bucketingID: bucketingID, key: key, value: value)
            ).inserted
        else {
            return nil
        }
        state.exposedValues[key, default: []].insert(value)
        let callback = self.onExposure
        let actionBuilder = self.onExposureAction
        guard callback != nil || actionBuilder != nil else { return nil }
        return Effect { send in
            callback?(key, value)
            if let actionBuilder {
                try Task.checkCancellation()
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    if let action = actionBuilder(key, value) {
                        send(action)
                    }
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
            return try await service.fetch()
        }
        let clampedTimeout = min(timeout, .seconds(31_536_000))
        let (outcomes, outcome) = AsyncStream<Result<FeatureFlagsConfig, any Error>>.makeStream()
        let fetch = Task {
            do {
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
        let elapsed = Date().timeIntervalSince(lastFetched)
        return elapsed >= 0 && elapsed < minInterval
    }
}

private struct ExposureKey: Hashable {
    let bucketingID: String
    let key: String
    let value: FlagValue
}

/// Serializes config persistence so concurrent `.refreshSucceeded` writes
/// cannot reorder and overwrite newer config with an older one.
private actor ConfigWriter {
    private let store: any KeyValueStore
    private let endpointDigest: String?
    private let latest = Mutex<FeatureFlagsConfig?>(nil)

    init(_ store: any KeyValueStore, endpoint: URL?) {
        self.store = store
        self.endpointDigest = endpoint.map(FeatureFlagsState.endpointDigest(for:))
    }

    nonisolated func stage(_ config: FeatureFlagsConfig) {
        latest.withLock { $0 = config }
    }

    func flush() {
        guard let config = latest.withLock({ $0.take() }) else { return }
        if let endpointDigest {
            let envelope = CachedFeatureFlagsConfig(endpointDigest: endpointDigest, config: config)
            _ = store.setValue(envelope, for: .featureFlagsConfigV2)
        } else {
            _ = store.setValue(config, for: .featureFlagsConfig)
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
