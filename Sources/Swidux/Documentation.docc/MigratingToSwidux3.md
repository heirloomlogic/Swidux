# Migrating to Swidux 3

Upgrade an app from Swidux 2.x to Swidux 3.0.

## Overview

Swidux 3.0 expands platform support across all six Apple platforms, enforces Swift 6 strict concurrency (`Sendable`, `@MainActor`, and `#isolation`) across `Store` and plugins, simplifies `@Swidux` one-way observation and `Effect` cancellation, and tightens security and API boundaries across the plugin modules. Every source-breaking change in this release is listed below with its 3.0 replacement.

## Platforms, compiler settings, and isolation

Swidux 3.0 targets:

- **Platforms:** macOS 15+, iOS 18+, tvOS 18+, watchOS 11+, visionOS 2+, and Mac Catalyst 18+.
- **Toolchain & language mode:** Swift 6.2+ (`SWIFT_VERSION = 6.0`) / Xcode 26+. All 8 library targets build with `ExistentialAny` and `InternalImportsByDefault` enabled.
- **`@MainActor` default isolation:** Apps compiling with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` must keep `@Swidux` structs `nonisolated struct` (so Swift 6 synthesizes a nonisolated memberwise initializer) and mark `Equatable` action enums `nonisolated enum` so ``TestStore`` assertions do not hit `@MainActor`-isolated `Equatable` conformance. See <doc:Troubleshooting>.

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

### One-way observation and `@Swidux` / `SwiduxObservable`

- **One-way observer properties & bindings:** Public observer setters and direct two-way observer bindings are removed. `@Swidux` emits `fileprivate(set) var` (capped to the narrower of struct and member visibility) and a `fileprivate init` on `<Struct>Observer`. Replace two-way observer bindings with ``Store/binding(_:sending:)`` or an explicit `Binding(get:set:)` calling `store.send(_:)`:

```swift
// After (3.0)
Slider(value: store.binding(\.ui.asyncDelay) { .setAsyncDelay($0) }, in: 0.1...3.0)
```

- **`SwiduxObservable` protocol updates:** Removed `SwiduxObservable.init(observer:)`. Moved `@MainActor` from the protocol declaration onto ``SwiduxObservable/makeObserver(from:)`` and ``SwiduxObservable/apply(_:to:)`` so `Equatable`, `Sendable`, ``SwiduxObservable/applyRestore(from:to:)``, and ``SwiduxObservable/restoresOnUndo`` remain nonisolated.
- **Unqualified nested types, typed `let`, and custom-`init` `@Slice`:** `@Swidux` now supports undefaulted typed `let` constants and typed `let` constants with compile-time constant literal defaults (rejecting non-literal `let` defaults), backtick-escaped leaf names, implicitly unwrapped optional (`T!`) leaves, unqualified nested type references (`var phase: Phase = .idle`), and `@Slice` structs with custom initializers (no zero-argument `init()` required), while diagnosing stored properties inside `#if`, inferred types (`var x = 1`), tuple patterns, combined `var a, b: Int`, and `lazy` properties.
- **Undo opt-out (`restoresOnUndo`):** Override ``SwiduxObservable/restoresOnUndo`` (`static var restoresOnUndo: Bool { false }`) on any `@Swidux` type whose values mirror external state and should not revert on Undo (including when held as `Optional`, `Array` / `Array?`, `Set` / `Set?`, or `Dictionary` / `Dictionary?` values, with recursive preservation across `Identifiable` array elements and dictionary values). Every plugin-owned state slice Swidux ships opts out automatically.

### `Store`, `UndoPlugin`, `LoggingPlugin`, and `SwiduxPlugin`

- **`Sendable` actions and plugins:** All `Action` types (both root and feature actions used with ``SwiduxReducer``, ``Effect``, ``Send``, and ``Effect/map(_:)``) and ``SwiduxPlugin`` conformers must conform to `Sendable`.
- **`PluginHost` and `SwiduxDispatcher` removed:** Replace `PluginHost().register(...)` with `undo:` and `plugins:` arguments directly on `Store(initialState:reducer:undo:plugins:)` or `Store(initialState:reducer:environment:undo:plugins:)`. Remove `store.mutate(...)` calls; drive all mutations via `store.send(_:)` and async ``Effect``s.

