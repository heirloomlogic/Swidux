# Add a Paywall

Wire the `SwiduxPaywall` plugin into a Swidux app to gate features behind a subscription or lifetime purchase.

## Overview

This guide takes you from a wired Swidux app to a fully gated feature with paywall presentation, entitlement observation, restore, and manage-subscription support. It covers state and action wiring, implementing a `PaywallService`, presenting the sheet, gating a feature, and previewing in pro state.

For an API-level reference of every type and action, see <doc:PluginPaywallReference>. For where domain plugins fit in the dispatch cycle, see <doc:PluginArchitecture>.

## Before you start

This guide assumes:

- You have a Swidux app already wired up — `AppState`, `AppAction`, `AppReducer`, and `AppStore` exist and the store is in the SwiftUI environment. If you're not there yet, follow <doc:GettingStarted> first.
- You have a purchase backend in mind. RevenueCat is the path of least resistance, but vanilla StoreKit or a custom server work just as well — the plugin doesn't care.

## Step 1: Add the dependency

Add the `SwiduxPaywall` product to your app target in `Package.swift`:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Swidux", package: "Swidux"),
        .product(name: "SwiduxPaywall", package: "Swidux"),
    ]
)
```

## Step 2: Add state and actions

Add a paywall slice to `AppState` with `@Slice`, and a paywall case to `AppAction`:

```swift
// AppState.swift
import SwiduxPaywall

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    @Slice var paywall: PaywallState = .init()
    // … other slices
}
```

```swift
// AppAction.swift
import SwiduxPaywall

enum AppAction: Sendable {
    case paywall(PaywallAction)
    // … other cases
}
```

> Tip: `import SwiduxPaywall` is needed in *every* file that touches `store.paywall.*` or `PaywallAction` — including views that read the slice for display. `@_exported import Swidux` re-exports core Swidux only, not plugin modules. See <doc:PluginArchitecture>.

The plugin owns reducing for `.paywall` actions, so the root reducer should fall through:

```swift
// AppReducer.swift
case .paywall:
    return nil
```

## Step 3: Provide a `PaywallService`

The plugin needs a `PaywallService` conformer that talks to your purchase backend. Pick the path that matches your backend.

### Path A: RevenueCat (recommended)

Add the [`SwiduxRevenueCatPaywall`](https://github.com/heirloomlogic/SwiduxRevenueCatPaywall) companion package and use the supplied `RevenueCatPaywallService`. No bridging code on your side.

```swift
.package(url: "https://github.com/heirloomlogic/SwiduxRevenueCatPaywall", from: "1.0.0"),
```

> Note: Swidux 3.0 requires a Swidux-3.0-compatible release of `SwiduxRevenueCatPaywall`.

```swift
import SwiduxRevenueCatPaywall

let service = RevenueCatPaywallService(entitlementID: "pro")
```

`entitlementID` is the RevenueCat entitlement identifier that grants pro; pass `permanentLicenseEntitlementID:` too if you sell a lifetime unlock. The companion package also ships `SwiduxRevenueCatPaywallUI`, a SwiftUI sheet built on RevenueCatUI. The sheet only dispatches presentation actions (`.dismiss`, `.dismissCustomerCenter`); a completed purchase reaches the plugin through `customerInfoStream()`, which is why you start `.observeCustomerInfo` in Step 5. See its [DocC reference](https://heirloomlogic.github.io/SwiduxRevenueCatPaywall/documentation/swiduxrevenuecatpaywall/) for configuration (API key, entitlement identifiers).

### Path B: Native StoreKit 2 (`SwiduxStoreKitPaywall`)

For apps using Apple's native StoreKit 2 directly — especially one-time lifetime unlocks with a free trial, subscriptions, hybrid catalogs, or version-based grandfathering — add the in-repo `SwiduxStoreKitPaywall` product alongside `SwiduxPaywall`. It has zero third-party dependencies and bundles zero UI so your app owns its paywall presentation completely.

```swift
import SwiduxStoreKitPaywall

// One-liner preset: 14-day full-usage trial + one-time lifetime unlock
let storeKit = StoreKitPaywallService(
    configuration: .lifetime(
        productID: "com.example.app.lifetime",
        trial: .days(14, anchor: .appTransaction(fallbackStore: keychain))
    )
)

