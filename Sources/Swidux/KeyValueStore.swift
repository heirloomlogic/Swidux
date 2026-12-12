//
//  KeyValueStore.swift
//  Swidux
//
//  Lightweight, testable key/value persistence for scalar preferences.
//  Production backend: `UserDefaultsKeyValueStore`. Test backend: `InMemoryKeyValueStore`.
//

public import Foundation
import Synchronization
public import os

/// A type-safe key for ``KeyValueStore``.
///
/// Declare each key once on `KVKey` so the value type travels with the name —
/// no magic strings, no per-call type parameters:
///
/// ```swift
/// extension KVKey where Value == Theme {
///     static let theme = KVKey<Theme>("theme")
/// }
///
/// extension KVKey where Value == String {
///     static let lastSeenVersion = KVKey<String>("lastSeenVersion")
/// }
/// ```
///
/// Then read and write through static-member literals:
///
/// ```swift
/// let theme = store.value(.theme) ?? .system
/// store.setValue(theme, for: .theme)
/// store.removeValue(for: .theme)
/// ```
public struct KVKey<Value: Codable>: Sendable, Hashable {
    /// The underlying name written to the backing store.
    public let name: String

    /// Creates a key with the given backing-store name.
    public init(_ name: String) {
        self.name = name
    }
}

/// Detailed outcome of reading a key from a ``KeyValueStore``.
///
/// ``KeyValueStore/value(_:)`` collapses `.missing`, `.unreadable`, and
/// `.undecodable(_:)` to `nil`. Use ``KeyValueStore/lookup(_:)`` when the
/// caller must distinguish an absent key from a temporarily locked store
/// (for example, a locked Keychain before first unlock) or corrupt bytes.
public enum KeyValueLookupResult<Value> {
    /// Found and decoded successfully.
    case found(Value)
    /// No item exists for this key.
    case missing
    /// The item could not be read due to an environment condition such as a
    /// locked keychain or missing entitlement. Callers should not overwrite
    /// this key as if it were `.missing`.
    case unreadable
    /// An item was read, but its payload failed to decode as `Value`.
    case undecodable(Data)
}

extension KeyValueLookupResult: Sendable where Value: Sendable {}
extension KeyValueLookupResult: Equatable where Value: Equatable {}
extension KeyValueLookupResult: Hashable where Value: Hashable {}

/// A typed, Codable-only key/value store for scalar preferences.
///
/// Apps inject a `KeyValueStore` through their `Environment`, hydrate initial
/// state from it once at app start, and write to it from effects:
///
/// ```swift
/// // Environment
/// struct AppEnvironment: Sendable {
///     var keyValue: any KeyValueStore
/// }
///
/// // Hydration
/// extension AppState {
///     static func hydrated(from store: any KeyValueStore) -> AppState {
///         AppState(theme: store.value(.theme) ?? .system)
///     }
/// }
///
/// // Reducer + effect
/// case .themeChanged(let theme):
///     state.theme = theme
///     return Effect { @Sendable _ in
///         environment.keyValue.setValue(theme, for: .theme)
///     }
/// ```
///
/// ## Hydration-only reads
///
/// Reads are intended for **hydration at app start**, not mid-cycle reads from
/// reducers. UserDefaults itself is thread-safe, but a reducer reading while an
/// effect writes creates ordering ambiguity. Reducers that need a preference
/// should read it once into state and then observe state.
///
/// ## Failures
///
/// - **Decode** (`value(_:)` / `lookup(_:)`): missing keys and decode failures
///   return `nil` from `value(_:)` and `.missing` / `.undecodable(_:)` from
///   `lookup(_:)`. Decode failures are logged via `os.Logger`.
/// - **Encode** (`setValue(_:for:)`): encode failures are logged and trigger
///   `assertionFailure` in DEBUG. Production builds log and continue. The API
///   does not throw — encoder errors are programmer mistakes (e.g. `Float.nan`),
///   and there is no useful runtime recovery from inside an effect.
/// - **Backing store unavailable**: `setValue(_:for:)` and `removeValue(for:)`
///   return `false`. The result is `@discardableResult`, so writes that cannot
///   fail meaningfully stay a single line. This matters for
///   ``KeychainKeyValueStore``, where an unsigned or unentitled build cannot
///   reach the keychain at all. No caller can fix that, so it logs and returns
///   instead of trapping.
///
/// ## Schema migration
///
/// `Codable` shape changes that aren't backward-compatible should declare a
/// new versioned key (e.g. `theme.v2`); this protocol does not provide
/// migration.
public protocol KeyValueStore: Sendable {
    /// Returns the decoded value, or `nil` if the key is absent, unreadable, or
    /// its payload fails to decode as `Value`.
    func value<Value>(_ key: KVKey<Value>) -> Value?

    /// Reads `key` and reports whether a value was found, missing, unreadable,
    /// or undecodable.
    func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value>

    /// Stores `value`. Passing `nil` removes the key. Encode failures are
    /// logged and trigger `assertionFailure` in DEBUG.
    ///
    /// - Returns: `true` if the store now holds the intended state. Discardable —
    ///   most callers write and move on; check it only where a backing store can
    ///   fail for environmental reasons, as ``KeychainKeyValueStore`` can.
    @discardableResult
    func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool

    /// Removes the value for `key`. No-op if absent.
    ///
    /// - Returns: `true` if the key is now absent, which includes the case where
    ///   it was never present.
    @discardableResult
    func removeValue<Value>(for key: KVKey<Value>) -> Bool

