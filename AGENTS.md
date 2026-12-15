# Swidux Agent Guide

Concise guide for coding agents building apps with Swidux or modifying Swidux itself. For consuming apps, use the docs from the Swidux revision in `Package.resolved`; paths below are relative to that checkout.

## Golden-Path App Pattern

```swift
import Swidux
import SwiftUI

// 1. State: @Swidux + nonisolated + Equatable + Sendable; mark sub-states @Slice
@Swidux
nonisolated struct UIState: Equatable, Sendable {
    var selectedID: UUID? = nil
    var asyncDelay: Double = 1.0
}

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    enum Phase: Sendable, Equatable { case idle, loaded }
    let deviceID: String
    var phase: Phase = .idle
    var items: [String] = []
    @Slice var ui: UIState = .init()
}

// 2. Actions & Reducer (mark `nonisolated` under @MainActor default isolation)
nonisolated enum AppAction: Sendable, Equatable {
    case load
    case loaded([String])
    case setAsyncDelay(Double)
}

struct AppReducer: SwiduxReducer {
    func reduce(state: inout AppState, action: AppAction, environment: AppEnvironment) -> Effect<AppAction>? {
        switch action {
        case .load:
            return Effect { send in
                let items = try await environment.fetchItems()
                await send(.loaded(items))
            }
        case .loaded(let items):
            state.items = items
            state.phase = .loaded
            return nil
        case .setAsyncDelay(let delay):
            state.ui.asyncDelay = delay
            return nil
        }
    }
}

// 3. Store setup
let undo = UndoPlugin<AppState, AppAction>(isUndoable: { ... })
let logger = LoggingPlugin<AppState, AppAction>(category: "dispatch")

let store = Store(
    initialState: AppState(deviceID: deviceID),
    reducer: { state, action in reducer.reduce(state: &state, action: action, environment: env) },
    undo: undo,
    plugins: [logger]
)

// 4. SwiftUI wiring
ContentView()
    .environment(store)
    .bindUndoManager(to: store)
Slider(value: store.binding(\.ui.asyncDelay) { .setAsyncDelay($0) }, in: 0.1...3.0)
```

Use `Effect.send(_:)`, `Effect.merge(...)`, `Effect.concatenate(...)`, `Effect.cancellable(id:cancelInFlight:onCancel:_:)`, and `Effect.cancel(id:)` to compose async work without boilerplate.

## Testing Recipe (`TestStore` + Mock Services)

Prefer `TestStore` for exhaustive, deterministic feature tests:

```swift
@MainActor
@Test func loadPopulatesItems() async throws {
    let testStore = TestStore(
        initialState: AppState(deviceID: "test-device"),
        reducer: AppReducer(),
        environment: .mock
    )

    try testStore.send(.load)
    try await testStore.receive(.loaded(["a", "b"])) {
        $0.items = ["a", "b"]
        $0.phase = .loaded
    }
    try await testStore.finish()
}
```

Built-in test/preview doubles across targets:
- `InMemoryKeyValueStore` (`Swidux`, also conforms to `SecureKeyValueStore` for tests)
- `RecordingAnalyticsService` / `NoOpAnalyticsService` (`.noOp`) (`SwiduxAnalytics`)
- `StaticFeatureFlagsService` (`SwiduxFeatureFlags`)
- `KillswitchService.mock(...)` (`SwiduxKillswitch`)
- `MockPaywallService` (`SwiduxPaywall`) / `SimulatedPaywallService` (`SwiduxDevPaywallUI`) / `StoreKitPaywallService.mock(...)` (`SwiduxStoreKitPaywall`)
- `ParentalChallengeSource.fixed(...)` (`SwiduxParentalGate`)

## Plugin Catalog

