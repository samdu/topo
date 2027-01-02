import Foundation
import Testing
import TopoCore
import TopoTurn
@testable import TopoMind

/// The hub's mind going on with the conversation a phone sent, and handing its own over.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SessionTakeUpTests {
    private let sent = "9ba36734-9623-4565-831e-f4248e38847e"

    private func brain(_ rig: Rig, secrets: [String]? = []) -> (NativeBrain, SessionShelf) {
        let shelf = SessionShelf(folder: rig.root.appending(path: "moved", directoryHint: .isDirectory))
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config, claude: rig.claude,
                                                      environment: rig.environment, startBound: .seconds(20))
        configuration.shelf = shelf
        configuration.secrets = { secrets }
        return (NativeBrain(configuration), shelf)
    }

    private func move(seen: ClosedRange<Int64>) -> SessionMove {
        SessionMove(session: sent, at: "/home/topo/.claude/projects/-home-topo/\(sent)", seen: ["phone": [seen]],
                    transcript: Data(#"{"uuid":"u0","text":"/home/topo/.claude/projects/-home-topo/\#(sent)/tool-results/a.txt"}"#.utf8) + Data("\n".utf8),
                    results: [("a.txt", Data("a".utf8))])
    }

    private func resumed(_ rig: Rig) -> [String?] {
        rig.launches.map { args in args.firstIndex(of: "--resume").map { args[$0 + 1] } }
    }

    private func placed(_ rig: Rig) -> String? {
        let projects = rig.config.appending(path: "projects")
        return (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil))?.first
            .flatMap { try? String(contentsOf: $0.appending(path: "\(sent).jsonl"), encoding: .utf8) }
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
        #expect(resumed(rig) == [nil, sent])
        #expect(rig.inputs.last?.contains("third") == true && rig.inputs.last?.contains("second") == false)
        let text = try #require(placed(rig))
        #expect(!text.contains("/home/topo/") && text.contains("\(sent)/tool-results/a.txt"))
        // Once it has answered there is nothing to go back to.
        let file = rig.config.appending(path: "mind.json")
        #expect(try MindLedger.load(file).previous != nil)
        await brain.landed(turn("mac", 2, .assistant, reply.text), nonce: TurnRunner.replyNonce(for: [asked.ref]))
        let ledger = try MindLedger.load(file)
        #expect(ledger.previous == nil && ledger.session == sent)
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
        _ = try await brain.answer(request(asked, context: [first, two]))
        #expect(resumed(rig) == [nil])
        #expect(rig.inputs.last?.contains("second") == true)
        await brain.shutdown()
    }

    /// Mutants: the ledger left on the one sent; what was seen not put back.
    @Test(arguments: [true, false]) func oneThatCannotBeGoneOnWithIsGoneBackFrom(refusedAtStart: Bool) async throws {
        let rig = try Rig([refusedAtStart ? "FAKE_REFUSE" : "FAKE_FAIL": sent])
        let (brain, shelf) = brain(rig)
        let first = turn("phone", 1, .person, "first"), two = turn("phone", 2, .assistant, "second")
        _ = try await brain.answer(request(first))
        await brain.landed(turn("mac", 1, .assistant, "echo: first"), nonce: TurnRunner.replyNonce(for: [first.ref]))
        let own = try #require(try MindLedger.load(rig.config.appending(path: "mind.json")).session)
        try shelf.keep(move(seen: 1...2))
        let asked = turn("phone", 3, .person, "now")
        await brain.prepare([asked], context: [first, two])
        if refusedAtStart {
            _ = try await brain.answer(request(asked, context: [first, two]))
            #expect(resumed(rig) == [nil, sent, own])
        } else {
            await #expect(throws: NativeBrainError.self) { try await brain.answer(request(asked, context: [first, two])) }
            let next = turn("phone", 4, .person, "again")
            _ = try await brain.answer(request(next, context: [first, two, asked]))
            #expect(resumed(rig) == [nil, sent, own])
            #expect(rig.inputs.last?.contains("now") == true)
        }
        #expect(rig.inputs.last?.contains("second") == true)
        #expect(placed(rig) == nil)
        await brain.shutdown()
    }

    @Test func itsOwnIsHandedOverWithTheKeysOutAndNotWhileAReplyIsOwed() async throws {
        let rig = try Rig()
        let (brain, _) = brain(rig, secrets: ["hunter2-hunter2"])
        #expect(await brain.handOver() == nil)
        let first = turn("phone", 1, .person, "first")
        _ = try await brain.answer(request(first))
        #expect(await brain.handOver() == nil)
        await brain.landed(turn("mac", 1, .assistant, "echo: first"), nonce: TurnRunner.replyNonce(for: [first.ref]))
        let own = try #require(try MindLedger.load(rig.config.appending(path: "mind.json")).session)
        let folder = SessionFolder(root: rig.config, workingDirectory: rig.work.resolvingSymlinksInPath().path(percentEncoded: false))
        try folder.place(SessionMove(session: own, at: folder.at(own), seen: [:], transcript: Data(#"{"said":"hunter2-hunter2"}"#.utf8) + Data("\n".utf8), results: []))
        let move = try #require(await brain.handOver())
        #expect(move.head.session == own && move.head.seen == ["phone": [1...1], "mac": [1...1]])
        #expect(String(decoding: move.transcript, as: UTF8.self) == #"{"said":"[redacted]"}"# + "\n")
        await brain.shutdown()
        // With the keys unread nothing is handed over.
        let (blind, _) = self.brain(rig, secrets: nil)
        #expect(await blind.handOver() == nil)
    }

    @Test func aForgottenMindKeepsNoneThatWasSent() async throws {
        let rig = try Rig()
        let (brain, shelf) = brain(rig)
        try shelf.keep(move(seen: 1...2))
        await brain.forget()
        #expect(shelf.head() == nil)
    }
}
