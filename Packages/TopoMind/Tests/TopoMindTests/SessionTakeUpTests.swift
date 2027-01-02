import Foundation
import Testing
import TopoCore
import TopoTurn
@testable import TopoMind

/// The hub's mind going on with the conversation a phone sent, and handing its own over.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SessionTakeUpTests {
    private let sent = "9ba36734-9623-4565-831e-f4248e38847e"

    private func brain(_ rig: Rig, secrets: [String]? = [], silence: Duration = .seconds(20)) -> (NativeBrain, SessionShelf) {
        let shelf = SessionShelf(folder: rig.root.appending(path: "moved", directoryHint: .isDirectory))
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config, claude: rig.claude,
                                                      environment: rig.environment, startBound: .seconds(20), silenceBound: silence)
        configuration.shelf = shelf
        configuration.secrets = { secrets }
        return (NativeBrain(configuration), shelf)
    }

    private func move(seen: ClosedRange<Int64>, session: String? = nil) -> SessionMove {
        let sent = session ?? self.sent
        return SessionMove(session: sent, at: "/home/topo/.claude/projects/-home-topo/\(sent)", seen: ["phone": [seen]],
                    transcript: Data(#"{"uuid":"u0","text":"/home/topo/.claude/projects/-home-topo/\#(sent)/tool-results/a.txt"}"#.utf8) + Data("\n".utf8),
                    results: [("a.txt", Data("a".utf8))])
    }

    private func resumed(_ rig: Rig) -> [String?] {
        rig.launches.map { args in args.firstIndex(of: "--resume").map { args[$0 + 1] } }
    }

    private func folder(_ rig: Rig) -> SessionFolder {
        SessionFolder(root: rig.config, workingDirectory: rig.work.resolvingSymlinksInPath().path(percentEncoded: false))
    }

    /// The transcripts where Claude Code keeps its own, which the fake writes none of.
    private func placed(_ rig: Rig) -> [String] {
        let projects = rig.config.appending(path: "projects")
        let each = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return each.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
            .filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) }
    }

    private func ledger(_ rig: Rig) throws -> MindLedger { try MindLedger.load(rig.config.appending(path: "mind.json")) }

    /// The Mac's own conversation with one turn answered and in the log, and one sent that was told more.
    private func standing(_ rig: Rig, silence: Duration = .seconds(20), sharing: Bool = false) async throws
        -> (brain: NativeBrain, shelf: SessionShelf, own: String, context: [Turn]) {
        let (brain, shelf) = brain(rig, silence: silence)
        let first = turn("phone", 1, .person, "first")
        _ = try await brain.answer(request(first))
        await brain.landed(turn("mac", 1, .assistant, "echo: first"), nonce: TurnRunner.replyNonce(for: [first.ref]))
        let own = try #require(try ledger(rig).session)
        try shelf.keep(move(seen: 1...2, session: sharing ? own : nil))
        return (brain, shelf, own, [first, turn("phone", 2, .assistant, "second")])
    }

    /// The process of the Mac's own is ended, the one sent is resumed, and it is told only what it was not.
    @Test func aConversationToldMoreIsGoneOnWith() async throws {
        let rig = try Rig()
        let (brain, shelf) = brain(rig)
        let first = turn("phone", 1, .person, "first")
        _ = try await brain.answer(request(first))
        let (two, three, asked) = (turn("phone", 2, .assistant, "second"), turn("phone", 3, .person, "third"), turn("phone", 4, .person, "now"))
        try shelf.keep(move(seen: 1...2))
        // The first reply has to be settled first: until then the Mac's own is kept.
        await brain.prepare([asked], context: [first, two, three])
        #expect(shelf.head() != nil)
        await brain.landed(turn("mac", 1, .assistant, "echo: first"), nonce: TurnRunner.replyNonce(for: [first.ref]))
        await brain.prepare([asked], context: [first, two, three])
        #expect(shelf.head() == nil)
        let reply = try await brain.answer(request(asked, context: [first, two, three]))
        let ledger = try ledger(rig), now = try #require(ledger.session)
        #expect(now != sent && placed(rig) == [now])
        #expect(resumed(rig) == [nil, now])
        #expect(rig.inputs.last?.contains("third") == true && rig.inputs.last?.contains("second") == false)
        let text = String(decoding: try #require(folder(rig).transcript(of: now)), as: UTF8.self)
        #expect(!text.contains("/home/topo/") && !text.contains(sent) && text.contains("\(now)/tool-results/a.txt"))
        // The save that says it answered leaves nothing to go back to: a hub started again owing the
        // reply counts it to the conversation that gave it.
        #expect(ledger.previous == nil && ledger.pending?.state == .answered)
        let (next, _) = self.brain(rig)
        await next.landed(turn("mac", 2, .assistant, reply.text), nonce: TurnRunner.replyNonce(for: [asked.ref]))
        let after = try self.ledger(rig)
        #expect(after.session == now && after.seen.contains(TurnRef(device: DeviceID("mac"), sequence: 2)))
        await brain.shutdown()
    }

    @Test func aConversationToldNoMoreIsLetGo() async throws {
        let rig = try Rig()
        let (brain, shelf) = brain(rig)
        let first = turn("phone", 1, .person, "first"), asked = turn("phone", 2, .person, "now")
        _ = try await brain.answer(request(first))
        await brain.landed(turn("mac", 1, .assistant, "echo: first"), nonce: TurnRunner.replyNonce(for: [first.ref]))
        try shelf.keep(move(seen: 1...1))
        await brain.prepare([asked], context: [first])
        _ = try await brain.answer(request(asked, context: [first]))
        #expect(shelf.head() == nil)
        #expect(resumed(rig) == [nil])
        await brain.shutdown()
    }

    /// Any end of its first turn but an answer leaves it for the Mac's own, one with its id too.
    /// Mutants: the ledger left on the one sent; what was seen not put back; an exit or a silence not
    /// counted; the Mac's own file touched.
    @Test(arguments: ["refuse", "fail", "die", "hang"], [false, true])
    func oneThatCannotBeGoneOnWithIsGoneBackFrom(how: String, sharing: Bool) async throws {
        let rig = try Rig(["FAKE_MOVED": how])
        let (brain, _, own, context) = try await standing(rig, silence: how == "hang" ? .seconds(2) : .seconds(20), sharing: sharing)
        let seen = try ledger(rig).seen
        let asked = turn("phone", 3, .person, "now")
        await brain.prepare([asked], context: context)
        let moved = try #require(try ledger(rig).session)
        #expect(moved != own)
        if how == "refuse" {
            _ = try await brain.answer(request(asked, context: context))
        } else {
            await #expect(throws: NativeBrainError.self) { try await brain.answer(request(asked, context: context)) }
            let back = try ledger(rig)
            #expect(back.session == own && back.seen == seen && back.previous == nil && back.placed == nil)
            _ = try await brain.answer(request(turn("phone", 4, .person, "again"), context: context + [asked]))
            #expect(rig.inputs.last?.contains("now") == true)
        }
        #expect(resumed(rig) == [nil, moved, own])
        #expect(rig.inputs.last?.contains("second") == true)
        #expect(placed(rig) == [])
        await brain.shutdown()
    }

    /// A login that failed or a cancel says nothing of the conversation: it is kept.
    @Test(arguments: ["signedout", "hang"]) func aCancelOrAFailedLoginIsNoEndOfIt(how: String) async throws {
        let rig = try Rig(["FAKE_MOVED": how])
        let (brain, _, own, context) = try await standing(rig)
        let asked = turn("phone", 3, .person, "now")
        await brain.prepare([asked], context: context)
        let moved = try #require(try ledger(rig).session), given = rig.inputs.count
        let asking = Task { try await brain.answer(request(asked, context: context)) }
        if how == "hang" {
            for _ in 0..<500 where rig.inputs.count == given { try await Task.sleep(for: .milliseconds(10)) }
            asking.cancel()
        }
        await #expect(throws: (any Error).self) { try await asking.value }
        let after = try ledger(rig)
        #expect(after.session == moved && after.previous?.session == own && placed(rig) == [moved])
        await brain.forget()
        #expect(placed(rig) == [])
    }

    /// The hub killed while it was answering its first turn.
    @Test func aHubStartedAgainInItsFirstTurnGoesBack() async throws {
        let rig = try Rig()
        let (brain, _, own, context) = try await standing(rig)
        let asked = turn("phone", 3, .person, "now")
        await brain.prepare([asked], context: context)
        await brain.shutdown()
        var left = try ledger(rig)
        left.pending = .init(input: "i", nonce: "n", parents: [], answering: [asked.ref], covers: MindCoverage(context.map(\.ref) + [asked.ref]),
                             session: left.session, sentAt: Date(), state: .received)
        try left.save(rig.config.appending(path: "mind.json"))
        let (next, _) = self.brain(rig)
        _ = try await next.answer(request(turn("phone", 4, .person, "again"), context: context + [asked]))
        #expect(resumed(rig).last == own)
        #expect(rig.inputs.last?.contains("second") == true && rig.inputs.last?.contains("now") == true)
        #expect(placed(rig) == [])
        await next.shutdown()
    }

    /// The ledger that cannot be written keeps the Mac's own, and nothing is left placed.
    @Test func aTakeUpThatCannotBeRecordedChangesNothing() async throws {
        let rig = try Rig()
        let (brain, _, own, context) = try await standing(rig)
        let file = rig.config.appending(path: "mind.json"), before = try ledger(rig)
        // A folder with something in it where the ledger is: no write replaces it.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appending(path: "x"), withIntermediateDirectories: true)
        let asked = turn("phone", 3, .person, "now")
        await brain.prepare([asked], context: context)
        #expect(placed(rig) == [])
        try FileManager.default.removeItem(at: file)
        _ = try await brain.answer(request(asked, context: context))
        let after = try ledger(rig)
        #expect(after.session == own && after.session == before.session && after.previous == nil)
        #expect(Set(resumed(rig).compactMap { $0 }).isSubset(of: [own]))
        await brain.shutdown()
    }

    /// A newer one that comes before the first has answered takes its place, and the Mac's own is
    /// still what is gone back to.
    @Test func aSecondTakenUpBeforeTheFirstAnsweredStillGoesBackToTheMacsOwn() async throws {
        let rig = try Rig(["FAKE_MOVED": "refuse"])
        let (brain, shelf, own, context) = try await standing(rig)
        let third = turn("phone", 3, .person, "third"), asked = turn("phone", 4, .person, "now")
        await brain.prepare([asked], context: context)
        let first = try #require(try ledger(rig).session)
        try shelf.keep(move(seen: 1...3))
        await brain.prepare([asked], context: context + [third])
        let second = try #require(try ledger(rig).session)
        #expect(second != first && placed(rig) == [second])
        #expect(try ledger(rig).previous?.session == own)
        _ = try await brain.answer(request(asked, context: context + [third]))
        #expect(resumed(rig).last == own && placed(rig) == [])
        await brain.shutdown()
    }

    @Test func itsOwnIsHandedOverWithTheKeysOutAndNotWhileAReplyIsOwed() async throws {
        let rig = try Rig()
        let (brain, _) = brain(rig, secrets: ["hunter2-hunter2"])
        #expect(await brain.handOver() == nil)
        let first = turn("phone", 1, .person, "first")
        _ = try await brain.answer(request(first))
        let own = try #require(try ledger(rig).session ?? ledger(rig).pending?.session)
        let file = URL(filePath: folder(rig).at(own) + ".jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((#"{"said":"hunter2-hunter2"}"# + "\n").utf8).write(to: file)
        // Its file is there, and the reply is not in the log yet.
        #expect(await brain.handOver() == nil)
        await brain.landed(turn("mac", 1, .assistant, "echo: first"), nonce: TurnRunner.replyNonce(for: [first.ref]))
        // Nor while a later one is owed, which the ledger's session alone would not say.
        let second = turn("phone", 2, .person, "two")
        let reply = try await brain.answer(request(second, context: [first]))
        #expect(await brain.handOver() == nil)
        await brain.landed(turn("mac", 2, .assistant, reply.text), nonce: TurnRunner.replyNonce(for: [second.ref]))
        let move = try #require(await brain.handOver())
        #expect(move.head.session == own && move.head.seen == ["phone": [1...2], "mac": [1...2]])
        #expect(String(decoding: move.transcript, as: UTF8.self) == #"{"said":"[redacted]"}"# + "\n")
        await brain.shutdown()
        // With the keys unread nothing is handed over.
        let (blind, _) = self.brain(rig, secrets: nil)
        #expect(await blind.handOver() == nil)
    }

    /// An agent at work would end with the process: the Mac's own is gone on with, in that process.
    @Test func noneIsTakenUpOverAnAgentAtWork() async throws {
        let rig = try Rig()
        let (brain, shelf) = brain(rig)
        let first = turn("phone", 1, .person, "AGENT"), two = turn("phone", 2, .assistant, "second"), asked = turn("phone", 3, .person, "now")
        let reply = try await brain.answer(request(first))
        await brain.landed(turn("mac", 1, .assistant, reply.text), nonce: TurnRunner.replyNonce(for: [first.ref]))
        #expect(await brain.isAtWork())
        try shelf.keep(move(seen: 1...2))
        await brain.prepare([asked], context: [first, two])
        #expect(shelf.head() == nil)
        #expect(placed(rig) == [])
        _ = try await brain.answer(request(asked, context: [first, two]))
        #expect(resumed(rig) == [nil])
        #expect(rig.inputs.last?.contains("second") == true)
        await brain.shutdown()
    }

    /// What an agent reported between turns, with no pass to read it, is the ledger's before the
    /// conversation that has it goes. Mutant: the lines waiting left unread.
    @Test func aReportBetweenTurnsIsHeardBeforeItsConversationIsHandedOver() async throws {
        let rig = try Rig()
        let (brain, _) = brain(rig)
        let first = turn("phone", 1, .person, "AGENT")
        let reply = try await brain.answer(request(first))
        await brain.landed(turn("mac", 1, .assistant, reply.text), nonce: TurnRunner.replyNonce(for: [first.ref]))
        try Data().write(to: rig.log.appending(path: "agent-done"))
        #expect(await eventually {
            _ = await brain.handOver()
            return (try? self.ledger(rig).unasked?.first?.text) == "Your tracker is ready."
        })
        await brain.shutdown()
    }

    @Test func aForgottenMindKeepsNoneThatWasSent() async throws {
        let rig = try Rig()
        let (brain, shelf) = brain(rig)
        try shelf.keep(move(seen: 1...2))
        await brain.forget()
        #expect(shelf.head() == nil)
    }
}
