//
//  SliceWiringTests.swift
//  SwiduxKillswitchTests
//
//  Compiles the wiring `HowToAddAVersionKillswitch.md` documents. See the companion
//  suite in `SwiduxAnalyticsTests` for why declaring the root is itself the assertion.
//

import Foundation
import Swidux
import Testing

@testable import SwiduxKillswitch

// Mirrors the `AppState` shape from `HowToAddAVersionKillswitch.md` Step 2.
@Swidux
nonisolated struct KillswitchSliceRoot: Equatable, Sendable {
    @Slice var killswitch: KillswitchState = .init()
    var unrelated: Int = 0
}

@Suite("Killswitch @Slice wiring")
@MainActor
struct KillswitchSliceWiringTests {
    /// Every field off its default, so a property the observer failed to mirror
    /// can't coincidentally survive the projection.
    private func populated() -> KillswitchSliceRoot {
        KillswitchSliceRoot(
            killswitch: KillswitchState(
                verdict: .blocked(
                    title: "Update required",
                    message: "This version is no longer supported.",
                    updateURL: URL(string: "https://example.com")
                ),
                lastFetchedAt: Date(timeIntervalSince1970: 1_000),
                lastFetchError: "timeout",
                isFetching: true
            ),
            unrelated: 7
        )
    }

    @Test("makeObserver projects every field")
    func projectsEveryField() {
        let original = populated()

        let observer = KillswitchSliceRoot.makeObserver(from: original)

        #expect(observer.unrelated == 7)
        #expect(observer.killswitch.verdict == original.killswitch.verdict)
        #expect(observer.killswitch.lastFetchedAt == original.killswitch.lastFetchedAt)
        #expect(observer.killswitch.lastFetchError == "timeout")
        #expect(observer.killswitch.isFetching == true)
        #expect(observer.killswitch.isBlocked == true)
    }

    @Test("The slice observer survives a change to a sibling property")
    func sliceObserverIdentityIsStable() {
        let original = populated()
        let observer = KillswitchSliceRoot.makeObserver(from: original)
        let sliceObserver = observer.killswitch

        var next = original
        next.unrelated += 1
        KillswitchSliceRoot.apply(next, to: observer)

        #expect(observer.killswitch === sliceObserver)
        #expect(observer.unrelated == 8)
    }

    @Test("Applying a snapshot propagates into the slice observer")
    func applyReachesTheSlice() {
        let original = populated()
        let observer = KillswitchSliceRoot.makeObserver(from: original)

        var next = original
        next.killswitch.verdict = .allowed
        next.killswitch.lastFetchError = nil
        KillswitchSliceRoot.apply(next, to: observer)

        #expect(observer.killswitch.verdict == .allowed)
        #expect(observer.killswitch.lastFetchError == nil)
        #expect(observer.killswitch.isBlocked == false)
    }
}
