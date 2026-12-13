//
//  AnalyticsAction.swift
//  SwiduxAnalytics
//

public import Foundation

/// Explicit analytics actions for cases the passive mapper can't cover.
///
/// Mapper-driven tracking handles "action happened → emit event"
/// declaratively. These actions cover the gaps: screen views, identity
/// changes the app needs to force, ad-hoc events, and opt-out toggling.
public enum AnalyticsAction: Sendable, Equatable, Hashable {
    /// Track a one-off event from the app, bypassing the mapper.
    case track(AnalyticsEvent)

    /// Record a screen view. Updates ``AnalyticsState/currentScreen`` and
    /// emits a `"screen_view"` event with `"screen"` set to `name` plus any
    /// extra properties.
    case screenView(String, properties: [String: AnalyticsValue])

    /// Record that a mounted screen view appeared or updated while visible.
    /// Maintains an active screen stack so dismissing a modal sheet restores
    /// the previous screen.
    case screenEntered(id: UUID, String, properties: [String: AnalyticsValue])

    /// Record that a previously entered screen view disappeared.
    case screenExited(id: UUID)

    /// Explicitly identify the user.
    ///
    /// When an ``AnalyticsIdentity`` is configured and currently derives a
    /// different user ID (typically `nil`, because auth state hasn't landed
    /// yet), this identity overrides it: auto-identify neither resets nor
    /// re-identifies until the derived ID changes. From then on the derived
    /// ID drives identity again — catching up to this same ID is a no-op
    /// unless the derived properties differ, and a later change or sign-out
    /// fires `identify` or `reset` as usual. ``reset`` and opting out end
    /// the override.
    case identify(userID: String, properties: [String: AnalyticsValue])

    /// Link an anonymous distinct ID to a known user — call once when an
    /// anonymous user signs up. `previousID` defaults to the service's
    /// current anonymous ID when `nil`.
    case alias(newID: String, previousID: String?)

    /// Clear local identity (logout). Triggers `service.reset()`.
    case reset

    /// Opt the user in (`false`) or out (`true`) of analytics. Opting out
    /// also discards the plugin's queued `track`, `screenView`, `identify`
    /// and `alias` calls, clears local identity and calls `service.reset()`.
    ///
    /// Either value invokes the plugin's `onConsentChange` hook when one is
    /// configured, so a vendor SDK's own consent switch follows the plugin's
    /// gate. On opt-out the hook runs *before* `service.reset()`, ahead of
    /// any service call still queued. On opt-in it runs in queue order, after
    /// every call queued before it — including an earlier opt-out's reset.
    case setOptedOut(Bool)
}

extension AnalyticsAction {
    /// Convenience: screen view with no extra properties.
    public static func screenView(_ name: String) -> AnalyticsAction {
        .screenView(name, properties: [:])
    }

    /// Convenience: screen entered with no extra properties.
    public static func screenEntered(id: UUID, _ name: String) -> AnalyticsAction {
        .screenEntered(id: id, name, properties: [:])
    }

    /// Convenience: identify with no extra properties.
    public static func identify(userID: String) -> AnalyticsAction {
        .identify(userID: userID, properties: [:])
    }

    /// Convenience: alias without specifying a previous ID.
    public static func alias(newID: String) -> AnalyticsAction {
        .alias(newID: newID, previousID: nil)
    }
}
