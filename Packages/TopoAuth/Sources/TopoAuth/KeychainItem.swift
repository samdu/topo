import Foundation
import Security

/// One generic-password item in the device keychain, as bytes: this device only
/// (`AfterFirstUnlockThisDeviceOnly`), so never synced to iCloud or restored to another phone,
/// unless it names a `syncGroup`.
///
/// An item with a `syncGroup` is iCloud Keychain's: written synchronizable (`AfterFirstUnlock`,
/// end to end encrypted by iCloud Keychain, never Topo's records) in that keychain access group, on
/// macOS in the data protection keychain, so every device on the Apple ID whose app is entitled to
/// the group reads it, and a delete on one is a delete on all. A build that is not entitled to the
/// group (an unsigned simulator build, a test runner, an unsigned hub) is refused the group with
/// `errSecMissingEntitlement`, and the item is then written this device only, as one with no group
/// is. Reads and deletes take either copy, so an item written before it synced is still read, and
/// the next write moves it into the group.
public struct KeychainItem: Sendable {
    public var service: String
    public var account: String
    /// The access group, team prefix and all, an item syncs in; nil for this device only.
    public var syncGroup: String?

    #if os(macOS)
    /// A file-based keychain to hold the item in, instead of the default search list. Nil, which
    /// is what the apps use, leaves every query as it is on iOS. The keychain tests set it to a
    /// keychain the test creates and unlocks, so the round trip neither needs an unlocked login
    /// keychain nor writes to it. A path that does not open is an error, never a fall back to the
    /// default keychain.
    public var keychainPath: String?
    #endif

    public init(service: String, account: String, syncGroup: String? = nil) {
        self.service = service
        self.account = account
        self.syncGroup = syncGroup
    }

    /// The group the item syncs in, where it can: never in a file keychain a test named.
    private var group: String? {
        #if os(macOS)
        if keychainPath != nil { return nil }
        #endif
        return syncGroup
    }

    /// The query for the synced copy alone.
    private func syncedQuery(_ group: String) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: group,
            kSecAttrSynchronizable as String: true,
        ]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    public struct Error: Swift.Error, Equatable {
        public var status: OSStatus
    }

    private func query() throws -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        #if os(macOS)
        if let keychainPath {
            // SecKeychainOpen succeeds on a path with no file at it, and every query then reads no
            // item, so the file is asked for first.
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: keychainPath, isDirectory: &isFolder), !isFolder.boolValue else {
                throw Error(status: errSecNoSuchKeychain)
            }
            var keychain: SecKeychain?
            let status = SecKeychainOpen(keychainPath, &keychain)
            guard status == errSecSuccess, let keychain else { throw Error(status: status) }
            q[kSecMatchSearchList as String] = [keychain]
        }
        #endif
        return q
    }

    public func read() throws -> Data? {
        if let group {
            var q = syncedQuery(group)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data { return data }
            // Not there, or a build the group is refused to: the copy on this device is the item.
            guard status == errSecItemNotFound || status == errSecMissingEntitlement else { throw Error(status: status) }
        }
        var q = try query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Error(status: status) }
        return data
    }

    /// The item's bytes, making them with `make` and writing them only where there is no item. A
    /// read that failed is thrown and never taken for no item, so a value that is there is never
    /// replaced by a new one: a device's name or key made again is another device.
    public func readOrMake(_ make: () throws -> Data) throws -> Data {
        if let existing = try read() { return existing }
        let made = try make()
        try write(made)
        return made
    }

    public func write(_ data: Data) throws {
        if let group {
            var add = syncedQuery(group)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            var status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(syncedQuery(group) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            }
            if status == errSecSuccess {
                // The synced copy is written, so a copy on this device alone, from before, goes.
                let local = SecItemDelete(try query() as CFDictionary)
                guard local == errSecSuccess || local == errSecItemNotFound else { throw Error(status: local) }
                return
            }
            guard status == errSecMissingEntitlement else { throw Error(status: status) }
        }
        let query = try query()
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #if os(macOS)
            // An add names its keychain with kSecUseKeychain; the search list is for lookups.
            if let list = add.removeValue(forKey: kSecMatchSearchList as String) as? [SecKeychain] {
                add[kSecUseKeychain as String] = list[0]
            }
            #endif
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Error(status: status) }
    }

    /// Moves a copy on this device alone into the sync group, so an item written before it synced
    /// reaches the other devices without being written again by hand. Nothing without a group or
    /// without a copy here; a build refused the group keeps its copy where it is.
    public func promote() throws {
        guard let group else { return }
        var q = try query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess, let data = result as? Data else { throw Error(status: status) }
        // A synced copy already there is the newer: another device wrote it after this one's.
        var synced = syncedQuery(group)
        synced[kSecMatchLimit as String] = kSecMatchLimitOne
        switch SecItemCopyMatching(synced as CFDictionary, nil) {
        case errSecSuccess:
            let local = SecItemDelete(try query() as CFDictionary)
            guard local == errSecSuccess || local == errSecItemNotFound else { throw Error(status: local) }
        case errSecItemNotFound:
            // Added and never updated: a synced copy that arrived since the check above is the
            // newer, and stays.
            var add = syncedQuery(group)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let added = SecItemAdd(add as CFDictionary, nil)
            if added == errSecMissingEntitlement { return }
            guard added == errSecSuccess || added == errSecDuplicateItem else { throw Error(status: added) }
            let local = SecItemDelete(try query() as CFDictionary)
            guard local == errSecSuccess || local == errSecItemNotFound else { throw Error(status: local) }
        case errSecMissingEntitlement:
            return
        case let other:
            throw Error(status: other)
        }
    }

    /// Deletes this device's own copy and leaves a synced one, which is every other device's
    /// too: what a device that stops using an item does, as against one removing it.
    public func deleteHere() throws {
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Error(status: status) }
    }

    public func delete() throws {
        _ = try deleteIfPresent()
    }

    /// Deletes the item, answering whether there was one.
    public func deleteIfPresent() throws -> Bool {
        var deleted = false
        if let group {
            let status = SecItemDelete(syncedQuery(group) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement else {
                throw Error(status: status)
            }
            deleted = status == errSecSuccess
        }
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Error(status: status) }
        return deleted || status == errSecSuccess
    }
}
