//
//  PaywallPlugin.swift
//  SwiduxPaywall
//

public import Foundation
public import Swidux
import os

#if !os(watchOS) && canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

private let paywallLogger = Logger(subsystem: "swidux", category: "paywall")

/// A Swidux plugin that manages paywall state and entitlement checking.
@MainActor
public final class PaywallPlugin<RootState, RootAction: Sendable>: SwiduxPlugin {
    /// Root state type of the host app.
    public typealias State = RootState
    /// Root action type of the host app.
    public typealias Action = RootAction

    /// Cancellation identifier used for ``PaywallAction/observeCustomerInfo`` effects,
    /// allowing host code to stop live entitlement observation via `store.cancel(id:)`.
    public nonisolated static var observeEffectID: ObserveCustomerInfoID { ObserveCustomerInfoID() }

    private let stateKeyPath: WritableKeyPath<RootState, PaywallState>
    private let toRootAction: @MainActor (PaywallAction) -> RootAction
    private let extractAction: @MainActor (RootAction) -> PaywallAction?
    private let service: any PaywallService
    private let openURL: @MainActor (URL) async -> Void
    private let requests = PaywallRequestGeneration()
    private let pluginID = UUID()

    /// Creates a paywall plugin wired into the host app.
    public init(
        state: WritableKeyPath<RootState, PaywallState>,
        action toRootAction: @escaping @MainActor (PaywallAction) -> RootAction,
        extractAction: @escaping @MainActor (RootAction) -> PaywallAction?,
        service: any PaywallService,
        openURL: (@MainActor (URL) async -> Void)? = nil
    ) {
        self.stateKeyPath = state
        self.toRootAction = toRootAction
        self.extractAction = extractAction
        self.service = service
        self.openURL = openURL ?? Self.defaultOpenURL
    }

    private static func defaultOpenURL(_ url: URL) async {
        #if os(watchOS)
        paywallLogger.notice("System URL opening for subscriptions is unavailable on watchOS.")
        #elseif canImport(UIKit)
        let selector = NSSelectorFromString("sharedApplication")
        guard
            UIApplication.responds(to: selector),
            let application = UIApplication.perform(selector)?.takeUnretainedValue()
                as? UIApplication
        else { return }
        _ = await application.open(url)
        #elseif canImport(AppKit)
        _ = NSWorkspace.shared.open(url)
        #endif
    }

    /// Whether a live customer-info observation stream is currently running.
    package var isObservingCustomerInfo: Bool { requests.isObservingStream }

    /// Cancels internal in-flight bookkeeping when the store tears down.
    public func cancel() {
        requests.cancelInFlight()
    }

    /// Routes paywall actions and returns effects for async work.
    public func reduce(state: inout RootState, action: RootAction) -> Effect<RootAction>? {
        guard let local = extractAction(action) else { return nil }
        let localEffect = reduceLocal(state: &state[keyPath: stateKeyPath], action: local)
        guard let localEffect else { return nil }
        return localEffect.map(toRootAction)
    }

