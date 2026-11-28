//
//  AnalyticsPlugin.swift
//  SwiduxAnalytics
//

import Foundation
import Swidux

/// A Swidux plugin that observes the dispatch cycle and forwards events
/// to a provider-agnostic ``AnalyticsService``.
///
/// Two surfaces:
///
/// - **Mapper** (passive): a `(State, Action) -> [AnalyticsEvent]` closure run
///   in `afterReduce` for every non-analytics action. Apps declare it once.
/// - **`AnalyticsAction`** (explicit): screen views, identify/alias/reset,
///   ad-hoc tracks, opt-out toggling.
///
/// Plus auto-identify via an optional ``AnalyticsIdentity``: the plugin
/// re-evaluates `userID` and `userProperties` each non-analytics dispatch
/// and fires `service.identify` whenever either side changes;
/// `service.reset` fires on `userID → nil`. An explicit
/// ``AnalyticsAction/identify(userID:properties:)`` naming a different user
/// than the identity overrides it until the identity's `userID` changes.
///
/// ## Queueing
///
/// Dispatch never waits for the service. Each service call joins a queue that
/// one worker task drains off the main actor, one call at a time, in dispatch
/// order; ``flush()`` waits for the queue. At most 1,000 `track` calls
/// (explicit, screen-view, and mapped) wait at once — past that the oldest
/// queued track is dropped, and nothing reports the drop. `identify`, `alias`
/// and `reset` are never dropped.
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
/// AnalyticsPlugin(
///     state: \.analytics,
///     action: AppAction.analytics,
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
public final class AnalyticsPlugin<RootState, RootAction>: SwiduxPlugin {
    /// Root state type of the host app.
    public typealias State = RootState
    /// Root action type of the host app.
    public typealias Action = RootAction

    private let stateKeyPath: WritableKeyPath<RootState, AnalyticsState>
    private let extractAction: @Sendable (RootAction) -> AnalyticsAction?
    private let service: any AnalyticsService
    private let mapper: AnalyticsMapper<RootState, RootAction>
    private let identity: AnalyticsIdentity<RootState>?
    private let onConsentChange: (@Sendable (Bool) async -> Void)?

    /// Service calls waiting for the worker, in dispatch order.
    private var pending = ServiceCallQueue()
    /// `true` while a worker task is draining ``pending``.
    private var isDraining = false
    /// Opt-out hooks not yet finished.
    private var consentInflight = 0
    /// Tail of the withdrawal-hook FIFO while any opt-out hook is in flight.
    /// Withdrawals run outside ``pending`` so a stalled service call cannot
    /// defer them; the worker waits for the tail before it takes the next
    /// call.
    private var lastConsentTask: Task<Void, Never>?
    /// The opt-in hook the worker is running, if any. A withdrawal waits for
    /// it so the SDK sees the two in dispatch order.
    private var runningGrant: Task<Void, Never>?
    /// Continuations parked in ``flush()`` waiting for the worker and consent
    /// hooks to go idle, keyed so a timed-out or cancelled waiter can be
    /// resumed individually.
    private var flushWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Active timeout sleep tasks keyed by waiter ID so early completion or
    /// cancellation cancels the timer instead of leaking a sleeping task.
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    /// The derived user ID in effect when an explicit `.identify` named a
    /// different user, wrapped so a derived `nil` is distinguishable from no
    /// override. Auto-identify defers to the explicit identity until the
    /// derived ID moves off this value.
    private var explicitIdentityPin: String??

    /// Number of service calls waiting for the worker.
    var queuedCallCount: Int { pending.count }

    /// Creates an analytics plugin wired into the host app.
    ///
    /// - Parameters:
    ///   - state: WritableKeyPath into the root state where the plugin's
    ///     ``AnalyticsState`` slice lives.
    ///   - extractAction: Unwraps an ``AnalyticsAction`` from the host's root
    ///     action when present, returning `nil` for unrelated actions.
    ///   - service: Backend implementation conforming to ``AnalyticsService``.
    ///   - mapper: Optional declarative `(state, action) -> [AnalyticsEvent]`
    ///     run in `afterReduce` for every non-analytics action.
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
        extractAction: @escaping @Sendable (RootAction) -> AnalyticsAction?,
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

