//
//  PaywallSheetModifier.swift
//  SwiduxPaywall
//
//  SwiftUI sheet presentation helpers wired to PaywallStateObserver.isPresented.
//

public import Swidux
public import SwiftUI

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
    public func paywallSheet<RootState: SwiduxObservable, RootAction: Sendable, Content: View>(
        store: Store<RootState, RootAction>,
        state paywall: KeyPath<RootState.Observer, PaywallStateObserver>,
        action toRootAction: @escaping @MainActor (PaywallAction) -> RootAction,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View {
        sheet(
            isPresented: store.binding(
                isPresented: paywall.appending(path: \.isPresented),
                dismiss: toRootAction(.dismiss)
            ),
            content: content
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
        onAction: @escaping @MainActor (PaywallAction) -> Void,
        @ViewBuilder content: @escaping @MainActor () -> Content
    ) -> some View {
        sheet(
            isPresented: PaywallSheetBinding.make(for: paywall) { onAction(.dismiss) },
            content: content
        )
    }
}

/// Shared guarded sheet binding preventing redundant `.dismiss` dispatches
/// once `PaywallStateObserver.isPresented` is already `false`.
package enum PaywallSheetBinding {
    @MainActor
    package static func make(
        for paywall: PaywallStateObserver,
        onDismiss: @escaping @MainActor () -> Void
    ) -> Binding<Bool> {
        Binding(
            get: { paywall.isPresented },
            set: { presented in
                if !presented, paywall.isPresented {
                    onDismiss()
                }
            }
        )
    }
}
