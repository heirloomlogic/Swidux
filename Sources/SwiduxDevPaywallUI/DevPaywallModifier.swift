//
//  DevPaywallModifier.swift
//  SwiduxDevPaywallUI
//

import SwiduxPaywall
import SwiftUI

extension View {
    /// Presents a basic developer/QA paywall sheet driven by `state.isPresented`.
    ///
    /// The sheet's buttons drive `service` directly, so simulated entitlement
    /// changes flow back through the real `PaywallPlugin` pipeline.
    ///
    /// Adopting a real provider changes this call site. Provider modifiers
    /// take no `service` argument and have their own names. The RevenueCat
    /// adapter spells its modifier `.revenueCatPaywall(state:send:)` through
    /// release 1.1.0 and `.revenueCatPaywallAndCustomerCenter(state:onAction:)`
    /// in later releases. See "Moving to a real provider" in the Paywall Plugin
    /// Reference.
    ///
    /// Pass the *same* ``/SwiduxPaywall/SimulatedPaywallService`` instance you handed to
    /// `Store.configured()`.
    ///
    /// - Parameters:
    ///   - state: The current `PaywallState` (read from the store).
    ///   - service: The shared simulated paywall service to drive.
    ///   - onAction: Dispatches a `PaywallAction` back into the store.
    /// - Returns: A view that presents the debug paywall sheet.
    public func devPaywall(
        state: PaywallState,
        service: SimulatedPaywallService,
        onAction: @escaping (PaywallAction) -> Void
    ) -> some View {
        let isPresented = Binding(
            get: { state.isPresented },
            set: { if !$0 { onAction(.dismiss) } }
        )
        return devPaywallSheet(isPresented: isPresented) {
            DevPaywallView(state: state, service: service, onAction: onAction)
        }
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
        onAction: @escaping (PaywallAction) -> Void
    ) -> some View {
        let isPresented = Binding(
            get: { state.isPresented },
            set: { if !$0 { onAction(.dismiss) } }
        )
        return devPaywallSheet(isPresented: isPresented) {
            DevPaywallView(state: state, service: service, onAction: onAction)
        }
    }

    private func devPaywallSheet(
        isPresented: Binding<Bool>,
        content: @escaping () -> DevPaywallView
    ) -> some View {
        sheet(isPresented: isPresented) {
            content()
                #if os(macOS)
            .frame(minWidth: 400, minHeight: 600)
                #endif
        }
    }
}

/// A bare-bones debug paywall: status readout, entitlement toggles,
/// real restore/refresh flows, and QA failure/latency toggles.
public struct DevPaywallView: View {
    private enum StateSource {
        case snapshot(PaywallState)
        case observer(PaywallStateObserver)

        @MainActor var isPro: Bool {
            switch self {
            case .snapshot(let state):
                state.isPro
            case .observer(let observer):
                observer.isPro
            }
        }

        @MainActor var hasPermanentLicense: Bool {
            switch self {
            case .snapshot(let state):
                state.hasPermanentLicense
            case .observer(let observer):
                observer.hasPermanentLicense
            }
        }

        @MainActor var trial: TrialStatus {
            switch self {
            case .snapshot(let state):
                state.trial
            case .observer(let observer):
                observer.trial
            }
        }

        @MainActor var isGateSatisfied: Bool {
            switch self {
            case .snapshot(let state):
                state.isGateSatisfied
            case .observer(let observer):
                observer.isGateSatisfied
            }
        }

        @MainActor var requestedReason: String? {
            switch self {
            case .snapshot(let state):
                state.requestedReason
            case .observer(let observer):
                observer.requestedReason
            }
        }

        @MainActor var isLoading: Bool {
            switch self {
            case .snapshot(let state):
                state.isLoading
            case .observer(let observer):
                observer.isLoading
            }
        }

        @MainActor var error: String? {
            switch self {
            case .snapshot(let state):
                state.error
            case .observer(let observer):
                observer.error
            }
        }
    }

    private let state: StateSource
    private let service: SimulatedPaywallService
    private let onAction: (PaywallAction) -> Void

    @State private var restoreShouldFail = false
    @State private var refreshShouldFail = false
    @State private var delaySeconds = 0.0
    @State private var editedRestoreFail = false
    @State private var editedRefreshFail = false
    @State private var editedDelay = false

