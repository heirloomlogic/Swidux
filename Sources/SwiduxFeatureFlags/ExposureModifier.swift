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
    public func recordsExposure<RootState, RootAction, Variant>(
        of flag: VariantFlag<Variant>,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        modifier(
            ExposureModifier(
                store: store,
                bucketingID: bucketingID,
                recordAction: action(.recordExposure(of: flag, bucketingID: bucketingID))
            )
        )
    }

    /// Records an exposure for a boolean flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    ///
    /// If the read passed a `bucketingID`, pass the same one here.
    public func recordsExposure<RootState, RootAction>(
        of flag: BoolFlag,
        bucketingID: String? = nil,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                bucketingID: bucketingID,
                recordAction: action(.recordExposure(of: flag, bucketingID: bucketingID))
            )
        )
    }

    /// Records an exposure for a `Bool` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction>(
        of flag: ValueFlag<Bool>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for an `Int` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction>(
        of flag: ValueFlag<Int>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for a `Double` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction>(
        of flag: ValueFlag<Double>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }

    /// Records an exposure for a `String` value flag when this view appears and
    /// whenever evaluation-relevant state changes while mounted.
    public func recordsExposure<RootState, RootAction>(
        of flag: ValueFlag<String>,
        store: Store<RootState, RootAction>,
        action: @escaping (FeatureFlagsAction) -> RootAction
    ) -> some View {
        modifier(
            ExposureModifier(
                store: store,
                bucketingID: nil,
                recordAction: action(.recordExposure(of: flag))
            )
        )
    }
}

struct ExposureSliceKey: Equatable {
    let config: FeatureFlagsConfig
    let localOverrides: [String: FlagValue]
    let resolvedUserID: String?
    let resolvedDeviceID: String
}

struct ExposureTrigger: Equatable {
    let slice: ExposureSliceKey?
    let bucketingID: String?
}

struct ExposureModifier<RootState: SwiduxObservable, RootAction>: ViewModifier {
    let store: Store<RootState, RootAction>
    let bucketingID: String?
    let recordAction: RootAction

    func body(content: Content) -> some View {
        let trigger = Self.trigger(for: store, bucketingID: bucketingID)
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
        ExposureTrigger(slice: sliceKey(for: store), bucketingID: bucketingID)
    }

    private static func sliceKey(for store: Store<RootState, RootAction>) -> ExposureSliceKey? {
        if let observer = findUniqueFeatureFlagsObserver(in: store.observer) {
            return ExposureSliceKey(
                config: observer.config,
                localOverrides: observer.localOverrides,
                resolvedUserID: observer.resolvedUserID,
                resolvedDeviceID: observer.resolvedDeviceID
            )
        }
        if let plugin = store.plugins.plugins.lazy
            .compactMap({ $0 as? FeatureFlagsPlugin<RootState, RootAction> }).first
        {
            let slice = RootState(observer: store.observer)[keyPath: plugin.stateKeyPath]
            return ExposureSliceKey(
                config: slice.config,
                localOverrides: slice.localOverrides,
                resolvedUserID: slice.resolvedUserID,
                resolvedDeviceID: slice.resolvedDeviceID
            )
        }
        return nil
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
