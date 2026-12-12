//
//  StoreKitPaywallConfiguration.swift
//  SwiduxStoreKitPaywall
//

package import Foundation
public import Swidux
import os

extension KVKey where Value == Date {
    /// Persisted timestamp marking the start of an app-level StoreKit free
    /// trial when a ``/Swidux/SecureKeyValueStore`` is used as a trial anchor
    /// or fallback.
    package static let storeKitTrialStartDate = KVKey<Date>(
        "swidux.storekit.trialStartDate.v1"
    )

    /// High-water wall-clock timestamp recorded alongside StoreKit app-level
    /// trials so rolling the device clock backward cannot re-open a trial.
    package static let storeKitTrialLastSeenDate = KVKey<Date>(
        "swidux.storekit.trialLastSeenDate.v1"
    )
}

package enum StoreKitRuleKind: Sendable {
    case subscription(Set<String>)
    case lifetime(Set<String>)
    case trial(Trial)
    case grandfather(Grandfather)
}

/// Conformance token restricting ``StoreKitPaywallRule`` to built-in rules
/// defined by `SwiduxStoreKitPaywall`.
public struct StoreKitPaywallRuleSeal: Sendable {
    package let kind: StoreKitRuleKind

    package init(_ kind: StoreKitRuleKind) {
        self.kind = kind
    }
}

/// A declarative rule accepted inside a ``StoreKitPaywallConfiguration``
/// builder block.
public protocol StoreKitPaywallRule: Sendable {
    /// Internal conformance witness preventing external conformances.
    var ruleSeal: StoreKitPaywallRuleSeal { get }
}

/// Declares one or more StoreKit subscription product identifiers that grant
/// `EntitlementSnapshot.isPro`.
public struct Subscription: StoreKitPaywallRule, Equatable, Hashable, Sendable {
    /// StoreKit product identifiers that grant pro subscription access.
    public let productIDs: Set<String>

    /// Internal conformance witness for builder accumulation.
    public var ruleSeal: StoreKitPaywallRuleSeal {
        StoreKitPaywallRuleSeal(.subscription(productIDs))
    }

    /// Declares one or more subscription product identifiers.
    ///
    /// - Parameters:
    ///   - first: First subscription product identifier.
    ///   - rest: Additional subscription product identifiers.
    public init(_ first: String, _ rest: String...) {
        self.productIDs = Set([first] + rest)
    }

    /// Declares subscription product identifiers from a sequence.
    ///
    /// - Parameter productIDs: Subscription product identifiers.
    public init(_ productIDs: some Sequence<String>) {
        self.productIDs = Set(productIDs)
    }
}

/// Declares one or more StoreKit non-consumable product identifiers that grant
/// `EntitlementSnapshot.hasPermanentLicense`.
public struct Lifetime: StoreKitPaywallRule, Equatable, Hashable, Sendable {
    /// StoreKit product identifiers that grant a permanent/lifetime license.
    public let productIDs: Set<String>

    /// Internal conformance witness for builder accumulation.
    public var ruleSeal: StoreKitPaywallRuleSeal {
        StoreKitPaywallRuleSeal(.lifetime(productIDs))
    }

    /// Declares one or more lifetime product identifiers.
    ///
    /// - Parameters:
    ///   - first: First non-consumable lifetime product identifier.
    ///   - rest: Additional non-consumable lifetime product identifiers.
    public init(_ first: String, _ rest: String...) {
        self.productIDs = Set([first] + rest)
    }

    /// Declares lifetime product identifiers from a sequence.
    ///
    /// - Parameter productIDs: Non-consumable lifetime product identifiers.
    public init(_ productIDs: some Sequence<String>) {
        self.productIDs = Set(productIDs)
    }
}

/// Where an app-level free trial's start date is anchored.
///
/// StoreKit 2 does not natively offer free trials on non-consumable lifetime
/// purchases. Anchoring to `AppTransaction.shared` (`originalPurchaseDate`)
/// uses an Apple-signed receipt timestamp that survives reinstalls and device
/// migrations.
public struct TrialAnchor: Sendable {
    enum Storage: Sendable {
        case appTransaction(fallbackStore: any SecureKeyValueStore)
        case keyValueStore(any SecureKeyValueStore)
    }

