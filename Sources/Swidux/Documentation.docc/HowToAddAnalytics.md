# Add Analytics

Wire the `SwiduxAnalytics` plugin into a Swidux app for centralized event tracking with declarative event mapping and auto-identify.

## Overview

This guide takes you from a wired Swidux app to fully-tracked user behavior with screen views, action-driven events, identity management, opt-out support, and shutdown flushing. It covers state and action wiring, implementing an `AnalyticsService`, declaring an event mapper, configuring auto-identify, and flushing on app background.

For an API-level reference of every type and action, see <doc:PluginAnalyticsReference>. For where domain plugins fit in the dispatch cycle, see <doc:PluginArchitecture>.

## Before you start

This guide assumes:

- You have a Swidux app already wired up — `AppState`, `AppAction`, `AppReducer`, and `AppStore` exist and the store is in the SwiftUI environment. If you're not there yet, follow <doc:GettingStarted> first.
- You have an analytics backend in mind. Mixpanel is the path of least resistance via the `SwiduxMixpanelAnalytics` companion package, but Amplitude, PostHog, Segment, or a custom backend work just as well — the plugin doesn't care.

## Step 1: Add the dependency

Add the `SwiduxAnalytics` product to your app target in `Package.swift`:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Swidux", package: "Swidux"),
        .product(name: "SwiduxAnalytics", package: "Swidux"),
    ]
)
```

## Step 2: Add state and actions

Add an analytics slice to `AppState` with `@Slice`, and an analytics case to `AppAction`:

```swift
// AppState.swift
import SwiduxAnalytics

@Swidux
nonisolated struct AppState: Equatable, Sendable {
    @Slice var analytics: AnalyticsState = .init()
    // … other slices
}
```

```swift
// AppAction.swift
import SwiduxAnalytics

nonisolated enum AppAction: Sendable, Equatable {
    case analytics(AnalyticsAction)
    // … other cases
}
```

> Tip: `import SwiduxAnalytics` is needed in *every* file that touches `store.analytics.*` or `AnalyticsAction` — including views that read the slice for display. `@_exported import Swidux` re-exports core Swidux only, not plugin modules. See <doc:PluginArchitecture>.

The plugin owns reducing for `.analytics` actions, so the root reducer should fall through:

```swift
// AppReducer.swift
case .analytics:
    return nil
```

## Step 3: Provide an `AnalyticsService`

The plugin needs an `AnalyticsService` conformer that talks to your analytics backend. Pick the path that matches your backend.

### Path A: Mixpanel (recommended)

Add the [`SwiduxMixpanelAnalytics`](https://github.com/heirloomlogic/SwiduxMixpanelAnalytics) companion package and use the supplied `MixpanelAnalyticsService`. No bridging code on your side.

```swift
.package(url: "https://github.com/heirloomlogic/SwiduxMixpanelAnalytics", from: "1.0.0"),
```

> Note: Swidux 3.0 requires a Swidux-3.0-compatible release of `SwiduxMixpanelAnalytics`.

```swift
import SwiduxMixpanelAnalytics

let service = MixpanelAnalyticsService(token: "your-mixpanel-token")
```

See the package's [DocC reference](https://heirloomlogic.github.io/SwiduxMixpanelAnalytics/documentation/swiduxmixpanelanalytics/) for configuration details.

### Path B: Amplitude / PostHog / Segment / custom backend

For any non-Mixpanel backend, implement `AnalyticsService` directly. The protocol is small:

```swift
import SwiduxAnalytics

struct MyAnalyticsService: AnalyticsService {
    func track(_ event: AnalyticsEvent) async {
        // Forward event.name + event.properties to your SDK.
    }

    func identify(userID: String, properties: [String: AnalyticsValue]) async {
        // Set the active user and people properties.
    }

    func alias(newID: String, previousID: String?) async {
        // Link an anonymous distinct ID to a known user ID.
    }

    func reset() async {
        // Clear local identity (logout). Subsequent events should be anonymous.
    }

    func flush() async {
        // Drain in-flight buffers (called by the plugin on app shutdown).
    }
}
```

Translate `AnalyticsValue` cases (`.string`, `.int`, `.double`, `.bool`, `.date`, `.array`, `.dict`, `.null`) into whatever your SDK takes. The mapping is mechanical: each case has an obvious target type.

Return promptly from each method. The plugin calls the service one call at a time, in dispatch order, so a `track` that awaits an HTTP request holds back every call behind it for the length of the request. At most 1,000 `track` calls and at most 1,000 `identify`/`alias` calls wait at once; past either cap the plugin drops the oldest queued call of that kind, while `reset` is never dropped. If you're writing a custom backend, append to a queue and upload from a background task instead of awaiting the network in `track`.

### Previews and tests

Use the built-in `NoOpAnalyticsService` (`.noOp`) for previews that don't need to check anything, and `RecordingAnalyticsService` for tests (see *Testing* below). Both are backend-agnostic, so neither changes when you switch provider:

```swift
let service = NoOpAnalyticsService()
// Or via static shorthand: let service: any AnalyticsService = .noOp
```

If you're on Path A, `SwiduxMixpanelAnalytics` ships its own recording stand-in for previews and tests, which also records Mixpanel's consent controls. See its [DocC reference](https://heirloomlogic.github.io/SwiduxMixpanelAnalytics/documentation/swiduxmixpanelanalytics/).

## Step 4: Declare an event mapper

The mapper is where you decide which actions become tracked events and what properties they carry. It runs in `didReduce` (after auto-identify in `afterReduce`) for every non-analytics action while the user is opted in.

```swift
import SwiduxAnalytics
import SwiduxPaywall

