import TopoAuth
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest
@testable import Topo

/// The transcripts of a Thing's agents: kept from the guest's home, put back into it, and what
/// `topo thing` says of them.
@MainActor
final class ThingAgentsTests: XCTestCase {
    private var root: URL!
    private var agents: ThingAgents { ThingAgents(home: root.appending(path: "home"), secrets: { ["held-by-the-app"] }) }
    private var vault: URL { root.appending(path: "vault") }
    private let then = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "topo-thing-agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vault.appending(path: "things/packing"), withIntermediateDirectories: true)
        try Data("<p>".utf8).write(to: vault.appending(path: "things/packing/index.html"))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func session(_ name: String) -> URL { root.appending(path: "home/.claude/projects/-home-topo/\(name)/subagents") }

    private func write(_ id: String, in name: String = "S1", for description: String, _ transcript: String, at date: Date, finished: Bool = true) throws {
        let folder = session(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.deletingLastPathComponent().appendingPathExtension("jsonl"))
        let file = folder.appending(path: "agent-\(id).jsonl")
        try Data(transcript.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false))
        try Data(#"{"agentType":"general-purpose","description":"\#(description)","finished":\#(finished)}"#.utf8)
            .write(to: folder.appending(path: "agent-\(id).meta.json"))
    }

    private func mirror() -> VaultMirror {
        VaultMirror(directory: vault, store: MemoryStore(database: InMemoryRecordDatabase()), device: DeviceID("phone"))
    }

