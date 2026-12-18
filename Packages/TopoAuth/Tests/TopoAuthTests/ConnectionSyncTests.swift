import Foundation
import Testing
import Security
@testable import TopoAuth
import TopoIdentity

/// The connections sync through iCloud Keychain, and only the person's Disconnect removes them
/// everywhere: a sign-out, a takeover, a demotion or a first launch stops this device holding one
/// and leaves the synced copy to the person's other devices.
@Suite struct ConnectionSyncTests {
    private let token = Connection(token: "ops_abc", account: "Homelab")

    @Test func clearingHereLeavesASyncedConnection() throws {
        let store = InMemoryConnectionStore([.onePassword: token, .github: token], synced: [.onePassword])
        try store.clearAllHere()
        #expect(try store.load(.onePassword) == token, "another device's copy stands")
        #expect(try store.load(.github) == nil, "a copy on this device alone is gone")
    }

    @Test func disconnectingRemovesItEverywhere() throws {
        let store = InMemoryConnectionStore([.onePassword: token], synced: [.onePassword])
        try store.clear(.onePassword)
        #expect(try store.load(.onePassword) == nil)
    }
}

#if os(macOS)
/// An item naming a sync group in a keychain no group reaches (a test's file keychain, and so any
/// build not entitled to the group) is this device's alone, read, written and removed as one
/// with no group is.
@Suite struct KeychainSyncGroupTests {
    private func item(_ keychain: TemporaryKeychain) -> KeychainItem {
        var item = KeychainItem(service: "zone.hexagon.topo.tests", account: "sync-group",
                                syncGroup: KeychainConnectionStore().syncGroup)
        item.keychainPath = keychain.path
        return item
    }

    @Test func anItemWithAGroupRoundTripsWhereNoGroupReaches() throws {
        let keychain = try TemporaryKeychain()
        defer { keychain.delete() }
        let item = item(keychain)
        try item.write(Data("one".utf8))
        try item.write(Data("two".utf8))
        #expect(try item.read() == Data("two".utf8))
        try item.promote()
        #expect(try item.read() == Data("two".utf8), "promoting with no group to move it into keeps it")
        #expect(try item.deleteIfPresent())
        #expect(try item.read() == nil)
    }

    @Test func deletingHereRemovesTheCopyOnThisDevice() throws {
        let keychain = try TemporaryKeychain()
        defer { keychain.delete() }
        let item = item(keychain)
        try item.write(Data("here".utf8))
        try item.deleteHere()
        #expect(try item.read() == nil)
        try item.deleteHere()
    }

    @Test func theStoreKeepsItsConnectionsWhereNoGroupReaches() throws {
        let token = Connection(token: "ops_abc", account: "Homelab")
        let keychain = try TemporaryKeychain()
        defer { keychain.delete() }
        var store = KeychainConnectionStore()
        store.keychainPath = keychain.path
        try store.save(token, for: .onePassword)
        #expect(try store.load(.onePassword) == token)
        try store.clearHere(.onePassword)
        #expect(try store.load(.onePassword) == nil, "with no synced copy, this device's was the connection")
    }
}
#endif

/// The phone and the hub share the store, and a Disconnect clears the synced copy on every device,
/// so both what the item is found by and the group it is synced in are the identity's: one left
/// the released app's would have Topo Test's Disconnect take the released app's token away.
@Suite struct ConnectionsIdentityTests {
    @Test func theStoresServiceAndGroupAreTheIdentitys() {
        let test = KeychainConnectionStore(identity: TopoIdentity(info: ["TopoID": "zone.hexagon.topo.test"]))
        #expect(test.service == "zone.hexagon.topo.test.connections")
        #expect(test.syncGroup == "4A5NSJ6Y3G.zone.hexagon.topo.test.connections")
        // A test runner says no identity, so what it has is the released app's, as it is on phones.
        let topo = KeychainConnectionStore()
        #expect(topo.service == "zone.hexagon.topo.connections")
        #expect(topo.syncGroup == "4A5NSJ6Y3G.zone.hexagon.topo.connections")
    }

    #if os(macOS)
    /// One keychain, as one phone has: what one app keeps the other neither reads nor clears.
    @Test func neitherAppReachesTheOthersConnection() throws {
        let keychain = try TemporaryKeychain()
        defer { keychain.delete() }
        var topo = KeychainConnectionStore()
        var test = KeychainConnectionStore(identity: TopoIdentity(info: ["TopoID": "zone.hexagon.topo.test"]))
        topo.keychainPath = keychain.path
        test.keychainPath = keychain.path
        let token = Connection(token: "gho_abc", account: "samdu")
        try topo.save(token, for: .github)
        #expect(try test.load(.github) == nil)
        try test.clear(.github)
        #expect(try topo.load(.github) == token)
    }
    #endif
}