    let storage: Storage

    private init(_ storage: Storage) {
        self.storage = storage
    }

    /// Anchors the trial start to Apple-signed `AppTransaction.shared`
    /// (`originalPurchaseDate`), without ever triggering an unprompted
    /// `AppTransaction.refresh()` sign-in sheet.
    ///
    /// `fallbackStore` (typically ``/Swidux/KeychainKeyValueStore``) is used if
    /// `AppTransaction.shared` is unavailable, unverified, or running in Apple's
    /// Sandbox environment (TestFlight and App Store Review, where Apple
    /// hardcodes `originalPurchaseDate` to August 1, 2013), and retains the
    /// earliest observed non-sandbox start date across launches.
    public static func appTransaction(fallbackStore: any SecureKeyValueStore) -> TrialAnchor {
        TrialAnchor(.appTransaction(fallbackStore: fallbackStore))
    }

    /// Anchors the trial start to the first-launch timestamp recorded in the
    /// provided ``/Swidux/SecureKeyValueStore`` (``/Swidux/KeychainKeyValueStore``
    /// in production so reinstalls or plist edits do not reset the trial).
    ///
    /// Useful when introducing a trial to an app that already has existing
    /// free installs whose `AppTransaction.originalPurchaseDate` predates the
    /// paywall rollout.
    public static func keyValueStore(_ store: any SecureKeyValueStore) -> TrialAnchor {
        TrialAnchor(.keyValueStore(store))
    }
}

/// Configures an app-level full-access free trial window.
///
/// While active, `EntitlementSnapshot.trial` is `.active(startedAt:expiresAt:)`
/// and `isGateSatisfied` is `true` while `isPaid` remains `false`, letting
/// downstream views display remaining-days messaging. Once expired without a
/// purchase, `trial` transitions to `.expired(endedAt:)` and `isGateSatisfied`
/// drops to `false`. Purchasing a lifetime license clears `trial` to `.none`.
public struct Trial: StoreKitPaywallRule, Sendable {
    /// Length of the trial window (clamped to non-negative).
    public let duration: Duration
    /// Source of truth for when the user's trial began.
    public let anchor: TrialAnchor
    /// Maximum backward clock skew tolerated before treating a trial as
    /// expired (prevents rewinding the device clock before install to extend
    /// access). Defaults to 60 seconds.
    public let clockSkewTolerance: Duration

    /// Internal conformance witness for builder accumulation.
    public var ruleSeal: StoreKitPaywallRuleSeal {
        StoreKitPaywallRuleSeal(.trial(self))
    }

    /// Creates a trial configuration.
    ///
    /// - Parameters:
    ///   - duration: Length of the free-trial window.
    ///   - anchor: Where the trial start date is anchored.
    ///   - clockSkewTolerance: Maximum tolerated backward clock skew.
    public init(
        duration: Duration,
        anchor: TrialAnchor,
        clockSkewTolerance: Duration = .seconds(60)
    ) {
        self.duration = duration < .zero ? .zero : duration
        self.anchor = anchor
        self.clockSkewTolerance = clockSkewTolerance < .zero ? .zero : clockSkewTolerance
    }

    /// Creates a trial lasting `count` days (24-hour periods), clamped to `[0, 36_500]`.
    ///
    /// - Parameters:
    ///   - count: Number of days (non-positive values clamp to zero).
    ///   - anchor: Where the trial start date is anchored.
    /// - Returns: A configured ``Trial`` rule.
    public static func days(_ count: Int, anchor: TrialAnchor) -> Trial {
        let clamped = min(max(0, count), 36_500)
        return Trial(duration: .seconds(Int64(clamped) * 86_400), anchor: anchor)
    }

