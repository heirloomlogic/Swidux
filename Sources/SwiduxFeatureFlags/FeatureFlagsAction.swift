//
//  FeatureFlagsAction.swift
//  SwiduxFeatureFlags
//

import Foundation

/// Actions handled by ``FeatureFlagsPlugin``.
public enum FeatureFlagsAction: Sendable, Equatable {
    /// Trigger a fetch. Debounced against `lastFetchedAt + minInterval`
    /// when the plugin's `refreshPolicy` is `.automatic`.
    case refresh

    /// Service returned a fresh config. Plugin updates state and persists
    /// to `KeyValueStore`.
    case refreshSucceeded(FeatureFlagsConfig, fetchedAt: Date)

    /// Service threw. Plugin keeps last-known-good config.
    case refreshFailed(String)

    /// Set a local override that beats remote evaluation.
    case setLocalOverride(key: String, value: FlagValue)

    /// Remove a single local override.
    case clearLocalOverride(key: String)

    /// Remove all local overrides.
    case clearAllLocalOverrides

    /// Record that the user was shown the value a typed read rendered.
    /// Build it with a `recordExposure(of:)` factory. The plugin fires the
    /// optional `onExposure` and `onExposureAction` callbacks once per session
    /// for each distinct `(bucketingID, flag, value)`.
    case recordFlagExposure(FlagExposure)

    /// Sets a typed local override for a boolean flag.
    public static func setLocalOverride(_ flag: BoolFlag, to value: Bool) -> FeatureFlagsAction {
        .setLocalOverride(key: flag.key, value: .bool(value))
    }

    /// Sets a typed local override for a variant flag.
    public static func setLocalOverride<Variant>(
        _ flag: VariantFlag<Variant>,
        to variant: Variant
    ) -> FeatureFlagsAction where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        .setLocalOverride(key: flag.key, value: .string(variant.rawValue))
    }

    /// Sets a typed local override for a `Bool` value flag.
    public static func setLocalOverride(_ flag: ValueFlag<Bool>, to value: Bool) -> FeatureFlagsAction {
        .setLocalOverride(key: flag.key, value: .bool(value))
    }

    /// Sets a typed local override for an `Int` value flag.
    public static func setLocalOverride(_ flag: ValueFlag<Int>, to value: Int) -> FeatureFlagsAction {
        .setLocalOverride(key: flag.key, value: .int(value))
    }

    /// Sets a typed local override for a `Double` value flag.
    public static func setLocalOverride(_ flag: ValueFlag<Double>, to value: Double) -> FeatureFlagsAction {
        .setLocalOverride(key: flag.key, value: .double(value))
    }

    /// Sets a typed local override for a `String` value flag.
    public static func setLocalOverride(_ flag: ValueFlag<String>, to value: String) -> FeatureFlagsAction {
        .setLocalOverride(key: flag.key, value: .string(value))
    }

    /// Clears a local override using a typed boolean flag key.
    public static func clearLocalOverride(_ flag: BoolFlag) -> FeatureFlagsAction {
        .clearLocalOverride(key: flag.key)
    }

    /// Clears a local override using a typed variant flag key.
    public static func clearLocalOverride<Variant>(
        _ flag: VariantFlag<Variant>
    ) -> FeatureFlagsAction where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        .clearLocalOverride(key: flag.key)
    }

    /// Clears a local override using a typed value flag key.
    public static func clearLocalOverride<Value: Sendable>(
        _ flag: ValueFlag<Value>
    ) -> FeatureFlagsAction {
        .clearLocalOverride(key: flag.key)
    }
}
