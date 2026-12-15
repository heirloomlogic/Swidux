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

private struct ConsumerReducer: SwiduxReducer {
    struct Environment: Sendable {
        var step: Int
    }

    func reduce(
        state: inout ConsumerState,
        action: ConsumerAction,
        environment: Environment
    ) -> Effect<ConsumerAction>? {
        switch action {
        case .increment:
            state.count += environment.step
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
    }
}

extension BoolFlag {
    fileprivate static let consumerBanner = BoolFlag("consumer_banner")
}

private final class MainActorActionBox {
    var count = 0
    var productID = "com.example.consumer.life"
    var referenceDate = Date(timeIntervalSince1970: 1_700_000_000)
}

private struct ConsumerRootView: View {
    let store: Store<ConsumerState, ConsumerAction>
    let simulatedPaywall: SimulatedPaywallService
    let storeKitPaywall: StoreKitPaywallService
    let closureBox = MainActorActionBox()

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
            action: { action in
                closureBox.count += 1
                return .parentalGate(action)
            }
        )
        .paywallSheet(
            store: store,
            state: \.paywall,
            action: { action in
                closureBox.count += 1
                return .paywall(action)
            }
        ) {
            Text("Upgrade")
        }
        .devPaywall(
            store: store,
            state: \.paywall,
            service: simulatedPaywall,
            action: { action in
                closureBox.count += 1
                return .paywall(action)
            }
        )
        .storeKitPaywallService(storeKitPaywall)
    }
}

@MainActor
private func makeTestChallenge() -> MathChallenge {
    MathChallenge(left: 3, right: 4, op: .plus)
}

extension ConsumerState {
    @MainActor
    var computedDeviceID: String { deviceID }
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
        try await testStore.receive(.loaded, timeout: .seconds(10)) {
            $0.phase = .loaded
        }
        try await testStore.finish(timeout: .seconds(10))

        let challenge = MathChallenge(left: 2, right: 3, op: .plus)
        let pluginTestStore = TestStore(
            initialState: ConsumerState(deviceID: "test-device"),
            reducer: { _, _ in nil },
            plugins: [
                PaywallPlugin<ConsumerState, ConsumerAction>(
                    state: \.paywall,
                    action: ConsumerAction.paywall,
                    extractAction: {
                        if case .paywall(let a) = $0 { return a }
                        return nil
                    },
                    service: MockPaywallService(isPro: true)
                ),
                ParentalGatePlugin<ConsumerState, ConsumerAction>(
                    state: \.parentalGate,
                    action: ConsumerAction.parentalGate,
                    extractAction: {
                        if case .parentalGate(let a) = $0 { return a }
                        return nil
                    },
                    challengeSource: .fixed(challenge)
                ),
            ]
        )

