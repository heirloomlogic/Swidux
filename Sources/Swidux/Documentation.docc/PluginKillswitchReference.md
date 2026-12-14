# SwiduxKillswitch Reference

Public API surface for the `SwiduxKillswitch` library — the plugin, its state and actions, the service abstraction, and the version-comparison primitives.

## Library target

`SwiduxKillswitch` ships as its own product in the `Swidux` package. Add it to a target's dependencies in `Package.swift` and import it where you wire the plugin:

```swift
import SwiduxKillswitch
```

The target depends on `Swidux` and links against `UIKit` (iOS, tvOS, visionOS, Mac Catalyst) or `AppKit` (macOS) for the default URL-opening behavior. On watchOS, `WKApplication.openSystemURL(_:)` only supports `tel:`/`sms:`, so the default store-wired blocker hides the Update button unless you supply a custom `openURL` handler; on tvOS, `UIApplication.open(_:)` supports `itms-apps://` store links rather than `https://`.

## Types

### KillswitchPlugin

The domain plugin. Conforms to `SwiduxPlugin` and is generic over the host app's root state and action types.

```swift
@MainActor
public final class KillswitchPlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    public typealias State = RootState
    public typealias Action = RootAction

    public init(
        state: WritableKeyPath<RootState, KillswitchState>,
        action toRootAction: @escaping @MainActor (KillswitchAction) -> RootAction,
        extractAction: @escaping @MainActor (RootAction) -> KillswitchAction?,
        service: KillswitchService,
        appVersion: @escaping @MainActor () -> String = {
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        },
        openURL: (@MainActor (URL) async -> Void)? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    )
}
```

### KillswitchState

The state slice the plugin owns. Default-constructed values match a fresh, never-fetched session; use `KillswitchState.hydrated(from:appVersion:)` to evaluate any cached config synchronously at launch.

```swift
@Swidux
public nonisolated struct KillswitchState: Sendable, Equatable {
    public internal(set) var verdict: KillswitchVerdict   // defaults to .unknown
    public internal(set) var lastFetchedAt: Date?         // nil until first successful fetch
    public internal(set) var lastFetchError: String?      // sanitized summary of last failure
    public internal(set) var isFetching: Bool             // true while a network fetch is in flight

    public var isBlocked: Bool              // delegates to verdict.isBlocked
    public var canOpenUpdateURL: Bool       // .blocked AND openable on current opener/platform

    public init(
        verdict: KillswitchVerdict = .unknown,
        lastFetchedAt: Date? = nil,
        lastFetchError: String? = nil,
        isFetching: Bool = false
    )

    public static func hydrated(
        from service: KillswitchService,
        appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    ) -> KillswitchState
}
```

`isBlocked` and `canOpenUpdateURL` are also exposed on `KillswitchStateObserver`, so SwiftUI views can bind directly without pattern-matching `verdict` everywhere. All allowed URLs require a non-empty host and no embedded userinfo credentials (decoded or percent-encoded). With a custom `openURL` closure, `canOpenUpdateURL` allows `https`, `itms-apps`, and `macappstore`; with the built-in platform opener, default schemes narrow per platform (`macOS` / Mac Catalyst: all three; `iOS` / `visionOS`: `https` and `itms-apps`; `tvOS`: `itms-apps`; `watchOS`: none — `.openUpdateURL` is a no-op unless a custom `openURL` closure is provided). Blocking verdicts carrying any other URL render without an Update button rather than opening an untrusted or credential-bearing link.

### KillswitchAction

The plugin's local action enum (`Sendable`, `Equatable`, `Hashable`). Wrap these in your root action through the case you provide at registration.

```swift
public enum KillswitchAction: Sendable, Equatable, Hashable {
    case fetch
    case forceFetch
    case verdictReceived(KillswitchVerdict, fromNetwork: Bool)
    case fetchFailed(String)
    case fetchCancelled
    case openUpdateURL
}
```

`.fetch` is the launch-time entry point — it consults the cache, skips the network when the cached config is fresh, and is ignored while another fetch is already in flight. `.forceFetch` always hits the network and cancels/supersedes any in-flight `.fetch`, suitable for pull-to-refresh or post-update health checks.

### KillswitchService

A closure-based service that fetches and caches the remote config. Substitute the live factory in production and the mock factory in tests.

