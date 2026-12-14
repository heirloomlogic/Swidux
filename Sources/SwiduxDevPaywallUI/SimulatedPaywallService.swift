//
//  SimulatedPaywallService.swift
//  SwiduxDevPaywallUI
//

public import Foundation
import Swidux
public import SwiduxPaywall
import os

/// Errors thrown by ``SimulatedPaywallService`` when a failure is simulated.
public enum SimulatedPaywallError: LocalizedError, Sendable, Equatable, Hashable {
    /// `restorePurchases()` failed because restore-failure simulation is on.
    case restoreFailed
    /// `customerInfo()` failed because refresh-failure simulation is on.
    case refreshFailed

    /// A human-readable description of the simulated failure.
    public var errorDescription: String? {
        switch self {
        case .restoreFailed:
            "Simulated restore failure."
        case .refreshFailed:
            "Simulated refresh failure."
        }
    }
}

/// A stateful, fully driveable ``/SwiduxPaywall/PaywallService`` for development and QA.
///
/// Use this as the `service:` while the paywall vendor decision is still open.
/// It behaves like a micro version of the real thing: entitlement changes are
/// pushed through ``customerInfoStream()`` so they flow through the real
/// `PaywallPlugin` pipeline and survive later refresh/restore — exactly as a
/// RevenueCat/StoreKit service would.
///
/// The simulation surface (`grantPro()`, `grantTrial(duration:)`, `setRestoreShouldFail(_:)`, …)
/// is not part of ``/SwiduxPaywall/PaywallService``; the dev paywall UI in `SwiduxDevPaywallUI`
/// drives it. Hold a single instance and pass it to both `Store.configured()`
/// and the `.devPaywall(...)` view.
///
/// > Warning: This service simulates purchases — nothing is charged and no
/// > receipt exists. Release builds are supported so TestFlight/QA can drive
/// > the paywall vendor-free, but the service logs a fault at init in Release
/// > as a submission tripwire: replace it with a real `PaywallService` before
/// > shipping to the App Store.
public actor SimulatedPaywallService: PaywallService {
    nonisolated let instanceID = UUID()
    private var current: EntitlementSnapshot
    private var continuations: [UUID: AsyncStream<EntitlementSnapshot>.Continuation] = [:]
    private var trialExpiryTask: Task<Void, Never>?
    private var trialExpiryTaskID: UUID?
    private var scheduledTrialExpiryDate: Date?
    /// Whether `restorePurchases()` throws ``SimulatedPaywallError/restoreFailed``.
    public private(set) var restoreShouldFail = false
    /// Whether `customerInfo()` throws ``SimulatedPaywallError/refreshFailed``.
    public private(set) var refreshShouldFail = false
    /// Artificial latency applied to `customerInfo()` and `restorePurchases()`.
    public private(set) var artificialDelay: Duration = .zero
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    private let logger: Logger

    /// Creates a simulated paywall service with an initial entitlement.
    ///
    /// - Parameters:
    ///   - isPro: Initial subscription flag.
    ///   - hasPermanentLicense: Initial permanent-license flag.
    ///   - isInBillingGracePeriod: Initial billing grace-period flag.
    ///   - trial: Initial free-trial status.
    ///   - subsystem: Unified logging subsystem.
    ///   - category: Unified logging category.
    public init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        subsystem: String = "swidux",
        category: String = "Paywall"
    ) {
        self.init(
            isPro: isPro,
            hasPermanentLicense: hasPermanentLicense,
            isInBillingGracePeriod: isInBillingGracePeriod,
            trial: trial,
            now: { Date() },
            subsystem: subsystem,
            category: category
        )
    }

    init(
        isPro: Bool = false,
        hasPermanentLicense: Bool = false,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none,
        now: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await ContinuousClock().sleep(for: $0)
        },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        subsystem: String = "swidux",
        category: String = "Paywall"
    ) {
        self.now = now
        self.sleep = sleep
        self.monotonicNow = monotonicNow
        let seed = EntitlementSnapshot(
            isPro: isPro || isInBillingGracePeriod,
            hasPermanentLicense: hasPermanentLicense,
            isInBillingGracePeriod: isInBillingGracePeriod,
            trial: trial
        )
        self.current = Self.resolvedSnapshot(for: seed, at: now())
        self.logger = Logger(subsystem: subsystem, category: category)
        #if !DEBUG
        // Deliberate for TestFlight/QA, fatal for the App Store. Loud and
        // greppable in Console/sysdiagnose during submission prep.
        logger.fault(
            """
            SimulatedPaywallService active in a Release build — purchases are \
            SIMULATED. Replace with a real PaywallService before App Store submission.
            """
        )
        #endif
    }

    deinit {
        trialExpiryTask?.cancel()
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    // MARK: - PaywallService

    /// Returns the current entitlement, after any simulated latency, throwing
    /// ``SimulatedPaywallError/refreshFailed`` when refresh-failure is on.
    public func customerInfo() async throws -> EntitlementSnapshot {
        try await applyDelay()
        if refreshShouldFail {
            logger.info("customerInfo -> simulated failure")
            throw SimulatedPaywallError.refreshFailed
        }
        let snapshot = resolvedSnapshot()
        logger.info("customerInfo -> \(self.describe(snapshot), privacy: .public)")
        return snapshot
    }

    /// A long-lived multicast stream that yields the current entitlement
    /// immediately and again on every simulated change.
    public nonisolated func customerInfoStream() -> AsyncStream<EntitlementSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            // Registration hops onto the actor, so it lands after this call
            // returns. Anything granted in that window would reach a
            // continuation the actor hasn't seen — the stream's *first* value
            // is the current snapshot, replayed on registration, so a late
            // registration still delivers the latest state rather than an
            // update that was missed. `register` yields it for exactly that.
            let registerTask = Task {
                await self.register(id, continuation)
            }
            continuation.onTermination = { [weak self] _ in
                registerTask.cancel()
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    /// Returns the current entitlement, after any simulated latency, throwing
    /// ``SimulatedPaywallError/restoreFailed`` when restore-failure is on.
    public func restorePurchases() async throws -> EntitlementSnapshot {
        try await applyDelay()
        if restoreShouldFail {
            logger.info("restorePurchases -> simulated failure")
            throw SimulatedPaywallError.restoreFailed
        }
        let snapshot = resolvedSnapshot()
        logger.info("restorePurchases -> \(self.describe(snapshot), privacy: .public)")
        return snapshot
    }

    // MARK: - Simulation controls (driven by the dev paywall UI)

    /// Grants an active pro subscription and broadcasts it.
    public func grantPro() {
        update(EntitlementSnapshot(isPro: true), label: "grant pro")
    }

    /// Grants an active free trial starting now for `duration` (14 days by
    /// default) and broadcasts it, preserving any permanent license.
    ///
    /// - Parameter duration: Length of the simulated trial window.
    public func grantTrial(duration: Duration = .seconds(14 * 86_400)) {
        let base = resolvedSnapshot()
        let start = now()
        let rawSeconds = duration.timeInterval
        let seconds = rawSeconds.isFinite ? max(0, rawSeconds) : 0
        let trial: TrialStatus =
            seconds > 0
            ? .active(startedAt: start, expiresAt: start.addingTimeInterval(seconds))
            : .expired(endedAt: start)
        update(
            EntitlementSnapshot(
                isPro: false,
                hasPermanentLicense: base.hasPermanentLicense,
                isInBillingGracePeriod: false,
                trial: trial
            ),
            label: "grant trial"
        )
    }

    /// Transitions the simulated state to an expired trial with no subscription
    /// and broadcasts it, preserving any permanent license.
    public func expireTrial() {
        let base = resolvedSnapshot()
        update(
            EntitlementSnapshot(
                isPro: false,
                hasPermanentLicense: base.hasPermanentLicense,
                isInBillingGracePeriod: false,
                trial: .expired(endedAt: now())
            ),
            label: "expire trial"
        )
    }

    /// Grants a permanent/lifetime license and broadcasts it.
    public func grantPermanentLicense() {
        update(EntitlementSnapshot(hasPermanentLicense: true), label: "grant permanent license")
    }

    /// Revokes all entitlement and broadcasts the free snapshot.
    public func setFree() {
        update(EntitlementSnapshot(), label: "set free")
    }

    /// Sets whether an active pro subscription is granted while preserving the
    /// current `hasPermanentLicense` and `trial` values, and broadcasts the
    /// result if changed. Enabling `isPro` clears any active trial to `.none`.
    public func setPro(_ isPro: Bool) {
        let base = resolvedSnapshot()
        let nextTrial: TrialStatus = isPro && base.trial.isActive ? .none : base.trial
        update(
            EntitlementSnapshot(
                isPro: isPro,
                hasPermanentLicense: base.hasPermanentLicense,
                isInBillingGracePeriod: isPro ? base.isInBillingGracePeriod : false,
                trial: nextTrial
            ),
            label: "set pro"
        )
    }

    /// Sets whether a permanent/lifetime license is granted while preserving
    /// the current `isPro` and `trial` values, and broadcasts the result if
    /// changed. Enabling a permanent license clears any active trial to `.none`.
    public func setPermanentLicense(_ hasPermanentLicense: Bool) {
        let base = resolvedSnapshot()
        let nextTrial: TrialStatus =
            hasPermanentLicense && base.trial.isActive ? .none : base.trial
        update(
            EntitlementSnapshot(
                isPro: base.isPro,
                hasPermanentLicense: hasPermanentLicense,
                isInBillingGracePeriod: base.isInBillingGracePeriod,
                trial: nextTrial
            ),
            label: "set permanent license"
        )
    }

    /// Toggles whether the simulated subscription is in a billing grace period
    /// and broadcasts the result if changed. Enabling grace period also sets
    /// `isPro` to `true` and clears any active trial to `.none`.
    public func setBillingGracePeriod(_ isInBillingGracePeriod: Bool) {
        let base = resolvedSnapshot()
        let nextTrial: TrialStatus =
            isInBillingGracePeriod && base.trial.isActive ? .none : base.trial
        update(
            EntitlementSnapshot(
                isPro: isInBillingGracePeriod ? true : base.isPro,
                hasPermanentLicense: base.hasPermanentLicense,
                isInBillingGracePeriod: isInBillingGracePeriod,
                trial: nextTrial
            ),
            label: "set billing grace period"
        )
    }

    /// Sets the trial status while preserving `isPro` and `hasPermanentLicense`,
    /// clearing `isInBillingGracePeriod` if `trial` is active, and broadcasts
    /// the result if changed.
    public func setTrial(_ trial: TrialStatus) {
        let base = resolvedSnapshot()
        update(
            EntitlementSnapshot(
                isPro: base.isPro,
                hasPermanentLicense: base.hasPermanentLicense,
                isInBillingGracePeriod: trial.isActive ? false : base.isInBillingGracePeriod,
                trial: trial
            ),
            label: "set trial"
        )
    }

    /// Sets the entitlement from independent flags and broadcasts it.
    ///
    /// Unlike ``grantPro()`` / ``grantPermanentLicense()`` (which are mutually
    /// exclusive), this lets callers set any combination at once.
    ///
    /// - Parameters:
    ///   - isPro: Whether an active pro subscription is granted.
    ///   - hasPermanentLicense: Whether a permanent license is granted.
    ///   - isInBillingGracePeriod: Whether the subscription is in a billing grace period.
    ///   - trial: Free-trial status to apply.
    public func setEntitlement(
        isPro: Bool,
        hasPermanentLicense: Bool,
        isInBillingGracePeriod: Bool = false,
        trial: TrialStatus = .none
    ) {
        update(
            EntitlementSnapshot(
                isPro: isPro || isInBillingGracePeriod,
                hasPermanentLicense: hasPermanentLicense,
                isInBillingGracePeriod: isInBillingGracePeriod,
                trial: trial
            ),
            label: "set entitlement"
        )
    }

    /// Toggles whether `restorePurchases()` throws.
    public func setRestoreShouldFail(_ shouldFail: Bool) {
        restoreShouldFail = shouldFail
        logger.info("restoreShouldFail = \(shouldFail, privacy: .public)")
    }

    /// Toggles whether `customerInfo()` throws.
    public func setRefreshShouldFail(_ shouldFail: Bool) {
        refreshShouldFail = shouldFail
        logger.info("refreshShouldFail = \(shouldFail, privacy: .public)")
    }

    /// Sets an artificial latency applied to `customerInfo()` / `restorePurchases()`,
    /// clamped to `[0, 31_536_000]` seconds.
    public func setArtificialDelay(_ delay: Duration) {
        let clamped = min(max(.zero, delay), .seconds(31_536_000))
        artificialDelay = clamped
        logger.info("artificialDelay = \(clamped, privacy: .public)")
    }

    // MARK: - Internals

    private func resolvedSnapshot() -> EntitlementSnapshot {
        Self.resolvedSnapshot(for: current, at: now())
    }

    private static func resolvedSnapshot(
        for snapshot: EntitlementSnapshot,
        at currentTime: Date
    ) -> EntitlementSnapshot {
        guard case .active(let startedAt, let expiresAt) = snapshot.trial,
            currentTime >= expiresAt || currentTime < startedAt.addingTimeInterval(-60)
        else {
            return snapshot
        }
        return EntitlementSnapshot(
            isPro: false,
            hasPermanentLicense: snapshot.hasPermanentLicense,
            isInBillingGracePeriod: false,
            trial: .expired(endedAt: expiresAt),
            source: snapshot.source
        )
    }

    private func update(_ snapshot: EntitlementSnapshot, label: String) {
        let resolved = Self.resolvedSnapshot(for: snapshot, at: now())
        guard resolved != current else {
            logger.info("\(label, privacy: .public) -> unchanged")
            scheduleTrialExpiryIfNeeded(for: resolved)
            return
        }
        current = resolved
        logger.info("\(label, privacy: .public) -> \(self.describe(resolved), privacy: .public)")
        for continuation in continuations.values {
            continuation.yield(resolved)
        }
        scheduleTrialExpiryIfNeeded(for: resolved)
    }

    private func register(
        _ id: UUID,
        _ continuation: AsyncStream<EntitlementSnapshot>.Continuation
    ) {
        guard !Task.isCancelled else { return }
        continuations[id] = continuation
        let resolved = resolvedSnapshot()
        if resolved != current {
            current = resolved
            for (_, cont) in continuations {
                cont.yield(resolved)
            }
        } else {
            continuation.yield(resolved)
        }
        scheduleTrialExpiryIfNeeded(for: resolved)
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
        if continuations.isEmpty {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            trialExpiryTaskID = nil
            scheduledTrialExpiryDate = nil
        }
    }

    private func scheduleTrialExpiryIfNeeded(for snapshot: EntitlementSnapshot) {
        guard !continuations.isEmpty,
            case .active(_, let expiresAt) = snapshot.trial
        else {
            trialExpiryTask?.cancel()
            trialExpiryTask = nil
            trialExpiryTaskID = nil
            scheduledTrialExpiryDate = nil
            return
        }

        if scheduledTrialExpiryDate == expiresAt, trialExpiryTask != nil {
            return
        }

        trialExpiryTask?.cancel()
        trialExpiryTask = nil
        trialExpiryTaskID = nil
        scheduledTrialExpiryDate = expiresAt

        let taskID = UUID()
        trialExpiryTaskID = taskID
        let now = self.now
        let sleep = self.sleep
        let monotonicNow = self.monotonicNow
        trialExpiryTask = Task { [weak self] in
            let maxChunkSeconds: TimeInterval = 86_400
            var lastWallClock = now()
            var remainingBudget = expiresAt.timeIntervalSince(lastWallClock)
            var clockRollbackDetected = false
            while !Task.isCancelled {
                let current = now()
                if current < lastWallClock.addingTimeInterval(-60) {
                    clockRollbackDetected = true
                    break
                }
                lastWallClock = max(lastWallClock, current)
                let remaining = min(expiresAt.timeIntervalSince(lastWallClock), remainingBudget)
                guard remaining > 0 else { break }
                let sleepSeconds = min(remaining, maxChunkSeconds)
                let monotonicStart = monotonicNow()
                do {
                    try await sleep(.seconds(sleepSeconds))
                } catch {
                    return
                }
                let elapsed = max(0, monotonicStart.duration(to: monotonicNow()).timeInterval)
                remainingBudget -= elapsed
                if elapsed > 0 {
                    lastWallClock = lastWallClock.addingTimeInterval(elapsed)
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.refreshAfterTrialExpiry(
                taskID: taskID,
                forceExpire: clockRollbackDetected || remainingBudget <= 0 || lastWallClock >= expiresAt
            )
        }
    }

    private func refreshAfterTrialExpiry(taskID: UUID, forceExpire: Bool = false) {
        guard trialExpiryTaskID == taskID else { return }
        trialExpiryTask = nil
        trialExpiryTaskID = nil
        scheduledTrialExpiryDate = nil
        guard !continuations.isEmpty else { return }
        let resolved: EntitlementSnapshot =
            if forceExpire, case .active(_, let expiresAt) = current.trial {
                EntitlementSnapshot(
                    isPro: false,
                    hasPermanentLicense: current.hasPermanentLicense,
                    isInBillingGracePeriod: false,
                    trial: .expired(endedAt: expiresAt),
                    source: current.source
                )
            } else {
                resolvedSnapshot()
            }
        guard resolved != current else {
            scheduleTrialExpiryIfNeeded(for: resolved)
            return
        }
        current = resolved
        for continuation in continuations.values {
            continuation.yield(resolved)
        }
    }

    private func applyDelay() async throws {
        guard artificialDelay > .zero else { return }
        try await sleep(artificialDelay)
    }

    private func describe(_ snapshot: EntitlementSnapshot) -> String {
        let trialSummary: String =
            switch snapshot.trial {
            case .none:
                "none"
            case .active(_, let expiresAt):
                "active(expiresAt=\(expiresAt.ISO8601Format()))"
            case .expired(let endedAt):
                "expired(endedAt=\(endedAt.ISO8601Format()))"
            }
        return
            "isPro=\(snapshot.isPro) hasPermanentLicense=\(snapshot.hasPermanentLicense) "
            + "isInBillingGracePeriod=\(snapshot.isInBillingGracePeriod) trial=\(trialSummary)"
    }
}
