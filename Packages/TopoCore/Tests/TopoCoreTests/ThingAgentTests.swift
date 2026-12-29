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

    /// A Thing whose folder has gone is not made again by its agent's transcript.
    @Test func aTranscriptMakesNoThing() async throws {
        try await inVault { url, mirror, _ in
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 1))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)) == false)
            #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("things").path))
        }
    }

    /// The memory's folder moving takes the transcripts with it.
    @Test func aMoveOfTheFolderCarriesTranscripts() async throws {
        try await inVault { url, mirror, _ in
            try makeThing(in: url)
            let agent = try #require(ThingAgent(id: "a1", about: about, changed: then, bytes: 2))
            #expect(try await mirror.keep(agent, transcript: Data("{}".utf8)))
            #expect(VaultTransfer.entries(in: url).files.contains("things/packing/agents/agent-a1.jsonl"))
        }
    }
}
