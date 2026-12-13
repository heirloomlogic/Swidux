//
//  ResilientPaywallService.swift
//  SwiduxPaywall
//

public import Foundation
public import Swidux
import Synchronization

/// `Codable` mirror of ``EntitlementSnapshot`` (which is not `Codable`) so the
/// last-known-good entitlement can be persisted through a ``/Swidux/SecureKeyValueStore``.
package struct CachedEntitlement: Codable, Sendable, Equatable {
    /// `true` when the user had an active pro subscription at the time of caching.
    package var isPro: Bool
    /// `true` when the user owned a permanent/lifetime license at the time of caching.
    package var hasPermanentLicense: Bool
    /// `true` when the active pro subscription was in a billing grace period at the time of caching.
    package var isInBillingGracePeriod: Bool
    /// Trial status at the time of caching.
    package var trial: TrialStatus
    /// When this snapshot was captured from a live read. Drives the staleness
    /// policy in ``ResilientPaywallService``.
    package var cachedAt: Date
    /// Highest clock timestamp observed while holding this cached snapshot.
    /// Defends against rolling the device clock backward across offline launches.
    package var lastSeenAt: Date?

    private enum CodingKeys: String, CodingKey {
        case isPro
        case hasPermanentLicense
        case isInBillingGracePeriod
        case trial
        case cachedAt
        case lastSeenAt
    }

    /// Creates a cached entitlement with the given status.
    ///
    /// - Parameters:
    ///   - isPro: Whether an active pro subscription was held.
    ///   - hasPermanentLicense: Whether a permanent/lifetime license was owned.
    ///   - isInBillingGracePeriod: Whether the active subscription was in a billing grace period.
    ///   - trial: Free-trial status at the time of caching.
    ///   - cachedAt: When the snapshot was captured from a live read.
    ///   - lastSeenAt: Optional high-water timestamp observed for this cache entry.
    package init(
        isPro: Bool,
        hasPermanentLicense: Bool,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        cachedAt: Date = Date(),
        lastSeenAt: Date? = nil
    ) {
        self.isPro = isPro || isInBillingGracePeriod
        self.hasPermanentLicense = hasPermanentLicense
        self.isInBillingGracePeriod = isInBillingGracePeriod
        self.trial = trial
        self.cachedAt = cachedAt
        self.lastSeenAt = lastSeenAt
    }

    /// Captures the entitlement status of `snapshot`.
    ///
    /// - Parameters:
    ///   - snapshot: The live entitlement snapshot to cache.
    ///   - cachedAt: When the snapshot was captured from a live read.
    ///   - lastSeenAt: Optional high-water timestamp observed for this cache entry.
    package init(
        _ snapshot: EntitlementSnapshot,
        cachedAt: Date = Date(),
        lastSeenAt: Date? = nil
    ) {
        self.isPro = snapshot.isPro || snapshot.isInBillingGracePeriod
        self.hasPermanentLicense = snapshot.hasPermanentLicense
        self.isInBillingGracePeriod = snapshot.isInBillingGracePeriod
        self.trial = snapshot.trial
        self.cachedAt = cachedAt
        self.lastSeenAt = lastSeenAt
    }

    /// Decodes a cached entitlement.
    ///
    /// - Parameter decoder: The decoder to read from.
    /// - Throws: `DecodingError` if required fields are missing or malformed.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedIsPro = try container.decode(Bool.self, forKey: .isPro)
        self.hasPermanentLicense = try container.decode(Bool.self, forKey: .hasPermanentLicense)
        self.isInBillingGracePeriod =
            try container.decodeIfPresent(Bool.self, forKey: .isInBillingGracePeriod) ?? false
        self.isPro = decodedIsPro || self.isInBillingGracePeriod
        self.trial = try container.decodeIfPresent(TrialStatus.self, forKey: .trial) ?? .none
        self.cachedAt = try container.decode(Date.self, forKey: .cachedAt)
        self.lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt)
    }

    /// The equivalent ``EntitlementSnapshot``, identified as a cached read.
    package var snapshot: EntitlementSnapshot {
        EntitlementSnapshot(
            isPro: isPro,
            hasPermanentLicense: hasPermanentLicense,
            isInBillingGracePeriod: isInBillingGracePeriod,
            trial: trial,
            source: .cache
        )
    }

    /// Compares entitlement fields only, ignoring `cachedAt` and `lastSeenAt` bookkeeping.
    package func hasSameEntitlement(as other: CachedEntitlement) -> Bool {
        isPro == other.isPro
            && hasPermanentLicense == other.hasPermanentLicense
            && isInBillingGracePeriod == other.isInBillingGracePeriod
            && trial == other.trial
    }

    package func usableSnapshot(
        maxCacheAgeInterval: TimeInterval,
        currentTime: Date,
        highestObservedTime: Date?,
        source: EntitlementSnapshot.Source
    ) -> EntitlementSnapshot? {
        let skewTolerance = min(60, maxCacheAgeInterval)
        let highWater = [cachedAt, lastSeenAt, highestObservedTime].compactMap { $0 }.max() ?? cachedAt
        let effectiveTime = max(currentTime, highWater)
        let age = currentTime.timeIntervalSince(cachedAt)
        let effectiveAge = effectiveTime.timeIntervalSince(cachedAt)
        let clockRolledBack =
            currentTime.timeIntervalSince(highWater) < -skewTolerance
            || age < -skewTolerance
        if !clockRolledBack, effectiveAge <= maxCacheAgeInterval {
            let resolvedIsPro: Bool
            let resolvedGrace: Bool
            let resolvedTrial: TrialStatus
            switch trial {
            case .active(let startedAt, let expiresAt):
                if effectiveTime >= expiresAt
                    || currentTime < startedAt.addingTimeInterval(-skewTolerance)
                {
                    resolvedTrial = .expired(endedAt: expiresAt)
                    // A native introductory free trial carries `isPro = true` while
                    // active; once expired offline, it must not stay `isPro == true`.
                    resolvedIsPro = false
                    resolvedGrace = false
                } else {
                    resolvedTrial = .active(startedAt: startedAt, expiresAt: expiresAt)
                    resolvedIsPro = isPro
                    resolvedGrace = isInBillingGracePeriod
                }
            case .none, .expired:
                resolvedTrial = trial
                resolvedIsPro = isPro
                resolvedGrace = isInBillingGracePeriod
            }
            return EntitlementSnapshot(
                isPro: resolvedIsPro,
                hasPermanentLicense: hasPermanentLicense,
                isInBillingGracePeriod: resolvedGrace,
                trial: resolvedTrial,
                source: source
            )
        }
        if clockRolledBack, case .active(_, let expiresAt) = trial {
            return EntitlementSnapshot(
                isPro: false,
                hasPermanentLicense: hasPermanentLicense,
                isInBillingGracePeriod: false,
                trial: .expired(endedAt: expiresAt),
                source: source
            )
        }
        guard hasPermanentLicense else { return nil }
        return EntitlementSnapshot(isPro: false, hasPermanentLicense: true, source: source)
    }

    /// Returns a copy with `lastSeenAt` bumped to `currentTime` when the read
    /// throttle interval has elapsed (or `force` / an expiry crossing demands
    /// immediate persistence), defending against offline clock rollback.
    package func advancedForReadIfNeeded(
        maxCacheAgeInterval: TimeInterval,
        currentTime: Date,
        force: Bool = false
    ) -> CachedEntitlement? {
        let persistedHighWater = max(cachedAt, lastSeenAt ?? cachedAt)
        guard currentTime > persistedHighWater else { return nil }
        let skewTolerance = min(60, maxCacheAgeInterval)
        let writeThrottle = min(30, max(1, skewTolerance / 2))
        let crossedCacheExpiry =
            persistedHighWater.timeIntervalSince(cachedAt) <= maxCacheAgeInterval
            && currentTime.timeIntervalSince(cachedAt) > maxCacheAgeInterval
        let crossedTrialExpiry: Bool =
            if case .active(_, let expiresAt) = trial {
                persistedHighWater < expiresAt && currentTime >= expiresAt
            } else {
                false
            }
        guard
            force
                || currentTime.timeIntervalSince(persistedHighWater) >= writeThrottle
                || crossedCacheExpiry
                || crossedTrialExpiry
        else {
            return nil
        }
        var updated = self
        updated.lastSeenAt = currentTime
        return updated
    }
}

