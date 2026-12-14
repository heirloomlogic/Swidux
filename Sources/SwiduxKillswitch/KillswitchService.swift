//
//  KillswitchService.swift
//  SwiduxKillswitch
//
//  Closure-based service for fetching and caching killswitch config.
//

import CryptoKit
public import Foundation
import Swidux
import Synchronization
import os

/// Logs what the live service notices about a config it still accepts.
private let logger = Logger(subsystem: "swidux", category: "killswitch")

/// A provider-agnostic service for fetching and caching the remote
/// killswitch configuration.
public struct KillswitchService: Sendable {
    /// Fetches the latest config from the remote endpoint.
    public let fetch: @Sendable () async throws -> KillswitchConfig
    /// Loads the last persisted config from local cache, or `nil`.
    public let loadCached: @Sendable () -> KillswitchConfig?
    /// Persists a config to local cache.
    public let saveCached: @Sendable (KillswitchConfig) -> Void
    /// How long a cached config is considered fresh.
    public let cacheLifetime: Duration
    /// The longest the plugin waits on ``fetch``.
    ///
    /// `.fetch` skips while another network fetch is already in flight
    /// (whereas `.forceFetch` supersedes any earlier fetch), so an
    /// uncooperative fetch that never returns would stall later `.fetch` calls
    /// until this bound expires. Past this bound the plugin abandons the fetch,
    /// even if it ignores cancellation, and treats it as failed
    /// (`URLError.timedOut`), falling back to the cache. A non-positive
    /// duration means no bound.
    public let fetchTimeout: Duration
    /// Where ``fetch`` goes, for the plugin's failure log. Set by ``live(endpoint:cacheLifetime:fetchTimeout:session:)``;
    /// `nil` for a service built from closures, whose destination the plugin can't know.
    var endpoint: URL?

    /// Creates a service with the given closures.
    ///
    /// - Parameters:
    ///   - fetch: Fetches the latest config.
    ///   - loadCached: Loads the last persisted config, or `nil`. Called
    ///     synchronously on the main actor on hydration and `.fetch`, so keep
    ///     it to a small local read.
    ///   - saveCached: Persists a config.
    ///   - cacheLifetime: How long a cached config is considered fresh.
    ///   - fetchTimeout: The longest the plugin waits on `fetch`.
    public init(
        fetch: @escaping @Sendable () async throws -> KillswitchConfig,
        loadCached: @escaping @Sendable () -> KillswitchConfig?,
        saveCached: @escaping @Sendable (KillswitchConfig) -> Void,
        cacheLifetime: Duration = .seconds(3600),
        fetchTimeout: Duration = .seconds(10)
    ) {
        self.fetch = fetch
        self.loadCached = loadCached
        self.saveCached = saveCached
        self.cacheLifetime = cacheLifetime
        self.fetchTimeout = fetchTimeout
    }

    // MARK: - Live

    /// Maximum accepted config payload. Config JSON is a few KB; anything
    /// approaching this is a misconfigured or hostile endpoint.
    private static let maxResponseBytes = 65_536

