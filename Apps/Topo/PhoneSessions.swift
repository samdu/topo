import Foundation
import TopoAuth
import TopoCore
import TopoLink
import TopoUserland

/// How the phone's bridge reaches the person's Macs with the conversation's own file (`SessionCarrier`,
/// `docs/hub.md`, *The conversation's own file*): over the channel each hub's key in the zone opens,
/// on the local network only where that was allowed already, since nothing here asks for it.
actor PhoneSessions {
    private let database: any RecordDatabase
    private var hubs: [HubSession.Hub] = []
    private var read: (at: Date, login: LoginLife.Epoch)?
    /// A hub launched since has another key and port.
    private static let keptFor: TimeInterval = 600

    init(database: any RecordDatabase) { self.database = database.answering(within: 5) }

    @MainActor static func carrier(database: any RecordDatabase, login: LoginLife = .shared) -> SessionCarrier {
        let sessions = PhoneSessions(database: database)
        // However the login ends, one that waits was its.
        login.onEnd { SessionShelf(folder: GuestResident.movedSession).clear() }
        return SessionCarrier(
            folder: SessionFolder(root: GuestResident.homeDirectory, within: [".claude"], told: "\(ClaudeLauncher.home)/.claude",
                                  workingDirectory: ClaudeLauncher.home),
            shelf: SessionShelf(folder: GuestResident.movedSession),
            secrets: { await GuestResident.shared.secrets(connections: KeychainConnectionStore()) },
            fetch: { await sessions.fetch() },
            give: { await sessions.give($0) })
    }

    /// The conversation of the Mac that runs the mind now; nil at once when none does.
    private func fetch() async -> SessionMove? {
        let login = await LoginLife.shared.epoch
        guard let lease = try? await database.fetch(Lease.recordID).flatMap(Lease.init(record:)),
              let hub = await known().first(where: { $0.key.hub == lease.holder }) else { return nil }
        let move = await HubSession.fetch(from: hub, lan: await LocalNetworkAccess.shared.state == .allowed)
        if move == nil { read = nil }
        return await login.isCurrent ? move : nil
    }

    private func give(_ move: SessionMove) async {
        let login = await LoginLife.shared.epoch
        for hub in await known() {
            guard await login.isCurrent, !Task.isCancelled else { return }
            // One that was not reached may have another key by the next.
            if await !HubSession.give(move, to: hub, lan: LocalNetworkAccess.shared.state == .allowed) { read = nil }
        }
    }

    /// The hubs under this login, read from the zone again once the last read is old or one failed.
    private func known() async -> [HubSession.Hub] {
        if let read, Date().timeIntervalSince(read.at) < Self.keptFor, await read.login.isCurrent { return hubs }
        let login = await LoginLife.shared.epoch
        hubs = await HubSession.hubs(in: database)
        read = (Date(), login)
        return hubs
    }
}
