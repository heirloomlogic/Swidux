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
        modifier(
            TrackScreenModifier(
                store: store,
                name: name,
                properties: properties,
                toRootAction: toRootAction
            )
        )
    }
}

private struct TrackScreenModifier<RootState: SwiduxObservable, RootAction: Sendable>: ViewModifier {
    let store: Store<RootState, RootAction>
    let name: String
    let properties: [String: AnalyticsValue]
    let toRootAction: (AnalyticsAction) -> RootAction

    @SwiftUI.State private var gate = ScreenVisibilityGate()

    func body(content: Content) -> some View {
        let trigger = ScreenTrigger(
            storeID: ObjectIdentifier(store),
            name: name,
            properties: properties
        )
        content
            .onAppear {
                store.send(toRootAction(gate.onAppear(name: name, properties: properties)))
            }
            .onDisappear {
                gate.onDisappear()
            }
            .onChange(of: trigger) { _, next in
                guard let action = gate.onChange(trigger: next) else { return }
                store.send(toRootAction(action))
            }
    }
}

struct ScreenVisibilityGate: Equatable {
    private(set) var isVisible = false

    mutating func onAppear(name: String, properties: [String: AnalyticsValue]) -> AnalyticsAction {
        isVisible = true
        return .screenView(name, properties: properties)
    }

    mutating func onDisappear() {
        isVisible = false
    }

    func onChange(trigger: ScreenTrigger) -> AnalyticsAction? {
        guard isVisible else { return nil }
        return .screenView(trigger.name, properties: trigger.properties)
    }
}

struct ScreenTrigger: Equatable {
    let storeID: ObjectIdentifier
    let name: String
    let properties: [String: AnalyticsValue]
}
