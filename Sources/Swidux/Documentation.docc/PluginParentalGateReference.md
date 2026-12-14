# SwiduxParentalGate Reference

API surface for the `SwiduxParentalGate` library — a domain plugin that guards actions behind a math challenge.

## Overview

`SwiduxParentalGate` ships as a separate library target alongside `Swidux`. It provides a single domain plugin (`ParentalGatePlugin`), a state slice, an action enum, and a pluggable challenge generator. For task-oriented integration, see <doc:HowToAddAParentalGate>. For the underlying plugin contract, see <doc:PluginArchitecture>.

## Library target

Add the `SwiduxParentalGate` product as a target dependency, then import it where you wire the store and present the gate sheet:

```swift
import SwiduxParentalGate
```

The `Swidux` package vends each plugin as its own library product (`SwiduxParentalGate`, `SwiduxKillswitch`, `SwiduxPaywall`, and so on) alongside core `Swidux`. Pull in only what you use.

## Types

### ParentalGatePlugin

A `@MainActor`-isolated `final class` domain plugin generic over the host app's root state and action types.

```swift
@MainActor
public final class ParentalGatePlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    public typealias State = RootState
    public typealias Action = RootAction

    public init(
        state: WritableKeyPath<RootState, ParentalGateState>,
        action toRootAction: @escaping @MainActor (ParentalGateAction) -> RootAction,
        extractAction: @escaping @MainActor (RootAction) -> ParentalGateAction?,
        challengeSource: ParentalChallengeSource = .standard,
        attemptLimit: Int = 3,
        cooldown: Duration = .seconds(30),
        maxRegenerations: Int = 2,
        passPolicy: ParentalGatePassPolicy = .everyRequest,
        keyValueStore: (any SecureKeyValueStore)? = nil,
        onAccepted: (@MainActor (String) -> RootAction?)? = nil,
        now: @escaping @MainActor () -> Date = { Date() },
        uptime: @escaping @MainActor () -> TimeInterval = /* CLOCK_MONOTONIC_RAW seconds */
    )

    public func prepare(state: inout RootState)
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>?
    public func afterReduce(state: inout RootState, action: RootAction)
    public func flush() async
}
```

The three wiring closures follow the standard domain-plugin shape described in <doc:PluginArchitecture>: a keypath into the host's state, a lifter from local to root action, and an extractor from root to local action. The remaining parameters configure policy and persistence:

- `attemptLimit` — consecutive wrong answers before a cooldown starts. Clamped to at least 1.
- `cooldown` — how long every answer is refused once the limit is reached. Clamped to at least zero.
- `maxRegenerations` — maximum challenge regenerations allowed before passing or waiting out a cooldown. Defaults to `2` (clamped to `>= 0`).
- `passPolicy` — `.everyRequest` (default; satisfies Kids Category requirements by prompting on every `.request`) or `.perSession` (caches passed reasons in `passedReasons`).
- `keyValueStore` — an optional `SecureKeyValueStore` (`KeychainKeyValueStore` in production, `InMemoryKeyValueStore` in tests) where the attempt count and cooldown deadline are persisted. Without one, the limit is **per process**: force-quitting the app and relaunching it starts over with no attempts counted and no cooldown. See <doc:PluginParentalGateReference#Rate-limit>.
- `onAccepted` — optional mapping from an accepted `reason` string to a follow-up `RootAction` dispatched right after `.answerAccepted(reason:)`.
- `now` — the wall-clock read that stamps `cooldownUntil`. Inject a fixed or movable clock in tests.
- `uptime` — monotonic `TimeInterval` reader (defaults to `CLOCK_MONOTONIC_RAW` seconds) recorded alongside persisted cooldowns so wall-clock jumps across same-boot relaunches cannot bypass or extend a cooldown.

### ParentalGatePassPolicy

```swift
public enum ParentalGatePassPolicy: Sendable, Equatable, Hashable {
    case everyRequest
    case perSession
}
```

### ParentalGateState

The state slice the plugin owns (`isPresented`, `isInCooldown`, and `canRegenerate` are available on both `ParentalGateState` and `ParentalGateStateObserver`). All stored fields are `public internal(set) var` so only `ParentalGatePlugin` mutates gate state.

```swift
@Swidux
public nonisolated struct ParentalGateState: Sendable, Equatable {
    public internal(set) var pendingReason: String?
    public internal(set) var challenge: MathChallenge?
    public internal(set) var attempts: Int
    public internal(set) var passedReasons: Set<String>
    public internal(set) var cooldownUntil: Date?
    public internal(set) var regenerations: Int

    public var isPresented: Bool { pendingReason != nil }
    public var isInCooldown: Bool { cooldownUntil != nil }
    public var canRegenerate: Bool { get }  // !isInCooldown && regenerations < plugin maxRegenerations

    public init(
        pendingReason: String? = nil,
        challenge: MathChallenge? = nil,
        attempts: Int = 0,
        passedReasons: Set<String> = [],
        cooldownUntil: Date? = nil,
        regenerations: Int = 0
    )

    public static func hydrated(
        from store: any SecureKeyValueStore,
        now: Date = Date(),
        uptime: TimeInterval = /* CLOCK_MONOTONIC_RAW seconds */
    ) -> ParentalGateState
}
```

