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
public final class FeatureFlagsPlugin<RootState, RootAction>: SwiduxPlugin {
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
        fetchTimeout: Duration = .seconds(30)
    ) {
        self.stateKeyPath = state
        self.toRootAction = toRootAction
        self.extractAction = extractAction
        self.service = service
        self.deviceIDKeyPath = deviceIDKeyPath
        self.userIDKeyPath = userIDKeyPath
        self.refreshPolicy = refreshPolicy
        self.configWriter = ConfigWriter(keyValueStore)
        self.onExposure = onExposure
        self.fetchTimeout = fetchTimeout
    }

    /// Where the service fetches from, for the failure log. Known only for an
    /// ``HTTPFeatureFlagsService``; any other service is logged without one.
    var endpoint: URL? { (service as? HTTPFeatureFlagsService)?.url }

    /// Routes feature-flags actions and returns effects for service fetches,
    /// cache writes, and exposure callbacks.
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        guard let local = extractAction(action) else { return nil }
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
                    await send(lift(.refreshFailed(String(describing: error))))
                }
            }

        case .refreshSucceeded(let config, let fetchedAt):
            let isRedundant = state.lastFetchedAt != nil && state.config == config
            state.config = config
            state.lastFetchedAt = fetchedAt
            state.lastFetchError = nil
            state.isFetching = false
            guard !isRedundant else { return nil }
            guard config.hasOnlyFiniteDoubles else {
                logger.error("Refusing to persist feature-flags config containing a non-finite Double.")
                return nil
            }
            let writer = self.configWriter
            writer.stage(config)
            return Effect { _ in
                writer.flush()
            }

        case .refreshFailed(let message):
            state.lastFetchError = message
            state.isFetching = false
            return nil

        case .setLocalOverride(let key, let value):
            state.localOverrides[key] = value
            return nil

        case .clearLocalOverride(let key):
            state.localOverrides.removeValue(forKey: key)
            return nil

        case .clearAllLocalOverrides:
            state.localOverrides.removeAll()
            return nil

        case .recordExposure(let key):
            let bucketingID = state.defaultBucketingID
            return fireExposure(
                key: key,
                bucketingID: bucketingID,
                value: evaluateUntyped(state: state, key: key),
                in: &state
            )

        case .recordFlagExposure(let exposure):
            let bucketingID = exposure.bucketingID ?? state.defaultBucketingID
            let value = exposure.evaluate(state.config, state.localOverrides, bucketingID)
            return fireExposure(key: exposure.key, bucketingID: bucketingID, value: value, in: &state)
        }
    }

    /// Flushes any pending feature-flags config persistence to the key-value store.
    public func flush() async {
        let writer = self.configWriter
        await Task.detached {
            writer.flush()
        }.value
    }

    /// Fires `onExposure` unless `value` is `nil` (the read rendered its
    /// default) or this `(bucketingID, key, value)` already reported this
    /// session. Deduping per bucketing identity and rendered value ensures
    /// sign-in or account switching records an exposure for the new identity
    /// even when it lands in the same arm, while alternating between already-
    /// exposed identities does not re-fire.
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
        return Effect { _ in
            callback?(key, value)
        }
    }

    /// Resolves the value to record for the deprecated key-only exposure.
    /// Returns `nil` if the flag isn't present in the config.
    ///
    /// Without the flag's type this can't follow the read path: it records
    /// any local override verbatim and a remote variant whether or not the
    /// app can parse it, and it buckets by the default identity only.
    /// ``FeatureFlagsAction/recordFlagExposure(_:)`` has none of these gaps.
    private func evaluateUntyped(state: FeatureFlagsState, key: String) -> FlagValue? {
        if let override = state.localOverrides[key] { return override }
        guard let definition = state.config.flags[key] else { return nil }
        switch definition {
        case .boolean(let rollout):
            let bucket = Bucketing.bucket(id: state.defaultBucketingID, flagKey: key)
            return .bool(Bucketing.isInRollout(bucket: bucket, rollout: rollout))
        case .variant(let variants):
            // Decoded configs guarantee non-empty variants, but a config can
            // also be constructed programmatically — never index with -1.
            guard !variants.isEmpty else { return nil }
            let bucket = Bucketing.bucket(id: state.defaultBucketingID, flagKey: key)
            let index = Bucketing.variantIndex(bucket: bucket, variantWeights: variants.lazy.map { $0.weight })
            return .string(variants[index].value)
        case .value(let value):
            return value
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
        let (outcomes, outcome) = AsyncStream<Result<FeatureFlagsConfig, any Error>>.makeStream()
        let fetch = Task {
            do {
                outcome.yield(.success(try await service.fetch()))
            } catch {
                outcome.yield(.failure(error))
            }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            outcome.yield(.failure(FetchTimedOut(timeout: timeout)))
        }
        defer {
            fetch.cancel()
            timer.cancel()
            outcome.finish()
        }
        var first = outcomes.makeAsyncIterator()
        guard let result = await first.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return try result.get()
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
private final class ConfigWriter: Sendable {
    private let store: any KeyValueStore
    private let latest = Mutex<FeatureFlagsConfig?>(nil)
    private let writing = Mutex(())

    init(_ store: any KeyValueStore) {
        self.store = store
    }

    func stage(_ config: FeatureFlagsConfig) {
        latest.withLock { $0 = config }
    }

    func flush() {
        writing.withLock { _ in
            guard let config = latest.withLock({ $0.take() }) else { return }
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
