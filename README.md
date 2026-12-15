<p align="center">
  <img src="Sources/Swidux/Documentation.docc/Resources/Swidux-logo@2x.png" alt="Swidux" width="256">
</p>

# Swidux

> [!WARNING]
> **This repository is archived and read-only.**
>
> Swidux is no longer actively maintained. Existing releases remain available on GitHub for reference, and no further updates or releases are planned.

**Redux-style state management for SwiftUI.** State lives in one observable store, mutations go through reducers, and side effects run as async closures. Macros generate the observability boilerplate. Built-in `UndoPlugin` handles undo/redo, and optional plugins ship ready-made paywalls, version killswitches, parental gates, analytics, and feature flags.

[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platform-macOS%20|%20iOS%20|%20tvOS%20|%20watchOS%20|%20visionOS%20|%20Catalyst-blue.svg)](https://swift.org)
[![Tests](https://github.com/heirloomlogic/Swidux/actions/workflows/test.yml/badge.svg)](https://github.com/heirloomlogic/Swidux/actions/workflows/test.yml)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Documentation](https://img.shields.io/badge/Documentation-DocC-blue.svg)](https://heirloomlogic.github.io/Swidux/documentation/swidux/)

## Why Swidux

- **Predictable mutations.** Reducers are pure and synchronous. Async work is explicit, off the MainActor, and dispatches results back through actions.
- **No observer-class boilerplate.** `@Swidux` writes the `@Observable` companion class for you. SwiftUI gets per-property observation without hand-maintained class trees.
- **Bring your own database.** Your persistence layer (`GRDB`, `SQLiteData`, SwiftData, or files) lives in `AppEnvironment` and runs through explicit `Effect`s — no framework ORM or hidden mirror. Scalar preferences (theme, sort order) and device identity get a testable abstraction: `KeyValueStore`.
- **Batteries included.** Undo/redo, action logging, version killswitches, parental gates, RevenueCat or StoreKit 2 paywalls, analytics, and remote feature flags plug cleanly into `Store(undo:plugins:)`.
- **Deterministic testing & SwiftUI ergonomics.** Test async effects and state transitions step by step with `TestStore`, compose effects with `Effect.merge` / `Effect.concatenate` / `Effect.send`, bind controls with `store.binding` and `.bindUndoManager(to: store)`, and wire UI with `.paywallSheet`, `.parentalGate`, `.trackScreen`, `.killswitchBlocker`, `.recordsExposure`, and `.storeKitPaywallService`.
- **Strict-concurrency-native.** Built for Swift 6 from the ground up. `Sendable`, `@MainActor`, and `@concurrent` are wired into the dispatch cycle so your app composes safely with async/await.

## Installation

**Xcode.** File > Add Package Dependencies, paste `https://github.com/heirloomlogic/Swidux`, set **Up to Next Major** from `3.0.0`. Add the products you need:

- `Swidux` — core
- `SwiduxKillswitch` — version-blocking plugin (optional)
- `SwiduxParentalGate` — math-challenge gate plugin (optional)
- `SwiduxPaywall` — paywall + entitlement plugin (optional)
- `SwiduxStoreKitPaywall` — native StoreKit 2 service + DSL (lifetime, subscriptions, free trials, grandfathering; zero UI bloat) (optional)
- `SwiduxDevPaywallUI` — SDK-free debug paywall sheet for `SwiduxPaywall` (optional)
- `SwiduxAnalytics` — event-tracking plugin (optional)
- `SwiduxFeatureFlags` — typed feature flags + A/B variants plugin (optional)

**Package.swift.**

```swift
.package(url: "https://github.com/heirloomlogic/Swidux", from: "3.0.0"),
```

```swift
.product(name: "Swidux", package: "Swidux"),
.product(name: "SwiduxPaywall", package: "Swidux"),        // optional
.product(name: "SwiduxStoreKitPaywall", package: "Swidux"),// optional
.product(name: "SwiduxDevPaywallUI", package: "Swidux"),   // optional
.product(name: "SwiduxKillswitch", package: "Swidux"),     // optional
.product(name: "SwiduxParentalGate", package: "Swidux"),   // optional
.product(name: "SwiduxAnalytics", package: "Swidux"),      // optional
.product(name: "SwiduxFeatureFlags", package: "Swidux"),   // optional
```

## Quickstart

The shape of a Swidux app, condensed:

```swift
import SwiftUI
import Swidux

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var counters: [Counter] = []
}

nonisolated enum AppAction: Sendable, Equatable {
    case increment(UUID)
}

typealias AppStore = Store<AppState, AppAction>

extension Store where State == AppState, Action == AppAction {
    static func configured() -> AppStore {
        Store(initialState: AppState(), reducer: { state, action in
            if case .increment(let id) = action,
               let i = state.counters.firstIndex(where: { $0.id == id }) {
                state.counters[i].count += 1
            }
            return nil
        })
    }
}
```

Walk through a complete counter app — actions, reducer, plugins, views, `TestStore`, undo, async effects — in [Build Your First Swidux App](https://heirloomlogic.github.io/Swidux/documentation/swidux/buildingyourfirstapp). The runnable version of that tutorial lives at [`Examples/Counter/`](Examples/Counter/).

### Everyday ergonomics

```swift
// Built-in action logging + undo in Store.configured()
let store = Store(
    initialState: AppState(),
    reducer: reduce,
    undo: UndoPlugin(isUndoable: ...),
    plugins: [LoggingPlugin<AppState, AppAction>(category: "dispatch")]
)

// Compose async work in reducers without boilerplate
return .merge(
    Effect.send(.analytics(.track(AnalyticsEvent("saved")))),
    Effect { send in
        let items = try await environment.database.fetch()
        await send(.loaded(items))
    }
)

// One-line SwiftUI bindings & undo bridging
ContentView()
    .bindUndoManager(to: store)
    .trackScreen("counters", store: store, action: AppAction.analytics)

Slider(value: store.binding(\.ui.asyncDelay) { .setAsyncDelay($0) }, in: 0.1...3.0)

// Exhaustive step-by-step testing with TestStore
let testStore = TestStore(initialState: AppState(), reducer: reduce)
try testStore.send(.incrementAsync(id))
try await testStore.receive(.increment(id)) {
    $0.counters[0].count = 1
}
try await testStore.finish()
```

## Plugins

Optional plugins ship as separate library targets. Wire any of the cross-cutting ones with keypath/closure pieces and pass them in `Store(..., plugins: [...])`.

### Killswitch

Block users on outdated app versions by checking remote config (`minimumSupportedVersion`, `blockedVersions`, `blockedRanges`) against the current `CFBundleShortVersionString`. Cache-aware (`.fetch` uses the local cache when fresh; `.forceFetch` always hits the network), with cached fallback on network failure so a flaky launch still yields a usable verdict. Drop in `.killswitchBlocker(store:state:action:)` and the blocker overlays automatically when blocked. See [Add a Version Killswitch](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddaversionkillswitch).

```swift
let killswitch = KillswitchPlugin<AppState, AppAction>(
    state: \.killswitch,
    action: AppAction.killswitch,
    extractAction: { if case .killswitch(let a) = $0 { return a }; return nil },
    service: .live(endpoint: configURL)
)
```

### Parental gate

Guard sensitive actions (purchases, settings changes, leaving kids mode) behind a math challenge. Prompts on every `.request(reason:)` by default (`passPolicy: .everyRequest`, App Store Kids Category compliant) or opt into `.perSession` caching (cleared via `.clearPassedReasons`), enforces `maxRegenerations` per attempt window, and optionally persists attempts/cooldowns across launches via `SecureKeyValueStore` (`KeychainKeyValueStore`). Drop in `.parentalGate(store:state:action:)` for a cross-platform challenge sheet with cooldown countdown, or pass a custom view builder. Plug in custom challenge generators via `ParentalChallengeSource`. See [Add a Parental Gate](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddaparentalgate).

```swift
let parentalGate = ParentalGatePlugin<AppState, AppAction>(
    state: \.parentalGate,
    action: AppAction.parentalGate,
    extractAction: { if case .parentalGate(let a) = $0 { return a }; return nil }
)
```

### Paywall

Manage paywall presentation, entitlement observation, free-trial state (`TrialStatus`), and purchase restoration. The plugin is purchase-agnostic — it doesn't know about products or prices. Bind your custom sheet with `.paywallSheet(store:state:action:content:)`. For native StoreKit 2 (lifetime unlocks with free trials, subscriptions, hybrid catalogs, version grandfathering, `.storeKitPaywallService(_:)` environment helper, zero bundled UI), add the in-repo `SwiduxStoreKitPaywall` product and configure `StoreKitPaywallService` with its preset or DSL (see [StoreKit Paywall Reference](https://heirloomlogic.github.io/Swidux/documentation/swidux/pluginstorekitpaywallreference)). For RevenueCat, drop in [`SwiduxRevenueCatPaywall`](https://github.com/heirloomlogic/SwiduxRevenueCatPaywall). Wrap either service in `ResilientPaywallService`, backed by a `SecureKeyValueStore` (`KeychainKeyValueStore`), so a transient read failure never gates a paid user as free. Check `store.paywall.isGateSatisfied` before running a gated feature, and read `store.paywall.trial` and `store.paywall.isPaid` for trial-countdown messaging. See [Add a Paywall](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddapaywall).

```swift
let storeKit = StoreKitPaywallService {
    Lifetime("com.example.app.lifetime")
    Trial.days(14, anchor: .appTransaction(fallbackStore: keychain))
}
let paywall = PaywallPlugin<AppState, AppAction>(
    state: \.paywall,
    action: AppAction.paywall,
    extractAction: { if case .paywall(let a) = $0 { return a }; return nil },
    service: ResilientPaywallService(base: storeKit, store: keychain)
)
```

### Dev paywall UI

`SwiduxDevPaywallUI` is an opt-in, SDK-free debug paywall sheet for driving `SwiduxPaywall` while the purchase vendor decision is still open. Paired with the built-in `SimulatedPaywallService`, it lets a developer or QA tester grant Pro/Trial/Permanent, run real Restore/Refresh flows, and simulate failure or latency — all flowing through the real plugin pipeline, no SDK required. Adopting a real provider replaces the `.devPaywall(store:state:service:action:)` call, because the provider modifier takes no simulated service and has its own name. See [Add a Paywall](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddapaywall) and the [Paywall Plugin Reference](https://heirloomlogic.github.io/Swidux/documentation/swidux/pluginpaywallreference).

```swift
someView.devPaywall(
    store: store,
    state: \.paywall,
    service: simulatedPaywallService,
    action: AppAction.paywall
)
```

### Analytics

Centralize event tracking behind a provider-agnostic `AnalyticsService`. A declarative `AnalyticsMapper` (or `.onTransition` diff mapper) turns domain actions into tracked events in `didReduce`, auto-identify sends people-properties derived from state (with optional `AnalyticsIdentity.observing` memoization), `.trackScreen(_:properties:store:action:)` tracks SwiftUI appearances and modal screen stacks, and opt-out and bounded shutdown flushing are first-class. The plugin doesn't know about your backend — implement `AnalyticsService` against Amplitude, PostHog, Segment, or a custom server, use `NoOpAnalyticsService` (`.noOp`) for silent previews, or drop in [`SwiduxMixpanelAnalytics`](https://github.com/heirloomlogic/SwiduxMixpanelAnalytics) for Mixpanel. `SwiduxAnalytics` also ships `RecordingAnalyticsService`, which records every call in order so tests and previews can assert on analytics without a vendor SDK. See [Add Analytics](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddanalytics).

```swift
let analytics = AnalyticsPlugin(
    state: \.analytics,
    extractAction: { if case .analytics(let a) = $0 { return a }; return nil },
    service: MixpanelAnalyticsService(token: "..."),
    mapper: mapper,
    identity: identity
)
```

### Feature flags

Typed feature flags, A/B variants, and remote-tunable scalar values (`ValueFlag`) from a single JSON config fetched through a provider-agnostic `FeatureFlagsService` (`HTTPFeatureFlagsService`, `StaticFeatureFlagsService`, or custom). Bucketing is a pure hash keyed on a Keychain-backed `deviceID`, local overrides provide `.setLocalOverride(_:to:)` typed actions, `.recordsExposure(of:store:state:action:)` tracks exposures without reflection, and `FlagGovernance.audit` catches malformed, duplicate, or expired flags in CI. See [Add Feature Flags](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddfeatureflags).

```swift
let featureFlags = FeatureFlagsPlugin<AppState, AppAction>(
    state: \.featureFlags,
    action: AppAction.featureFlags,
    extractAction: { if case .featureFlags(let a) = $0 { return a }; return nil },
    service: HTTPFeatureFlagsService(url: configURL),
    deviceIDKeyPath: \.deviceID,
    keyValueStore: kv
)
```

### Companion packages

Vendor-specific adapters live in their own repositories so the SDK dependency stays out of the core graph. Each ships a drop-in service plus a preview mock, and publishes its own DocC reference.

- [`SwiduxRevenueCatPaywall`](https://github.com/heirloomlogic/SwiduxRevenueCatPaywall) — RevenueCat adapter for `SwiduxPaywall`. Ships `RevenueCatPaywallService` (drop-in `PaywallService`), `MockRevenueCatPaywallService` for previews, and `SwiduxRevenueCatPaywallUI`, a SwiftUI sheet built on RevenueCatUI. [DocC reference](https://heirloomlogic.github.io/SwiduxRevenueCatPaywall/documentation/swiduxrevenuecatpaywall/).
- [`SwiduxMixpanelAnalytics`](https://github.com/heirloomlogic/SwiduxMixpanelAnalytics) — Mixpanel adapter for `SwiduxAnalytics`. Ships `MixpanelAnalyticsService` (drop-in `AnalyticsService` that forwards to the Mixpanel SDK and maps `AnalyticsValue` to native Mixpanel types) and a recording stand-in for previews and tests that also records Mixpanel's consent controls. [DocC reference](https://heirloomlogic.github.io/SwiduxMixpanelAnalytics/documentation/swiduxmixpanelanalytics/).

## Macros

`@Swidux` and `@Slice` eliminate the observer-class boilerplate that would otherwise sit between your value-type state and SwiftUI's `@Observable` requirement.

```swift
// Before — you'd hand-write an @Observable class mirroring AppState plus
// a SwiduxObservable conformance with makeObserver, apply, and applyRestore methods.

// After:
@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var items: [Item] = []
    @Slice var ui: UIState = .init()
}
```

The macros emit an `AppStateObserver` class and a `SwiduxObservable` extension. `@Slice` ensures composed state slices keep per-property observation. See [Macros Reference](https://heirloomlogic.github.io/Swidux/documentation/swidux/macrosreference).

> **Note for Redux users:** `@Slice` is not Redux Toolkit's `createSlice`. Swidux slices don't own reducers — `@Slice` is a structural marker for nested `@Swidux` properties so SwiftUI gets per-property observation. Apologies for the term overload; we picked it for memorability over literal equivalence.

## Documentation

Full DocC reference at https://heirloomlogic.github.io/Swidux/documentation/swidux/. Starting points by intent:

- **I want to learn** — [Build Your First Swidux App](https://heirloomlogic.github.io/Swidux/documentation/swidux/buildingyourfirstapp)
- **I am upgrading from 2.x** — [Migrating to Swidux 3](https://heirloomlogic.github.io/Swidux/documentation/swidux/migratingtoswidux3)
- **I want to add a paywall / killswitch / parental gate / analytics / feature flags / persistence** — the per-plugin how-tos linked above and [Add Persistence](https://heirloomlogic.github.io/Swidux/documentation/swidux/howtoaddpersistence)
- **I want the API** — [Macros Reference](https://heirloomlogic.github.io/Swidux/documentation/swidux/macrosreference), [StoreKit Paywall Reference](https://heirloomlogic.github.io/Swidux/documentation/swidux/pluginstorekitpaywallreference), [KeyValueStore Guide](https://heirloomlogic.github.io/Swidux/documentation/swidux/keyvaluestoreguide), [Undo / Redo](https://heirloomlogic.github.io/Swidux/documentation/swidux/undoredo)
- **I want to understand the design** — [Architecture Guide](https://heirloomlogic.github.io/Swidux/documentation/swidux/architectureguide), [Plugin Architecture](https://heirloomlogic.github.io/Swidux/documentation/swidux/pluginarchitecture), [Design Principles](https://heirloomlogic.github.io/Swidux/documentation/swidux/designprinciples)
- **I want to write my own plugin** — [Building a Domain Plugin](https://heirloomlogic.github.io/Swidux/documentation/swidux/buildingadomainplugin)
- **Something isn't working** — [Troubleshooting](https://heirloomlogic.github.io/Swidux/documentation/swidux/troubleshooting)

## Coding agents

[AGENTS.md](AGENTS.md) is a brief task index into the documentation in this repository. No separate skill is required. When using Swidux in an app, point your agent to `AGENTS.md` in the resolved Swidux checkout so it reads documentation matching your dependency version.

## Requirements

Swift 6.2+ / Xcode 26+, macOS 15+ / iOS 18+ / tvOS 18+ / watchOS 11+ / visionOS 2+ / Mac Catalyst 18+. Strict concurrency (`.swiftLanguageMode(.v6)`).

## Contributing

Release history lives in [Releases](https://github.com/heirloomlogic/Swidux/releases). Swidux follows [semantic versioning](https://semver.org): source-breaking changes ship only in major versions (currently 3.x). Development setup — including the `.dev-tooling` sentinel that gates the lint and DocC tooling — is covered in [CONTRIBUTING.md](CONTRIBUTING.md).

## License

See [LICENSE](LICENSE) for details.
