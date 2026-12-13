# SwiduxStoreKitPaywall Reference

API reference for the `SwiduxStoreKitPaywall` library — native StoreKit 2 paywall service with zero third-party dependencies and zero bundled UI.

## Overview

`SwiduxStoreKitPaywall` is an opt-in adapter for `SwiduxPaywall` backed directly by StoreKit 2 (`Transaction`, `Product`, `AppTransaction`, and `AppStore.sync()`). Use it when you want native in-app purchases, auto-renewable subscriptions, lifetime unlocks with an app-level free trial, or version-based grandfathering without pulling in a third-party paywall SDK or any bundled views.

Pair `StoreKitPaywallService` with `PaywallPlugin` and `ResilientPaywallService` (backed by ``KeychainKeyValueStore``). See <doc:HowToAddAPaywall> and <doc:PluginPaywallReference>.

## Library target

- Product: `SwiduxStoreKitPaywall`
- Import: `import SwiduxStoreKitPaywall`

Add `SwiduxStoreKitPaywall` alongside `Swidux` and `SwiduxPaywall` in `Package.swift`.

## Types

### `StoreKitPaywallService`

`actor` conforming to `PaywallService`. Keeps transaction observation, trial-expiry timers, and entitlement evaluation serialized safely under Swift 6 strict concurrency.

```swift
public actor StoreKitPaywallService: PaywallService {
    public nonisolated let configuration: StoreKitPaywallConfiguration

    public init(
        configuration: StoreKitPaywallConfiguration,
        subsystem: String = "swidux",
        category: String = "StoreKitPaywall"
    )

    public init(
        subsystem: String = "swidux",
        category: String = "StoreKitPaywall",
        isolation: isolated (any Actor)? = #isolation,
        @StoreKitPaywallConfigurationBuilder configuration: () -> [any StoreKitPaywallRule]
    )

    public static func mock(
        configuration: StoreKitPaywallConfiguration = .init(),
        products: [StoreKitProduct] = [],
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none
    ) -> StoreKitPaywallService

    public func startListening()
    public func customerInfo() async throws -> EntitlementSnapshot
    public nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot>
    public func restorePurchases() async throws -> EntitlementSnapshot
    @discardableResult
    public nonisolated func clearCache() -> Bool

    public func products() async throws -> [StoreKitProduct]
    public func product(for productID: String) async throws -> StoreKitProduct
    public func purchase(_ productID: String) async throws -> StoreKitPurchaseResult
    public func purchase(_ product: StoreKitProduct) async throws -> StoreKitPurchaseResult

    // Available on UIKit platforms (excluding watchOS); required on visionOS:
    public func purchase(_ productID: String, confirmIn scene: UIScene) async throws -> StoreKitPurchaseResult
    public func purchase(_ product: StoreKitProduct, confirmIn scene: UIScene) async throws -> StoreKitPurchaseResult
}
```

- **`init(subsystem:category:isolation:configuration:)`** — Uses `isolation: isolated (any Actor)? = #isolation` so the `@StoreKitPaywallConfigurationBuilder` closure runs synchronously in the caller's isolation domain (`@MainActor`, `nonisolated`, or another actor) without extra `@Sendable` annotations.
- **`mock(configuration:products:isPro:hasPermanentLicense:isInBillingGracePeriod:trial:)`** — Deterministic mock `StoreKitPaywallService` for unit tests and SwiftUI previews without contacting StoreKit or App Store Connect.
- **`startListening()`** — Starts observing `Transaction.updates` and `Product.SubscriptionInfo.Status.updates` (when subscriptions are configured) eagerly before any `customerInfoStream()` subscriber attaches, and keeps the listeners alive across stream cancellations.
- **`clearCache()`** — `nonisolated` method called synchronously on `.paywall(.reset)`. Clears in-memory broadcast and committed snapshots, unseeded stream markers, active native-trial tracking, pending trial-expiry timer, and in-flight purchase state so a new account does not inherit the previous user's state (while preserving device-level anti-rollback trial clock state, per-subscription monotonic clocks, and verified revocations/upgrades so lagging `Transaction.currentEntitlements` cannot resurrect invalidated transactions or reset rollback detection; `AppTransaction` is read fresh from StoreKit rather than cached).
- **`products()` / `product(for:)`** — Fetches App Store Connect metadata as lightweight `Sendable` `StoreKitProduct` values, sorted by ascending price then identifier.
- **`purchase(_:)` / `purchase(_:confirmIn:)`** — Runs a StoreKit purchase for a configured product identifier. On visionOS, `purchase(_:)` is marked unavailable and `purchase(_:confirmIn:)` (which anchors the payment sheet to a `UIScene` on UIKit platforms) must be used instead. Verified purchases finish automatically, re-evaluate entitlements, broadcast the updated snapshot on `customerInfoStream()`, and return `.purchased(snapshot)`. Unverified JWS signatures are never finished and throw `StoreKitPaywallError.unverifiedTransaction(productID:reason:)`.
- **Billing grace periods** — Active subscription billing grace periods are checked automatically and keep `isPro = true` while setting `isInBillingGracePeriod = true` until resolved.

### `StoreKitPaywallConfiguration`

Configuration presets and a `@resultBuilder` DSL (`StoreKitPaywallConfigurationBuilder`):

```swift
// Lifetime unlock + 14-day full-access trial + grandfathering
let service = StoreKitPaywallService {
    Lifetime("com.example.pro.lifetime")
    Trial.days(14, anchor: .appTransaction(fallbackStore: keychain))
    Grandfather(iOSBuildBefore: "42", macOSVersionBefore: "2.0")
}

// Or a preset one-liner:
let preset = StoreKitPaywallService(
    configuration: .subscriptions(
        productIDs: ["com.example.pro.monthly", "com.example.pro.annual"],
        lifetimeProductIDs: ["com.example.pro.lifetime"],
        trial: .weeks(2, anchor: .appTransaction(fallbackStore: keychain)),
        grandfather: Grandfather(iOSBuildBefore: "42", macOSVersionBefore: "2.0")
    )
)
```

