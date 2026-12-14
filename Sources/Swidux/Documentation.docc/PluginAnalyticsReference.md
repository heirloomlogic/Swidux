# SwiduxAnalytics Reference

API reference for the `SwiduxAnalytics` library — provider-agnostic analytics with declarative event mapping, auto-identify, and explicit dispatch for the cases the mapper can't cover.

## Overview

`SwiduxAnalytics` is a domain plugin that observes the dispatch cycle and forwards events to a provider-agnostic `AnalyticsService`. Unlike the gate-style plugins (`SwiduxPaywall`, `SwiduxKillswitch`, `SwiduxParentalGate`), analytics is an **observer**: it watches actions flow by and emits events, but never blocks dispatch.

Two surfaces:

- **Mapper (passive)** — App declares a `(state, action) -> [AnalyticsEvent]` (or `(oldState, newState, action) -> [AnalyticsEvent]`) closure once at registration. The plugin runs it in `didReduce(before:after:action:)` for every non-analytics action while the user is opted in.
- **`AnalyticsAction` (explicit)** — Screen views, identify/alias/reset, ad-hoc tracks, and opt-out toggling. For the things passive observation can't cover cleanly.

Plus optional **auto-identify**: pass an `AnalyticsIdentity` keypath and the plugin watches userID transitions across dispatches, firing `service.identify` / `service.reset` automatically.

For end-to-end wiring, see <doc:HowToAddAnalytics>. For where this plugin sits in the lifecycle, see <doc:PluginArchitecture>.

## Library target

- Product: `SwiduxAnalytics`
- Import: `import SwiduxAnalytics`

Add the product to your target dependencies in `Package.swift` alongside `Swidux`.

## Provided implementations

The plugin ships with three in-repo conformers, all provider-agnostic and SDK-free:

- `NoOpAnalyticsService` (`.noOp`) — silent no-op, for previews and inactive configurations.
- `RecordingAnalyticsService` — records every call in order, for tests and previews. Tests written against it don't change when the app switches provider.
- `ConsoleAnalyticsService` — logs every call to `os.Logger` (default `subsystem: "swidux"`, `category: "analytics"`). Use this as the default `service:` while the analytics vendor decision is still open: analytics wiring can be developed and QA-tested end to end with no SDK and no vendor commitment. Adopting a real provider later is the usual two-line change in `Store.configured()`.

