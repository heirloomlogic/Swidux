//
//  KillswitchVerdict.swift
//  SwiduxKillswitch
//
//  Verdict produced by evaluating a killswitch config.
//

public import Foundation
import os

/// Logs killswitch evaluation diagnostics.
private let logger = Logger(subsystem: "swidux", category: "killswitch")

/// The result of evaluating the current app version against a killswitch
/// configuration. Fail-open: unparseable data yields `.allowed`.
public enum KillswitchVerdict: Sendable, Equatable, Hashable {
    case unknown
    case allowed
    case blocked(title: String?, message: String?, updateURL: URL?)

    /// Evaluates the given config against `currentVersionString`.
    ///
    /// The current version is parsed leniently
    /// (``SemanticVersion/init(tolerant:)``) because
    /// `CFBundleShortVersionString` may carry one to three components —
    /// marketing versions like `"2.0"` must still evaluate. Config-side
    /// versions are parsed strictly and must be full `major.minor.patch`.
    ///
    /// Fail-open policy: if the current version string cannot be parsed even
    /// leniently, or if the config contains no matching rules, the verdict is
    /// `.allowed`. The unparseable case logs an error — it means the
    /// killswitch is silently inert for this install.
    ///
    /// A config-side version or range that fails strict parsing is skipped,
    /// and logged at error level with the offending string public. An
    /// operator who types `"2.0"` into `minimumSupportedVersion` sees their
    /// JSON served verbatim; this log is where the dead rule shows up.
    public static func evaluate(
        _ config: KillswitchConfig,
        against currentVersionString: String
    ) -> KillswitchVerdict {
        guard config.version == 1 else {
            logger.error(
                "Unsupported killswitch config version \(config.version) — killswitch fails open, verdict .allowed."
            )
            return .allowed
        }
        let rules = config.parsedRules()
        for rule in rules.malformed {
            logger.error(
                """
                Killswitch config rule \(rule, privacy: .public) is not strict \
                major.minor.patch SemVer (ranges: a.b.c..<x.y.z, lower < upper) — \
                the rule is ignored.
                """
            )
        }
        guard let currentVersion = SemanticVersion(tolerant: currentVersionString) else {
            logger.error(
                """
                Unparseable app version '\(currentVersionString, privacy: .public)' — \
                killswitch fails open, verdict .allowed.
                """
            )
            return .allowed
        }

        func blockedVerdict() -> KillswitchVerdict {
            .blocked(
                title: config.blockedTitle,
                message: config.blockedMessage,
                updateURL: config.updateURL.flatMap(URL.init(string:))
            )
        }

        // Check minimum supported version
        if let minVersion = rules.minimumSupportedVersion, currentVersion < minVersion {
            return blockedVerdict()
        }

        // Check explicitly blocked versions
        if rules.blockedVersions.contains(currentVersion) {
            return blockedVerdict()
        }

        // Check blocked ranges
        if rules.blockedRanges.contains(where: { $0.contains(currentVersion) }) {
            return blockedVerdict()
        }

        return .allowed
    }

    /// `true` when the verdict is `.blocked`.
    public var isBlocked: Bool {
        if case .blocked = self { return true }
        return false
    }

    /// The blocked verdict's update URL, but only when its scheme is safe to
    /// open, it carries no embedded credentials, and it includes a non-empty host.
    /// The URL comes from remote config, so only schemes that lead to an update
    /// (web or App Store) without userinfo tricks are honored.
    public var openableUpdateURL: URL? {
        guard case .blocked(_, _, let url) = self,
            let url,
            let scheme = url.scheme?.lowercased(),
            ["https", "itms-apps", "macappstore"].contains(scheme),
            let host = url.host(),
            !host.isEmpty,
            url.user == nil,
            url.password == nil
        else { return nil }
        return url
    }
}