    /// Creates a trial lasting `count` weeks (7-day periods), clamped to `[0, 5_200]`.
    ///
    /// - Parameters:
    ///   - count: Number of weeks (non-positive values clamp to zero).
    ///   - anchor: Where the trial start date is anchored.
    /// - Returns: A configured ``Trial`` rule.
    public static func weeks(_ count: Int, anchor: TrialAnchor) -> Trial {
        let clamped = min(max(0, count), 5_200)
        return Trial(duration: .seconds(Int64(clamped) * 7 * 86_400), anchor: anchor)
    }

    /// Returns a copy of this trial with a different ``TrialAnchor``.
    ///
    /// - Parameter anchor: New trial start anchor.
    /// - Returns: Updated ``Trial`` configuration.
    public func anchored(_ anchor: TrialAnchor) -> Trial {
        Trial(duration: duration, anchor: anchor, clockSkewTolerance: clockSkewTolerance)
    }

    /// Returns a copy of this trial with a custom backward clock-skew
    /// tolerance.
    ///
    /// - Parameter tolerance: Maximum backward clock skew tolerated.
    /// - Returns: Updated ``Trial`` configuration.
    public func clockSkewTolerance(_ tolerance: Duration) -> Trial {
        Trial(duration: duration, anchor: anchor, clockSkewTolerance: tolerance)
    }

    var durationInterval: TimeInterval {
        let interval = duration.timeInterval
        return interval.isFinite ? max(0, interval) : 0
    }

    var clockSkewToleranceInterval: TimeInterval {
        let interval = clockSkewTolerance.timeInterval
        return interval.isFinite ? max(0, interval) : 0
    }
}

/// Grants `EntitlementSnapshot.hasPermanentLicense` to users whose
/// Apple-signed `AppTransaction.originalAppVersion` is strictly earlier than
/// the configured cutoff.
///
/// > Note: On iOS, tvOS, watchOS, and visionOS, StoreKit's
/// > `AppTransaction.originalAppVersion` contains `CFBundleVersion` (the build
/// > number, e.g. `"42"`). On macOS and Mac Catalyst, it contains
/// > `CFBundleShortVersionString` (the marketing version, e.g. `"1.9"`). For
/// > Universal Purchase apps, prefer
/// > ``init(iOSBuildBefore:macOSVersionBefore:tvOSBuildBefore:visionOSBuildBefore:)``
/// > (or one of the platform-specific overloads), which checks
/// > `AppTransaction.originalPlatform` at runtime and fails closed for any
/// > omitted or unrecognized platform.
public struct Grandfather: StoreKitPaywallRule, Equatable, Hashable, Sendable {
    /// Exclusive version cutoff for the current platform; users with an earlier
    /// `originalAppVersion` receive a permanent license. `nil` when constructed
    /// with platform-specific cutoffs that omit the current compiled platform.
    public let originalAppVersionBefore: String?

    /// Exclusive iOS (`CFBundleVersion`) build-number cutoff when constructed
    /// with platform-specific cutoffs.
    public let iOSBuildBefore: String?

    /// Exclusive macOS and Mac Catalyst (`CFBundleShortVersionString`)
    /// marketing-version cutoff when constructed with platform-specific cutoffs.
    public let macOSVersionBefore: String?

    /// Exclusive tvOS (`CFBundleVersion`) build-number cutoff when constructed
    /// with platform-specific cutoffs.
    public let tvOSBuildBefore: String?

    /// Exclusive visionOS (`CFBundleVersion`) build-number cutoff when
    /// constructed with platform-specific cutoffs.
    public let visionOSBuildBefore: String?

    private let usesPlatformCutoffs: Bool

    /// Internal conformance witness for builder accumulation.
    public var ruleSeal: StoreKitPaywallRuleSeal {
        StoreKitPaywallRuleSeal(.grandfather(self))
    }

