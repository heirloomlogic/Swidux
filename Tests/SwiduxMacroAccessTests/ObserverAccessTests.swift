import Swidux
import SwiduxMacroAccessFixtures
import Testing

@Suite("@Swidux cross-module observer access")
@MainActor
struct ObserverAccessTests {
    @Test("A public observer projects public state while hiding internal state")
    func publicProjectionHidesInternalState() {
        let observer = PublicMixedAccessState.makeObserver(from: .init())

        #expect(observer.count == 7)
    }

    @Test("A package observer projects package state across targets")
    func packageProjectionHidesInternalState() {
        let observer = PackageMixedAccessState.makeObserver(from: .init())

        #expect(observer.count == 7)
    }

    @Test("A public sliced parent projects child slices across modules")
    func publicSlicedParentProjects() {
        let defaultObserver = PublicParentState.makeObserver(from: .init())
        let customObserver = PublicParentState.makeObserver(
            from: PublicParentState(child: PublicChildState(value: 19))
        )

        #expect(defaultObserver.child.value == 0)
        #expect(customObserver.child.value == 19)
    }

    @Test("A module-qualified slice preserves custom defaults for a non-defaulted child")
    func customSliceDefaultPreservesValue() {
        let observer = PublicCustomSliceParentState.makeObserver(from: .init())

        #expect(observer.child.value == 42)
    }

    @Test("An undefaulted slice projects its child state across modules")
    func requiredSliceProjectsChildState() {
        let state = PublicRequiredSliceParentState(
            child: PublicCustomDefaultChildState(value: 99)
        )
        let observer = PublicRequiredSliceParentState.makeObserver(from: state)

        #expect(observer.child.value == 99)
    }

    @Test("Idiomatic @Swidux state supports undefaulted let, Self defaults, and bare nested types")
    func idiomaticStateCompilesAndUpdatesViaStore() {
        let store = Store<PublicIdiomaticState, PublicIdiomaticState.Phase>(
            initialState: PublicIdiomaticState(deviceID: "dev-123"),
            reducer: { state, action in
                state.phase = action
                return nil
            }
        )

        #expect(store.deviceID == "dev-123")
        #expect(store.phase == .idle)
        #expect(store.limit == 5)

        store.send(.ready)
        #expect(store.phase == .ready)
        #expect(store.state.phase == .ready)
    }

    @Test("Backticked keyword type and slice property names compile across modules")
    func backtickedKeywordIdentifiersProject() {
        let observer = BacktickSliceParentState.makeObserver(from: .init())
        #expect(observer.switch.value == 12)
    }

    @Test("Container-capped public states inside private and internal enums compile and observe")
    func containerCappedStatesCompile() {
        let counts = makeContainerCappedObserverCounts()

        #expect(counts.privateCapped == 5)
        #expect(counts.internalCapped == 6)
    }

    @Test("Public extension inherits public access and projects read-only observer properties")
    func publicExtensionAndReadOnlyProjectionCompile() {
        let state = ExtendedFixture.InheritedState()
        let observer = ExtendedFixture.InheritedState.makeObserver(from: state)
        #expect(observer.token == 9)
        #expect(observer.secret == "a")
        #expect(observer.subtitle == nil)
    }

    @Test("Public and package extensions propagate visibility through unmarked nested namespaces")
    func extensionNestedNamespacesCompile() {
        let publicObserver = ExtendedFixture.Middle.NestedState.makeObserver(from: .init())
        let packageObserver = PackageExtendedFixture.Middle.NestedState.makeObserver(from: .init())
        #expect(publicObserver.count == 4)
        #expect(packageObserver.count == 8)
    }

    @Test("UsableFromInline @Swidux states support @inlinable Store and Observer access across modules")
    func usableFromInlineCrossModuleAccessCompiles() {
        let result = runUsableFromInlineStoreAcrossModules()
        #expect(result.count == 9)
        #expect(result.childValue == 11)
        #expect(result.observerCount == 9)

        #expect(runInlineNamespaceStateStoreAcrossModules() == 20)
        #expect(runPackageUsableFromInlineStoreAcrossModules() == 17)
        #expect(runPublicWithUsableFromInlineMemberAcrossModules() == 25)
    }
}
