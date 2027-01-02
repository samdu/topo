import Foundation
import Testing
@testable import TopoCore

/// A conversation's own file, from one device's folder to another's.
@Suite struct SessionMoveTests {
    private let session = "9ba36734-9623-4565-831e-f4248e38847e"
    private let key = "ghp_abcdefghij0123456789ABCDefgh"

    private func scratch(_ body: (URL) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "topo-move-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try await body(url)
    }

    private func phone(_ root: URL) -> SessionFolder {
        SessionFolder(root: root.appending(path: "phone", directoryHint: .isDirectory), within: [".claude"], told: "/home/topo/.claude", workingDirectory: "/home/topo")
    }

    private func line(_ id: Int, _ text: String) -> String {
        #"{"uuid":"u\#(id)","parentUuid":\#(id == 0 ? "null" : "\"u\(id - 1)\""),"type":"user","message":{"role":"user","content":"\#(text)"}}"# + "\n"
    }

    private func write(_ text: String, _ name: String, in root: URL) throws {
        let file = root.appending(path: "phone/.claude/projects/-home-topo/\(name)")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func pack(_ packer: SessionPacker, _ from: SessionFolder, secrets: [String] = ["hunter2-hunter2"]) async throws -> SessionMove {
        let transcript = try #require(from.transcript(of: session))
        let move = await packer.pack(session: session, at: from.at(session), seen: ["phone": [1...4]], transcript: transcript,
                                     results: from.results(of: session), secrets: secrets)
        return try #require(move)
    }

    /// Every line is there with its ids, no key is, and the file it names is named as it is where it came to.
    @Test func aConversationIsPutWhereTheOtherDeviceFindsItWithNoKeyInIt() async throws {
        try await scratch { root in
            let from = phone(root), to = SessionFolder(root: root.appending(path: "Topo Hub/claude", directoryHint: .isDirectory), workingDirectory: "/Users/me/Topo Hub/home")
            try write(line(0, "a \(key)") + line(1, "saved to \(from.at(session))/tool-results/toolu_1.txt") + line(2, "pw hunter2-hunter2"), "\(session).jsonl", in: root)
            try write("out \(key) hunter2-hunter2", "\(session)/tool-results/toolu_1.txt", in: root)
            let move = try await pack(SessionPacker(), from)
            let placed = try to.place(move)
            let text = String(decoding: try #require(to.transcript(of: placed)), as: UTF8.self)
            let entries = try text.split(separator: "\n").map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
            #expect(entries.map { $0["uuid"] as? String } == ["u0", "u1", "u2"])
            #expect(entries.map { $0["parentUuid"] as? String } == [nil, "u0", "u1"])
            #expect(!text.contains(key) && !text.contains("hunter2") && !text.contains("/home/topo/"))
            let path = root.path(percentEncoded: false) + "/Topo Hub/claude/projects/-Users-me-Topo-Hub-home/\(placed)/tool-results/toolu_1.txt"
            #expect(text.contains(path.replacingOccurrences(of: "//", with: "/")))
            #expect(to.results(of: placed).map { String(decoding: $0.data, as: UTF8.self) } == ["out ghp_[redacted] [redacted]"])
        }
    }

    /// Cleaned as it grows, it is byte for byte what it is cleaned at once: what a hub holds is then how the next begins.
    @Test func whatWasCleanedBeforeIsHowTheNextBegins() async throws {
        try await scratch { root in
            let from = phone(root), packer = SessionPacker()
            try write(line(0, "one") + #"{"uuid":"half"#, "\(session).jsonl", in: root)
            let first = try await pack(packer, from)
            #expect(first.transcript == Data((#"{"message":{"content":"one","role":"user"},"parentUuid":null,"type":"user","uuid":"u0"}"# + "\n").utf8))
            try write(line(0, "one") + line(1, "two \(key)"), "\(session).jsonl", in: root)
            let second = try await pack(packer, from), whole = try await pack(SessionPacker(), from)
            #expect(second == whole)
            let held = SessionHeld(bytes: first.transcript.count, digest: first.head.transcript.digest)
            #expect(held.start(in: second) == first.transcript.count)
            try write(line(0, "other") + line(1, "two"), "\(session).jsonl", in: root)
            #expect(held.start(in: try await pack(packer, from)) == 0)
        }
    }

    @Test func aValueLearnedLaterIsHiddenInWhatWasCleanedBefore() async throws {
        try await scratch { root in
            let from = phone(root), packer = SessionPacker()
            try write(line(0, "the word is marmalade"), "\(session).jsonl", in: root)
            #expect(String(decoding: try await pack(packer, from).transcript, as: UTF8.self).contains("marmalade"))
            #expect(!String(decoding: try await pack(packer, from, secrets: ["marmalade"]).transcript, as: UTF8.self).contains("marmalade"))
        }
    }

    /// The file Claude Code put a secret's answer in is not sent, and one that is no text stays.
    @Test func aResultThatCannotBeLookedThroughOrIsASecretsAnswerIsNotSent() async throws {
        try await scratch { root in
            let from = phone(root)
            let call = #"{"uuid":"u0","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"topo secret get op://V/A/F"}}]}}"# + "\n"
            let answer = #"{"uuid":"u1","type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"saved to \#(from.at(session))/tool-results/bsecret1.txt"}]}}"# + "\n"
            try write(call + answer, "\(session).jsonl", in: root)
            try write("the long answer", "\(session)/tool-results/bsecret1.txt", in: root)
            try Data([0xff, 0xfe, 0x00]).write(to: root.appending(path: "phone/.claude/projects/-home-topo/\(session)/tool-results/picture.bin"))
            let move = try await pack(SessionPacker(), from)
            #expect(move.head.results.map(\.name) == ["bsecret1.txt"])
            #expect(move.results == [Data("[left out: a secret]".utf8)])
        }
    }

    /// The one it grew from is here under the id it came with: it is left as it is, and goes on under another.
    @Test func itIsPlacedUnderAnIdOfItsOwnAndNothingHereChanges() async throws {
        try await scratch { root in
            let to = phone(root)
            try write("own\n", "\(session).jsonl", in: root)
            try write("own result", "\(session)/tool-results/a.txt", in: root)
            let line = #"{"sessionId":"\#(session)","said":"/x/\#(session)/tool-results/a.txt"}"# + "\n"
            let move = SessionMove(session: session, at: "/x/\(session)", seen: [:], transcript: Data(line.utf8), results: [("a.txt", Data("sent".utf8))])
            let placed = try to.place(move), again = try to.place(move)
            #expect(placed != session && again != placed && SessionMove.isSession(placed))
            let text = String(decoding: try #require(to.transcript(of: placed)), as: UTF8.self)
            #expect(text == #"{"sessionId":"\#(placed)","said":"\#(to.at(placed))/tool-results/a.txt"}"# + "\n")
            #expect(to.results(of: placed).map(\.data) == [Data("sent".utf8)])
            #expect(to.transcript(of: session) == Data("own\n".utf8))
            #expect(to.results(of: session).map(\.data) == [Data("own result".utf8)])
            to.remove(placed)
            let left = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "phone/.claude/projects/-home-topo").path)
            #expect(Set(left) == [session, "\(session).jsonl", again, "\(again).jsonl"])
        }
    }

    /// Answered before the device kept what it answers, or let go since: no list has it, and the
    /// transcript says it. Mutants: nothing learned; what came before the answer not cleaned again.
    @Test(arguments: [false, true]) func aValueTheTranscriptItselfWasAnsweredIsHiddenWhereverElseItIs(grown: Bool) async throws {
        try await scratch { root in
            let from = phone(root), packer = SessionPacker(), secret = "correct-horse-battery"
            func call(_ id: Int, _ tool: String, _ command: String) -> String {
                #"{"uuid":"u\#(id)","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(tool)","name":"Bash","input":{"command":"\#(command)"}}]}}"# + "\n"
            }
            func answer(_ id: Int, _ tool: String, _ text: String) -> String {
                #"{"uuid":"u\#(id)","type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(tool)","content":"\#(text)"}]},"toolUseResult":{"stdout":"\#(text)"}}"# + "\n"
            }
            let before = line(0, "was it \(secret)?") + call(1, "t0", "topo secret list") + answer(2, "t0", "Dentist\\nHousehold")
            let after = call(3, "t1", "topo secret get op://V/A/F") + answer(4, "t1", secret) + call(5, "t2", "curl -u me:\(secret) x") + answer(6, "t2", "Household ok")
            try write("log \(secret)", "\(session)/tool-results/out.txt", in: root)
            if grown {
                try write(before, "\(session).jsonl", in: root)
                _ = try await pack(packer, from, secrets: [])
            }
            try write(before + after, "\(session).jsonl", in: root)
            let move = try await pack(packer, from, secrets: []), text = String(decoding: move.transcript, as: UTF8.self)
            #expect(!text.contains(secret), "\(text)")
            #expect(text.contains("curl -u me:[redacted] x"))
            // What a list answered is no value.
            #expect(text.contains("Household ok"))
            #expect(move.results.map { String(decoding: $0, as: UTF8.self) } == ["log [redacted]"])
        }
    }

    /// However the answer writes it. A command's end and this folder's own path are no value.
    @Test(arguments: ["NAME=correct-horse-battery", "password: correct-horse-battery", #"  "password": "correct-horse-battery","#,
                      #"{"fields":[{"password":"correct-horse-battery"}]}"#, "Exit code 1\n/home/topo\ncorrect-horse-battery"])
    func aValueInADocumentIsHidden(answer: String) async throws {
        try await scratch { root in
            let from = phone(root), said = String(decoding: try JSONEncoder().encode(answer), as: UTF8.self)
            try write(#"{"uuid":"u0","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"topo secret get op://V/A/F"}}]}}"# + "\n"
                + #"{"uuid":"u1","type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":\#(said)}]}}"# + "\n"
                + line(2, "curl -u me:correct-horse-battery; Exit code 1 in /home/topo"), "\(session).jsonl", in: root)
            let text = String(decoding: try await pack(SessionPacker(), from, secrets: []).transcript, as: UTF8.self)
            #expect(!text.contains("correct-horse-battery") && text.contains("Exit code 1 in /home/topo"), "\(text)")
        }
    }

    /// One said in fewer bytes than were cleaned before, and one as long with other words, begin again.
    @Test func aTranscriptThatIsNotTheOneCleanedIsCleanedWhole() async throws {
        try await scratch { root in
            let from = phone(root), packer = SessionPacker()
            try write(line(0, "one") + line(1, "two"), "\(session).jsonl", in: root)
            _ = try await pack(packer, from)
            try write(line(0, "six") + line(1, "two") + line(2, "three"), "\(session).jsonl", in: root)
            let now = try await pack(packer, from), whole = try await pack(SessionPacker(), from)
            #expect(now == whole && String(decoding: now.transcript, as: UTF8.self).contains("six"))
        }
    }

    /// The transcript itself as a link, in a folder that is one.
    @Test func aLinkForTheFileIsNotRead() async throws {
        try await scratch { root in
            try write("x\n", "other.jsonl", in: root)
            let folder = root.appending(path: "phone/.claude/projects/-home-topo")
            try Data("private\n".utf8).write(to: root.appending(path: "private"))
            try FileManager.default.createSymbolicLink(at: folder.appending(path: "\(session).jsonl"), withDestinationURL: root.appending(path: "private"))
            #expect(phone(root).transcript(of: session) == nil)
        }
    }

    /// The mind can put a link anywhere in its home: one is neither read nor written through.
    @Test func aLinkIsFollowedNeitherWay() async throws {
        try await scratch { root in
            let files = FileManager.default, to = phone(root), outside = root.appending(path: "outside", directoryHint: .isDirectory)
            try files.createDirectory(at: outside, withIntermediateDirectories: true)
            try Data("private\n".utf8).write(to: outside.appending(path: "\(session).jsonl"))
            let projects = root.appending(path: "phone/.claude/projects")
            try files.createDirectory(at: projects, withIntermediateDirectories: true)
            try files.createSymbolicLink(at: projects.appending(path: "-home-topo"), withDestinationURL: outside)
            #expect(to.transcript(of: session) == nil)
            let move = SessionMove(session: session, at: "/x/\(session)", seen: [:], transcript: Data("{}\n".utf8), results: [])
            #expect(throws: (any Error).self) { _ = try to.place(move) }
            #expect(try Data(contentsOf: outside.appending(path: "\(session).jsonl")) == Data("private\n".utf8))
        }
    }

    @Test func aHeadThatNamesAPathOrTooMuchIsNotSound() throws {
        let good = SessionMove(session: session, at: "/x/\(session)", seen: ["p": [1...2]], transcript: Data("{}\n".utf8), results: [("a.txt", Data("a".utf8))])
        #expect(good.head.isSound)
        var heads: [SessionMove.Head] = []
        func bad(_ change: (inout SessionMove.Head) -> Void) { var head = good.head; change(&head); heads.append(head) }
        bad { $0.session = "../../x"; $0.at = "/x/../../x"; $0.transcript.name = "../../x.jsonl" }
        bad { $0.session = "../x"; $0.at = "/x/../x"; $0.transcript.name = "../x.jsonl" }
        bad { $0.session = "x"; $0.at = "/x/x"; $0.transcript.name = "x.jsonl" }
        bad { $0.at = "x/\($0.session)" }
        bad { $0.at = "/x/other" }
        bad { $0.results[0].name = "../a" }
        bad { $0.results[0].name = ".." }
        bad { $0.results.append($0.results[0]) }
        bad { $0.transcript.bytes = SessionMove.transcriptMost + 1 }
        bad { $0.results[0].bytes = -1 }
        bad { $0.seen = ["p": [1...Int64.max - 1]] }
        for head in heads { #expect(!head.isSound, "\(head)") }
        #expect(SessionMove(head: good.head, transcript: Data("{ \n".utf8), results: good.results) == nil)
    }

    /// The rest alone is enough, one cut short changes nothing, and it goes after its two weeks.
    @Test func theShelfKeepsTheNewestWhole() async throws {
        try await scratch { root in
            let shelf = SessionShelf(folder: root.appending(path: "moved", directoryHint: .isDirectory))
            func move(_ text: String, _ results: [(String, Data)]) -> SessionMove { SessionMove(session: session, at: "/x/\(session)", seen: [:], transcript: Data(text.utf8), results: results.map { (name: $0.0, data: $0.1) }) }
            let one = move("{}\n", [("a", Data("a".utf8))]), two = move("{}\n{}\n", [("a", Data("a".utf8)), ("b", Data("b".utf8))])
            #expect(shelf.held(of: one.head) == SessionHeld())
            #expect(shelf.keep(one.head, from: 0, rest: one.transcript, results: one.results))
            let held = shelf.held(of: two.head)
            #expect(held.start(in: two) == 3 && held.results.count == 1)
            #expect(!shelf.keep(two.head, from: 3, rest: Data("{".utf8), results: [Data("b".utf8)]))
            #expect(!shelf.keep(two.head, from: 3, rest: Data("{}\n".utf8), results: []))
            #expect(shelf.load() == one)
            #expect(shelf.keep(two.head, from: 3, rest: Data("{}\n".utf8), results: [Data("b".utf8)]))
            #expect(shelf.load() == two)
            shelf.clear(olderThan: SessionShelf.keptFor)
            #expect(shelf.load() == two)
            shelf.clear(olderThan: SessionShelf.keptFor, now: Date().addingTimeInterval(SessionShelf.keptFor + 60))
            #expect(shelf.head() == nil)
        }
    }
}
