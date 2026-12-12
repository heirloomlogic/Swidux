//
//  SliceWiringTests.swift
//  SwiduxPaywallTests
//
//  Compiles the wiring `HowToAddAPaywall.md` documents. See the companion suite in
//  `SwiduxAnalyticsTests` for why declaring the root is itself the assertion.
//

import Foundation
import Swidux
import Testing

@testable import SwiduxPaywall

// Mirrors the `AppState` shape from `HowToAddAPaywall.md` Step 2.
@Swidux
nonisolated struct PaywallSliceRoot: Equatable, Sendable {
    @Slice var paywall: PaywallState = .init()
    var unrelated: Int = 0
}

@Suite("Paywall @Slice wiring")
@MainActor
struct PaywallSliceWiringTests {
    /// Every field off its default, so a property the observer failed to mirror
    /// can't coincidentally survive the projection.
    private func populated() -> PaywallSliceRoot {
        PaywallSliceRoot(
            paywall: PaywallState(
                isPro: true,
                hasPermanentLicense: true,
                isInBillingGracePeriod: true,
                requestedReason: "export",
                isLoading: true,
                error: "network",
                isCustomerCenterPresented: true
            ),
            unrelated: 7
        )
    }

    @Test("makeObserver projects every field")
    func projectsEveryField() {
        let original = populated()

        let observer = PaywallSliceRoot.makeObserver(from: original)

        #expect(observer.unrelated == 7)
        #expect(observer.paywall.isPro == true)
        #expect(observer.paywall.hasPermanentLicense == true)
        #expect(observer.paywall.isInBillingGracePeriod == true)
        #expect(observer.paywall.isPresented == true)
        #expect(observer.paywall.requestedReason == "export")
        #expect(observer.paywall.isLoading == true)
        #expect(observer.paywall.error == "network")
        #expect(observer.paywall.isCustomerCenterPresented == true)
    }

    @Test("The slice observer survives a change to a sibling property")
    func sliceObserverIdentityIsStable() {
        let original = populated()
        let observer = PaywallSliceRoot.makeObserver(from: original)
        let sliceObserver = observer.paywall

        var next = original
        next.unrelated += 1
        PaywallSliceRoot.apply(next, to: observer)

        #expect(observer.paywall === sliceObserver)
        #expect(observer.unrelated == 8)
    }

    @Test("Applying a snapshot propagates into the slice observer")
    func applyReachesTheSlice() {
        let original = populated()
        let observer = PaywallSliceRoot.makeObserver(from: original)

        let cleared = PaywallSliceRoot(
            paywall: PaywallState(
                isPro: true,
                hasPermanentLicense: true,
                isInBillingGracePeriod: true,
                requestedReason: nil,
                isLoading: true,
                error: "network",
                isCustomerCenterPresented: true
            ),
            unrelated: 7
        )
        PaywallSliceRoot.apply(cleared, to: observer)

        #expect(observer.paywall.isPresented == false)
        #expect(observer.paywall.requestedReason == nil)
    }
}
