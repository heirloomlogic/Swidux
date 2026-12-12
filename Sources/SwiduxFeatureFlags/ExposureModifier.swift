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
    /// The plugin evaluates the exposure exactly as the read did and records
    /// each distinct `(bucketingID, value)` once per session, so it's safe to
    /// attach this modifier to any view that displays a treatment. If the read
    /// passed a `bucketingID`, pass the same one here.
    ///
    /// ```swift
    /// if store.featureFlags.variant(of: .checkoutLayout) == .wizard {
    ///     WizardView()
    ///         .recordsExposure(
    ///             of: .checkoutLayout,
    ///             store: store,
    ///             state: \.featureFlags,
    ///             action: AppAction.featureFlags
    ///         )
    /// }
    /// ```
    public func recordsExposure<RootState, RootAction: Sendable, Variant>(
        of flag: VariantFlag<Variant>,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        state flags: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: flags,
                flagKey: flag.key,
                usesBucketing: true,
                bucketingID: bucketingID,
                recordAction: action(.recordExposure(of: flag, bucketingID: bucketingID))
            )
        )
    }

    /// Records an exposure for a boolean flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    ///
    /// If the read passed a `bucketingID`, pass the same one here.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: BoolFlag,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        state flags: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: flags,
                flagKey: flag.key,
                usesBucketing: true,
                bucketingID: bucketingID,
                recordAction: action(.recordExposure(of: flag, bucketingID: bucketingID))
            )
        )
    }

    /// Records an exposure for a scalar value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction: Sendable, Value: FlagScalar>(
        of flag: ValueFlag<Value>,
        store: Store<RootState, RootAction>,
        state flags: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: flags,
                flagKey: flag.key,
                usesBucketing: false,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }
}

struct ExposureSliceKey: Equatable {
    let scopedDefinition: FlagDefinition?
    let scopedOverride: FlagValue?
    let resolvedUserID: String?
    let resolvedDeviceID: String
}

struct ExposureTrigger: Equatable {
    let slice: ExposureSliceKey
    let bucketingID: String?
}

struct ExposureModifier<RootState: SwiduxObservable, RootAction: Sendable>: ViewModifier {
    let store: Store<RootState, RootAction>
    let sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>
    let flagKey: String
    let usesBucketing: Bool
    let bucketingID: String?
    let recordAction: RootAction

    func body(content: Content) -> some View {
        let trigger = Self.trigger(
            for: store,
            sliceKeyPath: sliceKeyPath,
            flagKey: flagKey,
            usesBucketing: usesBucketing,
            bucketingID: bucketingID
        )
        content
            .onAppear {
                store.send(recordAction)
            }
            .onChange(of: trigger) {
                store.send(recordAction)
            }
    }

    static func trigger(
        for store: Store<RootState, RootAction>,
        sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>,
        flagKey: String,
        usesBucketing: Bool = true,
        bucketingID: String?
    ) -> ExposureTrigger {
        let observer = store.observer[keyPath: sliceKeyPath]
        return ExposureTrigger(
            slice: ExposureSliceKey(
                scopedDefinition: observer.config.flags[flagKey],
                scopedOverride: observer.localOverrides[flagKey],
                resolvedUserID: usesBucketing ? observer.resolvedUserID : nil,
                resolvedDeviceID: usesBucketing ? observer.resolvedDeviceID : ""
            ),
            bucketingID: bucketingID
        )
    }
}