    /// Creates a grandfathering rule.
    ///
    /// - Parameter originalAppVersionBefore: Exclusive version cutoff compared
    ///   numerically by dot-separated components.
    public init(originalAppVersionBefore: String) {
        self.originalAppVersionBefore = originalAppVersionBefore
        self.iOSBuildBefore = nil
        self.macOSVersionBefore = nil
        self.tvOSBuildBefore = nil
        self.visionOSBuildBefore = nil
        self.usesPlatformCutoffs = false
    }

    /// Creates a grandfathering rule with explicit per-platform cutoffs,
    /// starting with an iOS cutoff.
    ///
    /// At evaluation time, the cutoff matching `AppTransaction.originalPlatform`
    /// is selected so Universal Purchase apps compare each receipt against the
    /// numbering scheme of the platform on which it was originally acquired.
    /// Omitted or unrecognized platforms fail closed (never grant permanent access).
    ///
    /// - Parameters:
    ///   - iOSBuildBefore: Exclusive iOS (`CFBundleVersion`) build-number cutoff.
    ///   - macOSVersionBefore: Exclusive macOS and Mac Catalyst
    ///     (`CFBundleShortVersionString`) marketing-version cutoff.
    ///   - tvOSBuildBefore: Exclusive tvOS (`CFBundleVersion`) build-number cutoff.
    ///   - visionOSBuildBefore: Exclusive visionOS (`CFBundleVersion`) build-number cutoff.
    public init(
        iOSBuildBefore: String,
        macOSVersionBefore: String? = nil,
        tvOSBuildBefore: String? = nil,
        visionOSBuildBefore: String? = nil
    ) {
        self.init(
            platformCutoffs: (),
            iOSBuildBefore: iOSBuildBefore,
            macOSVersionBefore: macOSVersionBefore,
            tvOSBuildBefore: tvOSBuildBefore,
            visionOSBuildBefore: visionOSBuildBefore
        )
    }

    /// Creates a grandfathering rule with explicit per-platform cutoffs,
    /// starting with a macOS/Mac Catalyst cutoff.
    ///
    /// Omitted or unrecognized platforms fail closed (never grant permanent access).
    ///
    /// - Parameters:
    ///   - macOSVersionBefore: Exclusive macOS and Mac Catalyst
    ///     (`CFBundleShortVersionString`) marketing-version cutoff.
    ///   - tvOSBuildBefore: Exclusive tvOS (`CFBundleVersion`) build-number cutoff.
    ///   - visionOSBuildBefore: Exclusive visionOS (`CFBundleVersion`) build-number cutoff.
    public init(
        macOSVersionBefore: String,
        tvOSBuildBefore: String? = nil,
        visionOSBuildBefore: String? = nil
    ) {
        self.init(
            platformCutoffs: (),
            iOSBuildBefore: nil,
            macOSVersionBefore: macOSVersionBefore,
            tvOSBuildBefore: tvOSBuildBefore,
            visionOSBuildBefore: visionOSBuildBefore
        )
    }

    /// Creates a grandfathering rule with explicit per-platform cutoffs,
    /// starting with a tvOS cutoff.
    ///
    /// Omitted or unrecognized platforms fail closed (never grant permanent access).
    ///
    /// - Parameters:
    ///   - tvOSBuildBefore: Exclusive tvOS (`CFBundleVersion`) build-number cutoff.
    ///   - visionOSBuildBefore: Exclusive visionOS (`CFBundleVersion`) build-number cutoff.
    public init(
        tvOSBuildBefore: String,
        visionOSBuildBefore: String? = nil
    ) {
        self.init(
            platformCutoffs: (),
            iOSBuildBefore: nil,
            macOSVersionBefore: nil,
            tvOSBuildBefore: tvOSBuildBefore,
            visionOSBuildBefore: visionOSBuildBefore
        )
    }

    /// Creates a grandfathering rule with a visionOS cutoff.
    ///
    /// All other platforms fail closed (never grant permanent access).
    ///
    /// - Parameter visionOSBuildBefore: Exclusive visionOS (`CFBundleVersion`)
    ///   build-number cutoff.
    public init(visionOSBuildBefore: String) {
        self.init(
            platformCutoffs: (),
            iOSBuildBefore: nil,
            macOSVersionBefore: nil,
            tvOSBuildBefore: nil,
            visionOSBuildBefore: visionOSBuildBefore
        )
    }