```swift
// Before (2.x)
var host = PluginHost()
host.register(undoPlugin)
host.register(logger)
let store = Store(
    initialState: AppState(),
    reducer: { state, action in reducer.reduce(state: &state, action: action, environment: env) },
    plugins: host
)

// After (3.0)
let store = Store(
    initialState: AppState(),
    reducer: reducer,
    environment: env,
    undo: undoPlugin,
    plugins: [logger]
)
```

- **`UndoPlugin` separated from `SwiduxPlugin`:** ``UndoPlugin`` no longer conforms to ``SwiduxPlugin`` and now requires `State: SwiduxObservable` (pass it to `Store`'s `undo:` parameter instead of `plugins:`; `Store.plugins` is now package-internal and `undoPlugin` is private).
- **`@MainActor` closures on ``UndoPlugin`` and ``LoggingPlugin``:** Predicates and sinks (`isUndoable`, `coalescing`, `actionName`, `filter`, `log`, `logDiff`) now accept `@MainActor` closures rather than requiring `@Sendable`. `LoggingPlugin` moved its logging hook from `afterReduce(state:action:)` to `didReduce(before:after:action:)` (leaving the inherited default `afterReduce` a no-op). `UndoPlugin.willReduce(state:action:)` was removed (replaced internally by `record(state:action:)` and `recordStep(state:action:)`), and `UndoPlugin.undo(current:)`, `UndoPlugin.redo(current:)`, and `UndoPlugin.clear()` are now package-internal — clear undo history via ``Store/clearUndoHistory()``.
- **Updated ``SwiduxPlugin`` lifecycle:** Adds ``SwiduxPlugin/prepare(state:)`` (invoked during `Store.init` before initial observer projection), ``SwiduxPlugin/didReduce(before:after:action:)`` (runs after all `afterReduce` hooks commit), and ``SwiduxPlugin/cancel()`` (invoked on ``Store/cancelEffects()`` and `Store.deinit`).
- **``Store/flush(timeout:)``:** Now returns `@discardableResult Bool` (`true` when all plugins finished flushing before `timeout` without cancellation) and cancels its wait task immediately on timeout.
- **Core internal helpers:** `BoundedResponse` and `URL.init(static:)` are now package-internal, and the macro-support helper `SwiduxRestore` was renamed to `_SwiduxRestore`.

### Effects, persistence, and `TestStore`

- **Effect cancellation & lifting:** Replace 2.x standalone cancellation helpers with ``Effect/cancellable(id:cancelInFlight:onCancel:_:)`` and ``Effect/cancel(id:)``. ``Effect/map(_:)`` now accepts `@escaping @MainActor @Sendable (Action) -> MappedAction`, allowing direct enum case constructors under `@MainActor` default isolation.
- **Persistence:** Swidux 3.0 intentionally provides no built-in database ORM or change-tracking collection. Keep your database in `AppEnvironment` and drive writes and observation streams with ``Effect``s — see <doc:HowToAddPersistence>.
- **``TestStore``:** ``Exhaustivity`` is new in 3.0 and defaults to `.on`, throwing ``TestStoreError/stateMismatch(expected:actual:differences:)`` whenever state mutates and the trailing `assert:` closure is omitted; pass `exhaustivity: .off` to opt out (`TestStore(initialState:reducer:undo:plugins:exhaustivity:)`). ``TestStoreError`` adds `Hashable` and ``TestStoreError/stateMismatch(expected:actual:differences:)`` adds a third `differences: [String]` associated value (source-breaking for 2-value pattern matches). ``TestStore/undo(assert:)`` and ``TestStore/redo(assert:)`` changed from non-throwing to `throws` (existing call sites must add `try`, and omitting `assert:` throws ``TestStoreError`` on state mutation under default `exhaustivity == .on`), ``TestStore/finish(timeout:assertNoUnreceivedActions:)`` changed `assertNoUnreceivedActions: Bool = true` to `Bool? = nil` (defaulting to `exhaustivity == .on`), and ``TestStore/flush(timeout:)`` returns `@discardableResult Bool`.

### `KeyValueStore` and `SecureKeyValueStore`

- **``KeyValueStore/lookup(_:)`` and ``SecureKeyValueStore``:** ``KeyValueStore`` adds ``KeyValueStore/lookup(_:)`` returning ``KeyValueLookupResult`` (`.found(Value)`, `.missing`, `.unreadable`, `.undecodable(Data)`) so security-sensitive callers can distinguish a locked keychain or corrupt payload from an absent item. ``KeychainKeyValueStore`` and ``InMemoryKeyValueStore`` conform to ``SecureKeyValueStore``; ``UserDefaultsKeyValueStore`` deliberately does not. Custom ``KeyValueStore`` conformers must implement `lookup(_:)`.

## `SwiduxPaywall`, `SwiduxStoreKitPaywall`, and `SwiduxDevPaywallUI`

- **Reference-type plugin & `@MainActor` wiring:** `PaywallPlugin` changed from `struct` to `final class`, and `action:`, `extractAction:`, and `openURL:` closures accept `@MainActor` instead of requiring `@Sendable`.
- **Secure storage enforced for caching and trial anchors:** `ResilientPaywallService` and `TrialAnchor` require `any SecureKeyValueStore` (``KeychainKeyValueStore`` in production, ``InMemoryKeyValueStore`` in tests — ``UserDefaultsKeyValueStore`` is rejected at compile time). `PaywallService` adds defaulted `@discardableResult func clearCache() -> Bool` (`actor` conformers such as `StoreKitPaywallService` implement it as `nonisolated`, clearing cached state/broadcasts and discarding superseded in-flight reads/restores). `EntitlementReadError` (`LocalizedError, Sendable, Equatable, Hashable`, `case superseded`) is `public`, thrown by `ResilientPaywallService` and `StoreKitPaywallService` when superseded reads/restores/purchases cannot complete, and translated into `.refreshCancelled(requestID:)` by `PaywallPlugin` alongside `CancellationError` and `URLError(.cancelled)`. `CachedEntitlement` and internal `KVKey` keys (`KVKey.lastKnownEntitlement`, `KVKey.storeKitTrialStartDate`, `KVKey.storeKitTrialLastSeenDate`) are now package-internal.
- **`SimulatedPaywallService` moved:** `import SwiduxDevPaywallUI` instead of `import SwiduxPaywall`. `SimulatedPaywallError` now conforms to `Sendable` and `Hashable`.
- **`PaywallAction` & `MockPaywallService`:** `PaywallAction` conforms to `Hashable`, adds `streamID: UUID` to `.customerInfoStreamEnded(streamID:)`, and adds `.reset` (resets state, cancels active observation, in-flight/dismiss refreshes, and in-flight restores, and calls `service.clearCache()`). `MockPaywallService` conforms to `Equatable` and `Hashable`.
- **`TrialStatus`, `Trial`, and `TrialAnchor`:**
  - `TrialStatus` removed `= Date()` defaults from `timeRemaining(from:)` and `daysRemaining(from:)`, removed the parameterless `daysRemaining` computed property, and changed `timeRemaining(from:)` to return `Duration?` instead of `TimeInterval?`.
  - `TrialAnchor` changed from an `enum` to a `Sendable` `struct` (`.appTransaction(fallbackStore:)` and `.keyValueStore(_:)`, breaking `switch` statements), and `.appTransaction(fallbackStore:)` dropped its `= nil` default (now required and non-optional `any SecureKeyValueStore`).
  - Removed `Trial.duration(_:)`; `Trial.days(_:anchor:)`, `Trial.weeks(_:anchor:)`, and `Trial(duration:anchor:)` require an explicit `anchor:`.
- **`Grandfather` & `StoreKitPaywallRule`:**
  - `StoreKitPaywallRule` is now sealed (external conformances are prevented by `ruleSeal`).
  - Replace `Grandfather(beforeAppVersion:)`, `Grandfather.beforeAppVersion`, and `StoreKitPaywallConfiguration.grandfatherBeforeAppVersion` (property and parameter) with the cascading per-platform initializers (`Grandfather(iOSBuildBefore:macOSVersionBefore:tvOSBuildBefore:visionOSBuildBefore:)`, `Grandfather(macOSVersionBefore:tvOSBuildBefore:visionOSBuildBefore:)`, `Grandfather(tvOSBuildBefore:visionOSBuildBefore:)`, or `Grandfather(visionOSBuildBefore:)`, exposing optional `iOSBuildBefore`, `macOSVersionBefore`, `tvOSBuildBefore`, and `visionOSBuildBefore` properties, requiring at least one platform cutoff, evaluating `AppTransaction.originalPlatform` at runtime, and failing closed for omitted or unrecognized platforms) and `grandfather` (`StoreKitPaywallConfiguration.grandfather: Grandfather?`).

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
    Grandfather(iOSBuildBefore: "42", macOSVersionBefore: "2.0")
}
```

- **`StoreKitPaywallConfiguration` & `StoreKitPaywallService`:**
  - `.subscriptions(productIDs:lifetimeProductIDs:trial:grandfather:)` now requires the `productIDs:` label.
  - `StoreKitPaywallService.init(subsystem:category:isolation:configuration:)` inherits caller isolation via `isolation: isolated (any Actor)? = #isolation`, exposes `public nonisolated let configuration`, implements `nonisolated func clearCache() -> Bool`, and adds `StoreKitPaywallService.mock(...)`.
  - `purchase(_:)` is marked unavailable on visionOS — use `purchase(_:confirmIn:)` with a `UIScene` on UIKit platforms (and preferred for multi-window scenes on iOS / iPadOS / Mac Catalyst).
