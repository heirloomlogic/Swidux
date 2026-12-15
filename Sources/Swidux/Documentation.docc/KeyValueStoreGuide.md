# KeyValueStore

Persist scalar preferences like theme, sort order, or last-seen version — testably, with type-safe keys.

## Overview

``KeyValueStore`` is a small protocol for one-shot scalar values that don't belong in a full database. Three implementations ship:

- ``UserDefaultsKeyValueStore`` — production, backed by any `UserDefaults` suite
- ``KeychainKeyValueStore`` — production, backed by the system Keychain (survives reinstall)
- ``InMemoryKeyValueStore`` — tests, dictionary-backed, reference semantics

Inject through your `Environment`, hydrate state at startup, and write from
effects. Reducers stay pure.

```swift
public protocol KeyValueStore: Sendable {
    func value<Value>(_ key: KVKey<Value>) -> Value?
    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value>
    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool
    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool
    func contains<Value>(_ key: KVKey<Value>) -> Bool
}

public protocol SecureKeyValueStore: KeyValueStore {}
```

All values are JSON-encoded as `Data`. Reads and writes go through ``KVKey``,
which pairs a backing-store name with its `Codable` value type at compile time.

## When to Use What

| Need | Use |
|---|---|
| Collection of domain records (decks, cards, sessions) | Your database in `AppEnvironment` (see <doc:HowToAddPersistence>) |
| Scalar preference (theme, sort order, last-seen version) | ``KeyValueStore`` (UserDefaults) |
| Anonymous device identity that must survive reinstall | ``KeyValueStore`` (Keychain) |
| Last-known-good entitlement cache (offline pro gate) | ``KeyValueStore`` (Keychain) — backs `ResilientPaywallService` |

Your database handles many-of-a-kind data with queries and migrations. `KeyValueStore` is for one-of-a-kind values that you read once at startup and overwrite on change.

### UserDefaults vs Keychain

| | ``UserDefaultsKeyValueStore`` | ``KeychainKeyValueStore`` |
|---|---|---|
| Survives reinstall? | No | Yes (this-device-only by default) |
| Backup / device migration | Included | Excluded with default accessibility |
| Throughput | Fast (in-memory cache) | Slower (system call) |
| Visible to other apps? | No (per app/group) | Optionally (App Groups via `accessGroup:`) |
| Best for | Theme, sort order, feature toggles, last-seen version | Anonymous device ID, opaque tokens, last-known-good entitlement |

The Keychain costs more per access — hydrate once at launch and observe state
afterward, never read inside a reducer.

Prefer the Keychain for anything a user could gain by forging it. A
last-known-good entitlement cache, trial anchor, or parental-gate lockout
counter is the clearest case: an editable `UserDefaults` plist (directly or via
a doctored-backup restore) would let a spoofed value unlock the app or bypass a
cooldown. `SwiduxPaywall`'s `ResilientPaywallService`, `SwiduxStoreKitPaywall`'s
trial persistence, and `SwiduxParentalGate`'s lockout persistence
(`ParentalGatePlugin` / `ParentalGateState.hydrated`) all enforce
``SecureKeyValueStore`` at compile time — pass ``KeychainKeyValueStore`` in
production (``InMemoryKeyValueStore`` also conforms for tests).
``KeyValueStore/deviceIdentity(key:)`` likewise belongs on
``KeychainKeyValueStore`` in shipping apps and gracefully falls back to a
process-scoped session UUID on unentitled hosts (`errSecMissingEntitlement` /
`OSStatus` −34018) or locked keychains without overwriting stored items.

### macOS entitlements

`KeychainKeyValueStore` uses the data-protection keychain, so it never raises
a user prompt — no "Always Allow / Deny" dialog, no locked-keychain prompt, no
Touch ID / Face ID challenge.

> Tip: Any macOS app (sandboxed or unsandboxed) using the data-protection
> keychain needs a keychain entitlement, even when not sharing items across an
> access group. Xcode supplies `com.apple.application-identifier` automatically
> for provisioning-profile–signed builds; otherwise add an explicit
> `keychain-access-groups` entry:
>
> ```xml
> <key>keychain-access-groups</key>
> <array>
>     <string>$(AppIdentifierPrefix)com.example.myapp</string>
> </array>
> ```
>
> Without it, the first `setValue` fails with `errSecMissingEntitlement`
> (`OSStatus` −34018). This is a build/signing condition, not a runtime
> prompt. iOS / iPadOS / tvOS / watchOS / visionOS need no extra entitlement.

### Unsigned builds and test hosts

A build made with `CODE_SIGNING_ALLOWED=NO` embeds no entitlements at all, so
`keychain-access-groups` never reaches the binary and every write returns
−34018. Test hosts and most CI invocations are built that way, which puts the
entitlement advice above out of reach: there is nothing to attach it to.

