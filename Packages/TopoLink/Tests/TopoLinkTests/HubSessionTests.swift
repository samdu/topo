import Foundation
import Testing
import TopoCore
@testable import TopoLink

/// The conversation's own file over the hub's channel, both ways.
@Suite(.serialized) struct HubSessionTests {
    private let hub = DeviceID("mac-hub")
    private let session = "9ba36734-9623-4565-831e-f4248e38847e"

    private func move(_ lines: Int, results: [(name: String, data: Data)] = []) -> SessionMove {
        SessionMove(session: session, at: "/x/\(session)", seen: ["phone": [1...Int64(max(lines, 1))]],
                    transcript: Data((0..<lines).map { #"{"n":\#($0),"pad":"\#(String(repeating: "x", count: 1000))"}"# + "\n" }.joined().utf8), results: results)
    }

    /// A hub's listener over `shelf`, and the hub as a phone with its key finds it.
    private func served(_ shelf: SessionShelf, fetch: SessionMove? = nil, _ body: (UInt16, HubSession.Hub) async throws -> Void) async throws {
        let key = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: key, holds: { _, _ in false }, sessions: .init(
            held: { shelf.held(of: $0) }, keep: { shelf.keep($0, from: $1, rest: $2, results: $3) }, fetch: { fetch }))
        let port = try await server.start()
        let bound = await server.securePort ?? 0
        do { try await body(port, HubSession.Hub(key: key.on(port: bound), endpoint: "127.0.0.1:\(port)")) } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }

    private func scratch(_ body: (SessionShelf) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "topo-hubsession-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try await body(SessionShelf(folder: url.appending(path: "moved", directoryHint: .isDirectory)))
    }

    /// Larger than any one read, with the results beside it; and a longer one after it.
    @Test func aPhonesCopyIsKeptWholeAndThenTheRestOfIt() async throws {
        try await scratch { shelf in
            try await served(shelf) { _, hub in
                let first = move(3000, results: [("a.txt", Data(repeating: 7, count: 400_000))])
                #expect(await HubSession.give(first, to: hub, lan: true))
                #expect(shelf.load() == first)
                let second = move(3001, results: [("a.txt", Data(repeating: 7, count: 400_000)), ("b.txt", Data("b".utf8)), ("empty", Data())])
                #expect(await HubSession.give(second, to: hub, lan: true))
                #expect(shelf.load() == second)
            }
        }
    }

    @Test func aHubsConversationIsFetchedWholeOrNotAtAll() async throws {
        try await scratch { shelf in
            let own = move(2000, results: [("a.txt", Data("a".utf8)), ("b.txt", Data(repeating: 1, count: 300_000))])
            try await served(shelf, fetch: own) { _, hub in #expect(await HubSession.fetch(from: hub, lan: true) == own) }
            try await served(shelf) { _, hub in #expect(await HubSession.fetch(from: hub, lan: true) == nil) }
        }
    }

    /// Without the key nothing is taken or told, and the open port answers no.
    @Test func nothingMovesWithoutTheKey() async throws {
        try await scratch { shelf in
            try await served(shelf, fetch: move(2)) { port, hub in
                let wrong = HubSession.Hub(key: NudgeKey.mint(hub: self.hub).on(port: hub.key.port), endpoint: hub.endpoint)
                #expect(await HubSession.fetch(from: wrong, lan: true) == nil)
                #expect(await !HubSession.give(move(2), to: wrong, lan: true))
                for line in ["fetch\n", "give 10\n0123456789"] {
                    let answer = try await RawLine.exchange(port, line)
                    #expect(answer == "no")
                }
                #expect(shelf.head() == nil)
            }
        }
    }

    /// A hub built before this answers as it does any line it does not know.
    @Test func aHubThatMovesNoneSaysNo() async throws {
        let key = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: key, holds: { _, _ in false })
        let port = try await server.start()
        let found = HubSession.Hub(key: key.on(port: await server.securePort ?? 0), endpoint: "127.0.0.1:\(port)")
        #expect(await HubSession.fetch(from: found, lan: true) == nil)
        #expect(await !HubSession.give(move(2), to: found, lan: true))
        await server.stop()
    }
}
