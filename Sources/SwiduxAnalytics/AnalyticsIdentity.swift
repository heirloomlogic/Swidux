//
//  AnalyticsIdentity.swift
//  SwiduxAnalytics
//

/// Declarative source-of-truth for the active user's identity.
///
/// When configured on ``AnalyticsPlugin``, both closures are re-evaluated as
/// pure functions of state on each non-analytics dispatch (`afterReduce`),
/// before explicit `.track` / `.screenView` / `.screenEntered` actions, and
/// after `.setOptedOut(false)`. The plugin diffs their return values and fires
/// `service.identify` whenever `userID` or `userProperties` changes, and
/// `service.reset` when `userID` transitions to `nil`. There's no separate
/// "identify on transition" moment — derived people-properties (subscription tier,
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
    /// on non-analytics dispatches, before explicit `.track` / `.screenView` /
    /// `.screenEntered` actions, and after `.setOptedOut(false)`; `identify`
    /// re-fires whenever the returned dictionary differs from the last value sent.
    public let userProperties: @MainActor (State) -> [String: AnalyticsValue]

    private let evaluator: (@MainActor (State) -> IdentityEvaluation)?

    /// Creates an identity source with explicit closures.
    public init(
        userID: @escaping @MainActor (State) -> String?,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    ) {
        self.userID = userID
        self.userProperties = userProperties
        self.evaluator = nil
    }

    private init(
        userID: @escaping @MainActor (State) -> String?,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue],
        evaluator: @escaping @MainActor (State) -> IdentityEvaluation
    ) {
        self.userID = userID
        self.userProperties = userProperties
        self.evaluator = evaluator
    }

    @MainActor
    func evaluate(_ state: State) -> IdentityEvaluation {
        if let evaluator {
            return evaluator(state)
        }
        return IdentityEvaluation(
            userID: userID(state),
            projectionGeneration: nil,
            resolveProperties: { userProperties(state) }
        )
    }
}

struct IdentityEvaluation {
    let userID: String?
    let projectionGeneration: UInt64?
    let resolveProperties: @MainActor () -> [String: AnalyticsValue]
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
            },
            evaluator: { state in
                cache.evaluate(
                    for: projection(state),
                    computeUserID: userID,
                    computeProperties: userProperties
                )
            }
        )
    }
}

@MainActor
private final class ObservedIdentityCache<Projection: Equatable> {
    private var lastProjection: Projection?
    private var projectionGeneration: UInt64 = 0
    private var hasUserID = false
    private var cachedUserID: String?
    private var hasProperties = false
    private var cachedProperties: [String: AnalyticsValue] = [:]

    private func syncProjection(_ projection: Projection) {
        if lastProjection != projection {
            lastProjection = projection
            projectionGeneration &+= 1
            hasUserID = false
            hasProperties = false
        }
    }

    func userID(
        for projection: Projection,
        compute: @MainActor (Projection) -> String?
    ) -> String? {
        syncProjection(projection)
        if hasUserID {
            return cachedUserID
        }
        let nextID = compute(projection)
        cachedUserID = nextID
        hasUserID = true
        return nextID
    }

    func userProperties(
        for projection: Projection,
        compute: @MainActor (Projection) -> [String: AnalyticsValue]
    ) -> [String: AnalyticsValue] {
        syncProjection(projection)
        if hasProperties {
            return cachedProperties
        }
        let nextProperties = compute(projection)
        cachedProperties = nextProperties
        hasProperties = true
        return nextProperties
    }

    func evaluate(
        for projection: Projection,
        computeUserID: @MainActor (Projection) -> String?,
        computeProperties: @escaping @MainActor (Projection) -> [String: AnalyticsValue]
    ) -> IdentityEvaluation {
        let resolvedID = userID(for: projection, compute: computeUserID)
        let gen = projectionGeneration
        return IdentityEvaluation(
            userID: resolvedID,
            projectionGeneration: gen,
            resolveProperties: {
                self.userProperties(for: projection, compute: computeProperties)
            }
        )
    }
}
