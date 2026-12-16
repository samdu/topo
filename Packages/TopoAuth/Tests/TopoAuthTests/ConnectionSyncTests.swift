import Foundation
import Testing
import TopoAuth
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
