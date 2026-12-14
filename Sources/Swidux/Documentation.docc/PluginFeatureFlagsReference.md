# SwiduxFeatureFlags Reference

API reference for the `SwiduxFeatureFlags` library — typed feature flags, A/B variants, and remote-tunable scalar values backed by a Swidux-defined JSON wire format.

## Overview

`SwiduxFeatureFlags` is a domain plugin that owns a `FeatureFlagsState` slice, fetches a JSON wire format via a provider-agnostic `FeatureFlagsService`, and answers reads against state. Bucketing is a pure hash, so reads are synchronous and work offline.

Three flag types from one wire format:

- **boolean** — on/off with rollout percentage (0–100).
- **variant** — string-typed weighted variants for A/B tests.
- **value** — typed remote-tunable scalar (`Bool` / `Int` / `Double` / `String`).

For end-to-end wiring, see <doc:HowToAddFeatureFlags>.

## Library target

- Product: `SwiduxFeatureFlags`
- Import: `import SwiduxFeatureFlags`

## Wire format

```json
{
  "version": 1,
  "flags": {
    "new_onboarding": { "type": "boolean", "rollout": 25 },
    "checkout_layout": {
      "type": "variant",
      "variants": [
        { "value": "control", "weight": 50 },
        { "value": "treatment", "weight": 50 }
      ]
    },
    "max_free_uploads": { "type": "value", "value": 5 }
  }
}
```

The plugin rejects unknown `version` values and falls back to the last-known-good cache. Defaults always live in Swift at the call site — this keeps them type-checked and forces "what if missing?" thinking.

### Schema evolution

Each entry in `flags` decodes on its own. An entry whose `type` the running build doesn't know is skipped, and the rest of the document applies; a read of the skipped flag behaves as if the flag were absent from the config. Up to five sanitized skipped entries (sorted by flag key) are logged at error level to the `swidux` subsystem, `featureflags` category, with the sanitized flag key and type public, plus an error-level remainder count when more than five entries have unknown types.

An entry with a known type and a malformed body still rejects the whole document, as does an entry with no `type`. A rollout outside 0–100, variant weights that don't sum to 100, or a `value` that isn't a JSON scalar is a publishing error, not a newer schema, so the plugin keeps its last-known-good config.

Two rules keep builds already in the field working as the format grows:

- **A new flag type is additive only when every build reading the endpoint skips unknown types.** Skipping shipped in 2.0.0. Builds on 1.10.0 or earlier reject the whole document on an unknown `type`, so if any are still in the field, serve the new type from a new resource such as `/<appID>/flags-v2`, as the next rule describes. Once every build has the skip, publish on the existing endpoint: a build that predates the type skips that one flag and keeps applying the others. Changing an existing key to a new type looks the same to those builds: the flag reads as absent and takes its Swift default, because each fetch replaces the whole config and no per-flag last-known-good value is kept.
- **Never bump `version` on an endpoint that shipped builds read.** Every build that predates the bump rejects the whole document from then on: installs with a cached config stay on it, and fresh installs get no remote flags. Ship a breaking schema as a new resource, such as `/<appID>/flags-v2`, and keep serving the old one to the builds that read it. A server that returns 404 for resources it doesn't serve, as <doc:HostingRemoteConfig> recommends, needs the new resource added to its list.

## Bucketing and identity

`bucket = fmix64(FNV1a64(lengthPrefixed(bucketingID, flagKey))) % 10_000`

A boolean flag is on when `bucket < rollout * 100`. Variant weights scale the same way: with weights `[50, 25, 25]`, buckets `0..<5_000` get the first variant, `5_000..<7_500` the second, and `7_500..<10_000` the third.

