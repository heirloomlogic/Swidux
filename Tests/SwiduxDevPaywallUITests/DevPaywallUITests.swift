//
//  DevPaywallUITests.swift
//  SwiduxDevPaywallUITests
//

import SwiduxPaywall
import SwiftUI
import Testing

@testable import SwiduxDevPaywallUI

@Suite("SwiduxDevPaywallUI")
@MainActor
struct DevPaywallUITests {
    @Test("DevPaywallView is constructible with paywall state and a simulator")
    func devPaywallViewConstructs() {
        let service = SimulatedPaywallService()
        _ = DevPaywallView(
            state: PaywallState(),
            service: service,
            onAction: { _ in }
        )
    }

    @Test("the .devPaywall modifier is applicable to a view")
    func devPaywallModifierApplies() {
        let service = SimulatedPaywallService()
        // Smoke: the modifier compiles and constructs against a real view.
        // The opaque return type has nothing meaningful to assert.
        _ = Color.clear.devPaywall(
            state: PaywallState(isPro: true),
            service: service,
            onAction: { _ in }
        )
    }

    @Test("DevPaywallView and .devPaywall accept PaywallStateObserver from a @Slice store")
    func devPaywallSupportsPaywallStateObserver() {
        let service = SimulatedPaywallService()
        let observer = PaywallState.makeObserver(
            from: PaywallState(isPro: true, isPresented: true)
        )

        #expect(observer.isPaid == true)
        #expect(observer.isGateSatisfied == true)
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

    @Test("DevPaywallView accepts trial and free snapshots via body construction")
    func devPaywallAcceptsTrialAndFreeSnapshots() {
        let service = SimulatedPaywallService()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let end = start.addingTimeInterval(7 * 86_400)
        let trialState = PaywallState(
            isPro: true,
            trial: .active(startedAt: start, expiresAt: end),
            requestedReason: "Export PDF"
        )
        #expect(trialState.isPaid == false)
        #expect(trialState.isGateSatisfied == true)

        _ = DevPaywallView(state: trialState, service: service, onAction: { _ in })
        _ = DevPaywallView(state: PaywallState(), service: service, onAction: { _ in })
    }
}
