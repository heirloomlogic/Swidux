//
//  SliceWiringTests.swift
//  SwiduxParentalGateTests
//
//  Compiles the wiring `HowToAddAParentalGate.md` documents. See the companion suite
//  in `SwiduxAnalyticsTests` for why declaring the root is itself the assertion.
//

import Foundation
import Swidux
import Testing

@testable import SwiduxParentalGate

// Mirrors the `AppState` shape from `HowToAddAParentalGate.md` Step 2.
@Swidux
nonisolated struct ParentalGateSliceRoot: Equatable, Sendable {
    @Slice var parentalGate: ParentalGateState = .init()
    var unrelated: Int = 0
}

@Suite("ParentalGate @Slice wiring")
@MainActor
struct ParentalGateSliceWiringTests {
    /// Every field off its default, so a property the observer failed to mirror
    /// can't coincidentally survive the projection.
    private func populated() -> ParentalGateSliceRoot {
        ParentalGateSliceRoot(
            parentalGate: ParentalGateState(
                pendingReason: "purchase",
                challenge: MathChallenge(left: 7, right: 3, op: .times),
                attempts: 2,
                passedReasons: ["settings"],
                cooldownUntil: Date(timeIntervalSince1970: 1_000)
            ),
            unrelated: 7
        )
    }

    @Test("makeObserver projects every field")
    func projectsEveryField() {
        let original = populated()

        let observer = ParentalGateSliceRoot.makeObserver(from: original)

        #expect(observer.unrelated == 7)
        #expect(observer.parentalGate.pendingReason == "purchase")
        #expect(observer.parentalGate.challenge == original.parentalGate.challenge)
        #expect(observer.parentalGate.attempts == 2)
        #expect(observer.parentalGate.passedReasons == ["settings"])
        #expect(observer.parentalGate.cooldownUntil == original.parentalGate.cooldownUntil)
    }

    @Test("The slice observer survives a change to a sibling property")
    func sliceObserverIdentityIsStable() {
        let original = populated()
        let observer = ParentalGateSliceRoot.makeObserver(from: original)
        let sliceObserver = observer.parentalGate

        var next = original
        next.unrelated += 1
        ParentalGateSliceRoot.apply(next, to: observer)

        #expect(observer.parentalGate === sliceObserver)
        #expect(observer.unrelated == 8)
    }

    @Test("Applying a snapshot propagates into the slice observer")
    func applyReachesTheSlice() {
        let original = populated()
        let observer = ParentalGateSliceRoot.makeObserver(from: original)

        var next = original
        next.parentalGate.attempts = 0
        next.parentalGate.cooldownUntil = nil
        ParentalGateSliceRoot.apply(next, to: observer)

        #expect(observer.parentalGate.attempts == 0)
        #expect(observer.parentalGate.cooldownUntil == nil)
    }
}
