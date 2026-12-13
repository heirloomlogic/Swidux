# Add a Parental Gate

Gate sensitive actions — purchases, settings changes, leaving a kid-mode area — behind a math challenge.

## Overview

When you finish, your app will:

- Hold a `ParentalGateState` slice in `AppState` and a `parentalGate` action case in `AppAction`.
- Wire `ParentalGatePlugin` into your `Store`.
- Present a math-challenge sheet whenever a feature requests a gate, and trigger your gated action once the user solves it.

For the API surface, see <doc:PluginParentalGateReference>. For how domain plugins fit into the dispatch lifecycle, see <doc:PluginArchitecture>.

## Before you start

This guide assumes you already have a Swidux app wired with `AppState`, `AppAction`, an `AppReducer`, and a `Store.configured()` factory. If you don't, start with the getting-started material and come back here.

## Step 1: Add the dependency

The parental-gate plugin ships as a separate library product. Add it to your target's dependencies:

```swift
// Package.swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Swidux", package: "Swidux"),
        .product(name: "SwiduxParentalGate", package: "Swidux"),
    ]
)
```

## Step 2: Add state and actions

Nest a `ParentalGateState` slice on your root state, and add an action case that wraps `ParentalGateAction`.

```swift
// AppState.swift
import SwiduxParentalGate

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    @Slice var parentalGate: ParentalGateState = .init()
    // … other slices
}

// AppAction.swift
import SwiduxParentalGate

nonisolated enum AppAction: Sendable, Equatable {
    case parentalGate(ParentalGateAction)
    // … other cases
}
```

> Tip: `import SwiduxParentalGate` is needed in *every* file that touches `store.parentalGate.*` or `ParentalGateAction` — including views that read the slice for display. `@_exported import Swidux` re-exports core Swidux only, not plugin modules. See <doc:PluginArchitecture>.

The plugin owns the parental-gate slice end-to-end, so the root reducer just falls through:

```swift
// AppReducer.swift
case .parentalGate:
    return nil
```

## Step 3: Wire the plugin

Construct `ParentalGatePlugin` inside `Store.configured()` and pass it to `Store(..., undo:plugins:)`. Use `ParentalChallengeSource.standard` for production, and keep the default `passPolicy: .everyRequest` for App Store Kids Category compliance (re-prompting every time the gate is requested) — or opt into `.perSession` when a feature should be unlocked for the session:

```swift
// AppStore.swift
let parentalGatePlugin = ParentalGatePlugin<AppState, AppAction>(
    state: \.parentalGate,
    action: AppAction.parentalGate,
    extractAction: { if case .parentalGate(let a) = $0 { return a }; return nil },
    challengeSource: .standard,
    onAccepted: { reason in
        reason == "purchase" ? .shop(.buyGems) : nil
    }
)

let store = Store(
    initialState: AppState(),
    reducer: { ... },
    undo: undoPlugin,
    plugins: [parentalGatePlugin]
)
```

Domain plugins handle their own actions in `reduce` (and synchronize or prepare their slice in `prepare` / `afterReduce`), so order within `plugins` rarely matters relative to other domain plugins; `undoPlugin` is always passed in `undo:` so it frames all plugin mutations automatically.

After three wrong answers in a row (`attemptLimit:`) the gate refuses every answer for 30 seconds (`cooldown:`). As wired above, that limit lives in memory, so it is **per process**: a child who force-quits the app from the switcher gets a fresh set of guesses on relaunch. To make it survive, give the plugin a `SecureKeyValueStore` (`KeychainKeyValueStore` in production) and hydrate the slice from the same store:

```swift
// AppStore.swift
let kv = KeychainKeyValueStore(service: "com.example.app")
let parentalGatePlugin = ParentalGatePlugin<AppState, AppAction>(
    state: \.parentalGate,
    action: AppAction.parentalGate,
    extractAction: { if case .parentalGate(let a) = $0 { return a }; return nil },
    challengeSource: .standard,
    keyValueStore: kv
)

var initialState = AppState()
initialState.parentalGate = .hydrated(from: kv)
```

The attempt count, `regenerations`, any unattempted active challenge, and the cooldown deadline are stored; `passedReasons` still resets every launch.

## Step 4: Gate an action

Pick a stable reason key per gated action (for example `"purchase"`, `"settings"`, `"exit-kid-mode"`). With the default `.everyRequest` policy, dispatch `.parentalGate(.request(reason:))` unconditionally (if you opted into `passPolicy: .perSession`, check `store.parentalGate.passedReasons` or still dispatch `.request` to short-circuit cleanly):

```swift
Button("Buy gems") {
    store.send(.parentalGate(.request(reason: "purchase")))
}
```

You can trigger the unlocked follow-up action either via the plugin's `onAccepted` parameter (Step 3) or by handling `.answerAccepted(reason:)` in your feature reducer:

```swift
// ShopReducer.swift
func reduce(
    state: inout AppState,
    action: AppAction,
    environment: AppEnvironment
) -> Effect<AppAction>? {
    switch action {
    case .parentalGate(.answerAccepted(let reason)) where reason == "purchase":
        return .send(.shop(.buyGems))
    default:
        return nil
    }
}
```

This pattern keeps the gate logic local to the feature it protects: the gate just emits `answerAccepted`, and each feature decides what — if anything — to resume.

## Step 5: Present the challenge sheet

For the quickest setup, attach the built-in `.parentalGate(store:state:action:)` sheet modifier — it binds to `isPresented`, shows `challenge.prompt` and any active cooldown countdown, disables Regenerate/Submit during cooldown, and dispatches `.dismiss` automatically when closed:

```swift
struct ContentView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        // … your app UI
            .parentalGate(store: store, state: \.parentalGate, action: AppAction.parentalGate)
    }
}
```

Or pass a trailing custom view builder to `.parentalGate(store:state:action:content:)` (or bind directly to `store.parentalGate.isPresented` and `challenge.prompt`) to supply your own sheet chrome:

```swift
struct CustomParentalGateSheet: View {
    @Environment(AppStore.self) private var store
    @State private var answer: String = ""

    var body: some View {
        VStack(spacing: 16) {
            if !store.parentalGate.isInCooldown, let challenge = store.parentalGate.challenge {
                Text("What is \(challenge.prompt)?")
                    .font(.title)
            }

            if let until = store.parentalGate.cooldownUntil {
                Text("Too many wrong answers. Try again in \(Text(until, style: .timer)).")
                    .foregroundStyle(.secondary)
            }

            if store.parentalGate.challenge != nil {
                TextField("Answer", text: $answer)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .disabled(store.parentalGate.isInCooldown)

                HStack {
                    Button("New question") {
                        store.send(.parentalGate(.regenerateChallenge))
                        answer = ""
                    }
                    .disabled(!store.parentalGate.canRegenerate)

                    Button("Submit") {
                        if let value = Int(answer) {
                            store.send(.parentalGate(.submitAnswer(value)))
                        }
                        answer = ""
                    }
                    .disabled(store.parentalGate.isInCooldown)
                }
            }
        }
        .padding()
    }
}
```

When the user submits a wrong answer, the plugin increments `attempts` and regenerates the challenge automatically, so the sheet just re-renders with the new operands.

At the attempt limit the plugin sets `cooldownUntil` and refuses every answer, correct ones included, until it dispatches `.cooldownExpired` and clears it. Disabling Submit while `cooldownUntil` is non-`nil` makes that visible instead of silently swallowing the answer. It can't strand the sheet: the plugin arms the expiry when the limit is reached and re-arms it on every `.request` during a cooldown, so dismissing and reopening the gate always brings `.cooldownExpired` — including after a relaunch that hydrated a cooldown, or after the scene's effects were cancelled. The expiry follows the monotonic clock, so if the user changes the device clock the countdown text can read early or late, but the cooldown itself neither ends early nor runs long.

## Controlling re-prompts (`ParentalGatePassPolicy`)

By default (`passPolicy: .everyRequest`), every `.request(reason:)` presents a fresh challenge even if the same reason succeeded earlier, matching App Store Guideline 1.3 (Kids Category) guidance.

If a non-Kids flow should prompt only once per session, configure `passPolicy: .perSession`. Once a reason succeeds, it is recorded in `passedReasons` and subsequent `.request` calls for it short-circuit to `.answerAccepted`. Clear cached passes at meaningful session boundaries (such as backgrounding) by dispatching `.parentalGate(.clearPassedReasons)`:

```swift
case .app(.didEnterBackground):
    return .send(.parentalGate(.clearPassedReasons))
```

## Testing

For deterministic tests, swap the standard generator for `ParentalChallengeSource.fixed(_:)`:

```swift
@MainActor
@Test func correctAnswerAcceptsAndPasses() async throws {
    let challenge = MathChallenge(left: 2, right: 3, op: .plus)  // expected = 5
    let plugin = ParentalGatePlugin<AppState, AppAction>(
        state: \.parentalGate,
        action: AppAction.parentalGate,
        extractAction: { if case .parentalGate(let a) = $0 { return a }; return nil },
        challengeSource: .fixed(challenge)
    )

    var state = AppState()
    _ = plugin.reduce(state: &state, action: .parentalGate(.request(reason: "settings")))

    let effect = try #require(
        plugin.reduce(state: &state, action: .parentalGate(.submitAnswer(5)))
    )

    var dispatched: [AppAction] = []
    try await effect { dispatched.append($0) }

    if case .parentalGate(.answerAccepted(let reason)) = dispatched.first {
        #expect(reason == "settings")
    } else {
        Issue.record("expected answerAccepted, got \(dispatched)")
    }
}
```

The `SwiduxParentalGateTests` target in this package uses the same pattern — a fixed challenge plus a small test root state — and is a good reference when wiring tests for your own gated features.

## See Also

- <doc:PluginParentalGateReference>
- <doc:PluginArchitecture>
