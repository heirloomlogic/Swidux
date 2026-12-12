//
//  DeviceIdentity.swift
//  Swidux
//
//  Shared read-or-mint helper for a stable, anonymous per-install identity.
//

import Foundation
import Synchronization

extension KVKey where Value == String {
    /// Stable, anonymous per-install identity.
    ///
    /// Back this with a ``KeychainKeyValueStore`` so the identity survives app
    /// reinstall. Hydrate it once at launch into `AppState` and use it for both
    /// `AnalyticsIdentity(userID: \.deviceID, …)` and feature-flag bucketing —
    /// one identity, so A/B exposure correlates with the user analytics reports
    /// against.
    public static let deviceID = KVKey<String>("swidux.deviceID")
}

extension KeyValueStore {
    /// Returns a stable per-install identity, minting and persisting a fresh
    /// UUID string on first call.
    ///
    /// Call this **once** at launch on a ``KeychainKeyValueStore`` (or another
    /// ``SecureKeyValueStore``) so the value survives app reinstall, then hydrate
    /// it into `AppState`. A `UserDefaults`-backed store works but regenerates on
    /// reinstall — which silently re-buckets feature-flag assignments and breaks
    /// anonymous analytics continuity, so it is not recommended for identity.
    ///
    /// ```swift
    /// let kv = KeychainKeyValueStore(service: "com.example.myapp")
    /// let deviceID = kv.deviceIdentity()
    /// let initial = AppState(deviceID: deviceID, …)
    /// ```
    ///
    /// When ``lookup(_:)`` returns `.unreadable` (such as a locked Keychain before
    /// first unlock), this helper falls back to a process-scoped session UUID
    /// memoized per store location without overwriting the underlying item, so
    /// repeated calls in the same launch agree while preserving any existing
    /// persisted identity for subsequent unlocked launches.
    ///
    /// Call before spawning concurrency: two concurrent *first* calls can both
    /// mint, and the racers may observe different values for that one session.
    /// The persisted value is re-read after writing so the stored identity is
    /// authoritative from the next read on.
    ///
    /// - Parameter key: The key to read/write. Defaults to ``KVKey/deviceID``.
    /// - Returns: The existing identity, or a freshly minted-and-persisted one.
    public func deviceIdentity(key: KVKey<String> = .deviceID) -> String {
        switch lookup(key) {
        case .found(let existing):
            return existing
        case .undecodable(let data):
            if let recovered = DeviceIdentityRecovery.recoverIdentity(fromUndecodable: data) {
                _ = setValue(recovered, for: key)
                return recovered
            }
            let minted = UUID().uuidString
            guard setValue(minted, for: key) else { return minted }
            return value(key) ?? minted
        case .unreadable:
            return DeviceIdentitySessionCache.identity(for: self, key: key)
        case .missing:
            let minted = UUID().uuidString
            guard setValue(minted, for: key) else { return minted }
            return value(key) ?? minted
        }
    }
}

private enum DeviceIdentityStoreLocation: Hashable, Sendable {
    case keychain(KeychainKeyValueStore.StoreIdentity)
    case object(ObjectIdentifier)
    case valueType(ObjectIdentifier)

    init(store: any KeyValueStore) {
        if let keychain = store as? KeychainKeyValueStore {
            self = .keychain(keychain.storeIdentity)
        } else {
            let anyObj = store as AnyObject
            // `AnyObject` boxes value types into transient heap boxes; distinguish
            // class instances via `type(of: store) is AnyClass`.
            if type(of: store) is AnyClass {
                self = .object(ObjectIdentifier(anyObj))
            } else {
                self = .valueType(ObjectIdentifier(type(of: store)))
            }
        }
    }
}

private enum DeviceIdentityRecovery {
    static func recoverIdentity(fromUndecodable data: Data) -> String? {
        guard let string = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UUID(uuidString: trimmed) != nil else { return nil }
        return trimmed
    }
}

private enum DeviceIdentitySessionCache {
    private struct SessionIdentityKey: Hashable, Sendable {
        let store: DeviceIdentityStoreLocation
        let keyName: String
    }

    private static let sessionIdentities = Mutex<[SessionIdentityKey: String]>([:])

    static func identity(for store: any KeyValueStore, key: KVKey<String>) -> String {
        let cacheKey = SessionIdentityKey(
            store: DeviceIdentityStoreLocation(store: store),
            keyName: key.name
        )
        return sessionIdentities.withLock { cache in
            if let cached = cache[cacheKey] { return cached }
            let minted = UUID().uuidString
            cache[cacheKey] = minted
            return minted
        }
    }
}

extension KeychainKeyValueStore {
    static func recoverIdentity(fromUndecodable data: Data) -> String? {
        DeviceIdentityRecovery.recoverIdentity(fromUndecodable: data)
    }

    func sessionIdentity(for key: KVKey<String>) -> String {
        DeviceIdentitySessionCache.identity(for: self, key: key)
    }
}
