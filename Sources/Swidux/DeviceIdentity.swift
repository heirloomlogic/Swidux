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
    /// first unlock) or persisting a newly minted identity fails (`setValue(_:for:)`
    /// returns `false`, such as on an unentitled host or
    /// `.whenPasscodeSetThisDeviceOnly` without a passcode), this helper falls back
    /// to a process-scoped session UUID memoized per store location without
    /// overwriting the underlying item, so repeated calls in the same launch agree
    /// while preserving any existing persisted identity for subsequent unlocked
    /// launches.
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
            if existing.contains(where: { !$0.isWhitespace }) {
                return existing
            }
            let minted = UUID().uuidString
            guard setValue(minted, for: key) else {
                return DeviceIdentitySessionCache.identity(for: self, key: key)
            }
            return value(key) ?? minted
        case .undecodable(let data):
            if let recovered = DeviceIdentityRecovery.recoverIdentity(fromUndecodable: data) {
                _ = setValue(recovered, for: key)
                return recovered
            }
            let minted = UUID().uuidString
            guard setValue(minted, for: key) else {
                return DeviceIdentitySessionCache.identity(for: self, key: key)
            }
            return value(key) ?? minted
        case .unreadable:
            return DeviceIdentitySessionCache.identity(for: self, key: key)
        case .missing:
            let minted = UUID().uuidString
            guard setValue(minted, for: key) else {
                return DeviceIdentitySessionCache.identity(for: self, key: key)
            }
            return value(key) ?? minted
        }
    }
}

private enum DeviceIdentityStoreLocation: Hashable, Sendable {
    case keychain(KeychainKeyValueStore.StoreIdentity)
    case userDefaults(ObjectIdentifier)
    case valueType(ObjectIdentifier)
}

private enum DeviceIdentityRecovery {
    static func recoverIdentity(fromUndecodable data: Data) -> String? {
        guard let string = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UUID(uuidString: trimmed) != nil else { return nil }
        return trimmed
    }
}

enum DeviceIdentitySessionCache {
    private struct SessionIdentityKey: Hashable, Sendable {
        let store: DeviceIdentityStoreLocation
        let keyName: String
    }

    private struct WeakObjectSlot: @unchecked Sendable {
        weak var object: AnyObject?
        var values: [String: String]
    }

    private static let sessionIdentities = Mutex<[SessionIdentityKey: String]>([:])
    private static let objectSessionIdentities = Mutex<[ObjectIdentifier: WeakObjectSlot]>([:])

    static var retainedObjectEntryCount: Int {
        objectSessionIdentities.withLock { $0.count }
    }

    static func identity(for store: any KeyValueStore, key: KVKey<String>) -> String {
        if let keychain = store as? KeychainKeyValueStore {
            return cachedValue(for: .keychain(keychain.storeIdentity), keyName: key.name)
        }
        if let userDefaultsStore = store as? UserDefaultsKeyValueStore {
            return cachedValue(
                for: .userDefaults(ObjectIdentifier(userDefaultsStore.defaults)),
                keyName: key.name
            )
        }
        // `AnyObject` boxes value types into transient heap boxes; distinguish
        // class instances via `type(of: store) is AnyClass`.
        if type(of: store) is AnyClass {
            let object = store as AnyObject
            let id = ObjectIdentifier(object)
            var survivingObjects: [AnyObject] = []
            let resolved = objectSessionIdentities.withLock { slots in
                var nextSlots: [ObjectIdentifier: WeakObjectSlot] = [:]
                nextSlots.reserveCapacity(slots.count)
                for (slotID, slot) in slots {
                    if let alive = slot.object {
                        survivingObjects.append(alive)
                        nextSlots[slotID] = slot
                    }
                }
                slots = nextSlots
                if var slot = slots[id], slot.object === object {
                    if let cached = slot.values[key.name] {
                        return cached
                    }
                    let minted = UUID().uuidString
                    slot.values[key.name] = minted
                    slots[id] = slot
                    return minted
                }
                let minted = UUID().uuidString
                slots[id] = WeakObjectSlot(object: object, values: [key.name: minted])
                return minted
            }
            _ = survivingObjects
            return resolved
        }
        return cachedValue(for: .valueType(ObjectIdentifier(type(of: store))), keyName: key.name)
    }

    private static func cachedValue(
        for location: DeviceIdentityStoreLocation,
        keyName: String
    ) -> String {
        let cacheKey = SessionIdentityKey(store: location, keyName: keyName)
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
