# ``Swidux``

Redux-style state management for SwiftUI across macOS, iOS, tvOS, watchOS, visionOS, and Mac Catalyst, with macros for observability and ready-made plugins for undo, paywalls, version killswitches, parental gates, analytics, and feature flags.

@Metadata {
    @DisplayName("Swidux")
}

## Overview

![Swidux logo](Swidux-logo)

Swidux is a Redux-style state-management library for SwiftUI. State lives in one observable store, mutations go through reducers, and side effects run as async effects. Macros generate the observability boilerplate. The built-in ``UndoPlugin`` handles undo/redo, and optional plugins ship ready-made paywalls (RevenueCat or StoreKit 2), version killswitches, parental gates, analytics (Mixpanel or any backend), and feature flags.

The dispatch cycle:

```
View → store.send(.action)
  → UndoPlugin snapshots before mutation (if configured and undoable)
  → willReduce hooks
  → reducer mutates state in place, optionally returns Effect
  → plugin reducers handle their own actions
  → afterReduce hooks
  → observer tree projects only changed properties (per-property observation)
  → didReduce hooks (AnalyticsPlugin and FeatureFlagsPlugin observe state here)
  → effects run on Swift concurrency’s cooperative thread pool; results dispatch back via @MainActor send
```

Your domain types and database stay in your app. Swidux provides the contracts, observability, and dispatch loop.

## Companion Packages

Vendor-specific adapters live in their own repositories so a third-party SDK never enters the core dependency graph. Each ships a drop-in service conformer plus a preview mock, and publishes its own DocC reference:

- [SwiduxRevenueCatPaywall](https://heirloomlogic.github.io/SwiduxRevenueCatPaywall/documentation/swiduxrevenuecatpaywall/) — RevenueCat adapter for the paywall plugin (`RevenueCatPaywallService`, `MockRevenueCatPaywallService`, and the `SwiduxRevenueCatPaywallUI` sheet). See <doc:HowToAddAPaywall> and <doc:PluginPaywallReference>.
- [SwiduxMixpanelAnalytics](https://heirloomlogic.github.io/SwiduxMixpanelAnalytics/documentation/swiduxmixpanelanalytics/) — Mixpanel adapter for the analytics plugin (`MixpanelAnalyticsService` and a recording stand-in for previews and tests that also records Mixpanel's consent controls). See <doc:HowToAddAnalytics> and <doc:PluginAnalyticsReference>.

## Topics

### Tutorials

- <doc:BuildingYourFirstApp>

### How-to Guides

- <doc:HowToAddAPaywall>
- <doc:HowToAddAVersionKillswitch>
- <doc:HowToAddAParentalGate>
- <doc:HowToAddAnalytics>
- <doc:HowToAddFeatureFlags>
- <doc:HostingRemoteConfig>
- <doc:HowToCancelEffects>
- <doc:HowToAddPersistence>
- <doc:BuildingADomainPlugin>

### Reference

- <doc:MacrosReference>
- <doc:PluginKillswitchReference>
- <doc:PluginParentalGateReference>
- <doc:PluginPaywallReference>
- <doc:PluginStoreKitPaywallReference>
- <doc:PluginAnalyticsReference>
- <doc:PluginFeatureFlagsReference>
- <doc:KeyValueStoreGuide>
- <doc:UndoRedo>
- <doc:GettingStarted>
- <doc:MigratingToSwidux3>
- <doc:Troubleshooting>

### Explanation

- <doc:ArchitectureGuide>
- <doc:PluginArchitecture>
- <doc:DesignPrinciples>
- <doc:SecurityPosture>

### Store

- ``Store``
- ``Store/binding(_:sending:)``
- ``SwiduxObservable``
- ``SwiduxReducer``
- ``Effect``
- ``Send``
- ``Effect/cancellable(id:cancelInFlight:onCancel:_:)``
- ``Effect/cancellable(id:cancelInFlight:onCancel:)``
- ``Effect/cancel(id:)``

### Built-in Plugins

- ``UndoPlugin``
- ``LoggingPlugin``

### Testing

- ``TestStore``
- ``TestStoreError``
- ``Exhaustivity``

### Preferences

- ``KeyValueStore``
- ``SecureKeyValueStore``
- ``KeyValueLookupResult``
- ``KVKey``
- ``UserDefaultsKeyValueStore``
- ``KeychainKeyValueStore``
- ``InMemoryKeyValueStore``

### Plugin Protocol

- ``SwiduxPlugin``
- <doc:PluginArchitecture>
