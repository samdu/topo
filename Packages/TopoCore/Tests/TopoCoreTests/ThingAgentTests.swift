import Foundation
import Testing
@testable import TopoCore
import TopoCoreTesting

@Suite struct ThingAgentTests {
    private let about = #"{"agentType":"fork","isFork":true,"description":"things/packing: add a wash bag","finished":true}"#
    private let then = Date(timeIntervalSince1970: 1_800_000_000)

    private func inVault(_ body: (URL, VaultMirror, MemoryStore) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("topo-agents-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MemoryStore(database: InMemoryRecordDatabase())
        try await body(url, VaultMirror(directory: url, store: store, device: DeviceID("phone")), store)
    }

    private func makeThing(in url: URL) throws {
        let folder = url.appendingPathComponent("things/packing")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<p>".utf8).write(to: folder.appendingPathComponent("index.html"))
    }

    @Test func theDescriptionSaysWhichThingAndWhatFor() throws {
        let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 1))
        #expect(agent.slug == "packing" && agent.purpose == "add a wash bag" && agent.isFork)
        #expect(ThingAgent(id: "a1", slug: "other", about: about, changed: then, bytes: 1) == nil)
        #expect(ThingAgent(id: "../a1", about: about, changed: then, bytes: 1) == nil)
        for other in [#"{"description":"look up the weather"}"#, #"{"description":"things/../x: y"}"#, "{}", "not json"] {
            #expect(ThingAgent(id: "a1", about: other, changed: then, bytes: 1) == nil)
        }
    }

    /// A transcript is kept, listed and read back; a sync neither sends it, takes it away nor
    /// says anything about it; and it is not among a Thing's files.
    @Test func aTranscriptStaysInTheFolderAndOutOfTheStore() async throws {
        try await inVault { url, mirror, store in
            try makeThing(in: url)
            let transcript = Data(repeating: UInt8(ascii: "x"), count: 2 << 20)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: transcript.count))
            #expect(try await mirror.keep(agent, transcript: transcript))
            for _ in 0..<2 {
                let report = try await mirror.sync()
                #expect(report.skipped.isEmpty && report.removed.isEmpty && report.deleted.isEmpty)
            }
            #expect(try await store.read().ordered.map(\.path.string) == ["things/packing/index.html"])
            #expect(try await mirror.texts(under: VaultPath("things")!).files.count == 1)
            #expect(try await mirror.agents(of: "packing") == [agent])
            #expect(try await mirror.transcript(of: agent) == transcript)
        }
    }

    /// What is kept holds no key of a known form and no answer of `topo secret`, in either place
    /// Claude Code writes one, is JSON on every line, and keeps the model's signatures.
    @Test func aKeptTranscriptHoldsNoSecret() throws {
        let lines = [
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"","signature":"KEY1"},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"X=$(topo secret read a/b); curl -H \"Authorization: KEY2\" x"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"hunter2"}]},"toolUseResult":{"stdout":"hunter2"}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t2","content":"a list"}]},"toolUseResult":{"stdout":"a list"}}"#,
            #"{"type":"assist"#,
        ]
        let kept = ThingAgent.withoutSecrets(Data(lines.joined(separator: "\n").utf8)) { $0.replacingOccurrences(of: "KEY2", with: "[hidden]") }
        let text = String(decoding: kept, as: UTF8.self)
        #expect(!text.contains("hunter2") && !text.contains("KEY2"))
        #expect(text.contains("KEY1") && text.contains("a list") && text.contains("Authorization: [hidden]"))
        let read = kept.split(separator: UInt8(ascii: "\n"))
        #expect(read.count == 3 && read.allSatisfy { (try? JSONSerialization.jsonObject(with: Data($0))) != nil })
    }

    /// A secret that is a common word leaves what Claude Code goes on with an agent by, and nothing a
    /// call was given under the same names.
    @Test func whatClaudeCodeReadsStays() throws {
        let line = #"{"type":"assistant","uuid":"claude-1","message":{"id":"claude-2","role":"assistant","model":"claude-opus","content":[{"type":"text","text":"claude it is"},{"type":"tool_use","id":"t1","name":"Bash","input":{"type":"claude","model":"claude"}}]}}"#
        let kept = ThingAgent.withoutSecrets(Data(line.utf8)) { $0.replacingOccurrences(of: "claude", with: "[hidden]") }
        let entry = try #require(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        let message = try #require(entry["message"] as? [String: Any]), content = try #require(message["content"] as? [[String: Any]])
        #expect(entry["uuid"] as? String == "claude-1" && message["id"] as? String == "claude-2" && message["model"] as? String == "claude-opus")
        #expect(content[0]["text"] as? String == "[hidden] it is")
        let agent = try #require(ThingAgent(id: "a1", about: #"{"description":"things/packing: ask claude","model":"claude-opus"}"#, changed: then, bytes: 1))
        #expect(agent.withoutSecrets { $0.replacingOccurrences(of: "claude", with: "[hidden]") }?.about == #"{"description":"things/packing: ask [hidden]","model":"claude-opus"}"#)
        #expect(content[1]["input"] as? [String: String] == ["type": "[hidden]", "model": "[hidden]"])
    }

    /// A vault at `/private/var`, as one in iCloud Drive is on an iPhone: the first transcript of a Thing
    /// makes the folder it goes in.
    @Test func aFirstTranscriptIsKeptUnderPrivateVar() async throws {
        try await inVault { url, _, store in
            try makeThing(in: url)
            let path = url.path(percentEncoded: false)
            let whole = URL(filePath: path.hasPrefix("/private/") ? path : "/private" + path, directoryHint: .isDirectory)
            let mirror = VaultMirror(directory: whole, store: store, device: DeviceID("phone"))
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            #expect(try await mirror.agents(of: "packing") == [agent])
        }
    }

    /// A Thing whose folder has gone is not made again by its agent's transcript.
    @Test func aTranscriptMakesNoThing() async throws {
        try await inVault { url, mirror, _ in
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 1))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)) == false)
            #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("things").path))
        }
    }

    /// An answer Claude Code put in a file is left out where the file is read, whether it was too
    /// long to show or its command ran in the background, and so is one asked for by the task.
    @Test func anAnswerReadFromItsFileIsLeftOut() throws {
        func call(_ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
        }
        func answer(_ id: String, _ text: String) -> String {
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)"}]}}"#
        }
        let lines = [
            call("t1", "Bash", #"{"command":"topo secret get op://V/A","run_in_background":true}"#),
            answer("t1", "Running in the background. Output is being written to: /tmp/claude/x/tasks/bq81zz0.output"),
            call("t2", "Bash", #"{"command":"cd /tmp/claude/x/tasks && cat bq81zz0.output"}"#), answer("t2", "hunter2"),
            call("t3", "TaskOutput", #"{"task_id":"bq81zz0"}"#), answer("t3", "hunter2"),
            call("t4", "Bash", #"{"command":"topo secret get op://V/B"}"#),
            answer("t4", "Output too large. Full output saved to: /home/topo/.claude/projects/p/s/tool-results/toolu_77.txt"),
            call("t5", "Read", #"{"file_path":"/home/topo/.claude/projects/p/s/tool-results/toolu_77.txt"}"#), answer("t5", "hunter2"),
            call("t6", "Bash", #"{"command":"cat list.txt; ls tasks-of-mine 2>/dev/null"}"#), answer("t6", "a hat"),
            call("t7", "Bash", #"{"command":"cd /home/topo/.claude/projects/p/s/tool-results && cat *.txt"}"#), answer("t7", "hunter2"),
            call("t8", "Bash", #"{"command":"topo secret get op://V/C 2>/dev/null > /tmp/export.txt"}"#), answer("t8", ""),
            call("t9", "Bash", #"{"command":"awk 1 /tmp/export.txt | tee /tmp/part"}"#), answer("t9", "hunter2"),
            call("t10", "Read", #"{"file_path":"/tmp/part"}"#), answer("t10", "hunter2"),
            call("t11", "Bash", #"{"command":"cat my-export.txt partly 2>/dev/null"}"#), answer("t11", "a scarf"),
        ]
        let text = String(decoding: ThingAgent.withoutSecrets(Data(lines.joined(separator: "\n").utf8)) { $0 }, as: UTF8.self)
        #expect(!text.contains("hunter2"))
        #expect(text.contains("a hat") && text.contains("a scarf"))
    }

    @Test func whatIsSaidOfAnAgentIsHiddenToo() throws {
        let agent = try #require(ThingAgent(id: "a1", about: #"{"description":"things/packing: use KEY2","isFork":true}"#, changed: then, bytes: 1))
        let clean = try #require(agent.withoutSecrets { $0.replacingOccurrences(of: "KEY2", with: "[hidden]") })
        #expect(!clean.about.contains("KEY2") && clean.purpose == "use [hidden]" && clean.isFork && clean.changed == then)
    }

    /// What the person puts in a folder of their own called `agents`, and a file of that name,
    /// sync as any other of their files, over passes enough to show one taken away.
    @Test func aFolderOfThePersonsCalledAgentsSyncs() async throws {
        try await inVault { url, mirror, store in
            try makeThing(in: url)
            let mine = url.appendingPathComponent("things/packing/agents")
            try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
            try Data("mine".utf8).write(to: mine.appendingPathComponent("trip.md"))
            try FileManager.default.createDirectory(at: url.appendingPathComponent("things/other"), withIntermediateDirectories: true)
            try Data("a file".utf8).write(to: url.appendingPathComponent("things/other/agents"))
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            for _ in 0..<3 {
                let report = try await mirror.sync()
                #expect(report.skipped.isEmpty && report.removed.isEmpty && report.deleted.isEmpty)
            }
            #expect(try await store.read().ordered.map(\.path.string) == ["things/other/agents", "things/packing/agents/trip.md", "things/packing/index.html"])
            // The device beside it is given them, and its passes take none away.
            try await inVault { there, _, _ in
                let other = VaultMirror(directory: there, store: store, device: DeviceID("ipad"))
                for _ in 0..<2 {
                    let report = try await other.sync()
                    #expect(report.deleted.isEmpty)
                }
                #expect(FileManager.default.fileExists(atPath: there.appendingPathComponent("things/packing/agents/trip.md").path))
            }
        }
    }

    /// The memory's folder moving takes the transcripts with it.
    @Test func aMoveOfTheFolderCarriesTranscripts() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            try Data("not an agent's".utf8).write(to: url.appendingPathComponent("things/packing/.agents/other.txt"))
            try await inVault { there, moved, _ in
                let outcome = try VaultTransfer.copy(from: url, to: there, device: DeviceID("phone"), at: then.addingTimeInterval(900))
                #expect(outcome.copied == ["things/packing/.agents/agent-a1.jsonl", "things/packing/.agents/agent-a1.meta.json", "things/packing/index.html"])
                #expect(try await moved.agents(of: "packing") == [agent], "the date it is told newer by is not the move's")
                // The newer of two stands.
                let newer = try #require(ThingAgent(id: "a1", about: about, changed: then.addingTimeInterval(60), bytes: 4))
                #expect(try await moved.keep(newer, transcript: Data("{}{}".utf8)))
                _ = try VaultTransfer.copy(from: url, to: there, device: DeviceID("phone"), at: then)
                #expect(try await moved.agents(of: "packing") == [newer])
                #expect(try await moved.keep(agent, transcript: Data("{}".utf8)))
                #expect(try await moved.agents(of: "packing") == [newer])
            }
        }
    }

    /// The two files of an agent are of one version, whatever the date of the one that says what it is. Mutant:
    /// each of the two judged by its own.
    @Test func aMoveTakesAnAgentsTwoFilesTogether() async throws {
        func agent(_ purpose: String, at seconds: TimeInterval) throws -> ThingAgent {
            try #require(ThingAgent(id: "a1", about: #"{"description":"things/packing: \#(purpose)"}"#, changed: then.addingTimeInterval(seconds), bytes: 2))
        }
        func saidLast(_ url: URL, at seconds: TimeInterval) throws {
            try FileManager.default.setAttributes([.modificationDate: then.addingTimeInterval(seconds)],
                                                  ofItemAtPath: url.appendingPathComponent("things/packing/.agents/agent-a1.meta.json").path)
        }
        // Of one date and with other words in it, the one there stands, with what is said of it.
        for (here, there, stands) in [(0.0, 60.0, "there"), (60, 0, "here"), (60, 60, "there")] {
            for (ours, theirs) in [(100.0, 70.0), (70, 100)] {
                try await inVault { url, mirror, _ in
                    try makeThing(in: url)
                    #expect(try await mirror.keep(agent("here", at: here), transcript: Data("{}".utf8)))
                    try saidLast(url, at: ours)
                    try await inVault { to, moved, _ in
                        try makeThing(in: to)
                        #expect(try await moved.keep(agent("there", at: there), transcript: Data("[]".utf8)))
                        try saidLast(to, at: theirs)
                        _ = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                        let kept = try #require(try await moved.agents(of: "packing").first)
                        #expect(kept.purpose == stands, "\(here) \(there) \(ours) \(theirs)")
                        #expect(kept.changed == then.addingTimeInterval(max(here, there)))
                        #expect(try await moved.transcript(of: kept) == Data((stands == "here" ? "{}" : "[]").utf8))
                    }
                }
            }
        }
        // A move cut off between the two, and made again.
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            #expect(try await mirror.keep(agent("here", at: 60), transcript: Data("{}".utf8)))
            try await inVault { to, moved, _ in
                try makeThing(in: to)
                #expect(try await moved.keep(agent("there", at: 60), transcript: Data("{}".utf8)))
                _ = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                #expect(try await moved.agents(of: "packing").first?.purpose == "here")
                let again = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                #expect(again.copied == [])
            }
        }
    }

    /// A keep cut off at any step leaves the transcript with what was said of it: the two that were, or the
    /// new two. A move carries them so, and the next keep leaves nothing else there. Mutants: what is said
    /// put in place before the transcript, or after it with no word of which it is of.
    @Test func aKeepCutOffLeavesTwoOfOneVersion() async throws {
        struct CutOff: Error {}
        func agent(_ purpose: String, at seconds: TimeInterval) throws -> ThingAgent {
            try #require(ThingAgent(id: "a1", about: #"{"description":"things/packing: \#(purpose)"}"#, changed: then.addingTimeInterval(seconds), bytes: 2))
        }
        for step in VaultMirror.KeepStep.allCases {
            try await inVault { url, mirror, _ in
                try makeThing(in: url)
                #expect(try await mirror.keep(agent("old", at: 0), transcript: Data("{}".utf8)))
                await #expect(throws: CutOff.self) {
                    _ = try await mirror.keep(agent("new", at: 60), transcript: Data("[]".utf8)) { if $0 == step { throw CutOff() } }
                }
                let isNew = step == .replaced || step == .kept
                func holdsOneVersion(_ mirror: VaultMirror) async throws {
                    let all = try await mirror.agents(of: "packing")
                    #expect(try all == [agent(isNew ? "new" : "old", at: isNew ? 60 : 0)], "\(step)")
                    #expect(try await mirror.transcript(of: #require(all.first)) == Data((isNew ? "[]" : "{}").utf8), "\(step)")
                }
                try await holdsOneVersion(mirror)
                try await inVault { to, moved, _ in
                    _ = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                    try await holdsOneVersion(moved)
                }
                // Another agent's keep puts it right too.
                let other = try #require(ThingAgent(id: "b2", about: about, changed: then, bytes: 2))
                #expect(try await mirror.keep(other, transcript: Data("{}".utf8)))
                #expect(try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("things/packing/.agents").path).sorted()
                    == ["agent-a1.jsonl", "agent-a1.meta.json", "agent-b2.jsonl", "agent-b2.meta.json"], "\(step)")
                #expect(try await mirror.agents(of: "packing").first { $0.id == "a1" } == agent(isNew ? "new" : "old", at: isNew ? 60 : 0), "\(step)")
                #expect(try await mirror.keep(agent("new", at: 60), transcript: Data("[]".utf8)))
                #expect(try await mirror.agents(of: "packing").first == agent("new", at: 60))
            }
        }
    }

    /// The first keep of an agent cut off leaves none, or one whole, and a move takes it so. Mutant: what
    /// waits moved only in place of what was said before.
    @Test func aFirstKeepCutOffLeavesNoneOrTheWholeOfOne() async throws {
        struct CutOff: Error {}
        let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
        for step in VaultMirror.KeepStep.allCases {
            try await inVault { url, mirror, _ in
                try makeThing(in: url)
                await #expect(throws: CutOff.self) {
                    _ = try await mirror.keep(agent, transcript: Data("{}".utf8)) { if $0 == step { throw CutOff() } }
                }
                let kept = step == .replaced || step == .kept ? [agent] : []
                #expect(try await mirror.agents(of: "packing") == kept, "\(step)")
                try await inVault { to, moved, _ in
                    _ = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                    #expect(try await moved.agents(of: "packing") == kept, "\(step)")
                }
                #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
                #expect(try await mirror.agents(of: "packing") == [agent])
            }
        }
    }

    /// A link by the name something waits under is not read through, by a move or a listing. Mutant: the
    /// move told by its date alone.
    @Test func aLinkInPlaceOfWhatWaitsIsNotFollowed() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            let folder = url.appendingPathComponent("things/packing/.agents"), link = folder.appendingPathComponent(ThingAgent.waiting("a1"))
            let other = url.appendingPathComponent("other.txt")
            try Data(#"{"description":"things/packing: another file"}"#.utf8).write(to: other)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
            let times = [timeval(tv_sec: Int(then.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(then.timeIntervalSince1970), tv_usec: 0)]
            #expect(lutimes(link.path, times) == 0)
            #expect(try await mirror.agents(of: "packing") == [agent])
            try await inVault { to, moved, _ in
                _ = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                #expect(try await moved.agents(of: "packing") == [agent])
            }
        }
    }

    /// Another device's newer transcript stands before what is said of it has come. Mutant: it stands only
    /// with that.
    @Test func aNewerTranscriptStandsWithNothingSaidOfIt() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let file = url.appendingPathComponent("things/packing/.agents/agent-a1.jsonl")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("newer".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: then.addingTimeInterval(60)], ofItemAtPath: file.path)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            #expect(try String(contentsOf: file, encoding: .utf8) == "newer")
        }
    }

    /// Nor does a move put what was said of an older one beside it. Mutant: it goes wherever there is none.
    @Test func aMovePutsNothingOlderBesideANewerTranscript() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            try await inVault { to, _, _ in
                let folder = to.appendingPathComponent("things/packing/.agents"), file = folder.appendingPathComponent("agent-a1.jsonl")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("newer".utf8).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: then.addingTimeInterval(60)], ofItemAtPath: file.path)
                _ = try VaultTransfer.copy(from: url, to: to, device: DeviceID("phone"), at: then)
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["agent-a1.jsonl"])
                #expect(try String(contentsOf: file, encoding: .utf8) == "newer")
            }
        }
    }

    /// A transcript that cannot be put in place leaves what was said there as it was, and nothing waiting.
    @Test func aKeepThatCannotReplaceTheTranscriptChangesNothing() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let agents = url.appendingPathComponent("things/packing/.agents")
            try FileManager.default.createDirectory(at: agents.appendingPathComponent("agent-a1.jsonl/full"), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: agents.appendingPathComponent("agent-a1.meta.json"))
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)) == false)
            #expect(try String(contentsOf: agents.appendingPathComponent("agent-a1.meta.json"), encoding: .utf8) == "old")
            #expect(try FileManager.default.contentsOfDirectory(atPath: agents.path).sorted() == ["agent-a1.jsonl", "agent-a1.meta.json"])
        }
    }

    /// What is said of an agent that cannot be put in its place waits on, and is read there. Mutant: cleared
    /// by the next keep.
    @Test func whatCannotBePutInPlaceWaitsOn() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let folder = url.appendingPathComponent("things/packing/.agents")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("agent-a1.meta.json/full"), withIntermediateDirectories: true)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            let other = try #require(ThingAgent(id: "b2", about: about, changed: then.addingTimeInterval(60), bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            #expect(try await mirror.agents(of: "packing") == [agent])
            #expect(try await mirror.keep(other, transcript: Data("{}".utf8)))
            #expect(try await mirror.agents(of: "packing") == [other, agent])
        }
    }

    /// What a keep leaves, the first and one in place of another: the two files by Claude Code's names, as
    /// they were given and dated as the agent is, and nothing else.
    @Test func aKeepLeavesTheTwoFilesAsGivenAndDated() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let folder = url.appendingPathComponent("things/packing/.agents")
            for (seconds, transcript) in [(0.0, "{}"), (60, "{}\n{}")] {
                let said = #"{"description":"things/packing: at \#(Int(seconds))"}"#, date = then.addingTimeInterval(seconds)
                let agent = try #require(ThingAgent(id: "a1", about: said, changed: date, bytes: transcript.utf8.count))
                #expect(try await mirror.keep(agent, transcript: Data(transcript.utf8)))
                #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["agent-a1.jsonl", "agent-a1.meta.json"])
                for (name, text) in [("agent-a1.jsonl", transcript), ("agent-a1.meta.json", said)] {
                    let file = folder.appendingPathComponent(name)
                    #expect(try String(contentsOf: file, encoding: .utf8) == text)
                    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date == date)
                }
                #expect(try await mirror.agents(of: "packing") == [agent])
            }
        }
    }
}