    /// Returns `true` if the key has any stored value, regardless of decodability.
    func contains<Value>(_ key: KVKey<Value>) -> Bool
}

extension KeyValueStore {
    /// Returns the decoded value, or `nil` if ``lookup(_:)`` returns anything
    /// other than `.found`.
    public func value<Value>(_ key: KVKey<Value>) -> Value? {
        switch lookup(key) {
        case .found(let value):
            value
        case .missing, .unreadable, .undecodable:
            nil
        }
    }
}

/// Marker protocol for tamper-resistant ``KeyValueStore`` backends suitable
/// for security-sensitive data such as cached entitlements, trial anchors, and
/// device identities.
///
/// In production apps, back these APIs with ``KeychainKeyValueStore``.
/// ``InMemoryKeyValueStore`` also conforms for unit tests and SwiftUI previews.
/// ``UserDefaultsKeyValueStore`` intentionally does not conform because
/// `UserDefaults` is a user-editable plist included in unencrypted backups.
public protocol SecureKeyValueStore: KeyValueStore {}

/// In-memory `KeyValueStore` and `SecureKeyValueStore` for tests and previews.
///
/// Reference semantics so a test can hand the same instance to `Environment`
/// and assert against it after effects run.
///
/// ```swift
/// let prefs = InMemoryKeyValueStore()
/// let env = AppEnvironment(keyValue: prefs)
/// // dispatch action that triggers an effect writing to keyValue, then:
/// #expect(prefs.value(.theme) == .dark)
/// ```
public final class InMemoryKeyValueStore: SecureKeyValueStore {
    private struct StorageState {
        var values: [String: Data]
        var unreadableKeys: Set<String> = []
        var allUnreadable = false
    }

    private let storage: Mutex<StorageState>
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let logger: Logger

    /// Creates an empty store, or one prepopulated with raw payloads.
    public init(
        _ initial: [String: Data] = [:],
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder(),
        logger: Logger = Logger(subsystem: "swidux", category: "kvstore")
    ) {
        self.storage = Mutex(StorageState(values: initial))
        self.encoder = encoder
        self.decoder = decoder
        self.logger = logger
    }

    /// Reads `key`, returning `.unreadable` when simulated-unreadable is active
    /// for `key.name` or the entire store.
    public func lookup<Value>(_ key: KVKey<Value>) -> KeyValueLookupResult<Value> {
        let lookupResult: (isUnreadable: Bool, data: Data?) = storage.withLock { state in
            if state.allUnreadable || state.unreadableKeys.contains(key.name) {
                return (true, nil)
            }
            return (false, state.values[key.name])
        }
        if lookupResult.isUnreadable { return .unreadable }
        guard let data = lookupResult.data else { return .missing }
        do {
            return .found(try decoder.decode(Value.self, from: data))
        } catch {
            logger.error(
                "Decode failed for key '\(key.name, privacy: .public)': \(error.localizedDescription, privacy: .public)"
            )
            return .undecodable(data)
        }
    }

    /// Stores `value`. Passing `nil` removes the key.
    ///
    /// - Returns: `true` unless encoding failed or the key/store is marked unreadable.
    @discardableResult
    public func setValue<Value>(_ value: Value?, for key: KVKey<Value>) -> Bool {
        guard let value else { return removeValue(for: key) }
        do {
            let data = try encoder.encode(value)
            return storage.withLock { state in
                guard !state.allUnreadable, !state.unreadableKeys.contains(key.name) else {
                    return false
                }
                state.values[key.name] = data
                return true
            }
        } catch {
            logger.error(
                "Encode failed for key '\(key.name, privacy: .public)': \(error.localizedDescription, privacy: .public)"
            )
            assertionFailure("Encode failed for key '\(key.name)': \(error)")
            return false
        }
    }

    /// Removes the value for `key`. No-op if absent.
    ///
    /// - Returns: `true` unless the key or store is currently marked unreadable.
    @discardableResult
    public func removeValue<Value>(for key: KVKey<Value>) -> Bool {
        storage.withLock { state in
            guard !state.allUnreadable, !state.unreadableKeys.contains(key.name) else {
                return false
            }
            _ = state.values.removeValue(forKey: key.name)
            return true
        }
    }

    /// Returns `true` if the key has any stored payload and is currently readable.
    public func contains<Value>(_ key: KVKey<Value>) -> Bool {
        storage.withLock { state in
            guard !state.allUnreadable, !state.unreadableKeys.contains(key.name) else {
                return false
            }
            return state.values[key.name] != nil
        }
    }

    /// Simulates an unreadable backing store (such as a locked Keychain before
    /// first unlock) for a single key name.
    public func setUnreadable(_ unreadable: Bool, for keyName: String) {
        storage.withLock { state in
            if unreadable {
                state.unreadableKeys.insert(keyName)
            } else {
                state.unreadableKeys.remove(keyName)
            }
        }
    }

    /// Simulates an unreadable backing store (such as a locked Keychain before
    /// first unlock) for a typed ``KVKey``.
    public func setUnreadable<Value>(_ unreadable: Bool, for key: KVKey<Value>) {
        setUnreadable(unreadable, for: key.name)
    }

    /// Simulates an unreadable backing store across all keys.
    public func setAllUnreadable(_ unreadable: Bool) {
        storage.withLock { $0.allUnreadable = unreadable }
    }

    /// Returns the raw payload map. Test-only affordance.
    public func snapshot() -> [String: Data] {
        storage.withLock { $0.values }
    }
}
