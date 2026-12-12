import Foundation
import SwiduxFeatureFlags

/// Root action type. Every user interaction and effect callback is expressed as an `AppAction`.
nonisolated enum AppAction: Sendable, Equatable {
    /// Counter feature actions (CRUD, increment/decrement).
    case counter(CounterAction)

    /// Set or clear the selected counter for row highlighting.
    case selectCounter(UUID?)

    /// Update the delay used by ``CounterAction/incrementAsync(_:)``.
    /// Dispatched from the footer slider in ``ContentView``.
    case setAsyncDelay(TimeInterval)

    /// Feature flags refresh / overrides / exposure actions.
    case featureFlags(FeatureFlagsAction)
}

/// Actions handled by ``CounterReducer``.
nonisolated enum CounterAction: Sendable, Equatable {
    /// Create a new counter with a default name.
    case add

    /// Delete a counter by ID.
    case remove(UUID)

    /// Increment a counter's value by 1.
    case increment(UUID)

    /// Decrement a counter's value by 1 (floors at 0).
    case decrement(UUID)

    /// Increment after the configured `ui.asyncDelay`. Demonstrates the async effect system.
    case incrementAsync(UUID)

    /// Rename a counter. Used by the controlled `TextField` binding.
    case setName(UUID, String)
}