`KeychainKeyValueStore` treats that as an environment condition rather than a
bug: it logs, returns `false`, and carries on. Reach for the returned value
where the app has something to fall back to.

```swift
let identity = keychain.deviceIdentity()   // usable even if nothing persisted
```

``KeyValueStore/deviceIdentity(key:)`` already works this way — a failed write
yields a session-local identity instead of a crash. Adopters do not need to
detect XCTest and swap in a different store.

Adding a `keychain-access-groups` entry has a cost worth weighing: it makes the
app require a provisioning profile for any signed build, which breaks ad-hoc and
local unsigned builds that otherwise run fine. Add it because you want the access
group, not to silence −34018.

Encryption, accessibility, iCloud-sync exclusion, and backup exclusion are
identical whichever entitlement you use — the access group only controls
*which of your own apps* can read an item, never third parties or the cloud.
For a private device ID, in order of strictness:

1. **Most private:** profile-signed build + `accessGroup: nil`, relying on the
   implicit `com.apple.application-identifier` group. No other app — even same-team —
   can be entitled to it. Mirrors the iOS default; zero sharing surface.
2. **Practically equivalent:** a profile-signed build with an explicit
   `keychain-access-groups` array whose only entry is the team-prefixed bundle
   id (the snippet above). Use when you want an explicit access group (not to
   work around unsigned local / CI builds, where no entitlements are embedded
   and `keychain-access-groups` does not help). Only delta: a same-team app
   you sign could also declare that string.
3. **Intentional sharing only:** a shared group string. The *first* element
   becomes the default group for new items — never put a shared group first
   for private data.

## Device-Identity Pattern

