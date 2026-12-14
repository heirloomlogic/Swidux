# SwiduxPaywall Reference

API reference for the `SwiduxPaywall` library — paywall presentation, entitlement observation, and purchase orchestration.

## Overview

`SwiduxPaywall` is a domain plugin that owns the paywall slice of your app's state and routes paywall actions through the Swidux dispatch cycle. It is provider-agnostic: the plugin knows nothing about RevenueCat, StoreKit, products, prices, or purchase results. You supply a `PaywallService` conformer that talks to whichever purchase backend you use, and the plugin manages presentation state, async progress, and entitlement transitions.

For end-to-end wiring, see <doc:HowToAddAPaywall>. For where this plugin sits in the lifecycle, see <doc:PluginArchitecture>.

## Library target

- Product: `SwiduxPaywall`
- Import: `import SwiduxPaywall`

Add the product to your target dependencies in `Package.swift` alongside `Swidux`.

## Provided implementations

Swidux ships three in-repo conformers, all free of third-party dependencies:

- `MockPaywallService` — fixed snapshot, stream finishes immediately; for previews and tests.
- `SimulatedPaywallService` — a stateful, fully driveable service. Paired with the `SwiduxDevPaywallUI` debug sheet, it lets a developer or QA tester grant Pro/Trial/Permanent, expire trials, restore, and simulate failure/latency — all flowing through the real plugin pipeline, with no SDK and no vendor commitment. Use it as the `service:` while the paywall vendor decision is still open.
- `StoreKitPaywallService` (in the opt-in `SwiduxStoreKitPaywall` product) — native StoreKit 2 conformer with zero bundled UI and a declarative configuration DSL supporting lifetime unlocks, auto-renewable subscriptions, app-level free trials (anchored to Apple-signed `AppTransaction.shared` or a ``SecureKeyValueStore``), native StoreKit introductory trials, and version-based grandfathering.