    private func reduceLocal(
        state: inout PaywallState,
        action: PaywallAction
    ) -> Effect<PaywallAction>? {
        switch action {
        case .request(let reason):
            state.requestedReason = reason

        case .dismiss:
            guard state.requestedReason != nil else { return nil }
            state.requestedReason = nil
            return Effect.send(.refreshCustomerInfo)
                .cancellable(id: PaywallDismissEffectID(pluginID: pluginID), cancelInFlight: true)

        case .observeCustomerInfo:
            // A second dispatch must not create another live subscription.
            guard !requests.isObservingStream else { return nil }
            let service = self.service
            let requests = self.requests
            let streamID = requests.beginStream()
            return .cancellable(
                id: ObserveCustomerInfoID(),
                cancelInFlight: true,
                onCancel: .customerInfoStreamEnded(streamID: streamID)
            ) { send in
                let shouldSubscribe = await MainActor.run {
                    !Task.isCancelled && requests.isCurrentStream(streamID)
                }
                if shouldSubscribe {
                    for await snapshot in service.customerInfoStream() {
                        if Task.isCancelled { break }
                        await MainActor.run {
                            guard !Task.isCancelled, requests.isCurrentStream(streamID) else {
                                return
                            }
                            if snapshot.source == .live { requests.acceptStreamUpdate() }
                            send(.customerInfoUpdated(snapshot))
                        }
                        if Task.isCancelled { break }
                    }
                }
                // A finished stream is not an entitlement update, so dispatch
                // stream termination for the reducer to clear stream tracking.
                await MainActor.run {
                    guard requests.isCurrentStream(streamID) else { return }
                    send(.customerInfoStreamEnded(streamID: streamID))
                }
            }

        case .customerInfoStreamEnded(let streamID):
            _ = requests.endStream(streamID)

        case .refreshCustomerInfo:
            state.isLoading = true
            state.error = nil
            let service = self.service
            return requestEffect(
                id: PaywallRefreshEffectID(pluginID: pluginID),
                cancelInFlight: true,
                generation: requests.beginRead()
            ) { try await service.customerInfo() }

        case .customerInfoUpdated(let snapshot):
            if snapshot.source == .cacheSeed {
                // Bootstrap only. A seed may arrive while a live request is
                // suspended, or remain buffered until after it resolves.
                guard !requests.hasResolved else { return nil }
                state.isPro = snapshot.isPro
                state.hasPermanentLicense = snapshot.hasPermanentLicense
                state.isInBillingGracePeriod = snapshot.isInBillingGracePeriod
                state.trial = snapshot.trial
                return nil
            }
            // Stream updates and accepted request results supersede every
            // read that began before them. Check-and-send runs on MainActor,
            // so a newer update cannot interleave with a stale completion.
            requests.acceptResult()
            state.isPro = snapshot.isPro
            state.hasPermanentLicense = snapshot.hasPermanentLicense
            state.isInBillingGracePeriod = snapshot.isInBillingGracePeriod
            state.trial = snapshot.trial
            state.isLoading = requests.isLoading
            state.error = nil

        case .refreshFailed(let message):
            requests.failCurrentRead()
            state.isLoading = requests.isLoading
            state.error = message

        case .refreshCancelled(let requestID):
            guard requests.end(requestID) else { return nil }
            state.isLoading = requests.isLoading

        case .restorePurchases:
            state.isLoading = true
            state.error = nil
            let service = self.service
            let requestID = requests.beginRestore()
            return requestEffect(
                id: PaywallRestoreEffectID(pluginID: pluginID, requestID: requestID),
                cancelInFlight: false,
                generation: requestID
            ) { try await service.restorePurchases() }

        case .presentCustomerCenter:
            state.isCustomerCenterPresented = true

        case .dismissCustomerCenter:
            state.isCustomerCenterPresented = false

        case .openManageSubscriptions:
            let openURL = self.openURL
            return Effect { _ in
                guard !Task.isCancelled else { return }
                await Self.openManageSubscriptionsURL(using: openURL)
            }

        case .reset:
            let wasObserving = requests.isObservingStream
            let restoreIDs = requests.activeRestoreIDs
            state = PaywallState()
            requests.reset()
            _ = service.clearCache()
            var cancellations: [Effect<PaywallAction>] = [
                .cancel(id: PaywallRefreshEffectID(pluginID: pluginID)),
                .cancel(id: PaywallDismissEffectID(pluginID: pluginID)),
            ]
            cancellations.append(
                contentsOf: restoreIDs.map {
                    Effect<PaywallAction>.cancel(
                        id: PaywallRestoreEffectID(pluginID: pluginID, requestID: $0)
                    )
                }
            )
            if wasObserving {
                cancellations.append(.cancel(id: ObserveCustomerInfoID()))
            }
            return Effect.merge(cancellations)
        }
        return nil
    }

