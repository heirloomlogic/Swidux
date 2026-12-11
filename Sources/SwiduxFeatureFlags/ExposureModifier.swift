//
//  ExposureModifier.swift
//  SwiduxFeatureFlags
//

import Swidux
import SwiftUI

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
    ///         .recordsExposure(of: .checkoutLayout, store: store, action: AppAction.featureFlags)
    /// }
    /// ```
    public func recordsExposure<RootState, RootAction: Sendable, Variant>(
        of flag: VariantFlag<Variant>,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: nil,
                flagKey: flag.key,
                usesBucketing: true,
                bucketingID: bucketingID,
                recordAction: action(.recordExposure(of: flag, bucketingID: bucketingID))
            )
        )
    }

    /// Records an exposure for a variant flag using an explicit key path to
    /// the observed `FeatureFlagsStateObserver` slice (bypassing reflection).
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
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: nil,
                flagKey: flag.key,
                usesBucketing: true,
                bucketingID: bucketingID,
                recordAction: action(.recordExposure(of: flag, bucketingID: bucketingID))
            )
        )
    }

    /// Records an exposure for a boolean flag using an explicit key path to
    /// the observed `FeatureFlagsStateObserver` slice (bypassing reflection).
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

    /// Records an exposure for a `Bool` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<Bool>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: nil,
                flagKey: flag.key,
                usesBucketing: false,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for a `Bool` value flag using an explicit key path
    /// to the observed `FeatureFlagsStateObserver` slice.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<Bool>,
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

    /// Records an exposure for an `Int` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<Int>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: nil,
                flagKey: flag.key,
                usesBucketing: false,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for an `Int` value flag using an explicit key path
    /// to the observed `FeatureFlagsStateObserver` slice.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<Int>,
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

    /// Records an exposure for a `Double` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<Double>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: nil,
                flagKey: flag.key,
                usesBucketing: false,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for a `Double` value flag using an explicit key path
    /// to the observed `FeatureFlagsStateObserver` slice.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<Double>,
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

    /// Records an exposure for a `String` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<String>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                sliceKeyPath: nil,
                flagKey: flag.key,
                usesBucketing: false,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for a `String` value flag using an explicit key path
    /// to the observed `FeatureFlagsStateObserver` slice.
    public func recordsExposure<RootState, RootAction: Sendable>(
        of flag: ValueFlag<String>,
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
    let fullConfig: FeatureFlagsConfig?
    let fullOverrides: [String: FlagValue]?
    let resolvedUserID: String?
    let resolvedDeviceID: String
}

struct ExposureTrigger: Equatable {
    let slice: ExposureSliceKey?
    let bucketingID: String?
}

struct ExposureModifier<RootState: SwiduxObservable, RootAction: Sendable>: ViewModifier {
    let store: Store<RootState, RootAction>
    let sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>?
    let flagKey: String?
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
        bucketingID: String?
    ) -> ExposureTrigger {
        trigger(
            for: store,
            sliceKeyPath: nil,
            flagKey: nil,
            usesBucketing: true,
            bucketingID: bucketingID
        )
    }

    static func trigger(
        for store: Store<RootState, RootAction>,
        sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>? = nil,
        flagKey: String? = nil,
        usesBucketing: Bool = true,
        bucketingID: String?
    ) -> ExposureTrigger {
        ExposureTrigger(
            slice: sliceKey(
                for: store,
                sliceKeyPath: sliceKeyPath,
                flagKey: flagKey,
                usesBucketing: usesBucketing
            ),
            bucketingID: bucketingID
        )
    }

    private static func sliceKey(
        for store: Store<RootState, RootAction>,
        sliceKeyPath: KeyPath<RootState.Observer, FeatureFlagsStateObserver>?,
        flagKey: String?,
        usesBucketing: Bool
    ) -> ExposureSliceKey? {
        if let sliceKeyPath {
            let observer = store.observer[keyPath: sliceKeyPath]
            return makeSliceKey(
                config: observer.config,
                localOverrides: observer.localOverrides,
                resolvedUserID: usesBucketing ? observer.resolvedUserID : nil,
                resolvedDeviceID: usesBucketing ? observer.resolvedDeviceID : "",
                flagKey: flagKey
            )
        }
        if let observer = findUniqueFeatureFlagsObserver(in: store.observer) {
            return makeSliceKey(
                config: observer.config,
                localOverrides: observer.localOverrides,
                resolvedUserID: usesBucketing ? observer.resolvedUserID : nil,
                resolvedDeviceID: usesBucketing ? observer.resolvedDeviceID : "",
                flagKey: flagKey
            )
        }
        if let plugin = store.plugins.lazy
            .compactMap({ $0 as? FeatureFlagsPlugin<RootState, RootAction> }).first
        {
            let slice = store.state[keyPath: plugin.stateKeyPath]
            return makeSliceKey(
                config: slice.config,
                localOverrides: slice.localOverrides,
                resolvedUserID: usesBucketing ? slice.resolvedUserID : nil,
                resolvedDeviceID: usesBucketing ? slice.resolvedDeviceID : "",
                flagKey: flagKey
            )
        }
        return nil
    }

    private static func makeSliceKey(
        config: FeatureFlagsConfig,
        localOverrides: [String: FlagValue],
        resolvedUserID: String?,
        resolvedDeviceID: String,
        flagKey: String?
    ) -> ExposureSliceKey {
        if let flagKey {
            return ExposureSliceKey(
                scopedDefinition: config.flags[flagKey],
                scopedOverride: localOverrides[flagKey],
                fullConfig: nil,
                fullOverrides: nil,
                resolvedUserID: resolvedUserID,
                resolvedDeviceID: resolvedDeviceID
            )
        }
        return ExposureSliceKey(
            scopedDefinition: nil,
            scopedOverride: nil,
            fullConfig: config,
            fullOverrides: localOverrides,
            resolvedUserID: resolvedUserID,
            resolvedDeviceID: resolvedDeviceID
        )
    }

    private static func findUniqueFeatureFlagsObserver(in root: AnyObject) -> FeatureFlagsStateObserver? {
        if let observer = root as? FeatureFlagsStateObserver {
            return observer
        }
        var found: FeatureFlagsStateObserver?
        var visited: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
        var queue: [AnyObject] = [root]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            for child in Mirror(reflecting: current).children {
                if child.label == "_$observationRegistrar" { continue }
                guard Mirror(reflecting: child.value).displayStyle == .class else { continue }
                let object = child.value as AnyObject
                let id = ObjectIdentifier(object)
                guard visited.insert(id).inserted else { continue }
                if let observer = object as? FeatureFlagsStateObserver {
                    if found != nil { return nil }
                    found = observer
                } else {
                    queue.append(object)
                }
            }
        }
        return found
    }
}
