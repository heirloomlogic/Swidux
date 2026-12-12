import Foundation
@_exported import Swidux
import SwiduxFeatureFlags

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var counters: [Counter] = []
    @Slice var ui: UIState = .init()
    @Slice var featureFlags: FeatureFlagsState = .init()

    /// Stable, anonymous per-install identity. Minted once at launch via
    /// `deviceIdentity()` (persisted in `UserDefaults` in this demo, or in
    /// `KeychainKeyValueStore` in a shipping app) and shared as the feature-flag
    /// bucketing identity (and, with analytics, `AnalyticsIdentity(userID: \.deviceID)`).
    let deviceID: String

    init(
        counters: [Counter] = [],
        ui: UIState = UIState(),
        featureFlags: FeatureFlagsState = FeatureFlagsState(),
        deviceID: String = "preview-device"
    ) {
        self.counters = counters
        self.ui = ui
        self.featureFlags = featureFlags
        self.deviceID = deviceID
    }
}

@Swidux
nonisolated struct UIState: Equatable, Sendable {
    var selectedCounterID: UUID? = nil

    /// Delay (in seconds) that the `incrementAsync` effect waits before
    /// dispatching its increment. Tunable from the toolbar slider in
    /// ``ContentView`` to demonstrate ``Store/binding(_:sending:)``.
    var asyncDelay: TimeInterval = 1.0
}
