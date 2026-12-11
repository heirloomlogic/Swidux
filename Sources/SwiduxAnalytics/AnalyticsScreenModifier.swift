//
//  AnalyticsScreenModifier.swift
//  SwiduxAnalytics
//
//  SwiftUI view modifier for declarative screen-view analytics tracking.
//

import Swidux
import SwiftUI

extension View {
    /// Dispatches ``AnalyticsAction/screenView(_:properties:)`` when this view
    /// appears.
    ///
    /// - Parameters:
    ///   - name: Screen name passed to `AnalyticsAction.screenView(_:properties:)`.
    ///   - properties: Optional metadata attached to the `screen_view` event.
    ///   - store: Host app's ``/Swidux/Store``.
    ///   - toRootAction: Lifts an ``AnalyticsAction`` into `RootAction`.
    /// - Returns: A view that records a screen view on appearance.
    public func trackScreen<RootState: SwiduxObservable, RootAction: Sendable>(
        _ name: String,
        properties: [String: AnalyticsValue] = [:],
        store: Store<RootState, RootAction>,
        action toRootAction: @escaping (AnalyticsAction) -> RootAction
    ) -> some View {
        onAppear {
            store.send(toRootAction(.screenView(name, properties: properties)))
        }
    }
}