In `DEBUG` builds, `StoreKitPaywallConfiguration` logs warnings if an identifier is registered as both `Subscription` and `Lifetime`, or if no products, trial, or grandfather rule are configured.

### DSL rules

- **`Subscription`** — `Subscription(_ first: String, _ rest: String...)` / `Subscription(_ productIDs:)` grants `isPro`.
- **`Lifetime`** — `Lifetime(_ first: String, _ rest: String...)` / `Lifetime(_ productIDs:)` grants `hasPermanentLicense` and suppresses app-level trial banners.
- **`Trial`** — Configures an app-level free trial window (`Trial.days(_:anchor:)`, `Trial.weeks(_:anchor:)`, `Trial(duration:anchor:clockSkewTolerance:)`, `.anchored(_:)`, `.clockSkewTolerance(_:)`). Non-positive counts clamp to `.zero`, day/week counts clamp to upper bounds (`36_500` days / `5_200` weeks), and active trials broadcast `.expired(endedAt:)` automatically if their deadline elapses while the app is running.
- **`TrialAnchor`** (`Sendable` struct):
  - `.appTransaction(fallbackStore:)` — Anchors the trial start to Apple-signed `AppTransaction.shared` (`originalPurchaseDate`) only when running in `.production`, without triggering an unprompted `AppTransaction.refresh()` sign-in sheet. In Sandbox/Xcode/TestFlight or when unavailable, uses `fallbackStore` (a ``SecureKeyValueStore`` such as ``KeychainKeyValueStore``).
  - `.keyValueStore(_:)` — Anchors on first evaluation in the supplied ``SecureKeyValueStore`` (``KeychainKeyValueStore`` in production). Useful when rolling a trial out to existing free installs whose `AppTransaction.originalPurchaseDate` predates the paywall.
- **`Grandfather`** — Cascading per-platform initializers (`Grandfather(iOSBuildBefore:macOSVersionBefore:tvOSBuildBefore:visionOSBuildBefore:)`, `Grandfather(macOSVersionBefore:tvOSBuildBefore:visionOSBuildBefore:)`, `Grandfather(tvOSBuildBefore:visionOSBuildBefore:)`, `Grandfather(visionOSBuildBefore:)`, requiring at least one platform cutoff) grant `hasPermanentLicense` only when `AppTransaction.shared` is verified, unrevoked (`revocationDate == nil`), and from the `.production` environment with `originalAppVersion` strictly earlier than the runtime cutoff for `AppTransaction.originalPlatform` (`macOS` / `Mac Catalyst` → `macOSVersionBefore`; `iOS` → `iOSBuildBefore`; `tvOS` → `tvOSBuildBefore`; `visionOS` → `visionOSBuildBefore`), failing closed (`nil`) for any omitted or unrecognized `originalPlatform`. (On iOS, tvOS, watchOS, and visionOS, StoreKit's `originalAppVersion` is `CFBundleVersion`; on macOS and Mac Catalyst, it is `CFBundleShortVersionString`.)

### Clock-rollback protection

`StoreKitPaywallService` persists internal trial start and last-seen high-water timestamps in the configured ``SecureKeyValueStore`` and pairs them in memory with monotonic (`ContinuousClock`) elapsed-time floors propagated across both evaluation and scheduled trial-expiry refreshes. Rewinding the device clock further than `clockSkewTolerance` (default 60 seconds) past either the trial start date or the monotonic/persisted high-water mark expires an app-level trial immediately instead of extending free access. Auto-renewable subscriptions (paid subscriptions and native StoreKit introductory free trials) also track in-memory per-transaction monotonic and wall-clock floors (up to 256 transactions, preserving active ones) so within-process clock rollbacks cannot keep expired subscriptions, in-flight purchases, or per-group billing grace periods active. Native StoreKit introductory free trials additionally consult the persisted trial high-water when an app-level `Trial` is configured and are immediately disqualified if the clock rolls back past `clockSkewTolerance` (default 60 seconds), whereas paid auto-renewable subscriptions intentionally ignore the persisted trial high-water so a prior Keychain clock spike cannot lock out a paying subscriber.

### `StoreKitProduct`, `StoreKitPurchaseResult`, `StoreKitPaywallError`

- **`StoreKitProduct`** — Includes `id`, `displayName`, `description`, `displayPrice`, `price`, `currencyCode`, `kind` (`.lifetime` or `.subscription`), `subscriptionPeriod` (`SubscriptionPeriod` with `unit` — including `.unknown` for unrecognized future units — and `value`), `introductoryOffer` (`IntroductoryOffer` with `paymentMode` — including `.unknown` — `displayPrice`, `price`, `period`, `periodCount`), and `isEligibleForIntroductoryOffer`.
- **`StoreKitPurchaseResult`** — `.purchased(EntitlementSnapshot)`, `.pending`, `.userCancelled`.
- **`StoreKitPaywallError`** — `.unconfiguredProduct(String)`, `.productNotFound(String)`, `.unverifiedTransaction(productID:reason:)`, `.unknownPurchaseResult`.

### SwiftUI environment

Pass the service into a custom SwiftUI paywall hierarchy without creating boilerplate environment keys:

```swift
RootContent()
    .storeKitPaywallService(storeKit)

// Inside a custom paywall sheet:
@Environment(\.storeKitPaywallService) private var storeKit
```

## See Also

- <doc:HowToAddAPaywall>
- <doc:PluginPaywallReference>
- <doc:SecurityPosture>