/// What `KeychainItem` asks of Security, against a keychain with a synced copy and a copy on this
/// device alone, entitled to the sync group or not: the branches no unentitled runner reaches,
/// with no real keychain touched.
@Suite struct KeychainItemSecurityTests {
    /// A keychain of one item's two copies. A query naming the group is refused
    /// `errSecMissingEntitlement` while not entitled; one marked synchronizable reaches the synced
    /// copy, any other this device's alone, as Security's default does.
    final class Keychain: @unchecked Sendable {
        private let lock = NSLock()
        var entitled: Bool
        private var copies: [Bool: Data] = [:]
        private(set) var adds = 0
        init(entitled: Bool, synced: String? = nil, local: String? = nil) {
            self.entitled = entitled
            copies[true] = synced.map { Data($0.utf8) }
            copies[false] = local.map { Data($0.utf8) }
        }
        var synced: String? { lock.withLock { copies[true].map { String(decoding: $0, as: UTF8.self) } } }
        var local: String? { lock.withLock { copies[false].map { String(decoding: $0, as: UTF8.self) } } }

        private func slot(_ q: [String: Any]) -> Bool? {
            if q[kSecAttrAccessGroup as String] != nil, !entitled { return nil }
            return q[kSecAttrSynchronizable as String] as? Bool == true
        }

        var calls: SecurityCalls {
            SecurityCalls(
                copy: { [self] q, result in
                    lock.withLock {
                        guard let slot = slot(q) else { return errSecMissingEntitlement }
                        guard let data = copies[slot] else { return errSecItemNotFound }
                        if q[kSecReturnData as String] as? Bool == true { result?.pointee = data as CFData }
                        return errSecSuccess
                    }
                },
                add: { [self] q in
                    lock.withLock {
                        guard let slot = slot(q) else { return errSecMissingEntitlement }
                        guard copies[slot] == nil else { return errSecDuplicateItem }
                        adds += 1
                        copies[slot] = q[kSecValueData as String] as? Data
                        return errSecSuccess
                    }
                },
                update: { [self] q, changes in
                    lock.withLock {
                        guard let slot = slot(q) else { return errSecMissingEntitlement }
                        guard copies[slot] != nil else { return errSecItemNotFound }
                        copies[slot] = changes[kSecValueData as String] as? Data
                        return errSecSuccess
                    }
                },
                delete: { [self] q in
                    lock.withLock {
                        guard let slot = slot(q) else { return errSecMissingEntitlement }
                        return copies.removeValue(forKey: slot) == nil ? errSecItemNotFound : errSecSuccess
                    }
                })
        }
    }

    private func item(_ keychain: Keychain) -> KeychainItem {
        var item = KeychainItem(service: "zone.hexagon.topo.tests", account: "security", syncGroup: "TEAM.zone.hexagon.topo.tests")
        item.calls = keychain.calls
        return item
    }

    @Test func aWriteIsSyncedAndTakesTheCopyHereAway() throws {
        let keychain = Keychain(entitled: true, local: "old")
        let item = item(keychain)
        try item.write(Data("one".utf8))
        #expect(keychain.synced == "one")
        #expect(keychain.local == nil, "the copy on this device alone, from before, goes")
        try item.write(Data("two".utf8))
        #expect(keychain.synced == "two", "a synced copy there already is updated")
        #expect(try item.read() == Data("two".utf8))
    }

    @Test func aBuildRefusedTheGroupKeepsItsItemHere() throws {
        let keychain = Keychain(entitled: false)
        let item = item(keychain)
        try item.write(Data("here".utf8))
        #expect(keychain.local == "here")
        #expect(keychain.synced == nil)
        #expect(try item.read() == Data("here".utf8))
        try item.promote()
        #expect(keychain.local == "here", "promoting with the group refused keeps the copy where it is")
        #expect(try item.deleteIfPresent())
        #expect(keychain.local == nil)
    }

    @Test func aCopyHereIsPromotedIntoTheGroup() throws {
        let keychain = Keychain(entitled: true, local: "here")
        try item(keychain).promote()
        #expect(keychain.synced == "here")
        #expect(keychain.local == nil)
    }

    /// Another device wrote the synced copy after this one's: it is the newer, and promoting
    /// takes this device's copy away without writing over it.
    @Test func aSyncedCopyIsNeverOverwrittenByAPromotion() throws {
        let keychain = Keychain(entitled: true, synced: "newer", local: "older")
        let item = item(keychain)
        #expect(try item.read() == Data("newer".utf8), "the synced copy is read first")
        try item.promote()
        #expect(keychain.synced == "newer")
        #expect(keychain.local == nil)
        #expect(keychain.adds == 0)
    }

    @Test func deletingHereLeavesTheSyncedCopyAndDeletingRemovesBoth() throws {
        let keychain = Keychain(entitled: true, synced: "everywhere", local: "here")
        let item = item(keychain)
        try item.deleteHere()
        #expect(keychain.local == nil)
        #expect(keychain.synced == "everywhere", "a device that stops using the item leaves every other device's")
        keychain.entitled = false
        #expect(try item.read() == nil, "a build refused the group reads this device's copy alone")
        keychain.entitled = true
        #expect(try item.deleteIfPresent())
        #expect(keychain.synced == nil)
        #expect(try item.deleteIfPresent() == false)
    }
}