extension KVKey where Value == CachedEntitlement {
    /// The last entitlement snapshot a successful read delivered.
    package static let lastKnownEntitlement = KVKey<CachedEntitlement>(
        "swidux.paywall.lastKnownEntitlement.v3"
    )
}

/// Wraps a ``PaywallService`` so a transient failure to read entitlements never
/// presents a previously-seen paid user as free.
///
/// ``PaywallPlugin`` populates ``PaywallState`` — and therefore the feature gate,
/// account display, and whether the paywall sheet is shown — entirely from the
/// snapshots its wrapped service emits. A slow, silent, or throwing entitlement
/// read at cold launch leaves that state at its `free` default. This decorator
/// keeps a persisted last-known-good so the gate never collapses to free on a
/// transient failure, while the server remains the authoritative gate: a later
/// live snapshot always overwrites the cache, so a genuine lapse is honoured.
///
/// The cache is bounded by `maxCacheAge` (72 hours by default): a stale cache
/// stops vouching for `isPro` — subscriptions lapse, and an install that stays
/// offline past the bound must not keep pro forever — but keeps
/// `hasPermanentLicense`, because lifetime purchases don't expire.
///
/// Provider-agnostic by construction — it speaks only ``PaywallService``, so it
/// wraps any base (simulated, RevenueCat, StoreKit, …). Feed the wrapped instance
/// to *both* ``PaywallPlugin`` and any app-side reader that builds a
/// monetization/context payload from entitlements.
///
/// Back the cache with `KeychainKeyValueStore` rather than `UserDefaults`: the
/// cache vouches for a paid entitlement offline, and `UserDefaults` is a plist
/// a user can edit or restore from a doctored backup, whereas the Keychain is
/// encrypted and not plist-editable. (On unsigned macOS dev builds the Keychain
/// can return `errSecMissingEntitlement` / −34018 — see *Entitlements
/// (macOS)* on ``/Swidux/KeychainKeyValueStore``.)
///
/// ```swift
/// let resilient = ResilientPaywallService(
///     base: paywallService,
///     store: KeychainKeyValueStore(service: "com.example.myapp")
/// )
/// // PaywallPlugin(..., service: resilient)   // gate + account display
/// // await resilient.currentSnapshot()        // server payload, off-main
/// ```
///
/// ## Threat model
///
/// Backed by ``/Swidux/KeychainKeyValueStore``, the cache defends against casual plist
/// editing and a doctored-backup restore: the persisted last-known-good is
/// encrypted and not a user-editable file. Offline reads pair a persisted
/// `lastSeenAt` high-water timestamp in the store with an in-memory monotonic
/// (`ContinuousClock`) floor, so rewinding the device clock within a session or
/// across offline launches cannot extend `maxCacheAge` or cached trials. It does
/// **not** defend against a jailbroken device — nothing client-side does;
/// entitlements can always be forged on a device the attacker fully controls. The
/// live provider stays authoritative whenever the app is online: any live snapshot
/// overwrites the cache, so a genuine lapse or downgrade is honoured on the next
/// successful read. `hasPermanentLicense` deliberately never expires — a lifetime
/// purchase must keep working offline indefinitely.
///
/// The cache holds one entitlement, not one per account. An app with sign-in
/// must call ``clearCache()`` on sign-out and account switch; otherwise the
/// next user inherits the previous user's entitlement whenever the live read
/// fails.
public struct ResilientPaywallService: PaywallService {
    private let base: any PaywallService
    private let store: any SecureKeyValueStore
    /// Total attempts at a live `customerInfo()` read before falling back to cache.
    private let maxAttempts: Int
    /// When `true`, ``customerInfoStream()`` yields the persisted last-known-good
    /// before live data so a flaky launch never gates a paid user as free. Causes a
    /// brief flash of the prior entitlement on a genuine downgrade; on by default.
    private let seedsFromCache: Bool
    /// Oldest cache the staleness policy will still fully honour, in seconds.
    private let maxCacheAgeInterval: TimeInterval
    /// First-retry delay; doubles per attempt with ±20 % jitter.
    private let retryBaseDelay: Duration
    /// Clock read used for `cachedAt` stamping and staleness checks.
    private let now: @Sendable () -> Date
    /// Monotonic clock read paired with wall-clock observations to prevent
    /// within-session offline cache or trial extension via clock rollback.
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    /// Sleeps between retry attempts; injectable for deterministic backoff tests.
    private let sleep: @Sendable (Duration) async throws -> Void
    // Copies of the decorator share ordering, just as they share their cache.
    private let ordering = EntitlementCacheOrdering()

