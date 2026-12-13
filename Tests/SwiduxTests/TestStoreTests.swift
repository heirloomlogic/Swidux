//
//  TestStoreTests.swift
//  SwiduxTests
//

import Foundation
import Testing

@testable import Swidux

@Swidux
private nonisolated struct HarnessState: Equatable, Sendable {
    var count: Int = 0
    var status: String = "idle"
}

private enum HarnessAction: Sendable, Equatable {
    case increment
    case load
    case loaded(Int)
    case startJob
    case cancelJob
    case jobCancelled
    case step1
    case step2
}

@Suite("TestStore")
@MainActor
struct TestStoreTests {
    private func makeHarness(
        undo: UndoPlugin<HarnessState, HarnessAction>? = nil,
        plugins: [any SwiduxPlugin<HarnessState, HarnessAction>] = [],
        exhaustivity: Exhaustivity = .on
    ) -> TestStore<HarnessState, HarnessAction> {
        TestStore(
            initialState: HarnessState(),
            reducer: { state, action in
                switch action {
                case .increment:
                    state.count += 1
                    return nil
                case .load:
                    state.status = "loading"
                    return Effect { send in
                        try await Task.sleep(for: .milliseconds(15))
                        await send(.loaded(42))
                    }
                case .loaded(let value):
                    state.status = "done"
                    state.count = value
                    return nil
                case .startJob:
                    state.status = "running"
                    return .cancellable(id: "job", onCancel: .jobCancelled) { _ in
                        try await Task.sleep(for: .seconds(60))
                    }
                case .cancelJob:
                    state.status = "cancelling"
                    return .cancel(id: "job")
                case .jobCancelled:
                    state.status = "cancelled"
                    return nil
                case .step1:
                    state.count = 10
                    return Effect.send(.step2)
                case .step2:
                    state.count = 20
                    return nil
                }
            },
            undo: undo,
            plugins: plugins,
            exhaustivity: exhaustivity
        )
    }

    @Test("send, receive, and finish verify synchronous and asynchronous transitions")
    func sendReceiveAndFinish() async throws {
        let store = makeHarness()

        try store.send(.increment) {
            $0.count = 1
        }
        try store.send(.load) {
            $0.status = "loading"
        }
        try await store.receive(.loaded(42), timeout: .seconds(10)) {
            $0.status = "done"
            $0.count = 42
        }
        try await store.finish(timeout: .seconds(10))
        #expect(store.count == 42)
        #expect(store.status == "done")
    }

