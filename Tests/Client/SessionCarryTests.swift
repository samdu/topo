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

    private func launch(_ database: any RecordDatabase, _ wire: Wire, on session: String? = nil, secrets: [String]? = ["hunter2-hunter2"],
                        _ script: ScriptedGuest.Answer...) async throws -> (TurnRunner, GuestBridge, ScriptedGuest) {
        let guest = ScriptedGuest(home: home, script: script, session: session ?? own)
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
    private func hubs(_ database: any RecordDatabase, session: String? = nil) async throws -> SessionMove {
        let sent = session ?? self.sent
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
        XCTAssertEqual(guest.inputs.last, "second")
        XCTAssertNil(shelf.head())
        let ledger = await bridge.current
        XCTAssertEqual(guest.resumed, [ledger.session])
        XCTAssertFalse([own, sent].contains(ledger.session))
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

    /// Two turns in the log that the guest's own was not told, and a conversation waiting that was.
    private func waiting(_ db: any RecordDatabase, _ runner: TurnRunner, _ bridge: GuestBridge, _ wire: Wire, sharing: Bool = false) async throws {
        _ = try await runner.run("first", model: .sonnet)
        try await write(db, .person, "asked at the Mac", device: "mac")
        try await write(db, .assistant, "answered at the Mac", device: "mac")
        try shelf.keep(try await hubs(db, session: sharing ? own : nil))
        await bridge.expectMove()
        try await eventually("the fetch begun") { wire.isFetching }
        wire.answer(nil)
    }

    private var transcripts: Set<String> {
        let folder = home.appending(path: ".claude/projects/-home-topo")
        return Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jsonl") })
    }

    /// Claude Code would not resume it, and ended before it read the words: the guest's own answers
    /// them in the same turn, told what it has not seen. Its id may be the guest's own one's too.
    func testOneThatCannotBeResumedIsGoneBackFromInTheSameTurn() async throws {
        for sharing in [false, true] {
            try tearDownWithError(); try setUpWithError()
            let db = InMemoryRecordDatabase(), wire = Wire()
            let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), .reply("two"))
            guest.refusesOthers = true
            try await waiting(db, runner, bridge, wire, sharing: sharing)
            _ = try await runner.run("second", model: .sonnet)
            XCTAssertEqual(guest.resumed.count, 2)
            XCTAssertEqual(guest.resumed.last, own)
            XCTAssertNotEqual(guest.resumed.first, own)
            XCTAssertTrue(guest.inputs.last?.contains("answered at the Mac") == true)
            let ledger = await bridge.current
            XCTAssertEqual(ledger.session, own)
            XCTAssertNil(ledger.previous)
            XCTAssertEqual(transcripts, ["\(own).jsonl"])
        }
    }

    /// It took the words and gave no answer: an error, or its process ended. They are not asked again
    /// by themselves, and the next go to the guest's own, which is told them.
    func testOneThatDoesNotAnswerIsGoneBackFrom() async throws {
        for end in [ScriptedGuest.Answer.errorResult("no"), .cutOff] {
            try tearDownWithError(); try setUpWithError()
            let db = InMemoryRecordDatabase(), wire = Wire()
            let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), end, .reply("three"))
            try await waiting(db, runner, bridge, wire)
            do { _ = try await runner.run("second", model: .sonnet); XCTFail("answered") } catch {}
            let ledger = await bridge.current
            XCTAssertEqual(ledger.session, own)
            XCTAssertNil(ledger.previous)
            XCTAssertEqual(guest.resumed.last, own)
            _ = try await runner.run("third", model: .sonnet)
            for words in ["answered at the Mac", "second", "third"] {
                XCTAssertTrue(guest.inputs.last?.contains(words) == true, "\(words) not told after \(end)")
            }
            XCTAssertEqual(transcripts, ["\(own).jsonl"])
        }
    }

    /// The app ended between the ledger's save and the guest's, or in the first turn of the one that came.
    func testALaunchThatFindsItUnansweredGoesBack() async throws {
        for inTurn in [false, true] {
            try tearDownWithError(); try setUpWithError()
            let db = InMemoryRecordDatabase(), wire = Wire()
            let (runner, bridge, _) = try await launch(db, wire, .reply("one"))
            try await waiting(db, runner, bridge, wire)
            await bridge.prepare([], context: try await TurnLog(database: db).read().ordered)
            var left = try GuestLedger.load(ledgerFile)
            let moved = try XCTUnwrap(left.session)
            XCTAssertNotNil(left.previous)
            if inTurn {
                left.pending = .init(input: "i", nonce: "n", parents: [], answering: [], covers: left.seen, session: moved, sentAt: Date(), state: .received)
                try left.save(ledgerFile)
            }
            let (again, next, guest) = try await launch(db, wire, on: inTurn ? moved : own, .reply("two"))
            _ = try await again.run("second", model: .sonnet)
            XCTAssertEqual(guest.resumed, [own])
            XCTAssertTrue(guest.inputs.last?.contains("answered at the Mac") == true)
            let ledger = await next.current
            XCTAssertEqual(ledger.session, own)
            XCTAssertEqual(transcripts, ["\(own).jsonl"])
        }
    }

    /// The ledger that cannot be written keeps the guest on its own, and nothing is left placed.
    func testATakeUpThatCannotBeRecordedChangesNothing() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"), .reply("two"))
        try await waiting(db, runner, bridge, wire)
        let kept = try Data(contentsOf: ledgerFile)
        // A folder with something in it where the ledger is: no write replaces it.
        try FileManager.default.removeItem(at: ledgerFile)
        try FileManager.default.createDirectory(at: ledgerFile.appending(path: "x"), withIntermediateDirectories: true)
        await bridge.prepare([], context: try await TurnLog(database: db).read().ordered)
        XCTAssertEqual(guest.resumed, [])
        try FileManager.default.removeItem(at: ledgerFile)
        try kept.write(to: ledgerFile)
        _ = try await runner.run("second", model: .sonnet)
        let ledger = await bridge.current
        XCTAssertEqual(ledger.session, own)
        XCTAssertNil(ledger.previous)
    }

    /// A sign-out while the guest is being put on it leaves the guest none of the last login's.
    func testASignOutWhileItIsTakenUpLeavesNone() async throws {
        let db = InMemoryRecordDatabase(), wire = Wire(), login = LoginLife()
        let (runner, bridge, guest) = try await launch(db, wire, .reply("one"))
        login.onEnd(awaiting: { await bridge.forget() })
        try await waiting(db, runner, bridge, wire)
        let context = try await TurnLog(database: db).read().ordered
        guest.holdResume()
        let taking = Task { await bridge.prepare([], context: context) }
        try await eventually("the guest being put on it") { guest.resumeHeld }
        await SigningOut.midFlight(login, reached: { guest.resumeHeld }) { guest.releaseResume() }
        await taking.value
        let session = await guest.sessionID(), ledger = await bridge.current
        XCTAssertNil(session)
        XCTAssertEqual(ledger, GuestLedger())
        XCTAssertNil(shelf.head())
        XCTAssertEqual(transcripts, ["\(own).jsonl"])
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
