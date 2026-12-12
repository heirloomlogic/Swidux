//
//  DevPaywallUITests.swift
//  SwiduxDevPaywallUITests
//

import Swidux
import SwiduxPaywall
import SwiftUI
import Testing

@testable import SwiduxDevPaywallUI

@Swidux
private nonisolated struct DevPaywallHostState: Equatable, Sendable {
    @Slice var paywall: PaywallState = .init()
}

private enum DevPaywallHostAction: Sendable {
    case paywall(PaywallAction)
}

@Suite("SwiduxDevPaywallUI")
@MainActor
struct DevPaywallUITests {
    @Test("DevPaywallView is constructible with an observed PaywallStateObserver slice")
    func devPaywallViewConstructs() {
        let service = SimulatedPaywallService()
        let observer = PaywallState.makeObserver(from: PaywallState())
        _ = DevPaywallView(
            state: observer,
            service: service,
            onAction: { _ in }
        )
    }

    @Test("the .devPaywall(store:state:service:action:) modifier applies cleanly")
    func devPaywallStoreModifierApplies() {
        let service = SimulatedPaywallService()
        let plugin = PaywallPlugin<DevPaywallHostState, DevPaywallHostAction>(
            state: \.paywall,
            action: DevPaywallHostAction.paywall,
            extractAction: {
                guard case .paywall(let action) = $0 else { return nil }
                return action
            },
            service: service
        )
        let store = Store(
            initialState: DevPaywallHostState(),
            reducer: { _, _ in nil },
            plugins: [plugin]
        )
        _ = Color.clear.devPaywall(
            store: store,
            state: \.paywall,
            service: service,
            action: DevPaywallHostAction.paywall
        )
    }

    @Test("DevPaywallView and .devPaywall accept PaywallStateObserver from a @Slice store")
    func devPaywallSupportsPaywallStateObserver() {
        let service = SimulatedPaywallService()
        let observer = PaywallState.makeObserver(
            from: PaywallState(isPro: true, requestedReason: "export")
        )

        #expect(observer.isPaid == true)
        #expect(observer.isGateSatisfied == true)
        #expect(observer.isPresented == true)
        _ = DevPaywallView(
            state: observer,
            service: service,
            onAction: { _ in }
        )
        _ = Color.clear.devPaywall(
            state: observer,
            service: service,
            onAction: { _ in }
        )
    }

    @Test("DevPaywallView accepts trial, billing grace, and free observers")
    func devPaywallAcceptsTrialAndFreeObservers() {
        let service = SimulatedPaywallService()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(7 * 86_400)
        let trialState = PaywallState(
            isPro: true,
            isInBillingGracePeriod: true,
            trial: .active(startedAt: start, expiresAt: end),
            requestedReason: "Export PDF"
        )
        #expect(trialState.isPaid == false)
        #expect(trialState.isGateSatisfied == true)

        _ = DevPaywallView(
            state: PaywallState.makeObserver(from: trialState),
            service: service,
            onAction: { _ in }
        )
        _ = DevPaywallView(
            state: PaywallState.makeObserver(from: PaywallState()),
            service: service,
            onAction: { _ in }
        )
    }

    @Test("SimulatedPaywallService(isInBillingGracePeriod: true) and SimulatedPaywallError conformances")
    func simulatedGracePeriodAndErrorHashable() async throws {
        let service = SimulatedPaywallService(isInBillingGracePeriod: true)
        let info = try await service.customerInfo()
        #expect(info.isPro == true)
        #expect(info.isInBillingGracePeriod == true)
        #expect(info.isPaid == true)
        #expect(info.isGateSatisfied == true)

        let errors: Set<SimulatedPaywallError> = [.refreshFailed, .restoreFailed]
        #expect(errors.count == 2)
    }
}