```swift
public struct KillswitchService: Sendable {
    public let fetch: @Sendable () async throws -> KillswitchConfig
    public let loadCached: @Sendable () -> KillswitchConfig?
    public let saveCached: @Sendable (KillswitchConfig) -> Void
    public let cacheLifetime: Duration
    public let fetchTimeout: Duration

    public init(
        fetch: @escaping @Sendable () async throws -> KillswitchConfig,
        loadCached: @escaping @Sendable () -> KillswitchConfig?,
        saveCached: @escaping @Sendable (KillswitchConfig) -> Void,
        cacheLifetime: Duration = .seconds(3600),
        fetchTimeout: Duration = .seconds(10)
    )

    public static func live(
        endpoint: URL,
        fetchTimeout: Duration = .seconds(10),
        cacheLifetime: Duration = .seconds(3600),
        session: URLSession? = nil
    ) -> KillswitchService

    public static func mock(
        result: @escaping @Sendable () async throws -> KillswitchConfig = { KillswitchConfig() },
        cached: KillswitchConfig? = nil,
        cacheLifetime: Duration = .seconds(3600),
        fetchTimeout: Duration = .seconds(10)
    ) -> KillswitchService
}
```

When `session` is `nil`, `live(endpoint:)` uses a shared ephemeral `URLSession` configured with persistent cookie/URL-cache/credential storage disabled (never leaving remote-config artifacts in app HTTP caches). It decodes JSON from `endpoint` with `reloadIgnoringLocalCacheData` and persists the result to `swidux-killswitch.json` in a **bundle-scoped subdirectory** of the user's caches directory (kept warm via an in-memory freshness cache alongside the disk store). The stored payload records the endpoint it came from, and a cache written for a different endpoint reads as absent — the cached config produces a verdict with the same authority a fetched one does, so it is scoped and checked rather than trusted. See <doc:SecurityPosture> §5a. `mock(result:cached:)` keeps an in-memory cache and lets a test inject a closure that returns or throws.

`fetchTimeout` is the plugin's own bound on `fetch`, whatever the service does inside it. Only one network fetch is active at a time, so a custom `fetch` that never returned would otherwise hold `isFetching`, and every later `.fetch`, for the session (only `.forceFetch` supersedes it). Past the bound the plugin abandons the call, even one that ignores cancellation, and handles it as a failure (`URLError.timedOut`): cache fallback plus `.fetchFailed` (and generation checks prevent an abandoned or superseded completion from calling `saveCached` or writing failure logs). A non-positive `Duration` sets no bound.

The endpoint must be **HTTPS** (`http` is allowed only for `localhost`, `127.0.0.1`, and `::1` development servers; anything else is a precondition failure) — the killswitch is a remote control channel and must not be tamperable in transit. Non-2xx responses, payloads over 64 KB, and fetches that run past `fetchTimeout` are treated as fetch failures, which fall back to the cache (and ultimately fail open). `fetchTimeout` bounds the whole fetch, headers and body together; it is not just an idle timeout, so a response trickled in a byte at a time still fails on schedule.

### KillswitchConfig

The decoded shape of the remote JSON. `version` defaults to `1` when omitted (and any value other than `1` throws `DecodingError.dataCorrupted`); every rule and copy field is optional — a config with every rule field `nil` evaluates to `.allowed`.

```swift
public struct KillswitchConfig: Codable, Sendable, Equatable, Hashable {
    public var version: Int
    public var minimumSupportedVersion: String?
    public var blockedVersions: [String]?
    public var blockedRanges: [String]?
    public var blockedTitle: String?
    public var blockedMessage: String?
    public var updateURL: String?

    public init(
        version: Int = 1,
        minimumSupportedVersion: String? = nil,
        blockedVersions: [String]? = nil,
        blockedRanges: [String]? = nil,
        blockedTitle: String? = nil,
        blockedMessage: String? = nil,
        updateURL: String? = nil
    )
}
```

### KillswitchVerdict

The result of evaluating a config against the running version.

```swift
public enum KillswitchVerdict: Sendable, Equatable, Hashable {
    case unknown
    case allowed
    case blocked(title: String?, message: String?, updateURL: URL?)

    public var isBlocked: Bool
    public var openableUpdateURL: URL?

    public static func evaluate(
        _ config: KillswitchConfig,
        against currentVersionString: String
    ) -> KillswitchVerdict
}
```

