//
//  AnalyticsMapper.swift
//  SwiduxAnalytics
//

/// Declarative mapping from `(state, action)` pairs to analytics events.
///
/// Configured once at plugin registration and run by ``AnalyticsPlugin``
/// in `didReduce` for every non-analytics action while the user is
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
    public typealias Map = @MainActor (State, Action) -> [AnalyticsEvent]

    private enum Representation: Sendable {
        case none
        case action(Map)
        case transition(@MainActor (State, State, Action) -> [AnalyticsEvent])
    }

    private let representation: Representation

    /// Creates a mapper from an explicit closure.
    public init(_ map: @escaping Map) {
        self.representation = .action(map)
    }

    private init(representation: Representation) {
        self.representation = representation
    }

    /// Creates a mapper that receives both the pre-reduction and post-reduction
    /// state alongside the dispatched action, so transitions (e.g. count
    /// crossing a threshold or sign-in state changing) can be detected cleanly.
    ///
    /// - Parameter transform: Closure invoked with `(oldState, newState, action)`.
    /// - Returns: A transition-aware ``AnalyticsMapper``.
    public static func onTransition(
        _ transform: @escaping @MainActor (State, State, Action) -> [AnalyticsEvent]
    ) -> AnalyticsMapper {
        AnalyticsMapper(representation: .transition(transform))
    }

    /// Evaluates the mapper for a state transition and dispatched action.
    ///
    /// - Parameters:
    ///   - oldState: Root state prior to reduction.
    ///   - newState: Root state after reducers and `afterReduce` complete.
    ///   - action: Dispatched action being evaluated.
    /// - Returns: Events emitted by this mapper (empty for ``none``).
    @MainActor
    public func events(oldState: State, newState: State, action: Action) -> [AnalyticsEvent] {
        switch representation {
        case .none:
            []
        case .action(let map):
            map(newState, action)
        case .transition(let transform):
            transform(oldState, newState, action)
        }
    }

    /// A mapper that emits no events. Default for plugins that only use
    /// explicit `AnalyticsAction` dispatches.
    public static var none: AnalyticsMapper {
        AnalyticsMapper(representation: .none)
    }

    var isNone: Bool {
        if case .none = representation {
            true
        } else {
            false
        }
    }
}
