//
//  AnalyticsScreenModifier.swift
//  SwiduxAnalytics
//
//  SwiftUI view modifier for declarative screen-view analytics tracking.
//

public import Swidux
public import SwiftUI

extension View {
    /// Dispatches ``AnalyticsAction/screenView(_:properties:)`` when this view
    /// appears and whenever `name` or `properties` changes while mounted.
    ///
    /// - Parameters:
    ///   - name: Screen name passed to `AnalyticsAction.screenView(_:properties:)`.
    ///   - properties: Optional metadata attached to the `screen_view` event.
    ///   - store: Host app's ``/Swidux/Store``.
    ///   - toRootAction: Lifts an ``AnalyticsAction`` into `RootAction`.
    /// - Returns: A view that records a screen view on appearance and transitions.
    public func trackScreen<RootState: SwiduxObservable, RootAction: Sendable>(
        _ name: String,
        properties: [String: AnalyticsValue] = [:],
        store: Store<RootState, RootAction>,
        action toRootAction: @escaping (AnalyticsAction) -> RootAction
    ) -> some View {
        let trigger = ScreenTrigger(name: name, properties: properties)
        return onAppear {
            store.send(toRootAction(.screenView(name, properties: properties)))
        }
        .onChange(of: trigger) { _, next in
            store.send(toRootAction(.screenView(next.name, properties: next.properties)))
        }
    }
}

private struct ScreenTrigger: Equatable {
    let name: String
    let properties: [String: AnalyticsValue]
}
