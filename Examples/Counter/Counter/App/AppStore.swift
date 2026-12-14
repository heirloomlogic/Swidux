import Swidux
import SwiduxFeatureFlags
import SwiftUI

typealias AppStore = Store<AppState, AppAction>

extension Store where State == AppState, Action == AppAction {
    static func configured(environment: AppEnvironment = .live()) -> AppStore {
        let reducer = AppReducer()
        let subsystem = Bundle.main.bundleIdentifier ?? "counter"

        // Logs every dispatched action in `willReduce` before reductions run.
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
        // the stable feature-flag bucketing identity. Backed by Keychain so
        // the identity survives reinstall in signed builds while automatically
        // falling back to a process-scoped session UUID on unentitled builds.
        let deviceID = KeychainKeyValueStore(service: subsystem).deviceIdentity()

        let keyValueStore = UserDefaultsKeyValueStore()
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
