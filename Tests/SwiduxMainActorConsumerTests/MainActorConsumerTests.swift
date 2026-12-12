import Swidux
import SwiduxAnalytics
import SwiduxDevPaywallUI
import SwiduxFeatureFlags
import SwiduxKillswitch
import SwiduxParentalGate
import SwiduxPaywall
import SwiduxStoreKitPaywall
import SwiftUI
import Testing

@Swidux
nonisolated struct ConsumerCustomSlice: Equatable, Sendable {
    var note: String

    init(note: String = "ready") {
        self.note = note
    }
}

@Swidux
nonisolated struct ConsumerState: Equatable, Sendable {
    enum Phase: Sendable, Equatable {
        case idle
        case loaded
    }

    var phase: Phase = .idle
    let deviceID: String
    var count: Int = 0
    @Slice var custom: ConsumerCustomSlice = ConsumerCustomSlice()
    @Slice var analytics: AnalyticsState = .init()
    @Slice var featureFlags: FeatureFlagsState = .init()
    @Slice var killswitch: KillswitchState = .init()
    @Slice var parentalGate: ParentalGateState = .init()
    @Slice var paywall: PaywallState = .init()
}

nonisolated enum ConsumerAction: Sendable, Equatable {
    case increment
    case load
    case loaded
    case setCount(Int)
    case analytics(AnalyticsAction)
    case featureFlags(FeatureFlagsAction)
    case killswitch(KillswitchAction)
    case parentalGate(ParentalGateAction)
    case paywall(PaywallAction)
}

extension BoolFlag {
    fileprivate static let consumerBanner = BoolFlag("consumer_banner")
}

private struct ConsumerRootView: View {
    let store: Store<ConsumerState, ConsumerAction>
    let simulatedPaywall: SimulatedPaywallService
    let storeKitPaywall: StoreKitPaywallService

    var body: some View {
        VStack {
            Text("Count: \(store.count)")
            Slider(
                value: Binding(
                    get: { Double(store.count) },
                    set: { store.send(.setCount(Int($0))) }
                ),
                in: 0...10
            )
            .recordsExposure(
                of: .consumerBanner,
                store: store,
                state: \.featureFlags,
                action: ConsumerAction.featureFlags
            )
        }
        .bindUndoManager(to: store)
        .trackScreen("ConsumerRoot", store: store, action: ConsumerAction.analytics)
        .killswitchBlocker(
            store: store,
            state: \.killswitch,
            action: ConsumerAction.killswitch
        )
        .parentalGate(
            store: store,
            state: \.parentalGate,
            action: ConsumerAction.parentalGate
        )
        .paywallSheet(
            store: store,
            state: \.paywall,
            action: ConsumerAction.paywall
        ) {
            Text("Upgrade")
        }
        .devPaywall(
            store: store,
            state: \.paywall,
            service: simulatedPaywall,
            action: ConsumerAction.paywall
        )
        .storeKitPaywallService(storeKitPaywall)
    }
}

@Suite("MainActor default isolation consumer ergonomics")
struct MainActorConsumerTests {
    @Test("All 8 modules and 3.0 macro features work cleanly under @MainActor default isolation")
    func storePluginsAndViewsCompileAndRun() async throws {
        let kv = InMemoryKeyValueStore()
        let deviceID = kv.deviceIdentity()
        let simulatedPaywall = SimulatedPaywallService(isPro: false)
        let storeKitPaywall = StoreKitPaywallService.mock()

        let undo = UndoPlugin<ConsumerState, ConsumerAction>(isUndoable: {
            if case .increment = $0 { return true }
            return false
        })
        let logger = LoggingPlugin<ConsumerState, ConsumerAction>(category: "consumer")
        let analytics = AnalyticsPlugin<ConsumerState, ConsumerAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let a) = $0 { return a }
                return nil
            },
            service: NoOpAnalyticsService.noOp
        )
        let flags = FeatureFlagsPlugin<ConsumerState, ConsumerAction>(
            state: \.featureFlags,
            action: ConsumerAction.featureFlags,
            extractAction: {
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: StaticFeatureFlagsService(),
            deviceIDKeyPath: \.deviceID,
            keyValueStore: kv
        )
        let killswitch = KillswitchPlugin<ConsumerState, ConsumerAction>(
            state: \.killswitch,
            action: ConsumerAction.killswitch,
            extractAction: {
                if case .killswitch(let a) = $0 { return a }
                return nil
            },
            service: .mock()
        )
        let parental = ParentalGatePlugin<ConsumerState, ConsumerAction>(
            state: \.parentalGate,
            action: ConsumerAction.parentalGate,
            extractAction: {
                if case .parentalGate(let a) = $0 { return a }
                return nil
            },
            challengeSource: .fixed(MathChallenge(left: 2, right: 3, op: .plus))
        )
        let paywall = PaywallPlugin<ConsumerState, ConsumerAction>(
            state: \.paywall,
            action: ConsumerAction.paywall,
            extractAction: {
                if case .paywall(let a) = $0 { return a }
                return nil
            },
            service: MockPaywallService(isPro: true)
        )

        let store = Store(
            initialState: ConsumerState(deviceID: deviceID),
            reducer: { state, action in
                switch action {
                case .increment:
                    state.count += 1
                    return nil
                case .load:
                    return .send(.loaded)
                case .loaded:
                    state.phase = .loaded
                    return nil
                case .setCount(let count):
                    state.count = count
                    return nil
                case .analytics, .featureFlags, .killswitch, .parentalGate, .paywall:
                    return nil
                }
            },
            undo: undo,
            plugins: [logger, analytics, flags, killswitch, parental, paywall]
        )
        defer { store.cancelEffects() }

        store.send(.increment)
        #expect(store.count == 1)
        #expect(store.custom.note == "ready")
        #expect(store.phase == .idle)
        #expect(store.deviceID == deviceID)

        _ =
            ConsumerRootView(
                store: store,
                simulatedPaywall: simulatedPaywall,
                storeKitPaywall: storeKitPaywall
            ).body
    }

    @Test("TestStore supports exhaustive send/receive/finish under @MainActor default isolation")
    func testStoreUnderMainActorDefault() async throws {
        let testStore = TestStore(
            initialState: ConsumerState(deviceID: "test-device"),
            reducer: { (state: inout ConsumerState, action: ConsumerAction) -> Effect<ConsumerAction>? in
                switch action {
                case .load:
                    return .send(.loaded)
                case .loaded:
                    state.phase = .loaded
                    return nil
                default:
                    return nil
                }
            }
        )

        try testStore.send(.load)
        try await testStore.receive(.loaded) {
            $0.phase = .loaded
        }
        try await testStore.finish()
    }
}