    /// Production factory that fetches from a URL endpoint and caches to
    /// the system Caches directory.
    ///
    /// The endpoint must be HTTPS (`http` is allowed only for `localhost`,
    /// `127.0.0.1`, or `::1` development servers) — the killswitch is a remote control
    /// channel and must not be tamperable in transit, regardless of the host
    /// app's ATS configuration. The transfer is aborted the moment the response
    /// body exceeds 64 KB (it is streamed, never fully buffered past the cap),
    /// and non-2xx statuses are treated as fetch failures (the plugin then
    /// falls back to its cache).
    ///
    /// `fetchTimeout` bounds the whole fetch, headers and body together — not
    /// just the gap between packets. A response trickled in a byte at a time
    /// still fails at `fetchTimeout`, so the plugin reaches its cached verdict
    /// on schedule instead of waiting on a transfer that never ends. A
    /// non-positive `fetchTimeout` sets no deadline, leaving only the session's
    /// own timeouts.
    ///
    /// ## The cache is the other input path
    ///
    /// A cached config produces a verdict with exactly the authority a fetched
    /// one has, and it is reached without any successful fetch ever having
    /// happened — launch offline and the failure path loads it directly. So it
    /// is scoped and checked rather than trusted:
    ///
    /// - It lives in a **bundle-scoped subdirectory** of the caches directory.
    ///   On a non-sandboxed macOS build `.cachesDirectory` is `~/Library/Caches`,
    ///   shared by the whole user account, so a bare filename would have every
    ///   Swidux app reading every other's blocked verdict.
    /// - It records the **endpoint it came from**, and ``loadCached`` treats a
    ///   payload written for a different one as absent. Repointing the endpoint
    ///   therefore invalidates the cache rather than inheriting it.
    ///
    /// Neither of those makes the file authenticated. A process running as the
    /// user can still write it on a platform where the caches directory isn't
    /// sandboxed — see <doc:/Swidux/SecurityPosture>.
    public static func live(
        endpoint: URL,
        cacheLifetime: Duration = .seconds(3600),
        fetchTimeout: Duration = .seconds(10),
        session: URLSession? = nil
    ) -> KillswitchService {
        precondition(
            Self.isAllowedEndpoint(endpoint),
            "KillswitchService endpoint must use HTTPS: \(FetchFailureLog.loggable(endpoint))"
        )
        BoundedResponse.warnIfLoopbackInRelease(endpoint, channel: "Killswitch")
        let cacheURL = Self.cacheFileURL()
        let origin = Self.endpointDigest(for: endpoint)
        let freshCache = InMemoryFreshCache()
        let resolvedSession = session ?? BoundedResponse.ephemeralSession
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        var service = KillswitchService(
            fetch: {
                let deadline = BoundedResponse.deadline(forTimeout: fetchTimeout.timeInterval)
                var request = URLRequest(url: endpoint)
                if let deadline {
                    request.timeoutInterval = deadline.timeInterval
                }
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let data = try await BoundedResponse.data(
                    for: request, session: resolvedSession, limit: Self.maxResponseBytes,
                    deadline: deadline
                )
                let config = try decoder.decode(KillswitchConfig.self, from: data)
                #if DEBUG
                let unknown = KillswitchConfig.unknownKeys(in: data)
                for key in unknown.prefix(5) {
                    let safeKey = KillswitchVerdict.sanitizeDiagnostic(key)
                    logger.warning(
                        """
                        Killswitch config key \(safeKey, privacy: .public) is not one this build \
                        reads, so it has no effect. Check the spelling.
                        """
                    )
                }
                if unknown.count > 5 {
                    logger.warning(
                        "Found \(unknown.count - 5) additional unrecognized killswitch config key(s)."
                    )
                }
                #endif
                return config
            },
            loadCached: {
                let (inMemory, expectedGeneration) = freshCache.loadWithGeneration()
                if let inMemory {
                    return inMemory
                }
                guard let data = try? Data(contentsOf: cacheURL),
                    let cached = try? decoder.decode(CachedConfig.self, from: data),
                    cached.endpoint == origin
                else { return nil }
                return freshCache.populateFromDiskIfUnchanged(
                    cached.config,
                    expectedGeneration: expectedGeneration
                )
            },
            saveCached: { config in
                guard config.version == 1 else { return }
                freshCache.save(config) {
                    guard let data = try? encoder.encode(CachedConfig(endpoint: origin, config: config))
                    else { return }
                    try? FileManager.default.createDirectory(
                        at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: cacheURL, options: .atomic)
                }
            },
            cacheLifetime: cacheLifetime,
            fetchTimeout: fetchTimeout
        )
        service.endpoint = endpoint
        return service
    }

    private final class InMemoryFreshCache: Sendable {
        private let cached = Mutex<(config: KillswitchConfig?, generation: UInt64)>((nil, 0))
        private let diskWriteLock = Mutex<Void>(())

        func loadWithGeneration() -> (config: KillswitchConfig?, generation: UInt64) {
            cached.withLock { ($0.config, $0.generation) }
        }

        func populateFromDiskIfUnchanged(
            _ config: KillswitchConfig,
            expectedGeneration: UInt64
        ) -> KillswitchConfig {
            cached.withLock { state in
                if state.generation != expectedGeneration, let newer = state.config {
                    return newer
                }
                if state.generation == expectedGeneration {
                    state.config = config
                    state.generation &+= 1
                    return config
                }
                return state.config ?? config
            }
        }

