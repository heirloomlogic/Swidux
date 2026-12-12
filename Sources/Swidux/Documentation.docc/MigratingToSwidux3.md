# Migrating to Swidux 3

Upgrade an app from Swidux 2.x to Swidux 3.0.

## Overview

Swidux 3.0 expands platform support across all six Apple platforms, tightens Swift 6 strict-concurrency boundaries, simplifies `Store`, `@Swidux`, and `Effect` cancellation, and removes insecure or reflection-based defaults across the plugin modules. Every source-breaking change in this release is listed below with its 3.0 replacement.

## Platforms, compiler settings, and isolation

Swidux 3.0 targets:

- **Platforms:** macOS 15+, iOS 18+, tvOS 18+, watchOS 11+, visionOS 2+, and Mac Catalyst 18+.
- **Toolchain & language mode:** Swift 6 (`SWIFT_VERSION = 6.0`) / Xcode 26+. All 8 library targets build with `ExistentialAny` and `InternalImportsByDefault` enabled.
- **`@MainActor` default isolation:** Apps compiling with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` must keep `@Swidux` structs `nonisolated struct` (so Swift 6 synthesizes a nonisolated memberwise initializer) and mark `Equatable` action enums `nonisolated enum` so `TestStore` assertions do not hit `@MainActor`-isolated `Equatable` conformance. See <doc:Troubleshooting>.

```swift
@Swidux
nonisolated struct AppState: Equatable, Sendable {
    var items: [Item] = []
    @Slice var ui: UIState = .init()
}

nonisolated enum AppAction: Sendable, Equatable {
    case item(ItemAction)
}
```

## Core (`Swidux`) and `@Swidux` macros

### One-way observation and removed `@Swidux` features

- **Observer writes removed:** `SwiduxTwoWaySettable`, `MutatingObserver`, `Store.applyObserverMutation`, and public observer setters are gone. `@Swidux` now projects state one-way from ``Store`` to views; leaf `var` and typed `let` properties generate `fileprivate(set) var` on `<Struct>Observer` (keeping external reads read-only while letting `apply(_:to:)` and undo restoration synchronize undefaulted `let` properties). Replace two-way observer bindings with ``Store/binding(_:sending:)`` or explicit `Binding(get:set:)` calling `store.send(...)`:

```swift
// Before (2.x)
Slider(value: $store.ui.asyncDelay, in: 0.1...3.0)

// After (3.0)
Slider(value: store.binding(\.ui.asyncDelay) { .setAsyncDelay($0) }, in: 0.1...3.0)
```

- **No synthesized `Codable`:** `@Swidux` no longer adds `Codable` conformance automatically. Declare `: Codable` explicitly on state structs that need serialization.
- **Unqualified nested types, typed `let`, and custom-`init` `@Slice`:** `@Swidux` now supports typed `let` constants, unqualified nested type references (`var phase: Phase = .idle`), and `@Slice` structs with custom initializers, while diagnosing stored properties inside `#if`, inferred types (`var x = 1`), tuple patterns, combined `var a, b: Int`, and `lazy` properties.
- **Undo policy:** Replace `SwiduxUndoExclusion` / `restoresOnRestore` patterns with ``SwiduxObservable/restoresOnUndo`` (`static var restoresOnUndo: Bool { false }`). Return `false` on any `@Swidux` slice that mirrors external state and should not revert on Undo.

### `Store`, `UndoPlugin`, `LoggingPlugin`, and `SwiduxPlugin`

- **`PluginHost` and `SwiduxDispatcher` removed:** Pass `undo:` and `plugins:` directly to `Store` (`Store(initialState:reducer:undo:plugins:)` or `Store(initialState:reducer:environment:undo:plugins:)`). Remove `store.mutate(...)` calls; drive mutations via `store.send(_:)` and async ``Effect``s.

```swift
// Before (2.x)
let host = PluginHost(undo: undoPlugin, plugins: [logger])
let store = Store(initialState: AppState(), reducer: reducer, environment: env, plugins: host)

// After (3.0)
let store = Store(
    initialState: AppState(),
    reducer: reducer,
    environment: env,
    undo: undoPlugin,
    plugins: [logger]
)
```

- **`UndoPlugin` and `LoggingPlugin` closures:** Both now accept `@MainActor` predicates/sinks (`@MainActor (Action) -> Bool` / `@MainActor (Action) -> Void`) rather than requiring `@Sendable`. `UndoPlugin.clear()` is now package-internal; clear undo history via ``Store/clearUndoHistory()``.
- **Updated ``SwiduxPlugin`` lifecycle:** Adds ``SwiduxPlugin/didReduce(before:after:action:)`` (runs after all `afterReduce` hooks commit) and ``SwiduxPlugin/cancel()`` (invoked on ``Store/cancelEffects()`` and `Store.deinit`).
- **`Store.flush(timeout:)`:** Now returns `@discardableResult Bool` (`true` when all plugins finished flushing before `timeout` without cancellation) and cancels its wait task immediately on timeout.