    private init(
        platformCutoffs _: (),
        iOSBuildBefore: String?,
        macOSVersionBefore: String?,
        tvOSBuildBefore: String?,
        visionOSBuildBefore: String?
    ) {
        self.originalAppVersionBefore = Self.currentCompiledPlatformCutoff(
            iOSBuildBefore: iOSBuildBefore,
            macOSVersionBefore: macOSVersionBefore,
            tvOSBuildBefore: tvOSBuildBefore,
            visionOSBuildBefore: visionOSBuildBefore
        )
        self.iOSBuildBefore = iOSBuildBefore
        self.macOSVersionBefore = macOSVersionBefore
        self.tvOSBuildBefore = tvOSBuildBefore
        self.visionOSBuildBefore = visionOSBuildBefore
        self.usesPlatformCutoffs = true
    }

    func cutoff(for originalPlatform: StoreKitOriginalPlatform?) -> String? {
        guard usesPlatformCutoffs else {
            return originalAppVersionBefore
        }
        switch originalPlatform {
        case .macOS:
            return macOSVersionBefore
        case .iOS:
            return iOSBuildBefore
        case .tvOS:
            return tvOSBuildBefore
        case .visionOS:
            return visionOSBuildBefore
        case .unknown, nil:
            return nil
        }
    }

    private static func currentCompiledPlatformCutoff(
        iOSBuildBefore: String?,
        macOSVersionBefore: String?,
        tvOSBuildBefore: String?,
        visionOSBuildBefore: String?
    ) -> String? {
        #if os(macOS) || targetEnvironment(macCatalyst)
        macOSVersionBefore
        #elseif os(tvOS)
        tvOSBuildBefore
        #elseif os(visionOS)
        visionOSBuildBefore
        #else
        iOSBuildBefore
        #endif
    }
}

/// Result builder powering ``StoreKitPaywallConfiguration``'s declarative DSL.
@resultBuilder
public enum StoreKitPaywallConfigurationBuilder {
    /// Collects multiple rules into a flat rule array.
    ///
    /// - Parameter components: Rule groups produced by statements in the builder block.
    /// - Returns: Flattened array of rules.
    public static func buildBlock(
        _ components: [any StoreKitPaywallRule]...
    ) -> [any StoreKitPaywallRule] {
        components.flatMap { $0 }
    }

    /// Lifts a single ``StoreKitPaywallRule`` into the builder.
    ///
    /// - Parameter expression: A single configuration rule.
    /// - Returns: A one-element rule array.
    public static func buildExpression(
        _ expression: any StoreKitPaywallRule
    ) -> [any StoreKitPaywallRule] {
        [expression]
    }

    /// Supports `if` statements without an `else` branch.
    ///
    /// - Parameter component: Rules produced when the condition is true, or `nil`.
    /// - Returns: The rules when present, or an empty array.
    public static func buildOptional(
        _ component: [any StoreKitPaywallRule]?
    ) -> [any StoreKitPaywallRule] {
        component ?? []
    }

    /// Supports the first branch of an `if`/`else` or `switch` statement.
    ///
    /// - Parameter component: Rules produced by the first branch.
    /// - Returns: The branch's rules.
    public static func buildEither(
        first component: [any StoreKitPaywallRule]
    ) -> [any StoreKitPaywallRule] {
        component
    }

    /// Supports the second branch of an `if`/`else` or `switch` statement.
    ///
    /// - Parameter component: Rules produced by the second branch.
    /// - Returns: The branch's rules.
    public static func buildEither(
        second component: [any StoreKitPaywallRule]
    ) -> [any StoreKitPaywallRule] {
        component
    }