        try pluginTestStore.send(.paywall(.request(reason: "pro"))) {
            $0.paywall = PaywallState(requestedReason: "pro")
        }
        try pluginTestStore.send(.parentalGate(.request(reason: "buy"))) {
            $0.parentalGate = ParentalGateState(pendingReason: "buy", challenge: challenge)
        }
        try pluginTestStore.send(.parentalGate(.submitAnswer(5))) {
            $0.parentalGate = ParentalGateState()
        }
        try await pluginTestStore.receive(.parentalGate(.answerAccepted(reason: "buy")), timeout: .seconds(10))
        try pluginTestStore.send(.featureFlags(.refreshCancelled))
        try pluginTestStore.send(.killswitch(.fetchCancelled))
        try pluginTestStore.send(.analytics(.reset))
        try await pluginTestStore.finish(timeout: .seconds(10))
    }

    @Test("LoggingPlugin, UndoPlugin, SwiduxReducer, bindings, and value conformances work under @MainActor default")
    func loggingUndoReducerBindingAndConformancesUnderMainActor() {
        var loggedActions: [ConsumerAction] = []
        var loggedDiffs: [(ConsumerAction, Int, Int)] = []
        var undoTitleRequests = 0

        let actionLogger = LoggingPlugin<ConsumerState, ConsumerAction>(
            filter: { action in
                if case .setCount = action { return false }
                return true
            },
            log: { action in
                loggedActions.append(action)
            }
        )
        let diffLogger = LoggingPlugin<ConsumerState, ConsumerAction>(
            logDiff: { action, before, after in
                loggedDiffs.append((action, before.count, after.count))
            }
        )
        let undo = UndoPlugin<ConsumerState, ConsumerAction>(
            isUndoable: {
                if case .increment = $0 { return true }
                return false
            },
            actionName: { _ in
                undoTitleRequests += 1
                return "Increment"
            }
        )

        let store = Store(
            initialState: ConsumerState(deviceID: "dev"),
            reducer: ConsumerReducer(),
            environment: ConsumerReducer.Environment(step: 3),
            undo: undo,
            plugins: [actionLogger, diffLogger]
        )

        let binding = store.binding(\.count, animation: .default) { .setCount($0) }
        store.send(.increment)
        #expect(store.count == 3)
        #expect(store.canUndo)
        #expect(undoTitleRequests == 1)
        #expect(loggedActions == [.increment])
        #expect(loggedDiffs.count == 1)
        #expect(loggedDiffs.first?.1 == 0 && loggedDiffs.first?.2 == 3)

        binding.wrappedValue = 10
        #expect(store.count == 10)
        #expect(loggedActions == [.increment])
        #expect(loggedDiffs.count == 2)

        store.clearUndoHistory()
        #expect(!store.canUndo)

        // Core public value conformances.
        #expect(KeychainKeyValueStore.Accessibility.allCases.count == 5)
        #expect(Set(KeychainKeyValueStore.Accessibility.allCases).count == 5)
        let lookupSet: Set<KeyValueLookupResult<Int>> = [.found(1), .missing, .unreadable]
        #expect(lookupSet.count == 3)
        let errorSet: Set<TestStoreError> = [.inFlightEffectsRemaining(timeout: .seconds(1))]
        #expect(errorSet.count == 1)

        // PR 2 @MainActor ergonomics & API updates.
        let box = MainActorActionBox()
        let builderService = StoreKitPaywallService {
            Lifetime(box.productID)
        }
        #expect(builderService.configuration.lifetimeProductIDs == [box.productID])
        let paywallPlugin = PaywallPlugin<ConsumerState, ConsumerAction>(
            state: \.paywall,
            action: { action in
                box.count += 1
                return .paywall(action)
            },
            extractAction: { root in
                box.count += 1
                if case .paywall(let action) = root { return action }
                return nil
            },
            service: MockPaywallService(isPro: true),
            openURL: { _ in box.count += 1 }
        )
        var paywallProbeState = ConsumerState(deviceID: "dev")
        _ = paywallPlugin.reduce(state: &paywallProbeState, action: .paywall(.request(reason: "pro")))
        #expect(paywallProbeState.paywall.requestedReason == "pro")
        #expect(box.count == 1)
        #expect(
            readObserveEffectID()
                == AnyHashable(PaywallPlugin<ConsumerState, ConsumerAction>.observeEffectID)
        )

        let trial = TrialStatus.active(
            startedAt: Date(timeIntervalSince1970: 0),
            expiresAt: Date(timeIntervalSince1970: 10)
        )
        let remaining: Duration? = trial.timeRemaining(from: Date(timeIntervalSince1970: 4))
        #expect(remaining == .seconds(6))

        let hydratedPaywall = PaywallState.hydrated(
            from: InMemoryKeyValueStore(),
            maxCacheAge: .seconds(60),
            now: box.referenceDate
        )
        #expect(hydratedPaywall == PaywallState())
    }

    nonisolated private func readObserveEffectID() -> AnyHashable {
        PaywallPlugin<ConsumerState, ConsumerAction>.observeEffectID
    }

    nonisolated private func awaitConsumerSignal(
        _ stream: AsyncStream<Void>,
        timeout: Duration = .seconds(10)
    ) async throws {
        struct ConsumerSignalTimeoutError: Error {}
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    throw ConsumerSignalTimeoutError()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ConsumerSignalTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    @Test("Effect.map accepts default-@MainActor closures and helper functions")
    func effectMapWithMainActorTransform() async throws {
        let box = MainActorActionBox()
        func lift(_ value: Int) -> ConsumerAction {
            box.count += 1
            return .setCount(value)
        }

        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let store = Store<ConsumerState, ConsumerAction>(
            initialState: ConsumerState(deviceID: "dev"),
            reducer: { state, action in
                switch action {
                case .load:
                    let child: Effect<Int> = .cancellable(id: "mapped", onCancel: 42) { _ in
                        started.continuation.yield()
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                    }
                    return child.map(lift)
                case .increment:
                    return Effect<Int>.send(5).map { value in
                        box.count += 10
                        return .setCount(value)
                    }
                case .setCount(let count):
                    state.count = count
                    return nil
                default:
                    return nil
                }
            }
        )
        defer { store.cancelEffects() }

        store.send(.load)
        try await awaitConsumerSignal(started.stream)
        store.cancel(id: "mapped")
        #expect(store.count == 42)
        #expect(box.count == 1)

        store.send(.increment)
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(store.count == 5)
        #expect(box.count == 11)
    }

    @Test("Domain plugin initializers accept default-@MainActor closures capturing MainActor state")
    func domainPluginsAcceptMainActorClosures() {
        let box = MainActorActionBox()
        let kv = InMemoryKeyValueStore()

        let flags = FeatureFlagsPlugin<ConsumerState, ConsumerAction>(
            state: \.featureFlags,
            action: {
                box.count += 1
                return .featureFlags($0)
            },
            extractAction: {
                box.count += 1
                if case .featureFlags(let a) = $0 { return a }
                return nil
            },
            service: StaticFeatureFlagsService(),
            deviceIDKeyPath: \.deviceID,
            keyValueStore: kv,
            onExposure: { _, _, _ in
                box.count += 1
                return nil
            },
            now: {
                box.count += 1
                return Date()
            }
        )
        let killswitch = KillswitchPlugin<ConsumerState, ConsumerAction>(
            state: \.killswitch,
            action: {
                box.count += 1
                return .killswitch($0)
            },
            extractAction: {
                box.count += 1
                if case .killswitch(let a) = $0 { return a }
                return nil
            },
            service: .mock(),
            appVersion: {
                box.count += 1
                return "1.0.0"
            },
            openURL: { _ in
                box.count += 1
            },
            now: {
                box.count += 1
                return Date()
            }
        )
        let mapper = AnalyticsMapper<ConsumerState, ConsumerAction> { _, _ in
            box.count += 1
            return []
        }
        let transitionMapper = AnalyticsMapper<ConsumerState, ConsumerAction>.onTransition { _, _, _ in
            box.count += 1
            return []
        }
        let closureIdentity = AnalyticsIdentity<ConsumerState>(
            userID: { _ in
                box.count += 1
                return "user-1"
            },
            userProperties: { _ in
                box.count += 1
                return [:]
            }
        )
        let literalKPIdentity = AnalyticsIdentity<ConsumerState>(
            userID: \.deviceID,
            userProperties: { _ in
                box.count += 1
                return [:]
            }
        )
        let storedKP: KeyPath<ConsumerState, String> = \.deviceID
        let storedKPIdentity = AnalyticsIdentity<ConsumerState>(userID: storedKP)
        let computedKPIdentity = AnalyticsIdentity<ConsumerState>(
            userID: \.computedDeviceID,
            userProperties: { _ in
                box.count += 1
                return [:]
            }
        )
        let analytics = AnalyticsPlugin<ConsumerState, ConsumerAction>(
            state: \.analytics,
            extractAction: {
                box.count += 1
                if case .analytics(let a) = $0 { return a }
                return nil
            },
            service: NoOpAnalyticsService.noOp,
            mapper: mapper,
            identity: closureIdentity
        )
        let challengeSource = ParentalChallengeSource {
            box.count += 1
            return makeTestChallenge()
        }
        let parental = ParentalGatePlugin<ConsumerState, ConsumerAction>(
            state: \.parentalGate,
            action: {
                box.count += 1
                return .parentalGate($0)
            },
            extractAction: {
                box.count += 1
                if case .parentalGate(let a) = $0 { return a }
                return nil
            },
            challengeSource: challengeSource,
            onAccepted: { _ in
                box.count += 1
                return nil
            },
            now: {
                box.count += 1
                return Date()
            }
        )

        var state = ConsumerState(deviceID: "dev")
        _ = mapper.events(oldState: state, newState: state, action: .increment)
        _ = transitionMapper.events(oldState: state, newState: state, action: .increment)
        _ = literalKPIdentity.userID(state)
        _ = literalKPIdentity.userProperties(state)
        #expect(storedKPIdentity.userID(state) == "dev")
        #expect(computedKPIdentity.userID(state) == "dev")
        _ = computedKPIdentity.userProperties(state)
        _ = flags.reduce(state: &state, action: .featureFlags(.refreshCancelled))
        _ = killswitch.reduce(state: &state, action: .killswitch(.fetchCancelled))
        _ = analytics.reduce(state: &state, action: .analytics(.reset))
        analytics.afterReduce(state: &state, action: .increment)
        _ = parental.reduce(state: &state, action: .parentalGate(.request(reason: "buy")))
        #expect(box.count == 12)
    }

    @Test("Pre-3.0 API cleanups work cleanly under @MainActor default isolation")
    func preReleaseAPICleanupsUnderMainActor() async {
        nonisolated final class NonSendableTag: Equatable {
            let value: String
            init(_ value: String) { self.value = value }
            static func == (lhs: NonSendableTag, rhs: NonSendableTag) -> Bool {
                lhs.value == rhs.value
            }
        }
        struct LocalProjection: Equatable {
            var id: String
            var tag: NonSendableTag
        }

        let box = MainActorActionBox()
        let kv = InMemoryKeyValueStore()

        let hydratedGate = ParentalGateState.hydrated(
            from: kv,
            now: box.referenceDate,
            uptime: 42
        )
        #expect(hydratedGate == ParentalGateState())
        let parentalWithUptime = ParentalGatePlugin<ConsumerState, ConsumerAction>(
            state: \.parentalGate,
            action: ConsumerAction.parentalGate,
            extractAction: {
                if case .parentalGate(let a) = $0 { return a }
                return nil
            },
            keyValueStore: kv,
            uptime: {
                box.count += 1
                return 42
            }
        )

        let url = URL(static: "https://example.test/flags.json")
        #expect(UserDefaultsKeyValueStore(suiteName: UserDefaults.globalDomain) == nil)
        let httpFlags = HTTPFeatureFlagsService(
            url: url,
            fetchTimeout: .seconds(5),
            session: nil,
            decoder: JSONDecoder()
        )
        #expect(httpFlags.fetchTimeout == .seconds(5))

        let hydratedFlags = FeatureFlagsState.hydrated(
            from: kv,
            deviceID: "dev-1",
            service: httpFlags,
            userID: "user-1",
            defaultConfig: nil
        )
        #expect(hydratedFlags.resolvedUserID == "user-1")

        let readErrors: Set<EntitlementReadError> = [.superseded]
        #expect(readErrors.contains(.superseded))

        let localTag = NonSendableTag("v1")
        let observingIdentity = AnalyticsIdentity<ConsumerState>.observing(
            { state in
                box.count += 1
                return LocalProjection(id: state.deviceID, tag: localTag)
            },
            userID: { projection in
                "\(projection.id)-\(projection.tag.value)"
            },
            userProperties: { projection in
                ["tag": .string(projection.tag.value)]
            }
        )
        let analyticsWithConsent = AnalyticsPlugin<ConsumerState, ConsumerAction>(
            state: \.analytics,
            extractAction: {
                if case .analytics(let a) = $0 { return a }
                return nil
            },
            service: NoOpAnalyticsService.noOp,
            identity: observingIdentity,
            onConsentChange: { _ in }
        )

        var state = ConsumerState(deviceID: "dev-1")
        #expect(observingIdentity.userID(state) == "dev-1-v1")
        #expect(observingIdentity.userProperties(state) == ["tag": .string("v1")])
        _ = parentalWithUptime.reduce(state: &state, action: .parentalGate(.request(reason: "buy")))
        _ = analyticsWithConsent.reduce(state: &state, action: .analytics(.reset))
        #expect(box.count == 2)
    }

    @Test("Nested protocol, external sibling path, and backticked underscore sibling compile and run")
    func macroEdgeCaseShapesCompileAndRun() {
        let protocolStore = Store<EdgeNestedProtocolState, EdgeProtocolAction>(
            initialState: EdgeNestedProtocolState(),
            reducer: { state, action in
                if case .setLabel(let label) = action {
                    state.tag = EdgeNestedProtocolState.ConcreteTag(label: label)
                }
                return nil
            }
        )
        defer { protocolStore.cancelEffects() }
        protocolStore.send(.setLabel("v1"))
        #expect(protocolStore.tag?.label == "v1")

        let externalStore = Store<EdgeTarget, EdgeTargetAction>(
            initialState: EdgeTarget(),
            reducer: { state, action in
                if case .setActive = action {
                    state.sibling = .active
                }
                return nil
            }
        )
        defer { externalStore.cancelEffects() }
        externalStore.send(.setActive)
        #expect(externalStore.sibling == .active)

        let backtickStore = Store<EdgeBacktickSiblingState, EdgeBacktickAction>(
            initialState: EdgeBacktickSiblingState(),
            reducer: { state, action in
                if case .bump = action {
                    state.`default` += 1
                    state._default += 2
                }
                return nil
            }
        )
        defer { backtickStore.cancelEffects() }
        backtickStore.send(.bump)
        #expect(backtickStore.`default` == 1)
        #expect(backtickStore._default == 3)
    }

    @Test("Inlined SwiduxObservable conformance compiles and restores under @MainActor default isolation")
    func inlinedSwiduxObservableConformanceCompiles() {
        var current = ManualInlinedState(count: 5)
        let snapshot = ManualInlinedState(count: 2)
        ManualInlinedState.applyRestore(from: snapshot, to: &current)
        #expect(current.count == 2)
    }
}

