import TopoCore
import TopoCoreTesting
import TopoTurn
import TopoUserland
import XCTest

@testable import Topo

/// The guest going on with a hub's conversation, and sending its own ahead to one.
@MainActor
final class SessionCarryTests: XCTestCase {
    private let own = "11111111-1111-4111-8111-111111111111", sent = "9ba36734-9623-4565-831e-f4248e38847e"
    private let phone = DeviceID("phone")
    private var directory: URL!
    private var home: URL { directory.appending(path: "home", directoryHint: .isDirectory) }
    private var ledgerFile: URL { directory.appending(path: "ledger.json") }
    private var shelf: SessionShelf { SessionShelf(folder: directory.appending(path: "moved", directoryHint: .isDirectory)) }
    private var folder: SessionFolder { SessionFolder(root: home, within: [".claude"], told: "/home/topo/.claude", workingDirectory: "/home/topo") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "carry-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    /// What a carrier was handed, and a fetch held until it is answered.
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var moves: [SessionMove] = []
        private var gate: CheckedContinuation<SessionMove?, Never>?
        var given: [SessionMove] { lock.withLock { moves } }
        var isFetching: Bool { lock.withLock { gate != nil } }
        func give(_ move: SessionMove) { lock.withLock { moves.append(move) } }
        func fetch() async -> SessionMove? { await withCheckedContinuation { gate in lock.withLock { self.gate = gate } } }
        func answer(_ move: SessionMove?) {
            let gate = lock.withLock { defer { self.gate = nil }; return self.gate }
            gate?.resume(returning: move)
        }
    }