let mapper = AnalyticsMapper<AppState, AppAction>.onTransition { oldState, newState, action in
    switch action {
    case .counter(.increment(let n)):
        return [AnalyticsEvent("counter_added", ["amount": .int(n)])]

    case .paywall(.request(let reason)):
        return [AnalyticsEvent("paywall_requested", ["reason": .string(reason)])]

    case .paywall where !oldState.paywall.isPro && newState.paywall.isPro:
        return [AnalyticsEvent("subscription_started")]

    default:
        return []
    }
}
```

A single action can produce zero, one, or several events. Using `AnalyticsMapper.onTransition` for entitlement transitions ensures `subscription_started` fires only when `isPro` transitions from `false` to `true`, rather than on every periodic `.customerInfoUpdated` refresh; for simpler actions you can omit `oldState` with `AnalyticsMapper { state, action in ... }`.

## Step 5: Configure auto-identify

If your app has a stable userID source (e.g. an `auth.currentUserID` slice), let the plugin watch it. The plugin auto-fires `identify` on transitions and `reset` on sign-out, with no app-level plumbing.

```swift
import SwiduxAnalytics
import SwiduxPaywall

@MainActor
let identity = AnalyticsIdentity<AppState>(
    userID: \.auth.currentUserID,
    userProperties: { state in
        [
            "subscription_tier": state.paywall.isPro ? "pro" : "free",
            "signup_date": state.auth.signupDate.map(AnalyticsValue.date) ?? .null,
        ]
    }
)
```

`userProperties` is re-evaluated automatically on each non-analytics dispatch, before explicit `.track` / `.screenView` / `.screenEntered` actions, and after `.setOptedOut(false)`. The plugin re-fires `service.identify` whenever the returned dictionary changes — so derived people-properties (subscription tier, paywall entitlements, feature flags, A/B variants) are sent without any explicit `.identify` plumbing. Each call carries the current dictionary; a key you stop returning is omitted, not deleted, so it keeps its last value on the profile unless you return `.null` for it.

## Step 6: Wire the plugin

Construct `AnalyticsPlugin` where the app can keep a reference to it, and pass it in your `Store.configured()` factory. Keeping a reference lets Step 10 flush with a bounded deadline:

```swift
import SwiduxAnalytics

typealias AppAnalytics = AnalyticsPlugin<AppState, AppAction>

extension AnalyticsPlugin where RootState == AppState, RootAction == AppAction {
    static func configured(
        service: any AnalyticsService = MixpanelAnalyticsService(token: "...")
    ) -> AppAnalytics {
        AnalyticsPlugin(
            state: \.analytics,
            extractAction: { if case .analytics(let a) = $0 { return a }; return nil },
            service: service,
            mapper: mapper,        // Step 4
            identity: identity     // Step 5
        )
    }
}

extension Store where State == AppState, Action == AppAction {
    static func configured(analytics: AppAnalytics = .configured()) -> AppStore {
        Store(
            initialState: AppState(),
            reducer: { state, action in ... },
            undo: undoPlugin,
            plugins: [analytics]
        )
    }
}
```

## Step 7: Track screen views

Attach `.trackScreen(_:properties:store:action:)` to your view — or dispatch `.analytics(.screenView(_:))` directly. `.trackScreen` maintains a screen stack via `.screenEntered` / `.screenExited` on appear, visible parameter changes, and disappear so presenting and dismissing a modal sheet restores the underlying screen automatically. The plugin updates `state.analytics.currentScreen` and emits a `screen_view` event with `screen` plus any extra properties:

```swift
struct ProfileView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form { /* … */ }
            .trackScreen("Profile", store: store, action: AppAction.analytics)
    }
}
```

Subsequent mapper-emitted events are auto-enriched with `screen: "Profile"` until another screen enters or exits — useful for understanding *where* an action originated without manually passing context through every event.

## Step 8: Track ad-hoc events

For events that don't map cleanly from a domain action, dispatch `.analytics(.track(_:))`:

```swift
Button("Share") {
    store.send(.analytics(.track(
        AnalyticsEvent("share_tapped", ["destination": .string("twitter")])
    )))
}
```

This bypasses the mapper but still gets `currentScreen` auto-attached.

## Step 9: Handle opt-out

Surface a privacy toggle that dispatches `.analytics(.setOptedOut(_:))`:

```swift
Toggle("Share usage analytics", isOn: Binding(
    get: { !store.analytics.isOptedOut },
    set: { store.send(.analytics(.setOptedOut(!$0))) }
))
```

When `setOptedOut(true)` fires, the plugin discards any queued `track`, `screenView`, `identify` and `alias` calls, clears `lastIdentifiedUserID`, and calls `service.reset()` to clear server-side identity. While opted out, all tracking is dropped and auto-identify is paused. Opting back in immediately re-identifies the user behind the opt-in consent hook when an identity source is configured.

### Synchronize the SDK's consent switch

The gate above stops events Swidux dispatches. It does not tell your vendor's SDK anything, so an SDK that collects automatic events or holds its own queue can still send data after the user opts out.

If your provider has a consent API, wire it through `onConsentChange` when you build the plugin:

```swift
AnalyticsPlugin<AppState, AppAction>(
    state: \.analytics,
    extractAction: { if case .analytics(let a) = $0 { a } else { nil } },
    service: mixpanel,
    onConsentChange: { optedOut in
        if optedOut {
            await mixpanel.optOutTracking()
        } else {
            await mixpanel.optInTracking()
        }
    }
)
```

Keep the consent choice in app storage and use it for both the plugin and the vendor SDK. `AnalyticsState.isOptedOut` is `false` by default, while some vendors can start opted out. If their initial values differ, the plugin can record an identify that the vendor drops and never retry it after consent changes.

Seed the initial state from the stored choice when you configure the store:

```swift
let reducer = AppReducer()
let environment = AppEnvironment.live()

