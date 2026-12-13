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
        try await store.receive(.loaded(42)) {
            $0.status = "done"
            $0.count = 42
        }
        try await store.finish()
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
        try await store.store.waitForEffects(timeout: .seconds(2))

        try await store.receive(.step2) {
            $0.count = 20
        }
        try await store.finish()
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
            try await store.receive(.increment)
        }
        if case .unexpectedAction = actionError {
        } else {
            Issue.record("Expected unexpectedAction, got \(String(describing: actionError))")
        }
        try await store.finish()
    }

    @Test("finish catches unreceived actions and active effect timeouts")
    func finishCatchesUnreceivedAndInFlight() async throws {
        let store = makeHarness()
        try store.send(.load) {
            $0.status = "loading"
        }
        try await store.store.waitForEffects(timeout: .seconds(2))

        let unreceived = await #expect(throws: TestStoreError.self) {
            try await store.finish()
        }
        if case .unreceivedActionsRemaining(let count, _) = unreceived {
            #expect(count == 1)
        } else {
            Issue.record("Expected unreceivedActionsRemaining, got \(String(describing: unreceived))")
        }

        try await store.receive(.loaded(42)) {
            $0.status = "done"
            $0.count = 42
        }
        try await store.finish()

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
        try await store.receive(.jobCancelled) {
            $0.status = "cancelled"
        }
        try await store.finish()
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
        try await store.receive(.jobCancelled) {
            $0.status = "cancelled"
        }
        try await store.finish()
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
            try await store.receive(.step2)
        }
        if case .stateMismatch = receiveError {
        } else {
            Issue.record("Expected stateMismatch on receive without assert, got \(String(describing: receiveError))")
        }
        try await store.finish()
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
        try await store.finish()
    }

    @Test("exhaustivity off skips omitted assert closures and unreceived finish checks")
    func exhaustivityOffSkipsOmittedAssertions() async throws {
        let store = makeHarness(exhaustivity: .off)
        try store.send(.load)
        try await store.finish()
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
        try await store.finish()
    }

    @Test("cancel(id:), flush(timeout:), and SwiduxReducer init work on TestStore")
    func cancelFlushAndReducerInit() async throws {
        let store = makeHarness()
        try store.send(.startJob) {
            $0.status = "running"
        }
        store.cancel(id: "job")
        try await store.receive(.jobCancelled) {
            $0.status = "cancelled"
        }
        let flushed = await store.flush(timeout: .seconds(1))
        #expect(flushed)
        try await store.finish()

        let reducerStore = TestStore<HarnessState, HarnessAction>(
            initialState: HarnessState(),
            reducer: HarnessIncrementReducer()
        )
        try reducerStore.send(.increment) {
            $0.count = 1
        }
        try await reducerStore.finish()
    }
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
