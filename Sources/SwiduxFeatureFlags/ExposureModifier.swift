//
//  ExposureModifier.swift
//  SwiduxFeatureFlags
//

public import Swidux
public import SwiftUI

extension View {
    /// Records an exposure for the given variant flag when this view appears
    /// and whenever evaluation-relevant state changes while mounted.
    ///
    /// Sugar over dispatching `.featureFlags(.recordExposure(of:bucketingID:))`.
    /// The plugin evaluates the exposure identically to the read and records
    /// each distinct `(bucketingID, value)` once per session. Attach the modifier
    /// outside any arm branch on the view that renders the choice so every
    /// cohort arm is recorded equally:
    ///
    /// ```swift
    /// Group {
    ///     if store.featureFlags.variant(of: .checkoutLayout) == .wizard {
    ///         WizardView()
    ///     } else {
    ///         ClassicCheckoutView()
    ///     }
    /// }
    /// .recordsExposure(
    ///     of: .checkoutLayout,
    ///     store: store,
    ///     state: \.featureFlags,
    ///     action: AppAction.featureFlags
    /// )
    /// ```
    ///
    /// - Parameters:
    ///   - flag: Typed variant flag whose rendered choice is observed.
    ///   - bucketingID: Explicit bucketing identity matching the read, or `nil`
    ///     for the plugin's resolved identity.
    ///   - store: Host app's ``/Swidux/Store``.
    ///   - flags: Key path to the observed `FeatureFlagsStateObserver` slice.
    ///   - action: Lifts a ``FeatureFlagsAction`` into `RootAction`.
    /// - Returns: A view that records exposures while visible.
    public func recordsExposure<RootState, RootAction: Sendable, Variant>(
        of flag: VariantFlag<Variant>,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        state flags: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        action: @escaping @MainActor (FeatureFlagsAction) -> RootAction
    ) -> some View where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: flags,
                flagKey: flag.key,
                bucketingID: bucketingID,
                tracksIdentity: true,
                makeRecordAction: { action(.recordExposure(of: flag, bucketingID: bucketingID)) }
            )
        )
    }

    /// Records an exposure for a boolean flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    ///
    /// If the read passed a `bucketingID`, pass the same one here.
    ///
    /// - Parameters:
    ///   - flag: Typed boolean flag whose rendered value is observed.
    ///   - bucketingID: Explicit bucketing identity matching the read, or `nil`
    ///     for the plugin's resolved identity.
    ///   - store: Host app's ``/Swidux/Store``.
    ///   - flags: Key path to the observed `FeatureFlagsStateObserver` slice.
    ///   - action: Lifts a ``FeatureFlagsAction`` into `RootAction`.
    /// - Returns: A view that records exposures while visible.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: BoolFlag,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        state flags: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        action: @escaping @MainActor (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: flags,
                flagKey: flag.key,
                bucketingID: bucketingID,
                tracksIdentity: true,
                makeRecordAction: { action(.recordExposure(of: flag, bucketingID: bucketingID)) }
            )
        )
    }

    /// Records an exposure for a scalar value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    ///
    /// - Parameters:
    ///   - flag: Typed value flag whose rendered value is observed.
    ///   - store: Host app's ``/Swidux/Store``.
    ///   - flags: Key path to the observed `FeatureFlagsStateObserver` slice.
    ///   - action: Lifts a ``FeatureFlagsAction`` into `RootAction`.
    /// - Returns: A view that records exposures while visible.
    public func recordsExposure<RootState, RootAction: Sendable, Value: FlagScalar>(
        of flag: ValueFlag<Value>,
        store: Store<RootState, RootAction>,
        state flags: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        action: @escaping @MainActor (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: flags,
                flagKey: flag.key,
                bucketingID: nil,
                tracksIdentity: false,
                makeRecordAction: { action(.recordExposure(of: flag)) }
            )
        )
    }
}

struct ExposureSliceKey: Equatable {
    let scopedDefinition: FlagDefinition?
    let scopedOverride: FlagValue?
    let effectiveBucketingID: String?
}

struct ExposureTrigger: Equatable {
    let storeID: ObjectIdentifier
    let flagKey: String
    let slice: ExposureSliceKey
}

struct ExposureVisibilityGate: Equatable {
    private(set) var isVisible = false
    private(set) var activeTrigger: ExposureTrigger?

    mutating func onAppear(trigger: ExposureTrigger) -> Bool {
        isVisible = true
        guard activeTrigger != trigger else { return false }
        activeTrigger = trigger
        return true
    }

    mutating func onDisappear() {
        isVisible = false
        activeTrigger = nil
    }

    mutating func onChange(trigger: ExposureTrigger) -> Bool {
        guard isVisible, activeTrigger != trigger else { return false }
        activeTrigger = trigger
        return true
    }
}

struct ExposureModifier<RootState: SwiduxObservable, RootAction: Sendable>: ViewModifier {
    let store: Store<RootState, RootAction>
    let sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>
    let flagKey: String
    let bucketingID: String?
    let tracksIdentity: Bool
    let makeRecordAction: @MainActor () -> RootAction

    @SwiftUI.State private var gate = ExposureVisibilityGate()

    func body(content: Content) -> some View {
        let trigger = Self.trigger(
            for: store,
            sliceKeyPath: sliceKeyPath,
            flagKey: flagKey,
            bucketingID: bucketingID,
            tracksIdentity: tracksIdentity
        )
        content
            .onAppear {
                if gate.onAppear(trigger: trigger) {
                    store.send(makeRecordAction())
                }
            }
            .onDisappear {
                gate.onDisappear()
            }
            .onChange(of: trigger) { _, next in
                if gate.onChange(trigger: next) {
                    store.send(makeRecordAction())
                }
            }
    }

    static func trigger(
        for store: Store<RootState, RootAction>,
        sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        flagKey: String,
        bucketingID: String?,
        tracksIdentity: Bool = true
    ) -> ExposureTrigger {
        let observer = store.observer[keyPath: sliceKeyPath]
        let effectiveID: String? =
            if tracksIdentity {
                FeatureFlagsState.normalizedIdentity(bucketingID) ?? observer.defaultBucketingID
            } else {
                nil
            }
        return ExposureTrigger(
            storeID: ObjectIdentifier(store),
            flagKey: flagKey,
            slice: ExposureSliceKey(
                scopedDefinition: observer.config.flags[flagKey],
                scopedOverride: observer.localOverrides[flagKey],
                effectiveBucketingID: effectiveID
            )
        )
    }
}