// Or use the declarative DSL for subscriptions, lifetime, trial, and grandfathering
let hybridStoreKit = StoreKitPaywallService {
    Subscription("com.example.pro.monthly", "com.example.pro.annual")
    Lifetime("com.example.pro.lifetime")
    Trial.weeks(2, anchor: .appTransaction(fallbackStore: keychain))
    Grandfather(iOSBuildBefore: "42", macOSVersionBefore: "2.0")
}
```

Inject `storeKit` into SwiftUI with `.storeKitPaywallService(storeKit)` (read back via `@Environment(\.storeKitPaywallService)`) so your custom paywall view can load localized prices via `try await storeKit.products()` and trigger purchases via `try await storeKit.purchase(productID)` (or `purchase(_:confirmIn:)` on UIKit scenes; required on visionOS where `purchase(_:)` is unavailable). Verified purchases finish automatically and broadcast through `customerInfoStream()`. See <doc:PluginStoreKitPaywallReference>.

### Path C: Custom backend

For any other backend, implement `PaywallService` directly. The protocol is small:

```swift
import SwiduxPaywall

struct MyPaywallService: PaywallService {
    func customerInfo() async throws -> EntitlementSnapshot {
        // Fetch the current entitlement once.
        return EntitlementSnapshot()
    }

    func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        AsyncStream { continuation in
            // Yield a new snapshot each time the entitlement changes.
            // Call continuation.finish() when the source ends.
        }
    }

    func restorePurchases() async throws -> EntitlementSnapshot {
        // Run a restore against the user's account and return the result.
        return EntitlementSnapshot()
    }
}
```

### Previews and tests

Use the built-in `MockPaywallService` for backend-agnostic previews:

```swift
let service = MockPaywallService(isPro: true)
```

If you're on Path A, `SwiduxRevenueCatPaywall` also ships `MockRevenueCatPaywallService` for RevenueCat-flavored previews.

## Step 4: Wire the plugin

Construct and pass `PaywallPlugin` to `Store(..., plugins: [paywallPlugin])`:

```swift
import SwiduxPaywall

let paywallPlugin = PaywallPlugin<AppState, AppAction>(
    state: \.paywall,
    action: AppAction.paywall,
    extractAction: { if case .paywall(let a) = $0 { return a }; return nil },
    service: RevenueCatPaywallService(entitlementID: "pro")
)
let store = Store(
    initialState: AppState(),
    reducer: { ... },
    undo: undoPlugin,
    plugins: [paywallPlugin]
)
```

> Tip: In production, wrap the service in `ResilientPaywallService` so a transient entitlement-read failure at cold launch never gates a paid user as free. `ResilientPaywallService` enforces ``SecureKeyValueStore`` at compile time, so pass `KeychainKeyValueStore` in production (`InMemoryKeyValueStore` in tests) rather than `UserDefaults`:
>
> ```swift
> service: ResilientPaywallService(
>     base: RevenueCatPaywallService(entitlementID: "pro"),
>     store: KeychainKeyValueStore(service: "com.example.myapp")
> )
> ```
>
> The cache is not scoped to an account: if your app signs users in and out, dispatch `.paywall(.reset)` on sign-out and account switch (which resets `PaywallState`, cancels active stream observation, in-flight refreshes, pending dismiss-triggered refreshes, and in-flight restores, and clears the resilient cache) before restarting `.observeCustomerInfo` / `.refreshCustomerInfo`. See the `SwiduxPaywall` reference (<doc:PluginPaywallReference>) for the staleness policy, threat model, and sign-out sequence.

If your app can launch in the background before the first unlock after a restart, the keychain can't be read yet (`KeychainKeyValueStore.lookup(_:)` returns `.unreadable`), and `ResilientPaywallService` treats the cache as empty. The entitlement stream yields no cached seed, so `store.paywall` stays free until some snapshot arrives, and a refresh whose live reads all fail sets `store.paywall.error` instead of returning the cached entitlement. The miss leaves the stored item intact, because `readCache()` leaves storage untouched on `.unreadable` (unlike `.undecodable`, which removes corrupt payloads; `.found`, which may write back an advanced `lastSeenAt` high-water timestamp or stage a deferred write if locked; or pending `.write`/`.clear` reconciliation on subsequent reads). The service also doesn't watch for the keychain becoming readable, so dispatch `.refreshCustomerInfo` when a scene becomes active. Step 5 below builds the root view; add the scene-phase property and modifier to it:

```swift
// A property on the root view:
@Environment(\.scenePhase) private var scenePhase