`.unknown` is the initial state before any fetch has been attempted. `evaluate(_:against:)` returns `.allowed` or `.blocked(...)` — never `.unknown` — and fails open to `.allowed` (logging an error) if `config.version != 1`. `isBlocked` is `true` only for the `.blocked` case.

### SemanticVersion

A SemVer 2.0.0 parser used internally to compare versions. Public so you can construct or compare versions directly in tests.

```swift
public struct SemanticVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [PrereleaseIdentifier]

    public init(
        major: Int,
        minor: Int,
        patch: Int,
        prerelease: [PrereleaseIdentifier] = []
    )

    public init?(_ string: String)
    public init?(tolerant string: String)

    public enum PrereleaseIdentifier: Sendable, Hashable, Comparable, CustomStringConvertible {
        case numeric(Int)
        case alphanumeric(String)
    }
}
```

`init(major:minor:patch:prerelease:)` enforces non-negative core and `.numeric` values as well as valid `.alphanumeric` prerelease identifiers (non-empty ASCII `[0-9A-Za-z-]` containing at least one non-digit). The strict string initializer accepts `"1.2.3"`, `"1.2.3-beta.1"`, and `"1.2.3-beta.1+build42"`. `init?(tolerant:)` additionally pads 1- and 2-component marketing strings (`"2"` -> `2.0.0`, `"2.1"` -> `2.1.0`) and truncates valid 4-component Apple build numbers (`"2.1.0.4"` -> `2.1.0`). Build metadata after `+` is parsed and discarded. Malformed input returns `nil`.

Comparison follows the SemVer 2.0.0 precedence rules: numeric major/minor/patch first, then prerelease (a version with a prerelease tag has lower precedence than the same version without), then prerelease identifiers compared left-to-right with numeric identifiers ordering before alphanumeric.

### VersionRange

A half-open range `[lowerBound, upperBound)` of semantic versions, used to express `blockedRanges` entries.

```swift
public struct VersionRange: Sendable, Hashable, CustomStringConvertible {
    public let lowerBound: SemanticVersion
    public let upperBound: SemanticVersion

    public init?(lowerBound: SemanticVersion, upperBound: SemanticVersion)
    public init?(_ string: String)   // parses "a.b.c..<x.y.z"

    public func contains(_ version: SemanticVersion) -> Bool
}
```

Both initializers fail and return `nil` if the lower bound is not strictly less than the upper bound, or if either side cannot be parsed.

## Action semantics