    @Test("receive tracks per-action state snapshots even when later actions arrive early")
    func receiveSnapshotsPreserveOrder() async throws {
        let store = makeHarness()

        try store.send(.step1) {
            $0.count = 10
        }
        // Let step2 complete before calling receive.
        try await store.store.waitForEffects(timeout: .seconds(10))

        try await store.receive(.step2, timeout: .seconds(10)) {
            $0.count = 20
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("send and receive detect state and action mismatches")
    func mismatchesThrowTypedErrors() async throws {
        let store = makeHarness()

        let stateError = #expect(throws: TestStoreError.self) {
            try store.send(.increment) {
                $0.count = 999
            }
        }
        if case .stateMismatch = stateError {
        } else {
            Issue.record("Expected stateMismatch, got \(String(describing: stateError))")
        }

        try store.send(.load) {
            $0.status = "loading"
        }
        let actionError = await #expect(throws: TestStoreError.self) {
            try await store.receive(.increment, timeout: .seconds(10))
        }
        if case .unexpectedAction = actionError {
        } else {
            Issue.record("Expected unexpectedAction, got \(String(describing: actionError))")
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("finish catches unreceived actions and active effect timeouts")
    func finishCatchesUnreceivedAndInFlight() async throws {
        let store = makeHarness()
        try store.send(.load) {
            $0.status = "loading"
        }
        try await store.store.waitForEffects(timeout: .seconds(10))

        let unreceived = await #expect(throws: TestStoreError.self) {
            try await store.finish()
        }
        if case .unreceivedActionsRemaining(let count, _) = unreceived {
            #expect(count == 1)
        } else {
            Issue.record("Expected unreceivedActionsRemaining, got \(String(describing: unreceived))")
        }

        try await store.receive(.loaded(42), timeout: .seconds(10)) {
            $0.status = "done"
            $0.count = 42
        }
        try await store.finish(timeout: .seconds(10))

        // Active long-running job times out in finish.
        try store.send(.startJob) {
            $0.status = "running"
        }
        let timedOut = await #expect(throws: TestStoreError.self) {
            try await store.finish(timeout: .milliseconds(25))
        }
        if case .inFlightEffectsRemaining = timedOut {
        } else {
            Issue.record("Expected inFlightEffectsRemaining, got \(String(describing: timedOut))")
        }
        store.cancelEffects()
        try await store.receive(.jobCancelled, timeout: .seconds(10)) {
            $0.status = "cancelled"
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("synchronous onCancel report is captured as a received action")
    func onCancelReportCaptured() async throws {
        let store = makeHarness()
        try store.send(.startJob) {
            $0.status = "running"
        }
        try store.send(.cancelJob) {
            $0.status = "cancelling"
        }
        try await store.receive(.jobCancelled, timeout: .seconds(10)) {
            $0.status = "cancelled"
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("receive times out when no action arrives")
    func receiveTimeoutThrows() async {
        let store = makeHarness()
        let error = await #expect(throws: TestStoreError.self) {
            try await store.receive(.increment, timeout: .milliseconds(20))
        }
        if case .timedOutWaitingForAction = error {
        } else {
            Issue.record("Expected timedOutWaitingForAction, got \(String(describing: error))")
        }
    }

    @Test("exhaustivity on catches omitted assert blocks when state changes")
    func exhaustivityOnRejectsOmittedStateAssertions() async throws {
        let store = makeHarness()
        let sendError = #expect(throws: TestStoreError.self) {
            try store.send(.increment)
        }
        if case .stateMismatch = sendError {
        } else {
            Issue.record("Expected stateMismatch on send without assert, got \(String(describing: sendError))")
        }

        try store.send(.step1) {
            $0.count = 10
        }
        let receiveError = await #expect(throws: TestStoreError.self) {
            try await store.receive(.step2, timeout: .seconds(10))
        }
        if case .stateMismatch = receiveError {
        } else {
            Issue.record("Expected stateMismatch on receive without assert, got \(String(describing: receiveError))")
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("stateMismatch populates structured field differences and formatted description")
    func stateMismatchPopulatesFieldDifferences() async throws {
        let store = makeHarness()
        let mismatch = #expect(throws: TestStoreError.self) {
            try store.send(.increment) {
                $0.count = 99
                $0.status = "other"
            }
        }
        if case .stateMismatch(_, _, let differences) = mismatch {
            #expect(differences.contains { $0.contains("count:") })
            #expect(differences.contains { $0.contains("status:") })
            #expect(mismatch?.description.contains("Differences:") == true)
        } else {
            Issue.record("Expected stateMismatch, got \(String(describing: mismatch))")
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("exhaustivity off skips omitted assert closures and unreceived finish checks")
    func exhaustivityOffSkipsOmittedAssertions() async throws {
        let store = makeHarness(exhaustivity: .off)
        try store.send(.load)
        try await store.finish(timeout: .seconds(10))
        #expect(store.count == 42)
        #expect(store.status == "done")
    }

    @Test("undo and redo verify restored and reapplied state")
    func undoAndRedoAssertions() async throws {
        let undo = UndoPlugin<HarnessState, HarnessAction>()
        let store = makeHarness(undo: undo)

        try store.send(.increment) {
            $0.count = 1
        }
        try store.undo {
            $0.count = 0
        }
        let wrongRedo = #expect(throws: TestStoreError.self) {
            try store.redo {
                $0.count = 99
            }
        }
        if case .stateMismatch = wrongRedo {
        } else {
            Issue.record("Expected stateMismatch on wrong redo assertion, got \(String(describing: wrongRedo))")
        }
        try store.undo {
            $0.count = 0
        }
        try store.redo {
            $0.count = 1
        }
        try await store.finish(timeout: .seconds(10))
    }

    @Test("cancel(id:), flush(timeout:), and SwiduxReducer init work on TestStore")
    func cancelFlushAndReducerInit() async throws {
        let store = makeHarness()
        try store.send(.startJob) {
            $0.status = "running"
        }
        store.cancel(id: "job")
        try await store.receive(.jobCancelled, timeout: .seconds(10)) {
            $0.status = "cancelled"
        }
        let flushed = await store.flush(timeout: .seconds(10))
        #expect(flushed)
        try await store.finish(timeout: .seconds(10))

        let reducerStore = TestStore<HarnessState, HarnessAction>(
            initialState: HarnessState(),
            reducer: HarnessIncrementReducer()
        )
        try reducerStore.send(.increment) {
            $0.count = 1
        }
        try await reducerStore.finish(timeout: .seconds(10))
    }

    @Test("stateMismatch reports Data hex bytes, sub-second Date differences, and order-independent Set diffs")
    func dataDateAndSetDifferences() throws {
        func makeDiffStore() -> TestStore<DiffTestState, DiffTestAction> {
            TestStore(
                initialState: DiffTestState(),
                reducer: { state, action in
                    if case .update(let data, let date, let tags) = action {
                        state.payload = data
                        state.stamp = date
                        state.tags = tags
                    }
                    return nil
                }
            )
        }

        // 1. Equal-length Data differing in first 32 bytes and sub-second Date, plus equal Set in different order.
        let store1 = makeDiffStore()
        let actualData1 = Data(repeating: 0xAA, count: 16)
        let expectedData1 = Data(repeating: 0xBB, count: 16)
        let actualDate1 = Date(timeIntervalSinceReferenceDate: 100.000_1)
        let expectedDate1 = Date(timeIntervalSinceReferenceDate: 100.000_9)
        let mismatch1 = #expect(throws: TestStoreError.self) {
            try store1.send(.update(actualData1, actualDate1, Set(["a", "b", "c"]))) {
                $0.payload = expectedData1
                $0.stamp = expectedDate1
                $0.tags = Set(["c", "a", "b"])
            }
        }
        if case .stateMismatch(_, _, let diffs1) = mismatch1 {
            #expect(diffs1.contains { $0.contains("payload:") && $0.contains("0x") })
            #expect(diffs1.contains { $0.contains("stamp:") })
            #expect(!diffs1.contains { $0.contains("tags:") }, "equal Set must not produce false-positive diff")
        } else {
            Issue.record("Expected stateMismatch, got \(String(describing: mismatch1))")
        }

        // 2. Equal-length Data >32 bytes differing only at byte 40, plus unequal Set elements.
        let store2 = makeDiffStore()
        let actualData2 = Data(repeating: 0x11, count: 64)
        var expectedData2 = Data(repeating: 0x11, count: 64)
        expectedData2[40] = 0x7F
        let mismatch2 = #expect(throws: TestStoreError.self) {
            try store2.send(.update(actualData2, actualDate1, Set(["kept", "extra"]))) {
                $0.payload = expectedData2
                $0.stamp = actualDate1
                $0.tags = Set(["kept", "wanted"])
            }
        }
        if case .stateMismatch(_, _, let diffs2) = mismatch2 {
            #expect(
                diffs2.contains {
                    $0.contains("payload:") && $0.contains("first difference at byte 40: 0x7f vs 0x11")
                }
            )
            #expect(diffs2.contains { $0.contains("tags: missing") && $0.contains("wanted") })
            #expect(diffs2.contains { $0.contains("tags: unexpected") && $0.contains("extra") })
        } else {
            Issue.record("Expected stateMismatch, got \(String(describing: mismatch2))")
        }
    }
}

@Swidux
private nonisolated struct DiffTestState: Equatable, Sendable {
    var payload: Data = Data()
    var stamp: Date = Date(timeIntervalSinceReferenceDate: 100.0)
    var tags: Set<String> = []
}

private enum DiffTestAction: Sendable {
    case update(Data, Date, Set<String>)
}

private struct HarnessIncrementReducer: SwiduxReducer {
    func reduce(
        state: inout HarnessState,
        action: HarnessAction,
        environment _: Void
    ) -> Effect<HarnessAction>? {
        if case .increment = action {
            state.count += 1
        }
        return nil
    }
}