| Product | State Slice | Plugin | SwiftUI Modifier(s) | Guide & Reference |
|---|---|---|---|---|
| `Swidux` (core) | — | `UndoPlugin`, `LoggingPlugin` | `.bindUndoManager(to:)` | [Undo/Redo](Sources/Swidux/Documentation.docc/UndoRedo.md) |
| `SwiduxKillswitch` | `KillswitchState` | `KillswitchPlugin` | `.killswitchBlocker(store:state:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAVersionKillswitch.md), [Ref](Sources/Swidux/Documentation.docc/PluginKillswitchReference.md) |
| `SwiduxParentalGate` | `ParentalGateState` | `ParentalGatePlugin` | `.parentalGate(store:state:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAParentalGate.md), [Ref](Sources/Swidux/Documentation.docc/PluginParentalGateReference.md) |
| `SwiduxPaywall` | `PaywallState` | `PaywallPlugin` | `.paywallSheet(store:state:action:content:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAPaywall.md), [Ref](Sources/Swidux/Documentation.docc/PluginPaywallReference.md) |
| `SwiduxStoreKitPaywall` | *(uses `PaywallState`)* | *(service for `PaywallPlugin`)* | `.storeKitPaywallService(_:)` | [Ref](Sources/Swidux/Documentation.docc/PluginStoreKitPaywallReference.md) |
| `SwiduxDevPaywallUI` | *(uses `PaywallState`)* | *(pairs with `SimulatedPaywallService`)* | `.devPaywall(store:state:service:action:)` | [Paywall Ref](Sources/Swidux/Documentation.docc/PluginPaywallReference.md) |
| `SwiduxAnalytics` | `AnalyticsState` | `AnalyticsPlugin` | `.trackScreen(_:properties:store:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAnalytics.md), [Ref](Sources/Swidux/Documentation.docc/PluginAnalyticsReference.md) |
| `SwiduxFeatureFlags` | `FeatureFlagsState` | `FeatureFlagsPlugin` | `.recordsExposure(of:store:state:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddFeatureFlags.md), [Ref](Sources/Swidux/Documentation.docc/PluginFeatureFlagsReference.md) |

## Hard Rules & Common Traps

- **Swift 6 language mode & `@MainActor` defaults**: `SWIFT_VERSION = 6.0` required. Under `@MainActor` default isolation, mark all `@Swidux` structs (root and nested `@Slice`) `nonisolated struct` and `Equatable` action enums `nonisolated enum` (so `Equatable` isn't MainActor-isolated when using `TestStore`).
- **`@Swidux` rules**: typed `let` constants (undefaulted or with compile-time constant literal defaults), backtick-escaped leaf names, implicitly unwrapped optional (`T!`) leaves, unqualified nested types, and custom-`init` `@Slice` structs are supported. `@Swidux` still rejects inferred types (`var x = 1`), `let` properties with non-literal defaults, combined `var a, b: Int`, tuple `var (a, b): ...`, `lazy`, and stored properties inside `#if`.
- **Undo & `Store` wiring**: pass `UndoPlugin` via `Store(..., undo: undo, plugins: [...])`; return `static var restoresOnUndo: Bool { false }` on session/network/plugin slices that must not revert on Undo.
- **Parental gate policy**: `ParentalGatePlugin` defaults to `passPolicy: .everyRequest` (Kids Category compliant); opt into `.perSession` only when appropriate and clear with `.clearPassedReasons`.
- **Never call `store.send` inside a reducer or plugin hook**: return an `Effect`.
- **Never block inside `Effect` closures**: effects run on `@concurrent` cooperative threads; never call `waitUntilExit()`, `DispatchSemaphore.wait()`, or blocking I/O there.
- **Security storage rule**: `ResilientPaywallService`, `PaywallState.hydrated`, `StoreKitPaywallService` trial fallback/anchors, and `ParentalGatePlugin` / `ParentalGateState.hydrated` enforce `SecureKeyValueStore` at compile time (`KeychainKeyValueStore` in production, `InMemoryKeyValueStore` in tests — never `UserDefaults`); also use `KeychainKeyValueStore` for `KeyValueStore.deviceIdentity()` in shipping apps so device identity survives reinstall.
- **Import discipline**: `@_exported` only brings `Swidux` core (and `Observation`); views touching plugin slices must `import SwiduxPaywall`, `import SwiduxFeatureFlags`, etc.
- **Multiplatform & SemVer 3.x**: targets macOS 15+, iOS 18+, tvOS 18+, watchOS 11+, visionOS 2+, and Mac Catalyst 18+; changes to Swidux itself must stay source-compatible with 3.x.
- **No force unwraps or force casts**: use `URL(static: "https://...")` for compile-time-known literal URLs instead of `URL(string: ...)!`, `UserDefaultsKeyValueStore(suiteName:)` (handling `nil`) instead of `UserDefaults(suiteName:)!`, and `try #require(...)` in Swift Testing suites.

## Topic Links & Repository Verification

- App setup and SwiftUI: [tutorial](Sources/Swidux/Documentation.docc/BuildingYourFirstApp.md), [getting started](Sources/Swidux/Documentation.docc/GettingStarted.md), [migration guide](Sources/Swidux/Documentation.docc/MigratingToSwidux3.md), [runnable example](Examples/Counter)
- State, reducers, and macros: [architecture](Sources/Swidux/Documentation.docc/ArchitectureGuide.md), [macros](Sources/Swidux/Documentation.docc/MacrosReference.md), [plugins](Sources/Swidux/Documentation.docc/PluginArchitecture.md), [design](Sources/Swidux/Documentation.docc/DesignPrinciples.md)
- Storage, effects, security: [persistence](Sources/Swidux/Documentation.docc/HowToAddPersistence.md), [preferences](Sources/Swidux/Documentation.docc/KeyValueStoreGuide.md), [cancellation](Sources/Swidux/Documentation.docc/HowToCancelEffects.md), [remote config](Sources/Swidux/Documentation.docc/HostingRemoteConfig.md), [security](Sources/Swidux/Documentation.docc/SecurityPosture.md)
- Index & errors: [documentation index](Sources/Swidux/Documentation.docc/Documentation.md), [troubleshooting](Sources/Swidux/Documentation.docc/Troubleshooting.md), [contributing](CONTRIBUTING.md)

When editing Swidux itself, create the gitignored `.dev-tooling` sentinel (`touch .dev-tooling` — run `swift package purge-cache` if you already built without it) and verify all seven checks from [CONTRIBUTING.md](CONTRIBUTING.md): `swift test`, `swift test -c release`, strict `xcrun swift-format lint`, iOS Simulator `xcodebuild`, `Examples/Counter` macOS + iOS Simulator `xcodebuild`, and the combined 8-target DocC build.