### Effects, cancellation, and `TestStore`

- **Effect cancellation:** Replace 2.x standalone `EffectCancellation` helpers with ``Effect/cancellable(id:cancelInFlight:onCancel:_:)`` and ``Effect/cancel(id:)``.
- **Persistence:** Swidux 3.0 intentionally provides no built-in database ORM or change-tracking collection. Keep your database in `AppEnvironment` and drive writes and observation streams with `Effect`s — see <doc:HowToAddPersistence>.
- **`TestStore`:** ``TestStoreError`` and ``Exhaustivity`` are now top-level types in `Swidux`. Initialize `TestStore(initialState:reducer:undo:plugins:exhaustivity:)`.

### `KeyValueStore` and `SecureKeyValueStore`

- **`lookup(_:)` and ``SecureKeyValueStore``:** ``KeyValueStore`` adds ``KeyValueStore/lookup(_:)`` returning ``KeyValueLookupResult`` (`.value`, `.missing`, `.unreadable`) so security-sensitive callers can distinguish a locked keychain from an absent item. ``KeychainKeyValueStore`` and ``InMemoryKeyValueStore`` conform to ``SecureKeyValueStore``; ``UserDefaultsKeyValueStore`` deliberately does not. Custom `KeyValueStore` conformers must implement `lookup(_:)`.

## `SwiduxPaywall`, `SwiduxStoreKitPaywall`, and `SwiduxDevPaywallUI`

- **Secure storage enforced for caching and trial anchors:** `ResilientPaywallService` and `TrialAnchor` require `any SecureKeyValueStore` (``KeychainKeyValueStore`` in production, ``InMemoryKeyValueStore`` in tests — `UserDefaultsKeyValueStore` is rejected at compile time). `ResilientPaywallService.clearCache()` also forwards to the underlying service.
- **`SimulatedPaywallService` moved:** `import SwiduxDevPaywallUI` instead of `import SwiduxPaywall`. `SimulatedPaywallError` now conforms to `Sendable` and `Hashable`.
- **`Trial`, `TrialAnchor`, and `Grandfather`:**
  - `TrialAnchor` is a `Sendable` struct (`.appTransaction(fallbackStore:)` and `.keyValueStore(_:)`).
  - `Trial.days(_:anchor:)`, `Trial.weeks(_:anchor:)`, and `Trial(duration:anchor:)` require an explicit `anchor:`.
  - Replace `Grandfather(beforeAppVersion:)` and `grandfatherBeforeAppVersion:` with `Grandfather(originalAppVersionBefore:)` (or `Grandfather(iOSBuildBefore:macOSVersionBefore:)`) and `grandfather:`.

```swift
// Before (2.x)
let service = StoreKitPaywallService {
    Lifetime("com.example.app.lifetime")
    Trial.days(14).anchored(.appTransaction(fallbackStore: keychain))
    Grandfather(beforeAppVersion: "2.0")
}

// After (3.0)
let service = StoreKitPaywallService {
    Lifetime("com.example.app.lifetime")
    Trial.days(14, anchor: .appTransaction(fallbackStore: keychain))
    Grandfather(originalAppVersionBefore: "2.0")
}
```

- **`StoreKitPaywallConfiguration` & `StoreKitPaywallService`:**
  - `.subscriptions(productIDs:lifetimeProductIDs:trial:grandfather:)` now requires the `productIDs:` label.
  - `StoreKitPaywallService.init` uses `sending () -> [any StoreKitPaywallRule]` for its builder closure, and exposes `public nonisolated let configuration`.
  - `purchase(_:)` is marked unavailable on visionOS — use `purchase(_:confirmIn:)` with a `UIScene` on UIKit platforms (and preferred for multi-window scenes on iOS / iPadOS / Mac Catalyst).
- **`StoreKitProduct`:** Reordered `init` parameters (`kind:` precedes defaulted fields), added `isEligibleForIntroductoryOffer: Bool`, and added `.unknown` cases to `SubscriptionPeriod.Unit` and `IntroductoryOffer.PaymentMode`.
- **`PaywallState`, `EntitlementSnapshot`, `TrialStatus`, `PaywallAction`, and modifiers:**
  - `PaywallState` stored properties are `public internal(set) var`, `isPresented` is computed (`requestedReason != nil`), and `isInBillingGracePeriod: Bool` was added to both `EntitlementSnapshot` and `PaywallState`.
  - `PaywallAction` adds `.reset` and `.customerInfoStreamEnded`.
  - `TrialStatus` removed the parameterless `daysRemaining` computed property (`daysRemaining(from:)` remains), and `timeRemaining(from:)` now returns `Duration?` instead of `TimeInterval?`.
  - Removed reflection-based `.paywallSheet(store:action:)` and value-snapshot `.devPaywall(state: PaywallState, ...)`. Pass an explicit `state:` key path to `.paywallSheet(store:state:action:content:)` and `.devPaywall(store:state:service:action:)`, whose action closures no longer require `@Sendable`.

