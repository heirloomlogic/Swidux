import Swidux
import SwiduxFeatureFlags
import SwiftUI

typealias AppStore = Store<AppState, AppAction>

extension Store where State == AppState, Action == AppAction {
    static func configured(environment: AppEnvironment = .live()) -> AppStore {
        let reducer = AppReducer()
        let subsystem = Bundle.main.bundleIdentifier ?? "counter"

        // Logs every dispatched action in `didReduce` after reductions commit.
        // Undo snapshots are captured first via `Store(undo:)`.
        let loggingPlugin = LoggingPlugin<AppState, AppAction>(
            subsystem: subsystem,
            category: "dispatch"
        )

        let isUndoable: @MainActor (AppAction) -> Bool = { action in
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
        let flagsService = BundledFeatureFlagsService()
        let featureFlagsPlugin = FeatureFlagsPlugin<AppState, AppAction>(
            state: \.featureFlags,
            action: AppAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: flagsService,
            deviceIDKeyPath: \.deviceID,
            keyValueStore: keyValueStore,
            refreshPolicy: .manual
        )

        return Store(
            initialState: AppState(
                featureFlags: .hydrated(
                    from: keyValueStore,
                    deviceID: deviceID,
                    service: flagsService
                ),
                deviceID: deviceID
            ),
            reducer: reducer,
            environment: environment,
            undo: undoPlugin,
            plugins: [loggingPlugin, featureFlagsPlugin]
        )
    }
}
