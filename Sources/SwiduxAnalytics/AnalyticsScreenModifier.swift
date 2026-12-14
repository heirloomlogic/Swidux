//
//  AnalyticsScreenModifier.swift
//  SwiduxAnalytics
//
//  SwiftUI view modifier for declarative screen-view analytics tracking.
//

import Foundation
public import Swidux
public import SwiftUI

extension View {
    /// Dispatches ``AnalyticsAction/screenEntered(id:_:properties:)`` when this
    /// view appears or updates while mounted, and
    /// ``AnalyticsAction/screenExited(id:)`` when it disappears so dismissing
    /// a modal presentation restores the underlying screen.
    ///
    /// - Parameters:
    ///   - name: Screen name passed to ``AnalyticsAction/screenEntered(id:_:properties:)``.
    ///   - properties: Optional metadata attached to the `"screen_view"` event.
    ///   - store: Host app's ``/Swidux/Store``.
    ///   - toRootAction: Lifts an ``AnalyticsAction`` into `RootAction`.
    /// - Returns: A view that records a screen view on appearance and transitions.
    public func trackScreen<RootState: SwiduxObservable, RootAction: Sendable>(
        _ name: String,
        properties: [String: AnalyticsValue] = [:],
        store: Store<RootState, RootAction>,
        action toRootAction: @escaping @MainActor (AnalyticsAction) -> RootAction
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
    let toRootAction: @MainActor (AnalyticsAction) -> RootAction

    @SwiftUI.State private var gate = ScreenVisibilityGate()
    @SwiftUI.State private var activeStoreExit: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        let storeID = ObjectIdentifier(store)
        let trigger = ScreenTrigger(
            storeID: storeID,
            name: name,
            properties: properties
        )
        content
            .onAppear {
                let previousStoreID = gate.activeTrigger?.storeID
                guard
                    let action = gate.onAppear(
                        storeID: storeID,
                        name: name,
                        properties: properties
                    )
                else { return }
                if let previousStoreID, previousStoreID != storeID {
                    activeStoreExit?()
                }
                activeStoreExit = makeExitHandler(for: store, screenID: gate.screenID)
                store.send(toRootAction(action))
            }
            .onDisappear {
                guard let action = gate.onDisappear() else { return }
                if let exit = activeStoreExit {
                    exit()
                    activeStoreExit = nil
                } else {
                    store.send(toRootAction(action))
                }
            }
            .onChange(of: trigger) { old, next in
                guard let action = gate.onChange(trigger: next) else { return }
                if old.storeID != next.storeID {
                    activeStoreExit?()
                }
                activeStoreExit = makeExitHandler(for: store, screenID: gate.screenID)
                store.send(toRootAction(action))
            }
    }

    private func makeExitHandler(
        for targetStore: Store<RootState, RootAction>,
        screenID: UUID
    ) -> @MainActor () -> Void {
        let lift = toRootAction
        return { [weak targetStore] in
            targetStore?.send(lift(.screenExited(id: screenID)))
        }
    }
}

struct ScreenVisibilityGate: Equatable {
    private(set) var screenID: UUID
    private(set) var isVisible = false
    private(set) var activeTrigger: ScreenTrigger?
    private var hasAppearedOnce = false

    init(screenID: UUID = UUID()) {
        self.screenID = screenID
    }

    mutating func onAppear(
        storeID: ObjectIdentifier,
        name: String,
        properties: [String: AnalyticsValue]
    ) -> AnalyticsAction? {
        let nextTrigger = ScreenTrigger(storeID: storeID, name: name, properties: properties)
        if isVisible {
            guard activeTrigger != nextTrigger else { return nil }
        } else if hasAppearedOnce {
            screenID = UUID()
        }
        hasAppearedOnce = true
        isVisible = true
        activeTrigger = nextTrigger
        return .screenEntered(id: screenID, name, properties: properties)
    }

    mutating func onDisappear() -> AnalyticsAction? {
        guard isVisible else { return nil }
        isVisible = false
        activeTrigger = nil
        return .screenExited(id: screenID)
    }

    mutating func onChange(trigger: ScreenTrigger) -> AnalyticsAction? {
        guard isVisible, trigger != activeTrigger else { return nil }
        if activeTrigger?.storeID != trigger.storeID {
            screenID = UUID()
        }
        activeTrigger = trigger
        return .screenEntered(id: screenID, trigger.name, properties: trigger.properties)
    }
}

struct ScreenTrigger: Equatable {
    let storeID: ObjectIdentifier
    let name: String
    let properties: [String: AnalyticsValue]
}
