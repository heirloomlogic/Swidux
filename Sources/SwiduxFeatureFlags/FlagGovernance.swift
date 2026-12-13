//
//  FlagGovernance.swift
//  SwiduxFeatureFlags
//
//  Compile-time / test-time governance for feature flags: every flag carries a
//  required owner and expiry, and a single unit test fails — naming the flag and
//  its owner — when any flag outlives its expiry. This keeps "forever flags" out
//  of the codebase. It has no effect on runtime evaluation and never touches the
//  JSON wire format.
//

public import Foundation

/// Required governance metadata for one feature flag.
///
/// Build descriptors with the type-erasing factories ``bool(_:owner:expires:purpose:)``,
/// ``variant(_:owner:expires:purpose:)``, and ``value(_:owner:expires:purpose:)`` so the
/// wire key is single-sourced from the typed flag key — no string drift. Because
/// `owner` and `expires` are non-optional factory parameters, a flag can't enter
/// the manifest without them.
///
/// ```swift
/// nonisolated enum AppFlags {
///     static let newOnboarding = BoolFlag("new_onboarding")
///     static let checkoutLayout = VariantFlag<CheckoutVariant>("checkout_layout", default: .control)
///
///     static let manifest: [FlagDescriptor] = [
///         .bool(newOnboarding, owner: "growth",
///               expires: FlagGovernance.date(year: 2028, month: 1, day: 1), purpose: "New onboarding flow"),
///         .variant(checkoutLayout, owner: "checkout",
///                  expires: FlagGovernance.date(year: 2028, month: 1, day: 1), purpose: "Checkout layout A/B"),
///     ]
/// }
/// ```
///
/// - Note: The manifest is the single declaration site, so a typed flag key that
///   is never added to it escapes governance. Closing that gap fully would need a
///   macro; until then, convention plus code review covers it.
public struct FlagDescriptor: Sendable, Equatable, Hashable {
    /// Wire-format key, copied from the typed flag key.
    public let key: String
    /// The person or team responsible for retiring this flag.
    public let owner: String
    /// The date on or after which the flag is considered expired.
    public let expires: Date
    /// A short description of what the flag gates — surfaced in the failure report.
    public let purpose: String
    private let expectedTypeTag: ObjectIdentifier?
    private let remoteValidator: (@Sendable (String, FlagDefinition) -> [String])?

    /// Creates a descriptor directly. Prefer the typed factories so the key
    /// stays single-sourced from the flag declaration and remote configs are
    /// validated against the flag's Swift type.
    public init(key: String, owner: String, expires: Date, purpose: String) {
        self.key = key
        self.owner = owner
        self.expires = expires
        self.purpose = purpose
        self.expectedTypeTag = nil
        self.remoteValidator = nil
    }

    private init(
        key: String,
        owner: String,
        expires: Date,
        purpose: String,
        expectedTypeTag: ObjectIdentifier,
        remoteValidator: @escaping @Sendable (String, FlagDefinition) -> [String]
    ) {
        self.key = key
        self.owner = owner
        self.expires = expires
        self.purpose = purpose
        self.expectedTypeTag = expectedTypeTag
        self.remoteValidator = remoteValidator
    }

    /// Compares descriptors by governance fields and expected flag type tag.
    public static func == (lhs: FlagDescriptor, rhs: FlagDescriptor) -> Bool {
        lhs.key == rhs.key
            && lhs.owner == rhs.owner
            && lhs.expires == rhs.expires
            && lhs.purpose == rhs.purpose
            && lhs.expectedTypeTag == rhs.expectedTypeTag
    }

    /// Hashes governance fields and expected flag type tag matching equality.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(owner)
        hasher.combine(expires)
        hasher.combine(purpose)
        hasher.combine(expectedTypeTag)
    }

    fileprivate func validateRemote(definition: FlagDefinition) -> [String] {
        remoteValidator?(key, definition) ?? []
    }
}

extension FlagDescriptor {
    // Three per-kind factories rather than one generic over a `FlagKey` protocol:
    // the concrete parameter type is what lets call sites use leading-dot syntax
    // (`.bool(.myFlag, …)`) to reach flag keys declared as static members on
    // `BoolFlag` / `VariantFlag` / `ValueFlag`. A `some FlagKey` parameter loses
    // that member lookup.