    private func launch(_ database: any RecordDatabase, _ wire: Wire, secrets: [String]? = ["hunter2-hunter2"],
                        _ script: ScriptedGuest.Answer...) async throws -> (TurnRunner, GuestBridge, ScriptedGuest) {
        let guest = ScriptedGuest(home: home, script: script, session: own)
        let carrier = SessionCarrier(folder: folder, shelf: shelf, secrets: { secrets }, fetch: { await wire.fetch() }, give: { wire.give($0) })
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile, carrier: carrier)
        let log = TurnLog(database: database)
        return (TurnRunner(log: log, writer: try await log.writer(for: phone), lease: steadyLease(database, phone), brain: bridge), bridge, guest)
    }

    private func write(_ database: any RecordDatabase, _ role: TurnRole, _ text: String, device: String) async throws {
        let log = TurnLog(database: database)
        _ = try await log.writer(for: DeviceID(device)).append(role, text, continuing: try await log.read())
    }

    /// The hub's conversation, told every turn of the log as it stands.
    private func hubs(_ database: any RecordDatabase) async throws -> SessionMove {
        var seen = Coverage()
        seen.insert(try await TurnLog(database: database).read().ordered.map(\.ref))
        return SessionMove(session: sent, at: "/Users/me/hub/\(sent)", seen: seen.runs, transcript: Data("{}\n".utf8), results: [])
    }

    private func eventually(_ what: String, _ holds: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await holds() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never: \(what)")
    }

    /// Words said while it is on its way wait for their turn, which goes to the conversation that
    /// came and tells it nothing it has. Mutants: the words given ahead to the guest's own; the turn
    /// not waiting for the fetch.
    func testTheFirstTurnHereGoesToTheConversationThatCame() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), .reply("two"), .reply("three"))
        _ = try await runner.run("first", model: .sonnet)
        try await write(db, .person, "asked at the Mac", device: "mac")
        try await write(db, .assistant, "answered at the Mac", device: "mac")
        await bridge.expectMove()
        try await eventually("the fetch begun") { wire.isFetching }
        let heard = await bridge.hear("second", nonce: "n2", context: [], model: .sonnet)
        XCTAssertFalse(heard)
        let asking = Task { try await runner.run("second", model: .sonnet, nonce: "n2") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guest.inputs.count, 1, "the turn did not wait")
        wire.answer(try await hubs(db))
        _ = try await asking.value
        XCTAssertEqual(guest.resumed, [sent])
        XCTAssertEqual(guest.inputs.last, "second")
        XCTAssertNil(shelf.head())
        let ledger = await bridge.current
        XCTAssertEqual(ledger.session, sent)
        XCTAssertNil(ledger.previous, "it has answered")
        let next = await bridge.hear("third", nonce: "n3", context: nil, model: .sonnet)
        XCTAssertTrue(next, "words still wait")
    }

    func testANoneThatCameLeavesTheGuestsOwn() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), .reply("two"))
        _ = try await runner.run("first", model: .sonnet)
        try await write(db, .person, "asked at the Mac", device: "mac")
        try await write(db, .assistant, "answered at the Mac", device: "mac")
        await bridge.expectMove()
        try await eventually("the fetch begun") { wire.isFetching }
        wire.answer(nil)
        // The hold ends with the fetch, whatever became of the take it was asked for.
        try await eventually("words given ahead again") { await bridge.hear("second", nonce: "n2", context: nil, model: .sonnet) }
        _ = try await runner.run("second", model: .sonnet, nonce: "n2")
        XCTAssertEqual(guest.resumed, [])
        XCTAssertTrue(guest.inputs.last?.contains("second") == true)
    }

    /// An agent at work here would end with its process: the guest's own is gone on with.
    func testNoneIsTakenUpOverAnAgentAtWork() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), .reply("two"))
        _ = try await runner.run("first", model: .sonnet)
        guest.agentAtWork = true
        try await write(db, .person, "asked at the Mac", device: "mac")
        try await write(db, .assistant, "answered at the Mac", device: "mac")
        await bridge.expectMove()
        try await eventually("the fetch begun") { wire.isFetching }
        wire.answer(try await hubs(db))
        _ = try await runner.run("second", model: .sonnet)
        XCTAssertEqual(guest.resumed, [])
        XCTAssertTrue(guest.inputs.last?.contains("answered at the Mac") == true)
        XCTAssertNil(shelf.head())
    }

    /// Claude Code would not resume it: the guest's own is gone on with, told what it has not seen.
    func testOneThatCannotBeGoneOnWithIsGoneBackFrom() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), .reply("two"))
        guest.refusing = sent
        _ = try await runner.run("first", model: .sonnet)
        try await write(db, .person, "asked at the Mac", device: "mac")
        try await write(db, .assistant, "answered at the Mac", device: "mac")
        try shelf.keep(try await hubs(db))
        await bridge.expectMove()
        try await eventually("the fetch begun") { wire.isFetching }
        wire.answer(nil)
        _ = try await runner.run("second", model: .sonnet)
        XCTAssertEqual(guest.resumed, [sent, own])
        XCTAssertTrue(guest.inputs.last?.contains("answered at the Mac") == true)
        XCTAssertNil(folder.transcript(of: sent))
        let ledger = await bridge.current
        XCTAssertEqual(ledger.session, own)
    }

    /// After each reply that lands, with the key out; and with the keys unread, nothing.
    func testTheGuestsOwnIsSentAheadWithNoKeyInIt() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, _, _) = try await launch(db, wire, .reply("it is hunter2-hunter2"))
        _ = try await runner.run("first", model: .sonnet)
        try await eventually("one sent") { wire.given.count == 1 }
        let move = try XCTUnwrap(wire.given.first), text = String(decoding: move.transcript, as: UTF8.self)
        XCTAssertEqual(move.head.session, own)
        XCTAssertEqual(move.head.seen, ["phone": [1...2]])
        XCTAssertTrue(text.contains("it is [redacted]"), text)
    }

    func testNothingIsSentWhileTheKeysCannotBeRead() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, _, _) = try await launch(db, wire, secrets: nil, .reply("one"))
        _ = try await runner.run("first", model: .sonnet)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(wire.given.count, 0)
    }

    /// One that comes after the sign-out, or came before it, is nobody's.
    func testASignOutWhileOneIsOnItsWayKeepsNone() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire(), login = LoginLife()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"))
        _ = try await runner.run("first", model: .sonnet)
        let move = try await hubs(db)
        login.onEnd(awaiting: { await bridge.forget() })
        await bridge.expectMove()
        await SigningOut.midFlight(login, reached: { wire.isFetching }) { wire.answer(move) }
        try await Task.sleep(for: .milliseconds(100))
        await bridge.prepare([], context: [])
        XCTAssertNil(shelf.head())
        XCTAssertEqual(guest.resumed, [])
        try shelf.keep(move)
        await bridge.forget()
        XCTAssertNil(shelf.head())
    }
}
