//
//  FeatureFlagsState.swift
//  SwiduxFeatureFlags
//

import CryptoKit
public import Foundation
public import Swidux
import os

private let stateLogger = Logger(subsystem: "swidux", category: "featureflags")

/// State slice owned by ``FeatureFlagsPlugin``.
///
/// Hosted in the app's root state via `@Slice var featureFlags: FeatureFlagsState`.
@Swidux
public nonisolated struct FeatureFlagsState: Equatable, Sendable {
    /// `false`: undo and redo never roll this slice back; restoring it would latch an in-flight refresh or discard newer config.
    public static var restoresOnUndo: Bool { false }

    /// Last successfully fetched (or hydrated) config.
    public internal(set) var config: FeatureFlagsConfig = .empty

    /// Timestamp of the last successful fetch. `nil` until first fetch.
    public internal(set) var lastFetchedAt: Date? = nil

    /// Last fetch error message — for debug UI only, never user-facing.
    public internal(set) var lastFetchError: String? = nil

    /// `true` while a refresh effect is in flight.
    public internal(set) var isFetching: Bool = false

    /// Local overrides — beat remote evaluation.
    public internal(set) var localOverrides: [String: FlagValue] = [:]

    /// Stable per-install identity used for bucketing when no `userIDKeyPath`
    /// resolves to a non-nil value.
    ///
    /// Seeded at launch by ``hydrated(from:deviceID:userID:service:defaultConfig:)``
    /// and kept in sync from the plugin's `deviceIDKeyPath`. Source it from a
    /// `KeychainKeyValueStore` (via `KeyValueStore.deviceIdentity()`) so it
    /// survives reinstall — otherwise the user re-buckets on every fresh
    /// install. Don't write it from app code.
    public internal(set) var resolvedDeviceID: String = ""

    /// The bucketing identity resolved by the plugin's `userIDKeyPath` —
    /// the current user ID when one is set, else `nil` (which falls back to
    /// ``resolvedDeviceID``). Maintained by ``FeatureFlagsPlugin`` on every
    /// dispatch; don't write it from app code.
    public internal(set) var resolvedUserID: String? = nil

    /// Monotonically bumped on `.resetExposures` so mounted `.recordsExposure`
    /// views re-fire after exposure deduplication is reset. Excluded from `==`
    /// so `TestStore` state assertions remain unaffected.
    var exposureEpoch: UInt64 = 0

    /// Creates a state slice with explicit values for every property.
    /// Use ``hydrated(from:deviceID:userID:service:defaultConfig:)`` for the
    /// typical app-launch path.
    public init(
        config: FeatureFlagsConfig = .empty,
        lastFetchedAt: Date? = nil,
        lastFetchError: String? = nil,
        isFetching: Bool = false,
        localOverrides: [String: FlagValue] = [:],
        resolvedDeviceID: String = "",
        resolvedUserID: String? = nil
    ) {
        self.config = config
        self.lastFetchedAt = lastFetchedAt
        self.lastFetchError = lastFetchError
        self.isFetching = isFetching
        self.localOverrides = localOverrides
        self.resolvedDeviceID = Self.normalizedIdentity(resolvedDeviceID) ?? ""
        self.resolvedUserID = Self.normalizedIdentity(resolvedUserID)
    }

    /// Compares public feature-flags state properties, excluding internal
    /// ``exposureEpoch`` tracking.
    public static func == (lhs: FeatureFlagsState, rhs: FeatureFlagsState) -> Bool {
        lhs.config == rhs.config
            && lhs.lastFetchedAt == rhs.lastFetchedAt
            && lhs.lastFetchError == rhs.lastFetchError
            && lhs.isFetching == rhs.isFetching
            && lhs.localOverrides == rhs.localOverrides
            && lhs.resolvedDeviceID == rhs.resolvedDeviceID
            && lhs.resolvedUserID == rhs.resolvedUserID
    }

    /// Builds an initial state scoped to `service` while seeding the bucketing
    /// device and optional user identities.
    ///
    /// Only cache entries written for the same `service.cacheScope` are honored;
    /// mismatched, corrupt, or missing caches fall back to `defaultConfig` (or `.empty`).
    ///
    /// - Parameters:
    ///   - store: Key-value store holding previously fetched configuration.
    ///   - deviceID: Stable per-install fallback bucketing identity.
    ///   - userID: Signed-in user identity, or `nil`.
    ///   - service: Backend service instance defining the cache isolation scope.
    ///   - defaultConfig: Bundled fallback when no matching cache exists.
    /// - Returns: Hydrated ``FeatureFlagsState``.
    public static func hydrated(
        from store: any KeyValueStore,
        deviceID: String,
        userID: String? = nil,
        service: any FeatureFlagsService,
        defaultConfig: FeatureFlagsConfig? = nil
    ) -> FeatureFlagsState {
        let v3Lookup = store.lookup(.featureFlagsConfigV3)
        let config: FeatureFlagsConfig
        switch v3Lookup {
        case .found(let cached)
        where cached.cacheScope == service.cacheScope && cached.config.isValid:
            config = cached.config
        case .undecodable:
            _ = store.removeValue(for: .featureFlagsConfigV3)
            config = validatedDefaultConfig(defaultConfig)
        default:
            config = validatedDefaultConfig(defaultConfig)
        }

        return FeatureFlagsState(
            config: config,
            resolvedDeviceID: deviceID,
            resolvedUserID: userID
        )
    }

    private static func validatedDefaultConfig(_ defaultConfig: FeatureFlagsConfig?) -> FeatureFlagsConfig {
        guard let defaultConfig else { return .empty }
        guard !defaultConfig.isValid, let errorMessage = defaultConfig.validationErrorMessage() else {
            return defaultConfig
        }
        stateLogger.error("Ignored invalid defaultConfig during hydration: \(errorMessage, privacy: .public)")
        return .empty
    }

    /// Returns `raw` unchanged if it contains at least one non-whitespace
    /// character, or `nil` for `nil`, empty, or whitespace-only identities.
    static func normalizedIdentity(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.utf8.contains(where: { $0 > 0x20 && $0 < 0x7F }) {
            return raw
        }
        return raw.contains(where: { !$0.isWhitespace }) ? raw : nil
    }

    /// SHA-256 hex digest of `endpoint.absoluteString` used to isolate cached
    /// configs across endpoints without storing query secrets in plaintext.
    static func endpointDigest(for endpoint: URL) -> String {
        let digest = SHA256.hash(data: Data(endpoint.absoluteString.utf8))
        return digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

/// Service-scoped cached feature-flags envelope stored at
/// `swidux.featureFlags.config.v3`.
struct CachedFeatureFlagsConfig: Codable, Equatable, Sendable {
    let cacheScope: String?
    let config: FeatureFlagsConfig
}

extension KVKey where Value == CachedFeatureFlagsConfig {
    /// Service-scoped cached feature-flags envelope.
    static let featureFlagsConfigV3 = KVKey<CachedFeatureFlagsConfig>("swidux.featureFlags.config.v3")
}

// MARK: - Read API (shared evaluation)

/// Internal evaluator shared by the reads on ``FeatureFlagsState`` and
/// ``FeatureFlagsStateObserver`` and by exposure recording, so an exposure
/// always reports what the read rendered. Pure functions over the relevant
/// fields; `nil` means the read falls back to the Swift-side default.
enum FlagEvaluator {
    static func isEnabled(
        _ flag: BoolFlag,
        config: FeatureFlagsConfig,
        localOverrides: [String: FlagValue],
        bucketingID: String
    ) -> Bool? {
        if case .bool(let v) = localOverrides[flag.key] { return v }
        guard config.version == 1 else { return nil }
        guard case .boolean(let rollout) = config.flags[flag.key] else { return nil }
        #if DEBUG
        if bucketingID.isEmpty {
            let safeKey = FeatureFlagsConfig.sanitizeDiagnostic(flag.key)
            stateLogger.warning(
                """
                Evaluating BoolFlag '\(safeKey, privacy: .public)' with an empty bucketingID; \
                seed deviceID at hydration.
                """
            )
        }
        #endif
        return Bucketing.isInRollout(
            bucket: Bucketing.bucket(id: bucketingID, flagKey: flag.key), rollout: rollout)
    }

    static func variant<Variant>(
        of flag: VariantFlag<Variant>,
        config: FeatureFlagsConfig,
        localOverrides: [String: FlagValue],
        bucketingID: String
    ) -> Variant? where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        if case .string(let raw) = localOverrides[flag.key],
            let parsed = Variant(rawValue: raw)
        {
            return parsed
        }
        guard config.version == 1 else { return nil }
        guard case .variant(let variants) = config.flags[flag.key], !variants.isEmpty else {
            return nil
        }
        #if DEBUG
        if bucketingID.isEmpty {
            let safeKey = FeatureFlagsConfig.sanitizeDiagnostic(flag.key)
            stateLogger.warning(
                """
                Evaluating VariantFlag '\(safeKey, privacy: .public)' with an empty bucketingID; \
                seed deviceID at hydration.
                """
            )
        }
        #endif
        let bucket = Bucketing.bucket(id: bucketingID, flagKey: flag.key)
        guard
            let index = Bucketing.variantIndex(
                bucket: bucket,
                variantWeights: variants.lazy.map { $0.weight }
            )
        else {
            return nil
        }
        return Variant(rawValue: variants[index].value)
    }

    static func value<Value: FlagScalar>(
        of flag: ValueFlag<Value>,
        config: FeatureFlagsConfig,
        localOverrides: [String: FlagValue]
    ) -> Value? {
        if let override = localOverrides[flag.key],
            let coerced: Value = override.scalar()
        {
            return coerced
        }
        guard config.version == 1 else { return nil }
        if case .value(let raw) = config.flags[flag.key],
            let coerced: Value = raw.scalar()
        {
            return coerced
        }
        return nil
    }
}

// MARK: - Read API on the struct

extension FeatureFlagsState {
    /// The identity used for bucketing when the caller doesn't pass one:
    /// the plugin-resolved user ID when present, else the device ID.
    var defaultBucketingID: String {
        FeatureFlagsState.normalizedIdentity(resolvedUserID) ?? resolvedDeviceID
    }

    /// Reads a boolean flag.
    ///
    /// Evaluation order:
    /// 1. Local override (if any),
    /// 2. Remote config (rollout bucketing against `bucketingID`),
    /// 3. ``BoolFlag/defaultValue``.
    ///
    /// When `bucketingID` is omitted (or blank/whitespace-only), the
    /// plugin-resolved user ID is used if signed in; otherwise the stable device ID.
    public func isEnabled(
        _ flag: BoolFlag,
        bucketingID: String? = nil
    ) -> Bool {
        FlagEvaluator.isEnabled(
            flag,
            config: config,
            localOverrides: localOverrides,
            bucketingID: FeatureFlagsState.normalizedIdentity(bucketingID) ?? defaultBucketingID
        ) ?? flag.defaultValue
    }

    /// Reads a variant flag.
    ///
    /// Returns the host's `defaultValue` if the flag is missing or the JSON
    /// ships a string the enum doesn't recognize.
    ///
    /// When `bucketingID` is omitted (or blank/whitespace-only), the
    /// plugin-resolved user ID is used if signed in; otherwise the stable device ID.
    public func variant<Variant>(
        of flag: VariantFlag<Variant>,
        bucketingID: String? = nil
    ) -> Variant where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        FlagEvaluator.variant(
            of: flag,
            config: config,
            localOverrides: localOverrides,
            bucketingID: FeatureFlagsState.normalizedIdentity(bucketingID) ?? defaultBucketingID
        ) ?? flag.defaultValue
    }

    /// Reads a scalar value flag. A whole-number remote value or override
    /// (`.int`) reads cleanly as `Double`.
    public func value<Value: FlagScalar>(of flag: ValueFlag<Value>) -> Value {
        FlagEvaluator.value(of: flag, config: config, localOverrides: localOverrides)
            ?? flag.defaultValue
    }
}

