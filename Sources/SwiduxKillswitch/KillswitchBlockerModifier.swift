//
//  KillswitchBlockerModifier.swift
//  SwiduxKillswitch
//
//  View modifier that enforces killswitch blocking at the UI layer.
//

public import Swidux
public import SwiftUI

extension View {
    /// Overlays a non-dismissible blocker when the killswitch verdict is `.blocked`.
    public func killswitchBlocker(
        verdict: KillswitchVerdict,
        onUpdate: (() -> Void)?
    ) -> some View {
        modifier(
            KillswitchBlockerModifier(verdict: verdict) { title, message, hasUpdateURL in
                KillswitchBlockerView(
                    title: title,
                    message: message,
                    onUpdate: hasUpdateURL ? onUpdate : nil
                )
            }
        )
    }

    /// Overlays a custom non-dismissible blocker when the killswitch verdict is `.blocked`.
    public func killswitchBlocker<Blocker: View>(
        verdict: KillswitchVerdict,
        @ViewBuilder blocker: @escaping (_ title: String?, _ message: String?, _ hasUpdateURL: Bool) -> Blocker
    ) -> some View {
        modifier(KillswitchBlockerModifier(verdict: verdict, blocker: blocker))
    }

    /// Overlays a non-dismissible blocker driven by a ``/Swidux/Store``'s
    /// observed `KillswitchStateObserver` slice, wiring the Update action to
    /// ``KillswitchAction/openUpdateURL``.
    public func killswitchBlocker<RootState, RootAction: Sendable>(
        store: Store<RootState, RootAction>,
        state killswitch: KeyPath<RootState.Observer, KillswitchStateObserver>,
        action: @escaping (KillswitchAction) -> RootAction
    ) -> some View {
        modifier(
            StoreKillswitchBlockerModifier(store: store, killswitch: killswitch) {
                title, message, hasUpdateURL in
                KillswitchBlockerView(
                    title: title,
                    message: message,
                    onUpdate: hasUpdateURL ? { store.send(action(.openUpdateURL)) } : nil
                )
            }
        )
    }

    /// Overlays a custom non-dismissible blocker driven by a
    /// ``/Swidux/Store``'s observed `KillswitchStateObserver` slice.
    public func killswitchBlocker<RootState, RootAction: Sendable, Blocker: View>(
        store: Store<RootState, RootAction>,
        state killswitch: KeyPath<RootState.Observer, KillswitchStateObserver>,
        action: @escaping (KillswitchAction) -> RootAction,
        @ViewBuilder blocker:
            @escaping (
                _ title: String?,
                _ message: String?,
                _ onUpdate: (() -> Void)?
            ) -> Blocker
    ) -> some View {
        modifier(
            StoreKillswitchBlockerModifier(store: store, killswitch: killswitch) {
                title, message, hasUpdateURL in
                blocker(
                    title,
                    message,
                    hasUpdateURL ? { store.send(action(.openUpdateURL)) } : nil
                )
            }
        )
    }
}

struct StoreKillswitchBlockerModifier<
    RootState: SwiduxObservable,
    RootAction: Sendable,
    Blocker: View
>: ViewModifier {
    let store: Store<RootState, RootAction>
    let killswitch: KeyPath<RootState.Observer, KillswitchStateObserver>
    @ViewBuilder let blocker: (_ title: String?, _ message: String?, _ hasUpdateURL: Bool) -> Blocker

    private var supportsUpdateURLAction: Bool {
        if let plugin = store.plugins.first(where: { $0 is KillswitchPlugin<RootState, RootAction> })
            as? KillswitchPlugin<RootState, RootAction>
        {
            return plugin.canOpenUpdateURL
        }
        #if os(watchOS)
        return false
        #else
        return true
        #endif
    }

    func body(content: Content) -> some View {
        content.modifier(
            KillswitchBlockerModifier(
                verdict: store.observer[keyPath: killswitch].verdict,
                canOpenUpdateURL: supportsUpdateURLAction,
                blocker: blocker
            )
        )
    }
}

struct KillswitchBlockerModifier<Blocker: View>: ViewModifier {
    let verdict: KillswitchVerdict
    var canOpenUpdateURL: Bool = true
    @ViewBuilder let blocker: (_ title: String?, _ message: String?, _ hasUpdateURL: Bool) -> Blocker

    func body(content: Content) -> some View {
        content
            .disabled(verdict.isBlocked)
            .accessibilityHidden(verdict.isBlocked)
            .allowsHitTesting(!verdict.isBlocked)
            .overlay {
                if case .blocked(let title, let message, _) = verdict {
                    // Offer the Update button only for URLs the plugin can
                    // actually open — a remote config with a disallowed scheme
                    // (or watchOS without a custom openURL) must not render a
                    // dead button on a non-dismissible blocker.
                    blocker(title, message, canOpenUpdateURL && verdict.openableUpdateURL != nil)
                        .accessibilityAddTraits(.isModal)
                }
            }
    }
}

struct KillswitchBlockerView: View {
    let title: String?
    let message: String?
    let onUpdate: (() -> Void)?

    #if os(watchOS)
    private let horizontalPadding: CGFloat = 12
    private let verticalPadding: CGFloat = 8
    #else
    private let horizontalPadding: CGFloat = 32
    private let verticalPadding: CGFloat = 16
    #endif

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.regularMaterial)
                .ignoresSafeArea()

            ScrollView {
                ZStack {
                    Color.clear
                        .containerRelativeFrame(.vertical)
                    VStack(spacing: 16) {
                        Text(title ?? "Update Required")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)

                        Text(message ?? "This version is no longer supported.")
                            .font(.body)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                    .frame(maxWidth: .infinity)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let onUpdate {
                    Button(action: onUpdate) {
                        Text("Update")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityHint("Opens the update page in your browser or App Store")
                    .padding(.horizontal, horizontalPadding)
                    .padding(.vertical, verticalPadding)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
    }
}
