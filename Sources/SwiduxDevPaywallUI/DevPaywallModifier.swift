//
//  DevPaywallModifier.swift
//  SwiduxDevPaywallUI
//

public import Swidux
public import SwiduxPaywall
public import SwiftUI

extension View {
    /// Presents a basic developer/QA paywall sheet driven by `store`'s
    /// `PaywallStateObserver` slice.
    ///
    /// Pass the *same* ``SimulatedPaywallService`` instance handed to
    /// ``/SwiduxPaywall/PaywallPlugin``.
    ///
    /// - Parameters:
    ///   - store: The app's root ``/Swidux/Store``.
    ///   - paywall: Key path to the observed `PaywallStateObserver` slice.
    ///   - service: The shared simulated paywall service to drive.
    ///   - toRootAction: Lifts a ``/SwiduxPaywall/PaywallAction`` into `RootAction`.
    /// - Returns: A view that presents the debug paywall sheet while
    ///   `paywall.isPresented` is `true`.
    public func devPaywall<RootState: SwiduxObservable, RootAction: Sendable>(
        store: Store<RootState, RootAction>,
        state paywall: KeyPath<RootState.Observer, PaywallStateObserver>,
        service: SimulatedPaywallService,
        action toRootAction: @escaping @MainActor (PaywallAction) -> RootAction
    ) -> some View {
        modifier(
            DevPaywallStoreSheet(
                store: store,
                paywall: paywall,
                service: service,
                toRootAction: toRootAction
            )
        )
    }

    /// Presents a basic developer/QA paywall sheet driven by an observed
    /// `PaywallStateObserver` slice (`store.paywall`).
    ///
    /// Pass `store.paywall` directly when `PaywallState` is mounted via `@Slice`;
    /// the sheet observes live entitlement, loading, and error updates while open.
    ///
    /// - Parameters:
    ///   - state: The observed `PaywallStateObserver` slice from the store.
    ///   - service: The shared simulated paywall service to drive.
    ///   - onAction: Dispatches a `PaywallAction` back into the store.
    /// - Returns: A view that presents the debug paywall sheet.
    public func devPaywall(
        state: PaywallStateObserver,
        service: SimulatedPaywallService,
        onAction: @escaping @MainActor (PaywallAction) -> Void
    ) -> some View {
        let isPresented = PaywallSheetBinding.make(for: state) { onAction(.dismiss) }
        return sheet(isPresented: isPresented) {
            DevPaywallView(state: state, service: service, onAction: onAction)
                #if os(macOS)
            .frame(minWidth: 400, minHeight: 600)
                #endif
        }
    }
}

private struct DevPaywallStoreSheet<RootState: SwiduxObservable, RootAction: Sendable>: ViewModifier {
    let store: Store<RootState, RootAction>
    let paywall: KeyPath<RootState.Observer, PaywallStateObserver>
    let service: SimulatedPaywallService
    let toRootAction: @MainActor (PaywallAction) -> RootAction

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: store.binding(
                isPresented: paywall.appending(path: \.isPresented),
                dismiss: toRootAction(.dismiss)
            )
        ) {
            DevPaywallView(
                state: store.observer[keyPath: paywall],
                service: service,
                onAction: { store.send(toRootAction($0)) }
            )
            #if os(macOS)
            .frame(minWidth: 400, minHeight: 600)
            #endif
        }
    }
}

/// A bare-bones debug paywall: status readout, entitlement toggles,
/// real restore/refresh flows, and QA failure/latency toggles.
public struct DevPaywallView: View {
    private let state: PaywallStateObserver
    private let service: SimulatedPaywallService
    private let onAction: @MainActor (PaywallAction) -> Void

    @State private var restoreShouldFail = false
    @State private var refreshShouldFail = false
    @State private var delaySeconds = 0.0
    @State private var editedRestoreFail = false
    @State private var editedRefreshFail = false
    @State private var editedDelay = false
    @State private var pendingServiceTask: Task<Void, Never>?

    /// Creates the debug paywall view from an observed `PaywallStateObserver` slice.
    public init(
        state: PaywallStateObserver,
        service: SimulatedPaywallService,
        onAction: @escaping @MainActor (PaywallAction) -> Void
    ) {
        self.state = state
        self.service = service
        self.onAction = onAction
    }