    /// Supports `for` loops inside the configuration builder.
    ///
    /// - Parameter components: Rules produced by each iteration.
    /// - Returns: Flattened array of rules.
    public static func buildArray(
        _ components: [[any StoreKitPaywallRule]]
    ) -> [any StoreKitPaywallRule] {
        components.flatMap { $0 }
    }

    /// Supports availability-gated rules (such as `if #available(...)`) inside the
    /// configuration builder.
    ///
    /// - Parameter component: Rules produced by the availability branch.
    /// - Returns: The branch's rules.
    public static func buildLimitedAvailability(
        _ component: [any StoreKitPaywallRule]
    ) -> [any StoreKitPaywallRule] {
        component
    }
}

/// Declarative configuration for ``StoreKitPaywallService``.
///
/// Build a configuration either with a preset factory for common business
/// models or with the result-builder DSL:
///
/// ```swift
/// // One-liner preset: 14-day full-usage trial + lifetime unlock
/// let config = StoreKitPaywallConfiguration.lifetime(
///     productID: "com.example.app.lifetime",
///     trial: .days(14, anchor: .appTransaction(fallbackStore: keychain))
/// )
///
/// // Declarative DSL: subscriptions + lifetime + trial + grandfathering
/// let hybrid = StoreKitPaywallConfiguration {
///     Subscription("com.example.pro.monthly", "com.example.pro.annual")
///     Lifetime("com.example.pro.lifetime")
///     Trial.weeks(2, anchor: .appTransaction(fallbackStore: keychain))
///     Grandfather(originalAppVersionBefore: "2.0")
/// }
/// ```
public struct StoreKitPaywallConfiguration: Sendable {
    /// StoreKit product identifiers that grant `EntitlementSnapshot.isPro`.
    public let subscriptionProductIDs: Set<String>
    /// StoreKit product identifiers that grant `EntitlementSnapshot.hasPermanentLicense`.
    public let lifetimeProductIDs: Set<String>
    /// Optional app-level free trial window.
    public let trial: Trial?
    /// Optional grandfathering rule granting permanent access to earlier paid users.
    public let grandfather: Grandfather?

    /// Union of all configured subscription and lifetime product identifiers.
    public var allProductIDs: Set<String> {
        subscriptionProductIDs.union(lifetimeProductIDs)
    }

    /// Creates a configuration directly from explicit fields.
    ///
    /// - Parameters:
    ///   - subscriptionProductIDs: Subscription product identifiers granting `isPro`.
    ///   - lifetimeProductIDs: Non-consumable product identifiers granting `hasPermanentLicense`.
    ///   - trial: Optional app-level free trial configuration.
    ///   - grandfather: Optional grandfathering cutoff rule.
    public init(
        subscriptionProductIDs: Set<String> = [],
        lifetimeProductIDs: Set<String> = [],
        trial: Trial? = nil,
        grandfather: Grandfather? = nil
    ) {
        self.subscriptionProductIDs = subscriptionProductIDs
        self.lifetimeProductIDs = lifetimeProductIDs
        self.trial = trial
        self.grandfather = grandfather
        #if DEBUG
        Self.validateOverlapInDebug(
            subscriptionProductIDs: subscriptionProductIDs,
            lifetimeProductIDs: lifetimeProductIDs
        )
        #endif
    }

    /// Creates a configuration using the declarative DSL.
    ///
    /// If multiple ``Trial`` or ``Grandfather`` rules appear, the last one
    /// wins. ``Subscription`` and ``Lifetime`` rules accumulate.
    ///
    /// - Parameter content: Builder closure emitting ``StoreKitPaywallRule`` values.
    public init(@StoreKitPaywallConfigurationBuilder _ content: () -> [any StoreKitPaywallRule]) {
        var subscriptions: Set<String> = []
        var lifetimes: Set<String> = []
        var trial: Trial?
        var grandfather: Grandfather?

        for rule in content() {
            switch rule.ruleSeal.kind {
            case .subscription(let productIDs):
                subscriptions.formUnion(productIDs)
            case .lifetime(let productIDs):
                lifetimes.formUnion(productIDs)
            case .trial(let trialRule):
                trial = trialRule
            case .grandfather(let grandfatherRule):
                grandfather = grandfatherRule
            }
        }

        self.init(
            subscriptionProductIDs: subscriptions,
            lifetimeProductIDs: lifetimes,
            trial: trial,
            grandfather: grandfather
        )
    }

