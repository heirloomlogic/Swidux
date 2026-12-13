//
//  KillswitchState.swift
//  SwiduxKillswitch
//
//  Observable state for the killswitch feature.
//

public import Foundation
public import Swidux

/// The killswitch feature's state slice.
///
/// Hosted in the app's root state via `@Slice var killswitch: KillswitchState`.
@Swidux
public nonisolated struct KillswitchState: Sendable, Equatable {
    /// `false`: undo and redo never roll this slice back; the verdict reflects the server, not anything the user did.
    public static var restoresOnUndo: Bool { false }

    /// Latest evaluated verdict; defaults to `.unknown`.
    public internal(set) var verdict: KillswitchVerdict = .unknown
    /// Timestamp of the last successful fetch, or `nil`.
    public internal(set) var lastFetchedAt: Date? = nil
    /// Human-readable description of the last fetch failure, or `nil`.
    public internal(set) var lastFetchError: String? = nil
    /// `true` while a network fetch is in flight.
    ///
    /// A `.fetch` dispatched meanwhile is dropped, whereas `.forceFetch`
    /// supersedes any in-flight fetch so explicit retries aren't stuck behind
    /// a stalled request. Cleared by the active fetch's outcome:
    /// `.verdictReceived(_, fromNetwork: true)`, `.fetchFailed`, or `.fetchCancelled`.
    public internal(set) var isFetching: Bool = false
    /// Synced by ``KillswitchPlugin`` to reflect whether a custom `openURL`
    /// handler bypasses platform-default opener scheme restrictions.
    var hasCustomURLOpener: Bool = false

    /// Compares public killswitch state properties, excluding internal plugin
    /// opener configuration so `TestStore` assertions remain agnostic to URL openers.
    public static func == (lhs: KillswitchState, rhs: KillswitchState) -> Bool {
        lhs.verdict == rhs.verdict
            && lhs.lastFetchedAt == rhs.lastFetchedAt
            && lhs.lastFetchError == rhs.lastFetchError
            && lhs.isFetching == rhs.isFetching
    }

    /// `true` when the verdict is `.blocked`.
    public var isBlocked: Bool { verdict.isBlocked }

    /// `true` when the verdict is `.blocked` and includes an update URL that
    /// can be opened cleanly on the current platform (or via custom `openURL`).
    public var canOpenUpdateURL: Bool {
        (hasCustomURLOpener ? verdict.openableUpdateURL : verdict.defaultPlatformOpenableUpdateURL) != nil
    }

    /// Creates a killswitch state with default values.
    public init(
        verdict: KillswitchVerdict = .unknown,
        lastFetchedAt: Date? = nil,
        lastFetchError: String? = nil,
        isFetching: Bool = false
    ) {
        self.verdict = verdict
        self.lastFetchedAt = lastFetchedAt
        self.lastFetchError = lastFetchError
        self.isFetching = isFetching
    }

    /// Hydrates an initial killswitch state by synchronously evaluating any
    /// cached configuration held by `service` against `appVersion`.
    ///
    /// Because cached blocks take effect immediately on launch (before the first
    /// network fetch finishes), blocked builds never flash unblocked UI on Frame 1.
    ///
    /// - Parameters:
    ///   - service: Killswitch service holding any cached configuration.
    ///   - appVersion: Current app version string; defaults to the host
    ///     bundle's `CFBundleShortVersionString`.
    /// - Returns: Hydrated ``KillswitchState``.
    public static func hydrated(
        from service: KillswitchService,
        appVersion: String =
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    ) -> KillswitchState {
        guard let cached = service.loadCached(), cached.version == 1 else {
            return KillswitchState()
        }
        return KillswitchState(
            verdict: KillswitchVerdict.evaluate(cached, against: appVersion)
        )
    }
}

extension KillswitchStateObserver {
    /// `true` when the verdict is `.blocked`.
    public var isBlocked: Bool { verdict.isBlocked }

    /// `true` when the verdict is `.blocked` and includes an update URL that
    /// can be opened cleanly on the current platform (or via custom `openURL`).
    public var canOpenUpdateURL: Bool {
        (hasCustomURLOpener ? verdict.openableUpdateURL : verdict.defaultPlatformOpenableUpdateURL) != nil
    }
}