- **Stable per `(bucketingID, flagKey)` pair.** Same input always produces the same bucket. Changing the function re-buckets every user, so it changes only in a major release. 3.0.0 upgraded from 32-bit `fmix32(FNV1a(id + ":" + flagKey))` to 64-bit `fmix64` over 64-bit little-endian byte-length-prefixed UTF-8 framing (`[len(id)][id][len(flagKey)][flagKey]`), eliminating `":"` and NUL-byte boundary collisions across any identity format (such as OAuth IDs `"auth0:123"`).
- **Per-flag.** A user isn't always in the "early" group across different flags. Two flags' cohorts are independent at any rollout size: of the users in one flag's 1% canary, about 1% are also in another flag's 1% canary.
- **Identity resolution.** When a `userIDKeyPath` is configured *and* the current user ID is non-nil, that is used. Otherwise the **device ID** is used (the plugin's required `deviceIDKeyPath`). Anonymous users get a stable per-install identity; logged-in users get stable cross-device assignment. A user's variant *can* shift once at login — acceptable for nearly all real use cases.

64-bit FNV-1a with MurmurHash3's `fmix64` finalizer was chosen because it's simple, dependency-free, and collision-resistant across millions of users. It is not GrowthBook-compatible, so an app migrating from GrowthBook re-buckets about half of every 50/50 experiment.

### The device ID must be stable across reinstall

Bucketing is only stable if the fallback identity is. The plugin takes a non-optional `deviceIDKeyPath: KeyPath<State, String>` into your `AppState`, so the *app* owns the identity and the *same* value can drive analytics (`AnalyticsIdentity(userID: \.deviceID, …)`) — one identity, so A/B exposure correlates with the user analytics reports against.

Mint it once at launch with the shared core helper, backed by the Keychain so it survives reinstall, and seed it into the slice via `FeatureFlagsState.hydrated(from:deviceID:service:userID:defaultConfig:)`:

```swift
public init(
    state: WritableKeyPath<RootState, FeatureFlagsState>,
    action toRootAction: @escaping @MainActor (FeatureFlagsAction) -> RootAction,
    extractAction: @escaping @MainActor (RootAction) -> FeatureFlagsAction?,
    service: any FeatureFlagsService,
    deviceIDKeyPath: KeyPath<RootState, String>,
    keyValueStore: any KeyValueStore,
    userIDKeyPath: KeyPath<RootState, String?>? = nil,
    refreshPolicy: RefreshPolicy = .automatic,
    fetchTimeout: Duration = .seconds(30),
    onExposure: (@MainActor (RootState, String, FlagValue) -> RootAction?)? = nil,
    now: @escaping @MainActor () -> Date = { Date() }
)
```

In Store.configured() with Keychain-backed device identity:

```swift
// In Store.configured()
let deviceID = KeychainKeyValueStore(service: "com.example.app").deviceIdentity()

let plugin = FeatureFlagsPlugin<AppState, AppAction>(
    state: \.featureFlags, action: AppAction.featureFlags, extractAction: { … },
    service: service,
    deviceIDKeyPath: \.deviceID,          // app-owned, Keychain-backed
    keyValueStore: kv,
    userIDKeyPath: \.auth.currentUserID   // optional; authed identity wins when set
)

let initial = AppState(
    featureFlags: .hydrated(from: kv, deviceID: deviceID, service: service),
    deviceID: deviceID
)
```

A `UserDefaults`-backed identity regenerates on reinstall (QA ad-hoc builds, test installs), which silently re-buckets users and breaks A/B assignment — use `KeychainKeyValueStore` for the identity. The flags *config cache* can still live in a lighter store.

## Evaluation order

For each read, in priority:

1. **Local override present?** Return it.
2. **Flag in remote config?** Evaluate (rollout / variant assignment / value lookup).
3. **Otherwise** return the Swift-side default.

## Persistence

- **Device ID** is app-owned and minted once via `KeyValueStore.deviceIdentity()` (Keychain-backed). Seeded into the slice at `FeatureFlagsState.hydrated(from:deviceID:service:userID:defaultConfig:)` and kept in sync from `deviceIDKeyPath`. The plugin no longer mints its own bucketing identity.
- **Last-known config** persisted after every successful refresh in a v3 envelope (`swidux.featureFlags.config.v3`) keyed to `service.cacheScope` (for `HTTPFeatureFlagsService`, a precomputed SHA-256 digest of the endpoint URL; `nil` for unscoped services such as `StaticFeatureFlagsService`), with optional `defaultConfig:` support before first network success. Corrupt (`.undecodable`) cache entries are purged automatically at hydration.
- **Local overrides** *not* persisted by default. Restart = clean state. Use typed convenience factories `.setLocalOverride(.newOnboarding, to: true)` and `.clearLocalOverride(.newOnboarding)` when dispatching overrides.
- **Exposure deduplication** is session-scoped inside `FeatureFlagsPlugin` and *not* persisted. New session = fresh exposure events.

## Governance: no forever flags

Owner and expiry are **required** metadata for every flag, enforced by a single unit test rather than the wire format (the JSON stays dumb and fail-open). Declare a manifest with the type-erasing factories — `owner` and `expires` are non-optional, so a flag can't be registered without them — and use `FlagGovernance.date(year:month:day:)`, `duplicateKeys(in:)`, `expirationReport(_:)`, or `audit(_:knownConfig:asOf:)`:

```swift
nonisolated enum FlagManifest {
    static let all: [FlagDescriptor] = [
        .bool(.newOnboarding, owner: "growth",
              expires: FlagGovernance.date(year: 2028, month: 1, day: 1),
              purpose: "New onboarding flow"),
        .variant(.checkoutLayout, owner: "checkout",
                 expires: FlagGovernance.date(year: 2028, month: 1, day: 1),
                 purpose: "Checkout A/B"),
    ]
}

@Test func noForeverFlags() {
    let issues = FlagGovernance.audit(FlagManifest.all)
    #expect(issues.isEmpty, "\(issues.joined(separator: "\n"))")
}
```

When a flag passes its expiry, duplicates a key, leaves its `owner` or `purpose` empty/whitespace, or disagrees with `knownConfig` (missing flag type, unparsable variant arm, incompatible scalar type, or unmanifested remote key), the governance test fails naming each issue, flag, and owner — so stale, malformed, or mismatched flags can't survive quietly. (`FlagGovernance.date(year:month:day:)` returns `.distantPast` for invalid Gregorian calendar dates so invalid deadlines trigger expiry alerts immediately.) Passing `knownConfig:` to `audit` also validates `knownConfig`'s schema version and flag invariants. This has no effect on runtime evaluation, though `FeatureFlagsState`'s read methods enforce `version == 1` even on directly constructed states.

> The manifest is the single declaration site, so a typed flag key never added to it escapes governance. Closing that gap fully would need a macro; until then, convention plus code review covers it.

## Exposure tracking

A/B testing is only analytically valid if you know which users actually saw each variant — bucketing alone is insufficient because the code path branching on the flag might never execute.

```swift
store.send(.featureFlags(.recordExposure(of: .checkoutLayout)))
```

Or via the SwiftUI sugar — attach `.recordsExposure` outside any arm branch so every cohort arm is recorded equally:

```swift
Group {
    if store.featureFlags.variant(of: .checkoutLayout) == .wizard {
        WizardView()
    } else {
        ClassicCheckoutView()
    }
}
.recordsExposure(of: .checkoutLayout, store: store, state: \.featureFlags, action: AppAction.featureFlags)
```

Passing `state: \.featureFlags` uses Swidux's typed observer key path with zero `Mirror` reflection. Note also that `FlagExposure` conforms to `CustomStringConvertible` and redacts `bucketingID` from logs and `String(describing:)` output.

Pass the typed flag, not its key. The plugin evaluates the exposure through the same path as the read, so the recorded value is the one the user saw:

- A local override the read ignores (the wrong type for the flag) is ignored by the exposure too.
- A remote variant your enum can't parse makes the read return the Swift default, and records **no** exposure. The user was assigned an arm they weren't shown — typically an arm added server-side before the app version that knows it — so counting them in either arm would skew the experiment.
- If the read passed an explicit `bucketingID:`, pass the same one to `recordExposure(of:bucketingID:)` or the modifier.

The plugin records the first exposure of each `(bucketingID, flag, value)` tuple per session and fires `onExposure` (passed at plugin init) for it across `BoolFlag`, `VariantFlag`, and `ValueFlag` (each tracking the active identity and `.resetExposures`). A reassignment — sign-in switching the bucketing identity, or a refresh changing the rollout — records an exposure for the new identity or rendered value, whereas alternating between already-exposed identities or toggling a local override off and back on does not re-fire.

Returning an `AppAction` from `onExposure` dispatches through the `Store` after plugin construction — avoiding a circular reference to `Store` while honoring `AnalyticsPlugin`'s opt-out consent gate, auto-identify ordering, and current-screen enrichment. The callback receives `(rootState, flagKey, renderedValue)` so you can read adjacent slices without extra plumbing:

```swift
let flags = FeatureFlagsPlugin<AppState, AppAction>(
    state: \.featureFlags,
    action: AppAction.featureFlags,
    extractAction: { if case .featureFlags(let a) = $0 { return a } else { return nil } },
    service: service,
    deviceIDKeyPath: \.deviceID,
    keyValueStore: kv,
    onExposure: { _, key, value in
        let analyticsValue: AnalyticsValue = switch value {
        case .bool(let v): .bool(v)
        case .int(let v): .int(v)
        case .double(let v): .double(v)
        case .string(let v): .string(v)
        }
        return .analytics(.track(AnalyticsEvent(
            "feature_flag_exposed",
            ["flag": .string(key), "value": analyticsValue]
        )))
    }
)
```

## Refresh policy

```swift
public enum RefreshPolicy: Sendable, Equatable, Hashable {
    case manual                                      // every .refresh fetches
    case automatic(minInterval: Duration)            // debounce; default .seconds(300)

    public static let automatic: RefreshPolicy       // .automatic(minInterval: .seconds(300))
}
```

Apps dispatch `.refresh` from `App.scenePhase` transitions (or `.forceRefresh` to bypass `RefreshPolicy.automatic` and supersede any in-flight `.refresh`); `.automatic(minInterval:)` debounces only while both wall-clock (`0 <= now() - lastFetchedAt < minInterval`) and in-memory monotonic (`ContinuousClock`) elapsed time since the plugin's last `.refreshSucceeded` remain within `minInterval`, so backward wall-clock jumps or rollbacks cannot starve refreshes and frequent `.refresh` dispatches stay safe. The plugin does not subscribe to `UIApplication` notifications — wiring stays in the host app.

## Service protocol

```swift
public protocol FeatureFlagsService: Sendable {
    func fetch() async throws -> FeatureFlagsConfig
    var cacheScope: String? { get }
}
```

`cacheScope` defaults to `nil` in a protocol extension; caching, hydration, and evaluation all live in the plugin.

The plugin bounds every fetch with its `fetchTimeout:` init parameter (default `.seconds(30)`; a non-positive duration disables the plugin-level timeout). A fetch still running at the deadline is cancelled and reported as `.refreshFailed`, and its result is dropped if it arrives later. That keeps a custom service that never returns from holding `isFetching`, which would otherwise block every later `.refresh` for the session. Keep the value above your service's own timeout (`HTTPFeatureFlagsService` defaults to `.seconds(10)`) so the service's error is the one reported.

### Built-in services: `HTTPFeatureFlagsService` and `StaticFeatureFlagsService`

`HTTPFeatureFlagsService` decodes remote JSON over an ephemeral `URLSession` by default (persistent caches and cookies disabled when `session:` is `nil`) and exposes a SHA-256 hex digest of its endpoint URL as `cacheScope`. Apps host their JSON anywhere — static file on a CDN, Cloudflare Worker, their own server. Zero backend infrastructure required. See <doc:HostingRemoteConfig> for what the server must return in each case.

The URL must be **HTTPS** (`http` is allowed only for `localhost`, `127.0.0.1`, and `::1` development servers; anything else is a precondition failure at init). Responses over 1 MB, non-2xx statuses, `version != 1`, configs exceeding `2_048` flags, and malformed variant definitions (empty array, > 256 variants, negative weights, weights not summing to 100) fail decoding (and unknown-type error logs are sanitized and capped at five per decode plus a remainder summary) — in every case the plugin keeps its last-known-good cached config.

For Xcode Previews, deterministic tests, or bundled-config prototypes, pass `StaticFeatureFlagsService(config:)` to return an in-memory `FeatureFlagsConfig` without hitting the network.

Third-party adapters (LaunchDarkly, GrowthBook, Statsig) conform to the same `FeatureFlagsService` protocol without changing the plugin.

### Diagnostics

A failed refresh keeps the current config, so nothing on screen changes. The plugin logs it at error level to the `swidux` subsystem, `featureflags` category, with a summary of the error. When the service is `HTTPFeatureFlagsService`, the line also names its URL, without the query, fragment, or credentials; other services' failures are logged without one. A non-2xx response to `HTTPFeatureFlagsService` names its status, so a wrong URL reads as `HTTP 404`. The plugin remembers only the last failure it logged, in memory: a failure identical to it is skipped until a refresh succeeds, so an outage is logged once per launch as long as the error stays the same, and a different error is logged again. A cancelled refresh (`CancellationError`, `URLError.cancelled`, or effect cancellation) isn't logged and dispatches `.refreshCancelled` (clearing `isFetching` without updating `lastFetchError`); any non-cancellation failure records `lastFetchError`.

In debug builds, an `HTTPFeatureFlagsService` response that is 2xx and carries `X-Config-Source: default` logs at warning level, `remoteconfig` category. A config worker can send that header when nothing is stored under the requested key and it serves its fallback instead, which usually means the app ID in the URL is wrong. See <doc:HostingRemoteConfig>.

## Typed flag keys and actions

```swift
public protocol FlagScalar: Sendable, Hashable {
    var flagValue: FlagValue { get }
    init?(flagValue: FlagValue)
}

public struct BoolFlag: Sendable, Hashable
public struct VariantFlag<Variant>: Sendable
where Variant: RawRepresentable & Sendable, Variant.RawValue == String // Equatable & Hashable when Variant is
public struct ValueFlag<Value: FlagScalar>: Sendable, Equatable, Hashable
public struct FlagExposure: Sendable, Equatable, Hashable, CustomStringConvertible
public enum FlagValue: Sendable, Hashable, Codable // also conforms to ExpressibleByBoolean/Integer/Float/StringLiteral, exposes boolValue/intValue/doubleValue/stringValue & scalar(as:)
public enum FeatureFlagsAction: Sendable, Equatable, Hashable
```

Read API on `FeatureFlagsState`:

```swift
state.isEnabled(.newOnboarding)
state.variant(of: .checkoutLayout)
state.value(of: .maxFreeUploads)
```

Reads are pure synchronous functions. Observation is per *property* of the slice, not per flag: every read depends on `config` and `localOverrides` (and bucketed reads on the resolved identity), so a view that reads any flag re-renders whenever the config changes — even if the flag it reads is unchanged. A refresh that returns an identical config doesn't notify, because the assignment is equality-checked. `StaticFeatureFlagsService` conforms to `Equatable` and `Hashable`.

## Action semantics (selected)

`refreshSucceeded(FeatureFlagsConfig, fetchedAt:)` validates all `FeatureFlagsConfig` invariants — rejecting configs whose `version != 1`, exceed `2_048` flags, contain boolean rollouts outside `0...100`, empty or `> 256` variant arrays, variant weights outside `0...100` or not summing to `100`, or non-finite `Double` values — and is otherwise dispatched for every fetch that succeeds, including one that returns an unchanged config. Externally cancelling the active refresh (for example via `Store.cancelEffects()` or throwing `CancellationError` / `URLError.cancelled`) dispatches `.refreshCancelled` once for that generation, clearing `isFetching` without altering `config` or `lastFetchError`; superseding an earlier `.refresh` via `.forceRefresh` silently cancels and discards the superseded generation while keeping `isFetching == true` for the replacement fetch. Dispatch `.resetExposures` to clear session exposure deduplication (for instance on sign-out). A `.refresh` that is debounced by `RefreshPolicy.automatic`, or that arrives while a fetch is already in flight, does not fetch and dispatches nothing. Consume config transitions by observing `FeatureFlagsState` or a value derived from it — not by mapping this action. See <doc:PluginArchitecture#Service-Result-Actions-and-Transition-Observation>.