    /// Describes a ``BoolFlag``, single-sourcing the key from the typed flag.
    public static func bool(
        _ flag: BoolFlag,
        owner: String,
        expires: Date,
        purpose: String
    ) -> FlagDescriptor {
        FlagDescriptor(
            key: flag.key,
            owner: owner,
            expires: expires,
            purpose: purpose,
            expectedTypeTag: ObjectIdentifier(BoolFlag.self)
        ) { key, definition in
            guard case .boolean = definition else {
                return [
                    "Flag '\(key)' is declared as BoolFlag, but remote config defines \(definition.kindDescription)."
                ]
            }
            return []
        }
    }

    /// Describes a ``VariantFlag``, single-sourcing the key from the typed flag.
    public static func variant<Variant>(
        _ flag: VariantFlag<Variant>,
        owner: String,
        expires: Date,
        purpose: String
    ) -> FlagDescriptor {
        FlagDescriptor(
            key: flag.key,
            owner: owner,
            expires: expires,
            purpose: purpose,
            expectedTypeTag: ObjectIdentifier(VariantFlag<Variant>.self)
        ) { key, definition in
            guard case .variant(let variants) = definition else {
                return [
                    "Flag '\(key)' is declared as VariantFlag<\(Variant.self)>, but remote config defines \(definition.kindDescription)."
                ]
            }
            var issues: [String] = []
            for entry in variants where Variant(rawValue: entry.value) == nil {
                issues.append(
                    "VariantFlag '\(key)' remote config defines unknown variant '\(entry.value)' for \(Variant.self)."
                )
            }
            return issues
        }
    }

    /// Describes a ``ValueFlag``, single-sourcing the key from the typed flag.
    public static func value<Value>(
        _ flag: ValueFlag<Value>,
        owner: String,
        expires: Date,
        purpose: String
    ) -> FlagDescriptor {
        FlagDescriptor(
            key: flag.key,
            owner: owner,
            expires: expires,
            purpose: purpose,
            expectedTypeTag: ObjectIdentifier(ValueFlag<Value>.self)
        ) { key, definition in
            guard case .value(let raw) = definition else {
                return [
                    "Flag '\(key)' is declared as ValueFlag<\(Value.self)>, but remote config defines \(definition.kindDescription)."
                ]
            }
            guard Value(flagValue: raw) != nil else {
                return [
                    "ValueFlag '\(key)' expects \(Value.self), but remote config supplies incompatible value \(raw)."
                ]
            }
            return []
        }
    }
}

/// Governance checks over a flag manifest.
///
/// Wire one unit test into CI so an expired flag fails the build:
///
/// ```swift
/// @Test func noForeverFlags() {
///     let report = FlagGovernance.expirationReport(AppFlags.manifest)
///     #expect(report == nil, "\(report ?? "")")
/// }
/// ```
public enum FlagGovernance {
    /// Builds a UTC midnight `Date` from Gregorian calendar components for
    /// deterministic flag expiry deadlines.
    ///
    /// - Parameters:
    ///   - year: Four-digit Gregorian year.
    ///   - month: Calendar month (`1...12`).
    ///   - day: Day of month (`1...31`).
    /// - Returns: Midnight UTC on the requested day, or `.distantPast` if invalid.
    public static func date(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
        guard components.isValidDate(in: calendar),
            let resolved = calendar.date(from: components)
        else { return .distantPast }
        return resolved
    }

    /// Returns duplicate flag keys appearing more than once in `manifest`, sorted
    /// ascending.
    ///
    /// - Parameter manifest: Flag descriptors to inspect.
    /// - Returns: Sorted list of duplicate keys.
    public static func duplicateKeys(in manifest: [FlagDescriptor]) -> [String] {
        var seen: Set<String> = []
        var duplicates: Set<String> = []
        for descriptor in manifest where !seen.insert(descriptor.key).inserted {
            duplicates.insert(descriptor.key)
        }
        return duplicates.sorted()
    }