- **`StoreKitProduct`:** Reordered `init` parameters (`kind:` precedes defaulted fields), added `isEligibleForIntroductoryOffer: Bool`, added `.unknown` cases to `SubscriptionPeriod.Unit` and `IntroductoryOffer.PaymentMode`, and removed `: String` (`RawRepresentable`) conformance from `IntroductoryOffer.PaymentMode`.
- **`PaywallState`, `EntitlementSnapshot`, and modifiers:**
  - `PaywallState` stored properties are `public internal(set) var`, `PaywallState.hydrated(from:maxCacheAge:now:)` restores cached entitlements synchronously while applying expiry/clock-rollback guards, `isObservingCustomerInfo` was removed from `PaywallState` (and `PaywallState.init`) and moved to a package-internal property on `PaywallPlugin`, the `isPresented:` init parameter was removed (`isPresented` is computed as `requestedReason != nil`), and `isInBillingGracePeriod: Bool` was added to both `EntitlementSnapshot` and `PaywallState` (`isPro` normalizes `isPro || isInBillingGracePeriod`).
  - Removed reflection-based `.paywallSheet(store:action:)` and value-snapshot `DevPaywallView.init(state: PaywallState, ...)` / `.devPaywall(state: PaywallState, ...)`. Pass an explicit `state:` key path to `.paywallSheet(store:state:action:content:)` and `.devPaywall(store:state:service:action:)` (or observed `PaywallStateObserver` to `.devPaywall(state:service:onAction:)`), whose `action:` closures accept `@MainActor` handlers.

