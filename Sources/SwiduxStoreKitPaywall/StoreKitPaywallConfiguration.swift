//
//  StoreKitPaywallConfiguration.swift
//  SwiduxStoreKitPaywall
//

import Foundation
import Swidux

extension KVKey where Value == Date {
    /// Persisted timestamp marking the start of an app-level StoreKit free
    /// trial when a ``/Swidux/KeyValueStore`` is used as a trial anchor or
    /// fallback.
    public static let storeKitTrialStartDate = KVKey<Date>(
        "swidux.storekit.trialStartDate.v1"
    )
}

/// A declarative rule accepted inside a ``StoreKitPaywallConfiguration``
/// builder block.
public protocol StoreKitPaywallRule: Sendable {}

/// Declares one or more StoreKit subscription product identifiers that grant
/// `EntitlementSnapshot.isPro`.
public struct Subscription: StoreKitPaywallRule, Equatable, Sendable {
    /// StoreKit product identifiers that grant pro subscription access.
    public let productIDs: Set<String>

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
public struct Lifetime: StoreKitPaywallRule, Equatable, Sendable {
    /// StoreKit product identifiers that grant a permanent/lifetime license.
    public let productIDs: Set<String>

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
public enum TrialAnchor: Sendable {
    /// Anchors the trial start to Apple-signed `AppTransaction.shared`
    /// (`originalPurchaseDate`), without ever triggering an unprompted
    /// `AppTransaction.refresh()` sign-in sheet.
    ///
    /// When `fallbackStore` is supplied (prefer `KeychainKeyValueStore`), it
    /// is used if `AppTransaction.shared` is unavailable, unverified, or
    /// running in Apple's Sandbox environment (TestFlight and App Store Review,
    /// where Apple hardcodes `originalPurchaseDate` to August 1, 2013), and
    /// retains the earliest observed non-sandbox start date across launches.
    /// When `fallbackStore` is `nil` and `AppTransaction.shared` is
    /// unavailable or sandboxed, the trial fails closed to `TrialStatus.none`.
    case appTransaction(fallbackStore: (any KeyValueStore)? = nil)

    /// Anchors the trial start to the first-launch timestamp recorded in the
    /// provided ``/Swidux/KeyValueStore`` (`KeychainKeyValueStore` strongly
    /// recommended so reinstalls or plist edits do not reset the trial).
    ///
    /// Useful when introducing a trial to an app that already has existing
    /// free installs whose `AppTransaction.originalPurchaseDate` predates the
    /// paywall rollout.
    case keyValueStore(any KeyValueStore)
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

    /// Creates a trial configuration.
    ///
    /// - Parameters:
    ///   - duration: Length of the free-trial window.
    ///   - anchor: Where the trial start date is anchored.
    ///   - clockSkewTolerance: Maximum tolerated backward clock skew.
    public init(
        duration: Duration,
        anchor: TrialAnchor = .appTransaction(),
        clockSkewTolerance: Duration = .seconds(60)
    ) {
        self.duration = duration < .zero ? .zero : duration
        self.anchor = anchor
        self.clockSkewTolerance = clockSkewTolerance < .zero ? .zero : clockSkewTolerance
    }

    /// Creates a trial lasting `count` days (24-hour periods).
    ///
    /// - Parameters:
    ///   - count: Number of days (non-positive values clamp to zero).
    ///   - anchor: Where the trial start date is anchored.
    /// - Returns: A configured ``Trial`` rule.
    public static func days(_ count: Int, anchor: TrialAnchor = .appTransaction()) -> Trial {
        let clamped = max(0, count)
        return Trial(duration: .seconds(Int64(clamped) * 86_400), anchor: anchor)
    }

    /// Creates a trial lasting `count` weeks (7-day periods).
    ///
    /// - Parameters:
    ///   - count: Number of weeks (non-positive values clamp to zero).
    ///   - anchor: Where the trial start date is anchored.
    /// - Returns: A configured ``Trial`` rule.
    public static func weeks(_ count: Int, anchor: TrialAnchor = .appTransaction()) -> Trial {
        let clamped = max(0, count)
        return Trial(duration: .seconds(Int64(clamped) * 7 * 86_400), anchor: anchor)
    }

    /// Creates a trial lasting an explicit `Duration`.
    ///
    /// - Parameters:
    ///   - duration: Length of the free-trial window.
    ///   - anchor: Where the trial start date is anchored.
    /// - Returns: A configured ``Trial`` rule.
    public static func duration(
        _ duration: Duration,
        anchor: TrialAnchor = .appTransaction()
    ) -> Trial {
        Trial(duration: duration, anchor: anchor)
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
        Self.interval(of: duration)
    }

    var clockSkewToleranceInterval: TimeInterval {
        Self.interval(of: clockSkewTolerance)
    }

    private static func interval(of duration: Duration) -> TimeInterval {
        max(
            0,
            TimeInterval(duration.components.seconds)
                + TimeInterval(duration.components.attoseconds) * 1e-18
        )
    }
}

/// Grants `EntitlementSnapshot.hasPermanentLicense` to users whose
/// Apple-signed `AppTransaction.originalAppVersion` is strictly earlier than
/// `beforeAppVersion`.
///
/// > Note: On iOS, StoreKit's `AppTransaction.originalAppVersion` contains
/// > `CFBundleVersion` (the build number, e.g. `"42"`). On macOS, it contains
/// > `CFBundleShortVersionString` (the marketing version, e.g. `"1.9"`). Pass
/// > the matching cutoff for each platform.
public struct Grandfather: StoreKitPaywallRule, Equatable, Sendable {
    /// Exclusive version cutoff; users with an earlier `originalAppVersion`
    /// receive a permanent license.
    public let beforeAppVersion: String

