import Foundation
import TopoIdentity

/// A service Topo connects to on the person's behalf. Its token is held by the app in the device
/// keychain and never written into the guest: the guest asks the app for it over the tool service
/// each time it needs one.
public enum ConnectionService: String, CaseIterable, Sendable {
    case github
    /// A 1Password service account, which reaches the vaults it was made for.
    case onePassword = "1password"
}

/// One connection: the token, and who it is on the other side, as the Connections screen says it.
public struct Connection: Codable, Equatable, Sendable {
    public var token: String
    /// What the Connections screen names it by: the GitHub login, or the 1Password vaults the
    /// service account reaches.
    public var account: String

    public init(token: String, account: String) {
        self.token = token
        self.account = account
    }

    /// `ops_` and then only `[A-Za-z0-9_]`, the alphabet 1Password's service-account tokens are
    /// written in, under 8 KiB: what a paste must be, on the phone and on the hub, before `op` is
    /// run with it.
    public static func isServiceAccountToken(_ text: String) -> Bool {
        text.hasPrefix("ops_") && text.utf8.count > 4 && text.utf8.count < 8192
            && text.utf8.dropFirst(4).allSatisfy { byte in
                (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "_")
            }
    }
}

/// Where the connections live: one keychain item a service, synced to the person's other devices
/// through iCloud Keychain where the build is entitled to it.
public protocol ConnectionStore: Sendable {
    func load(_ service: ConnectionService) throws -> Connection?
    func save(_ connection: Connection, for service: ConnectionService) throws
    /// Removes the connection everywhere it is synced: the person's Disconnect.
    func clear(_ service: ConnectionService) throws
    /// Stops this device holding the connection and leaves the synced copy to the others: a
    /// sign-out, a takeover, a demotion or a first launch, none of which is the person
    /// disconnecting their other devices.
    func clearHere(_ service: ConnectionService) throws
}

extension ConnectionStore {
    public func clearHere(_ service: ConnectionService) throws { try clear(service) }

    /// Every service's own copy on this device, each attempted whatever the one before it
    /// answered; the first failure is thrown once all have been tried.
    public func clearAllHere() throws {
        var failure: Error?
        for service in ConnectionService.allCases {
            do { try clearHere(service) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    /// Every service's item, each attempted whatever the one before it answered; the first
    /// failure is thrown once all have been tried.
    public func clearAll() throws {
        var failure: Error?
        for service in ConnectionService.allCases {
            do { try clear(service) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}

/// The keychain, service `zone.hexagon.topo.connections` (the identity's: `TopoIdentity`), one
/// account a service, synced in the access group `syncGroup`, which Topo on the phone and the hub
/// are both entitled to, so a token connected on either is the other's too
/// (`KeychainItem.syncGroup`); Topo Test's is its own, and no hub's. A token an earlier build kept
/// on this device alone is moved into the group as it is read (`KeychainItem.promote`).
public struct KeychainConnectionStore: ConnectionStore {
    /// The keychain service, one per identity.
    public let service: String
    /// The team's prefix (`DEVELOPMENT_TEAM` in `project.yml`) and the group the entitlements name.
    public let syncGroup: String

    #if os(macOS)
    /// A file-based keychain for the tests (`KeychainItem.keychainPath`).
    public var keychainPath: String?
    #endif

    public init(identity: TopoIdentity = .current) {
        service = identity.connections
        syncGroup = "4A5NSJ6Y3G.\(identity.connections)"
    }

    private func item(_ service: ConnectionService) -> KeychainItem {
        var item = KeychainItem(service: self.service, account: service.rawValue, syncGroup: syncGroup)
        #if os(macOS)
        item.keychainPath = keychainPath
        #endif
        return item
    }

    public func load(_ service: ConnectionService) throws -> Connection? {
        let item = item(service)
        try item.promote()
        return try item.read().map { try JSONDecoder().decode(Connection.self, from: $0) }
    }

    public func save(_ connection: Connection, for service: ConnectionService) throws {
        try item(service).write(JSONEncoder().encode(connection))
    }

    public func clear(_ service: ConnectionService) throws {
        try item(service).delete()
    }

    public func clearHere(_ service: ConnectionService) throws {
        try item(service).deleteHere()
    }
}

#if DEBUG
/// For the tests, here rather than in a test target because the package's suite and the app's
/// both use it, and the app's test bundle takes its packages from the app. A Release build has none.
public final class InMemoryConnectionStore: ConnectionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [ConnectionService: Connection]
    /// The services whose connection stands as another device's synced copy would: `clearHere`
    /// leaves it, `clear` removes it.
    private var synced: Set<ConnectionService>

    public init(_ connections: [ConnectionService: Connection] = [:], synced: Set<ConnectionService> = []) {
        self.connections = connections
        self.synced = synced
    }

    public func clearHere(_ service: ConnectionService) throws {
        lock.withLock { if !synced.contains(service) { connections.removeValue(forKey: service) } }
    }

    public func load(_ service: ConnectionService) throws -> Connection? { lock.withLock { connections[service] } }
    public func save(_ connection: Connection, for service: ConnectionService) throws {
        lock.withLock { connections[service] = connection }
    }
    public func clear(_ service: ConnectionService) throws {
        lock.withLock {
            connections.removeValue(forKey: service)
            synced.remove(service)
        }
    }
}
#endif