        func save(_ config: KillswitchConfig, writeToDisk: () -> Void) {
            let targetGeneration = cached.withLock { state -> UInt64 in
                state.config = config
                state.generation &+= 1
                return state.generation
            }
            diskWriteLock.withLock { _ in
                guard cached.withLock({ $0.generation == targetGeneration }) else { return }
                writeToDisk()
            }
        }
    }

    /// A cached config plus the SHA-256 digest of the endpoint it was fetched from.
    ///
    /// The endpoint digest is what makes a cache refusable without writing raw
    /// credentials or query tokens to disk. Without it the file is just a
    /// config, and a config is a verdict — so anything that could put one there
    /// could block the app, including the previous build pointing at a
    /// different URL.
    private struct CachedConfig: Codable {
        let endpoint: String
        let config: KillswitchConfig
    }

    /// Returns `true` when `endpoint` uses `https` or a loopback `http` host.
    static func isAllowedEndpoint(_ endpoint: URL) -> Bool {
        BoundedResponse.isAllowedEndpoint(endpoint)
    }

    /// SHA-256 hex digest of `endpoint.absoluteString`, avoiding plaintext URLs
    /// (which may include credentials or query tokens) on disk.
    static func endpointDigest(for endpoint: URL) -> String {
        let digest = SHA256.hash(data: Data(endpoint.absoluteString.utf8))
        return digest.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// The subdirectory the cache lives in — the host bundle's identifier, or a
    /// fixed fallback where there isn't one (a CLI tool, a test host).
    ///
    /// Internal so a test can assert the scoping rather than restate the path.
    static var cacheScope: String { sanitizedCacheScope(for: Bundle.main.bundleIdentifier) }

    /// Sanitizes a bundle identifier into a single safe directory component
    /// that cannot traverse outside the caches directory.
    static func sanitizedCacheScope(for bundleIdentifier: String?) -> String {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            return "swidux-killswitch"
        }
        let sanitized = String(
            bundleIdentifier.unicodeScalars.map { scalar in
                let value = scalar.value
                let isAllowed =
                    (value >= 0x41 && value <= 0x5A)
                    || (value >= 0x61 && value <= 0x7A)
                    || (value >= 0x30 && value <= 0x39)
                    || value == 0x2E
                    || value == 0x5F
                    || value == 0x2D
                return isAllowed ? Character(scalar) : "_"
            }
        )
        guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else {
            return "swidux-killswitch"
        }
        return sanitized
    }

    /// Where the cached config lives. Internal for the same reason as
    /// ``cacheScope``.
    static func cacheFileURL() -> URL {
        let cachesDirectory =
            FileManager.default.urls(
                for: .cachesDirectory, in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return
            cachesDirectory
            .appendingPathComponent(cacheScope, isDirectory: true)
            .appendingPathComponent("swidux-killswitch.json")
    }

    // MARK: - Mock

    /// Test factory with an in-memory cache.
    public static func mock(
        result: @escaping @Sendable () async throws -> KillswitchConfig = {
            KillswitchConfig()
        },
        cached: KillswitchConfig? = nil,
        cacheLifetime: Duration = .seconds(3600),
        fetchTimeout: Duration = .seconds(10)
    ) -> KillswitchService {
        let cache = MockCache(initial: cached)

        return KillswitchService(
            fetch: result,
            loadCached: { cache.load() },
            saveCached: { config in cache.save(config) },
            cacheLifetime: cacheLifetime,
            fetchTimeout: fetchTimeout
        )
    }

    // MARK: - MockCache

    /// Thread-safe in-memory cache for testing.
    private final class MockCache: Sendable {
        private let stored: Mutex<KillswitchConfig?>

        init(initial: KillswitchConfig?) {
            self.stored = Mutex(initial)
        }

        func load() -> KillswitchConfig? {
            stored.withLock { $0 }
        }

        func save(_ config: KillswitchConfig) {
            stored.withLock { $0 = config }
        }
    }
}
