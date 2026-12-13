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

    @Test("PaywallSheetBinding ignores duplicate false writes once already dismissed")
    func sheetBindingIgnoresRedundantDismiss() {
        var dismissCount = 0
        let state = PaywallState(requestedReason: "pro")
        let observer = PaywallState.makeObserver(from: state)
        let binding = PaywallSheetBinding.make(for: observer) { dismissCount += 1 }

        #expect(binding.wrappedValue == true)
        binding.wrappedValue = false
        #expect(dismissCount == 1)

        // Updating observer to dismissed prevents a second dismiss cycle.
        PaywallState.apply(PaywallState(requestedReason: nil), to: observer)
        #expect(binding.wrappedValue == false)
        binding.wrappedValue = false
        #expect(dismissCount == 1)
    }

    @Test("DevPaywallView formats trial summary and VoiceOver accessibility values")
    func devPaywallFormatsTrialAccessibility() {
        let now = Date(timeIntervalSince1970: 1_000_000)

        #expect(DevPaywallView.trialSummary(for: .none, now: now) == "—")
        #expect(DevPaywallView.trialAccessibilityValue(for: .none, now: now) == "None")

        let oneDayTrial = TrialStatus.active(
            startedAt: now.addingTimeInterval(-86_400),
            expiresAt: now.addingTimeInterval(3_600)
        )
        #expect(DevPaywallView.trialSummary(for: oneDayTrial, now: now) == "Active (1d left)")
        #expect(
            DevPaywallView.trialAccessibilityValue(for: oneDayTrial, now: now)
                == "Active, 1 day left"
        )

        let sevenDayTrial = TrialStatus.active(
            startedAt: now,
            expiresAt: now.addingTimeInterval(7 * 86_400)
        )
        #expect(DevPaywallView.trialSummary(for: sevenDayTrial, now: now) == "Active (7d left)")
        #expect(
            DevPaywallView.trialAccessibilityValue(for: sevenDayTrial, now: now)
                == "Active, 7 days left"
        )

        let zeroDayTrial = TrialStatus.active(
            startedAt: now.addingTimeInterval(-86_400),
            expiresAt: now
        )
        #expect(DevPaywallView.trialSummary(for: zeroDayTrial, now: now) == "Active (0d left)")
        #expect(
            DevPaywallView.trialAccessibilityValue(for: zeroDayTrial, now: now)
                == "Active, 0 days left"
        )

        let expiredTrial = TrialStatus.expired(endedAt: now.addingTimeInterval(-86_400))
        #expect(DevPaywallView.trialSummary(for: expiredTrial, now: now) == "Expired")
        #expect(DevPaywallView.trialAccessibilityValue(for: expiredTrial, now: now) == "Expired")
    }
}