    private func requestEffect(
        id effectID: some Hashable & Sendable,
        cancelInFlight: Bool,
        generation: UUID,
        _ operation: @escaping @Sendable () async throws -> EntitlementSnapshot
    ) -> Effect<PaywallAction> {
        let requests = self.requests
        return Effect.cancellable(
            id: effectID,
            cancelInFlight: cancelInFlight,
            onCancel: .refreshCancelled(requestID: generation)
        ) { send in
            await withTaskCancellationHandler {
                guard
                    await MainActor.run(body: {
                        guard requests.isLive(generation) else { return false }
                        guard !Task.isCancelled else {
                            send(.refreshCancelled(requestID: generation))
                            return false
                        }
                        return true
                    })
                else { return }
                do {
                    let snapshot = try await operation()
                    await MainActor.run {
                        guard requests.isLive(generation) else { return }
                        if Task.isCancelled || requests.isOutranked(generation) {
                            // An outranked restore ends like a cancelled one:
                            // the stream's newer snapshot already stands.
                            send(.refreshCancelled(requestID: generation))
                        } else {
                            requests.end(generation)
                            send(.customerInfoUpdated(snapshot))
                        }
                    }
                } catch {
                    let message = error.localizedDescription
                    let isCancellation =
                        Task.isCancelled
                        || (error as? EntitlementReadError) == .superseded
                        || error is CancellationError
                        || (error as? URLError)?.code == .cancelled
                    await MainActor.run {
                        guard requests.isLive(generation) else { return }
                        if isCancellation {
                            send(.refreshCancelled(requestID: generation))
                        } else {
                            requests.endWithFailure(generation)
                            send(.refreshFailed(message))
                        }
                    }
                }
            } onCancel: {
                // Providers may ignore cancellation indefinitely. Clear only
                // this request's loading on MainActor without waiting for them.
                Task { @MainActor in
                    guard requests.isLive(generation) else { return }
                    send(.refreshCancelled(requestID: generation))
                }
            }
        }
    }

    private static func openManageSubscriptionsURL(
        using openURL: @MainActor (URL) async -> Void
    ) async {
        guard !Task.isCancelled else { return }
        await openURL(URL(static: "itms-apps://apps.apple.com/account/subscriptions"))
    }
}

/// Effect cancellation identifier for a plugin instance's in-flight reads.
private struct PaywallRefreshEffectID: Hashable, Sendable {
    let pluginID: UUID
}

/// Effect cancellation identifier for a dismiss-triggered customer-info refresh.
private struct PaywallDismissEffectID: Hashable, Sendable {
    let pluginID: UUID
}

/// Effect cancellation identifier for an individual in-flight restore request.
private struct PaywallRestoreEffectID: Hashable, Sendable {
    let pluginID: UUID
    let requestID: UUID
}

/// Effect cancellation identifier for ``PaywallPlugin``'s long-lived customer-info stream.
public struct ObserveCustomerInfoID: Hashable, Sendable {
    /// Creates an observation cancellation identifier.
    public init() {}
}

/// Decides which request results may still land.
///
/// Reads are ordered by when they *start*: only the newest may land, and any
/// accepted result supersedes it. A restore is a write, so it is ordered by
/// when it *completes*: its result reflects the account after the restore,
/// which is newer than anything a read resolved while it ran — even a read
/// that started later. No read therefore supersedes a restore.
///
/// The one thing that outranks a restore's snapshot is a live stream update
/// delivered after the restore began. The provider's feed is at least as new
/// as the restore, and a feed that reflects restores (RevenueCat's does)
/// re-emits the restored state anyway. A restore's error still lands.
///
/// Whether a restore may land and whether it holds the spinner are separate.
/// A provider can leave a restore suspended forever (a sign-in sheet that
/// never resolves), and nothing distinguishes that from a slow one. So an
/// accepted result releases the spinner of every restore in flight, while
/// each restore's own result or error still lands when it completes.
@MainActor
private final class PaywallRequestGeneration {
    /// The newest read, until it resolves or is superseded.
    private var currentRead: UUID?
    private var restores: [UUID: Restore] = [:]
    /// The active customer-info stream, used to reject late yields or exit
    /// notifications from a cancelled/superseded stream after re-observing.
    private var activeStreamID: UUID?
    /// Requests cleared by `Store.cancelEffects()` whose `onCancel` `.refreshCancelled`
    /// action is about to arrive synchronously.
    private var cancelledAwaitingReport: Set<UUID> = []
    private var pendingRestoreFailures = 0
    private(set) var hasResolved = false