For production RevenueCat integrations, the [`SwiduxRevenueCatPaywall`](https://github.com/heirloomlogic/SwiduxRevenueCatPaywall) companion package provides:

- `RevenueCatPaywallService` — a `PaywallService` conformer that bridges RevenueCat's `CustomerInfo` stream and `restorePurchases()` API.
- `MockRevenueCatPaywallService` — a RevenueCat-flavored mock for previews.
- `SwiduxRevenueCatPaywallUI` — a SwiftUI sheet built on RevenueCatUI. It dispatches only presentation actions (`.dismiss`, `.dismissCustomerCenter`); purchase results reach the plugin through `RevenueCatPaywallService.customerInfoStream()`, so start `.observeCustomerInfo`.

Full API documentation lives in the package's own [DocC reference](https://heirloomlogic.github.io/SwiduxRevenueCatPaywall/documentation/swiduxrevenuecatpaywall/).

For custom server backends, implement `PaywallService` directly — see <doc:HowToAddAPaywall> Step 3, Path C.

### Resilient last-known-good decorator

`ResilientPaywallService` wraps any `PaywallService` so a transient failure to read entitlements at cold launch never presents a previously-seen paid user as free. It retries with backoff, then falls back to a last-known-good snapshot persisted through an injected ``SecureKeyValueStore``. Because that cache vouches for a paid entitlement while offline, pass ``KeychainKeyValueStore`` in production (``InMemoryKeyValueStore`` in tests) — `UserDefaultsKeyValueStore` is rejected at compile time because a user can edit or restore its plist from a doctored backup:

```swift
let resilient = ResilientPaywallService(
    base: paywallService,
    store: KeychainKeyValueStore(service: "com.example.myapp")
)
```

Feed the wrapped instance to both `PaywallPlugin(..., service:)` and any app-side entitlement reader. The live provider stays authoritative: successful live snapshots overwrite the cache unless a newer successful read, restore, or live stream update has superseded them. A restore is ordered by when it completes, not when it started, so a read that began during a restore cannot discard the restored entitlement. A base-stream event persisted after the restore began does outrank it: the restore then returns the cached (streamed) entitlement instead of writing its own. Starting or failing an independent read does not discard another caller's successful response. Cached values preserve their original freshness window. See the type's own documentation for the staleness policy and threat model.

The cache holds a single entitlement and is not scoped to an account. If your app signs users in and out, dispatch `.paywall(.reset)` (which cancels active stream observation, in-flight refreshes, pending dismiss-triggered refreshes, and in-flight restores, resets `PaywallState` to free defaults, and forwards `clearCache()` to the service) so an offline launch never hands the previous user's entitlement to the next one. Clearing increments an internal cache generation synchronously before any live read, retry backoff, or restore in flight can commit back to storage, so results produced before `clearCache()` are discarded cleanly (and active cached trials whose deadline has passed expire instead of extending offline access). Stream events carry no account, and one produced before the sign-out can arrive after it, so the stream keeps updating `PaywallState` until cancelled or replaced.

Calling `clearCache()` directly does not touch `PaywallState`, so prefer `.paywall(.reset)`, then re-subscribe and refresh for the new account:

```swift
try? await RevenueCatPaywall.logOut()   // or your backend's sign-out
store.send(.paywall(.reset))
store.send(.paywall(.observeCustomerInfo))
store.send(.paywall(.refreshCustomerInfo))
```

A locked keychain reads as an empty cache. `ResilientPaywallService` reads via `store.lookup(_:)`, explicitly distinguishing `.found`, `.undecodable`, `.missing`, and `.unreadable`. With the default `.afterFirstUnlockThisDeviceOnly` accessibility, or `.afterFirstUnlock`, `.unreadable` happens between a restart and the first unlock; with `.whenUnlocked`, `.whenUnlockedThisDeviceOnly`, or `.whenPasscodeSetThisDeviceOnly` it happens any time the device is locked. While unreadable, `ResilientPaywallService` behaves non-destructively as if nothing were cached:

- A stream started then, such as `.observeCustomerInfo` during a background launch, yields no `.cacheSeed`. After a launch, `PaywallState` stays at its free default until some snapshot arrives.
- When every live attempt fails, `customerInfo()` throws instead of returning the cached entitlement. `.refreshCustomerInfo` ends in `.refreshFailed`, and `currentSnapshot()` returns a free snapshot.
- The stored entitlement survives the miss, because `readCache()` leaves storage untouched on `.unreadable` (unlike `.undecodable`, which removes corrupt payloads; `.found`, which may write back an advanced `lastSeenAt` high-water timestamp or stage a deferred write if locked; or `.write`/`.clear` reconciliation on subsequent reads).

The service doesn't watch for the keychain becoming readable. Dispatch `.refreshCustomerInfo` when a scene becomes active:

```swift
.onChange(of: scenePhase) { _, phase in
    if phase == .active { store.send(.paywall(.refreshCustomerInfo)) }
}
```

Once the keychain is readable, `customerInfo()` returns the cached entitlement when every live read fails and the cache is within `maxCacheAge` (a permanent license is kept past it). On success the refresh dispatches `.customerInfoUpdated`, which sets `isPro` and `hasPermanentLicense` from the snapshot. If `customerInfo()` gets neither a live snapshot nor a usable cache, it throws. The refresh then ends in `.refreshFailed`, which sets `error` and leaves `isPro` and `hasPermanentLicense` unchanged.

See "Failure Modes" in <doc:KeyValueStoreGuide> for how `KeychainKeyValueStore` reports a locked keychain on writes and on `deviceIdentity(key:)`.

## Types

### `PaywallPlugin<RootState, RootAction>`

`@MainActor` `SwiduxPlugin` conformer. Owns a slice of root state typed as `PaywallState` and an action enum typed as `PaywallAction`.

```swift
public init(
    state: WritableKeyPath<RootState, PaywallState>,
    action toRootAction: @escaping @MainActor (PaywallAction) -> RootAction,
    extractAction: @escaping @MainActor (RootAction) -> PaywallAction?,
    service: any PaywallService,
    openURL: (@MainActor (URL) async -> Void)? = nil
)
```

When `openURL` is `nil` (default), it uses `UIApplication` (via dynamic lookup, safe in app extensions) on iOS, tvOS, and visionOS, or `NSWorkspace` on macOS. On watchOS, the default handler logs a notice and does not open URLs — supply a custom `openURL` closure for testing or custom routing.

### `PaywallState`

`Sendable`, `Equatable` struct. The slice the plugin owns.

```swift
public struct PaywallState: Sendable, Equatable {
    public internal(set) var isPro: Bool
    public internal(set) var hasPermanentLicense: Bool
    public internal(set) var isInBillingGracePeriod: Bool
    public internal(set) var trial: TrialStatus
    public internal(set) var requestedReason: String?
    public internal(set) var isLoading: Bool
    public internal(set) var error: String?
    public internal(set) var isCustomerCenterPresented: Bool

    public var isPresented: Bool { requestedReason != nil }
    public var isPaid: Bool { hasPermanentLicense || (isPro && !trial.isActive) }
    public var isGateSatisfied: Bool { isPaid || trial.isActive }

    public static func hydrated(
        from store: any SecureKeyValueStore,
        maxCacheAge: Duration = .seconds(72 * 3600),
        now: Date = Date()
    ) -> PaywallState
}
```

`isGateSatisfied` is the single read your feature code should consult before running gated work. It is `true` when the user holds a paid subscription, a permanent license, or an active free trial. `isPaid` is `true` only once the user has paid for access beyond any active free trial (for instance, excluding active StoreKit subscription introductory trials), so views can display trial-countdown banners.

`SwiduxPaywall` also ships SwiftUI `.paywallSheet(store:state:action:content:)` and `.paywallSheet(state:onAction:content:)` helpers wired to `PaywallStateObserver.isPresented` and `.dismiss`.

### `TrialStatus`

Lifecycle state of a free trial, exposed on both `EntitlementSnapshot` and `PaywallState`:

```swift
public enum TrialStatus: Sendable, Equatable, Hashable, Codable {
    case none
    case active(startedAt: Date, expiresAt: Date)
    case expired(endedAt: Date)

    public var isActive: Bool
    public func isActive(at now: Date) -> Bool
    public var isExpired: Bool
    public var startedAt: Date?
    public var expiresAt: Date?
    public func timeRemaining(from now: Date) -> Duration?
    public func daysRemaining(from now: Date) -> Int?
}
```

### `PaywallAction`

```swift
public enum PaywallAction: Sendable, Equatable, Hashable {
    case request(reason: String)
    case dismiss
    case observeCustomerInfo
    case customerInfoStreamEnded(streamID: UUID)
    case refreshCustomerInfo
    case customerInfoUpdated(EntitlementSnapshot)
    case refreshFailed(String)
    case refreshCancelled(requestID: UUID)
    case restorePurchases
    case presentCustomerCenter
    case dismissCustomerCenter
    case openManageSubscriptions
    case reset
}
```

The plugin emits `refreshCancelled(requestID:)` when a refresh or restore task is cancelled (including when the service throws `CancellationError`, `URLError(.cancelled)`, or `EntitlementReadError.superseded`), and when a restore succeeds after a live stream update has already outranked it. It clears that request's loading state without changing entitlements or reporting an error, even if the provider remains suspended. The reducer checks the request ID so delayed cancellation cannot finish a newer request. App code starts refreshes and restores; it does not construct cancellation-completion actions.

### `EntitlementSnapshot`

Provider-agnostic value the service emits to describe the user's current entitlement.

```swift
public struct EntitlementSnapshot: Sendable, Equatable, Hashable {
    public enum Source: Sendable, Equatable, Hashable {
        case live
        case cache
        case cacheSeed
    }

    public let isPro: Bool
    public let hasPermanentLicense: Bool
    public let isInBillingGracePeriod: Bool
    public let trial: TrialStatus
    public let source: Source

    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        source: Source = .live
    )

    public var isPaid: Bool
    public var isGateSatisfied: Bool
}
```

Providers use `.live` for their responses and updates. `ResilientPaywallService` labels a one-shot cached fallback `.cache` and its initial stream bootstrap `.cacheSeed`. A seed can populate initial entitlement state, but it neither finishes a pending refresh nor supersedes a resolved snapshot. A cached fallback completes the read normally. Equality includes `source`, so identical entitlement flags with different provenance are distinct snapshots.

### `PaywallService` (protocol)

```swift
public protocol PaywallService: Sendable {
    func customerInfo() async throws -> EntitlementSnapshot
    func customerInfoStream() -> AsyncStream<EntitlementSnapshot>
    func restorePurchases() async throws -> EntitlementSnapshot
    /// Clears cached entitlement state synchronously (called during `.reset`;
    /// mark `nonisolated` on `actor` conformers).
    @discardableResult func clearCache() -> Bool
}

public enum EntitlementReadError: LocalizedError, Sendable, Equatable, Hashable {
    case superseded
}
```

### `MockPaywallService`

Test/preview conformer that returns a fixed snapshot and yields it on its stream before finishing.

```swift
public struct MockPaywallService: PaywallService, Equatable, Hashable {
    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none
    )
    public func customerInfo() async throws -> EntitlementSnapshot
    public func customerInfoStream() -> AsyncStream<EntitlementSnapshot>
    public func restorePurchases() async throws -> EntitlementSnapshot
}
```

### `SimulatedPaywallService`

Stateful `actor` conformer in `SwiduxDevPaywallUI` for development and QA. Holds the current entitlement and multicasts changes through `customerInfoStream()` (expiring active trials when their deadline passes or the wall clock rewinds past 60 seconds), so simulated grants survive a later `refreshCustomerInfo`/`restorePurchases` exactly as a real service would.

```swift
public actor SimulatedPaywallService: PaywallService {
    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        subsystem: String = "swidux",
        category: String = "Paywall"
    )

    // PaywallService: customerInfo / customerInfoStream / restorePurchases

    // Simulation surface (not part of PaywallService — driven by the dev UI):
    public func grantPro()
    public func grantTrial(duration: Duration = .seconds(14 * 86_400))
    public func expireTrial()
    public func grantPermanentLicense()
    public func setFree()
    public func setPro(_ isPro: Bool)
    public func setPermanentLicense(_ hasPermanentLicense: Bool)
    public func setBillingGracePeriod(_ isInBillingGracePeriod: Bool)
    public func setTrial(_ trial: TrialStatus)
    public func setEntitlement(
        isPro: Bool,
        hasPermanentLicense: Bool,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none
    )
    public func setRestoreShouldFail(_ shouldFail: Bool)
    public func setRefreshShouldFail(_ shouldFail: Bool)
    public func setArtificialDelay(_ delay: Duration)
}

public enum SimulatedPaywallError: LocalizedError, Sendable, Equatable, Hashable {
    case restoreFailed
    case refreshFailed
}
```

### `SwiduxStoreKitPaywall`

An opt-in library product (`import SwiduxStoreKitPaywall`) providing a native StoreKit 2 `PaywallService` (`StoreKitPaywallService`) with zero third-party dependencies and zero bundled UI.

Configure it with a preset one-liner or the declarative `@resultBuilder` DSL:

```swift
// Lifetime unlock + 14-day free trial
let service = StoreKitPaywallService(
    configuration: .lifetime(
        productID: "com.example.app.lifetime",
        trial: .days(14, anchor: .appTransaction(fallbackStore: keychain))
    )
)

// Subscriptions + lifetime + trial + version grandfathering
let service = StoreKitPaywallService {
    Subscription("com.example.pro.monthly", "com.example.pro.annual")
    Lifetime("com.example.pro.lifetime")
    Trial.weeks(2, anchor: .appTransaction(fallbackStore: keychain))
    Grandfather(iOSBuildBefore: "42", macOSVersionBefore: "2.0")
}
```

For custom paywall views, `StoreKitPaywallService` exposes `products() async throws -> [StoreKitProduct]`, `product(for:) async throws -> StoreKitProduct`, `purchase(_:) async throws -> StoreKitPurchaseResult`, and UIKit-scene-anchored `purchase(_:confirmIn:)` (required on visionOS where `purchase(_:)` is unavailable), plus `.storeKitPaywallService(_:)` for SwiftUI environment injection. Active app-level trials automatically emit `.expired(endedAt:)` on `customerInfoStream()` when `expiresAt` passes while the app is open, and clear to `.none` once a lifetime unlock is purchased. See <doc:PluginStoreKitPaywallReference> for the complete StoreKit 2 API reference.

### `SwiduxDevPaywallUI`

A separate, opt-in library product (`import SwiduxDevPaywallUI`) providing a bare-bones debug paywall sheet. Attach `.devPaywall(store:state:service:action:)` when wiring directly to `Store`, or the observed-slice `.devPaywall(state:service:onAction:)` overload. It is a development stand-in, not a drop-in for a provider's modifier: adopting a real provider changes this call site (see "Moving to a real provider" below):

```swift
someView.devPaywall(
    store: store,
    state: \.paywall,
    service: simulatedPaywallService,
    action: AppAction.paywall
)

// Or from an observed slice:
someView.devPaywall(
    state: store.paywall,
    service: simulatedPaywallService,
    onAction: { store.send(.paywall($0)) }
)
```

The sheet shows the live `PaywallState`, grant buttons, real Restore/Refresh flows, and QA failure/latency toggles. On macOS the sheet uses a 400×600 minimum, matching the vendor paywall UI. Hold a **single** `SimulatedPaywallService` instance and pass it to both `Store.configured()` (as the plugin's `service:`) and `.devPaywall(...)`:

```swift
@State private var paywallService: SimulatedPaywallService
@State private var store: AppStore

init() {
    let service = SimulatedPaywallService()
    _paywallService = State(initialValue: service)
    _store = State(initialValue: .configured(paywallService: service))
}
```

This is the one place a dev/QA service is intentionally constructed outside `Store.configured()`, because the debug UI must drive the same instance the plugin observes. Swapping to a real provider removes the shared-instance wiring and the `SwiduxDevPaywallUI` import along with the two-line `Store.configured()` change.

#### Moving to a real provider

`.devPaywall(state:service:onAction:)` takes a `SimulatedPaywallService` because its buttons drive that service. A provider modifier has no such argument, and its name is provider-specific, so the call is replaced rather than kept. For the RevenueCat adapter, change:

```swift
someView.devPaywall(
    state: store.paywall,
    service: simulatedPaywallService,
    onAction: { store.send(.paywall($0)) }
)
```

to:

```swift
import SwiduxRevenueCatPaywallUI

someView.revenueCatPaywallAndCustomerCenter(
    state: store.paywall,
    onAction: { store.send(.paywall($0)) }
)
```

The `state:` and `onAction:` arguments carry over unchanged. The `service:` argument is dropped, and the plugin's `service:` in `Store.configured()` becomes `RevenueCatPaywallService`. The provider modifier also presents the customer center from the same `PaywallState`, which the development sheet does not. Attach it once, to one app-wide host.

`revenueCatPaywallAndCustomerCenter` appears in `SwiduxRevenueCatPaywall` releases after 1.1.0. Release 1.1.0 and earlier spell the same modifier `.revenueCatPaywall(state:send:)`, with the closure labeled `send:` instead of `onAction:`. The provider's own [DocC reference](https://heirloomlogic.github.io/SwiduxRevenueCatPaywall/documentation/swiduxrevenuecatpaywall/) is the authority for the signature your pinned version ships.

## Action semantics

Each case below describes the state mutation the plugin performs and the effect (if any) it returns.

### `request(reason: String)`

Sets `isPresented = true` and stores `requestedReason`. Returns no effect. Dispatch this when a feature needs to gate behind a purchase.

### `dismiss`

When `requestedReason != nil` (`isPresented == true`), clears `requestedReason` (setting `isPresented = false`) and returns an effect that dispatches `.refreshCustomerInfo` so the entitlement is reconciled after the sheet closes (the user may have purchased while the sheet was up). When `requestedReason == nil` (the sheet is not presented), `.dismiss` is a no-op returning `nil`.

### `observeCustomerInfo`

Returns a long-lived effect keyed by `PaywallPlugin.observeEffectID` that consumes `PaywallService.customerInfoStream()` and dispatches `.customerInfoUpdated` for every snapshot (followed by `.customerInfoStreamEnded(streamID:)` when the stream finishes). Dispatch once on app launch (typically from a `.task` on the root view). Idempotent: `PaywallPlugin` tracks the active stream internally and guards against double-subscription, so a re-dispatched `.task` (view identity change, scene reconnect) won't start a duplicate stream.

### `customerInfoStreamEnded(streamID: UUID)`

Emitted internally by the observation effect when the stream finishes. Clears internal stream tracking if `streamID` matches the active stream, without altering entitlement state or `isLoading`. App code does not dispatch this directly.

### `refreshCustomerInfo`

Sets `isLoading = true`. Returns a one-shot effect that calls `PaywallService.customerInfo()` and dispatches `.customerInfoUpdated` on success or `.refreshFailed` on error (or `.refreshCancelled(requestID:)` on cancellation).

### `customerInfoUpdated(EntitlementSnapshot)`

For `.live` and `.cache` snapshots, sets `isPro`, `hasPermanentLicense`, `isInBillingGracePeriod`, and `trial` from the snapshot, clears `isLoading`, and clears `error`. For `.cacheSeed` snapshots, populates those four entitlement fields only if no resolved snapshot has arrived yet (leaving `isLoading` and `error` unchanged), and is a no-op once resolved. Always returns no effect. The plugin emits this internally; your code rarely dispatches it directly. Note that the plugin emits this on **every** snapshot (each `customerInfoStream()` value, every `refreshCustomerInfo`/`restorePurchases`), not only on entitlement changes — observe `PaywallState` (or a value derived from it) for transitions rather than mapping this action directly. See <doc:PluginArchitecture#Service-Result-Actions-and-Transition-Observation>.

### `refreshFailed(String)`

Sets `error` to the given message and clears `isLoading` (unless another refresh or restore is still in flight). Returns no effect.

### `refreshCancelled(requestID: UUID)`

Emitted internally when a refresh or restore task is cancelled (or when a restore completes after a newer stream snapshot has already arrived). Clears `isLoading` for that request if still current, leaving entitlements and `error` unchanged. App code does not dispatch this directly.

### `restorePurchases`

Sets `isLoading = true`. Returns a one-shot effect that calls `PaywallService.restorePurchases()` and dispatches `.customerInfoUpdated` on success or `.refreshFailed` on error.

A restore is a write, so its result is the newest entitlement when it completes. Refreshes are ordered by when they start, and a newer result supersedes an older refresh; a refresh never supersedes a restore. If the user closes the sheet mid-restore (which dispatches `.refreshCustomerInfo`), the refresh may land first, and the restore's snapshot or error still lands when the restore completes. The exception is a live `customerInfoStream()` update delivered after the restore began: the provider's feed is at least as new as the restore (and a feed that reflects restores, as RevenueCat's does, re-emits the restored state), so the restore's snapshot is dropped. Its error, if it fails, still lands. `isLoading` stays `true` while the restore runs, until it finishes or a newer snapshot lands: a provider can leave a restore suspended indefinitely, so a later refresh or stream update clears the spinner rather than wait on it.

### `presentCustomerCenter` / `dismissCustomerCenter`

Toggle `isCustomerCenterPresented`. No effects. Bind these to a separate sheet if your purchase backend exposes a customer-center UI (RevenueCat does).

### `openManageSubscriptions`

Returns an effect that opens `itms-apps://apps.apple.com/account/subscriptions` via the configured `openURL` handler. This deep-links into the Settings → Subscriptions page on iOS and the equivalent on macOS.

### `reset`

Resets `PaywallState` back to its free defaults, cancels any active `customerInfoStream()` observation (`ObserveCustomerInfoID`), in-flight refreshes, pending dismiss-triggered refreshes, and in-flight restores, and clears cached entitlements on the service (`clearCache()`). Use on sign-out or account switches.

## Implementing a `PaywallService`

The plugin is purchase-agnostic. It does not know about products, prices, transactions, or vendor SDKs. Your conformer is responsible for translating whatever a backend reports into an `EntitlementSnapshot`.

The protocol has three required methods and one defaulted cache-clearing hook:

- **`customerInfo() async throws -> EntitlementSnapshot`** — One-shot fetch of the current entitlement. The plugin calls this from `.refreshCustomerInfo`.
- **`customerInfoStream() -> AsyncStream<EntitlementSnapshot>`** — Long-lived stream that yields every time the entitlement changes (purchase completes, subscription expires, family sharing update, etc.). The plugin consumes it from `.observeCustomerInfo`.
- **`restorePurchases() async throws -> EntitlementSnapshot`** — Performs a restore against the user's account and returns the resulting entitlement.
- **`clearCache() -> Bool`** — Optional `@discardableResult` hook (defaults to returning `true`) called when `.paywall(.reset)` runs so caching decorators such as `ResilientPaywallService` drop account-specific snapshots on sign-out.

Note what the protocol does **not** require: no product list, no purchase method, no receipt validation. Purchases happen inside whichever paywall UI you present (a RevenueCat paywall view, your own StoreKit-backed sheet, etc.). The plugin only cares about the entitlement that results.

A typical RevenueCat conformer holds a reference to the SDK and bridges its delegate or async APIs into `EntitlementSnapshot` values. A vanilla StoreKit conformer iterates `Transaction.currentEntitlements` and listens to `Transaction.updates`. Either way, the plugin stays the same.

## See Also

- <doc:HowToAddAPaywall>
- <doc:PluginStoreKitPaywallReference>
- <doc:PluginArchitecture>