    /// Kept once done or still for a minute, again when it has grown, and never for an agent of
    /// no Thing, or of one there is none of.
    func testTranscriptsAreKeptOnceTheirAgentIsDoneOrStill() async throws {
        let mirror = mirror()
        try write("done", for: "things/packing: a list", "one", at: then)
        try write("busy", for: "things/packing: a bag", "one", at: then, finished: false)
        try write("other", for: "look up the weather", "one", at: then)
        try write("gone", for: "things/gone: a list", "one", at: then)
        await agents.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(5))
        var kept = try await mirror.agents(of: "packing")
        XCTAssertEqual(kept.map(\.id), ["done"])
        XCTAssertEqual(kept.first?.purpose, "a list")
        await agents.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(61))
        kept = try await mirror.agents(of: "packing")
        XCTAssertEqual(Set(kept.map(\.id)), ["done", "busy"])
        try write("done", for: "things/packing: a list", #"{"said":"one ghp_0123456789 held-by-the-app"}"#, at: then.addingTimeInterval(100))
        await agents.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(101))
        kept = try await mirror.agents(of: "packing")
        let newest = try XCTUnwrap(kept.first)
        XCTAssertEqual(newest.id, "done")
        let transcript = try await mirror.transcript(of: newest)
        XCTAssertEqual(transcript.map { String(decoding: $0, as: UTF8.self) }, #"{"said":"one ghp_[redacted] [redacted]"}"# + "\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: "things/gone").path))
    }

    /// With the app's keys out of reach there is no telling whether one is in a transcript.
    func testNothingIsKeptWhileTheKeysCannotBeRead() async throws {
        let mirror = mirror()
        try write("done", for: "things/packing: a list", "{}", at: then)
        let refused = await ThingAgents(home: agents.home, secrets: { nil }).keep(for: ["packing"], in: mirror, now: then)
        XCTAssertEqual(refused.count, 1)
        let kept = try await mirror.agents(of: "packing")
        XCTAssertEqual(kept, [])
    }

    /// The guest can put a link anywhere in its home: one is neither read through nor written through.
    func testALinkInTheHomeIsFollowedNeitherWay() async throws {
        let mirror = mirror(), disk = FileManager.default
        try write("real", for: "things/packing: a list", "{}", at: then)
        let secret = root.appending(path: "secret.json")
        try Data(#"{"token":"outside"}"#.utf8).write(to: secret)
        try Data(#"{"description":"things/packing: a trick","finished":true}"#.utf8).write(to: session("S1").appending(path: "agent-x.meta.json"))
        try disk.createSymbolicLink(at: session("S1").appending(path: "agent-x.jsonl"), withDestinationURL: secret)
        await agents.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(61))
        let kept = try await mirror.agents(of: "packing")
        XCTAssertEqual(kept.map(\.id), ["real"])

        let outside = root.appending(path: "outside"), home = root.appending(path: "home/.claude/projects/-home-topo")
        try disk.createDirectory(at: outside, withIntermediateDirectories: true)
        try disk.createDirectory(at: home.appending(path: "S3"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: home.appending(path: "S3.jsonl"))
        try disk.createSymbolicLink(at: home.appending(path: "S3/subagents"), withDestinationURL: outside)
        XCTAssertThrowsError(try agents.putBack(try XCTUnwrap(kept.first), transcript: Data("{}".utf8), in: "S3"))
        XCTAssertEqual(try disk.contentsOfDirectory(atPath: outside.path(percentEncoded: false)), [])
    }

    /// The forms a credential takes in a transcript: after an escape written out, in JSON that is
    /// itself a string, and cut short.
    func testCredentialsAreHiddenWhereverTheyStart() {
        let key = "abcdefghij0123456789ABCD"
        for text in [#"a\nghp_\#(key)"#, "x%3Dghp_\(key)", #"a\nops_\#(key)"#, #"a\tsk-\#(key)"#, #"{\"x-api-key\": \"\#(key)\"}"#, "x-api-key: \(key)",
                     "-----BEGIN OPENSSH PRIVATE KEY-----\n\(key)\n", "-----BEGIN PRIVATE KEY-----\n\(key)\n-----END PRIVATE KEY-----"] {
            XCTAssertFalse(GuestResident.redacted(text).contains(key), text)
        }
        for text in ["task-notification-of-a-long-kind", "drops_table", "highs_f", "temp_highs_today", "coughs_per_day", "ops_total", "a list of hats"] { XCTAssertEqual(GuestResident.redacted(text), text) }
    }

    /// One of the app's own keys is hidden as an address, a JSON string or base64 writes it too.
    func testAKeyTheAppHoldsIsHiddenAsItIsWritten() {
        let hide = ThingAgents.hiding(["pa/ss+wo\"rd=", "short"])
        for text in ["pa/ss+wo\"rd=", "pa%2Fss%2Bwo%22rd%3D", #"pa/ss+wo\"rd="#, #"pa\/ss+wo\"rd="#, Data("pa/ss+wo\"rd=".utf8).base64EncodedString()] {
            XCTAssertEqual(hide("x \(text) y"), "x [redacted] y")
        }
        XCTAssertEqual(hide("a short list"), "a short list")
    }

    /// However each of its letters is written. Mutants: an address read in capitals alone; a string's
    /// escapes read but for the tab; one string in another not read; an address in a string, in another address or round a string not read.
    func testAKeyIsHiddenHoweverItsLettersAreWritten() {
        let hide = ThingAgents.hiding(["pa/ss+word=", "alpha\tbeta\r\u{1}\"é😀", "one two three"])
        for text in ["pa%2fss%2bword%3d", "pa%2Fss%2bword=", "%70a/ss%2Bword%3D", #"pa\/ss%2bword%3D"#, #"pa\u002fss\u002Bword="#,
                     #"alpha\tbeta\r\u0001\"é😀"#, #"alpha\u0009beta\u000d\u0001\u0022\u00e9\ud83d\ude00"#, #"alpha\\tbeta\\r\\u0001\\\"é😀"#,
                     "alpha%09beta%0d%01%22%c3%a9%F0%9f%98%80", "alpha\tbeta\r\u{1}\"e\u{301}😀", "one%20two%20three", "pa%252Fss%252bword%253D", "pa%5C%2Fss%2Bword%3D", "one+two+three",
                     Data("pa/ss+word=".utf8).base64EncodedString().replacingOccurrences(of: "=", with: "%3d")] {
            XCTAssertEqual(hide("x \(text) y"), "x [redacted] y", text)
            XCTAssertEqual(hide(text), "[redacted]", text)
        }
        for text in [#"C:\temp\u12 100% é %zz \"#, "%", #"\ud83d\n"#] { XCTAssertEqual(hide(text), text) }
    }

    /// Written one way in another, however many deep. Past what is undone the text is left out whole. Mutant:
    /// what was read by then gone by.
    func testAKeyIsHiddenHoweverDeepItIsWritten() {
        let hide = ThingAgents.hiding(["pa/ss+word="])
        func address(_ text: String) -> String { text.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F") }
        func string(_ text: String) -> String { text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "/", with: "\\/") }
        var addresses = "pa/ss+word=", strings = "pa/ss+word=", both = "pa/ss+word="
        for depth in 1...100 {
            addresses = address(addresses)
            if depth <= 12 { strings = string(strings) }
            if depth <= 6 { both = depth.isMultiple(of: 2) ? address(both) : string(both) }
            for text in [addresses, strings, both] {
                let hidden = hide("x \(text) y")
                XCTAssertTrue(hidden == "x [redacted] y" || (depth > 12 && hidden == "[redacted]"), "\(depth): \(hidden.prefix(80))")
            }
        }
        XCTAssertEqual(hide("x \(addresses) y"), "[redacted]")
    }

    /// Encoded with something before or after it, and broken into lines. Mutants: only the whole of what is
    /// encoded alone looked for; a line's end left in the way.
    func testAKeyInsideBase64IsHidden() {
        for key in ["Zq8vN3kLw0PxT5rYb2HsJd7M", "Zq8vN3kLw0PxT5rYb2HsJd7Mc", "Zq8vN3kLw0PxT5rYb2HsJd7Mcf"] {
            let hide = ThingAgents.hiding([key])
            for (before, after) in [("", ""), ("", "\n"), ("", ":"), ("u:", ""), ("me@x:", "\n"), ("abc", "defg")] {
                let coded = Data((before + key + after).utf8).base64EncodedString()
                XCTAssertEqual(hide("Basic \(coded) ok"), "Basic [redacted] ok", before + after)
                XCTAssertEqual(hide(coded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")), "[redacted]")
            }
        }
        let long = String(repeating: "Zq8vN3kLw0PxT5rYb2HsJd7M", count: 12)
        let coded = Data(long.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        for text in [coded, coded.replacingOccurrences(of: "\n", with: "\\n")] { XCTAssertEqual(ThingAgents.hiding([long])("it is\n\(text)\nok"), "it is\n[redacted]\nok") }
        XCTAssertEqual(ThingAgents.hiding([long])("a list of hats, é"), "a list of hats, é")
    }

    /// A file of several lines is hidden where a part of it is shown.
    func testALineOfAnAnsweredFileIsHidden() {
        let hide = ThingAgents.hiding(["user: me\npassword: correct-horse-battery\n"])
        XCTAssertEqual(hide("  2\tpassword: correct-horse-battery"), "  2\t[redacted]")
        XCTAssertEqual(hide("user: me"), "user: me")
        let odd = ThingAgents.hiding(["a note\n#9$!&*@^%(!)_+=?{x}2\n5005 0550 1234 0000\n--------------------\n"])
        XCTAssertEqual(odd("5005 0550 1234 0000"), "[redacted]")
        XCTAssertEqual(odd("#9$!&*@^%(!)_+=?{x}2"), "[redacted]")
        XCTAssertEqual(odd("--------------------"), "--------------------")
    }

    /// `$(topo secret get …)` drops the line's end. Mutant: looked for only as it was answered.
    func testAnAnswerIsHiddenWithoutItsLinesEnd() {
        for answer in ["hunter2-hunter\n", "hunter2-hunter \r\n"] { XCTAssertEqual(ThingAgents.hiding([answer])("curl -u me:hunter2-hunter x"), "curl -u me:[redacted] x") }
    }

    /// With the values that hide what is in one gone, the next login keeps none of the last one's. Mutant:
    /// the copy in the older session left.
    func testASignOutTakesTheThingsAgentsAway() async throws {
        let mirror = mirror()
        for name in ["S1", "S2"] { try write("a1", in: name, for: "things/packing: a list", #"{"said":"hunter2-hunter2"}"#, at: then) }
        try write("w", for: "look up the weather", "one", at: then)
        try agents.forget()
        XCTAssertEqual(agents.working(), [])
        await agents.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(61))
        let kept = try await mirror.agents(of: "packing")
        XCTAssertEqual(kept, [])
        for name in ["S1", "S2"] { XCTAssertFalse(FileManager.default.fileExists(atPath: session(name).appending(path: "agent-a1.jsonl").path(percentEncoded: false))) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: session("S1").appending(path: "agent-w.jsonl").path(percentEncoded: false)))
    }

    /// What `topo secret` answered is hidden wherever a command took it. Mutant: the runner not telling.
    func testAnAnsweredValueIsRememberedAndHidden() async throws {
        struct Op: OnePasswordRunning {
            func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
                arguments.first == "read" ? OnePasswordExit(status: arguments.last == "op://V/none" ? 1 : 0, output: "hunter2-hunter2", errors: "")
                    : OnePasswordExit(status: 0, output: "[]", errors: "")
            }
        }
        let item = KeychainItem(service: "zone.hexagon.topo.tests.answered", account: UUID().uuidString)
        addTeardownBlock { try? item.delete() }
        let answered = AnsweredSecrets(item: item)
        let op = RememberingOnePassword(inner: Op(), remember: { answered.remember($0) })
        _ = try await op.run(["vault", "list"], token: "t")
        _ = try await op.run(["read", "op://V/none"], token: "t")
        XCTAssertEqual(try answered.held(), [])
        _ = try await op.run(["read", "op://V/A/F"], token: "t")
        answered.remember("another-value")
        XCTAssertEqual(try AnsweredSecrets(item: item).held(), ["hunter2-hunter2", "another-value"], "not there for the app opened again")
        let line = #"{"type":"attachment","attachment":{"type":"edited_text_file","snippet":"line 7 hunter2-hunter2"}}"#
        let kept = ThingAgent.withoutSecrets(Data(line.utf8), hide: ThingAgents.hiding(try answered.held()))
        XCTAssertFalse(String(decoding: kept, as: UTF8.self).contains("hunter2"))
        try answered.forget()
        XCTAssertEqual(try AnsweredSecrets(item: item).held(), [])
    }

    /// Mutant: the agents left out of what a sign-out clears.
    func testWhatASignOutClearsHasTheAgentsInIt() throws {
        try write("a1", for: "things/packing: a list", "{}", at: then)
        try Connections.clearGiven(home: agents.home)
        XCTAssertEqual(agents.working(), [])
    }

    /// A sign-out while the keys are being read. Mutant: what was read before it kept with the keys gone.
    func testNothingIsKeptThatASignOutTookMeanwhile() async throws {
        let mirror = mirror(), home = agents.home
        try write("a1", for: "things/packing: a list", #"{"said":"hunter2-hunter2"}"#, at: then)
        let leaving = ThingAgents(home: home, secrets: { try? ThingAgents(home: home, secrets: { nil }).forget(); return [] })
        await leaving.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(61))
        let kept = try await mirror.agents(of: "packing")
        XCTAssertEqual(kept, [])
    }

    func testTheOldestAnswersAreLetGoPastTheMost() throws {
        let item = KeychainItem(service: "zone.hexagon.topo.tests.answered", account: UUID().uuidString)
        addTeardownBlock { try? item.delete() }
        let answered = AnsweredSecrets(item: item)
        for name in ["a", "b", "c"] { answered.remember(String(repeating: name, count: AnsweredSecrets.most * 2 / 5)) }
        XCTAssertEqual(try AnsweredSecrets(item: item).held().map { $0.prefix(1) }, ["b", "c"])
        answered.remember(String(repeating: "d", count: AnsweredSecrets.most + 1))
        XCTAssertEqual(try answered.held().map { $0.prefix(1) }, ["b", "c"], "one past the most was kept, or let the others go")
        XCTAssertEqual(try AnsweredSecrets(item: item).held().map { $0.prefix(1) }, ["b", "c"])
        answered.remember(String(repeating: "e", count: AnsweredSecrets.most))
        XCTAssertEqual(try AnsweredSecrets(item: item).held().map { $0.prefix(1) }, ["e"])
    }

    /// The guest's own copy in another session, with words the kept one has not. Mutant: the kept one put
    /// back over them.
    func testWhatWasSaidSinceItWasKeptIsPutBack() async throws {
        let mirror = mirror()
        try write("a1", for: "things/packing: a list", #"{"said":"one"}"#, at: then)
        await agents.keep(for: ["packing"], in: mirror, now: then.addingTimeInterval(5))
        let kept = try await mirror.agents(of: "packing")
        let agent = try XCTUnwrap(kept.first)
        try write("a1", for: "things/packing: a list", #"{"said":"one two"}"#, at: then.addingTimeInterval(30))
        try FileManager.default.createDirectory(at: session("S2"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: session("S2").deletingLastPathComponent().appendingPathExtension("jsonl"))
        try agents.putBack(agent, transcript: Data(#"{"said":"one"}"#.utf8), in: "S2")
        XCTAssertEqual(try String(contentsOf: session("S2").appending(path: "agent-a1.jsonl"), encoding: .utf8), #"{"said":"one two"}"#)
        XCTAssertEqual(agents.working().first?.agent.changed, then.addingTimeInterval(30))
        // With one of its own there that is newer than the kept one and older than another session's.
        try write("a1", in: "S2", for: "things/packing: a list", #"{"said":"one three"}"#, at: then.addingTimeInterval(10))
        try agents.putBack(agent, transcript: Data(#"{"said":"one"}"#.utf8), in: "S2")
        XCTAssertEqual(try String(contentsOf: session("S2").appending(path: "agent-a1.jsonl"), encoding: .utf8), #"{"said":"one two"}"#)
    }

    /// Put back beside the conversation that asks, by the names Claude Code gave them, and never
    /// over one it has that is as new.
    func testAnAgentIsPutBackWhereTheConversationFindsIt() throws {
        try write("new", in: "S2", for: "look up the weather", "", at: then)
        let agent = try XCTUnwrap(ThingAgent(id: "a1", about: #"{"description":"things/packing: a list"}"#, changed: then, bytes: 3))
        try agents.putBack(agent, transcript: Data("one".utf8), in: "S2")
        XCTAssertEqual(agents.working().map(\.agent), [agent])
        let file = session("S2").appending(path: "agent-a1.jsonl")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "one")
        try Data("one two".utf8).write(to: file)
        try agents.putBack(agent, transcript: Data("one".utf8), in: "S2")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "one two", "newer words were written over")
        XCTAssertThrowsError(try agents.putBack(agent, transcript: Data(), in: "S9"))
        XCTAssertThrowsError(try agents.putBack(agent, transcript: Data(), in: "../S2"))
    }

    func testTheToolListsAgentsAndPutsOneBack() async throws {
        let agent = try XCTUnwrap(ThingAgent(id: "a1", about: #"{"description":"things/packing: a list","isFork":true}"#, changed: then, bytes: 3))
        let thing = try XCTUnwrap(Thing.read([XCTUnwrap(VaultPath("things/packing/index.html")): "<p>"]).first)
        let name = "topo.tests.agents.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        var back: [String] = []
        let tool = ThingTool(things: { [thing] }, desk: ThingsDesk(defaults: UserDefaults(suiteName: name)!, login: LoginLife()),
                             agents: { $0 == "packing" ? [agent] : nil }, putBack: { back.append($0.id); return nil })
        let listed = await tool.run(["agents", "packing"])
        XCTAssertTrue(listed.text.contains("a1\t") && listed.text.contains("a fork\ta list"), listed.text)
        let ready = await tool.run(["resume", "packing", "a1"])
        XCTAssertTrue(ready.text.contains("SendMessage to a1"), ready.text)
        XCTAssertEqual(back, ["a1"])
        let unknown = await tool.run(["resume", "packing", "a2"])
        XCTAssertNotEqual(unknown.status, 0)
        XCTAssertEqual(back, ["a1"])
    }
}