## `SwiduxFeatureFlags`

- **Collision-free 64-bit bucketing:** `Bucketing.bucket(id:flagKey:)` switches from 32-bit FNV-1a (`id + ":" + flagKey`) to 64-bit FNV-1a + `fmix64` over 64-bit little-endian length-prefixed UTF-8 framing. Apps upgrading from 2.x experience a one-time cohort re-bucketing; `Bucketing.variantIndex(bucket:weights:)` now returns `Int?`.
- **Unified `FlagScalar`, `BoolFlag.defaultValue`, and reflection-free modifiers:** Scalar overloads collapse onto generic `FlagScalar` (`Bool`, `Int`, `Double`, `String`); custom `FlagScalar` conformers must implement `var flagValue: FlagValue` and `init?(flagValue:)`. `BoolFlag` adds `defaultValue`, `ValueFlag<Value: FlagScalar>` requires `FlagScalar`, `FlagValue` uses NaN-canonical `Equatable` / `Hashable` and adds `scalar(as:)`, `boolValue`/`intValue`/`doubleValue`/`stringValue`, and literal conformances. `FeatureFlagsState` stored fields are `public internal(set) var`, `isEnabled(_:bucketingID:)` dropped the redundant `default:` parameter (`BoolFlag.defaultValue` is the single source of truth), and `exposedValues` was removed from `FeatureFlagsState` (and `FeatureFlagsState.init`); pass `onExposure: (@MainActor (RootState, String, FlagValue) -> RootAction?)?` on `FeatureFlagsPlugin` instead of void `onExposure`. Pass an explicit `state:` key path to `.recordsExposure(of:store:state:action:)` (which marks `action:` `@MainActor` and requires `RootAction: Sendable`).
- **`FeatureFlagsPlugin` init & `@MainActor` closures:** Reordered `FeatureFlagsPlugin.init` so required `keyValueStore:` precedes optional defaulted parameters and swapped `fetchTimeout:` / `onExposure:` order (`fetchTimeout:` now precedes `onExposure:`), and updated `action:`, `extractAction:`, `onExposure:`, and `now:` closures to `@MainActor`.
- **Service-scoped cache, validation & `Duration`:** `FeatureFlagsService` adds `var cacheScope: String? { get }`. `FeatureFlagsState.hydrated` collapses into one overload `(from:deviceID:service:userID:defaultConfig:)` (with required `service:` preceding optional `userID:`) validating all `FlagDefinition` invariants (maximum `2_048` flags, rollout `0...100`, variant count `1...256` with weights `0...100` summing to `100`, finite `Double` values) across `hydrated`, live refreshes, and `.refreshSucceeded`, using the v3 cache envelope (`swidux.featureFlags.config.v3`) and purging `.undecodable` entries without legacy v1/v2 shims. `HTTPFeatureFlagsService` exposes `public let fetchTimeout: Duration`, reorders `init(url:fetchTimeout:session:decoder:)` so `fetchTimeout:` precedes `session:` and `decoder:`, and both `HTTPFeatureFlagsService.init` and `RefreshPolicy.automatic(minInterval:)` take `Duration` instead of `TimeInterval`. `KVKey.featureFlagsConfig` is now internal.
- **Explicit actions, governance & conformances:** `FeatureFlagsAction` adds `.forceRefresh` (superseding any in-flight refresh), `.refreshCancelled`, and `.resetExposures`; in-flight refresh cancellations dispatch `.refreshCancelled` without recording `lastFetchError`. `FlagGovernance.audit(_:knownConfig:asOf:)` also checks typed boolean, variant-arm, and scalar value parity against `knownConfig`. `FeatureFlagsAction`, `FlagExposure`, and `StaticFeatureFlagsService` conform to `Hashable`.