    #if DEBUG
    private static func validateOverlapInDebug(
        subscriptionProductIDs: Set<String>,
        lifetimeProductIDs: Set<String>
    ) {
        let logger = Logger(subsystem: "Swidux", category: "StoreKitPaywall")
        let overlap = subscriptionProductIDs.intersection(lifetimeProductIDs)
        if !overlap.isEmpty {
            let ids = overlap.sorted().joined(separator: ", ")
            logger.warning(
                """
                StoreKitPaywallConfiguration registered product IDs as both Subscription \
                and Lifetime: \(ids, privacy: .public)
                """
            )
        }
    }

    func warnIfEmptyInDebug() {
        if subscriptionProductIDs.isEmpty
            && lifetimeProductIDs.isEmpty
            && trial == nil
            && grandfather == nil
        {
            Logger(subsystem: "Swidux", category: "StoreKitPaywall").warning(
                "StoreKitPaywallConfiguration has no products, trial, or grandfathering configured."
            )
        }
    }
    #endif

    /// Preset for a one-time lifetime unlock with an optional app-level free
    /// trial and optional grandfathering rule.
    ///
    /// - Parameters:
    ///   - productID: Non-consumable product identifier granting lifetime access.
    ///   - trial: Optional app-level free trial.
    ///   - grandfather: Optional grandfathering cutoff rule.
    /// - Returns: A configured ``StoreKitPaywallConfiguration``.
    public static func lifetime(
        productID: String,
        trial: Trial? = nil,
        grandfather: Grandfather? = nil
    ) -> StoreKitPaywallConfiguration {
        StoreKitPaywallConfiguration(
            lifetimeProductIDs: [productID],
            trial: trial,
            grandfather: grandfather
        )
    }

    /// Preset for multiple lifetime product identifiers (e.g. standard +
    /// supporter tiers) with an optional app-level free trial and grandfathering.
    ///
    /// - Parameters:
    ///   - productIDs: Non-consumable product identifiers granting lifetime access.
    ///   - trial: Optional app-level free trial.
    ///   - grandfather: Optional grandfathering cutoff rule.
    /// - Returns: A configured ``StoreKitPaywallConfiguration``.
    public static func lifetime(
        productIDs: some Sequence<String>,
        trial: Trial? = nil,
        grandfather: Grandfather? = nil
    ) -> StoreKitPaywallConfiguration {
        StoreKitPaywallConfiguration(
            lifetimeProductIDs: Set(productIDs),
            trial: trial,
            grandfather: grandfather
        )
    }

    /// Preset for auto-renewable subscriptions, optionally paired with one or
    /// more lifetime unlock products, an app-level trial, and grandfathering.
    ///
    /// - Parameters:
    ///   - productIDs: Subscription product identifiers granting `isPro`.
    ///   - lifetimeProductIDs: Optional non-consumable product identifiers granting
    ///     `hasPermanentLicense`.
    ///   - trial: Optional app-level free trial (in addition to any StoreKit
    ///     introductory subscription offers).
    ///   - grandfather: Optional grandfathering cutoff rule.
    /// - Returns: A configured ``StoreKitPaywallConfiguration``.
    public static func subscriptions(
        productIDs: some Sequence<String>,
        lifetimeProductIDs: some Sequence<String> = [],
        trial: Trial? = nil,
        grandfather: Grandfather? = nil
    ) -> StoreKitPaywallConfiguration {
        StoreKitPaywallConfiguration(
            subscriptionProductIDs: Set(productIDs),
            lifetimeProductIDs: Set(lifetimeProductIDs),
            trial: trial,
            grandfather: grandfather
        )
    }
}
