import Foundation
import Testing

@testable import Swidux

@Suite("Effect cancellation races")
@MainActor
struct EffectCancellationRaceTests {
    @Test("Immediate cancellation reaches an effect before it registers its key")
    func immediateCancellation() async throws {
        let ran = SendableBox(false)
        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            Effect.cancellable(id: "work") { _ in ran.value = true }
        }
        store.send(.noOp)
        store.cancel(id: "work")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!ran.value)
    }

    @Test("Declared latest-wins scopes are registered in dispatch order")
    func reversedRegistrationOrder() async throws {
        let oldRan = SendableBox(false)
        let newRan = SendableBox(false)
        let store = Store<TestState, TestAction>(initialState: .init()) { _, action in
            let older: Bool
            if case .noOp = action { older = true } else { older = false }
            return Effect.cancellable(id: "search", cancelInFlight: true) { _ in
                if older { oldRan.value = true } else { newRan.value = true }
            }
        }
        // Neither task can enter its scope before these synchronous launches.
        store.send(.noOp)
        store.send(.effectAction("new"))
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!oldRan.value)
        #expect(newRan.value)
    }

    @Test("A cancelled operation cannot dispatch a stale successful result")
    func cancelledResultIsSuppressed() async throws {
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            resume.continuation.finish()
        }
        let entity = TestEntity(name: "stale")
        let store = Store<TestState, TestAction>(initialState: .init()) { state, action in
            if case .insert(let value) = action {
                state.items.append(value)
                return nil
            }
            return Effect.cancellable(id: "fetch") { send in
                started.continuation.yield()
                for await _ in resume.stream { break }
                await send(.insert(entity))
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)
        store.cancel(id: "fetch")
        resume.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(store.items.isEmpty)
    }
}

private final class CancellationReference: Hashable, @unchecked Sendable {
    static func == (lhs: CancellationReference, rhs: CancellationReference) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

extension EffectCancellationRaceTests {
    @Test("No-op cancellations do not retain IDs on unrelated raw streams")
    func noOpCancellationReleasesID() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            release.continuation.finish()
        }
        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            Effect { _ in
                started.continuation.yield()
                for await _ in release.stream { break }
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)
        weak var released: CancellationReference?
        do {
            let id = CancellationReference()
            released = id
            store.cancel(id: id)
        }
        #expect(released == nil)
        release.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
    }

    @Test("Completed cancellation scopes cannot cancel a later scope")
    func completedScopesAreRemoved() async throws {
        let playbackStarted = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer {
            playbackStarted.continuation.finish()
            release.continuation.finish()
        }
        let cancelled = SendableBox(false)
        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            Effect { send in
                let download: Effect<TestAction> = Effect.cancellable(id: "download") { _ in }
                try await download(send)
                let playback: Effect<TestAction> = Effect.cancellable(id: "playback") { _ in
                    playbackStarted.continuation.yield()
                    for await _ in release.stream { break }
                    cancelled.value = Task.isCancelled
                }
                try await playback(send)
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(playbackStarted.stream)
        store.cancel(id: "download")
        release.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!cancelled.value)
    }
}

extension EffectCancellationRaceTests {
    @Test("An outer same-key scope remains active after its nested scope ends")
    func nestedSameKeyScopeSurvives() async throws {
        let outerParked = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer {
            outerParked.continuation.finish()
            release.continuation.finish()
        }
        let cancelled = SendableBox(false)
        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            Effect.cancellable(id: "scope") { send in
                let nested: Effect<TestAction> = Effect.cancellable(id: "scope") { _ in }
                try await nested(send)
                outerParked.continuation.yield()
                for await _ in release.stream { break }
                cancelled.value = Task.isCancelled
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(outerParked.stream)
        store.cancel(id: "scope")
        release.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(cancelled.value)
    }

    @Test("Mapping an effect preserves declared cancellation")
    func mappedMetadataIsPreserved() async throws {
        let ran = SendableBox(false)
        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            let effect: Effect<String> = Effect.cancellable(id: "mapped") { _ in ran.value = true }
            return effect.map { .effectAction($0) }
        }
        store.send(.noOp)
        store.cancel(id: "mapped")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!ran.value)
    }

    @Test("Cancellation ignores a future dynamically declared scope")
    func undeclaredWorkIsNotCancelled() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            release.continuation.finish()
        }
        let ran = SendableBox(false)
        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            Effect { send in
                started.continuation.yield()
                for await _ in release.stream { break }
                let future: Effect<TestAction> = Effect.cancellable(id: "future") { _ in ran.value = true }
                try await future(send)
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)
        store.cancel(id: "future")
        release.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(ran.value)
    }
}

// MARK: - Reporting cancellation

