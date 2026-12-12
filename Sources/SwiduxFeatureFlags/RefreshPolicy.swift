//
//  RefreshPolicy.swift
//  SwiduxFeatureFlags
//

import Foundation

/// Controls how `FeatureFlagsAction.refresh` behaves.
public enum RefreshPolicy: Sendable, Equatable, Hashable {
    /// Every `.refresh` triggers a fetch. No debouncing.
    case manual
    /// Debounce against `lastFetchedAt + minInterval`. Default 5 minutes.
    case automatic(minInterval: Duration)

    /// Default automatic policy: 5-minute debounce.
    public static let automatic: RefreshPolicy = .automatic(minInterval: .seconds(300))
}
