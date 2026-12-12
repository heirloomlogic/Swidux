//
//  SliceWiringTests.swift
//  SwiduxAnalyticsTests
//
//  Compiles the wiring `HowToAddAnalytics.md` documents. `AnalyticsState` carries
//  `@Swidux` for `@Slice` to resolve its observer.
//

import Foundation
import Swidux
import Testing

@testable import SwiduxAnalytics

// Mirrors the `AppState` shape from `HowToAddAnalytics.md` Step 2. Declaring it is
// the assertion — it fails to compile if the slice loses its observer.
@Swidux
nonisolated struct AnalyticsSliceRoot: Equatable, Sendable {
    @Slice var analytics: AnalyticsState = .init()
    var unrelated: Int = 0
}

@Suite("Analytics @Slice wiring")
@MainActor
struct AnalyticsSliceWiringTests {
    /// A state with every field off its default, so a property the observer failed to
    /// mirror can't coincidentally survive the projection.
    private func populated() -> AnalyticsSliceRoot {
        var analytics = AnalyticsState(isOptedOut: true, currentScreen: "library")
        analytics.recordIdentified(userID: "u-42", properties: ["plan": .string("pro")])
        return AnalyticsSliceRoot(analytics: analytics, unrelated: 7)
    }

    @Test("makeObserver projects every field, bookkeeping included")
    func projectsEveryField() {
        let original = populated()

        let observer = AnalyticsSliceRoot.makeObserver(from: original)

        #expect(observer.unrelated == 7)
        #expect(observer.analytics.isOptedOut == true)
        #expect(observer.analytics.currentScreen == "library")
        #expect(observer.analytics.lastIdentifiedUserID == "u-42")
        #expect(observer.analytics.lastIdentifiedProperties == ["plan": .string("pro")])
    }

    @Test("The slice observer survives a change to a sibling property")
    func sliceObserverIdentityIsStable() {
        let original = populated()
        let observer = AnalyticsSliceRoot.makeObserver(from: original)
        let sliceObserver = observer.analytics

        var next = original
        next.unrelated += 1
        AnalyticsSliceRoot.apply(next, to: observer)

        // `@Slice` stores the child as `let` precisely so views observing the slice
        // don't re-render when a sibling changes. A fresh instance here means the
        // property was demoted to a leaf.
        #expect(observer.analytics === sliceObserver)
        #expect(observer.unrelated == 8)
    }

    @Test("Applying a snapshot propagates into the slice observer")
    func applyReachesTheSlice() {
        let original = populated()
        let observer = AnalyticsSliceRoot.makeObserver(from: original)

        var next = original
        next.analytics.currentScreen = "settings"
        next.analytics.isOptedOut = false
        AnalyticsSliceRoot.apply(next, to: observer)

        #expect(observer.analytics.currentScreen == "settings")
        #expect(observer.analytics.isOptedOut == false)
    }
}