    /// The debug paywall content: header, status, entitlement toggles, flows, QA toggles.
    public var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Reason", value: state.requestedReason ?? "—")
                        .accessibilityValue(state.requestedReason ?? "None")
                    LabeledContent("Gate satisfied", value: state.isGateSatisfied ? "Yes" : "No")
                    LabeledContent("Paid", value: state.isPaid ? "Yes" : "No")
                    LabeledContent("Pro", value: state.isPro ? "Yes" : "No")
                    LabeledContent("Lifetime", value: state.hasPermanentLicense ? "Yes" : "No")
                    LabeledContent(
                        "Billing grace",
                        value: state.isInBillingGracePeriod ? "Yes" : "No"
                    )
                    LabeledContent("Trial", value: trialSummary)
                        .accessibilityValue(trialAccessibilityValue)
                    LabeledContent("Loading", value: state.isLoading ? "Yes" : "No")
                    LabeledContent("Error", value: state.error ?? "—")
                        .accessibilityValue(state.error ?? "None")
                }

                Section("Entitlements") {
                    Toggle("Pro", isOn: isProBinding)
                        .frame(minHeight: 44)
                        .accessibilityHint("Toggles simulated Pro subscription access")
                    Toggle("Permanent license", isOn: permanentLicenseBinding)
                        .frame(minHeight: 44)
                        .accessibilityHint("Toggles simulated lifetime unlock")
                    Toggle("Billing grace period", isOn: billingGracePeriodBinding)
                        .frame(minHeight: 44)
                        .accessibilityHint("Toggles simulated subscription billing grace period")
                    Button {
                        enqueueMutation { await $0.grantTrial() }
                    } label: {
                        Label("Start trial", systemImage: "gift")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Starts a 14-day simulated free trial")
                    Button {
                        enqueueMutation { await $0.expireTrial() }
                    } label: {
                        Label("Expire trial", systemImage: "hourglass.bottomhalf.filled")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Marks the simulated trial as expired")
                    Button {
                        enqueueMutation { await $0.setTrial(.none) }
                    } label: {
                        Label("Clear trial", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Clears the simulated trial back to none")
                    Button(role: .destructive) {
                        enqueueMutation { await $0.setFree() }
                    } label: {
                        Label("Reset to free", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Clears Pro, permanent license, and trial entitlements")
                }

                Section("Flows") {
                    Button {
                        onAction(.restorePurchases)
                    } label: {
                        Label("Restore purchases", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Runs restore purchases through PaywallPlugin")
                    Button {
                        onAction(.refreshCustomerInfo)
                    } label: {
                        Label("Refresh customer info", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityHint("Refreshes entitlement status from the service")
                }

                Section("QA simulation") {
                    Toggle("Restore fails", isOn: restoreShouldFailBinding)
                        .frame(minHeight: 44)
                        .accessibilityHint("Simulates errors on restorePurchases")
                    Toggle("Refresh fails", isOn: refreshShouldFailBinding)
                        .frame(minHeight: 44)
                        .accessibilityHint("Simulates errors on customerInfo")
                    #if os(tvOS)
                    let delayOptions = Set([0.0, 0.5, 1.0, 2.0, 5.0, delaySeconds].filter { $0 >= 0 }).sorted()
                    Picker("Artificial delay", selection: delaySecondsBinding) {
                        ForEach(delayOptions, id: \.self) { seconds in
                            Text("\(seconds, specifier: "%.1f")s")
                                .accessibilityLabel("\(seconds, specifier: "%.1f") seconds")
                                .tag(seconds)
                        }
                    }
                    .accessibilityLabel("Artificial delay")
                    .accessibilityValue("\(delaySeconds, specifier: "%.1f") seconds")
                    .accessibilityHint("Adjusts simulated network latency")
                    #else
                    Stepper(
                        "Artificial delay: \(delaySeconds, specifier: "%.1f")s",
                        value: delaySecondsBinding,
                        in: 0...5,
                        step: 0.5
                    )
                    .frame(minHeight: 44)
                    .accessibilityLabel("Artificial delay")
                    .accessibilityValue("\(delaySeconds, specifier: "%.1f") seconds")
                    .accessibilityHint("Adjusts simulated network latency")
                    #endif
                }
            }
            .navigationTitle("Status")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        onAction(.dismiss)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary)
                    }
                    #if !os(tvOS) && !os(watchOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
                    .accessibilityLabel("Close")
                    .accessibilityHint("Dismisses the simulated paywall")
                }
            }
        }
        .task(id: ObjectIdentifier(service)) {
            editedRestoreFail = false
            editedRefreshFail = false
            editedDelay = false
            async let restore = service.restoreShouldFail
            async let refresh = service.refreshShouldFail
            async let delay = service.artificialDelay
            let (nextRestore, nextRefresh, nextDelay) = await (restore, refresh, delay)
            guard !Task.isCancelled else { return }
            if !editedRestoreFail { restoreShouldFail = nextRestore }
            if !editedRefreshFail { refreshShouldFail = nextRefresh }
            if !editedDelay { delaySeconds = max(0, Self.seconds(of: nextDelay)) }
        }
    }

    private func enqueueMutation(_ operation: @escaping @Sendable (SimulatedPaywallService) async -> Void) {
        let service = self.service
        let previous = pendingServiceTask
        pendingServiceTask = Task {
            _ = await previous?.result
            await operation(service)
        }
    }

    // No `store.binding(_:sending:)` here: toggles drive the simulation surface
    // on `SimulatedPaywallService` rather than dispatching a `PaywallAction`.
    private var isProBinding: Binding<Bool> {
        Binding(
            get: { state.isPro },
            set: { newValue in
                enqueueMutation { await $0.setPro(newValue) }
            }
        )
    }

    private var permanentLicenseBinding: Binding<Bool> {
        Binding(
            get: { state.hasPermanentLicense },
            set: { newValue in
                enqueueMutation { await $0.setPermanentLicense(newValue) }
            }
        )
    }

    private var billingGracePeriodBinding: Binding<Bool> {
        Binding(
            get: { state.isInBillingGracePeriod },
            set: { newValue in
                enqueueMutation { await $0.setBillingGracePeriod(newValue) }
            }
        )
    }

    private var restoreShouldFailBinding: Binding<Bool> {
        Binding(
            get: { restoreShouldFail },
            set: { newValue in
                editedRestoreFail = true
                restoreShouldFail = newValue
                enqueueMutation { await $0.setRestoreShouldFail(newValue) }
            }
        )
    }

    private var refreshShouldFailBinding: Binding<Bool> {
        Binding(
            get: { refreshShouldFail },
            set: { newValue in
                editedRefreshFail = true
                refreshShouldFail = newValue
                enqueueMutation { await $0.setRefreshShouldFail(newValue) }
            }
        )
    }

    private var delaySecondsBinding: Binding<Double> {
        Binding(
            get: { delaySeconds },
            set: { newValue in
                editedDelay = true
                delaySeconds = newValue
                enqueueMutation { await $0.setArtificialDelay(.seconds(newValue)) }
            }
        )
    }

    private var trialSummary: String {
        Self.trialSummary(for: state.trial)
    }

    private var trialAccessibilityValue: String {
        Self.trialAccessibilityValue(for: state.trial)
    }

    static func trialSummary(for trial: TrialStatus, now: Date = Date()) -> String {
        switch trial {
        case .none:
            "—"
        case .active:
            if let days = trial.daysRemaining(from: now) {
                "Active (\(days)d left)"
            } else {
                "Active"
            }
        case .expired:
            "Expired"
        }
    }

    static func trialAccessibilityValue(for trial: TrialStatus, now: Date = Date()) -> String {
        switch trial {
        case .none:
            "None"
        case .active:
            if let days = trial.daysRemaining(from: now) {
                days == 1 ? "Active, 1 day left" : "Active, \(days) days left"
            } else {
                "Active"
            }
        case .expired:
            "Expired"
        }
    }

    private static func seconds(of delay: Duration) -> Double {
        let components = delay.components
        return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}

#Preview {
    DevPaywallView(
        state: PaywallState.makeObserver(from: PaywallState(requestedReason: "Export PDF")),
        service: SimulatedPaywallService(),
        onAction: { _ in }
    )
}