For production Mixpanel integrations, the [`SwiduxMixpanelAnalytics`](https://github.com/heirloomlogic/SwiduxMixpanelAnalytics) companion package provides:

- `MixpanelAnalyticsService` — an `AnalyticsService` conformer that forwards to the Mixpanel SDK and maps `AnalyticsValue` to native Mixpanel types.
- A recording stand-in for previews and tests that also records Mixpanel's consent controls. Details are in the package's DocC reference.

Full API documentation lives in the package's own [DocC reference](https://heirloomlogic.github.io/SwiduxMixpanelAnalytics/documentation/swiduxmixpanelanalytics/).

For other backends (Amplitude, PostHog, Segment, custom), implement `AnalyticsService` directly — see <doc:HowToAddAnalytics> Step 3, Path B.

## Types

### `AnalyticsPlugin<RootState, RootAction>`

`@MainActor` `final class` `SwiduxPlugin` conformer. Owns a slice of root state typed as `AnalyticsState` and an action enum typed as `AnalyticsAction`.

```swift
public init(
    state: WritableKeyPath<RootState, AnalyticsState>,
    extractAction: @escaping @MainActor (RootAction) -> AnalyticsAction?,
    service: any AnalyticsService,
    mapper: AnalyticsMapper<RootState, RootAction> = .none,
    identity: AnalyticsIdentity<RootState>? = nil,
    onConsentChange: (@Sendable (Bool) async -> Void)? = nil
)
```

`onConsentChange` fires on every `.setOptedOut` dispatch with the new opted-out value. Use it to drive a vendor SDK's own consent API — see *Consent* below.

The plugin is a `final class` (not a struct) because it queues service calls off the dispatch path and tracks them so that `flush()` can deterministically await them — same reason `UndoPlugin` is a class. During `Store` dispatch cycles `willReduce` extracts any local `AnalyticsAction` once so `reduce`, `afterReduce`, and `didReduce` avoid redundant extractor evaluations, and `didReduce` exits early when `mapper` is `.none`.

### `AnalyticsState`

`Sendable`, `Equatable` struct. The slice the plugin owns.

```swift
@Swidux
public nonisolated struct AnalyticsState: Sendable, Equatable {
    public internal(set) var isOptedOut: Bool
    public internal(set) var currentScreen: String?
    public internal(set) var lastIdentifiedUserID: String?
    public internal(set) var lastIdentifiedProperties: [String: AnalyticsValue]

    public init(
        isOptedOut: Bool = false,
        currentScreen: String? = nil,
        lastIdentifiedUserID: String? = nil,
        lastIdentifiedProperties: [String: AnalyticsValue] = [:]
    )
}
```

- `isOptedOut` — Privacy flag owned by the plugin (read-only from outside the module; seed at launch via `init(isOptedOut:)` and change via `.setOptedOut(_:)` so the consent hook, queue purge, and `service.reset()` always run). While `true`, mapper events are dropped, explicit `track`/`identify`/`alias` actions become no-ops, and auto-identify is paused.
- `currentScreen` — The most recent active screen recorded via `.screenEntered(id:_:properties:)` / `.screenView(_:)` (read-only from outside the module), auto-attached as the `screen` property on subsequent tracked events.
- `lastIdentifiedUserID` — Set by the plugin (read-only from outside the module). Used to detect identity transitions.
- `lastIdentifiedProperties` — Most recent user properties recorded by the plugin (read-only from outside the module). Used to diff derived `userProperties` between dispatches.

### `AnalyticsAction`

```swift
public enum AnalyticsAction: Sendable, Equatable, Hashable {
    case track(AnalyticsEvent)
    case screenView(String, properties: [String: AnalyticsValue])
    case screenEntered(id: UUID, String, properties: [String: AnalyticsValue])
    case screenExited(id: UUID)
    case identify(userID: String, properties: [String: AnalyticsValue])
    case alias(newID: String, previousID: String?)
    case reset
    case setOptedOut(Bool)
}
```

Convenience factories cover the common no-properties cases:

```swift
.screenView("Profile")                    // properties: [:]
.screenEntered(id: screenID, "Profile")   // properties: [:]
.identify(userID: "u1")                   // properties: [:]
.alias(newID: "user-42")                  // previousID: nil
```

### `AnalyticsEvent`

```swift
public struct AnalyticsEvent: Sendable, Hashable {
    public var name: String
    public var properties: [String: AnalyticsValue]

    public init(_ name: String, _ properties: [String: AnalyticsValue] = [:])
}
```

### `AnalyticsValue`

Closed `Hashable` enum (with NaN-safe canonical equality and hashing) keeping the protocol provider-agnostic and `Sendable`. Each service adapter maps these cases to its native property type.

```swift
public enum AnalyticsValue: Sendable, Hashable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case date(Date)
    case array([AnalyticsValue])
    case dict([String: AnalyticsValue])
    case null

    public var stringValue: String? { ... }
    public var intValue: Int? { ... }
    public var doubleValue: Double? { ... }
    public var boolValue: Bool? { ... }
    public var dateValue: Date? { ... }
    public var arrayValue: [AnalyticsValue]? { ... }
    public var dictValue: [String: AnalyticsValue]? { ... }
    public var isNull: Bool { ... }
}
```

Literal conformances keep call-sites clean:

```swift
let props: [String: AnalyticsValue] = [
    "amount": 5,           // .int
    "tier": "pro",         // .string
    "active": true,        // .bool
    "ratio": 0.5,          // .double
    "tags": ["a", "b"],    // .array
]
```

### `AnalyticsMapper<State, Action>`

Wraps either a post-state mapping closure or a transition closure comparing pre-reduce and post-reduce state (`AnalyticsMapper.onTransition`).

```swift
public struct AnalyticsMapper<State, Action>: Sendable {
    public typealias Map = @MainActor (State, Action) -> [AnalyticsEvent]

    public init(_ map: @escaping Map)
    public static func onTransition(
        _ transform: @escaping @MainActor (State, State, Action) -> [AnalyticsEvent]
    ) -> AnalyticsMapper
    public static var none: AnalyticsMapper { ... }

    @MainActor
    public func events(oldState: State, newState: State, action: Action) -> [AnalyticsEvent]
}
```

Use `.onTransition` when an event should fire only when state crosses a boundary (passing `oldState`, `newState`, and `action`), or `events(oldState:newState:action:)` to evaluate a mapper in tests. Returning an empty array is the no-op case. `.none` is the default mapper for plugins that only use explicit `AnalyticsAction` dispatches.

### `AnalyticsIdentity<State>`

Declarative source-of-truth for the active user's identity.

```swift
public struct AnalyticsIdentity<State>: Sendable {
    public let userID: @MainActor (State) -> String?
    public let userProperties: @MainActor (State) -> [String: AnalyticsValue]

    public init(
        userID: @escaping @MainActor (State) -> String?,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    )

    @MainActor
    public init(
        userID keyPath: KeyPath<State, String?>,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    )

    @MainActor
    public init(
        userID keyPath: KeyPath<State, String>,
        userProperties: @escaping @MainActor (State) -> [String: AnalyticsValue] = { _ in [:] }
    )

    @MainActor
    public static func observing<Projection: Equatable>(
        _ projection: @escaping @MainActor (State) -> Projection,
        userID: @escaping @MainActor (Projection) -> String?,
        userProperties: @escaping @MainActor (Projection) -> [String: AnalyticsValue] = { _ in [:] }
    ) -> AnalyticsIdentity<State>
}
```

The KeyPath convenience init is the typical shape: `AnalyticsIdentity(userID: \.auth.currentUserID)`. Use `.observing(_:userID:userProperties:)` when `userProperties` builds a non-trivial dictionary so dispatches that leave the projected `Equatable` value unchanged skip rebuilding and diffing properties.

### `AnalyticsService` (protocol)

```swift
public protocol AnalyticsService: Sendable {
    func track(_ event: AnalyticsEvent) async
    func identify(userID: String, properties: [String: AnalyticsValue]) async
    func alias(newID: String, previousID: String?) async
    func reset() async
    func flush() async
}
```

Implementations own batching, retry, network failure handling, and offline queueing.

An `identify` implementation that stores a user profile must set each property it is given, leave a key omitted from `properties` at its saved value, and delete a key passed as `.null`. Implementations that store no profile, such as `ConsoleAnalyticsService` and `NoOpAnalyticsService`, have nothing to merge. Auto-identify passes whatever dictionary `userProperties` returns, so a key that drops out of that dictionary is omitted from the next `identify`, so a conforming implementation leaves it at its saved value; return `.null` for the key to delete it.

Dispatch never waits for the service, but the plugin **serializes** its calls: `track`/`identify`/`alias`/`reset` run one at a time in dispatch order, each starting after the previous one returns (see *Queueing*). A conformer that awaits a network round trip inside `track` therefore delivers one event per round trip, and while a call is stalled (offline, a 60-second request timeout) every later call waits behind it. Enqueue the work and return promptly, as vendor SDKs do; upload from the service's own background queue.

### `NoOpAnalyticsService`

No-op conformer for previews and development (also available as `.noOp` on `AnalyticsService`).

```swift
public struct NoOpAnalyticsService: AnalyticsService, Equatable, Hashable {
    public init()
    // All methods are no-ops.
}
```

### `RecordingAnalyticsService`

Records every call for tests and previews. `calls` keeps them all in arrival order; the per-kind properties read one kind from that log. `setOptedOut(_:)` records a consent change, so wiring `onConsentChange: { await service.setOptedOut($0) }` puts consent in the same log as the service calls. It records calls a real service would drop, such as tracking while opted out. The log grows without limit, and init logs a fault in Release builds.

```swift
public actor RecordingAnalyticsService: AnalyticsService {
    public init()

    public enum Call: Sendable, Equatable, Hashable {
        case track(AnalyticsEvent)
        case identify(userID: String, properties: [String: AnalyticsValue])
        case alias(newID: String, previousID: String?)
        case reset
        case flush
        case setOptedOut(Bool)
    }

    public private(set) var calls: [Call]
    public var trackedEvents: [AnalyticsEvent] { get }
    public var identifyCalls: [IdentifyCall] { get }
    public var aliasCalls: [AliasCall] { get }
    public var resetCount: Int { get }
    public var flushCount: Int { get }
    public var eventNames: [String] { get }
    public var identifiedUserIDs: [String] { get }

    public func events(named name: String) -> [AnalyticsEvent]
    public func lastEvent(named name: String) -> AnalyticsEvent?
    public func setOptedOut(_ optedOut: Bool) async
    public func clear()

    public struct IdentifyCall: Sendable, Equatable, Hashable {
        public init(userID: String, properties: [String: AnalyticsValue] = [:])
    }

    public struct AliasCall: Sendable, Equatable, Hashable {
        public init(newID: String, previousID: String? = nil)
    }
}
```

### `ConsoleAnalyticsService`

Logs every `track`/`identify`/`alias`/`reset`/`flush` to `os.Logger`, with a recursive pretty-printer for `AnalyticsValue` that escapes control characters and Unicode bidirectional formatting/override controls (newline, carriage return, tab, C0/C1 control codes, `U+061C`, `U+200E`–`U+200F`, `U+2028`/`U+2029`, `U+202A`–`U+202E`, `U+2066`–`U+2069`), bounds combining-mark floods to at most 32 `UnicodeScalar`s per grapheme cluster, and caps long values at 512 characters (preserving exact 512-character values without truncation) to prevent log-injection forging, while logging a warning for non-finite `Double` values. The recommended default before a vendor is chosen.

```swift
public struct ConsoleAnalyticsService: AnalyticsService {
    public init(subsystem: String = "swidux", category: String = "analytics")
    // Logs every call at .info (privacy: .public);
    // emits a logger.fault tripwire on init in Release builds.
}
```

## Action semantics

Each case below describes the state mutation the plugin performs and the service call it queues. `reduce` returns no effect for any case: the call runs on the plugin's worker (see *Queueing*), and `flush()` is how to wait for it.

### `track(AnalyticsEvent)`

Queues `service.track(event)`, with `currentScreen` auto-attached as the `screen` property if the event doesn't already specify one. Skipped entirely when opted out. Does not mutate `currentScreen` or `isOptedOut`; when an `AnalyticsIdentity` is configured and the user is not opted out, pre-event auto-identify runs first and updates `lastIdentifiedUserID` and `lastIdentifiedProperties` if derived identity or properties changed.

### `screenView(String, properties:)` & `screenEntered` / `screenExited`

Sets `currentScreen` to the given name **regardless of opt-out** (the screen state still progresses for when the user opts back in) and queues `service.track` with a `"screen_view"` event whose properties include `"screen"` set to `name` plus any extras. Skipped when opted out. In SwiftUI views, `.trackScreen(_:properties:store:action:)` dispatches `.screenEntered(id:_:properties:)` on appear / visible trigger change and `.screenExited(id:)` on disappear, maintaining an internal presentation stack (capped at 64 entries while preserving `.screenView` recency) so dismissing a modal sheet restores the underlying `currentScreen`.

### `identify(userID:, properties:)`

Empty or whitespace-only `userID` values are ignored cleanly without mutating state or calling `service.identify` (and auto-identify normalizes blank user IDs to `nil`). For non-empty IDs, sets `lastIdentifiedUserID = userID` and `lastIdentifiedProperties = properties`, and queues `service.identify`. Skipped when opted out. Use this when the app needs to force identity before the auto-identify keypath would observe the change — see *Explicit identify and auto-identify* below for how the two interact.

### `alias(newID:, previousID:)`

Empty or whitespace-only `newID` values are ignored cleanly without queueing `service.alias`, and blank `previousID` values normalize to `nil`. For valid non-blank IDs, does not mutate state and queues `service.alias`. Skipped when opted out. Call once when an anonymous user signs up to link the anonymous distinct ID to the new user ID.

### `reset`

Sets `lastIdentifiedUserID = nil` and `lastIdentifiedProperties = [:]`, and queues `service.reset()`. Runs even when opted out — `reset` is by definition a clean-slate operation.

### `setOptedOut(Bool)`

- `setOptedOut(true)` — Sets `isOptedOut = true`, clears `lastIdentifiedUserID` and `lastIdentifiedProperties`, discards every `track`, `screen_view`, `identify` and `alias` call still in the queue, runs `onConsentChange(true)` when a hook is configured, and queues `service.reset()` behind it to clear server-side identity.
- `setOptedOut(false)` — Clears the flag, queues `onConsentChange(false)` when a hook is configured, and runs auto-identify immediately (behind the opt-in hook in queue order) if an `AnalyticsIdentity` derives a non-empty user ID.

## Queueing

Dispatch never waits for the service. Every call the plugin makes — explicit, mapped, and auto-identify — joins one queue that a worker task drains off the main actor, one call at a time, in dispatch order. A `track` that awaits a network round trip holds back every call behind it for the length of the request.

The queue holds at most 1,000 `track` calls (explicit `track`, `screenView`/`screenEntered`, and mapper events) and at most 1,000 `identify`/`alias` calls. Queuing one past either cap drops the oldest queued call of that kind while leaving other kinds and `reset` calls intact; nothing reports the drop. Consecutive `reset` calls coalesce while preserving the earliest flush-barrier sequence, and `reset` is never dropped. Opting out discards every call still in the queue that needs consent — see *Consent*.

The opt-out hook, `onConsentChange(true)`, doesn't join this queue: opt-out hooks run in dispatch order without waiting for service calls, so a stalled service call cannot delay a withdrawal. The worker takes no further call off the queue while an opt-out hook is in flight, so every call still queued when it is dispatched, and every call queued after it, waits for the hook to return. The opt-in hook, `onConsentChange(false)`, does join the queue. It runs after every call queued before it, so an opt-out's `reset` still waiting behind a stalled call reaches the SDK before the SDK opts back in, and calls queued after it wait for it to return. An opt-out that arrives while the opt-in hook is still queued removes it; one that arrives while the hook is running waits for it to finish.

## Consent

Opting out is enforced *plugin-side*: `track`, `screenView`, `identify`, `alias`, the mapper, and auto-identify all return early while `isOptedOut`, so nothing reaches the service. Only `reset` and `flush` still pass through.

That gate stops Swidux-dispatched events. It does not touch the vendor SDK's own consent switch — so an SDK configured to collect automatic events, or one still holding a queue of its own, can keep sending after the user opts out. `AnalyticsService` deliberately stays at five members (consent APIs differ too much between vendors to abstract, and only the app knows which one it is using), so the bridge is the `onConsentChange` closure.

Semantics: it fires on every `.setOptedOut` dispatch with the new value, and on opt-out it runs **before** `service.reset()`, so the SDK receives the withdrawal before the service reset. What the SDK does with uploads it has queued or started remains the adapter's responsibility.

Treat this as required wiring for any vendor with a consent API, not an optional extra: without it, "opted out" means only that Swidux stopped sending. See <doc:HowToAddAnalytics> Step 9 for the wiring.

Keep the user's choice in app storage. Before creating the store, seed `AnalyticsState(isOptedOut:)` from that choice. Then dispatch `.setOptedOut(storedValue)` once from the root view at launch. The dispatch applies the stored value to the vendor SDK even when it matches the plugin's initial state. This keeps the plugin and vendor in step when a vendor starts opted out by default.

Opting out discards the plugin's queued `track`, `screen_view`, `identify` and `alias` calls as the action reduces, so their payloads are released at once; a queued `reset` stays. A call already taken off the queue, whether the service is running it or the worker is about to, is not discarded and may still reach the service after the opt-out. Until the user opts back in, the plugin queues only `reset` calls: one for an explicit `reset` action, and one for every `.setOptedOut(true)` dispatch, including a repeat while already opted out. The hook says nothing about what the vendor SDK does with uploads of its own, and it is not a data-deletion API.

## Mapper semantics

The mapper runs in `didReduce(before:after:action:)` (after auto-identify in `afterReduce`) for every non-analytics action while the user is opted in. The plugin:

1. Skips entirely if the action is an `AnalyticsAction` (handled by `reduce` already, no double-tracking).
2. Skips when `state.isOptedOut`.
3. Calls `mapper.events(oldState: before, newState: after, action: action)` and tracks each returned event via `service.track`, with `currentScreen` auto-attached as `screen` (unless the event already provides its own `screen`).

Returning an empty array is the no-op case. Both the pre-reduce and post-reduce states are available via `AnalyticsMapper.onTransition`.

## Auto-identify semantics

When configured with an `AnalyticsIdentity`, the plugin re-evaluates both the `userID` and `userProperties` closures on every non-analytics dispatch (`afterReduce`), before explicit `.track` / `.screenView` / `.screenEntered` actions, and after `.setOptedOut(false)`, and diffs the pair `(userID, userProperties)` against the last value sent to the service:

- `nil → "u1"` (sign-in): updates `lastIdentifiedUserID` / `lastIdentifiedProperties`, fires `service.identify(userID:"u1", properties:)`.
- `"u1" → "u2"` (account switch): updates both, fires `service.identify(userID:"u2", properties:)`.
- Stable userID, `userProperties` content changed: updates `lastIdentifiedProperties`, fires `service.identify(userID:, properties:)` with the new dictionary.
- `"u1" → nil` (sign-out): clears both, fires `service.reset()`.
- Stable userID and stable `userProperties`: no-op.

`userProperties` is re-evaluated automatically alongside `userID` (on non-analytics dispatches, before explicit `.track` / `.screenView` / `.screenEntered` events, and after `.setOptedOut(false)`); dictionary equality decides whether to re-fire `identify`. This sends derived people-properties (subscription tier, paywall entitlements, feature flags) without any explicit `.identify` plumbing. Each call carries the current dictionary; a key you stop returning is omitted, not deleted, so it keeps its last value on the profile unless you return `.null` for it.

When opted out, auto-identify is paused: neither `lastIdentifiedUserID` nor `lastIdentifiedProperties` is updated. Opting back in immediately re-establishes derived identity behind the consent hook.

### Explicit identify and auto-identify

An explicit `.identify(userID:)` that names a different user than the `AnalyticsIdentity` currently derives overrides the derived identity until the derived `userID` changes:

- Derived `nil` (auth state not landed yet), explicit `"u1"`: later dispatches neither `reset` nor re-identify while the derived ID stays `nil`.
- The derived ID then catches up to `"u1"`: no second `identify`, unless the derived `userProperties` differ from what the explicit call sent — then `identify` fires once with the derived properties.
- From then on the derived ID drives identity as usual: `"u1" → "u2"` fires `identify`, `"u1" → nil` fires `reset`.
- The derived ID moving to any value other than the one it held at the explicit call ends the override the same way, including a move to `nil` (sign-out), which fires `reset`.
- `.reset` and `.setOptedOut(true)` end the override. After opting back in, the derived identity is re-identified immediately.

An explicit `.identify` naming the same user the identity derives is recorded like an auto-identify, so it suppresses a duplicate call and nothing else.

## Flushing

`AnalyticsPlugin.flush()` uses a sequence barrier so it waits only until every service call and consent hook queued *when `flush()` was called* has finished (newer events arriving later cannot starve it), then calls `service.flush()`. Both `flush()` and `flush(timeout:)` tolerate cancellation and extreme timeouts cleanly (`flush(timeout:)` clamps to 1 year, returns `@discardableResult Bool` indicating whether draining and `service.flush()` finished before `timeout` without cancellation). `AnalyticsPlugin.cancel()` aborts running worker, opt-in consent-grant, and trailing `service.flush()` tasks, drops queued droppable, identity, and opt-in consent-grant calls, marks any unconfirmed `identify` dirty so the next dispatch resynchronizes, and unblocks callers waiting in `flush`, while preserving opt-out `onConsentChange(true)` withdrawal hooks and queued `reset` calls so an opt-out never drops mid-teardown. On shutdown paths use `flush(timeout:)`, which gives up once the deadline passes (already-queued service calls keep draining in the background, while the flush wait task — and any in-flight `service.flush()` task once reached — is cancelled). `Store` has no typed accessor for a registered plugin, so keep a reference to the one you registered — see <doc:HowToAddAnalytics> Step 6:

```swift
.onChange(of: scenePhase) { _, phase in
    if phase == .background {
        Task { await analytics.flush(timeout: .seconds(2)) }
    }
}
```

`store.flush()` also reaches the plugin — it flushes every registered plugin in order — and `store.flush(timeout:)` accepts the same bounded deadline across all plugins (via ``Store/flush(timeout:)`` or plugin `flush()`). Note that calling `analytics.flush(timeout:)` directly lets you flush with a tight deadline while leaving other plugins untouched; omitting `timeout:` on either waits without bound, which makes it the right sync point in tests and the wrong one on shutdown.

## Implementing an `AnalyticsService`

The plugin is provider-agnostic. Your conformer is responsible for translating `AnalyticsEvent` and `AnalyticsValue` into whatever the backend SDK expects.

The protocol has five methods, all `async` and non-throwing. Errors are the service's responsibility: log them, queue for retry, drop them — whatever fits your backend's reliability model. The plugin will not see them.

A typical Mixpanel conformer holds a reference to the `Mixpanel.Instance` and translates `AnalyticsValue` → `MixpanelType`. An Amplitude conformer holds an `Amplitude` instance and translates to `[String: Any]`. Either way, the plugin stays the same.

Note what the protocol does **not** require: no opt-out flag (the plugin handles that), no super-property machinery for `currentScreen` (the plugin handles that), and no event batching policy (your call).

## See Also

- <doc:HowToAddAnalytics>
- <doc:PluginArchitecture>
