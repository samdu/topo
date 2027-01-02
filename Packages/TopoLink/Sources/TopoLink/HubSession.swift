import Foundation
import Network
import TopoCore

/// Moves the conversation's own file (`SessionMove`) between this phone and a hub, over the channel
/// the hub's key opens. A Mac can be connected to and a phone cannot, so both ways begin here:
/// `give` sends this phone's copy ahead, for the hub to go on with when it takes the mind, and
/// `fetch` takes the hub's when the mind comes here (`ProbeWire`).
public enum HubSession {
    /// A hub whose channel may be tried: its key, and where on the local network its record says it is.
    public struct Hub: Sendable {
        public var key: NudgeKey
        public var endpoint: String?
        public init(key: NudgeKey, endpoint: String?) { (self.key, self.endpoint) = (key, endpoint) }
    }

    /// How long a whole `give` may take.
    public static let giveBound: TimeInterval = 60
    /// How long a whole `fetch` may take: the first turn after the mind came here waits for it.
    public static let fetchBound: TimeInterval = 20

    /// The Macs whose records and keys are in the zone, the one last seen first.
    public static func hubs(in database: any RecordDatabase) async -> [Hub] {
        let macs = ((try? await DeviceDirectory(database: database).all()) ?? []).filter { $0.kind == .mac }.sorted { $0.seenAt > $1.seenAt }
        var hubs: [Hub] = []
        for mac in macs {
            if let key = try? await NudgeKey.read(for: mac.id, from: database) { hubs.append(Hub(key: key, endpoint: mac.endpoints.first)) }
        }
        return hubs
    }

    /// Whether the hub has all of `move` now. `lan`: whether the local network may be used.
    public static func give(_ move: SessionMove, to hub: Hub, lan: Bool, bound: TimeInterval = giveBound) async -> Bool {
        await over(hub, lan: lan, bound: bound) { connection in
            let head = try JSONEncoder().encode(move.head)
            guard head.count <= ProbeWire.headMost else { return false }
            let lines = NWConnection.Lines(connection)
            try await connection.send(ProbeWire.give(head.count) + head)
            guard let answer = try await lines.next(maximum: ProbeWire.headMost),
                  let held = try? JSONDecoder().decode(SessionHeld.self, from: Data(answer.utf8)) else { return false }
            let start = held.start(in: move)
            try await connection.send(ProbeWire.from(start))
            try await connection.sendAll(move.transcript.dropFirst(start))
            for (file, data) in zip(move.head.results, move.results) where !held.results.contains(file.digest) { try await connection.sendAll(data) }
            Perf.mark("session.give bytes=\(move.transcript.count - start) of=\(move.transcript.count)")
            return try await lines.next(maximum: 16) == "read"
        } ?? false
    }

    /// The hub's own conversation, or nil: it has none to give, is in the middle of a turn, or was
    /// not reached within `bound`.
    public static func fetch(from hub: Hub, lan: Bool, bound: TimeInterval = fetchBound) async -> SessionMove? {
        await over(hub, lan: lan, bound: bound) { connection -> SessionMove? in
            let lines = NWConnection.Lines(connection)
            try await connection.send(ProbeWire.fetch)
            guard let answer = try await lines.next(maximum: 256), let bytes = ProbeWire.number(after: "head", in: answer, most: ProbeWire.headMost),
                  let head = try? JSONDecoder().decode(SessionMove.Head.self, from: try await lines.bytes(bytes)), head.isSound else { return nil }
            let transcript = try await lines.bytes(head.transcript.bytes)
            var results: [Data] = []
            for file in head.results { results.append(try await lines.bytes(file.bytes)) }
            Perf.mark("session.fetch bytes=\(transcript.count)")
            return SessionMove(head: head, transcript: transcript, results: results)
        } ?? nil
    }

    private static func over<T: Sendable>(_ hub: Hub, lan: Bool, bound: TimeInterval,
                                          _ work: @escaping @Sendable (NWConnection) async throws -> T) async -> T? {
        // The channel is opened to a lease's holder: here the hub, whoever holds it.
        let lease = Lease(holder: hub.key.hub, endpoint: hub.endpoint, epoch: 0, expiresAt: .distantPast)
        guard case .success(let connection) = await HubNudge.connect(lease: lease, key: hub.key, lan: lan, connectBound: HubNudge.connectBound,
                                                                     label: "zone.hexagon.topo.link.session", made: { _ in true }) else { return nil }
        let ending = Task {
            try await Task.sleep(for: .seconds(bound))
            connection.cancel()
        }
        defer {
            ending.cancel()
            connection.cancel()
        }
        return await withTaskCancellationHandler { try? await work(connection) } onCancel: { connection.cancel() }
    }
}
