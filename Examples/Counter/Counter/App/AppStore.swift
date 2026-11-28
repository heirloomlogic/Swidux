import SwiduxFeatureFlags
import SwiftUI
import os

typealias AppStore = Store<AppState, AppAction>

extension Store where State == AppState, Action == AppAction {
    static func configured(environment: AppEnvironment = .live()) -> AppStore {
        let reducer = AppReducer()
        let subsystem = Bundle.main.bundleIdentifier ?? "counter"
        let dispatchLogger = Logger(subsystem: subsystem, category: "dispatch")

        // Logs every dispatched action. Wired first so the log line precedes
        // undo snapshots for a given action.
        let loggingPlugin = LoggingPlugin<AppState, AppAction>(log: { action in
            dispatchLogger.info("dispatch: \(String(describing: action), privacy: .public)")
        })

        let isUndoable: @Sendable (AppAction) -> Bool = { action in
            switch action {
            case .counter(.add), .counter(.remove),
                .counter(.increment), .counter(.decrement),
                .counter(.setName):
                true
            case .counter(.incrementAsync), .selectCounter, .setAsyncDelay,
                .featureFlags:
                false
            }
        }

        let undoPlugin = UndoPlugin<AppState, AppAction>(
            isUndoable: isUndoable,
            coalescing: { action in
                if case .counter(.setName) = action { return true }
                return false
            }
        )

        // Anonymous per-install identity, minted once via `deviceIdentity()` —
        // the stable feature-flag bucketing identity. This demo persists it to
        // UserDefaults so it runs in any (even unsigned) build; a shipping app
        // uses `KeychainKeyValueStore(service: subsystem).deviceIdentity()` so
        // the identity survives reinstall (see the DeviceIdentity / feature-flag
        // docs). Either way the value flows through `deviceIDKeyPath: \.deviceID`.
        let deviceID = UserDefaultsKeyValueStore().deviceIdentity()

        let keyValueStore = InMemoryKeyValueStore()
        let featureFlagsPlugin = FeatureFlagsPlugin<AppState, AppAction>(
            state: \.featureFlags,
            action: AppAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: BundledFeatureFlagsService(),
            deviceIDKeyPath: \.deviceID,
            refreshPolicy: .manual,
            keyValueStore: keyValueStore
        )

        let plugins = PluginHost<AppState, AppAction>()
        plugins.register(loggingPlugin)
        plugins.register(undoPlugin)
        plugins.register(featureFlagsPlugin)

        return Store(
            initialState: AppState(
                featureFlags: .hydrated(from: keyValueStore, deviceID: deviceID),
                deviceID: deviceID
            ),
            reducer: { state, action in
                reducer.reduce(state: &state, action: action, environment: environment)
            },
            plugins: plugins
        )
    }
}
