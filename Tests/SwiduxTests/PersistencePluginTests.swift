//
//  PersistencePluginTests.swift
//  SwiduxTests
//

import Foundation
import Testing

@testable import Swidux

@Suite("PersistencePlugin")
@MainActor
struct PersistencePluginTests {
    // MARK: - Tests

    @Test("afterReduce with no changes does not schedule a flush")
    func noChangesNoFlush() async throws {
        let flushCount = SendableBox(0)
        let writer = StateWriter<TestState>(
            keyPath: \.items,
            persist: { _, _ in flushCount.value += 1 }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10)
        )

        var state = TestState()
        plugin.afterReduce(state: &state, action: .noOp)

        // Wait longer than the debounce — nothing should fire
        try await Task.sleep(for: .milliseconds(50))
        #expect(flushCount.value == 0)
    }

    @Test("afterReduce with changes flushes after debounce")
    func changesFlushAfterDebounce() async throws {
        let flushCount = SendableBox(0)
        let writer = StateWriter<TestState>(
            keyPath: \.items,
            persist: { _, _ in flushCount.value += 1 }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(50)
        )

        var state = TestState()
        let entity = TestEntity(name: "Test")
        state.items[entity.id] = entity

        plugin.afterReduce(state: &state, action: .noOp)

        // Wait for the timer to fire rather than sleeping past it: the subject
        // is that the debounce flushes on its own, not that it does so inside
        // any particular span. `await plugin.flush()` would cancel the timer
        // and test something else.
        try await poll(until: { flushCount.value == 1 }, timeout: .seconds(5))
        #expect(flushCount.value == 1)
    }

    @Test("Rapid calls restart debounce — only one flush")
    func rapidCallsCoalesce() async throws {
        let flushCount = SendableBox(0)
        let debounce = Duration.milliseconds(50)

        let writer = StateWriter<TestState>(
            keyPath: \.items,
            persist: { _, _ in flushCount.value += 1 }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: debounce
        )

        var state = TestState()

        // Fire 5 rapid changes — each restarts the debounce
        for i in 0..<5 {
            let entity = TestEntity(name: "Entity \(i)")
            state.items[entity.id] = entity
            plugin.afterReduce(state: &state, action: .noOp)
        }

        // Two claims, two waits. That the flush happens at all is timing-free:
        // poll until it does, however long the runner takes.
        try await poll(until: { flushCount.value >= 1 }, timeout: .seconds(5))

        // That it happens *once* can only be shown by waiting out further
        // debounce intervals and finding no second flush. A sleep is inherent
        // to asserting absence — but here a slow runner produces a false pass,
        // never the false failure that a sleep-to-observe produces.
        try await Task.sleep(for: debounce * 3)
        #expect(flushCount.value == 1)
    }

    @Test("Explicit flush persists pending writes immediately")
    func explicitFlush() async throws {
        let writesBox = SendableBox<[TestEntity]>([])

        let writer = StateWriter<TestState>(
            keyPath: \.items,
            persist: { writes, _ in writesBox.value = writes }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(500)  // long debounce — won't fire naturally
        )

        var state = TestState()
        let entity = TestEntity(name: "Urgent")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        // Flush immediately — don't wait for debounce
        await plugin.flush()

        #expect(writesBox.value.count == 1)
        #expect(writesBox.value.first?.name == "Urgent")
    }

    @Test("Multiple writers are all flushed")
    func multipleWriters() async throws {
        await confirmation(expectedCount: 2) { confirmed in
            let writer1 = StateWriter<TestState>(
                keyPath: \.items,
                persist: { _, _ in confirmed() }
            )
            let writer2 = StateWriter<TestState>(
                keyPath: \.extras,
                persist: { _, _ in confirmed() }
            )

            let plugin = PersistencePlugin<TestState, TestAction>(
                writers: [writer1, writer2],
                debounce: .milliseconds(50)
            )

            var state = TestState()
            let e1 = TestEntity(name: "Item")
            let e2 = TestEntity(name: "Extra")
            state.items[e1.id] = e1
            state.extras[e2.id] = e2

            plugin.afterReduce(state: &state, action: .noOp)

            // Await the flush rather than sleeping past the debounce: this test
            // is about *every* writer firing, not about timing, and `flush()`
            // awaits each writer's persist closure. Racing a fixed sleep made
            // it flaky on loaded CI — the flush task suspends between writers,
            // so a deschedule there confirmed one of two. Debounce timing is
            // covered by `changesFlushAfterDebounce` and the rapid-calls test.
            await plugin.flush()
        }
    }

    @Test("flush() awaits a debounce flush already in flight")
    func flushAwaitsInflightDebounceFlush() async throws {
        let completedWrites = SendableBox(0)
        let persistStarted = AsyncStream<Void>.makeStream()
        let releasePersist = AsyncStream<Void>.makeStream()

        let writer = StateWriter<TestState>(
            keyPath: \.items,
            persist: { _, _ in
                persistStarted.continuation.yield()
                for await _ in releasePersist.stream { break }
                completedWrites.value += 1
            }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10)
        )

        var state = TestState()
        let entity = TestEntity(name: "Slow")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        // Wait deterministically for the debounce flush to enter `persist`.
        for await _ in persistStarted.stream { break }
        #expect(completedWrites.value == 0)

        // Shutdown flush: the buffers are already drained into the in-flight
        // write, so this must wait for it rather than returning immediately.
        let flushFinished = SendableBox(false)
        let flushTask = Task {
            await plugin.flush()
            flushFinished.value = true
        }
        await Task.yield()
        #expect(!flushFinished.value)
        #expect(completedWrites.value == 0)

        releasePersist.continuation.yield()
        await flushTask.value
        #expect(flushFinished.value)
        #expect(completedWrites.value == 1)
    }

    // MARK: - Retry

    /// A retry policy fast enough that a test never waits on real backoff.
    private static let fastRetry = RetryPolicy(
        maxAttempts: 3, baseDelay: .milliseconds(10), maxDelay: .milliseconds(40))

    @Test("A failed flush is retried on its own, with no further drain")
    func failedFlushIsRetried() async throws {
        let attempts = SendableBox(0)
        let persisted = SendableBox(false)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            if attempts.value == 1 { throw TestPersistError() }
            persisted.value = true
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let entity = TestEntity(name: "Recovered")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        // The whole point of #58: nothing below touches the entity again.
        try await poll(until: { persisted.value }, timeout: .seconds(5))
        #expect(persisted.value, "a transient save failure must reach storage without a new edit")
        #expect(attempts.value == 2)
    }

    @Test("RetryPolicy.never makes one attempt and still holds the batch")
    func retryPolicyNever() async throws {
        let attempts = SendableBox(0)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            throw TestPersistError()
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: .never
        )

        var state = TestState()
        let entity = TestEntity(name: "Once")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= 1 }, timeout: .seconds(5))
        try await Task.sleep(for: .milliseconds(200))
        #expect(attempts.value == 1)
        // Opting out of retries is not opting back into losing the write.
        #expect(writer.pendingIDs == [entity.id])
    }

    @Test("Retries stop at maxAttempts and the batch stays buffered")
    func retriesAreBounded() async throws {
        let attempts = SendableBox(0)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            throw TestPersistError()
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let entity = TestEntity(name: "Doomed")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= 3 }, timeout: .seconds(5))
        // Absence again, so a wait is inherent: a slow runner yields a false
        // pass here, never a false failure.
        try await Task.sleep(for: .milliseconds(300))
        #expect(attempts.value == 3, "a permanently-failing write must not retry forever")

        // Giving up must not mean discarding: memory is still the only copy.
        #expect(writer.pendingIDs == [entity.id])
    }

    @Test("A permanently-failing writer does not block another writer's flushes")
    func failingWriterDoesNotWedgeOthers() async throws {
        let healthyFlushes = SendableBox(0)

        let doomed = StateWriter<TestState>(keyPath: \.items) { _, _ in throw TestPersistError() }
        let healthy = StateWriter<TestState>(keyPath: \.extras) { _, _ in
            healthyFlushes.value += 1
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [doomed, healthy],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let stateEntity = TestEntity(name: "Doomed")
        state.items[stateEntity.id] = stateEntity
        plugin.afterReduce(state: &state, action: .noOp)

        // While the doomed writer is burning its retry budget, the healthy one
        // must still get its writes to disk.
        for i in 0..<3 {
            let extra = TestEntity(name: "Extra \(i)")
            state.extras[extra.id] = extra
            plugin.afterReduce(state: &state, action: .noOp)
            await plugin.flush()
        }

        #expect(healthyFlushes.value == 3)
    }

    @Test("A success between failures restores the full retry budget")
    func successResetsTheBudget() async throws {
        let attempts = SendableBox(0)
        let failing = SendableBox(true)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            if failing.value { throw TestPersistError() }
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let entity = TestEntity(name: "Flaky")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= 3 }, timeout: .seconds(5))
        failing.value = false
        await plugin.flush()  // succeeds, clearing the buffer and the count
        let afterRecovery = attempts.value

        // A fresh failure now gets its own full budget rather than being
        // treated as attempt 4 of the old one.
        failing.value = true
        let second = TestEntity(name: "Flaky again")
        state.items[second.id] = second
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= afterRecovery + 3 }, timeout: .seconds(5))
        #expect(attempts.value == afterRecovery + 3)
    }

    @Test("flush() attempts immediately rather than waiting out a backoff")
    func explicitFlushDoesNotWaitForBackoff() async throws {
        let attempts = SendableBox(0)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            throw TestPersistError()
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            // A backoff long enough that a scheduled retry cannot be what runs.
            retry: RetryPolicy(maxAttempts: 5, baseDelay: .seconds(60), maxDelay: .seconds(60))
        )

        var state = TestState()
        let entity = TestEntity(name: "Backgrounded")
        state.items[entity.id] = entity
        _ = writer.drain(&state)

        await plugin.flush()
        #expect(attempts.value == 1, "shutdown must not stall on a retry timer")

        // And the write is still held for a later attempt.
        #expect(writer.pendingIDs == [entity.id])
    }

    @Test("An explicit flush after giving up makes one more attempt, not a new burst")
    func flushAfterExhaustionRetriesOnce() async throws {
        let attempts = SendableBox(0)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            throw TestPersistError()
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let entity = TestEntity(name: "Doomed")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= 3 }, timeout: .seconds(5))
        try await Task.sleep(for: .milliseconds(200))
        let afterGivingUp = attempts.value

        // Backgrounding and pre-read flushes must not kick off a fresh
        // multi-second retry sequence — that budget is earned by a new edit.
        await plugin.flush()
        try await Task.sleep(for: .milliseconds(200))
        #expect(attempts.value == afterGivingUp + 1)
    }

    @Test("A new edit after giving up earns a full retry budget again")
    func drainAfterExhaustionRestoresBudget() async throws {
        let attempts = SendableBox(0)

        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            attempts.value += 1
            throw TestPersistError()
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let entity = TestEntity(name: "Doomed")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= 3 }, timeout: .seconds(5))
        try await Task.sleep(for: .milliseconds(200))
        let afterGivingUp = attempts.value

        let another = TestEntity(name: "Still typing")
        state.items[another.id] = another
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { attempts.value >= afterGivingUp + 3 }, timeout: .seconds(5))
        try await Task.sleep(for: .milliseconds(200))
        #expect(attempts.value == afterGivingUp + 3)
    }

    @Test("Exhausting the retry budget notifies the writer exactly once")
    func exhaustionIsReportedOnce() async throws {
        let exhaustions = SendableBox(0)

        let writer = StateWriter<TestState>(
            keyPath: \.items,
            onExhausted: { _ in exhaustions.value += 1 },
            persist: { _, _ in throw TestPersistError() }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(10),
            retry: Self.fastRetry
        )

        var state = TestState()
        let entity = TestEntity(name: "Doomed")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        try await poll(until: { exhaustions.value >= 1 }, timeout: .seconds(5))
        try await Task.sleep(for: .milliseconds(300))
        #expect(exhaustions.value == 1, "giving up is one event, not one per later tick")
    }

    @Test("plugin registers with PluginHost and receives lifecycle calls")
    func pluginHostIntegration() async throws {
        let writesBox = SendableBox<[TestEntity]>([])

        let writer = StateWriter<TestState>(
            keyPath: \.items,
            persist: { writes, _ in writesBox.value = writes }
        )
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer],
            debounce: .milliseconds(500)
        )

        let host = PluginHost<TestState, TestAction>()
        host.register(plugin)

        var state = TestState()
        let entity = TestEntity(name: "Via host")
        state.items[entity.id] = entity
        host.afterReduce(state: &state, action: .noOp)

        await host.flush()

        #expect(writesBox.value.count == 1)
        #expect(writesBox.value.first?.name == "Via host")
    }

    // MARK: - Dispatch-loop reporting

    /// A plugin whose debounce is long enough that a synchronous burst of
    /// drains can never be interrupted by the timer resetting the counter.
    private func makeLoopPlugin(
        threshold: Int,
        debounce: Duration = .seconds(30),
        flushes: SendableBox<Int> = SendableBox(0),
        report: @escaping @MainActor (Int) -> Void
    ) -> PersistencePlugin<TestState, TestAction> {
        PersistencePlugin<TestState, TestAction>(
            writers: [
                StateWriter<TestState>(keyPath: \.items, persist: { _, _ in flushes.withValue { $0 += 1 } })
            ],
            debounce: debounce,
            loopThreshold: threshold,
            onLoopSuspected: report
        )
    }

    /// Drains `count` distinct changes through `plugin`, one per call.
    private func burst(_ plugin: PersistencePlugin<TestState, TestAction>, count: Int) {
        var state = TestState()
        for index in 0..<count {
            let entity = TestEntity(name: "Entity \(index)")
            state.items[entity.id] = entity
            plugin.drainAndScheduleFlush(&state)
        }
    }

    @Test("Crossing the loop threshold reports once, not once per drain")
    func loopReportedOncePerBurst() {
        let reports = SendableBox<[Int]>([])
        let plugin = makeLoopPlugin(threshold: 3) { count in
            reports.withValue { $0.append(count) }
        }

        burst(plugin, count: 10)

        #expect(
            reports.value == [4],
            "a runaway loop must not hand the app one callback per dispatch"
        )
    }

    @Test("Staying under the loop threshold reports nothing")
    func loopSilentBelowThreshold() {
        let reports = SendableBox<[Int]>([])
        let plugin = makeLoopPlugin(threshold: 10) { count in
            reports.withValue { $0.append(count) }
        }

        burst(plugin, count: 10)

        #expect(reports.value.isEmpty, "the threshold is exclusive — 10 drains is not > 10")
    }

    @Test("A later burst reports again once the debounce has reset the counter")
    func loopReportedAgainAfterReset() async throws {
        let reports = SendableBox<[Int]>([])
        let flushes = SendableBox(0)
        let plugin = makeLoopPlugin(threshold: 2, debounce: .milliseconds(10), flushes: flushes) {
            count in reports.withValue { $0.append(count) }
        }

        burst(plugin, count: 4)
        #expect(reports.value == [3])

        // Wait for the debounce to actually fire rather than sleeping past it:
        // firing is what clears both the counter and the already-reported flag,
        // so a fresh burst is genuinely fresh news.
        try await poll(until: { flushes.value == 1 }, timeout: .seconds(5))
        #expect(flushes.value == 1, "the reset under test is the one the debounce flush performs")
        burst(plugin, count: 4)

        #expect(reports.value == [3, 3])
    }

    @Test("A steady edit rate under the threshold per interval is not reported as a loop")
    func steadyEditsAreNotALoop() async throws {
        let reports = SendableBox<[Int]>([])
        let plugin = makeLoopPlugin(threshold: 30, debounce: .milliseconds(100)) { count in
            reports.withValue { $0.append(count) }
        }
        var state = TestState()
        let entity = TestEntity(name: "0")
        state.items[entity.id] = entity

        // One edit every 25 ms for ~1 s: about 4 per debounce interval, 40 in all.
        for index in 1...40 {
            state.items.modify(entity.id) { $0.name = "\(index)" }
            plugin.drainAndScheduleFlush(&state)
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(reports.value.isEmpty, "the threshold is per debounce interval, not per quiet period")
    }

    // MARK: - Max wait

    @Test("A steady stream of edits cannot postpone the flush indefinitely")
    func steadyEditsStillFlush() async throws {
        try await assertSteadyEditsFlush(maxWait: nil, expectedWait: .seconds(1))
    }

    @Test("maxWait bounds how long edits stay pending")
    func explicitMaxWait() async throws {
        try await assertSteadyEditsFlush(maxWait: .milliseconds(200), expectedWait: .milliseconds(200))
    }

    private func assertSteadyEditsFlush(maxWait: Duration?, expectedWait: Duration) async throws {
        let clock = DebounceTestClock()
        defer { clock.advance(by: .seconds(60)) }
        let flushedNames = SendableBox<[String]>([])
        let writer = StateWriter<TestState>(keyPath: \.items) { writes, _ in
            flushedNames.withValue { $0.append(contentsOf: writes.map(\.name)) }
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer], debounce: .milliseconds(100), maxWait: maxWait,
            debounceNow: { clock.now }, sleepUntilDebounce: { await clock.sleep(until: $0) })
        var state = TestState()
        let entity = TestEntity(name: "0")
        state.items[entity.id] = entity

        // Virtual time advances only after the newly scheduled timer registers.
        // Executor contention can delay that handshake without consuming maxWait.
        for batch in 0..<2 {
            let start = clock.now
            var edit = 0
            while clock.now - start < expectedWait {
                let registrations = clock.deadlines.count
                edit += 1
                state.items.modify(entity.id) { $0.name = "\(batch):\(edit)" }
                plugin.afterReduce(state: &state, action: .noOp)
                try await poll(until: { clock.deadlines.count > registrations })
                let deadline = try #require(clock.deadlines.last)
                #expect(clock.deadlines.count == registrations + 1)
                #expect(deadline <= start + expectedWait, "edits must not push the timer past the oldest drain's cap")
                #expect(flushedNames.value.count == batch, "the current batch must stay buffered before its deadline")
                clock.advance(by: .milliseconds(25))
            }
            try await poll(until: { flushedNames.value.count > batch })
            try #require(
                flushedNames.value.count == batch + 1, "the timer must flush at maxWait without an explicit flush")
            #expect(flushedNames.value.last == "\(batch):\(edit)")
        }
    }

    @Test("Edits do not postpone the retry of a failed flush")
    func editsDoNotPostponeRetry() async throws {
        let attempts = SendableBox(0)
        let failed = TestEntity(name: "failed once")
        let persistedFailed = SendableBox(false)
        let writer = StateWriter<TestState>(keyPath: \.items) { writes, _ in
            attempts.withValue { $0 += 1 }
            if attempts.value == 1 { throw TestPersistError() }
            if writes.contains(where: { $0.id == failed.id }) { persistedFailed.value = true }
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer], debounce: .milliseconds(200), maxWait: .seconds(30), retry: Self.fastRetry)
        var state = TestState()
        state.items[failed.id] = failed
        plugin.afterReduce(state: &state, action: .noOp)
        try await poll(until: { attempts.value == 1 }, timeout: .seconds(5))

        // Keep editing another entity faster than the debounce. The retry is
        // due within tens of milliseconds; the max wait is pushed out of reach
        // so it can't be what flushes the failed row.
        let other = TestEntity(name: "0")
        state.items[other.id] = other
        let clock = ContinuousClock()
        let start = clock.now
        var index = 0
        while !persistedFailed.value, clock.now - start < .seconds(5) {
            index += 1
            state.items.modify(other.id) { $0.name = "\(index)" }
            plugin.afterReduce(state: &state, action: .noOp)
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(persistedFailed.value, "each drain cancelled the scheduled retry")
        await plugin.flush()
    }

    @Test("negative debounce clamps to zero and huge debounce does not overflow maxWait")
    func debounceClampingAndOverflowSafety() async throws {
        let huge = Duration(secondsComponent: .max / 2, attosecondsComponent: 0)
        let hugeWriter = StateWriter<TestState>(keyPath: \.items) { _, _ in }
        let hugePlugin = PersistencePlugin<TestState, TestAction>(writers: [hugeWriter], debounce: huge)
        await hugePlugin.flush()

        let flushed = AsyncStream<Void>.makeStream()
        let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in
            flushed.continuation.yield()
        }
        let plugin = PersistencePlugin<TestState, TestAction>(
            writers: [writer], debounce: .seconds(-5))
        var state = TestState()
        let entity = TestEntity(name: "Immediate")
        state.items[entity.id] = entity
        plugin.afterReduce(state: &state, action: .noOp)

        for await _ in flushed.stream { break }
    }

    @Test("deinit cancels pending debounce and retry timers without retaining self")
    func deinitCancelsTimers() {
        weak var weakPlugin: PersistencePlugin<TestState, TestAction>?
        do {
            let writer = StateWriter<TestState>(keyPath: \.items) { _, _ in }
            let plugin = PersistencePlugin<TestState, TestAction>(
                writers: [writer],
                debounce: .seconds(60),
                retry: RetryPolicy(maxAttempts: 3, baseDelay: .seconds(60), maxDelay: .seconds(60))
            )
            weakPlugin = plugin
            var state = TestState()
            let entity = TestEntity(name: "Pending")
            state.items[entity.id] = entity
            plugin.afterReduce(state: &state, action: .noOp)
        }
        #expect(weakPlugin == nil)
    }
}

@MainActor
private final class DebounceTestClock {
    private(set) var now = ContinuousClock.now
    private(set) var deadlines: [ContinuousClock.Instant] = []
    private var sleepers: [(ContinuousClock.Instant, CheckedContinuation<Void, Never>)] = []

    func sleep(until deadline: ContinuousClock.Instant) async {
        deadlines.append(deadline)
        guard deadline > now else { return }
        await withCheckedContinuation { sleepers.append((deadline, $0)) }
    }

    func advance(by duration: Duration) {
        now += duration
        let due = sleepers.filter { $0.0 <= now }
        sleepers.removeAll { $0.0 <= now }
        // Cancelled timers also resume; the plugin must reject their work.
        for (_, continuation) in due { continuation.resume() }
    }
}