## `SwiduxKillswitch`

- **`final class` plugin, `Duration`, and immutable `KillswitchService`:** `KillswitchPlugin` changed from `struct` to `final class`, and `action:`, `extractAction:`, `appVersion:`, `openURL:`, and `now:` closures accept `@MainActor`. `KillswitchService` closure properties are `let`, `cacheLifetime` / `fetchTimeout` take `Duration`, `KillswitchService.live` reordered `cacheLifetime:` before `fetchTimeout:` to match `KillswitchService.init` and `KillswitchService.mock`, `KillswitchService.init`'s default `fetchTimeout` shortened from `30`s to `.seconds(10)` (`live` already defaulted to `10`s and `mock` added `fetchTimeout:`), `KillswitchState` renames `lastFetch` -> `lastFetchedAt` and `fetchError` -> `lastFetchError` (with all four stored properties — `verdict`, `lastFetchedAt`, `lastFetchError`, and `isFetching` — now `public internal(set) var`), and `KillswitchState.hydrated(from:appVersion:)` is added.
- **Store-wired `.killswitchBlocker`, cancellation, and schema validation:** Adds `.killswitchBlocker(store:state:action:)`, removes the `= nil` default from `onUpdate:` on the default-UI `killswitchBlocker(verdict:onUpdate:)` overload (retained on the custom-blocker overload), updates the custom `blocker:` closure's third parameter from `_ hasUpdateURL: Bool` to `_ onUpdate: (@MainActor () -> Void)?`, and adds `KillswitchAction.fetchCancelled` (in-flight cancellations clear `isFetching` without falling back to cache or setting `lastFetchError`; `.forceFetch` supersedes any in-flight `.fetch`). `KillswitchConfig` adds `version: Int = 1` (enforced across JSON decoding, live fetches, cached configs, and `KillswitchVerdict.evaluate(_:against:)`, which fails open to `.allowed` for unsupported versions). `KillswitchVerdict.openableUpdateURL` filters `updateURL` to `https`, `itms-apps`, and `macappstore` with a non-empty host and no embedded credentials, while `KillswitchState.canOpenUpdateURL` and `KillswitchAction.openUpdateURL` further restrict schemes to those supported by the default platform opener when `openURL` is `nil` (`https`/`itms-apps` on iOS/visionOS, `itms-apps` on tvOS, none on watchOS, and all three on macOS/Mac Catalyst).
- **`SemanticVersion`:** `SemanticVersion.init(major:minor:patch:prerelease:)` enforces non-negative `major`/`minor`/`patch` and `.numeric` prerelease values and validates `.alphanumeric` prerelease identifiers via `precondition`, and `init?(tolerant:)` truncates 4-part Apple versions (`"2.1.0.4"` -> `2.1.0`).