// A modifier on the view its body returns:
.onChange(of: scenePhase) { _, phase in
    if phase == .active { store.send(.paywall(.refreshCustomerInfo)) }
}
```

Once the keychain is readable, a refresh whose live reads all fail returns the cached entitlement if it is within `maxCacheAge` (a permanent license is kept past it). On success, the refresh's snapshot sets `store.paywall.isPro` and `hasPermanentLicense` from its own values, so `isGateSatisfied` is `false` for a user with no entitlement. If the refresh gets neither a live snapshot nor a usable cache, `store.paywall.error` is set, and `isPro` and `hasPermanentLicense` stay as they were. See "Failure Modes" in <doc:KeyValueStoreGuide> for how `KeychainKeyValueStore` reports a locked keychain on writes and on `deviceIdentity(key:)`.

## Step 5: Observe customer info on launch

Start the long-lived entitlement stream once, on the root view:

```swift
struct ContentView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        RootContent()
            .task { store.send(.paywall(.observeCustomerInfo)) }
    }
}
```

`observeCustomerInfo` returns an effect that lives for the duration of `PaywallService.customerInfoStream()`. Every snapshot the service yields flows through `.customerInfoUpdated` and updates `store.paywall.isPro` / `hasPermanentLicense`.

## Step 6: Present the paywall

Bind a sheet with `.paywallSheet(store:state:action:content:)` (or `.paywallSheet(state:onAction:content:)`), which binds `store.paywall.isPresented` and dispatches `.paywall(.dismiss)` automatically when it closes:

```swift
RootView()
    .paywallSheet(store: store, state: \.paywall, action: AppAction.paywall) {
        PaywallSheet()
    }
```

If you are still on `SimulatedPaywallService` with the `SwiduxDevPaywallUI` sheet, the `.devPaywall(store:state:service:action:)` call is replaced, not kept, when you adopt RevenueCat. See "Moving to a real provider" in <doc:PluginPaywallReference> for the exact change.

Trigger presentation by dispatching `.paywall(.request(reason:))` with a short identifier describing why you're asking. The reason is stored in `store.paywall.requestedReason` so the sheet can tailor its copy.

```swift
store.send(.paywall(.request(reason: "export-pdf")))
```

## Step 7: Gate a feature and show trial status

Read `PaywallState.isGateSatisfied` before running gated work — it is `true` while the user holds a subscription, a permanent license, or an active free trial. If it's `false`, dispatch `.request` instead:

```swift
Button("Export PDF") {
    if store.paywall.isGateSatisfied {
        store.send(.export(.exportPDF))
    } else {
        store.send(.paywall(.request(reason: "export-pdf")))
    }
}
```

Use `store.paywall.trial` and `store.paywall.isPaid` for trial banners or post-trial prompts:

```swift
if !store.paywall.isPaid {
    switch store.paywall.trial {
    case .active:
        if let days = store.paywall.trial.daysRemaining(from: Date()) {
            Text("\(days) days left in your free trial")
        }
    case .expired:
        Text("Your free trial has ended — unlock lifetime access")
    case .none:
        EmptyView()
    }
}
```

## Step 8: Restore purchases

Add a restore button to your paywall sheet. Reflect `store.paywall.isLoading` to disable it while the call is in flight:

```swift
Button("Restore Purchases") {
    store.send(.paywall(.restorePurchases))
}
.disabled(store.paywall.isLoading)
```

On success, the resulting snapshot flows through `.customerInfoUpdated` and updates the gate. On failure, `store.paywall.error` is set. Either outcome lands even if the user closes the sheet while the restore is still running: the refresh that `.dismiss` dispatches cannot supersede a restore. Only a live stream update that arrives mid-restore outranks the restore's snapshot, because the provider's feed is at least as new. `isLoading` stays `true` until the restore finishes or a newer snapshot lands, so a restore the provider never completes cannot hold the spinner once a refresh succeeds.

## Step 9: Manage subscriptions

For an existing subscriber, surface a button that deep-links into the system subscription management page:

```swift
Button("Manage Subscription") {
    store.send(.paywall(.openManageSubscriptions))
}
```

This opens `itms-apps://apps.apple.com/account/subscriptions` via the plugin's `openURL` handler, which routes to the App Store on iOS and Settings on macOS.

## Testing

Use `MockPaywallService` to drive previews and tests into a known entitlement state:

```swift
#Preview("Pro") {
    let store = AppStore.configured(
        paywallService: MockPaywallService(isPro: true)
    )
    return ContentView().environment(store)
}

#Preview("Free") {
    let store = AppStore.configured(
        paywallService: MockPaywallService()
    )
    return ContentView().environment(store)
}
```

Plumb the service through a parameter on your `Store.configured()` factory so previews can override it without touching the live RevenueCat SDK.

## See Also

- <doc:PluginPaywallReference>
- <doc:PluginArchitecture>
