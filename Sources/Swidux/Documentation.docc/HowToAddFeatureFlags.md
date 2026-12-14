# Add Feature Flags

Wire the `SwiduxFeatureFlags` plugin into a Swidux app for typed feature flags, A/B variants, and remote-tunable scalar values from a single JSON config.

## Overview

`SwiduxFeatureFlags` is a domain plugin that owns a `FeatureFlagsState` slice, fetches a Swidux-defined JSON wire format via a provider-agnostic `FeatureFlagsService`, and answers reads against state. Bucketing is a pure hash of the identity and the flag key: the same input always produces the same bucket, with no network round-trip per read. Local overrides give QA a one-action toggle that wins over remote evaluation.

For an API-level reference, see <doc:PluginFeatureFlagsReference>. For where domain plugins fit in the dispatch cycle, see <doc:PluginArchitecture>.

## Before you start

This guide assumes you have a Swidux app already wired up — `AppState`, `AppAction`, `AppReducer`, and `AppStore` exist and the store is in the SwiftUI environment. If you're not there yet, follow <doc:GettingStarted> first.

You also need somewhere to host a JSON file. Any URL works — Cloudflare Pages, R2, S3, a Worker, your own backend. The plugin doesn't care. If you also run a version killswitch, one endpoint keyed `GET /<appID>/<resource>` can serve both: point this plugin at `https://<host>/<appID>/flags`. <doc:HostingRemoteConfig> covers what the server must return and how to keep it available.

## Step 1: Add the dependency

Add the `SwiduxFeatureFlags` product to your app target in `Package.swift`:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Swidux", package: "Swidux"),
        .product(name: "SwiduxFeatureFlags", package: "Swidux"),
    ]
)
```

## Step 2: Add a state slice and action case

In `AppState.swift`:

```swift
import SwiduxFeatureFlags

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    let deviceID: String
    @Slice var featureFlags: FeatureFlagsState = .init()
    // ... your other slices
}
```

In `AppAction.swift`:

```swift
import SwiduxFeatureFlags

nonisolated enum AppAction: Sendable, Equatable {
    case featureFlags(FeatureFlagsAction)
    // ... your other cases
}
```

And handle `case .featureFlags: return nil` in `AppReducer` (`FeatureFlagsPlugin` reduces all `.featureFlags` actions before `afterReduce`).

> Tip: `import SwiduxFeatureFlags` is needed in *every* file that touches `store.featureFlags.*` or `FeatureFlagsAction` — including views that read flags for display. `@_exported import Swidux` re-exports core Swidux only, not plugin modules. See <doc:PluginArchitecture>.

## Step 3: Hydrate state and register the plugin

At app launch, mint a stable per-install **device ID** (Keychain-backed so it survives reinstall — this is the bucketing identity), hydrate state from your `KeyValueStore` (so the last-known-good config survives cold launches), then register the plugin pointing `deviceIDKeyPath` at `AppState.deviceID`:

```swift
let kv = UserDefaultsKeyValueStore()                       // flags config cache
let configURL = URL(string: "https://<host>/<appID>/flags")!
let flagsService = HTTPFeatureFlagsService(url: configURL)

// Stable bucketing identity — Keychain so it survives reinstall, and shared
// with analytics: AnalyticsIdentity(userID: \.deviceID, …).
let deviceID = KeychainKeyValueStore(service: "com.example.app").deviceIdentity()

let initial = AppState(
    deviceID: deviceID,
    featureFlags: .hydrated(from: kv, deviceID: deviceID, service: flagsService)
)

let flags = FeatureFlagsPlugin<AppState, AppAction>(
    state: \.featureFlags,
    action: AppAction.featureFlags,
    extractAction: { if case .featureFlags(let a) = $0 { return a } else { return nil } },
    service: flagsService,
    deviceIDKeyPath: \.deviceID,
    keyValueStore: kv
)

let reducer = AppReducer()
let environment = AppEnvironment.live()
let store = Store(
    initialState: initial,
    reducer: reducer,
    environment: environment,
    undo: undoPlugin,
    plugins: [flags]
)
```

> Tip: To forward feature-flag exposures into `SwiduxAnalytics` while respecting user opt-out consent, pass `onExposure: { state, key, value in ... }` to `FeatureFlagsPlugin.init` and return `.analytics(.track(...))` so exposures route through `Store` and pass `AnalyticsPlugin`'s consent gate. Dispatch `.featureFlags(.resetExposures)` on sign-out if you want re-exposures recorded for the new session. See <doc:PluginFeatureFlagsReference#Exposure-tracking>.

## Step 4: Declare typed flag keys

Declare each flag once on a namespace so reads are type-safe:

```swift
nonisolated extension BoolFlag {
    static let newOnboarding = BoolFlag("new_onboarding")
}

nonisolated enum CheckoutVariant: String, Sendable { case control, treatment }

nonisolated extension VariantFlag where Variant == CheckoutVariant {
    static let checkoutLayout = VariantFlag("checkout_layout", default: .control)
}

nonisolated extension ValueFlag where Value == Int {
    static let maxFreeUploads = ValueFlag("max_free_uploads", default: 5)
}
```

## Step 5: Read flags from views

```swift
if store.featureFlags.isEnabled(.newOnboarding) {
    NewOnboardingView()
}

let layout = store.featureFlags.variant(of: .checkoutLayout)
let cap = store.featureFlags.value(of: .maxFreeUploads)
```

## Step 6: Refresh on foreground

The plugin debounces `.refresh` against the configured `RefreshPolicy`, so it's safe to dispatch on every `scenePhase` transition:

```swift
.onChange(of: scenePhase) { _, phase in
    if phase == .active { store.send(.featureFlags(.refresh)) }
}
```

## Step 7: Guard against forever flags

Give every flag a required owner and expiry, and add one CI test that fails when a flag outlives its expiry. Declare a manifest alongside the typed keys — the factory `owner`/`expires` parameters are non-optional, and the keys are single-sourced from the flag declarations:

```swift
nonisolated enum FlagManifest {
    static let all: [FlagDescriptor] = [
        .bool(.newOnboarding, owner: "growth",
              expires: FlagGovernance.date(year: 2028, month: 1, day: 1), purpose: "New onboarding flow"),
        .variant(.checkoutLayout, owner: "checkout",
                 expires: FlagGovernance.date(year: 2028, month: 1, day: 1), purpose: "Checkout A/B"),
        .value(.maxFreeUploads, owner: "platform",
               expires: FlagGovernance.date(year: 2028, month: 1, day: 1), purpose: "Free upload cap"),
    ]
}

@Test func noForeverFlags() throws {
    let bundled = try JSONDecoder().decode(FeatureFlagsConfig.self, from: bundledJSONData)
    let issues = FlagGovernance.audit(FlagManifest.all, knownConfig: bundled)
    #expect(issues.isEmpty, "\(issues.joined(separator: "\n"))")
}
```

This is a pure compile-time / test concern — no wire-format change and no effect on runtime evaluation.

For wire format, bucketing, exposure tracking, and governance details, see <doc:PluginFeatureFlagsReference>.