    /// Runs a comprehensive manifest audit checking for duplicate keys, expired
    /// flags, and optional remote config schema, key coverage, type matching,
    /// and variant arm compatibility.
    ///
    /// - Parameters:
    ///   - manifest: Declared flag governance manifest.
    ///   - knownConfig: Optional bundled or remote config to cross-check.
    ///   - now: Reference timestamp for expiry evaluation.
    /// - Returns: Human-readable issue descriptions (empty when healthy).
    public static func audit(
        _ manifest: [FlagDescriptor],
        knownConfig: FeatureFlagsConfig? = nil,
        asOf now: Date = Date()
    ) -> [String] {
        var issues: [String] = []
        for descriptor in manifest {
            if descriptor.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("Empty or whitespace-only flag key in manifest (owner: \(descriptor.owner)).")
            }
            if descriptor.owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("Empty or whitespace-only owner for flag '\(descriptor.key)' in manifest.")
            }
            if descriptor.purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("Empty or whitespace-only purpose for flag '\(descriptor.key)' in manifest.")
            }
        }
        for key in duplicateKeys(in: manifest) {
            issues.append("Duplicate flag key '\(key)' in manifest.")
        }
        for descriptor in expired(in: manifest, asOf: now) {
            issues.append(
                "Expired flag '\(descriptor.key)' (owner: \(descriptor.owner)): \(descriptor.purpose)"
            )
        }
        if let knownConfig {
            issues.append(contentsOf: knownConfig.validationErrors())
            var descriptorsByKey: [String: FlagDescriptor] = [:]
            descriptorsByKey.reserveCapacity(manifest.count)
            for descriptor in manifest where descriptorsByKey[descriptor.key] == nil {
                descriptorsByKey[descriptor.key] = descriptor
            }
            for key in knownConfig.flags.keys.sorted() {
                guard let definition = knownConfig.flags[key] else { continue }
                guard let descriptor = descriptorsByKey[key] else {
                    issues.append("Remote config key '\(key)' is missing from the FlagDescriptor manifest.")
                    continue
                }
                issues.append(contentsOf: descriptor.validateRemote(definition: definition))
            }
        }
        return issues
    }

    /// Returns the descriptors that have reached or passed their expiry,
    /// oldest-expired first. A flag is expired when `now >= expires` (or when
    /// `expires` is non-finite).
    public static func expired(
        in manifest: [FlagDescriptor],
        asOf now: Date = Date()
    ) -> [FlagDescriptor] {
        let nowInterval = now.timeIntervalSinceReferenceDate
        return
            manifest
            .filter { descriptor in
                let expiryInterval = descriptor.expires.timeIntervalSinceReferenceDate
                guard expiryInterval.isFinite, nowInterval.isFinite else { return true }
                return now >= descriptor.expires
            }
            .sorted { lhs, rhs in
                let leftInterval = lhs.expires.timeIntervalSinceReferenceDate
                let rightInterval = rhs.expires.timeIntervalSinceReferenceDate
                if leftInterval.isNaN || rightInterval.isNaN {
                    if leftInterval.isNaN != rightInterval.isNaN { return leftInterval.isNaN }
                    return lhs.key < rhs.key
                }
                if leftInterval != rightInterval { return leftInterval < rightInterval }
                return lhs.key < rhs.key
            }
    }

    /// A human-readable report naming every expired flag and its owner, or
    /// `nil` when all flags are still current. Use as the message in a single
    /// CI test so a failure points straight at the flag and its owner.
    public static func expirationReport(
        _ manifest: [FlagDescriptor],
        asOf now: Date = Date()
    ) -> String? {
        let expired = expired(in: manifest, asOf: now)
        guard !expired.isEmpty else { return nil }

        let lines = expired.map { descriptor -> String in
            let expiryInterval = descriptor.expires.timeIntervalSinceReferenceDate
            let elapsedSeconds = now.timeIntervalSince(descriptor.expires)
            guard expiryInterval.isFinite, elapsedSeconds.isFinite else {
                return "• \(descriptor.key) — owner: \(descriptor.owner) — "
                    + "expired (invalid date) — \(descriptor.purpose)"
            }
            let days = Int(
                clamping: Int64(max(0.0, min(elapsedSeconds / 86_400, Double(Int32.max))))
            )
            return "• \(descriptor.key) — owner: \(descriptor.owner) — "
                + "expired \(days)d ago — \(descriptor.purpose)"
        }
        return "Expired feature flags (retire or extend the expiry):\n"
            + lines.joined(separator: "\n")
    }
}
