import Swidux
import SwiduxMacroAccessFixtures
import Testing

@Suite("@Swidux cross-module observer access")
@MainActor
struct ObserverAccessTests {
    @Test("A public observer initializes internal state through its public default initializer")
    func publicDefaultInitializerHidesInternalState() {
        let observer = PublicMixedAccessStateObserver()

        #expect(observer.count == 7)
    }

    @Test("A package observer initializes module-private state across targets")
    func packageDefaultInitializerHidesInternalState() {
        let observer = PackageMixedAccessStateObserver()

        #expect(observer.count == 7)
    }

    @Test("A public sliced parent remains constructible from another module")
    func publicSlicedParentIsConstructible() {
        let defaultObserver = PublicParentStateObserver()
        let customObserver = PublicParentStateObserver(child: PublicChildStateObserver(value: 19))

        #expect(defaultObserver.child.value == 0)
        #expect(customObserver.child.value == 19)
    }

    @Test("A module-qualified slice preserves custom defaults for a non-defaulted child")
    func customSliceDefaultPreservesValue() {
        let observer = PublicCustomSliceParentStateObserver()

        #expect(observer.child.value == 42)
    }

    @Test("An undefaulted slice requires the child observer in its memberwise initializer")
    func requiredSliceInitializesFromChildObserver() {
        let observer = PublicRequiredSliceParentStateObserver(
            child: PublicCustomDefaultChildStateObserver(value: 99)
        )

        #expect(observer.child.value == 99)
    }

    @Test("Backticked keyword type and slice property names compile across modules")
    func backtickedKeywordIdentifiersRoundTrip() {
        let observer = BacktickSliceParentStateObserver()
        #expect(observer.switch.value == 12)

        let packed = BacktickSliceParentState(observer: observer)
        #expect(packed.switch.value == 12)
    }

    @Test("Container-capped public states inside private and internal enums compile and observe")
    func containerCappedStatesCompile() {
        let counts = makeContainerCappedObserverCounts()

        #expect(counts.privateCapped == 5)
        #expect(counts.internalCapped == 6)
    }

    @Test("Public extension inherits public access and preserves setter restrictions and optional defaults")
    func publicExtensionAndSetterRestrictionsCompile() {
        let observer = ExtendedFixture.InheritedState.Observer()
        #expect(observer.token == 9)
        #expect(observer.secret == "a")
        #expect(observer.subtitle == nil)

        let state = ExtendedFixture.InheritedState(observer: observer)
        #expect(state == ExtendedFixture.InheritedState())
    }
}
