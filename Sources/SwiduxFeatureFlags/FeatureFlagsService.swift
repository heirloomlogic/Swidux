//
//  FeatureFlagsService.swift
//  SwiduxFeatureFlags
//

import Foundation
import Swidux

/// Provider-agnostic feature-flags backend.
///
/// Implementations need only fetch the wire-format config. Caching,
/// hydration, and evaluation are owned by the plugin so they are identical
/// regardless of backend. Built-in: ``HTTPFeatureFlagsService``. Third-party
/// adapters (LaunchDarkly, GrowthBook, Statsig) conform without changing
/// the plugin.
public protocol FeatureFlagsService: Sendable {
    func fetch() async throws -> FeatureFlagsConfig
}

/// Static feature-flags service returning a fixed config.
///
/// Useful for SwiftUI previews, tests, bundled defaults, and offline-first setups
/// where flags ship inside the app binary without a network endpoint.
public struct StaticFeatureFlagsService: FeatureFlagsService {
    /// Fixed config returned by ``fetch()``.
    public let config: FeatureFlagsConfig

    /// Creates a service that always returns `config`.
    ///
    /// - Parameter config: Config to return from every fetch; defaults to `.empty`.
    public init(config: FeatureFlagsConfig = .empty) {
        self.config = config
    }

    /// Returns the configured static config immediately.
    public func fetch() async throws -> FeatureFlagsConfig {
        config
    }
}

/// Default service: fetches the JSON wire format from a URL.
///
/// Apps host their flags JSON wherever convenient — static file on a CDN,
/// Cloudflare Worker, their own backend. Zero infrastructure required.
public struct HTTPFeatureFlagsService: FeatureFlagsService {
    /// Maximum accepted config payload. Flags JSON is a few KB; anything
    /// approaching this is a misconfigured or hostile endpoint.
    private static let maxResponseBytes = 1_000_000

    /// URL of the JSON config endpoint.
    public let url: URL
    private let session: URLSession
    private let decoder: JSONDecoder
    private let fetchTimeout: TimeInterval

    /// Creates a service that fetches the feature-flags JSON from `url`.
    ///
    /// The URL must be HTTPS (`http` is allowed only for `localhost` /
    /// `127.0.0.1` development servers) — flags gate features and rollouts,
    /// so the channel must not be tamperable in transit, regardless of the
    /// host app's ATS configuration.
    ///
    /// - Parameters:
    ///   - url: The JSON config endpoint; must be HTTPS.
    ///   - session: The URL session to fetch with.
    ///   - decoder: The decoder for the wire-format config.
    ///   - fetchTimeout: How long the whole fetch may take, in seconds —
    ///     headers and body together, not just the gap between packets, so a
    ///     response trickled in a byte at a time still fails on schedule.
    ///     Flags are a small control channel; a stalled request shouldn't hold
    ///     `isFetching` and keep every later refresh from running. A value
    ///     that isn't finite and positive (`.infinity`, say) sets no deadline.
    public init(
        url: URL,
        session: URLSession? = nil,
        decoder: JSONDecoder = .init(),
        fetchTimeout: TimeInterval = 10
    ) {
        precondition(
            Self.isAllowedEndpoint(url),
            "HTTPFeatureFlagsService URL must use HTTPS: \(url)"
        )
        BoundedResponse.warnIfLoopbackInRelease(url, channel: "Feature flags")
        self.url = url
        self.session = session ?? BoundedResponse.ephemeralSession
        self.decoder = decoder
        self.fetchTimeout = fetchTimeout
    }

    /// Returns `true` when `url` uses `https` or a loopback `http` host.
    static func isAllowedEndpoint(_ url: URL) -> Bool {
        BoundedResponse.isAllowedEndpoint(url)
    }

    /// Fetches and decodes the wire-format config. Throws on transport
    /// failures, non-2xx responses, and decode errors; the transfer is aborted
    /// once the response body exceeds the 1 MB cap (it is streamed, never fully
    /// buffered past the cap). On failure the plugin keeps its cached config.
    public func fetch() async throws -> FeatureFlagsConfig {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = fetchTimeout

        let data = try await BoundedResponse.data(
            for: request, session: session, limit: Self.maxResponseBytes,
            deadline: BoundedResponse.deadline(forTimeout: fetchTimeout)
        )

        return try decoder.decode(FeatureFlagsConfig.self, from: data)
    }
}