    /// Creates an analytics plugin wired into the host app, preserving the
    /// legacy `action:` parameter for source compatibility.
    ///
    /// - Parameters:
    ///   - state: WritableKeyPath into the root state where the plugin's
    ///     ``AnalyticsState`` slice lives.
    ///   - toRootAction: Lifts an ``AnalyticsAction`` into the host's root
    ///     action enum (e.g. `AppAction.analytics`). The plugin sends no
    ///     actions, so the closure is not used; prefer
    ///     ``init(state:extractAction:service:mapper:identity:onConsentChange:)``
    ///     for new call sites.
    ///   - extractAction: Unwraps an ``AnalyticsAction`` from the host's root
    ///     action when present, returning `nil` for unrelated actions.
    ///   - service: Backend implementation conforming to ``AnalyticsService``.
    ///   - mapper: Optional declarative `(state, action) -> [AnalyticsEvent]`
    ///     run in `afterReduce` for every non-analytics action.
    ///   - identity: Optional identity source. When present, the plugin
    ///     auto-fires `service.identify` / `service.reset` whenever the
    ///     userID transitions across dispatches.
    ///   - onConsentChange: Optional hook invoked on every `.setOptedOut`
    ///     dispatch with the new opted-out value. See
    ///     ``AnalyticsAction/setOptedOut(_:)``.
    public convenience init(
        state: WritableKeyPath<RootState, AnalyticsState>,
        action toRootAction: @escaping @Sendable (AnalyticsAction) -> RootAction,
        extractAction: @escaping @Sendable (RootAction) -> AnalyticsAction?,
        service: any AnalyticsService,
        mapper: AnalyticsMapper<RootState, RootAction> = .none,
        identity: AnalyticsIdentity<RootState>? = nil,
        onConsentChange: (@Sendable (Bool) async -> Void)? = nil
    ) {
        self.init(
            state: state,
            extractAction: extractAction,
            service: service,
            mapper: mapper,
            identity: identity,
            onConsentChange: onConsentChange
        )
    }

    // MARK: - Reduce (explicit AnalyticsAction handling)

