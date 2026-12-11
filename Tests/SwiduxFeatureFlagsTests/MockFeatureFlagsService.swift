//
//  MockFeatureFlagsService.swift
//  SwiduxFeatureFlagsTests
//

import Foundation
import Synchronization

@testable import SwiduxFeatureFlags

/// A custom service whose fetch never returns and ignores cancellation, like
/// an SDK call against an endpoint that never answers.
actor HangingFeatureFlagsService: FeatureFlagsService {
    /// Held, never resumed — dropping them would trip the leak checker.
    private var parked: [CheckedContinuation<Void, Never>] = []

    func fetch() async throws -> FeatureFlagsConfig {
        await withCheckedContinuation { parked.append($0) }
        return .empty
    }
}

/// Test-only service that returns a preconfigured config or throws.
final class MockFeatureFlagsService: FeatureFlagsService, Sendable {
    enum Outcome: Sendable {
        case success(FeatureFlagsConfig)
        case failure(any Error)
    }

    private struct State {
        var outcome: Outcome
        var fetchCount = 0
    }

    private let state: Mutex<State>

    var outcome: Outcome {
        get { state.withLock { $0.outcome } }
        set { state.withLock { $0.outcome = newValue } }
    }

    var fetchCount: Int {
        state.withLock { $0.fetchCount }
    }

    init(outcome: Outcome) {
        self.state = Mutex(State(outcome: outcome))
    }

    func fetch() async throws -> FeatureFlagsConfig {
        let outcome = state.withLock { state -> Outcome in
            state.fetchCount += 1
            return state.outcome
        }
        switch outcome {
        case .success(let config): return config
        case .failure(let error): throw error
        }
    }
}