## `SwiduxFeatureFlags`

- **Collision-free 64-bit bucketing:** `Bucketing.bucket(id:flagKey:)` switches from 32-bit FNV-1a (`id + ":" + flagKey`) to 64-bit FNV-1a + `fmix64` over 64-bit little-endian length-prefixed UTF-8 framing. Apps upgrading from 2.x experience a one-time cohort re-bucketing; `Bucketing.variantIndex(bucket:variantWeights:)` now returns `Int?`.
- **Unified `FlagScalar`, `BoolFlag.defaultValue`, and reflection-free modifiers:** Scalar overloads collapse onto generic `FlagScalar` (`Bool`, `Int`, `Double`, `String`); custom `FlagScalar` conformers must implement `var flagValue: FlagValue` and `init?(flagValue:)`. `BoolFlag` adds `defaultValue`. `FeatureFlagsState` stored fields are `public internal(set) var`, and `exposedValues` was removed; use `onExposure: (@Sendable (String, FlagValue) -> RootAction?)?` on `FeatureFlagsPlugin` instead of `onExposureAction` / void `onExposure`. Pass an explicit `state:` key path to `.recordsExposure(of:store:state:action:)` (which also drops `@escaping` on `action:`).
- **Service-scoped cache & `Duration`:** `FeatureFlagsService` adds `var cacheScope: String? { get }`. `FeatureFlagsState.hydrated` collapses into one overload `(from:deviceID:userID:service:defaultConfig:)` (with one-way fallback from legacy v2/v1 cache keys). `HTTPFeatureFlagsService.fetchTimeout` and `RefreshPolicy.automatic(minInterval:)` take `Duration` instead of `TimeInterval`.
- **Explicit cancellation action:** `FeatureFlagsAction` adds `.refreshCancelled`; in-flight refresh cancellations dispatch `.refreshCancelled` without recording `lastFetchError`. `FeatureFlagsAction`, `FlagExposure`, and `StaticFeatureFlagsService` conform to `Hashable`.

## `SwiduxKillswitch`

- **`Duration`, immutable `KillswitchService`, and narrowed `KillswitchState`:** `KillswitchService` closure properties are `let`, and `cacheLifetime` / `fetchTimeout` take `Duration`. `KillswitchState` renames `lastFetch` -> `lastFetchedAt` and `fetchError` -> `lastFetchError` (both `public internal(set) var`), and adds `KillswitchState.hydrated(from:appVersion:)`.
- **Store-wired `.killswitchBlocker` and cancellation:** Adds `.killswitchBlocker(store:state:action:)`, removes the `= nil` default on raw `onUpdate:`, and adds `KillswitchAction.fetchCancelled` (in-flight cancellations clear `isFetching` without falling back to cache or setting `lastFetchError`).
- **`SemanticVersion` & `KillswitchConfig`:** `SemanticVersion.init(major:minor:patch:prerelease:)` validates `.alphanumeric` prerelease identifiers, `init?(tolerant:)` truncates 4-part Apple versions (`"2.1.0.4"` -> `2.1.0`), and `KillswitchConfig` adds `version: Int = 1`.

## `SwiduxAnalytics`

- **`NoOpAnalyticsService` & `didReduce`:** `MockAnalyticsService` is renamed to `NoOpAnalyticsService` (`.noOp`), now conforming to `Equatable, Hashable` (along with `AnalyticsAction` and `RecordingAnalyticsService.Call` / `IdentifyCall` / `AliasCall`). `AnalyticsPlugin` evaluates `AnalyticsMapper` in `didReduce(before:after:action:)` instead of `willReduce`.
- **`AnalyticsMapper`, `AnalyticsState`, consent, and flushing:** `AnalyticsMapper` exposes `events(oldState:newState:action:)` instead of raw `map` / `needsPreviousState`. `AnalyticsState.currentScreen` is `public internal(set) var`. `AnalyticsPlugin.flush(timeout:)` returns `@discardableResult Bool`. `.setOptedOut(false)` triggers auto-identification immediately when eligible, and `.alias` ignores empty/whitespace `newID`.

## `SwiduxParentalGate`

- **Kids Category compliant default:** `ParentalGatePlugin` defaults to `passPolicy: .everyRequest`; pass `passPolicy: .perSession` to restore session caching of passed reasons, and dispatch `.clearPassedReasons` instead of mutating `passedReasons` directly. Adds `onAccepted: (@Sendable (String) -> RootAction?)?`.
- **Narrowed state, unified hydration, and modifier:** `ParentalGateState` stored properties are `public internal(set) var`, `hydrated(from:now:)` is unified into one method, `ParentalGateAction` conforms to `Hashable`, and `.parentalGate(store:state:action:)` drops `@Sendable` on `action:`.

## See Also

- <doc:GettingStarted>
- <doc:MacrosReference>
- <doc:PluginArchitecture>
- <doc:SecurityPosture>