/// A keyed scope's sends are dropped once it is cancelled — that is what keeps
/// a stale result out — so its `catch` block can't report the cancellation the
/// way a plain effect's can. `onCancel:` is how it reports instead.
extension EffectCancellationRaceTests {
    /// A store whose `.noOp` starts a keyed search that parks until cancelled,
    /// and whose `.effectAction` appends to `log`.
    private func makeSearchStore(
        log: SendableBox<[String]>,
        cancelInFlight: Bool = false,
        onStart: @escaping @Sendable () -> Void
    ) -> Store<TestState, TestAction> {
        Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .noOp:
                return Effect.cancellable(
                    id: "search", cancelInFlight: cancelInFlight, onCancel: .effectAction("cancelled")
                ) {
                    send in
                    onStart()
                    do {
                        try await Task.sleep(for: .seconds(60))
                    } catch {
                        await send(.effectAction("caught"))  // stale by construction: dropped
                        throw error
                    }
                }
            case .delete:
                return .cancel(id: "search")
            case .effectAction(let entry):
                log.value.append(entry)
                return nil
            default:
                return nil
            }
        }
    }

    @Test("Store.cancel(id:) from view code dispatches the scope's onCancel")
    func imperativeCancelReports() async throws {
        let log = SendableBox<[String]>([])
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        defer { started.finish() }
        let store = makeSearchStore(log: log) { started.yield() }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(startedStream)

        store.cancel(id: "search")  // `.onDisappear`, where no reducer runs

        #expect(log.value == ["cancelled"], "the in-flight flag would stay set forever")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(log.value == ["cancelled"], "the catch-block send is still suppressed")
    }

    @Test("A cancel(id:) effect dispatches onCancel after the action that returned it")
    func cancelEffectReports() async throws {
        let log = SendableBox<[String]>([])
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        defer { started.finish() }
        let store = makeSearchStore(log: log) { started.yield() }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(startedStream)

        store.send(.delete(UUID()))

        #expect(log.value == ["cancelled"])
    }

    @Test("cancelEffects() dispatches onCancel; the store stays usable")
    func cancelEffectsReports() async throws {
        let log = SendableBox<[String]>([])
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        defer { started.finish() }
        let store = makeSearchStore(log: log) { started.yield() }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(startedStream)

        store.cancelEffects()

        #expect(log.value == ["cancelled"])
    }

    @Test("A cancelInFlight replacement does not dispatch the replaced scope's onCancel")
    func replacementDoesNotReport() async throws {
        let log = SendableBox<[String]>([])
        let started = TestSignalChannel<Void>()
        defer { started.finish() }
        let store = makeSearchStore(log: log, cancelInFlight: true) { started.yield() }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await started.next()

        store.send(.noOp)  // the new search is still in flight; its reducer owns the flag
        try await started.next()
        #expect(log.value.isEmpty)

        store.cancel(id: "search")
        #expect(log.value == ["cancelled"], "reported once, for the scope actually cancelled")
    }

    @Test("onCancel is dispatched once, and not for a scope that already finished")
    func onCancelOnlyForLiveScopes() async throws {
        let log = SendableBox<[String]>([])
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        defer { started.finish() }
        let store = makeSearchStore(log: log) { started.yield() }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(startedStream)

        store.cancel(id: "search")
        store.cancel(id: "search")
        #expect(log.value == ["cancelled"])

        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        store.cancel(id: "search")
        #expect(log.value == ["cancelled"])
    }

    @Test("Mapping an effect preserves onCancel")
    func mappedOnCancelIsPreserved() async throws {
        let log = SendableBox<[String]>([])
        let (startedStream, started) = AsyncStream<Void>.makeStream()
        defer { started.finish() }
        let store = Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .noOp:
                let effect: Effect<String> = Effect.cancellable(id: "mapped", onCancel: "cancelled") { _ in
                    started.yield()
                    try await Task.sleep(for: .seconds(60))
                }
                return effect.map { .effectAction($0) }
            case .effectAction(let entry):
                log.value.append(entry)
                return nil
            default:
                return nil
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(startedStream)

        store.cancel(id: "mapped")

        #expect(log.value == ["cancelled"])
    }
}

// MARK: - Nested scopes

