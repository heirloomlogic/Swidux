//
//  UserDefaultsKeyValueStore.swift
//  Swidux
//
//  Production `KeyValueStore` backed by `UserDefaults`.
//  Every value is JSON-encoded as `Data`.
//

public import Foundation
public import os

/// A `KeyValueStore` backed by a `UserDefaults` suite.
///
/// All values are JSON-encoded as `Data` and read back through `Codable`.
/// This means `@AppStorage` cannot observe values written here — by design.
/// Swidux state is the source of truth; `@AppStorage` would be a parallel
/// observation channel that drifts.
///
/// This type intentionally does **not** conform to ``SecureKeyValueStore``:
/// `UserDefaults` is stored as a user-editable property list and included in
/// unencrypted device backups. Use ``KeychainKeyValueStore`` for cached
/// entitlements, trial anchors, and install identity.
///
/// ```swift
/// let prefs = UserDefaultsKeyValueStore()  // .standard
/// let shared = UserDefaultsKeyValueStore(suiteName: "group.com.example.app")
///     ?? UserDefaultsKeyValueStore()
/// ```
///
/// ## Sendable
///
/// Marked `@unchecked Sendable` because `UserDefaults` is documented
/// thread-safe but its `Sendable` conformance in Foundation is declared
/// `@available(*, unavailable)` — the type checker does not propagate it,
/// so any holder must opt in explicitly. Reads and writes against
/// `UserDefaults` are safe to perform from any actor.
public struct UserDefaultsKeyValueStore: KeyValueStore, @unchecked Sendable {
    let defaults: UserDefaults
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let logger: Logger

    /// Creates a store backed by the given `UserDefaults` suite.
    public init(
        suite: UserDefaults = .standard,
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder(),
        logger: Logger = Logger(subsystem: "swidux", category: "kvstore")
    ) {
        self.defaults = suite
        self.encoder = encoder
        self.decoder = decoder
        self.logger = logger
    }

    /// Creates a store backed by the named `UserDefaults` suite.
    ///
    /// Returns `nil` when `UserDefaults(suiteName:)` rejects `suiteName`
    /// (for example, `UserDefaults.globalDomain` or the app's own bundle
    /// identifier), allowing callers to handle an invalid suite without
    /// force-unwrapping `UserDefaults(suiteName:)`.
    ///
    /// - Parameters:
    ///   - suiteName: The App Group or custom suite name passed to `UserDefaults(suiteName:)`.
    ///   - encoder: JSON encoder used to serialize values.
    ///   - decoder: JSON decoder used to deserialize values.
    ///   - logger: Logger used for encode and decode diagnostics.
    public init?(
        suiteName: String,
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder(),
        logger: Logger = Logger(subsystem: "swidux", category: "kvstore")
    ) {
        guard let suite = UserDefaults(suiteName: suiteName) else { return nil }
        self.init(suite: suite, encoder: encoder, decoder: decoder, logger: logger)
    }

    /// Reads `key`, distinguishing absent keys from corrupt or undecodable payloads.
    /// Decode failures and non-`Data` payloads are logged.
    public func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> {
        guard let raw = defaults.object(forKey: key.name) else { return .missing }
        guard let data = raw as? Data else {
            logger.error(
                "Decode failed for key '\(key.name, privacy: .public)': stored value is not JSON Data"
            )
            return .undecodable(Data())
        }
        do {
            return .found(try decoder.decode(Value.self, from: data))
        } catch {
            logger.error(
                "Decode failed for key '\(key.name, privacy: .public)': \(error.localizedDescription)"
            )
            return .undecodable(data)
        }
    }

    /// Stores `value`. Passing `nil` removes the key.
    ///
    /// - Returns: `true` unless encoding failed. `UserDefaults` itself has no
    ///   reachability failure mode to report.
    @discardableResult
    public func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        guard let value else { return removeValue(for: key) }
        do {
            let data = try encoder.encode(value)
            defaults.set(data, forKey: key.name)
            return true
        } catch {
            logger.error(
                "Encode failed for key '\(key.name, privacy: .public)': \(error.localizedDescription)"
            )
            assertionFailure("Encode failed for key '\(key.name)': \(error)")
            return false
        }
    }

    /// Removes the value for `key`. No-op if absent.
    ///
    /// - Returns: `true` — removing from a `UserDefaults` suite cannot fail.
    @discardableResult
    public func removeValue<Value>(for key: KVKey<Value>) -> Bool {
        defaults.removeObject(forKey: key.name)
        return true
    }

    /// Returns `true` if the key has any stored value.
    public func contains<Value>(_ key: KVKey<Value>) -> Bool {
        defaults.object(forKey: key.name) != nil
    }
}