    /// Routes ``AnalyticsAction`` cases and queues their service calls.
    /// Always returns `nil`: the calls run on the plugin's worker, and
    /// ``flush()`` is the way to wait for them. Non-analytics actions are
    /// left to `afterReduce` (mapper and auto-identify).
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        guard let local = extractAction(action) else { return nil }
        pinExplicitIdentity(state: state, action: local)
        switch local {
        case .track, .screenView:
            runAutoIdentify(state: &state)
        default:
            break
        }
        reduceLocal(state: &state[keyPath: stateKeyPath], action: local)
        return nil
    }

    /// Records an explicit `.identify` that disagrees with the configured
    /// identity, so auto-identify doesn't reset or re-identify over it on the
    /// next dispatch just because state hasn't caught up. `.reset` and opting
    /// out end the override.
    private func pinExplicitIdentity(state: RootState, action: AnalyticsAction) {
        switch action {
        case .identify(let userID, _):
            guard let identity, !state[keyPath: stateKeyPath].isOptedOut else { return }
            let derived = identity.userID(state)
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
            state.currentScreen = name
            guard !state.isOptedOut else { return }
            var properties = extraProperties
            properties["screen_name"] = .string(name)
            enqueueTrack(AnalyticsEvent("screen_view", properties))

        case .identify(let userID, let properties):
            // Record only when the identify actually reaches the service —
            // recording while opted out would make a later opt-in compare
            // equal and silently skip ever identifying the user.
            guard !state.isOptedOut else { return }
            state.recordIdentified(userID: userID, properties: properties)
            enqueue(.identity) { await service.identify(userID: userID, properties: properties) }

        case .alias(let newID, let previousID):
            guard !state.isOptedOut else { return }
            enqueue(.identity) { await service.alias(newID: newID, previousID: previousID) }

        case .reset:
            state.clearIdentified()
            enqueue(.reset) { await service.reset() }

        case .setOptedOut(let optedOut):
            state.isOptedOut = optedOut
            if optedOut {
                state.clearIdentified()
                pending.removeAll { !$0.kind.survivesOptOut }
            }
            guard let onConsentChange else {
                if optedOut { enqueue(.reset) { await service.reset() } }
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

    // MARK: - AfterReduce (passive mapper + auto-identify)

    /// Runs auto-identify and the mapper for every non-analytics action.
    /// Skipped entirely when the action is an ``AnalyticsAction`` (those are
    /// handled by `reduce`) or when the user is opted out.
    public func afterReduce(state: inout RootState, action: RootAction) {
        if extractAction(action) != nil { return }
        runAutoIdentify(state: &state)
        runMapper(state: state, action: action)
    }

    private func runAutoIdentify(state: inout RootState) {
        guard let identity else { return }
        let analyticsState = state[keyPath: stateKeyPath]
        guard !analyticsState.isOptedOut else { return }

        let service = self.service
        let derivedUserID = identity.userID(state)

        if let pinned = explicitIdentityPin {
            guard derivedUserID != pinned else { return }
            explicitIdentityPin = nil
        }

        guard let userID = derivedUserID else {
            guard analyticsState.lastIdentifiedUserID != nil else { return }
            state[keyPath: stateKeyPath].clearIdentified()
            enqueue(.reset) { await service.reset() }
            return
        }

        let nextProperties = identity.userProperties(state)
        guard
            userID != analyticsState.lastIdentifiedUserID
                || nextProperties != analyticsState.lastIdentifiedProperties
        else { return }

        state[keyPath: stateKeyPath].recordIdentified(userID: userID, properties: nextProperties)
        enqueue(.identity) { await service.identify(userID: userID, properties: nextProperties) }
    }

    private func runMapper(state: RootState, action: RootAction) {
        let analyticsState = state[keyPath: stateKeyPath]
        guard !analyticsState.isOptedOut else { return }

        let events = mapper.map(state, action)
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
        await drainInflight(timeout: nil)
        guard !Task.isCancelled else { return }
        await service.flush()
    }

    /// As ``flush()``, but gives up once `timeout` elapses. Queued service calls
    /// still in flight when it fires continue in the background; the wait and
    /// trailing `service.flush()` stop blocking the caller. Recommended for
    /// `applicationWillTerminate`, where an unbounded wait risks the watchdog.
    ///
    /// - Parameter timeout: Total time budget across the in-flight drain and
    ///   the service's own `flush()`.
    public func flush(timeout: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        await drainInflight(timeout: timeout)
        let remaining = clock.now.duration(to: deadline)
        guard remaining > .zero, !Task.isCancelled else { return }
        let service = self.service
        await Self.race(timeout: remaining) { await service.flush() }
    }

    // MARK: - Helpers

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

    /// Queues a service call and makes sure a worker is draining.
    private func enqueue(_ kind: ServiceCallKind, _ work: @escaping @Sendable () async -> Void) {
        pending.append(QueuedServiceCall(kind: kind, work: work))
        startWorkerIfIdle()
    }

    /// Runs queued calls one at a time, in queue order, off the main actor.
    /// The worker retires as soon as the queue is empty; the next enqueue
    /// starts a fresh one.
    private func startWorkerIfIdle() {
        guard !isDraining else { return }
        isDraining = true
        Task { @concurrent in
            while true {
                switch await self.nextStep() {
                case .wait(let hook):
                    await hook.value
                case .run(let call):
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
    /// opt-out hook is in flight, so every withdrawal dispatched before it has
    /// run and an opt-out's purge has seen it. An opt-in hook runs as a task
    /// the worker waits on, so a withdrawal can wait on it too. On an empty
    /// queue the worker retires and flush waiters may resume.
    private func nextStep() -> WorkerStep {
        runningGrant = nil
        if !pending.isEmpty, let hook = lastConsentTask {
            return .wait(hook)
        }
        if let call = pending.popFirst() {
            guard call.kind == .consentGrant else { return .run(call) }
            let grant = Task { @concurrent in await call.work() }
            runningGrant = grant
            return .wait(grant)
        }
        isDraining = false
        resumeFlushWaitersIfIdle()
        return .retire
    }

    /// Runs an opt-out hook ahead of queued service calls, after every
    /// earlier withdrawal and any opt-in hook the worker is running.
    private func enqueueWithdrawal(_ hook: @escaping @Sendable (Bool) async -> Void) {
        consentInflight += 1
        let previous = lastConsentTask
        let grant = runningGrant
        lastConsentTask = Task { @concurrent in
            await previous?.value
            await grant?.value
            await hook(true)
            await self.consentCompleted()
        }
    }

    private func consentCompleted() {
        consentInflight -= 1
        guard consentInflight == 0 else { return }
        lastConsentTask = nil
        resumeFlushWaitersIfIdle()
    }

    private var isIdle: Bool { !isDraining && consentInflight == 0 }

    private func resumeFlushWaitersIfIdle() {
        guard isIdle else { return }
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        let waiters = flushWaiters
        flushWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume()
        }
    }

    /// Parks until the worker and consent hooks are idle, `timeout` elapses,
    /// or the calling task is cancelled. Removal from `flushWaiters` is the
    /// claim ticket — MainActor serialization makes drain, timeout, and
    /// cancellation resume a waiter exactly once.
    private func drainInflight(timeout: Duration?) async {
        guard !isIdle, !Task.isCancelled else { return }
        if let timeout, timeout <= .zero { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, !isIdle else {
                    continuation.resume()
                    return
                }
                flushWaiters[id] = continuation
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
    }

    private func resumeWaiter(_ id: UUID) {
        timeoutTasks.removeValue(forKey: id)?.cancel()
        guard let waiter = flushWaiters.removeValue(forKey: id) else { return }
        waiter.resume()
    }

    /// Awaits `work` or `timeout`, whichever finishes first, cancelling both
    /// helper tasks and closing the signal stream before returning.
    private static func race(
        timeout: Duration,
        _ work: @escaping @Sendable () async -> Void
    ) async {
        let (winner, finishLine) = AsyncStream<Void>.makeStream()
        let workTask = Task { @concurrent in
            await work()
            finishLine.yield()
        }
        let timerTask = Task { @concurrent in
            try await Task.sleep(for: timeout)
            finishLine.yield()
        }
        defer {
            workTask.cancel()
            timerTask.cancel()
            finishLine.finish()
        }
        var signals = winner.makeAsyncIterator()
        _ = await signals.next()
    }
}

// MARK: - Service-call queue

/// What a queued call does, which decides how the queue treats it.
enum ServiceCallKind: Sendable {
    /// `service.track`: carries an event payload and arrives in volume, so it
    /// is the only kind the queue's cap drops.
    case track
    /// `service.identify` or `service.alias`.
    case identity
    /// `service.reset`: the one call that still runs after opting out.
    case reset
    /// The `onConsentChange(false)` opt-in hook. It runs in queue order so an
    /// opt-out's `reset` still queued ahead of it reaches the SDK first, and a
    /// later opt-out removes it while it waits.
    case consentGrant

    var isDroppable: Bool { self == .track }
    var survivesOptOut: Bool { self == .reset }
}

/// A service call waiting for the plugin's worker.
struct QueuedServiceCall: Sendable {
    let kind: ServiceCallKind
    let work: @Sendable () async -> Void
}

/// FIFO of service calls with a cap on how many droppable ones wait.
struct ServiceCallQueue {
    /// Most `track` calls that wait at once. Appending one past this drops
    /// the oldest queued `track`.
    static let droppableCapacity = 1_000

    private var storage: [QueuedServiceCall?] = []
    private var head = 0
    private var liveCount = 0
    private var droppableSearchStart = 0
    private(set) var droppableCount = 0

    var count: Int { liveCount }
    var isEmpty: Bool { liveCount == 0 }

    /// Appends `call`, first dropping the oldest queued droppable call when
    /// `call` is droppable and ``droppableCapacity`` of them already wait.
    mutating func append(_ call: QueuedServiceCall) {
        if call.kind.isDroppable {
            if droppableCount >= Self.droppableCapacity {
                dropOldestDroppable()
            }
            droppableCount += 1
        }
        storage.append(call)
        liveCount += 1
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
                }
                droppableSearchStart = max(droppableSearchStart, head)
                compactIfNeeded()
                return call
            }
        }
        storage.removeAll()
        head = 0
        droppableSearchStart = 0
        return nil
    }

    mutating func removeAll(where shouldRemove: (QueuedServiceCall) -> Bool) {
        var compacted: [QueuedServiceCall?] = []
        var nextDroppableCount = 0
        for case .some(let call) in storage[head...] where !shouldRemove(call) {
            compacted.append(call)
            if call.kind.isDroppable {
                nextDroppableCount += 1
            }
        }
        storage = compacted
        head = 0
        droppableSearchStart = 0
        liveCount = compacted.count
        droppableCount = nextDroppableCount
    }

    private mutating func dropOldestDroppable() {
        var index = max(head, droppableSearchStart)
        while index < storage.count {
            guard let call = storage[index], call.kind.isDroppable else {
                index += 1
                continue
            }
            storage[index] = nil
            liveCount -= 1
            droppableCount -= 1
            droppableSearchStart = index + 1
            if index == head {
                head += 1
                while head < storage.count, storage[head] == nil {
                    head += 1
                }
                droppableSearchStart = max(droppableSearchStart, head)
            }
            compactIfNeeded()
            return
        }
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
    }
}