## `SwiduxAnalytics`

- **`NoOpAnalyticsService`, `@MainActor` closures, and `didReduce`:** `MockAnalyticsService` is renamed to `NoOpAnalyticsService` (`.noOp`), now conforming to `Equatable, Hashable` (along with `AnalyticsAction` and `RecordingAnalyticsService.Call` / `IdentifyCall` / `AliasCall`). `AnalyticsPlugin.init`'s `extractAction:`, `AnalyticsMapper` closures (`Map`, `onTransition`, and `events(oldState:newState:action:)`), and `AnalyticsIdentity` closures & `KeyPath` convenience initializers (`KeyPath<State, String?>` / `KeyPath<State, String>`, dropping `& Sendable`) now run on `@MainActor`. `AnalyticsPlugin` caches `extractAction` in `willReduce`, skips `didReduce` when `mapper` is `.none`, and evaluates `AnalyticsMapper` in `didReduce(before:after:action:)` instead of `willReduce`. `AnalyticsIdentity.observing(_:userID:userProperties:)` adds `Equatable` projection memoization, and `ConsoleAnalyticsService` defaults to `subsystem: "swidux"`, `category: "analytics"` with depth (`8`) and collection (`32`) caps.
- **`screen` property, modal screen stack, consent, and flushing:** `"screen_view"` events now carry `"screen"` instead of `"screen_name"` (matching event enrichment), and `.trackScreen` emits `.screenEntered(id:_:properties:)` / `.screenExited(id:)` so dismissing a modal sheet restores the underlying `AnalyticsState.currentScreen`. `AnalyticsMapper` exposes `events(oldState:newState:action:)` instead of raw `map`, and `AnalyticsState.currentScreen` is `public internal(set) var`. `AnalyticsPlugin.flush(timeout:)` returns `@discardableResult Bool`, consecutive `.reset` calls coalesce, and `AnalyticsPlugin.cancel()` preserves opt-out `onConsentChange(true)` withdrawals and queued `.reset`s while marking interrupted `identify` calls dirty for resync. `.setOptedOut(false)` triggers auto-identification immediately behind the consent hook when eligible, and `.alias` ignores empty/whitespace `newID` and normalizes blank `previousID` to `nil`.

## `SwiduxParentalGate`

- **Kids Category compliant default, regeneration cap & reference-type plugin:** `ParentalGatePlugin` changed from `struct` to `final class`, defaults to `passPolicy: .everyRequest`, adds `maxRegenerations: Int = 2`, `keyValueStore: (any SecureKeyValueStore)?`, `onAccepted: (@MainActor (String) -> RootAction?)?`, and `uptime:` (with `keyValueStore:` and `onAccepted:` ordered before `now:` and `uptime:`), and accepts `@MainActor` closures across `action:`, `extractAction:`, `now:`, `uptime:`, `onAccepted:`, and `ParentalChallengeSource` (`ParentalChallengeSource.generate` also changed from `var` to `let`). Pass `passPolicy: .perSession` to restore session caching of passed reasons, and dispatch `.clearPassedReasons` instead of mutating `passedReasons` directly.
- **Secure lockout persistence, overflow-safe challenges & modifier:** `ParentalGateState` stored properties are `public internal(set) var` (adding `regenerations` and `canRegenerate`), `hydrated(from:now:uptime:)` requires `any SecureKeyValueStore` (`KeychainKeyValueStore` in production, `InMemoryKeyValueStore` in tests) and reconciles monotonic uptime across same-boot relaunches, `MathChallenge` conforms to `Codable` with overflow-safe `expected`, `ParentalChallengeSource.standard` uses two-digit carrying/borrowing arithmetic and `6...12 × 7...12`, `ParentalGateAction` conforms to `Hashable`, and `.parentalGate` defaults `allowsNegativeAnswers: false` (hiding challenges during cooldown) and drops `@Sendable` on `action:`.

## See Also

- <doc:GettingStarted>
- <doc:MacrosReference>
- <doc:PluginArchitecture>
- <doc:SecurityPosture>