/// A scope invoked inside another effect is its own cancellable unit: cancelling
/// its id cancels it, not the effect hosting it or that effect's other scopes.
extension EffectCancellationRaceTests {
    /// A store that appends every `.effectAction` to `log` and runs `effect` on `.noOp`.
    private func makeHostStore(
        log: SendableBox<[String]>,
        effect: @escaping @Sendable () -> Effect<TestAction>
    ) -> Store<TestState, TestAction> {
        Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .noOp:
                return effect()
            case .effectAction(let entry):
                log.value.append(entry)
                return nil
            default:
                return nil
            }
        }
    }

    @Test("Cancelling a nested scope does not end the effect hosting it")
    func nestedCancelSparesHost() async throws {
        let (events, feed) = AsyncStream<Int>.makeStream()
        let fetchStarted = AsyncStream<Void>.makeStream()
        defer {
            feed.finish()
            fetchStarted.continuation.finish()
        }
        let log = SendableBox<[String]>([])
        let store = makeHostStore(log: log) {
            Effect { send in
                for await value in events {
                    let fetch: Effect<TestAction> = Effect.cancellable(
                        id: "fetch", cancelInFlight: true, onCancel: .effectAction("fetch \(value) cancelled")
                    ) { send in
                        fetchStarted.continuation.yield()
                        try await Task.sleep(for: .milliseconds(value == 1 ? 60_000 : 1))
                        await send(.effectAction("fetched \(value)"))
                    }
                    try? await fetch(send)
                }
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        feed.yield(1)
        try await awaitSignal(fetchStarted.stream)

        store.cancel(id: "fetch")  // abandon only the slow fetch
        #expect(log.value == ["fetch 1 cancelled"])

        feed.yield(2)  // the listener keeps handling events
        try await poll(until: { log.value.contains("fetched 2") })
        #expect(log.value == ["fetch 1 cancelled", "fetched 2"], "the listener died with its nested fetch")
        store.cancelEffects()
    }

    @Test("Cancelling a nested scope leaves a sibling scope in the same effect running")
    func nestedCancelSparesSibling() async throws {
        let started = TestSignalChannel<String>()
        let release = AsyncStream<Void>.makeStream()
        defer {
            started.finish()
            release.continuation.finish()
        }
        let siblingCancelled = SendableBox<Bool?>(nil)
        let log = SendableBox<[String]>([])
        let store = makeHostStore(log: log) {
            Effect { send in
                let slow: Effect<TestAction> = Effect.cancellable(id: "slow") { _ in
                    started.yield("slow")
                    try await Task.sleep(for: .seconds(60))
                }
                let sibling: Effect<TestAction> = Effect.cancellable(id: "sibling") { send in
                    started.yield("sibling")
                    for await _ in release.stream { break }
                    siblingCancelled.value = Task.isCancelled
                    await send(.effectAction("sibling done"))
                }
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { try? await slow(send) }
                    group.addTask { try? await sibling(send) }
                }
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        _ = try await started.drain(2)

        store.cancel(id: "slow")
        release.continuation.yield()
        try await poll(until: { log.value == ["sibling done"] })

        #expect(siblingCancelled.value == false, "distinct ids are independent")
        #expect(log.value == ["sibling done"])
        store.cancelEffects()
    }

    @Test("cancelInFlight replaces a concurrent nested scope in the same effect")
    func nestedCancelInFlightDedupesSiblings() async throws {
        let firstStarted = AsyncStream<Void>.makeStream()
        defer { firstStarted.continuation.finish() }
        let log = SendableBox<[String]>([])
        let store = makeHostStore(log: log) {
            Effect { send in
                let first: Effect<TestAction> = Effect.cancellable(id: "latest", cancelInFlight: true) { send in
                    firstStarted.continuation.yield()
                    try await Task.sleep(for: .seconds(60))
                    await send(.effectAction("stale"))
                }
                let second: Effect<TestAction> = Effect.cancellable(id: "latest", cancelInFlight: true) { send in
                    await send(.effectAction("latest"))
                }
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { try? await first(send) }
                    for await _ in firstStarted.stream { break }
                    group.addTask { try? await second(send) }
                }
                await send(.effectAction("host done"))
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)

        try await poll(until: { log.value.contains("host done") })
        #expect(log.value == ["latest", "host done"], "the first scope was never replaced")
        store.cancelEffects()
    }

    @Test("A nested cancelInFlight scope does not cancel the scope enclosing it")
    func nestedCancelInFlightSparesEnclosingScope() async throws {
        let log = SendableBox<[String]>([])
        let store = makeHostStore(log: log) {
            Effect.cancellable(id: "scope") { send in
                let inner: Effect<TestAction> = Effect.cancellable(id: "scope", cancelInFlight: true) { _ in }
                try await inner(send)
                await send(.effectAction("outer survived"))
            }
        }
        store.send(.noOp)

        try await poll(until: { !store.hasInFlightEffects })
        #expect(log.value == ["outer survived"])
    }
}

// MARK: - Reporting from nested scopes

/// Every cancelled scope reports its own `onCancel:`, however the cancellation
/// reached it — including through an enclosing scope that has none.
extension EffectCancellationRaceTests {
    /// A keyed host scope running a nested keyed search that parks until
    /// cancelled. The host carries an `onCancel:` only when `hostReports`.
    private func makeNestedReportStore(
        log: SendableBox<[String]>,
        started: AsyncStream<Void>.Continuation,
        hostReports: Bool
    ) -> Store<TestState, TestAction> {
        makeHostStore(log: log) {
            let host: @Sendable (@escaping Send<TestAction>) async throws -> Void = { send in
                let search: Effect<TestAction> = Effect.cancellable(
                    id: "search", onCancel: .effectAction("search cancelled")
                ) { _ in
                    started.yield()
                    try await Task.sleep(for: .seconds(60))
                }
                try await search(send)
            }
            return hostReports
                ? Effect.cancellable(id: "screen", onCancel: .effectAction("screen cancelled"), host)
                : Effect.cancellable(id: "screen", host)
        }
    }

    @Test("cancelEffects() reports a nested scope under a keyed host without onCancel")
    func nestedReportUnderSilentHostCancelEffects() async throws {
        let log = SendableBox<[String]>([])
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let store = makeNestedReportStore(log: log, started: started.continuation, hostReports: false)
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)

        store.cancelEffects()

        #expect(log.value == ["search cancelled"], "isSearching would stay true forever")
    }

    @Test("cancel(id:) of a host without onCancel reports the scope nested in it")
    func nestedReportUnderSilentHostCancelID() async throws {
        let log = SendableBox<[String]>([])
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let store = makeNestedReportStore(log: log, started: started.continuation, hostReports: false)
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)

        store.cancel(id: "screen")

        #expect(log.value == ["search cancelled"], "isSearching would stay true forever")
        try await poll(until: { !store.hasInFlightEffects })
        #expect(log.value == ["search cancelled"])
    }

    @Test("parent cancellation cannot finish a nested scope before its report is claimed")
    func parentCancellationCannotEraseNestedReport() async throws {
        let context = SendableBox<EffectContext?>(nil)
        let started = AsyncStream<Void>.makeStream()
        let parked = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            parked.continuation.finish()
        }
        let log = SendableBox<[String]>([])
        let store = makeHostStore(log: log) {
            Effect { _ in
                context.value = EffectContext.current
                started.continuation.yield()
                for await _ in parked.stream { break }
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)
        let taskID = try #require(context.value?.taskID)
        let parentToken = UUID()
        let parentCancellation = ScopeCancellation()
        let childCancellation = ScopeCancellation()
        let armed = AsyncStream<Void>.makeStream()
        let parentParked = AsyncStream<Void>.makeStream()
        defer {
            armed.continuation.finish()
            parentParked.continuation.finish()
        }
        let parentWork = Task {
            await withTaskCancellationHandler {
                armed.continuation.yield()
                for await _ in parentParked.stream { break }
            } onCancel: {
                // Cancellation can finish descendant work on another executor
                // before the store reaches that descendant's registry entry.
                childCancellation.finish()
            }
        }
        defer { parentWork.cancel() }
        try await awaitSignal(armed.stream)
        parentCancellation.attach(parentWork)
        store.register(
            ActiveScope(id: AnyHashableSendable("screen"), cancellation: parentCancellation, onCancel: nil),
            token: parentToken, in: taskID, cancelInFlight: false, sparing: [])
        store.register(
            ActiveScope(
                id: AnyHashableSendable("search"), cancellation: childCancellation,
                onCancel: { log.value.append("search cancelled") }, enclosingScopes: [parentToken]),
            token: UUID(), in: taskID, cancelInFlight: false, sparing: [])

        store.cancel(id: "screen")

        #expect(log.value == ["search cancelled"])
        #expect(childCancellation.isCancelled)
        store.cancelEffects()
        try await awaitTask(parentWork)
    }

    @Test("late task attachment waits until claimed cancellations are signalled")
    func lateAttachmentWaitsForCancellationSignal() async throws {
        let scope = ScopeCancellation()
        let armed = AsyncStream<Void>.makeStream()
        let parked = AsyncStream<Void>.makeStream()
        defer {
            armed.continuation.finish()
            parked.continuation.finish()
        }
        let handlerRan = SendableBox(false)
        let work = Task {
            await withTaskCancellationHandler {
                armed.continuation.yield()
                for await _ in parked.stream { break }
            } onCancel: {
                handlerRan.value = true
            }
        }
        defer { work.cancel() }
        try await awaitSignal(armed.stream)
        let signal = try #require(scope.prepareCancellation())
        #expect(scope.isCancelled, "sends must be suppressed as soon as cancellation is claimed")

        scope.attach(work)
        #expect(!handlerRan.value, "attachment must not finish descendants before their cancellation is claimed")
        signal()

        #expect(handlerRan.value)
        try await awaitTask(work)
    }

    @Test("onCancel is not dispatched for a scope whose operation already returned")
    func noReportAfterOperationReturned() async throws {
        let log = SendableBox<[String]>([])
        let returned = SendableBox(false)
        let (delivered, deliveredIn) = AsyncStream<Void>.makeStream()
        let (allowReturn, allowReturnIn) = AsyncStream<Void>.makeStream()
        defer {
            deliveredIn.finish()
            allowReturnIn.finish()
        }
        let store = Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .noOp:
                return Effect.cancellable(id: "upload", onCancel: .effectAction("upload cancelled")) { send in
                    await send(.effectAction("upload succeeded"))
                    for await _ in allowReturn { break }
                    returned.value = true
                }
            case .effectAction(let entry):
                log.value.append(entry)
                deliveredIn.yield()
                return nil
            default:
                return nil
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(delivered)

        // Hold the main actor from here on, so the scope's unregistering hop
        // can't run: the cancel below lands after the operation returned but
        // while the registry still lists the scope — the window a Cancel tap
        // arriving with the result falls into.
        #expect(store.hasInFlightEffects, "premise: scope is still registered before returning")
        allowReturnIn.yield()
        let finishedBeforeCancel = waitHoldingMainActor(timeout: .seconds(10)) {
            returned.value && store.allActiveScopesFinished
        }
        #expect(finishedBeforeCancel, "premise: operation returned and marked scope finished before cancel")
        #expect(store.hasInFlightEffects, "premise: unregister has not run while MainActor is held")
        store.cancel(id: "upload")

        #expect(log.value == ["upload succeeded"], "a finished upload reported as cancelled")
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
    }

    @Test("cancelling a host with onCancel reports it and the scope nested in it, outermost first")
    func nestedAndHostBothReport() async throws {
        let log = SendableBox<[String]>([])
        let started = AsyncStream<Void>.makeStream()
        defer { started.continuation.finish() }
        let store = makeNestedReportStore(log: log, started: started.continuation, hostReports: true)
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)

        store.cancel(id: "screen")

        #expect(log.value == ["screen cancelled", "search cancelled"])
    }

    @Test("a nested scope cancelled during registration never runs its operation")
    func nestedScopeCancelledDuringRegistrationNeverRuns() async {
        let registrar = ImmediateCancellingRegistrar()
        let context = EffectContext(registrar: registrar, taskID: UUID())
        let ran = SendableBox(false)
        let nested: Effect<TestAction> = Effect.cancellable(id: "nested") { _ in
            ran.value = true
        }

        await EffectContext.$current.withValue(context) {
            await #expect(throws: CancellationError.self) {
                try await nested { _ in }
            }
        }

        #expect(!ran.value)
        #expect(registrar.unregisteredTokens.count == 1)
    }

    @Test("runInChildTask does not start operation if scope is already cancelled")
    func runInChildTaskAbortsWhenAlreadyCancelled() async {
        let ran = SendableBox(false)
        let effect: Effect<TestAction> = Effect.cancellable(id: "child") { _ in
            ran.value = true
        }
        let cancellation = ScopeCancellation()
        cancellation.prepareCancellation()?()
        let scope = ActiveScope(
            id: AnyHashableSendable("child"), cancellation: cancellation, onCancel: nil)
        let context = EffectContext(registrar: nil, taskID: UUID())

        await #expect(throws: CancellationError.self) {
            try await effect.runChildTask(
                scope: scope,
                token: UUID(),
                context: context,
                send: { _ in },
                body: { _ in
                    ran.value = true
                }
            )
        }

        #expect(!ran.value)
    }

    @Test("An effect launched by an onCancel action still suppresses stale sends when cancelled")
    func onCancelLaunchedEffectSuppressesStaleSends() async throws {
        let startedA = AsyncStream<Void>.makeStream()
        let startedB = AsyncStream<Void>.makeStream()
        let resumeB = AsyncStream<Void>.makeStream()
        defer {
            startedA.continuation.finish()
            startedB.continuation.finish()
            resumeB.continuation.finish()
        }
        let stale = TestEntity(name: "stale-from-b")
        let store = Store<TestState, TestAction>(initialState: .init()) { state, action in
            switch action {
            case .noOp:
                return Effect.cancellable(id: "A", onCancel: .effectAction("start-B")) { _ in
                    startedA.continuation.yield()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                }
            case .effectAction("start-B"):
                return Effect.cancellable(id: "B") { send in
                    startedB.continuation.yield()
                    for await _ in resumeB.stream { break }
                    await send(.insert(stale))
                }
            case .insert(let value):
                state.items.append(value)
                return nil
            default:
                return nil
            }
        }
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(startedA.stream)

        store.cancel(id: "A")
        try await awaitSignal(startedB.stream)

        store.cancel(id: "B")
        resumeB.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))

        #expect(store.items.isEmpty)
    }

    @Test("Store.register cancels rejected dynamic scope when enclosing scope or task is cancelled")
    func storeRegisterCancelsRejectedDynamicScope() async throws {
        let context = SendableBox<EffectContext?>(nil)
        let started = AsyncStream<Void>.makeStream()
        let parked = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            parked.continuation.finish()
        }
        let log = SendableBox<[String]>([])
        let store = makeHostStore(log: log) {
            Effect { _ in
                context.value = EffectContext.current
                started.continuation.yield()
                for await _ in parked.stream { break }
            }
        }
        defer { store.cancelEffects() }
        store.send(.noOp)
        try await awaitSignal(started.stream)

        let taskID = try #require(context.value?.taskID)
        let cancelledEnclosing = UUID()
        let cancellation = ScopeCancellation()
        let scope = ActiveScope(
            id: AnyHashableSendable("rejected"),
            cancellation: cancellation,
            onCancel: { log.value.append("unexpected") }
        )

        store.register(
            scope,
            token: UUID(),
            in: taskID,
            cancelInFlight: false,
            sparing: [cancelledEnclosing]
        )

        #expect(cancellation.isCancelled, "rejected dynamic scope must be marked cancelled")
        #expect(log.value.isEmpty)
        parked.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
    }

    @Test("preRegisterScopes skips dead siblings after an earlier sibling cancels their enclosing scope")
    func preRegisterSkipsDeadSiblingsUnderCancelledEnclosingScope() async throws {
        let log = SendableBox<[String]>([])
        let startedA = AsyncStream<Void>.makeStream()
        let startedOther = AsyncStream<Void>.makeStream()
        let releaseA = AsyncStream<Void>.makeStream()
        let releaseOther = AsyncStream<Void>.makeStream()
        defer {
            startedA.continuation.finish()
            startedOther.continuation.finish()
            releaseA.continuation.finish()
            releaseOther.continuation.finish()
        }
        let store = Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .effectAction("startA"):
                return Effect.cancellable(id: "liveA", onCancel: .effectAction("liveA cancelled")) { send in
                    startedA.continuation.yield()
                    for await _ in releaseA.stream { break }
                    if !Task.isCancelled {
                        await send(.effectAction("liveA finished"))
                    }
                }
            case .effectAction("startOther"):
                return Effect.cancellable(
                    id: "liveOther",
                    onCancel: .effectAction("liveOther cancelled")
                ) { send in
                    startedOther.continuation.yield()
                    for await _ in releaseOther.stream { break }
                    if !Task.isCancelled {
                        await send(.effectAction("liveOther finished"))
                    }
                }
            case .noOp:
                return Effect.merge(
                    .cancel(id: "outer"),
                    .cancellable(
                        id: "liveA",
                        cancelInFlight: true,
                        onCancel: .effectAction("deadA cancelled")
                    ) { send in
                        await send(.effectAction("deadA ran"))
                    },
                    .cancel(id: "liveOther"),
                    .cancellable(
                        id: "deadOnly",
                        onCancel: .effectAction("deadOnly cancelled")
                    ) { send in
                        await send(.effectAction("deadOnly ran"))
                    }
                )?.cancellable(id: "outer", onCancel: .effectAction("outer cancelled"))
            case .effectAction(let entry):
                log.value.append(entry)
                return nil
            default:
                return nil
            }
        }
        defer { store.cancelEffects() }

        store.send(.effectAction("startA"))
        store.send(.effectAction("startOther"))
        try await awaitSignal(startedA.stream)
        try await awaitSignal(startedOther.stream)

        store.send(.noOp)
        #expect(log.value == ["outer cancelled"])

        store.cancel(id: "deadOnly")
        #expect(
            log.value == ["outer cancelled"],
            "dead sibling under a cancelled ancestor must not register or report onCancel"
        )

        releaseA.continuation.yield()
        releaseOther.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(log.value.contains("outer cancelled"))
        #expect(log.value.contains("liveA finished"))
        #expect(log.value.contains("liveOther finished"))
        #expect(log.value.count == 3)
    }

    @Test("cancellable single, scoped, and cancel effects throw CancellationError when registrar is nil")
    func nilRegistrarThrowsCancellationBeforeRunningBody() async throws {
        let nilContext = EffectContext(registrar: nil, taskID: UUID())
        let ranSingle = SendableBox(false)
        let ranScoped = SendableBox(false)

        let singleEffect = Effect<TestAction>.cancellable(id: "single") { _ in
            ranSingle.value = true
        }
        await #expect(throws: CancellationError.self) {
            try await EffectContext.$current.withValue(nilContext) {
                try await singleEffect { _ in }
            }
        }
        #expect(!ranSingle.value)

        let scopedEffect = try #require(
            Effect<TestAction>.merge(
                Effect { _ in ranScoped.value = true },
                Effect { _ in }
            )
        ).cancellable(id: "scoped")
        await #expect(throws: CancellationError.self) {
            try await EffectContext.$current.withValue(nilContext) {
                try await scopedEffect { _ in }
            }
        }
        #expect(!ranScoped.value)

        let cancelEffect = Effect<TestAction>.cancel(id: "cancel")
        await #expect(throws: CancellationError.self) {
            try await EffectContext.$current.withValue(nilContext) {
                try await cancelEffect { _ in }
            }
        }
    }

    @Test("dynamic Effect.cancel(id:) from cancelled task or cancelled enclosing scope throws without cancelling")
    func dynamicCancelFromCancelledContextThrowsWithoutCancelling() async throws {
        let log = SendableBox<[String]>([])
        let otherStarted = AsyncStream<Void>.makeStream()
        let otherRelease = AsyncStream<Void>.makeStream()
        let outerStarted = AsyncStream<Void>.makeStream()
        let outerCancelledEntered = AsyncStream<Void>.makeStream()
        let outerCleanupRelease = AsyncStream<Void>.makeStream()
        let outerDidExit = AsyncStream<Void>.makeStream()
        let hostRelease = AsyncStream<Void>.makeStream()
        let outerContext = SendableBox<EffectContext?>(nil)
        defer {
            otherStarted.continuation.finish()
            otherRelease.continuation.finish()
            outerStarted.continuation.finish()
            outerCancelledEntered.continuation.finish()
            outerCleanupRelease.continuation.finish()
            outerDidExit.continuation.finish()
            hostRelease.continuation.finish()
        }

        let store = Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .noOp:
                return Effect.cancellable(
                    id: "liveOther",
                    onCancel: .effectAction("liveOther cancelled")
                ) { send in
                    otherStarted.continuation.yield()
                    for await _ in otherRelease.stream { break }
                    if !Task.isCancelled {
                        await send(.effectAction("liveOther finished"))
                    }
                }
            case .effectAction("host"):
                return Effect { _ in
                    let cancelledGate = AsyncStream<Void>.makeStream()
                    defer { cancelledGate.continuation.finish() }
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for await _ in cancelledGate.stream { break }
                            let cancelEffect = Effect<TestAction>.cancel(id: "liveOther")
                            do {
                                try await cancelEffect { _ in }
                            } catch is CancellationError {
                                log.value.append("task-cancelled threw")
                            } catch {
                                log.value.append("unexpected error")
                            }
                        }
                        group.cancelAll()
                        cancelledGate.continuation.yield()
                    }
                }
            case .effectAction("startOuter"):
                return Effect { send in
                    let outer = Effect<TestAction>.cancellable(
                        id: "outer",
                        onCancel: .effectAction("outer cancelled")
                    ) { _ in
                        outerContext.value = EffectContext.current
                        outerStarted.continuation.yield()
                        do {
                            try await Task.sleep(for: .seconds(60))
                        } catch {
                            outerCancelledEntered.continuation.yield()
                            for await _ in outerCleanupRelease.stream { break }
                            throw error
                        }
                    }
                    try? await outer(send)
                    outerDidExit.continuation.yield()
                    for await _ in hostRelease.stream { break }
                }
            case .effectAction(let entry):
                log.value.append(entry)
                return nil
            default:
                return nil
            }
        }
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(otherStarted.stream)

        // Cancelled task executing dynamic Effect.cancel(id:).
        store.send(.effectAction("host"))
        // Start nested outer scope inside a live host task, cancel outer, and hold it in cleanup while probing.
        store.send(.effectAction("startOuter"))
        try await awaitSignal(outerStarted.stream)
        store.cancel(id: "outer")
        try await awaitSignal(outerCancelledEntered.stream)
        let capturedOuter = try #require(outerContext.value)

        let uncancelledProbeWhileRegistered = Task {
            let cancelEffect = Effect<TestAction>.cancel(id: "liveOther")
            try await EffectContext.$current.withValue(capturedOuter) {
                try await cancelEffect { _ in }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await uncancelledProbeWhileRegistered.value
        }

        // Release outer cleanup so outerToken unregisters while the host task remains alive, then probe again.
        outerCleanupRelease.continuation.yield()
        try await awaitSignal(outerDidExit.stream)
        let uncancelledProbeAfterExit = Task {
            let cancelEffect = Effect<TestAction>.cancel(id: "liveOther")
            try await EffectContext.$current.withValue(capturedOuter) {
                try await cancelEffect { _ in }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await uncancelledProbeAfterExit.value
        }

        // Simulate cancelled task arriving directly at @MainActor Store.cancelCancellable(id:in:enclosing:).
        let cancelledMainActorTask = Task { @MainActor in
            store.cancelCancellable(
                id: AnyHashableSendable("liveOther"),
                in: capturedOuter.taskID,
                enclosing: []
            )
        }
        cancelledMainActorTask.cancel()
        #expect(await cancelledMainActorTask.value == false)

        #expect(!log.value.contains("liveOther cancelled"))
        hostRelease.continuation.yield()
        otherRelease.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(log.value.contains("task-cancelled threw"))
        #expect(log.value.contains("outer cancelled"))
        #expect(log.value.contains("liveOther finished"))
        #expect(!log.value.contains("liveOther cancelled"))
    }

    @Test("cancelled child task dynamic cancelInFlight scope does not kill live sibling scope")
    func cancelledChildCancelInFlightDoesNotKillLiveScope() async throws {
        let log = SendableBox<[String]>([])
        let searchStarted = AsyncStream<Void>.makeStream()
        let searchRelease = AsyncStream<Void>.makeStream()
        let hostReady = AsyncStream<Void>.makeStream()
        let hostRelease = AsyncStream<Void>.makeStream()
        let hostContext = SendableBox<EffectContext?>(nil)
        let ranCancelledChild = SendableBox(false)
        defer {
            searchStarted.continuation.finish()
            searchRelease.continuation.finish()
            hostReady.continuation.finish()
            hostRelease.continuation.finish()
        }

        let store = Store<TestState, TestAction>(initialState: .init()) { _, action in
            switch action {
            case .noOp:
                return Effect.cancellable(
                    id: "search",
                    onCancel: .effectAction("search cancelled")
                ) { send in
                    searchStarted.continuation.yield()
                    for await _ in searchRelease.stream { break }
                    if !Task.isCancelled {
                        await send(.effectAction("search finished"))
                    }
                }
            case .effectAction("host"):
                return Effect { _ in
                    hostContext.value = EffectContext.current
                    hostReady.continuation.yield()
                    let cancelledGate = AsyncStream<Void>.makeStream()
                    defer { cancelledGate.continuation.finish() }
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for await _ in cancelledGate.stream { break }
                            let childEffect = Effect<TestAction>.cancellable(
                                id: "search",
                                cancelInFlight: true
                            ) { _ in
                                ranCancelledChild.value = true
                            }
                            do {
                                try await childEffect { _ in }
                            } catch is CancellationError {
                                log.value.append("child threw")
                            } catch {
                                log.value.append("unexpected child error")
                            }
                        }
                        group.cancelAll()
                        cancelledGate.continuation.yield()
                    }
                    for await _ in hostRelease.stream { break }
                }
            case .effectAction(let entry):
                log.value.append(entry)
                return nil
            default:
                return nil
            }
        }
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(searchStarted.stream)

        store.send(.effectAction("host"))
        try await awaitSignal(hostReady.stream)
        let capturedHost = try #require(hostContext.value)

        // Simulate cancelled child task arriving on @MainActor at Store.register(...) directly.
        let childCancellation = ScopeCancellation()
        let childScope = ActiveScope(
            id: AnyHashableSendable("search"),
            cancellation: childCancellation,
            onCancel: { log.value.append("child cancelled") }
        )
        let cancelledRegisterTask = Task { @MainActor in
            store.register(
                childScope,
                token: UUID(),
                in: capturedHost.taskID,
                cancelInFlight: true,
                sparing: capturedHost.enclosingScopes
            )
        }
        cancelledRegisterTask.cancel()
        await cancelledRegisterTask.value
        #expect(childCancellation.isCancelled)

        searchRelease.continuation.yield()
        hostRelease.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!ranCancelledChild.value)
        #expect(log.value.contains("child threw"))
        #expect(log.value.contains("search finished"))
        #expect(!log.value.contains("search cancelled"))
    }

    @Test("runChildTask under cancelled host task never opens gate before cancelling child")
    func runChildTaskCancelledHostNeverRunsBody() async throws {
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let hostContext = SendableBox<EffectContext?>(nil)
        let ranBody = SendableBox(false)
        defer {
            started.continuation.finish()
            release.continuation.finish()
        }

        let store = Store<TestState, TestAction>(initialState: .init()) { _, _ in
            Effect { _ in
                hostContext.value = EffectContext.current
                started.continuation.yield()
                for await _ in release.stream { break }
            }
        }
        defer { store.cancelEffects() }

        store.send(.noOp)
        try await awaitSignal(started.stream)
        let capturedHost = try #require(hostContext.value)

        let childCancellation = ScopeCancellation()
        let scope = ActiveScope(
            id: AnyHashableSendable("child"),
            cancellation: childCancellation,
            onCancel: nil
        )
        let eff = Effect<TestAction>.cancellable(id: "child") { _ in }
        let task = Task {
            try await eff.runChildTask(
                scope: scope,
                token: UUID(),
                context: capturedHost,
                send: { _ in }
            ) { _ in
                ranBody.value = true
            }
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        release.continuation.yield()
        #expect(try await store.waitForEffects(timeout: .seconds(10)))
        #expect(!ranBody.value)
    }
}

@MainActor
private final class ImmediateCancellingRegistrar: EffectCancellationRegistrar {
    private(set) var unregisteredTokens: [UUID] = []

    func syncDispatch() {}

    func register(
        _ scope: ActiveScope, token: UUID, in taskID: UUID, cancelInFlight: Bool, sparing: Set<UUID>
    ) {
        scope.cancellation.prepareCancellation()?()
    }

    func unregister(_ taskID: UUID, scope: UUID) {
        unregisteredTokens.append(scope)
    }

    func cancelCancellable(id: AnyHashableSendable, in taskID: UUID, enclosing: Set<UUID>) -> Bool {
        true
    }
}

@MainActor
private func waitHoldingMainActor(
    timeout: Duration = .seconds(10),
    until condition: () -> Bool
) -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition(), clock.now < deadline {
        Thread.sleep(forTimeInterval: 0.001)
    }
    return condition()
}
