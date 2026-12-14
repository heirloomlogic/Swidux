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
        let wasOnMainThread = Mutex(false)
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
        defer { store.cancelEffects() }

        store.send(.counter(.incrementAsync(targetID)))

        var signals = dispatched.makeAsyncIterator()
        await signals.next()

        #expect(!wasOnMainThread.withLock { $0 }, "Effect body should NOT run on the main thread")
    }

    @Test("Effect sends hop back to MainActor inside Store dispatch")
    @MainActor
    func storeDeliversEffectSendOnMainActor() async throws {
        let sendWasOnMainThread = Mutex(false)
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
        defer { store.cancelEffects() }

        store.send(.counter(.incrementAsync(targetID)))

        var signals = dispatched.makeAsyncIterator()
        await signals.next()

        #expect(sendWasOnMainThread.withLock { $0 }, "Follow-up dispatch should execute on MainActor")
    }
}