private nonisolated struct ManualInlinedState: Equatable, Sendable {
    var count: Int = 0
}

@Observable
@MainActor
private final class ManualInlinedStateObserver: Sendable {
    fileprivate(set) var count: Int

    fileprivate init(_ count: @autoclosure () -> Int) {
        self.count = count()
    }
}

extension ManualInlinedState: SwiduxObservable {
    fileprivate typealias Observer = ManualInlinedStateObserver

    @MainActor
    fileprivate static func makeObserver(from state: Self) -> ManualInlinedStateObserver {
        self.Observer(state.count)
    }

    @MainActor
    fileprivate static func apply(_ snapshot: Self, to observer: ManualInlinedStateObserver) {
        observer.count = snapshot.count
    }

    fileprivate nonisolated static func applyRestore(from snapshot: Self, to current: inout Self) {
        guard self.restoresOnUndo else { return }
        current = self.init(swiduxRestoring: current, from: snapshot)
    }

    private nonisolated init(swiduxRestoring current: Self, from snapshot: Self) {
        self.count = _SwiduxRestore.restored(current.count, from: snapshot.count)
    }
}

@Swidux
private nonisolated struct EdgeNestedProtocolState: Equatable, Sendable {
    protocol Tag: Sendable {
        var label: String { get }
    }

    struct ConcreteTag: Tag {
        var label: String
    }

    var tag: (any Tag)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tag?.label == rhs.tag?.label
    }
}

private nonisolated enum EdgeProtocolAction: Sendable {
    case setLabel(String)
}

private enum ExternalSiblingNamespace {
    enum EdgeTarget {
        nonisolated enum State: Equatable, Sendable {
            case idle
            case active
        }
    }
}

@Swidux
private nonisolated struct EdgeTarget: Equatable, Sendable {
    private enum State: Equatable, Sendable {
        case unused
    }

    var sibling: ExternalSiblingNamespace.EdgeTarget.State = .idle
}

private nonisolated enum EdgeTargetAction: Sendable {
    case setActive
}

@Swidux
private nonisolated struct EdgeBacktickSiblingState: Equatable, Sendable {
    var `default`: Int = 0
    // swift-format-ignore: NoLeadingUnderscores
    var _default: Int = 1
}

private nonisolated enum EdgeBacktickAction: Sendable {
    case bump
}
