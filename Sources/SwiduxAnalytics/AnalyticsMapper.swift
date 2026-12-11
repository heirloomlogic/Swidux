//
//  AnalyticsMapper.swift
//  SwiduxAnalytics
//

/// Declarative mapping from `(state, action)` pairs to analytics events.
///
/// Configured once at plugin registration and run by ``AnalyticsPlugin``
/// in `afterReduce` for every non-analytics action while the user is
/// opted in. Returning an empty array is the no-op case.
///
/// ```swift
/// AnalyticsMapper { state, action in
///     switch action {
///     case .counter(.add(let n)):
///         return [AnalyticsEvent("counter_added", ["amount": .int(n)])]
///     case .paywall(.request(let reason)):
///         return [AnalyticsEvent("paywall_requested", ["reason": .string(reason)])]
///     default:
///         return []
///     }
/// }
/// ```
public struct AnalyticsMapper<State, Action>: Sendable {
    /// Closure that produces zero or more events for a given `(state, action)` pair.
    public typealias Map = @Sendable (State, Action) -> [AnalyticsEvent]

    /// The configured mapping closure.
    public let map: Map
    let needsPreviousState: Bool
    private let transitionMap: (@Sendable (State, State, Action) -> [AnalyticsEvent])?

    /// Creates a mapper from an explicit closure.
    public init(_ map: @escaping Map) {
        self.map = map
        self.needsPreviousState = false
        self.transitionMap = nil
    }

    private init(
        map: @escaping Map,
        needsPreviousState: Bool,
        transitionMap: (@Sendable (State, State, Action) -> [AnalyticsEvent])?
    ) {
        self.map = map
        self.needsPreviousState = needsPreviousState
        self.transitionMap = transitionMap
    }

    /// Creates a mapper that receives both the pre-reduction and post-reduction
    /// state alongside the dispatched action, so transitions (e.g. count
    /// crossing a threshold or sign-in state changing) can be detected cleanly.
    ///
    /// - Parameter transform: Closure invoked with `(oldState, newState, action)`.
    /// - Returns: A transition-aware ``AnalyticsMapper``.
    public static func onTransition(
        _ transform: @escaping @Sendable (State, State, Action) -> [AnalyticsEvent]
    ) -> AnalyticsMapper {
        AnalyticsMapper(
            map: { state, action in transform(state, state, action) },
            needsPreviousState: true,
            transitionMap: transform
        )
    }

    func events(oldState: State?, newState: State, action: Action) -> [AnalyticsEvent] {
        if needsPreviousState, let transitionMap, let oldState {
            return transitionMap(oldState, newState, action)
        }
        return map(newState, action)
    }

    /// A mapper that emits no events. Default for plugins that only use
    /// explicit `AnalyticsAction` dispatches.
    public static var none: AnalyticsMapper {
        AnalyticsMapper { _, _ in [] }
    }
}