The original motivation for ``KeychainKeyValueStore`` was apps without user
auth that still want stable identity for analytics. Mint a UUID once with the
``KeyValueStore/deviceIdentity(key:)`` helper, hydrate into `AppState` at launch,
and feed it to `AnalyticsIdentity`. The *same* `deviceID` is also the stable
feature-flag bucketing identity (the plugin's `deviceIDKeyPath`), so analytics
and A/B exposure share one identity:

```swift
// `KVKey.deviceID` and `deviceIdentity()` ship with Swidux.

// In Store.configured(), before constructing the store:
let kv = KeychainKeyValueStore(service: "com.example.myapp")
let deviceID = kv.deviceIdentity()   // reads, or mints-and-persists, a stable UUID

let initialState = AppState(deviceID: deviceID, /* … */)
```

Then in the analytics plugin wiring:

```swift
AnalyticsPlugin<AppState, AppAction>(
    state: \.analytics,
    extractAction: { if case .analytics(let a) = $0 { return a }; return nil },
    service: analytics,
    identity: AnalyticsIdentity(userID: \.deviceID, userProperties: { _ in [:] })
    // …
)
```

The closure-based `userID` keypath runs on every dispatch, so the value
**must** live in state — never call into the Keychain from the closure. Hydrate
once; observe state.

## Type-safe Keys

Declare each key once on ``KVKey`` so the value type travels with the name —
no magic strings at call sites:

```swift
nonisolated extension KVKey where Value == Theme {
    static let theme = KVKey<Theme>("theme")
}

nonisolated extension KVKey where Value == SortOrder {
    static let sortOrder = KVKey<SortOrder>("sortOrder")
}

nonisolated extension KVKey where Value == String {
    static let lastSeenVersion = KVKey<String>("lastSeenVersion")
}
```

Then read and write through static-member literals. The compiler enforces
that the value type matches what you declared:

```swift
let theme = store.value(.theme) ?? .system            // Theme
store.setValue(theme, for: .theme)
store.setValue(.alphabetical, for: .sortOrder)
store.removeValue(for: .lastSeenVersion)
```

A typo or wrong type produces a compile error, not a silent miss at runtime.
Centralizing keys on ``KVKey`` also gives you autocomplete and a single place
to audit your preference surface.

## Wiring

### 1. Add to your environment

```swift
struct AppEnvironment: Sendable {
    var keyValue: any KeyValueStore

    static func live() -> AppEnvironment {
        AppEnvironment(keyValue: UserDefaultsKeyValueStore())
    }
}
```

### 2. Hydrate at startup

Read once into the initial state — never read mid-cycle from a reducer.

```swift
extension AppState {
    static func hydrated(from store: any KeyValueStore) -> AppState {
        AppState(
            theme: store.value(.theme) ?? .system,
            sortOrder: store.value(.sortOrder) ?? .alphabetical,
            lastSeenVersion: store.value(.lastSeenVersion)
        )
    }
}

let env = AppEnvironment.live()
let store = AppStore.configured(state: .hydrated(from: env.keyValue), environment: env)
```

### 3. Write from an effect

Mutate state in the reducer, return an effect that writes the value:

```swift
case .themeChanged(let theme):
    state.theme = theme
    return Effect { @Sendable _ in
        environment.keyValue.setValue(theme, for: .theme)
    }
```

No `try?`, no `do/catch`. ``KeyValueStore/setValue(_:for:)`` does not throw —
encoder errors are programmer mistakes (e.g. `Float.nan`), so the store logs
them and triggers `assertionFailure` in DEBUG instead of forcing every effect
to handle an `Error` it can't act on.

## Testing

Inject ``InMemoryKeyValueStore`` and assert against the same instance:

```swift
@Test
@MainActor
func themeChangePersists() async throws {
    let prefs = InMemoryKeyValueStore()
    let env = AppEnvironment(keyValue: prefs)
    let testStore = TestStore(
        initialState: AppState(),
        reducer: AppReducer(),
        environment: env
    )

    try testStore.send(.themeChanged(.dark)) {
        $0.theme = .dark
    }
    try await testStore.finish()

    // Simulate a relaunch.
    let rehydrated = AppState.hydrated(from: prefs)
    #expect(rehydrated.theme == .dark)
}
```

Tests touching real `UserDefaults` should use a fresh per-test suite and tear
it down explicitly:

```swift
let suiteName = "myapp.tests.\(UUID().uuidString)"
let defaults = try #require(UserDefaults(suiteName: suiteName))
defer { defaults.removePersistentDomain(forName: suiteName) }

let store = UserDefaultsKeyValueStore(suite: defaults)
```

## Reads Are For Hydration

> Important: Reading from ``KeyValueStore`` mid-cycle (inside a reducer) is an
> anti-pattern. Reducers must be pure and synchronous; reads happen once at
> `AppState` construction. After hydration, the value lives in state and
> downstream code observes state, not the store.

`UserDefaults` itself is thread-safe, but a reducer reading while an effect
writes creates ordering ambiguity. Hydrate, observe state, write through
effects — that's the discipline.

## Failure Modes

- **Missing key** — ``KeyValueStore/value(_:)`` returns `nil`. Provide a
  default at the call site.
- **Decode failure** — returns `nil` and logs through `os.Logger`
  (subsystem `"swidux"`, category `"kvstore"`). On startup, behaves identically
  to first launch.
- **Encode failure** — logged at the same subsystem/category, then
  `assertionFailure` fires in DEBUG so the bug surfaces during development.
  Production builds log and continue; the in-memory state is unchanged. The
  API does not throw — there is no useful runtime recovery from inside an
  effect, and `try?` would just hide the problem.
- **Keychain unreachable** — an unsigned build, a locked device, or a missing entitlement makes ``KeychainKeyValueStore`` writes fail for reasons no caller can fix. These log and return `false`; they do **not** trap, because a test host built without code signing would otherwise crash on its first write. Malformed queries still assert in DEBUG. ``KeyValueStore/deviceIdentity(key:)`` additionally distinguishes an unreadable item (such as a locked keychain before first unlock) from a genuinely missing or corrupt one: on `.unreadable`, it falls back to a process-scoped session UUID without overwriting the stored item; on `.undecodable`, it recovers a valid raw UTF-8 UUID string if possible (re-saving it as JSON), or mints and persists a new identity when corrupt; and on `.missing`, it mints and persists a fresh identity (falling back to the same process-scoped session UUID if persisting the minted value fails, so repeated calls agree within the session).

`setValue` and `removeValue` return `@discardableResult Bool` — `true` when the
store holds the intended state. Ignore it for `UserDefaults`, which has no
reachability failure to report; check it for the Keychain wherever a fallback
exists.

## @AppStorage Interop

There is none, by design. ``UserDefaultsKeyValueStore`` writes JSON-encoded
`Data` blobs. SwiftUI's `@AppStorage` only observes native primitive types
(`Bool`, `Int`, `String`, `Double`, `URL`, raw `Data`). Two parallel
observation channels — Swidux state and `@AppStorage` — would drift.

Swidux state is the source of truth. Read once at hydration, then observe
state through the store.

## Schema Migration

Out of scope for ``KeyValueStore``. If a `Codable` shape changes
incompatibly, declare a new versioned key:

```swift
// before:
nonisolated extension KVKey where Value == Theme {
    static let theme = KVKey<Theme>("theme")
}
// after a breaking shape change:
nonisolated extension KVKey where Value == Theme {
    static let theme = KVKey<Theme>("theme.v2")
}
```

Old keys can be cleaned up at startup with ``KeyValueStore/removeValue(for:)``
(declare a tombstone ``KVKey`` of any value type — only the name is read).

## Topics

### Keys

- ``KVKey``

### Protocol

- ``KeyValueStore``
- ``SecureKeyValueStore``
- ``KeyValueLookupResult``

### Implementations

- ``UserDefaultsKeyValueStore``
- ``KeychainKeyValueStore``
- ``InMemoryKeyValueStore``