var initialState = AppState()
initialState.analytics = AnalyticsState(isOptedOut: ConsentStore.isOptedOut)

return Store(
    initialState: initialState,
    reducer: { state, action in
        reducer.reduce(state: &state, action: action, environment: environment)
    },
    plugins: [analytics]
)
```

Then dispatch the same value once from the root view at launch. The dispatch invokes the consent hook even when the value already matches the state, so the vendor SDK receives the stored choice:

```swift
.task { store.send(.analytics(.setOptedOut(ConsentStore.isOptedOut))) }
```

The hook fires for either value, and on opt-out it runs before `service.reset()`, so the SDK receives the withdrawal before the service reset. On opt-in it waits for that reset, so opting back in quickly never lets a stale reset land after the SDK has resumed. By then the plugin has discarded its queued `track`, `screen_view`, `identify` and `alias` calls, but the opt-out's own `reset` is still queued behind the hook, and a call already taken off the queue may still be delivered. What happens to uploads the SDK has queued or started is adapter-specific, and they may be sent, retained, or discarded as consent and reset take effect. Treat this hook as neither a delivery guarantee nor a data-deletion API. This is the one place your app names the vendor, which the line constructing the service already does.

## Step 10: Flush on app shutdown

Flush the plugin when the app moves to the background or terminates so queued events aren't lost. Use the reference you kept in Step 6 and give the flush a deadline:

```swift
@main
struct MyApp: App {
    private let analytics: AppAnalytics
    @State private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let analytics = AppAnalytics.configured()
        self.analytics = analytics
        _store = State(initialValue: AppStore.configured(analytics: analytics))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task { await analytics.flush(timeout: .seconds(2)) }
            }
        }
    }
}
```

`flush(timeout:)` waits for the service calls the plugin has queued, then calls `service.flush()` to drain the SDK's own buffers, and stops waiting once the deadline passes — already-queued service calls continue draining in the background, while the flush wait task (and any in-flight `service.flush()` task once reached) is cancelled (`store.flush(timeout:)` similarly supports a bounded timeout across all registered plugins and cancels its wait task on timeout). Calling `analytics.flush()` or `store.flush()` with no timeout waits without bound: one hung service call holds them until the OS watchdog steps in.

## Testing

`RecordingAnalyticsService` records every call it receives. Use it to verify your mapper and explicit dispatches in tests:

```swift
import SwiduxAnalytics
import Testing

@MainActor
@Test func incrementTracks() async {
    let service = RecordingAnalyticsService()
    let store = AppStore.configured(analytics: .configured(service: service))

    store.send(.counter(.increment(5)))
    await store.flush()

    let events = await service.trackedEvents
    #expect(events.first?.name == "counter_added")
    #expect(events.first?.properties["amount"] == .int(5))
}
```

`calls` holds every call in arrival order, for assertions about sequence. To put consent changes in the same log, point the plugin's consent hook at the recorder:

```swift
let service = RecordingAnalyticsService()
let plugin = AnalyticsPlugin<AppState, AppAction>(
    state: \.analytics,
    extractAction: { if case .analytics(let a) = $0 { a } else { nil } },
    service: service,
    onConsentChange: { await service.setOptedOut($0) }
)
// After opting out and flushing:
#expect(await service.calls == [.setOptedOut(true), .reset, .flush])
```

The recorder keeps calls a real service would drop, such as tracking while opted out, so assert consent through the `.setOptedOut` entries rather than a missing event. The log grows without limit, and the recorder logs a fault at init in Release builds.

`store.flush()` is the deterministic sync point — it flushes every registered plugin, and the analytics plugin waits for every queued service call before returning, so post-flush assertions are stable. Its unbounded wait is what a test wants.

Plumb the service through the plugin factory from Step 6 so previews and tests can override it without touching the live SDK.

## See Also

- <doc:PluginAnalyticsReference>
- <doc:PluginArchitecture>
