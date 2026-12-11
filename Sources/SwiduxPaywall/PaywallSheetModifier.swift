//
//  PaywallSheetModifier.swift
//  SwiduxPaywall
//
//  SwiftUI sheet presentation helpers wired to PaywallStateObserver.isPresented.
//

import Swidux
import SwiftUI

extension View {
    /// Presents a custom paywall sheet when `paywall.isPresented` becomes `true`,
    /// dispatching ``PaywallAction/dismiss`` when the sheet closes.
    ///
    /// This overload binds directly to an explicit key path on the root
    /// observer tree (`store.paywall`), avoiding runtime reflection.
    ///
    /// - Parameters:
    ///   - store: The app's root ``/Swidux/Store``.
    ///   - paywall: Key path to the observed `PaywallStateObserver` slice.
    ///   - toRootAction: Lifts a ``PaywallAction`` into `RootAction`.
    ///   - content: Builder creating the custom paywall view.
    /// - Returns: A view that presents `content` as a modal sheet while
    ///   `paywall.isPresented` is `true`.
    public func paywallSheet<RootState: SwiduxObservable, RootAction, Content: View>(
        store: Store<RootState, RootAction>,
        state paywall: KeyPath<RootState.Observer, PaywallStateObserver>,
        action toRootAction: @escaping @Sendable (PaywallAction) -> RootAction,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        sheet(
            isPresented: store.binding(
                isPresented: paywall.appending(path: \.isPresented),
                dismiss: toRootAction(.dismiss)
            ),
            content: content
        )
    }

    /// Presents a custom paywall sheet driven by `PaywallPlugin`'s slice on
    /// `store`, dispatching ``PaywallAction/dismiss`` when the sheet closes.
    ///
    /// Prefer ``paywallSheet(store:state:action:content:)`` when multiple slices
    /// could exist or to bypass plugin/observer lookup.
    ///
    /// - Parameters:
    ///   - store: The app's root ``/Swidux/Store``.
    ///   - toRootAction: Lifts a ``PaywallAction`` into `RootAction`.
    ///   - content: Builder creating the custom paywall view.
    /// - Returns: A view that presents `content` as a modal sheet while the
    ///   paywall slice's `isPresented` flag is `true`.
    public func paywallSheet<RootState: SwiduxObservable, RootAction, Content: View>(
        store: Store<RootState, RootAction>,
        action toRootAction: @escaping @Sendable (PaywallAction) -> RootAction,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(
            PaywallSheetModifier(
                store: store,
                toRootAction: toRootAction,
                sheetContent: content
            )
        )
    }

    /// Presents a custom paywall sheet driven directly by an observed
    /// `PaywallStateObserver` slice (`store.paywall`).
    ///
    /// - Parameters:
    ///   - paywall: Observed `PaywallStateObserver` slice.
    ///   - onAction: Dispatches a ``PaywallAction`` back into the store.
    ///   - content: Builder creating the custom paywall view.
    /// - Returns: A view that presents `content` as a modal sheet while
    ///   `paywall.isPresented` is `true`.
    public func paywallSheet<Content: View>(
        state paywall: PaywallStateObserver,
        onAction: @escaping (PaywallAction) -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        let isPresented = Binding(
            get: { paywall.isPresented },
            set: { presented in
                if !presented {
                    onAction(.dismiss)
                }
            }
        )
        return sheet(isPresented: isPresented, content: content)
    }
}

private struct PaywallSheetModifier<
    RootState: SwiduxObservable,
    RootAction,
    SheetContent: View
>: ViewModifier {
    let store: Store<RootState, RootAction>
    let toRootAction: @Sendable (PaywallAction) -> RootAction
    @ViewBuilder let sheetContent: () -> SheetContent

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(
                get: { currentIsPresented() },
                set: { presented in
                    if !presented {
                        store.send(toRootAction(.dismiss))
                    }
                }
            ),
            content: sheetContent
        )
    }

    private func currentIsPresented() -> Bool {
        if let observer = findUniquePaywallObserver(in: store.observer) {
            return observer.isPresented
        }
        if let plugin = store.plugins.plugins.lazy
            .compactMap({ $0 as? PaywallPlugin<RootState, RootAction> }).first
        {
            return RootState(observer: store.observer)[keyPath: plugin.stateKeyPath].isPresented
        }
        return false
    }

    private func findUniquePaywallObserver(in root: AnyObject) -> PaywallStateObserver? {
        if let observer = root as? PaywallStateObserver {
            return observer
        }
        var found: PaywallStateObserver?
        var visited: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
        var queue: [AnyObject] = [root]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            for child in Mirror(reflecting: current).children {
                if child.label == "_$observationRegistrar" { continue }
                guard Mirror(reflecting: child.value).displayStyle == .class else { continue }
                let object = child.value as AnyObject
                let id = ObjectIdentifier(object)
                guard visited.insert(id).inserted else { continue }
                if let observer = object as? PaywallStateObserver {
                    if found != nil { return nil }
                    found = observer
                } else {
                    queue.append(object)
                }
            }
        }
        return found
    }
}
