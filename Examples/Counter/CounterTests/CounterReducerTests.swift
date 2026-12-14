import Swidux
import Testing

@testable import Counter

@MainActor
@Suite("CounterReducer")
struct CounterReducerTests {
    let reducer = CounterReducer()
    let env = AppEnvironment.mock()

    // MARK: - Pure State Mutations

    @Test("add appends a new counter")
    func add() {
        var state = AppState()
        _ = reducer.reduce(state: &state, action: .add, environment: env)

        #expect(state.counters.count == 1)
        #expect(state.counters.first?.count == 0)
        #expect(state.counters.first?.name == "Counter 1")
    }

    @Test("add generates sequential names")
    func addSequentialNames() {
        var state = AppState()
        _ = reducer.reduce(state: &state, action: .add, environment: env)
        _ = reducer.reduce(state: &state, action: .add, environment: env)

        let names = state.counters.map(\.name)
        #expect(names == ["Counter 1", "Counter 2"])
    }

    @Test("add is dropped when at the max_counters cap")
    func addRespectsMaxCountersFlag() {
        var state = AppState()
        // Default ValueFlag fallback is 3 (declared in FeatureFlagsDemo.swift).
        _ = reducer.reduce(state: &state, action: .add, environment: env)
        _ = reducer.reduce(state: &state, action: .add, environment: env)
        _ = reducer.reduce(state: &state, action: .add, environment: env)
        #expect(state.counters.count == 3)

        // Fourth add should be a no-op.
        _ = reducer.reduce(state: &state, action: .add, environment: env)
        #expect(state.counters.count == 3)
    }

    @Test("remove deletes the counter")
    func remove() {
        var state = AppState()
        let counter = Counter(name: "Doomed")
        state.counters.append(counter)

        _ = reducer.reduce(state: &state, action: .remove(counter.id), environment: env)

        #expect(state.counters.isEmpty)
    }

    @Test("increment adds 1 to the counter's count")
    func increment() {
        var state = AppState()
        let counter = Counter(name: "Test", count: 5)
        state.counters.append(counter)

        _ = reducer.reduce(state: &state, action: .increment(counter.id), environment: env)

        #expect(state.counters.first { $0.id == counter.id }?.count == 6)
    }

    @Test("decrement subtracts 1 but floors at zero")
    func decrement() {
        var state = AppState()
        let counter = Counter(name: "Test", count: 1)
        state.counters.append(counter)

        _ = reducer.reduce(state: &state, action: .decrement(counter.id), environment: env)
        #expect(state.counters.first { $0.id == counter.id }?.count == 0)

        _ = reducer.reduce(state: &state, action: .decrement(counter.id), environment: env)
        #expect(state.counters.first { $0.id == counter.id }?.count == 0)
    }

    @Test("setName updates the counter name")
    func setName() {
        var state = AppState()
        let counter = Counter(name: "Old")
        state.counters.append(counter)

        _ = reducer.reduce(state: &state, action: .setName(counter.id, "New"), environment: env)

        #expect(state.counters.first { $0.id == counter.id }?.name == "New")
    }

    // MARK: - Effect Returns

    @Test("synchronous actions return nil effect")
    func syncActionsReturnNil() {
        var state = AppState()
        let counter = Counter()
        state.counters.append(counter)

        #expect(reducer.reduce(state: &state, action: .add, environment: env) == nil)
        #expect(reducer.reduce(state: &state, action: .increment(counter.id), environment: env) == nil)
        #expect(reducer.reduce(state: &state, action: .decrement(counter.id), environment: env) == nil)
        #expect(reducer.reduce(state: &state, action: .setName(counter.id, "X"), environment: env) == nil)
        #expect(reducer.reduce(state: &state, action: .remove(counter.id), environment: env) == nil)
    }

    @Test("incrementAsync returns a non-nil effect")
    func incrementAsyncReturnsEffect() {
        var state = AppState()
        let counter = Counter()
        state.counters.append(counter)

        let effect = reducer.reduce(state: &state, action: .incrementAsync(counter.id), environment: env)

        #expect(effect != nil)
    }

    // MARK: - Effect Execution

    @Test("incrementAsync effect dispatches .counter(.increment) after delay")
    func incrementAsyncDispatchesIncrement() async throws {
        var state = AppState()
        state.ui.asyncDelay = 0.01
        let counter = Counter()
        state.counters.append(counter)

        let effect = try #require(
            reducer.reduce(state: &state, action: .incrementAsync(counter.id), environment: env)
        )

        // Execute the effect with a capturing send function
        var dispatched: [AppAction] = []
        try await effect { action in
            dispatched.append(action)
        }

        #expect(dispatched.count == 1)
        if case .counter(.increment(let id)) = dispatched.first {
            #expect(id == counter.id)
        } else {
            Issue.record("Expected .counter(.increment), got \(String(describing: dispatched.first))")
        }
    }

    // MARK: - TestStore End-to-End Flow

    @Test("TestStore verifies async increment end-to-end")
    func incrementAsyncEndToEndWithTestStore() async throws {
        let testEnv = env
        let reducer = AppReducer()
        var initialState = AppState()
        initialState.ui.asyncDelay = 0.01

        let testStore = TestStore(
            initialState: initialState,
            reducer: reducer,
            environment: testEnv
        )

        try testStore.send(.counter(.add)) {
            let createdID = try #require(testStore.state.counters.first?.id)
            $0.counters = [Counter(id: createdID, name: "Counter 1", count: 0)]
        }
        let id = try #require(testStore.state.counters.first?.id)

        try testStore.send(.counter(.incrementAsync(id)))
        try await testStore.receive(.counter(.increment(id)), timeout: .seconds(10)) {
            $0.counters[0].count = 1
        }
        try await testStore.finish(timeout: .seconds(10))
    }
}
