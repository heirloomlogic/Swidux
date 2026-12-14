//
//  AnalyticsPlugin.swift
//  SwiduxAnalytics
//

import Foundation
public import Swidux

/// A Swidux plugin that observes the dispatch cycle and forwards events
/// to a provider-agnostic ``AnalyticsService``.
///
/// Two surfaces:
///
/// - **Mapper** (passive): a `(State, Action) -> [AnalyticsEvent]` (or
///   `(State, State, Action) -> [AnalyticsEvent]`) closure run in `didReduce`
///   for every non-analytics action. Apps declare it once.
/// - **`AnalyticsAction`** (explicit): screen views, identify/alias/reset,
///   ad-hoc tracks, opt-out toggling.
///
/// Plus auto-identify via an optional ``AnalyticsIdentity``: the plugin
/// re-evaluates `userID` and `userProperties` on non-analytics dispatches,
/// before explicit `.track` / `.screenView` / `.screenEntered` actions, and
/// after `.setOptedOut(false)`, firing `service.identify` whenever either side
/// changes and `service.reset` on `userID → nil`. An explicit
/// ``AnalyticsAction/identify(userID:properties:)`` naming a different user
/// than the identity overrides it until the identity's `userID` changes.
///
/// ## Queueing
///
/// Dispatch never waits for the service. Each service call joins a queue that
/// one worker task drains off the main actor, one call at a time, in dispatch
/// order; ``flush()`` waits for the calls and consent hooks queued when it
/// was called. At most 1,000 `track` calls (explicit, screen-view, and mapped)
/// wait at once, and at most 1,000 `identify`/`alias` calls wait at once — past
/// either cap the oldest queued call of that kind is dropped, and nothing
/// reports the drop. `reset` is never dropped.
///
/// ## Consent
///
/// Opting out gates events *plugin-side* — every dispatch path returns early,
/// so nothing reaches the service — and removes every call still in the queue
/// that needs consent (track, screen view, identify, alias) as the action
/// reduces, releasing their payloads at once. A queued `reset` stays. A call
/// already taken off the queue, running or about to run, is not removed and
/// may still reach the service after the opt-out.
///
/// That alone does not engage a vendor SDK's own consent switch, which matters
/// when the SDK tracks automatic events or still holds a queue of its own.
/// Supply `onConsentChange` to bridge the two:
///
/// ```swift
/// AnalyticsPlugin<AppState, AppAction>(
///     state: \.analytics,
///     extractAction: { if case .analytics(let a) = $0 { a } else { nil } },
///     service: mixpanel,
///     onConsentChange: { optedOut in
///         if optedOut {
///             await mixpanel.optOutTracking()
///         } else {
///             await mixpanel.optInTracking()
///         }
///     }
/// )
/// ```
///
/// Seed ``AnalyticsState/isOptedOut`` from the app's persisted consent before
/// creating the store, then dispatch that value once at launch. This applies
/// the same initial value to a vendor SDK that has its own consent state.
///
/// ``AnalyticsService`` stays at five members: consent APIs vary too much
/// between vendors to abstract, and only the app knows which it is using.
@MainActor
public final class AnalyticsPlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    /// Root state type of the host app.
    public typealias State = RootState
    /// Root action type of the host app.
    public typealias Action = RootAction

    private let stateKeyPath: WritableKeyPath<RootState, AnalyticsState>
    private let extractAction: @MainActor (RootAction) -> AnalyticsAction?
    private let service: any AnalyticsService
    private let mapper: AnalyticsMapper<RootState, RootAction>
    private let identity: AnalyticsIdentity<RootState>?
    private let onConsentChange: (@Sendable (Bool) async -> Void)?

    /// Service calls waiting for the worker, in dispatch order.
    private var pending = ServiceCallQueue()
    /// `true` while a worker task is draining ``pending``.
    private var isDraining = false
    /// Active worker task draining ``pending``.
    private var workerTask: Task<Void, Never>?
    /// Previous worker still unwinding an already-started service call after
    /// ``cancel()`` so a replacement worker never runs concurrently against
    /// `service`.
    private var retiringWorker: (id: UInt64, task: Task<Void, Never>)?
    private var retiringWorkerSeq: UInt64 = 0
    /// Opt-out hooks not yet finished.
    private var consentInflight = 0
    /// Tail of the withdrawal-hook FIFO while any opt-out hook is in flight.
    /// Withdrawals run outside ``pending`` so a stalled service call cannot
    /// defer them; the worker waits for the tail before it takes the next
    /// call.
    private var lastConsentTask: Task<Void, Never>?
    /// The opt-in hook currently running, if any. Kept until completion even if
    /// ``cancel()`` cancels it so subsequent opt-out hooks and workers still
    /// observe it in dispatch order.
    private var runningGrant: (id: UInt64, seq: UInt64, task: Task<Void, Never>)?
    private var grantSeq: UInt64 = 0
    /// In-flight `service.reset()` task isolated from `workerTask?.cancel()` so
    /// an active opt-out reset cannot abort mid-flight.
    private var runningReset: (id: UInt64, seq: UInt64, task: Task<Void, Never>)?
    private var resetSeq: UInt64 = 0
    /// Monotonic sequence numbers for queued calls and consent hooks so
    /// ``flush()`` waits only for work queued when it began.
    private struct ActiveScreen {
        let id: UUID
        var name: String
    }

    private enum ExtractionCacheStage {
        case idle
        case willReduce
        case reduce
        case afterReduce
    }

    private static var maxScreenStackDepth: Int { 64 }

    private var enqueuedCallSeq: UInt64 = 0
    private var runningCallSeq: UInt64?
    private var enqueuedConsentSeq: UInt64 = 0
    private var completedConsentSeq: UInt64 = 0
    /// Sequence number of the latest ``AnalyticsService/identify(userID:properties:)``
    /// call queued or in flight that has not yet completed. If ``cancel()``
    /// interrupts it, auto-identify resynchronizes on the next dispatch.
    private var unconfirmedIdentifySeq: UInt64?
    /// True after ``cancel()`` or queue overflow interrupts an unconfirmed
    /// `identify`, forcing the next auto-identify pass to re-emit even if
    /// state already matches.
    private var needsIdentityResync = false
    /// Screen presentation stack populated by `.screenEntered` / `.screenExited`
    /// so dismissing a modal sheet restores the previous screen.
    private var screenStack: [ActiveScreen] = []
    /// Baseline screen set by `.screenView` or seeded from initial state when
    /// `.screenEntered` / `.screenExited` first runs.
    private var unstackedScreen: String?
    private var didSeedUnstackedScreen = false
    /// `true` when `.screenView` landed more recently than the active `.screenEntered`
    /// top screen, preventing an older stacked exit from clobbering it.
    private var hasMoreRecentUnstackedScreen = false
    /// Cached result of `extractAction(action)` captured once in `willReduce`
    /// and validated by dispatch stage so `reduce`/`afterReduce`/`didReduce`
    /// never reuse a stale entry when `willReduce` is invoked standalone.
    private var cachedExtractedAction: AnalyticsAction??
    private var extractionCacheStage: ExtractionCacheStage = .idle
    /// Last synced `AnalyticsIdentity.observing` generation and user ID.
    private var syncedProjectionGeneration: UInt64?
    private var syncedProjectionUserID: String?
    /// Incremented by ``cancel()`` so retired worker tasks cannot mutate
    /// post-cancel state.
    private var generation: UInt64 = 0
    /// Continuations parked in ``flush()`` waiting for their barrier
    /// sequence numbers, keyed so a timed-out or cancelled waiter can be
    /// resumed individually.
    private var flushWaiters: [UUID: FlushWaiter] = [:]
    /// Active timeout sleep tasks keyed by waiter ID so early completion or
    /// cancellation cancels the timer instead of leaking a sleeping task.
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    /// In-flight `service.flush()` helper tasks and their completion streams,
    /// tracked so ``cancel()`` can abort an already-running trailing flush.
    private var serviceFlushTasks: [UUID: Task<Void, Never>] = [:]
    private var serviceFlushFinishers: [UUID: AsyncStream<Bool>.Continuation] = [:]
    /// The derived user ID in effect when an explicit `.identify` named a
    /// different user, wrapped so a derived `nil` is distinguishable from no
    /// override. Auto-identify defers to the explicit identity until the
    /// derived ID moves off this value.
    private var explicitIdentityPin: String??

    private static var maxFlushTimeout: Duration { .seconds(31_536_000) }

    /// Number of service calls waiting for the worker.
    var queuedCallCount: Int { pending.count }
    /// Number of callers currently parked waiting in ``flush()`` or ``flush(timeout:)``.
    var parkedFlushWaiterCount: Int { flushWaiters.count }

    /// Creates an analytics plugin wired into the host app.
    ///
    /// - Parameters:
    ///   - state: WritableKeyPath into the root state where the plugin's
    ///     ``AnalyticsState`` slice lives.
    ///   - extractAction: Unwraps an ``AnalyticsAction`` from the host's root
    ///     action when present, returning `nil` for unrelated actions.
    ///   - service: Backend implementation conforming to ``AnalyticsService``.
    ///   - mapper: Optional declarative mapper run in `didReduce` for every
    ///     non-analytics action.
    ///   - identity: Optional identity source. When present, the plugin
    ///     auto-fires `service.identify` / `service.reset` whenever the
    ///     userID transitions across dispatches.
    ///   - onConsentChange: Optional hook invoked on every `.setOptedOut`
    ///     dispatch with the new opted-out value, so a vendor SDK's own
    ///     consent API engages alongside the plugin's gate. Dispatching the
    ///     value the state already holds calls it again — vendor consent
    ///     APIs are idempotent. See ``AnalyticsAction/setOptedOut(_:)``.
    public init(
        state: WritableKeyPath<RootState, AnalyticsState>,
        extractAction: @escaping @MainActor (RootAction) -> AnalyticsAction?,
        service: any AnalyticsService,
        mapper: AnalyticsMapper<RootState, RootAction> = .none,
        identity: AnalyticsIdentity<RootState>? = nil,
        onConsentChange: (@Sendable (Bool) async -> Void)? = nil
    ) {
        self.stateKeyPath = state
        self.extractAction = extractAction
        self.service = service
        self.mapper = mapper
        self.identity = identity
        self.onConsentChange = onConsentChange
    }

    // MARK: - WillReduce & Reduce (explicit AnalyticsAction handling)

    /// Caches `extractAction(action)` once per `Store` dispatch cycle so
    /// `reduce`, `afterReduce`, and `didReduce` do not re-evaluate it.
    public func willReduce(state: RootState, action: RootAction) {
        cachedExtractedAction = .some(extractAction(action))
        extractionCacheStage = .willReduce
    }

    /// Routes ``AnalyticsAction`` cases (including pre-event auto-identify before
    /// `.track`, `.screenView`, `.screenEntered`, and post-opt-in auto-identify
    /// after `.setOptedOut(false)`) and queues their service calls. Always
    /// returns `nil`: the calls run on the plugin's worker, and ``flush()`` is
    /// the way to wait for them. Non-analytics actions are handled by
    /// `afterReduce` (auto-identify) and `didReduce` (mapper).
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        let cached: AnalyticsAction??
        if extractionCacheStage == .willReduce {
            cached = cachedExtractedAction
            extractionCacheStage = .reduce
        } else {
            cached = nil
            cachedExtractedAction = nil
            extractionCacheStage = .idle
        }
        guard let local = cached ?? extractAction(action) else { return nil }
        pinExplicitIdentity(state: state, action: local)
        switch local {
        case .track, .screenView, .screenEntered:
            runAutoIdentify(state: &state)
        default:
            break
        }
        reduceLocal(state: &state[keyPath: stateKeyPath], action: local)
        if case .setOptedOut(false) = local {
            runAutoIdentify(state: &state)
        }
        return nil
    }

    /// Records an explicit `.identify` that disagrees with the configured
    /// identity, so auto-identify doesn't reset or re-identify over it on the
    /// next dispatch just because state hasn't caught up. `.reset` and opting
    /// out end the override.
    private func pinExplicitIdentity(state: RootState, action: AnalyticsAction) {
        switch action {
        case .identify(let userID, _):
            guard
                let identity,
                !state[keyPath: stateKeyPath].isOptedOut,
                Self.normalizedUserID(userID) != nil
            else { return }
            let derived = Self.normalizedUserID(identity.userID(state))
            explicitIdentityPin = derived == userID ? nil : .some(derived)
        case .reset, .setOptedOut(true):
            explicitIdentityPin = nil
        default:
            break
        }
    }

    private func reduceLocal(state: inout AnalyticsState, action: AnalyticsAction) {
        let service = self.service
        switch action {
        case .track(let event):
            guard !state.isOptedOut else { return }
            enqueueTrack(enrich(event, currentScreen: state.currentScreen))

        case .screenView(let name, let extraProperties):
            didSeedUnstackedScreen = true
            unstackedScreen = name
            hasMoreRecentUnstackedScreen = true
            state.currentScreen = name
            guard !state.isOptedOut else { return }
            var properties = extraProperties
            properties["screen"] = .string(name)
            enqueueTrack(AnalyticsEvent("screen_view", properties))

        case .screenEntered(let id, let name, let extraProperties):
            if !didSeedUnstackedScreen {
                didSeedUnstackedScreen = true
                unstackedScreen = state.currentScreen
            }
            let isTopmost: Bool
            if let existingIndex = screenStack.lastIndex(where: { $0.id == id }) {
                screenStack[existingIndex].name = name
                isTopmost = existingIndex == screenStack.count - 1
            } else {
                if screenStack.count >= Self.maxScreenStackDepth {
                    screenStack.removeFirst(screenStack.count - Self.maxScreenStackDepth + 1)
                }
                screenStack.append(ActiveScreen(id: id, name: name))
                isTopmost = true
            }
            guard isTopmost else { return }
            hasMoreRecentUnstackedScreen = false
            state.currentScreen = name
            guard !state.isOptedOut else { return }
            var properties = extraProperties
            properties["screen"] = .string(name)
            enqueueTrack(AnalyticsEvent("screen_view", properties))

        case .screenExited(let id):
            if !didSeedUnstackedScreen {
                didSeedUnstackedScreen = true
                unstackedScreen = state.currentScreen
            }
            guard let index = screenStack.lastIndex(where: { $0.id == id }) else { return }
            let wasTopmost = index == screenStack.count - 1
            screenStack.remove(at: index)
            if wasTopmost && !hasMoreRecentUnstackedScreen {
                state.currentScreen = screenStack.last?.name ?? unstackedScreen
            }

        case .identify(let userID, let properties):
            // Record only when the identify actually reaches the service —
            // recording while opted out would make a later opt-in compare
            // equal and silently skip ever identifying the user.
            guard !state.isOptedOut, Self.normalizedUserID(userID) != nil else { return }
            syncedProjectionGeneration = nil
            syncedProjectionUserID = nil
            state.recordIdentified(userID: userID, properties: properties)
            enqueueIdentify(userID: userID, properties: properties)

        case .alias(let newID, let previousID):
            guard !state.isOptedOut, Self.normalizedUserID(newID) != nil else { return }
            let normalizedPrevious = Self.normalizedUserID(previousID)
            enqueue(.identity) { await service.alias(newID: newID, previousID: normalizedPrevious) }

        case .reset:
            state.clearIdentified()
            unconfirmedIdentifySeq = nil
            needsIdentityResync = false
            syncedProjectionGeneration = nil
            syncedProjectionUserID = nil
            enqueue(.reset) { await service.reset() }

        case .setOptedOut(let optedOut):
            state.isOptedOut = optedOut
            if optedOut {
                state.clearIdentified()
                unconfirmedIdentifySeq = nil
                needsIdentityResync = false
                syncedProjectionGeneration = nil
                syncedProjectionUserID = nil
                pending.removeAll { !$0.kind.survivesOptOut }
            }
            guard let onConsentChange else {
                if optedOut {
                    enqueue(.reset) { await service.reset() }
                } else {
                    resumeSatisfiedFlushWaiters()
                }
                return
            }
            if optedOut {
                enqueueWithdrawal(onConsentChange)
                // Queued after the hook, so it waits for the SDK's own opt-out.
                enqueue(.reset) { await service.reset() }
            } else {
                // In queue order, so it follows an opt-out's reset that is
                // still waiting behind a stalled call.
                enqueue(.consentGrant) { await onConsentChange(false) }
            }
        }
    }

    // MARK: - AfterReduce (auto-identify) & DidReduce (passive mapper)

    /// Synchronizes auto-identify state for every non-analytics action.
    /// Skipped entirely when no ``AnalyticsIdentity`` is configured or when the
    /// action is an ``AnalyticsAction``.
    public func afterReduce(state: inout RootState, action: RootAction) {
        guard identity != nil else {
            if extractionCacheStage == .willReduce || extractionCacheStage == .reduce {
                extractionCacheStage = .afterReduce
            } else {
                cachedExtractedAction = nil
                extractionCacheStage = .idle
            }
            return
        }
        let cached: AnalyticsAction??
        if extractionCacheStage == .willReduce || extractionCacheStage == .reduce {
            cached = cachedExtractedAction
            extractionCacheStage = .afterReduce
        } else {
            cached = nil
            cachedExtractedAction = nil
            extractionCacheStage = .idle
        }
        let local = cached ?? extractAction(action)
        if local != nil { return }
        runAutoIdentify(state: &state)
    }

    /// Evaluates the passive mapper after reducers and `afterReduce` complete
    /// for every non-analytics action while the user is opted in.
    public func didReduce(before: RootState, after: RootState, action: RootAction) {
        let cached: AnalyticsAction?? =
            switch extractionCacheStage {
            case .willReduce, .reduce, .afterReduce:
                cachedExtractedAction
            case .idle:
                nil
            }
        cachedExtractedAction = nil
        extractionCacheStage = .idle
        guard !mapper.isNone, !after[keyPath: stateKeyPath].isOptedOut else { return }
        let local = cached ?? extractAction(action)
        if local != nil { return }
        runMapper(oldState: before, state: after, action: action)
    }

    private func runAutoIdentify(state: inout RootState) {
        guard let identity else { return }
        let analyticsState = state[keyPath: stateKeyPath]
        guard !analyticsState.isOptedOut else { return }

        let evaluation = identity.evaluate(state)
        let derivedUserID = Self.normalizedUserID(evaluation.userID)

        if let pinned = explicitIdentityPin {
            guard derivedUserID != pinned else { return }
            explicitIdentityPin = nil
            syncedProjectionGeneration = nil
            syncedProjectionUserID = nil
        }

        guard let userID = derivedUserID else {
            needsIdentityResync = false
            unconfirmedIdentifySeq = nil
            syncedProjectionGeneration = nil
            syncedProjectionUserID = nil
            guard analyticsState.lastIdentifiedUserID != nil else { return }
            let service = self.service
            state[keyPath: stateKeyPath].clearIdentified()
            enqueue(.reset) { await service.reset() }
            return
        }

        if let gen = evaluation.projectionGeneration,
            !needsIdentityResync,
            syncedProjectionGeneration == gen,
            syncedProjectionUserID == userID,
            analyticsState.lastIdentifiedUserID == userID
        {
            return
        }

        let nextProperties = evaluation.resolveProperties()
        guard
            needsIdentityResync
                || userID != analyticsState.lastIdentifiedUserID
                || nextProperties != analyticsState.lastIdentifiedProperties
        else {
            if let gen = evaluation.projectionGeneration {
                syncedProjectionGeneration = gen
                syncedProjectionUserID = userID
            }
            return
        }

        state[keyPath: stateKeyPath].recordIdentified(userID: userID, properties: nextProperties)
        enqueueIdentify(userID: userID, properties: nextProperties)
        if let gen = evaluation.projectionGeneration {
            syncedProjectionGeneration = gen
            syncedProjectionUserID = userID
        }
    }

    private func runMapper(oldState: RootState, state: RootState, action: RootAction) {
        let analyticsState = state[keyPath: stateKeyPath]
        guard !analyticsState.isOptedOut else { return }

        let events = mapper.events(oldState: oldState, newState: state, action: action)
        guard !events.isEmpty else { return }

        let currentScreen = analyticsState.currentScreen
        for event in events {
            enqueueTrack(enrich(event, currentScreen: currentScreen))
        }
    }

    // MARK: - Flush

    /// Waits until every queued service call has run and every consent hook
    /// has returned, then drains the service's own buffers via
    /// `service.flush()`.
    ///
    /// Call during app shutdown (`scenePhase == .background`,
    /// `applicationWillTerminate`) to avoid losing in-flight events.
    ///
    /// This waits without bound — a hung service holds it forever. On
    /// shutdown paths the OS watchdog is the effective limit; prefer
    /// ``flush(timeout:)`` there.
    public func flush() async {
        let startGeneration = generation
        _ = await drainInflight(timeout: nil, expectedGeneration: startGeneration)
        guard generation == startGeneration, !Task.isCancelled else { return }
        _ = await runServiceFlush(timeout: nil, expectedGeneration: startGeneration)
    }

    /// As ``flush()``, but gives up once `timeout` elapses. Queued service calls
    /// still in flight when it fires continue in the background; the wait and
    /// trailing `service.flush()` stop blocking the caller. Recommended for
    /// `applicationWillTerminate`, where an unbounded wait risks the watchdog.
    ///
    /// - Parameter timeout: Total time budget across the in-flight drain and
    ///   the service's own `flush()`.
    /// - Returns: `true` if queued work and `service.flush()` finished before
    ///   `timeout` elapsed and without cancellation; `false` otherwise.
    @discardableResult
    public func flush(timeout: Duration) async -> Bool {
        let startGeneration = generation
        let bounded = min(max(.zero, timeout), Self.maxFlushTimeout)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: bounded)
        guard await drainInflight(timeout: bounded, expectedGeneration: startGeneration) else {
            return false
        }
        let remaining = clock.now.duration(to: deadline)
        guard generation == startGeneration, remaining > .zero, !Task.isCancelled else {
            return false
        }
        return await runServiceFlush(timeout: remaining, expectedGeneration: startGeneration)
    }

    /// Cancels running worker and consent-grant tasks, drops pending droppable,
    /// identity, and opt-in consent-grant calls, aborts any trailing
    /// `service.flush()` calls, and resumes callers waiting in ``flush()`` or
    /// ``flush(timeout:)``.
    ///
    /// Privacy-preserving consent withdrawals (`onConsentChange(true)`) and
    /// queued `reset` calls survive cancellation and finish in order so an
    /// opt-out signal never drops mid-teardown.
    public func cancel() {
        generation &+= 1
        cachedExtractedAction = nil
        extractionCacheStage = .idle
        syncedProjectionGeneration = nil
        syncedProjectionUserID = nil
        if let oldWorker = workerTask {
            oldWorker.cancel()
            workerTask = nil
            let previousRetiring = retiringWorker?.task
            retiringWorkerSeq &+= 1
            let wid = retiringWorkerSeq
            let drainOld = Task { @concurrent [weak self] in
                await previousRetiring?.value
                await oldWorker.value
                await self?.retiringWorkerCompleted(id: wid)
            }
            retiringWorker = (id: wid, task: drainOld)
        }
        runningGrant?.task.cancel()
        isDraining = false
        runningCallSeq = nil
        if unconfirmedIdentifySeq != nil {
            unconfirmedIdentifySeq = nil
            needsIdentityResync = true
            explicitIdentityPin = nil
        }
        pending.removeAll { !$0.kind.survivesOptOut }
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        for task in serviceFlushTasks.values { task.cancel() }
        serviceFlushTasks.removeAll()
        for finisher in serviceFlushFinishers.values { finisher.finish() }
        serviceFlushFinishers.removeAll()
        let waiters = flushWaiters
        flushWaiters.removeAll()
        for waiter in waiters.values {
            waiter.continuation.resume()
        }
        if !pending.isEmpty {
            startWorkerIfIdle()
        }
    }

    // MARK: - Helpers

    private static func normalizedUserID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        for byte in raw.utf8 {
            if byte > 0x20 && byte < 0x7F {
                return raw
            }
            if byte >= 0x80 {
                return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
            }
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
    }

    private func enrich(_ event: AnalyticsEvent, currentScreen: String?) -> AnalyticsEvent {
        guard let currentScreen, event.properties["screen"] == nil else {
            return event
        }
        var enriched = event
        enriched.properties["screen"] = .string(currentScreen)
        return enriched
    }

    private func enqueueTrack(_ event: AnalyticsEvent) {
        let service = self.service
        enqueue(.track) { await service.track(event) }
    }

    private func enqueueIdentify(userID: String, properties: [String: AnalyticsValue]) {
        let service = self.service
        enqueuedCallSeq &+= 1
        let seq = enqueuedCallSeq
        unconfirmedIdentifySeq = seq
        needsIdentityResync = false
        enqueue(.identity, sequence: seq) { [weak self] in
            await service.identify(userID: userID, properties: properties)
            guard !Task.isCancelled else { return }
            await self?.confirmIdentify(sequence: seq)
        }
    }

    private func confirmIdentify(sequence seq: UInt64) {
        if unconfirmedIdentifySeq == seq {
            unconfirmedIdentifySeq = nil
        }
    }

    /// Queues a service call and makes sure a worker is draining.
    @discardableResult
    private func enqueue(
        _ kind: ServiceCallKind,
        sequence: UInt64? = nil,
        _ work: @escaping @Sendable () async -> Void
    ) -> UInt64 {
        let seq =
            sequence
            ?? {
                enqueuedCallSeq &+= 1
                return enqueuedCallSeq
            }()
        if let evicted = pending.append(QueuedServiceCall(kind: kind, sequence: seq, work: work)),
            evicted.sequence == unconfirmedIdentifySeq
        {
            unconfirmedIdentifySeq = nil
            needsIdentityResync = true
            explicitIdentityPin = nil
            syncedProjectionGeneration = nil
            syncedProjectionUserID = nil
        }
        resumeSatisfiedFlushWaiters()
        startWorkerIfIdle()
        return seq
    }

    /// Runs queued calls one at a time, in queue order, off the main actor.
    /// The worker retires as soon as the queue is empty; the next enqueue
    /// starts a fresh one.
    private func startWorkerIfIdle() {
        guard !isDraining else { return }
        isDraining = true
        let expectedGeneration = generation
        workerTask = Task { @concurrent in
            while !Task.isCancelled {
                switch await self.nextStep(generation: expectedGeneration) {
                case .wait(let hook):
                    await hook.value
                case .run(let call):
                    guard !Task.isCancelled else { return }
                    await call.work()
                case .retire:
                    return
                }
            }
        }
    }

    private enum WorkerStep {
        case wait(Task<Void, Never>)
        case run(QueuedServiceCall)
        case retire
    }

    /// What the worker does next. A call leaves the queue only once no
    /// opt-out hook, opt-in grant, or in-flight reset is still finishing,
    /// preserving strict dispatch ordering even across cancellation. On an empty
    /// queue the worker retires and satisfied flush waiters resume.
    private func nextStep(generation expectedGeneration: UInt64) -> WorkerStep {
        guard expectedGeneration == generation, !Task.isCancelled else { return .retire }
        runningCallSeq = nil
        if !pending.isEmpty {
            if let retiring = retiringWorker?.task {
                resumeSatisfiedFlushWaiters()
                return .wait(retiring)
            }
            if let hook = lastConsentTask {
                resumeSatisfiedFlushWaiters()
                return .wait(hook)
            }
            if let grant = runningGrant?.task {
                resumeSatisfiedFlushWaiters()
                return .wait(grant)
            }
            if let reset = runningReset?.task {
                resumeSatisfiedFlushWaiters()
                return .wait(reset)
            }
        }
        if let call = pending.popFirst() {
            if call.kind == .consentGrant {
                grantSeq &+= 1
                let gid = grantSeq
                let callSeq = call.sequence
                let grant = Task { @concurrent [weak self] in
                    if !Task.isCancelled {
                        await call.work()
                    }
                    await self?.grantCompleted(id: gid)
                }
                runningGrant = (id: gid, seq: callSeq, task: grant)
                resumeSatisfiedFlushWaiters()
                return .wait(grant)
            }
            if call.kind == .reset {
                resetSeq &+= 1
                let rid = resetSeq
                let callSeq = call.sequence
                let resetTask = Task { @concurrent [weak self] in
                    await call.work()
                    await self?.resetCompleted(id: rid)
                }
                runningReset = (id: rid, seq: callSeq, task: resetTask)
                resumeSatisfiedFlushWaiters()
                return .wait(resetTask)
            }
            runningCallSeq = call.sequence
            resumeSatisfiedFlushWaiters()
            return .run(call)
        }
        isDraining = false
        workerTask = nil
        resumeSatisfiedFlushWaiters()
        return .retire
    }

    private func retiringWorkerCompleted(id: UInt64) {
        if retiringWorker?.id == id {
            retiringWorker = nil
        }
        resumeSatisfiedFlushWaiters()
    }

    private func grantCompleted(id: UInt64) {
        if runningGrant?.id == id {
            runningGrant = nil
        }
        resumeSatisfiedFlushWaiters()
    }

    private func resetCompleted(id: UInt64) {
        if runningReset?.id == id {
            runningReset = nil
        }
        resumeSatisfiedFlushWaiters()
    }

    /// Runs an opt-out hook ahead of queued service calls, after every
    /// earlier withdrawal and any opt-in hook the worker is running.
    private func enqueueWithdrawal(_ hook: @escaping @Sendable (Bool) async -> Void) {
        consentInflight += 1
        enqueuedConsentSeq &+= 1
        let seq = enqueuedConsentSeq
        let previous = lastConsentTask
        let grant = runningGrant?.task
        let task = Task { @concurrent [weak self] in
            await previous?.value
            await grant?.value
            await hook(true)
            await self?.consentCompleted(seq: seq)
        }
        lastConsentTask = task
    }

    private func consentCompleted(seq: UInt64) {
        completedConsentSeq = max(completedConsentSeq, seq)
        consentInflight -= 1
        if consentInflight == 0 {
            lastConsentTask = nil
        }
        resumeSatisfiedFlushWaiters()
    }

    private struct FlushWaiter {
        let targetCallSeq: UInt64
        let targetConsentSeq: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private func hasSatisfied(targetCallSeq: UInt64, targetConsentSeq: UInt64) -> Bool {
        let callsSatisfied =
            (runningCallSeq.map { $0 > targetCallSeq } ?? true)
            && (runningGrant.map { $0.seq > targetCallSeq } ?? true)
            && (runningReset.map { $0.seq > targetCallSeq } ?? true)
            && (pending.firstSequence.map { $0 > targetCallSeq } ?? true)
        let consentsSatisfied = completedConsentSeq >= targetConsentSeq
        return callsSatisfied && consentsSatisfied
    }

    private func resumeSatisfiedFlushWaiters() {
        guard !flushWaiters.isEmpty else { return }
        let satisfiedIDs = flushWaiters.compactMap { id, waiter in
            hasSatisfied(targetCallSeq: waiter.targetCallSeq, targetConsentSeq: waiter.targetConsentSeq)
                ? id : nil
        }
        for id in satisfiedIDs {
            resumeWaiter(id)
        }
    }

    /// Parks until the calls and consent hooks queued when this method began
    /// have finished (even if newer calls keep arriving), `timeout` elapses,
    /// or the calling task is cancelled. Removal from `flushWaiters` is the
    /// claim ticket — MainActor serialization makes drain, timeout, and
    /// cancellation resume a waiter exactly once.
    private func drainInflight(timeout: Duration?, expectedGeneration: UInt64) async -> Bool {
        let targetCallSeq = enqueuedCallSeq
        let targetConsentSeq = enqueuedConsentSeq
        if hasSatisfied(targetCallSeq: targetCallSeq, targetConsentSeq: targetConsentSeq) {
            return !Task.isCancelled && generation == expectedGeneration
        }
        guard !Task.isCancelled, generation == expectedGeneration else { return false }
        if let timeout, timeout <= .zero { return false }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled,
                    generation == expectedGeneration,
                    !hasSatisfied(targetCallSeq: targetCallSeq, targetConsentSeq: targetConsentSeq)
                else {
                    continuation.resume()
                    return
                }
                flushWaiters[id] = FlushWaiter(
                    targetCallSeq: targetCallSeq,
                    targetConsentSeq: targetConsentSeq,
                    continuation: continuation
                )
                if let timeout {
                    timeoutTasks[id] = Task { @MainActor [weak self] in
                        do {
                            try await Task.sleep(for: timeout)
                            self?.resumeWaiter(id)
                        } catch {
                            // Cancelled when the waiter resumed early.
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeWaiter(id)
            }
        }
        return !Task.isCancelled
            && generation == expectedGeneration
            && hasSatisfied(targetCallSeq: targetCallSeq, targetConsentSeq: targetConsentSeq)
    }

    private func resumeWaiter(_ id: UUID) {
        timeoutTasks.removeValue(forKey: id)?.cancel()
        guard let waiter = flushWaiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume()
    }

    /// Awaits `service.flush()`, optionally bounded by `timeout`, while letting
    /// ``cancel()`` or caller cancellation unblock the awaiter immediately.
    private func runServiceFlush(timeout: Duration?, expectedGeneration: UInt64) async -> Bool {
        guard generation == expectedGeneration, !Task.isCancelled else { return false }
        if let timeout, timeout <= .zero { return false }
        let id = UUID()
        let (winner, finishLine) = AsyncStream<Bool>.makeStream()
        let service = self.service
        let workTask = Task { @concurrent in
            guard !Task.isCancelled else { return }
            await service.flush()
            finishLine.yield(true)
        }
        serviceFlushTasks[id] = workTask
        serviceFlushFinishers[id] = finishLine
        let timerTask: Task<Void, any Error>? = timeout.map { budget in
            Task { @concurrent in
                try await Task.sleep(for: budget)
                finishLine.yield(false)
            }
        }
        defer {
            serviceFlushTasks.removeValue(forKey: id)
            serviceFlushFinishers.removeValue(forKey: id)
            workTask.cancel()
            timerTask?.cancel()
            finishLine.finish()
        }
        let completed = await withTaskCancellationHandler {
            var signals = winner.makeAsyncIterator()
            return await signals.next()
        } onCancel: {
            workTask.cancel()
            timerTask?.cancel()
            finishLine.finish()
        }
        return completed == true && generation == expectedGeneration && !Task.isCancelled
    }
}

// MARK: - Service-call queue

/// What a queued call does, which decides how the queue treats it.
enum ServiceCallKind: Sendable {
    /// `service.track`: carries an event payload and arrives in volume, so it
    /// is capped at ``ServiceCallQueue/droppableCapacity``.
    case track
    /// `service.identify` or `service.alias`, capped at
    /// ``ServiceCallQueue/identityCapacity``.
    case identity
    /// `service.reset`: the one call that still runs after opting out, and is
    /// never dropped.
    case reset
    /// The `onConsentChange(false)` opt-in hook. It runs in queue order so an
    /// opt-out's `reset` still queued ahead of it reaches the SDK first, and a
    /// later opt-out removes it while it waits.
    case consentGrant

    var isDroppable: Bool { self == .track }
    var isIdentity: Bool { self == .identity }
    var survivesOptOut: Bool { self == .reset }
}

/// A service call waiting for the plugin's worker.
struct QueuedServiceCall: Sendable {
    let kind: ServiceCallKind
    let sequence: UInt64
    let work: @Sendable () async -> Void

    init(
        kind: ServiceCallKind,
        sequence: UInt64 = 0,
        work: @escaping @Sendable () async -> Void
    ) {
        self.kind = kind
        self.sequence = sequence
        self.work = work
    }
}

/// FIFO of service calls with independent caps on queued track and identity calls.
struct ServiceCallQueue {
    /// Most `track` calls that wait at once. Appending one past this drops
    /// the oldest queued `track`.
    static let droppableCapacity = 1_000
    /// Most `identify` / `alias` calls that wait at once. Appending one past
    /// this drops the oldest queued `identify` / `alias`.
    static let identityCapacity = 1_000

    private var storage: [QueuedServiceCall?] = []
    private var head = 0
    private var liveCount = 0
    private var droppableSearchStart = 0
    private var identitySearchStart = 0
    private(set) var droppableCount = 0
    private(set) var identityCount = 0

    var count: Int { liveCount }
    var isEmpty: Bool { liveCount == 0 }
    var firstSequence: UInt64? {
        head < storage.count ? storage[head]?.sequence : nil
    }

    /// Appends `call`, coalescing consecutive `.reset` calls and returning any
    /// oldest queued call evicted past ``droppableCapacity`` / ``identityCapacity``.
    @discardableResult
    mutating func append(_ call: QueuedServiceCall) -> QueuedServiceCall? {
        if call.kind == .reset,
            let tailIndex = lastLiveIndex(),
            let previous = storage[tailIndex],
            previous.kind == .reset
        {
            storage[tailIndex] = QueuedServiceCall(
                kind: .reset,
                sequence: previous.sequence,
                work: call.work
            )
            return nil
        }
        var evicted: QueuedServiceCall?
        if call.kind.isDroppable {
            if droppableCount >= Self.droppableCapacity {
                evicted = dropOldest(.track)
            }
            droppableCount += 1
        } else if call.kind.isIdentity {
            if identityCount >= Self.identityCapacity {
                evicted = dropOldest(.identity)
            }
            identityCount += 1
        }
        storage.append(call)
        liveCount += 1
        return evicted
    }

    mutating func popFirst() -> QueuedServiceCall? {
        while head < storage.count {
            let candidate = storage[head]
            storage[head] = nil
            head += 1
            if let call = candidate {
                liveCount -= 1
                if call.kind.isDroppable {
                    droppableCount -= 1
                } else if call.kind.isIdentity {
                    identityCount -= 1
                }
                while head < storage.count, storage[head] == nil {
                    head += 1
                }
                if head == storage.count {
                    storage.removeAll()
                    head = 0
                    droppableSearchStart = 0
                    identitySearchStart = 0
                } else {
                    droppableSearchStart = max(droppableSearchStart, head)
                    identitySearchStart = max(identitySearchStart, head)
                    compactIfNeeded()
                }
                return call
            }
        }
        storage.removeAll()
        head = 0
        droppableSearchStart = 0
        identitySearchStart = 0
        return nil
    }

    mutating func removeAll(where shouldRemove: (QueuedServiceCall) -> Bool) {
        var compacted: [QueuedServiceCall?] = []
        var nextDroppableCount = 0
        var nextIdentityCount = 0
        for case .some(let call) in storage[head...] where !shouldRemove(call) {
            if call.kind == .reset, let previous = compacted.last ?? nil, previous.kind == .reset {
                compacted[compacted.count - 1] = QueuedServiceCall(
                    kind: .reset,
                    sequence: previous.sequence,
                    work: call.work
                )
                continue
            }
            compacted.append(call)
            if call.kind.isDroppable {
                nextDroppableCount += 1
            } else if call.kind.isIdentity {
                nextIdentityCount += 1
            }
        }
        storage = compacted
        head = 0
        droppableSearchStart = 0
        identitySearchStart = 0
        liveCount = compacted.count
        droppableCount = nextDroppableCount
        identityCount = nextIdentityCount
    }

    private mutating func dropOldest(_ kind: ServiceCallKind) -> QueuedServiceCall? {
        var index = max(head, kind.isDroppable ? droppableSearchStart : identitySearchStart)
        while index < storage.count {
            guard let call = storage[index], call.kind == kind else {
                index += 1
                continue
            }
            storage[index] = nil
            liveCount -= 1
            if kind.isDroppable {
                droppableCount -= 1
                droppableSearchStart = index + 1
            } else {
                identityCount -= 1
                identitySearchStart = index + 1
            }
            if index == head {
                head += 1
                while head < storage.count, storage[head] == nil {
                    head += 1
                }
                droppableSearchStart = max(droppableSearchStart, head)
                identitySearchStart = max(identitySearchStart, head)
            }
            compactIfNeeded()
            return call
        }
        return nil
    }

    private mutating func compactIfNeeded() {
        guard storage.count > 64, storage.count > liveCount * 2 else { return }
        var compacted: [QueuedServiceCall?] = []
        compacted.reserveCapacity(liveCount)
        for case .some(let call) in storage[head...] {
            compacted.append(call)
        }
        storage = compacted
        head = 0
        droppableSearchStart = 0
        identitySearchStart = 0
    }

    private func lastLiveIndex() -> Int? {
        var index = storage.count - 1
        while index >= head {
            if storage[index] != nil {
                return index
            }
            index -= 1
        }
        return nil
    }
}