    private struct Restore {
        /// Cleared once any newer result lands, so a hung restore can't pin `isLoading`.
        var holdsSpinner = true
        /// Set by a live stream update delivered after the restore began.
        var isOutranked = false
    }

    /// Whether the spinner should show: a read is in flight, or a restore no
    /// newer result has landed behind.
    var isLoading: Bool { currentRead != nil || restores.values.contains { $0.holdsSpinner } }

    /// Whether a live customer-info observation stream is currently active.
    var isObservingStream: Bool { activeStreamID != nil }

    /// Identifiers for all currently active read/restore requests.
    var inFlightRequestIDs: [UUID] {
        [currentRead].compactMap { $0 } + Array(restores.keys)
    }

    var activeRestoreIDs: [UUID] { Array(restores.keys) }

    func beginStream() -> UUID {
        let id = UUID()
        activeStreamID = id
        return id
    }

    func isCurrentStream(_ id: UUID) -> Bool {
        activeStreamID == id
    }

    @discardableResult
    func endStream(_ id: UUID) -> Bool {
        guard activeStreamID == id else { return false }
        activeStreamID = nil
        return true
    }

    /// Cancels in-flight request/stream tracking during `Store.cancelEffects()`
    /// while preserving `hasResolved` so delayed cache seeds cannot overwrite an
    /// already-resolved live entitlement.
    func cancelInFlight() {
        cancelledAwaitingReport.formUnion(inFlightRequestIDs)
        currentRead = nil
        restores.removeAll()
        activeStreamID = nil
        pendingRestoreFailures = 0
    }

    func reset() {
        currentRead = nil
        restores.removeAll()
        activeStreamID = nil
        cancelledAwaitingReport.removeAll()
        pendingRestoreFailures = 0
        hasResolved = false
    }

    func failCurrentRead() {
        if pendingRestoreFailures > 0 {
            pendingRestoreFailures -= 1
            return
        }
        currentRead = nil
    }

    func endWithFailure(_ id: UUID) {
        if restores.removeValue(forKey: id) != nil {
            pendingRestoreFailures += 1
            return
        }
        if id == currentRead {
            currentRead = nil
        }
    }

    func beginRead() -> UUID {
        let id = UUID()
        currentRead = id
        return id
    }

    func beginRestore() -> UUID {
        let id = UUID()
        restores[id] = Restore()
        return id
    }

    func isLive(_ id: UUID) -> Bool {
        id == currentRead || restores[id] != nil
    }

    /// Whether `id` is a restore whose snapshot a stream update has outranked.
    func isOutranked(_ id: UUID) -> Bool {
        restores[id]?.isOutranked == true
    }

    /// Ends `id`. Returns `false` if it had already ended or been superseded,
    /// so a duplicate or delayed completion changes nothing.
    @discardableResult
    func end(_ id: UUID) -> Bool {
        if restores.removeValue(forKey: id) != nil { return true }
        if id == currentRead {
            currentRead = nil
            return true
        }
        return cancelledAwaitingReport.remove(id) != nil
    }

    func acceptResult() {
        currentRead = nil
        hasResolved = true
        for id in restores.keys { restores[id]?.holdsSpinner = false }
    }

    /// Marks every restore in flight as outranked by a live stream update.
    func acceptStreamUpdate() {
        for id in restores.keys { restores[id]?.isOutranked = true }
    }
}