    /// Creates a grandfathering rule.
    ///
    /// - Parameter beforeAppVersion: Exclusive version cutoff compared
    ///   numerically by dot-separated components.
    public init(beforeAppVersion: String) {
        self.beforeAppVersion = beforeAppVersion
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
///     trial: .days(14)
/// )
///
/// // Declarative DSL: subscriptions + lifetime + trial + grandfathering
/// let hybrid = StoreKitPaywallConfiguration {
///     Subscription("com.example.pro.monthly", "com.example.pro.annual")
///     Lifetime("com.example.pro.lifetime")
///     Trial.weeks(2).anchored(.appTransaction(fallbackStore: keychain))
///     Grandfather(beforeAppVersion: "2.0")
/// }
/// ```
public struct StoreKitPaywallConfiguration: Sendable {
    /// StoreKit product identifiers that grant `EntitlementSnapshot.isPro`.
    public let subscriptionProductIDs: Set<String>
    /// StoreKit product identifiers that grant `EntitlementSnapshot.hasPermanentLicense`.
    public let lifetimeProductIDs: Set<String>
    /// Optional app-level free trial window.
    public let trial: Trial?
    /// Optional exclusive `originalAppVersion` cutoff granting permanent access
    /// to earlier paid users.
    public let grandfatherBeforeAppVersion: String?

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
    ///   - grandfatherBeforeAppVersion: Optional exclusive cutoff version for grandfathering.
    public init(
        subscriptionProductIDs: Set<String> = [],
        lifetimeProductIDs: Set<String> = [],
        trial: Trial? = nil,
        grandfatherBeforeAppVersion: String? = nil
    ) {
        self.subscriptionProductIDs = subscriptionProductIDs
        self.lifetimeProductIDs = lifetimeProductIDs
        self.trial = trial
        self.grandfatherBeforeAppVersion = grandfatherBeforeAppVersion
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
        var grandfather: String?

        for rule in content() {
            switch rule {
            case let sub as Subscription:
                subscriptions.formUnion(sub.productIDs)
            case let life as Lifetime:
                lifetimes.formUnion(life.productIDs)
            case let trialRule as Trial:
                trial = trialRule
            case let grandfatherRule as Grandfather:
                grandfather = grandfatherRule.beforeAppVersion
            default:
                break
            }
        }

        self.subscriptionProductIDs = subscriptions
        self.lifetimeProductIDs = lifetimes
        self.trial = trial
        self.grandfatherBeforeAppVersion = grandfather
    }

    /// Preset for a one-time lifetime unlock with an optional app-level free
    /// trial and optional grandfathering cutoff.
    ///
    /// - Parameters:
    ///   - productID: Non-consumable product identifier granting lifetime access.
    ///   - trial: Optional app-level free trial (e.g. `.days(14)` or `.weeks(2)`).
    ///   - grandfatherBeforeAppVersion: Optional exclusive version cutoff.
    /// - Returns: A configured ``StoreKitPaywallConfiguration``.
    public static func lifetime(
        productID: String,
        trial: Trial? = nil,
        grandfatherBeforeAppVersion: String? = nil
    ) -> StoreKitPaywallConfiguration {
        StoreKitPaywallConfiguration(
            lifetimeProductIDs: [productID],
            trial: trial,
            grandfatherBeforeAppVersion: grandfatherBeforeAppVersion
        )
    }

    /// Preset for multiple lifetime product identifiers (e.g. standard +
    /// supporter tiers) with an optional app-level free trial and grandfathering.
    ///
    /// - Parameters:
    ///   - productIDs: Non-consumable product identifiers granting lifetime access.
    ///   - trial: Optional app-level free trial.
    ///   - grandfatherBeforeAppVersion: Optional exclusive version cutoff.
    /// - Returns: A configured ``StoreKitPaywallConfiguration``.
    public static func lifetime(
        productIDs: some Sequence<String>,
        trial: Trial? = nil,
        grandfatherBeforeAppVersion: String? = nil
    ) -> StoreKitPaywallConfiguration {
        StoreKitPaywallConfiguration(
            lifetimeProductIDs: Set(productIDs),
            trial: trial,
            grandfatherBeforeAppVersion: grandfatherBeforeAppVersion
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
    ///   - grandfatherBeforeAppVersion: Optional exclusive version cutoff.
    /// - Returns: A configured ``StoreKitPaywallConfiguration``.
    public static func subscriptions(
        _ productIDs: some Sequence<String>,
        lifetimeProductIDs: some Sequence<String> = [],
        trial: Trial? = nil,
        grandfatherBeforeAppVersion: String? = nil
    ) -> StoreKitPaywallConfiguration {
        StoreKitPaywallConfiguration(
            subscriptionProductIDs: Set(productIDs),
            lifetimeProductIDs: Set(lifetimeProductIDs),
            trial: trial,
            grandfatherBeforeAppVersion: grandfatherBeforeAppVersion
        )
    }
}
