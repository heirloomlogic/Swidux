# Swidux Agent Guide

Concise guide for coding agents building apps with Swidux or modifying Swidux itself. For consuming apps, use the docs from the Swidux revision in `Package.resolved`; paths below are relative to that checkout.

## Golden-Path App Pattern

```swift
import Swidux
import SwiftUI

// 1. State: @Swidux + nonisolated + Equatable + Sendable; mark sub-states @Slice
@Swidux
nonisolated struct UIState: Equatable, Sendable {
    var selectedID: UUID? = nil      // Always give inline defaults on @Slice types
    var asyncDelay: Double = 1.0
}

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    enum Phase: Sendable, Equatable { case idle, loaded }
    var phase: AppState.Phase = .idle  // Spell nested types with their qualified name
    var items: [String] = []
    @Slice var ui: UIState = .init()
}

// 2. Actions & Reducer
enum AppAction: Sendable, Equatable {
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
let plugins = PluginHost<AppState, AppAction>()
plugins.register(UndoPlugin(isUndoable: { ... }))        // Register UndoPlugin FIRST
plugins.register(LoggingPlugin(category: "dispatch"))  // Optional built-in logger

let store = Store(
    initialState: AppState(),
    reducer: { state, action in reducer.reduce(state: &state, action: action, environment: env) },
    plugins: plugins
)

// 4. SwiftUI wiring
ContentView()
    .environment(store)
    .bindUndoManager(to: store)
Slider(value: store.binding(\.ui.asyncDelay) { .setAsyncDelay($0) }, in: 0.1...3.0)
```

Use `Effect.send(_:)`, `Effect.merge(...)`, `Effect.concatenate(...)`, `cancellable(id:cancelInFlight:_:)`, and `cancel(id:)` to compose async work without boilerplate.

## Testing Recipe (`TestStore` + Mock Services)

Prefer `TestStore` for exhaustive, deterministic feature tests:

```swift
@MainActor
@Test func loadPopulatesItems() async throws {
    let testStore = TestStore(
        initialState: AppState(),
        reducer: { state, action in AppReducer().reduce(state: &state, action: action, environment: .mock) }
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
- `InMemoryKeyValueStore` (`Swidux`)
- `RecordingAnalyticsService` / `MockAnalyticsService` (`SwiduxAnalytics`)
- `StaticFeatureFlagsService` (`SwiduxFeatureFlags`)
- `KillswitchService.mock(...)` (`SwiduxKillswitch`)
- `MockPaywallService` / `SimulatedPaywallService` (`SwiduxPaywall`) + `SwiduxDevPaywallUI`
- `ParentalChallengeSource.fixed(...)` (`SwiduxParentalGate`)

## Plugin Catalog

| Product | State Slice | Plugin | SwiftUI Modifier(s) | Guide & Reference |
|---|---|---|---|---|
| `Swidux` (core) | — | `UndoPlugin`, `LoggingPlugin` | `.bindUndoManager(to:)` | [Undo/Redo](Sources/Swidux/Documentation.docc/UndoRedo.md) |
| `SwiduxKillswitch` | `KillswitchState` | `KillswitchPlugin` | `.killswitchBlocker(verdict:onUpdate:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAVersionKillswitch.md), [Ref](Sources/Swidux/Documentation.docc/PluginKillswitchReference.md) |
| `SwiduxParentalGate` | `ParentalGateState` | `ParentalGatePlugin` | `.parentalGate(store:state:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAParentalGate.md), [Ref](Sources/Swidux/Documentation.docc/PluginParentalGateReference.md) |
| `SwiduxPaywall` | `PaywallState` | `PaywallPlugin` | `.paywallSheet(store:state:action:content:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAPaywall.md), [Ref](Sources/Swidux/Documentation.docc/PluginPaywallReference.md) |
| `SwiduxStoreKitPaywall` | *(uses `PaywallState`)* | *(service for `PaywallPlugin`)* | `.storeKitPaywallService(_:)` | [Ref](Sources/Swidux/Documentation.docc/PluginStoreKitPaywallReference.md) |
| `SwiduxDevPaywallUI` | *(uses `PaywallState`)* | *(pairs with `SimulatedPaywallService`)* | `.devPaywall(state:service:onAction:)` | [Paywall Ref](Sources/Swidux/Documentation.docc/PluginPaywallReference.md) |
| `SwiduxAnalytics` | `AnalyticsState` | `AnalyticsPlugin` | `.trackScreen(_:properties:store:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddAnalytics.md), [Ref](Sources/Swidux/Documentation.docc/PluginAnalyticsReference.md) |
| `SwiduxFeatureFlags` | `FeatureFlagsState` | `FeatureFlagsPlugin` | `.recordsExposure(of:store:state:action:)` | [HowTo](Sources/Swidux/Documentation.docc/HowToAddFeatureFlags.md), [Ref](Sources/Swidux/Documentation.docc/PluginFeatureFlagsReference.md) |

## Hard Rules & Common Traps

- **Swift 6 language mode required** (`SWIFT_VERSION = 6.0`). Under Swift 5 + `MainActor` default isolation, `@Swidux nonisolated struct` fails macro reconstruction (`Troubleshooting.md`).
- **Inline defaults on `@Slice` structs** are required even if a custom `init` exists.
- **Qualify nested types & defaults**: write `var phase: AuthState.Phase = AuthState.Phase.idle` (not `Phase = .idle`), because the generated observer is a peer class outside your struct.
- **Explicit types & single declarations**: `@Swidux` rejects inferred types (`var x = 1`), combined `var a, b: Int`, tuple `var (a, b): ...`, `lazy`, and stored properties inside `#if`.
- **Undo exclusion**: return `static var restoresOnUndo: Bool { false }` on session/network/plugin slices that must not revert on Undo. Register `UndoPlugin` first.
- **Never call `store.send` inside a reducer or plugin hook**: return an `Effect` (or use `store.mutate(awaiting:merging:)` when bridging external `async` work).
- **Never block inside `Effect` closures**: effects run on `@concurrent` cooperative threads; never call `waitUntilExit()`, `DispatchSemaphore.wait()`, or blocking I/O there.
- **Security storage rule**: always back `ResilientPaywallService`, `StoreKitPaywallService` trial fallback/anchors, and `KeyValueStore.deviceIdentity()` with `KeychainKeyValueStore` — never `UserDefaults`.
- **Import discipline**: `@_exported` only brings `Swidux` core; views touching plugin slices must `import SwiduxPaywall`, `import SwiduxFeatureFlags`, etc.
- **SemVer 2.x**: changes to Swidux itself must stay source-compatible with 2.x (no removed/renamed public symbols, no new un-defaulted protocol requirements, no new switched public enum cases).

## Topic Links & Repository Verification

- App setup and SwiftUI: [tutorial](Sources/Swidux/Documentation.docc/BuildingYourFirstApp.md), [getting started](Sources/Swidux/Documentation.docc/GettingStarted.md), [runnable example](Examples/Counter)
- State, reducers, and macros: [architecture](Sources/Swidux/Documentation.docc/ArchitectureGuide.md), [macros](Sources/Swidux/Documentation.docc/MacrosReference.md), [plugins](Sources/Swidux/Documentation.docc/PluginArchitecture.md), [design](Sources/Swidux/Documentation.docc/DesignPrinciples.md)
- Storage, effects, security: [persistence](Sources/Swidux/Documentation.docc/HowToAddPersistence.md), [preferences](Sources/Swidux/Documentation.docc/KeyValueStoreGuide.md), [cancellation](Sources/Swidux/Documentation.docc/HowToCancelEffects.md), [remote config](Sources/Swidux/Documentation.docc/HostingRemoteConfig.md), [security](Sources/Swidux/Documentation.docc/SecurityPosture.md)
- Index & errors: [documentation index](Sources/Swidux/Documentation.docc/Documentation.md), [troubleshooting](Sources/Swidux/Documentation.docc/Troubleshooting.md), [contributing](CONTRIBUTING.md)

When editing Swidux itself, create the gitignored `.dev-tooling` sentinel (`touch .dev-tooling` — run `swift package purge-cache` if you already built without it) and verify all six checks from [CONTRIBUTING.md](CONTRIBUTING.md): `swift test`, `swift test -c release`, strict `xcrun swift-format lint`, iOS Simulator `xcodebuild`, `Examples/Counter` macOS `xcodebuild`, and the combined 8-target DocC build.