- `pendingReason` — non-`nil` while a challenge is active (`isPresented` is `pendingReason != nil`).
- `challenge` — the currently-presented arithmetic problem.
- `attempts` — count of incorrect submissions since the last success or cooldown; preserved when reopening the gate.
- `passedReasons` — reasons already cleared when configured with `passPolicy: .perSession`.
- `cooldownUntil` — while non-`nil` (`isInCooldown`), every answer is refused. Survives `.dismiss` and `.request`. Hide the challenge, disable submission/regeneration, and show a countdown to it.
- `regenerations` — challenge regenerations used since the last acceptance or cooldown (`canRegenerate` compares `regenerations` against the `maxRegenerations` limit configured on `ParentalGatePlugin`, which is excluded from `ParentalGateState`'s `Equatable` conformance).
- `hydrated(from:now:uptime:)` — the initial state for a plugin constructed with `keyValueStore:`: carries the persisted `attempts` and `cooldownUntil`, purging `.undecodable` payloads (while preserving locked `.unreadable` items) and reconciling cooldown deadlines against `now` and `uptime` (do not pass `ProcessInfo.processInfo.systemUptime`, which pauses while the device sleeps).

### ParentalGateAction

```swift
public enum ParentalGateAction: Sendable, Equatable, Hashable {
    case request(reason: String)
    case dismiss
    case regenerateChallenge
    case submitAnswer(Int)
    case answerAccepted(reason: String)
    case answerRejected
    case cooldownExpired
    case clearPassedReasons
}
```

### MathChallenge

```swift
public struct MathChallenge: Sendable, Equatable, Hashable, Codable {
    public let left: Int
    public let right: Int
    public let op: Op

    public init(left: Int, right: Int, op: Op)

    public var prompt: String
    public var expected: Int

    public enum Op: String, Sendable, CaseIterable, Codable {
        case plus, minus, times

        public var symbol: String  // "+", "−", "×"
    }
}
```

`prompt` formats `"\(left) \(op.symbol) \(right)"`, and `expected` computes the correct answer (saturating on `Int` overflow instead of trapping). `Op.symbol` returns a display-friendly Unicode glyph (minus sign U+2212, multiplication sign U+00D7).

### ParentalChallengeSource

A value-type holder for a challenge generator closure.

```swift
public struct ParentalChallengeSource: Sendable {
    public let generate: @MainActor () -> MathChallenge

    public init(generate: @escaping @MainActor () -> MathChallenge)

    public static let standard: ParentalChallengeSource
    public static func fixed(_ challenge: MathChallenge) -> ParentalChallengeSource
}
```

- `ParentalChallengeSource.standard` — random two-digit and multiplication challenges suited for adults: addition adds two-digit operands (`15...49` plus `11...49`) whose ones digits carry; subtraction borrows across two digits (`30...87` minus `11...<tens−1>9`, always yielding positive differences); multiplication pairs `6...12 × 7...12`.
- `ParentalChallengeSource.fixed(_:)` — always returns the supplied challenge. Use this in tests.

## Action semantics

Each `ParentalGateAction` case mutates the state slice as follows:

- **`.request(reason:)`** — When `passPolicy == .perSession` and `passedReasons` already contains `reason`, the plugin returns an effect that immediately dispatches `.answerAccepted(reason:)` (followed by `onAccepted?(reason)` if configured) and leaves `pendingReason` unchanged. Under the default `.everyRequest` policy, or when `reason` has not yet been passed, it sets `pendingReason`, retains any existing unattempted challenge (across `.dismiss`, repeated `.request`, or switching `pendingReason`) or generates a fresh one, and preserves the attempt count and `regenerations`. During a cooldown it also re-arms the timer that dispatches `.cooldownExpired`.
- **`.dismiss`** — Clears `pendingReason` and `challenge`. Preserves attempts, `regenerations`, cooldown, and `passedReasons`.
- **`.regenerateChallenge`** — Increments `regenerations` and replaces `challenge` with a freshly generated distinct one (retrying up to 8 times) while a prompt is active, not in cooldown, and `canRegenerate` (`regenerations < maxRegenerations`) is `true`; ignored once the regeneration cap is hit or during cooldown.
- **`.submitAnswer(Int)`** — Validates against `challenge.expected` synchronously. A correct answer clears the prompt, `attempts`, and `regenerations` (and adds `pendingReason` to `passedReasons` when `passPolicy == .perSession`), then dispatches `.answerAccepted(reason:)` and optional `onAccepted?(reason)`. A wrong answer increments attempts, generates a new challenge, and (when `cooldown > .zero`) starts a cooldown at the limit (when `cooldown == .zero`, `attempts` resets without setting `cooldownUntil`). The returned effect dispatches `.answerRejected` (and merges the cooldown timer if one started). No-op during cooldown or when no challenge is pending.
- **`.clearPassedReasons`** — Removes all cached entries from `passedReasons`.
- **`.answerAccepted(reason:)`** — Notifies the host of an already-granted reason; does not mutate gate state.
- **`.answerRejected`** — Notifies the host of an already-counted wrong answer; does not mutate gate state.
- **`.cooldownExpired`** — Clears the cooldown, resets `regenerations` to `0`, and issues a fresh challenge if the deadline has elapsed. Early (a stale timer from an earlier cooldown), it re-arms for the time remaining instead, so it cannot clear a newer cooldown and cannot be lost.

## SwiftUI modifier

`SwiduxParentalGate` includes a ready-made cross-platform sheet modifier bound to `ParentalGateStateObserver.isPresented` (`@Environment`-friendly overloads for `Store` or observed slice, plus custom-content overloads). The built-in sheet hides the math prompt and disables submission/regeneration during cooldown, respects `allowsNegativeAnswers: Bool = false` (using `.numberPad` by default so custom challenge sources with negative answers can opt into `.numbersAndPunctuation`), strips Unicode bidi marks before integer parsing, shows inline wrong-answer feedback, and disables regeneration when `!gate.canRegenerate`:

```swift
// Built-in sheet (challenge prompt, cooldown countdown, Regenerate/Cancel/Submit):
RootContent()
    .parentalGate(store: store, state: \.parentalGate, action: AppAction.parentalGate)

// Observed-slice overload (pass allowsNegativeAnswers: true only when needed):
RootContent()
    .parentalGate(
        state: store.parentalGate,
        allowsNegativeAnswers: false
    ) { store.send(.parentalGate($0)) }

// Custom sheet content:
RootContent()
    .parentalGate(store: store, state: \.parentalGate, action: AppAction.parentalGate) {
        CustomGateSheet()
    }
```

### Rate limit

The attempt limit is enforced in the reducer, synchronously, so rapid submissions cannot race it, and reopening the gate cannot reset it. Two things sit outside the reducer, and each needs its own answer: the process, and the clock.

**Relaunching.** State is in memory. Pass a `SecureKeyValueStore` (`KeychainKeyValueStore` in production, `InMemoryKeyValueStore` in tests) to the plugin and hydrate the slice from the same store, and `attempts`, `regenerations`, any unattempted `activeChallenge`, and cooldown survive a force-quit (and even app reinstall on iOS/macOS data-protection keychain):

```swift
let kv = KeychainKeyValueStore(service: "com.example.app")
let parentalGatePlugin = ParentalGatePlugin<AppState, AppAction>(
    state: \.parentalGate,
    action: AppAction.parentalGate,
    extractAction: { if case .parentalGate(let a) = $0 { return a }; return nil },
    keyValueStore: kv
)
var initialState = AppState()
initialState.parentalGate = .hydrated(from: kv)
```

The write happens in an effect whenever lockout state changes (with failed writes re-staged until the next write succeeds, and idle zeroed state removed cleanly). If `hydrated(from:)` encountered `.unreadable` (for example a locked keychain on background launch), `ParentalGatePlugin` lazily re-hydrates when the store becomes readable without clobbering any stored lockout. Without a store the limit is per process.

**The device clock.** `cooldownUntil` is a wall-clock `Date`, because it has to survive a relaunch and drive a countdown. The plugin records both monotonic `CLOCK_MONOTONIC_RAW` uptime and wall-clock timestamps in the `SecureKeyValueStore` and pins every deadline to the monotonic clock in process. Moving the device clock neither skips nor extends an active cooldown within a process or across same-boot relaunches, and a persisted deadline is clamped to at most one `cooldown` duration from `now`. Across a reboot only the clamped wall-clock deadline remains.

### Pass policies (`everyRequest` vs `perSession`)

Under the default `.everyRequest` `passPolicy`, `passedReasons` stays empty so every `.request(reason:)` presents a fresh challenge, matching App Store Kids Category requirements. Under `.perSession`, once a reason is in `passedReasons`, subsequent `.request(reason:)` calls for that same reason short-circuit and dispatch `.answerAccepted(reason:)` immediately without presenting a challenge.

`passedReasons` is a `Set<String>`, so under `.perSession` use distinct reason keys per gated action and dispatch `.clearPassedReasons` whenever you want to force re-authentication (for example, on returning from background).

## Customizing the challenge

`ParentalChallengeSource` is a single-closure container. To plug in your own generator — different operand ranges, alternative operations, locale-specific phrasing of operands — construct one directly:

```swift
let source = ParentalChallengeSource {
    let left = Int.random(in: 50...99)
    let right = Int.random(in: 50...99)
    return MathChallenge(left: left, right: right, op: .plus)
}

let plugin = ParentalGatePlugin<AppState, AppAction>(
    state: \.parentalGate,
    action: AppAction.parentalGate,
    extractAction: { if case .parentalGate(let a) = $0 { return a }; return nil },
    challengeSource: source
)
```

The generator runs synchronously each time the plugin needs a new challenge (on `.request`, `.regenerateChallenge`, wrong submissions, and cooldown expiry). Keep it cheap and pure — no I/O.

## See Also

- <doc:HowToAddAParentalGate>
- <doc:PluginArchitecture>
