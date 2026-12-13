//
//  AnalyticsIdentity.swift
//  SwiduxAnalytics
//

/// Declarative source-of-truth for the active user's identity.
///
/// When configured on ``AnalyticsPlugin``, both closures are re-evaluated
/// each non-analytics dispatch as pure functions of state. The plugin
/// diffs their return values and fires `service.identify` whenever
/// `userID` or `userProperties` changes, and `service.reset` when
/// `userID` transitions to `nil`. There's no separate "identify on
/// transition" moment — derived people-properties (subscription tier,
/// paywall entitlements, feature flags) are sent with each change. A key
/// that `userProperties` stops returning is omitted from the next
/// `identify`, not deleted; return ``AnalyticsValue/null`` for it to
/// delete it.
///
/// ```swift
/// AnalyticsIdentity(
///     userID: { $0.auth.currentUserID },
///     userProperties: { state in
///         ["subscription_tier": state.paywall.isPro ? "pro" : "free"]
///     }
/// )
/// ```
public struct AnalyticsIdentity<State>: Sendable {
    /// Returns the active user's ID for the current state, or `nil` for anonymous.
    public let userID: @MainActor (State) -> String?

    /// Returns the people-properties to attach when identifying. Re-evaluated
    /// every non-analytics dispatch; `identify` re-fires whenever the
    /// returned dictionary differs from the last value sent.
    public let userProperties: @MainActor (State) -> [String: AnalyticsValue]

    /// Creates an identity source with explicit closures.
    public init(
        userID: @escaping @MainActor (State) -> String?,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    ) {
        self.userID = userID
        self.userProperties = userProperties
    }
}

extension AnalyticsIdentity {
    /// KeyPath convenience for an ID that may be absent for part of the
    /// lifecycle (signed-out auth): `AnalyticsIdentity(userID: \.auth.currentUserID)`.
    /// `nil → value` fires `identify`; `value → nil` fires `reset`. For an
    /// always-present ID, use the `KeyPath<State, String>` overload.
    @MainActor
    public init(
        userID keyPath: KeyPath<State, String?>,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    ) {
        self.init(
            userID: { state in state[keyPath: keyPath] },
            userProperties: userProperties
        )
    }

    /// KeyPath convenience for an always-present ID (device-stable identity):
    /// `AnalyticsIdentity(userID: \.deviceID)`. State holds a non-optional
    /// `String`. Use the `KeyPath<State, String?>` overload for IDs that may
    /// be absent (signed-out auth).
    @MainActor
    public init(
        userID keyPath: KeyPath<State, String>,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    ) {
        self.init(
            userID: { state in state[keyPath: keyPath] },
            userProperties: userProperties
        )
    }

    /// Creates an identity source that projects `State` into an `Equatable`
    /// sub-value and memoizes `userID` and `userProperties` while the
    /// projection stays equal across dispatches.
    ///
    /// Use this when `userProperties` builds a derived dictionary from state
    /// slices so unrelated high-frequency actions do not rebuild and compare
    /// the dictionary on every dispatch.
    ///
    /// - Parameters:
    ///   - projection: Pure `Equatable` projection of root state.
    ///   - userID: Derives the active user ID from the projected value, or `nil`.
    ///   - userProperties: Derives people-properties from the projected value.
    /// - Returns: A memoizing ``AnalyticsIdentity``.
    @MainActor
    public static func observing<Projection: Equatable & Sendable>(
        _ projection: @escaping @MainActor (State) -> Projection,
        userID: @escaping @MainActor (Projection) -> String?,
        userProperties: @escaping @MainActor (Projection) -> [String: AnalyticsValue] = { _ in [:] }
    ) -> AnalyticsIdentity<State> {
        let cache = ObservedIdentityCache<Projection>()
        return AnalyticsIdentity(
            userID: { state in
                cache.userID(for: projection(state), compute: userID)
            },
            userProperties: { state in
                cache.userProperties(for: projection(state), compute: userProperties)
            }
        )
    }
}

@MainActor
private final class ObservedIdentityCache<Projection: Equatable> {
    private var lastUserIDProjection: Projection?
    private var lastUserID: String??
    private var lastPropertiesProjection: Projection?
    private var lastProperties: [String: AnalyticsValue]?

    func userID(
        for projection: Projection,
        compute: @MainActor (Projection) -> String?
    ) -> String? {
        if lastUserIDProjection == projection, let cached = lastUserID {
            return cached
        }
        let nextID = compute(projection)
        lastUserIDProjection = projection
        lastUserID = .some(nextID)
        return nextID
    }

    func userProperties(
        for projection: Projection,
        compute: @MainActor (Projection) -> [String: AnalyticsValue]
    ) -> [String: AnalyticsValue] {
        if lastPropertiesProjection == projection, let cached = lastProperties {
            return cached
        }
        let nextProperties = compute(projection)
        lastPropertiesProjection = projection
        lastProperties = nextProperties
        return nextProperties
    }
}