// MARK: - Read API on the observer
//
// Mirrors the struct API so SwiftUI views can call `store.featureFlags.isEnabled(.x)`
// through Swidux's `@dynamicMemberLookup`, which forwards to the observer class.
// Each method reads only the observer fields evaluation needs (`config`,
// `localOverrides`, and the bucketing identity), so a view re-renders when one of
// those changes — any config change, not just one to the flag it reads.

extension FeatureFlagsStateObserver {
    /// The identity used for bucketing when the caller doesn't pass one:
    /// the plugin-resolved user ID when present, else the device ID.
    var defaultBucketingID: String {
        FeatureFlagsState.normalizedIdentity(resolvedUserID) ?? resolvedDeviceID
    }

    /// Reads a boolean flag against the observer's current state.
    public func isEnabled(
        _ flag: BoolFlag,
        bucketingID: String? = nil
    ) -> Bool {
        FlagEvaluator.isEnabled(
            flag,
            config: config,
            localOverrides: localOverrides,
            bucketingID: FeatureFlagsState.normalizedIdentity(bucketingID) ?? defaultBucketingID
        ) ?? flag.defaultValue
    }

    /// Reads a variant flag against the observer's current state.
    public func variant<Variant>(
        of flag: VariantFlag<Variant>,
        bucketingID: String? = nil
    ) -> Variant where Variant: RawRepresentable & Sendable, Variant.RawValue == String {
        FlagEvaluator.variant(
            of: flag,
            config: config,
            localOverrides: localOverrides,
            bucketingID: FeatureFlagsState.normalizedIdentity(bucketingID) ?? defaultBucketingID
        ) ?? flag.defaultValue
    }

    /// Reads a scalar value flag against the observer's current state.
    /// A whole-number remote value or override (`.int`) reads cleanly as `Double`.
    public func value<Value: FlagScalar>(of flag: ValueFlag<Value>) -> Value {
        FlagEvaluator.value(of: flag, config: config, localOverrides: localOverrides)
            ?? flag.defaultValue
    }
}