    /// Creates a resilient decorator around `base`, persisting last-known-good
    /// through `store`.
    ///
    /// - Parameters:
    ///   - base: The live service to decorate.
    ///   - store: Where the last-known-good entitlement persists.
    ///   - maxAttempts: Total live-read attempts before the cache fallback.
    ///   - seedsFromCache: Whether the stream yields the cache before live data.
    ///   - maxCacheAge: Cache age beyond which `isPro` is no longer honoured
    ///     (a permanent license still is — lifetime purchases don't expire).
    ///   - retryBaseDelay: Delay before the first retry; doubles per attempt
    ///     with ±20 % jitter.
    ///   - now: Clock read for cache stamping and staleness; injectable for tests.
    public init(
        base: any PaywallService,
        store: any SecureKeyValueStore,
        maxAttempts: Int = 2,
        seedsFromCache: Bool = true,
        maxCacheAge: Duration = .seconds(72 * 3600),
        retryBaseDelay: Duration = .milliseconds(300),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            base: base,
            store: store,
            maxAttempts: maxAttempts,
            seedsFromCache: seedsFromCache,
            maxCacheAge: maxCacheAge,
            retryBaseDelay: retryBaseDelay,
            now: now,
            monotonicNow: { .now },
            sleep: { try await Task.sleep(for: $0) }
        )
    }

    init(
        base: any PaywallService,
        store: any SecureKeyValueStore,
        maxAttempts: Int = 2,
        seedsFromCache: Bool = true,
        maxCacheAge: Duration = .seconds(72 * 3600),
        retryBaseDelay: Duration = .milliseconds(300),
        now: @escaping @Sendable () -> Date = { Date() },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        self.init(
            base: base,
            store: store,
            maxAttempts: maxAttempts,
            seedsFromCache: seedsFromCache,
            maxCacheAge: maxCacheAge,
            retryBaseDelay: retryBaseDelay,
            now: now,
            monotonicNow: monotonicNow,
            sleep: { try await Task.sleep(for: $0) }
        )
    }

    init(
        base: any PaywallService,
        store: any SecureKeyValueStore,
        maxAttempts: Int = 2,
        seedsFromCache: Bool = true,
        maxCacheAge: Duration = .seconds(72 * 3600),
        retryBaseDelay: Duration = .milliseconds(300),
        now: @escaping @Sendable () -> Date = { Date() },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.base = base
        self.store = store
        self.maxAttempts = maxAttempts
        self.seedsFromCache = seedsFromCache
        self.maxCacheAgeInterval = max(0, maxCacheAge.timeInterval)
        self.retryBaseDelay = retryBaseDelay
        self.now = now
        self.monotonicNow = monotonicNow
        self.sleep = sleep
    }

    /// Fetches the current entitlement status, retrying up to `maxAttempts`
    /// with exponential backoff. On success persists and returns; if every
    /// attempt fails, returns the cached last-known-good when present and
    /// usable, otherwise rethrows (so the plugin's honest `.refreshFailed`
    /// path is preserved for a genuinely-unknown user). Cancellation stops
    /// retrying immediately and falls through to the cache.
    public func customerInfo() async throws -> EntitlementSnapshot {
        let generation = beginRequest()
        var lastError: (any Error)?
        var superseded = false
        attempts: for attempt in 1...max(1, maxAttempts) {
            if Task.isCancelled { break }
            if !isCurrent(generation) {
                superseded = true
                break
            }
            if attempt > 1 {
                do {
                    try await sleep(backoffDelay(beforeAttempt: attempt))
                } catch {
                    break  // Cancelled during backoff — fall through to cache.
                }
            }
            if Task.isCancelled { break }
            if !isCurrent(generation) {
                superseded = true
                break
            }
            do {
                let snapshot = try await base.customerInfo()
                // A newer successful read or stream event owns the cache now. Serve
                // its value below instead of publishing this older response.
                guard persist(snapshot, by: .read(generation)) else {
                    superseded = true
                    break attempts
                }
                return snapshot
            } catch let error as CancellationError {
                lastError = error
                break attempts
            } catch {
                lastError = error
            }
        }
        // Every attempt failed — fall back to the last-known-good so a
        // previously-seen paid user is never dropped to free. With nothing
        // usable cached the user is genuinely unknown: surface the failure.
        if let cached = readCache(),
            let usable = usableSnapshot(
                from: cached.entry,
                highestObservedTime: cached.highestObservedTime,
                observedAt: cached.observedAt
            )
        {
            return usable
        }
        if Task.isCancelled { throw CancellationError() }
        if superseded || !isCurrent(generation) { throw EntitlementReadError.superseded }
        throw lastError ?? EntitlementReadError.superseded
    }

    /// Long-lived stream of entitlement updates. Yields the persisted
    /// last-known-good first (when `seedsFromCache` is on and the cache is
    /// still usable), then forwards and persists every snapshot the base
    /// stream emits. The seed has source `.cacheSeed`, so it can bootstrap the
    /// plugin's gate without superseding a pending or completed live read.
    public func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        let base = self.base
        let seedsFromCache = self.seedsFromCache
        let service = self
        let openedEpoch = ordering.state.withLock { $0.epoch }
        return AsyncStream { continuation in
            // Seed with the last-known-good so a flaky launch never leaves a paid
            // user gated as free before the live snapshot arrives.
            if seedsFromCache, let cached = service.readCache(),
                let usable = service.usableSnapshot(
                    from: cached.entry,
                    highestObservedTime: cached.highestObservedTime,
                    observedAt: cached.observedAt,
                    source: .cacheSeed
                )
            {
                continuation.yield(usable)
            }
            let task = Task {
                if !Task.isCancelled {
                    for await snapshot in base.customerInfoStream() {
                        if Task.isCancelled { break }
                        guard service.persistStream(snapshot, openedEpoch: openedEpoch) else { break }
                        continuation.yield(snapshot)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Restores previously completed purchases, forwarding to the base service.
    /// Persists on success; rethrows on failure (a restore is an explicit user
    /// action, so the plugin keeps the prior state).
    ///
    /// A restore is a write: its result is the account's state as of its
    /// completion, newer than any read that resolved while it ran — even one
    /// that started later. So it is persisted like a stream event, superseding
    /// every read still in flight, rather than ordered by when it started.
    ///
    /// Two things outrank it: a base-stream event persisted after the restore
    /// began (the provider's feed is at least as new), and ``clearCache()``
    /// (the restore began for an account the app has since signed out of).
    /// Either way it returns what the cache now holds, as a superseded read
    /// does, or throws if nothing usable is cached.
    public func restorePurchases() async throws -> EntitlementSnapshot {
        try Task.checkCancellation()
        let (epoch, started) = ordering.state.withLock { state in
            state.sequence += 1
            return (state.epoch, state.sequence)
        }
        let snapshot = try await base.restorePurchases()
        try Task.checkCancellation()
        guard persist(snapshot, by: .restore(epoch: epoch, started: started)) else {
            try Task.checkCancellation()
            if let cached = readCache(),
                let usable = usableSnapshot(
                    from: cached.entry,
                    highestObservedTime: cached.highestObservedTime,
                    observedAt: cached.observedAt
                )
            {
                return usable
            }
            throw EntitlementReadError.superseded
        }
        return snapshot
    }

    /// Non-throwing read for callers that always want a snapshot, degrading to
    /// free only for a genuinely-unknown user. Convenient for building a
    /// per-request monetization context off the main actor.
    public func currentSnapshot() async -> EntitlementSnapshot {
        (try? await customerInfo()) ?? EntitlementSnapshot()
    }

    /// Forgets the persisted last-known-good entitlement.
    ///
    /// The cache is not scoped to an account. Call this when the user signs
    /// out or switches accounts, or an offline launch keeps vouching for the
    /// previous user's entitlement (for up to `maxCacheAge`, or indefinitely
    /// for a permanent license). Reads and restores still in flight are
    /// superseded, so one begun for the previous account cannot write its
    /// result back. Base-stream events carry no account, and streams opened
    /// before ``clearCache()`` can deliver pre-sign-out events afterwards, so
    /// pre-clear streams keep forwarding while permanently stopped from writing
    /// the cache. Streams opened after ``clearCache()`` resume writing once a
    /// post-clear `customerInfo()` or `restorePurchases()` succeeds.
    /// ``PaywallState`` is not touched: dispatch `.refreshCustomerInfo`
    /// afterwards to re-read the new account (or reopen cache persistence).
    ///
    /// - Returns: `true` if the cache is now empty. A Keychain-backed store
    ///   returns `false` when the keychain is unreachable.
    @discardableResult
    public func clearCache() -> Bool {
        let baseCleared = base.clearCache()
        let removed = ordering.state.withLock { state in
            state.sequence += 1
            state.accepted = state.sequence
            state.epoch += 1
            state.streamFenced = true
            state.observedClock = nil
            let removed = store.removeValue(for: .lastKnownEntitlement)
            state.pendingSync = removed ? nil : .clear
            return removed
        }
        return removed && baseCleared
    }

    // MARK: - Cache

    private func beginRequest() -> UInt64 {
        ordering.state.withLock { state in
            state.sequence += 1
            return state.sequence
        }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        ordering.state.withLock { generation >= $0.accepted }
    }

    /// Who is asking to write the cache, which decides how it is ordered.
    private enum CacheWriter {
        /// A read, ordered by its start sequence.
        case read(UInt64)
        /// A restore, ordered by completion. Carries the cache epoch and the
        /// sequence it began at, so a clear or a later stream write outranks it.
        case restore(epoch: UInt64, started: UInt64)
    }

    private func persistStream(
        _ snapshot: EntitlementSnapshot,
        openedEpoch: UInt64
    ) -> Bool {
        ordering.state.withLock { state in
            guard !Task.isCancelled else { return false }
            guard !state.streamFenced, openedEpoch == state.epoch else {
                return true
            }
            guard snapshot.source == .live else { return true }
            state.sequence += 1
            state.accepted = state.sequence
            state.lastStreamWrite = state.sequence
            let currentTime = now()
            let currentMonotonic = monotonicNow()
            state.observedClock = .init(lastWallClock: currentTime, lastMonotonic: currentMonotonic)
            let cached = CachedEntitlement(snapshot, cachedAt: currentTime, lastSeenAt: currentTime)
            let stored = store.setValue(cached, for: .lastKnownEntitlement)
            state.pendingSync = stored ? nil : .write(cached)
            return true
        }
    }

    /// Reads carry their start sequence; only accepted live results advance
    /// the supersession boundary. A failed independent read must not discard
    /// another caller's successful in-flight read.
    /// Validation and persistence share one lock so superseded writes cannot
    /// race a newer event's cache commit.
    private func persist(_ snapshot: EntitlementSnapshot, by writer: CacheWriter) -> Bool {
        ordering.state.withLock { state in
            guard !Task.isCancelled else { return false }
            switch writer {
            case .read(let generation):
                guard generation >= state.accepted else { return false }
            case .restore(let epoch, let started):
                guard epoch == state.epoch, state.lastStreamWrite < started else { return false }
            }
            // Forward cached values without granting them new authority or
            // renewing their original freshness window in nested decorators.
            guard snapshot.source == .live else { return true }
            let wasFenced = state.streamFenced
            switch writer {
            case .read(let generation):
                state.accepted = generation
            case .restore:
                state.sequence += 1
                state.accepted = state.sequence
            }
            if wasFenced {
                state.streamFenced = false
            }
            let currentTime = now()
            let currentMonotonic = monotonicNow()
            state.observedClock = .init(lastWallClock: currentTime, lastMonotonic: currentMonotonic)
            let cached = CachedEntitlement(snapshot, cachedAt: currentTime, lastSeenAt: currentTime)
            let stored = store.setValue(cached, for: .lastKnownEntitlement)
            state.pendingSync = stored ? nil : .write(cached)
            return true
        }
    }

    /// Advances an offline cached entry's high-water clock and memory floor.
    private func advanceEntryForRead(
        _ cached: CachedEntitlement,
        currentTime: Date,
        currentMonotonic: ContinuousClock.Instant,
        state: inout EntitlementCacheOrdering.State
    ) -> (entry: CachedEntitlement, didAdvance: Bool, highestObservedTime: Date) {
        let monotonicFloor = state.observedFloor(at: currentMonotonic)
        let persistedHighWater = max(cached.cachedAt, cached.lastSeenAt ?? cached.cachedAt)
        let priorHighWater = monotonicFloor.map { max($0, persistedHighWater) } ?? persistedHighWater
        let effectiveObservationTime = max(currentTime, priorHighWater)
        let skewTolerance = min(60, maxCacheAgeInterval)
        // Seal an in-memory monotonic rollback into Keychain once so cold relaunch stays rejected,
        // without re-triggering writes on subsequent reads once persistedHighWater catches up.
        let unsealedRollback =
            currentTime.timeIntervalSince(priorHighWater) < -skewTolerance
            && currentTime.timeIntervalSince(persistedHighWater) >= -skewTolerance
        let updated = cached.advancedForReadIfNeeded(
            maxCacheAgeInterval: maxCacheAgeInterval,
            currentTime: effectiveObservationTime,
            force: unsealedRollback
        )
        let observedHighWater = state.advanceObservedClock(
            to: effectiveObservationTime,
            at: currentMonotonic
        )
        return (updated ?? cached, updated != nil, observedHighWater)
    }

    /// Reads the persisted last-known-good, or `nil` when nothing is cached,
    /// reconciling any deferred Keychain clear or write from a prior locked
    /// attempt first so stale data never leaks across lock boundaries.
    private func readCache() -> (
        entry: CachedEntitlement,
        highestObservedTime: Date?,
        observedAt: Date
    )? {
        ordering.state.withLock { state in
            let currentTime = now()
            let currentMonotonic = monotonicNow()
            switch state.pendingSync {
            case .clear:
                if store.removeValue(for: .lastKnownEntitlement) {
                    state.pendingSync = nil
                }
                return nil
            case .write(let pending):
                let advanced = advanceEntryForRead(
                    pending,
                    currentTime: currentTime,
                    currentMonotonic: currentMonotonic,
                    state: &state
                )
                if store.setValue(advanced.entry, for: .lastKnownEntitlement) {
                    state.pendingSync = nil
                } else {
                    state.pendingSync = .write(advanced.entry)
                }
                return (advanced.entry, advanced.highestObservedTime, currentTime)
            case nil:
                switch store.lookup(.lastKnownEntitlement) {
                case .found(let cached):
                    let advanced = advanceEntryForRead(
                        cached,
                        currentTime: currentTime,
                        currentMonotonic: currentMonotonic,
                        state: &state
                    )
                    if advanced.didAdvance {
                        if !store.setValue(advanced.entry, for: .lastKnownEntitlement) {
                            state.pendingSync = .write(advanced.entry)
                        }
                    }
                    return (advanced.entry, advanced.highestObservedTime, currentTime)
                case .undecodable:
                    _ = store.removeValue(for: .lastKnownEntitlement)
                    return nil
                case .missing, .unreadable:
                    return nil
                }
            }
        }
    }

    private func usableSnapshot(
        from cached: CachedEntitlement,
        highestObservedTime: Date?,
        observedAt: Date,
        source: EntitlementSnapshot.Source = .cache
    ) -> EntitlementSnapshot? {
        cached.usableSnapshot(
            maxCacheAgeInterval: maxCacheAgeInterval,
            currentTime: observedAt,
            highestObservedTime: highestObservedTime,
            source: source
        )
    }

    // MARK: - Retry

    /// Exponential backoff with ±20 % jitter: `retryBaseDelay` before attempt
    /// 2, doubling for each attempt after that. Clamped to stay non-negative
    /// and finite inside `Duration`'s representation.
    func backoffDelay(beforeAttempt attempt: Int) -> Duration {
        let doublings = min(20, max(0, attempt - 2))
        let rawBase = retryBaseDelay.timeInterval
        let baseSeconds = rawBase.isFinite ? max(0, rawBase) : 0
        let scaled = baseSeconds * pow(2, Double(doublings))
        let jittered = scaled * Double.random(in: 0.8...1.2)
        let maxDelaySeconds: TimeInterval = 1e12
        let clamped = jittered.isFinite ? min(maxDelaySeconds, max(0, jittered)) : maxDelaySeconds
        return .seconds(clamped)
    }
}

private final class EntitlementCacheOrdering: Sendable {
    enum PendingCacheSync {
        case clear
        case write(CachedEntitlement)
    }

    struct ObservedClock {
        var lastWallClock: Date
        var lastMonotonic: ContinuousClock.Instant
    }

    struct State {
        var sequence: UInt64 = 0
        var accepted: UInt64 = 0
        /// Advanced by `clearCache()`, so a restore begun before a clear
        /// cannot write back the previous account's entitlement.
        var epoch: UInt64 = 0
        /// Set by `clearCache()`; stream events don't write until a read or
        /// restore begun after the clear has.
        var streamFenced = false
        /// Sequence of the last stream event written; a restore begun before
        /// it no longer writes its own snapshot.
        var lastStreamWrite: UInt64 = 0
        /// Highest wall-clock observation paired with its monotonic anchor for the
        /// current cached entry in memory.
        var observedClock: ObservedClock?
        /// Keychain mutation deferred when the store returned `false` (e.g.
        /// while locked before first unlock), reconciled on the next read.
        var pendingSync: PendingCacheSync?

        func observedFloor(at monotonic: ContinuousClock.Instant) -> Date? {
            guard let observedClock else { return nil }
            let elapsed = max(0, observedClock.lastMonotonic.duration(to: monotonic).timeInterval)
            return observedClock.lastWallClock.addingTimeInterval(elapsed)
        }

        mutating func advanceObservedClock(
            to observed: Date,
            at monotonic: ContinuousClock.Instant
        ) -> Date {
            guard let prev = observedClock else {
                observedClock = ObservedClock(lastWallClock: observed, lastMonotonic: monotonic)
                return observed
            }
            let elapsed = max(0, prev.lastMonotonic.duration(to: monotonic).timeInterval)
            let monotonicFloor = prev.lastWallClock.addingTimeInterval(elapsed)
            let advanced = max(monotonicFloor, observed)
            observedClock = ObservedClock(
                lastWallClock: advanced,
                lastMonotonic: max(prev.lastMonotonic, monotonic)
            )
            return advanced
        }
    }

    let state = Mutex(State())
}

package enum EntitlementReadError: LocalizedError, Equatable {
    case superseded

    package var errorDescription: String? { "A newer entitlement result superseded this read." }
}