| Action | Effect on state | Returned effect |
|---|---|---|
| `.fetch` | ignored while `isFetching`. If the window is fresh — both wall-clock (`0 <= now() - lastFetchedAt < cacheLifetime`) and in-memory monotonic (`ContinuousClock`) elapsed time since the plugin's last network fetch are within `cacheLifetime` — and `loadCached()` returns a `version == 1` config, sets `verdict` from it and clears `lastFetchError` right there in the reducer, leaving `lastFetchedAt` alone; otherwise sets `isFetching` and synchronously evaluates any cached config if `verdict == .unknown` | none for a fresh-window cache hit — the verdict is already applied, so no later action can land after, and overwrite, a newer network verdict. Otherwise behaves like `.forceFetch`. `lastFetchedAt` is session state, so every cold launch goes to the network |
| `.forceFetch` | supersedes any in-flight `.fetch` (cancelling it and discarding late arrivals); sets `isFetching` and synchronously evaluates any cached config if `verdict == .unknown` | calls `service.fetch()`, rejects any config with `version != 1`, persists the result via `service.saveCached(_:)`, and dispatches `.verdictReceived(..., fromNetwork: true)`. On `CancellationError`, `URLError.cancelled`, or task cancellation, dispatches `.fetchCancelled` without logging or cache fallback. On any other error, falls back to `service.loadCached()` (also validating `version == 1`) if cache wasn't already previewed — dispatching `.verdictReceived(...)` from the cache **and** `.fetchFailed(message)` |
| `.verdictReceived(verdict, fromNetwork:)` | sets `verdict`, clears `lastFetchError`; sets `lastFetchedAt = now()`, records the monotonic (`ContinuousClock`) fetch instant, and clears `isFetching` **only when `fromNetwork` is true** — a cache-served verdict must not slide the freshness window | none |
| `.fetchFailed(message)` | sets `lastFetchError = message`, clears `isFetching` (does not clear `verdict` or `lastFetchedAt`) | none |
| `.fetchCancelled` | clears `isFetching` without changing `verdict`, `lastFetchedAt`, or `lastFetchError` | none |
| `.openUpdateURL` | none | if `verdict` is `.blocked` with a non-nil `updateURL` permitted by the configured opener (`openableUpdateURL` for custom `openURL`, or the current platform's `defaultPlatformOpenableUpdateURL` allowlist), calls the plugin's `openURL` closure; otherwise no effect |

The plugin only handles its own actions. Any action that `extractAction` returns `nil` for is ignored — the plugin's `reduce(...)` returns `nil` immediately.

The combination of `.forceFetch`'s cached-fallback behavior and `.fetch`'s cache-freshness gate is the basis for the plugin's offline tolerance: a launch on a flaky network still yields a verdict (cached) and an error indicator (`lastFetchError`), without leaving the UI stuck on `.unknown`.

> Note: `.verdictReceived` is dispatched on every network fetch (and its cache fallback), usually with an unchanged verdict; a fresh-window `.fetch` applies its cached verdict without one. Consume verdict transitions by observing `KillswitchState` or a value derived from it — not by mapping this action. See <doc:PluginArchitecture#Service-Result-Actions-and-Transition-Observation>.

## Verdict evaluation rules

`KillswitchVerdict.evaluate(_:against:)` is fail-open: any unparseable input yields `.allowed`. Checks run in this fixed order, returning `.blocked(...)` on the first match:

1. **Current version parse.** If `currentVersionString` cannot be parsed as a `SemanticVersion`, return `.allowed` immediately.
2. **Minimum supported version.** If `config.minimumSupportedVersion` parses and `currentVersion < minVersion`, return `.blocked(...)`.
3. **Explicit blocked versions.** Iterate `config.blockedVersions`. If any entry parses and equals `currentVersion`, return `.blocked(...)`.
4. **Blocked ranges.** Iterate `config.blockedRanges`. If any entry parses as a `VersionRange` and contains `currentVersion`, return `.blocked(...)`.
5. **Otherwise** return `.allowed`.

A blocked verdict carries the config's `blockedTitle`, `blockedMessage`, and `updateURL` (parsed via `URL(string:)`) regardless of which check matched.

Config-side versions parse strictly: `"2.0"`, `"v2.0.0"`, and `" 2.0.0"` (stray whitespace from a dashboard paste) are all rejected, as are ranges with spaces around `..<` or a lower bound that isn't below the upper. A rejected rule never matches, so it fails open. Every evaluation logs up to five sanitized rejected rules at error level to the `swidux` subsystem, `killswitch` category (plus a remainder count when more than five fail parsing), with the sanitized offending string public — check Console after publishing an incident config, because the endpoint will happily serve a rule no client can apply.

## Diagnostics

The killswitch fails open, so a broken config channel leaves the app usable and shows nothing on screen. These log lines, all under the `swidux` subsystem, are where it shows up instead. None of them changes the verdict.

- **A failed network fetch** logs at error level, `killswitch` category, with a summary of the error. With `KillswitchService.live` the line also names the endpoint, without its query, fragment, or credentials. A non-2xx response names its status, so a wrong URL reads as `HTTP 404`. The plugin remembers only the last failure it logged, in memory: a failure identical to it is skipped until a fetch succeeds, so a device that stays offline logs the outage once per launch, as long as the error stays the same. A different error, or the same one after a successful fetch, is logged again. A cancelled fetch dispatches `.fetchCancelled` cleanly: it clears `isFetching` without logging, without cache fallback, and without changing `lastFetchError`.
- **A version rule that fails strict parsing** logs at error level on every evaluation. See <doc:PluginKillswitchReference#Verdict-evaluation-rules>.
- **In debug builds, unrecognized top-level keys `KillswitchConfig` doesn't declare** log at warning level (up to five sanitized keys plus a remainder count), `killswitch` category, on each fetch through `live`. A misspelled `minimumSupportedVerison` decodes as a config with no minimum, and this line is how you find it. Release builds don't log it, because a field added for newer builds is unknown to older ones by design.
- **In debug builds, a 2xx response carrying `X-Config-Source: default`** logs at warning level, `remoteconfig` category. A config worker can send that header when nothing is stored under the requested key and it serves its fallback instead, which usually means the app ID in the URL is wrong. See <doc:HostingRemoteConfig>.

## Remote config JSON shape

The JSON keys are `KillswitchConfig`'s property names. A representative file:

```json
{
    "minimumSupportedVersion": "1.2.0",
    "blockedVersions": ["1.3.0", "1.3.1"],
    "blockedRanges": ["1.4.0..<1.4.5"],
    "blockedTitle": "Update Required",
    "blockedMessage": "Please update to continue using the app.",
    "updateURL": "https://apps.apple.com/app/id000000000"
}
```

Every field is optional. An empty object `{}` is valid and evaluates to `.allowed` for any version.

### Schema evolution

`KillswitchConfig` accepts an optional integer `"version"` field (`1` when present or omitted; any other value fails decoding), and its decoding ignores keys it doesn't declare. Debug builds log them on a fetch through `live` (see <doc:PluginKillswitchReference#Diagnostics>); release builds don't. A field added for newer builds therefore never makes an older build reject the document, so feature flags' unknown-type problem (see <doc:PluginFeatureFlagsReference#Schema-evolution>) has no killswitch counterpart.

The risk runs the other way: an older build ignores a field it predates without any error, and older builds are usually the ones an incident needs to block. **Never express a block for old builds with a field those builds don't decode.** Use `minimumSupportedVersion`, `blockedVersions`, or `blockedRanges`, which every release of `SwiduxKillswitch` has decoded.

## View modifier: `killswitchBlocker`

`SwiduxKillswitch` ships SwiftUI `killswitchBlocker` view modifiers that overlay a non-dismissible blocker whenever the verdict is `.blocked` and disable the underlying content while it is:

```swift
extension View {
    /// Store-wired default blocker — reads `KillswitchStateObserver.verdict`
    /// and wires Update taps to `KillswitchAction.openUpdateURL`.
    public func killswitchBlocker<RootState, RootAction: Sendable>(
        store: Store<RootState, RootAction>,
        state killswitch: KeyPath<RootState.Observer, KillswitchStateObserver>,
        action: @escaping @MainActor (KillswitchAction) -> RootAction
    ) -> some View

    /// Store-wired custom blocker.
    public func killswitchBlocker<RootState, RootAction: Sendable, Blocker: View>(
        store: Store<RootState, RootAction>,
        state killswitch: KeyPath<RootState.Observer, KillswitchStateObserver>,
        action: @escaping @MainActor (KillswitchAction) -> RootAction,
        @ViewBuilder blocker: @escaping @MainActor (
            _ title: String?,
            _ message: String?,
            _ onUpdate: (@MainActor () -> Void)?
        ) -> Blocker
    ) -> some View

    /// Default blocker from an explicit verdict and update handler.
    public func killswitchBlocker(
        verdict: KillswitchVerdict,
        onUpdate: (@MainActor () -> Void)?
    ) -> some View

    /// Custom blocker — receives the title, message, and an optional
    /// update callback (`nil` when there is no openable URL or `onUpdate`
    /// is omitted).
    public func killswitchBlocker<Blocker: View>(
        verdict: KillswitchVerdict,
        onUpdate: (@MainActor () -> Void)? = nil,
        @ViewBuilder blocker: @escaping @MainActor (
            _ title: String?,
            _ message: String?,
            _ onUpdate: (@MainActor () -> Void)?
        ) -> Blocker
    ) -> some View
}
```

All four overloads apply `.disabled(verdict.isBlocked)` to the modified content, so the underlying view tree stops responding to touches while blocked. The blocker layer is rendered as an overlay; supply your own to match the host app's design system.

The modifier is view-local. It covers only the view it is applied to, and the plugin does not gate dispatch while blocked: other scenes, presentations already on screen (drawn above the overlay), menu commands, keyboard shortcuts, App Intents, and URL handlers all keep working unless you gate them. Apply the modifier to every scene's root, dismiss presentations when `isBlocked` becomes true, and disable commands on `isBlocked`. See <doc:HowToAddAVersionKillswitch#What-the-blocker-covers>.

## See Also

- <doc:HowToAddAVersionKillswitch>
- <doc:PluginArchitecture>
