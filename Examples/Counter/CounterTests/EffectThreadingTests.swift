import Foundation
import Swidux
import Synchronization
import Testing

@testable import Counter

@Suite("Effect Threading")
struct EffectThreadingTests {
    @Test("Store runs effect bodies off MainActor")
    @MainActor
    func storeRunsEffectBodyOffMainActor() async throws {
        let wasOnMainThread = Mutex<Bool?>(nil)
        let (dispatched, dispatchedIn) = AsyncStream<Void>.makeStream()
        let targetID = UUID()

        let store = Store<AppState, AppAction>(
            initialState: AppState(),
            reducer: { _, action in
                guard case .counter(.incrementAsync(let id)) = action else { return nil }
                return .init { send in
                    wasOnMainThread.withLock { $0 = Thread.isMainThread }
                    await send(.counter(.increment(id)))
                    dispatchedIn.yield()
                }
            }
        )
        defer {
            dispatchedIn.finish()
            store.cancelEffects()
        }

        store.send(.counter(.incrementAsync(targetID)))

        try await awaitSignal(dispatched)

        #expect(
            wasOnMainThread.withLock { $0 } == false,
            "Effect body should NOT run on the main thread"
        )
    }

    @Test("Effect sends hop back to MainActor inside Store dispatch")
    @MainActor
    func storeDeliversEffectSendOnMainActor() async throws {
        let sendWasOnMainThread = Mutex<Bool?>(nil)
        let (dispatched, dispatchedIn) = AsyncStream<Void>.makeStream()
        let targetID = UUID()

        let store = Store<AppState, AppAction>(
            initialState: AppState(),
            reducer: { _, action in
                switch action {
                case .counter(.incrementAsync(let id)):
                    return .init { send in
                        await send(.counter(.increment(id)))
                    }
                case .counter(.increment):
                    sendWasOnMainThread.withLock { $0 = Thread.isMainThread }
                    dispatchedIn.yield()
                    return nil
                default:
                    return nil
                }
            }
        )
        defer {
            dispatchedIn.finish()
            store.cancelEffects()
        }

        store.send(.counter(.incrementAsync(targetID)))

        try await awaitSignal(dispatched)

        #expect(
            sendWasOnMainThread.withLock { $0 } == true,
            "Follow-up dispatch should execute on MainActor"
        )
    }

    nonisolated private func awaitSignal(
        _ stream: AsyncStream<Void>,
        timeout: Duration = .seconds(10)
    ) async throws {
        struct SignalTimeoutError: Error {}
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                guard await iterator.next() != nil else {
                    throw SignalTimeoutError()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw SignalTimeoutError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }
}
