//
//  FeatureFlagsService.swift
//  SwiduxFeatureFlags
//

public import Foundation
import Swidux

/// Provider-agnostic feature-flags backend.
///
/// Implementations need only fetch the wire-format config. Caching,
/// hydration, and evaluation are owned by the plugin so they are identical
/// regardless of backend. Built-in: ``HTTPFeatureFlagsService``. Third-party
/// adapters (LaunchDarkly, GrowthBook, Statsig) conform without changing
/// the plugin.
public protocol FeatureFlagsService: Sendable {
    /// Fetches the latest wire-format feature-flags config.
    func fetch() async throws -> FeatureFlagsConfig

    /// Cache isolation scope for persisting and hydrating configs across
    /// launches, or `nil` when unscoped.
    ///
    /// ``HTTPFeatureFlagsService`` returns a SHA-256 digest of its endpoint URL
    /// so repointing endpoints invalidates stale caches without storing URL
    /// credentials or query tokens in `KeyValueStore`.
    var cacheScope: String? { get }
}

extension FeatureFlagsService {
    /// Default unscoped cache key (`nil`).
    public var cacheScope: String? { nil }
}

/// Static feature-flags service returning a fixed config.
///
/// Useful for SwiftUI previews, tests, bundled defaults, and offline-first setups
/// where flags ship inside the app binary without a network endpoint.
public struct StaticFeatureFlagsService: FeatureFlagsService, Equatable, Hashable {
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
    /// Endpoint digest isolating cached configs per endpoint URL.
    public let cacheScope: String?
    /// Maximum duration allowed for the complete HTTP fetch (headers and body).
    public let fetchTimeout: Duration
    private let session: URLSession
    private let decoder: JSONDecoder

    /// Creates a service that fetches the feature-flags JSON from `url`.
    ///
    /// The URL must be HTTPS (`http` is allowed only for `localhost`,
    /// `127.0.0.1`, or `::1` development servers) — flags gate features and rollouts,
    /// so the channel must not be tamperable in transit, regardless of the
    /// host app's ATS configuration.
    ///
    /// - Parameters:
    ///   - url: The JSON config endpoint; must be HTTPS.
    ///   - fetchTimeout: How long the whole fetch may take — headers and body
    ///     together, not just the gap between packets, so a response trickled
    ///     in a byte at a time still fails on schedule. Flags are a small
    ///     control channel; a stalled request shouldn't hold `isFetching` and
    ///     keep every later refresh from running. A non-positive duration sets
    ///     no deadline.
    ///   - session: The URL session to fetch with.
    ///   - decoder: The decoder for the wire-format config.
    public init(
        url: URL,
        fetchTimeout: Duration = .seconds(10),
        session: URLSession? = nil,
        decoder: JSONDecoder = .init()
    ) {
        precondition(
            Self.isAllowedEndpoint(url),
            "HTTPFeatureFlagsService URL must use HTTPS: \(FetchFailureLog.loggable(url))"
        )
        BoundedResponse.warnIfLoopbackInRelease(url, channel: "Feature flags")
        self.url = url
        self.cacheScope = FeatureFlagsState.endpointDigest(for: url)
        self.fetchTimeout = fetchTimeout
        self.session = session ?? BoundedResponse.ephemeralSession
        self.decoder = decoder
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
        let deadline = BoundedResponse.deadline(forTimeout: fetchTimeout.timeInterval)
        if let deadline {
            request.timeoutInterval = deadline.timeInterval
        }

        let data = try await BoundedResponse.data(
            for: request, session: session, limit: Self.maxResponseBytes,
            deadline: deadline
        )

        return try decoder.decode(FeatureFlagsConfig.self, from: data)
    }
}