    /// Creates the debug paywall view from a `PaywallState` value.
    public init(
        state: PaywallState,
        service: SimulatedPaywallService,
        onAction: @escaping (PaywallAction) -> Void
    ) {
        self.state = .snapshot(state)
        self.service = service
        self.onAction = onAction
    }

    /// Creates the debug paywall view from an observed `PaywallStateObserver` slice.
    public init(
        state: PaywallStateObserver,
        service: SimulatedPaywallService,
        onAction: @escaping (PaywallAction) -> Void
    ) {
        self.state = .observer(state)
        self.service = service
        self.onAction = onAction
    }

    /// The debug paywall content: header, status, entitlement toggles, flows, QA toggles.
    public var body: some View {
        VStack(spacing: 0) {
            header
            List {
                Section {
                    LabeledContent("Reason", value: state.requestedReason ?? "—")
                        .accessibilityValue(state.requestedReason ?? "None")
                    LabeledContent("Gate satisfied", value: state.isGateSatisfied ? "Yes" : "No")
                    LabeledContent("Trial", value: trialSummary)
                    LabeledContent("Loading", value: state.isLoading ? "Yes" : "No")
                    LabeledContent("Error", value: state.error ?? "—")
                        .accessibilityValue(state.error ?? "None")
                }

                Section("Entitlements") {
                    Toggle("Pro", isOn: isProBinding)
                    Toggle("Permanent license", isOn: permanentLicenseBinding)
                    Button {
                        Task { await service.grantTrial() }
                    } label: {
                        Label("Start trial", systemImage: "gift")
                    }
                    Button {
                        Task { await service.expireTrial() }
                    } label: {
                        Label("Expire trial", systemImage: "hourglass.bottomhalf.filled")
                    }
                }

                Section("Flows") {
                    Button {
                        onAction(.restorePurchases)
                    } label: {
                        Label("Restore purchases", systemImage: "arrow.clockwise")
                    }
                    Button {
                        onAction(.refreshCustomerInfo)
                    } label: {
                        Label("Refresh customer info", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                Section("QA simulation") {
                    Toggle("Restore fails", isOn: restoreShouldFailBinding)
                    Toggle("Refresh fails", isOn: refreshShouldFailBinding)
                    Stepper(
                        "Artificial delay: \(delaySeconds, specifier: "%.1f")s",
                        value: delaySecondsBinding,
                        in: 0...5,
                        step: 0.5
                    )
                }
            }
        }
        .task {
            async let restore = service.restoreShouldFail
            async let refresh = service.refreshShouldFail
            async let delay = service.artificialDelay
            let (nextRestore, nextRefresh, nextDelay) = await (restore, refresh, delay)
            if !editedRestoreFail { restoreShouldFail = nextRestore }
            if !editedRefreshFail { refreshShouldFail = nextRefresh }
            if !editedDelay { delaySeconds = max(0, Self.seconds(of: nextDelay)) }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Status")
                .font(.largeTitle)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                onAction(.dismiss)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 12)
    }

    // No `store.binding(_:sending:)` here: toggles drive the simulation surface
    // on `SimulatedPaywallService` rather than dispatching a `PaywallAction`.
    private var isProBinding: Binding<Bool> {
        Binding(
            get: { state.isPro },
            set: { newValue in
                Task { await service.setPro(newValue) }
            }
        )
    }

    private var permanentLicenseBinding: Binding<Bool> {
        Binding(
            get: { state.hasPermanentLicense },
            set: { newValue in
                Task { await service.setPermanentLicense(newValue) }
            }
        )
    }

    private var restoreShouldFailBinding: Binding<Bool> {
        Binding(
            get: { restoreShouldFail },
            set: { newValue in
                editedRestoreFail = true
                restoreShouldFail = newValue
                Task { await service.setRestoreShouldFail(newValue) }
            }
        )
    }

    private var refreshShouldFailBinding: Binding<Bool> {
        Binding(
            get: { refreshShouldFail },
            set: { newValue in
                editedRefreshFail = true
                refreshShouldFail = newValue
                Task { await service.setRefreshShouldFail(newValue) }
            }
        )
    }

    private var delaySecondsBinding: Binding<Double> {
        Binding(
            get: { delaySeconds },
            set: { newValue in
                editedDelay = true
                delaySeconds = newValue
                Task { await service.setArtificialDelay(.seconds(newValue)) }
            }
        )
    }

    private var trialSummary: String {
        switch state.trial {
        case .none:
            "—"
        case .active:
            if let days = state.trial.daysRemaining {
                "Active (\(days)d left)"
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
