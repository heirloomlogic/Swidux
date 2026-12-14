//
//  AnalyticsState.swift
//  SwiduxAnalytics
//

import Foundation
public import Swidux

/// State slice owned by ``AnalyticsPlugin``.
///
/// Hosted in the app's root state via `@Slice var analytics: AnalyticsState`.
@Swidux
public nonisolated struct AnalyticsState: Sendable, Equatable {
    /// `false`: undo and redo never roll this slice back; consent may only change through `.setOptedOut`, which runs the consent hook.
    public static var restoresOnUndo: Bool { false }

    /// `true` when the user has opted out of analytics. Mapper events are
    /// dropped, explicit `track`/`identify`/`alias` actions become no-ops,
    /// and auto-identify is paused while opted out.
    ///
    /// `internal(set)` prevents host reducers from flipping consent directly
    /// and bypassing ``AnalyticsAction/setOptedOut(_:)``'s consent hook, queue
    /// purge, and `service.reset()`. Seed the initial value through
    /// ``init(isOptedOut:currentScreen:lastIdentifiedUserID:lastIdentifiedProperties:)`` at launch.
    public internal(set) var isOptedOut: Bool = false

    /// The active screen recorded via ``AnalyticsAction/screenView(_:properties:)``
    /// or ``AnalyticsAction/screenEntered(id:_:properties:)`` /
    /// ``AnalyticsAction/screenExited(id:)``, auto-attached as the `screen`
    /// property on subsequent tracked events (unless the event already carries
    /// its own `screen` value).
    public internal(set) var currentScreen: String? = nil

    /// The userID most recently passed to the analytics service via
    /// `identify` (auto or explicit). Compared against the configured
    /// identity keypath each dispatch to detect transitions.
    public internal(set) var lastIdentifiedUserID: String? = nil

    /// The properties most recently passed to `service.identify` (auto or
    /// explicit). Compared against the configured identity's `userProperties`
    /// each dispatch to detect content changes that should re-fire identify.
    public internal(set) var lastIdentifiedProperties: [String: AnalyticsValue] = [:]

    /// Creates an analytics state slice.
    ///
    /// - Parameters:
    ///   - isOptedOut: Initial opt-out state.
    ///   - currentScreen: Initial screen name, or `nil`.
    ///   - lastIdentifiedUserID: Previously identified user ID, or `nil`.
    ///   - lastIdentifiedProperties: Previously identified user properties.
    public init(
        isOptedOut: Bool = false,
        currentScreen: String? = nil,
        lastIdentifiedUserID: String? = nil,
        lastIdentifiedProperties: [String: AnalyticsValue] = [:]
    ) {
        self.isOptedOut = isOptedOut
        self.currentScreen = currentScreen
        self.lastIdentifiedUserID = lastIdentifiedUserID
        self.lastIdentifiedProperties = lastIdentifiedProperties
    }
}

extension AnalyticsState {
    mutating func recordIdentified(userID: String, properties: [String: AnalyticsValue]) {
        lastIdentifiedUserID = userID
        lastIdentifiedProperties = properties
    }

    mutating func clearIdentified() {
        lastIdentifiedUserID = nil
        lastIdentifiedProperties = [:]
    }
}
