//
//  AnalyticsService.swift
//  SwiduxAnalytics
//

/// Provider-agnostic analytics backend.
///
/// Implementations handle their own batching, retry, network failure,
/// and offline queueing.
///
/// Dispatch doesn't wait for these calls, but the plugin serializes them:
/// each call starts only after the previous one returns, so they reach the
/// service in dispatch order. A call that awaits a network round trip
/// therefore holds back every later call. The plugin keeps at most 1,000
/// `track` calls and at most 1,000 `identify`/`alias` calls waiting behind a
/// stalled one and drops the oldest queued call of that kind when full; `reset`
/// is never dropped. Enqueue the work (as vendor SDKs do) and return promptly;
/// do network I/O in the service's own background upload.
///
/// ```swift
/// // Vendor implementation in app code or companion package (not in Swidux):
/// struct MyAnalyticsService: AnalyticsService { ... }
/// ```
public protocol AnalyticsService: Sendable {
    /// Record an event.
    func track(_ event: AnalyticsEvent) async

    /// Identify the active user with optional people properties.
    ///
    /// An implementation that stores a user profile must set each property
    /// in `properties` on it, leave alone any property omitted from
    /// `properties`, and delete a property passed as ``AnalyticsValue/null``.
    /// It must not infer deletion from omission, so it needs no per-user
    /// snapshot of earlier calls to detect omitted keys. An implementation
    /// that stores no profile, such as a logger or a no-op, has nothing to
    /// merge.
    ///
    /// ```swift
    /// // Saved: plan = "pro", experiment_variant = "B"
    /// await service.identify(userID: "u1", properties: ["plan": "free"])
    /// // plan = "free", experiment_variant is still "B"
    /// await service.identify(userID: "u1", properties: ["experiment_variant": .null])
    /// // experiment_variant is deleted, plan is still "free"
    /// ```
    func identify(userID: String, properties: [String: AnalyticsValue]) async

    /// Link an anonymous distinct ID to a known user ID.
    func alias(newID: String, previousID: String?) async

    /// Clear local identity (logout). Subsequent events should be anonymous.
    func reset() async

    /// Drain any in-flight buffers. Awaited by the plugin's `flush()`
    /// during app shutdown.
    ///
    /// ``AnalyticsPlugin/flush(timeout:)`` runs `flush()` off the main actor
    /// and may return to the caller on timeout while an earlier `flush()` is
    /// still executing. Implementations must therefore be safe under concurrent
    /// `flush()` calls and overlapping `track`/`identify`/`alias`/`reset` calls.
    func flush() async
}

/// No-op service. Use as a default during development or in previews where
/// no real analytics backend is configured.
public struct NoOpAnalyticsService: AnalyticsService, Equatable, Hashable {
    /// Creates a no-op analytics service.
    public init() {}

    /// No-op.
    public func track(_ event: AnalyticsEvent) async {}
    /// No-op.
    public func identify(userID: String, properties: [String: AnalyticsValue]) async {}
    /// No-op.
    public func alias(newID: String, previousID: String?) async {}
    /// No-op.
    public func reset() async {}
    /// No-op.
    public func flush() async {}
}

extension AnalyticsService where Self == NoOpAnalyticsService {
    /// Silent no-op analytics service for previews and development wiring.
    public static var noOp: NoOpAnalyticsService { NoOpAnalyticsService() }
}
