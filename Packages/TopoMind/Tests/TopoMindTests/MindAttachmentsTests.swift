import Darwin
import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// A file attached on the phone reaches the mind on the Mac: the phone's record (`TurnAttachment`)
/// is fetched, placed in the mind's home, and the words the mind is given name that path (#859).
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

@Suite(.serialized) struct MindAttachmentsTests {
    static let nonce = "0a1b2c3d-0000-4000-8000-00000000abcd"
    static let said = "what is this\n\n[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(nonce)/IMG_0022.jpeg (5 bytes)]"
    static let bytes = Data("jpeg!".utf8)

    func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "topo-attach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func theMindIsGivenAPathOnThisMacThatHoldsTheFile() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        let brain = NativeBrain(configuration)
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        _ = try await brain.answer(request(person))
        let placed = rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg")
        #expect(try Data(contentsOf: placed) == Self.bytes)
        let input = try #require(rig.inputs.first)
        #expect(input.contains("kept at \(placed.path) (5 bytes)]"))
        #expect(!input.contains("/home/topo/"))
        #expect(input.hasPrefix("what is this\n\n[Attached in Topo from this phone: an image, kept at "))
        await brain.shutdown()
    }

    /// The whole hub, as `HubModel` makes it: the pass reaches the brain through the hub's own
    /// wrapper (`TimedBrain`), so a file a limb's turn names is in the mind's home and named in its
    /// input, and its record is gone once the reply is in the log.
    @Test func theHubsPassBringsTheFileThroughItsOwnWrapper() async throws {
        let h = try HubRig()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: h.phoneID, to: h.db)
        var configuration = h.configuration
        configuration.attachments = { [db = h.db] in try await TurnAttachment.fetch($0, from: db) }
        configuration.attachmentsDone = { [db = h.db] in (try? await db.delete($0.map(TurnAttachment.recordID(nonce:)))) != nil }
        let login = h.configuration
        let hub = HubMind(database: h.db, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(),
                          brain: NativeBrain(configuration), login: { await MindLogin.check(login) },
                          model: { .sonnet }, timing: fast, poll: .milliseconds(100))
        await hub.turnOn()
        #expect(await eventually { await h.lease()?.holder == h.hubID })
        try await h.phoneSays(Self.said)
        #expect(try await eventually { try await h.replies().count == 1 })
        let placed = h.rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg")
        // Mutant: `TimedBrain` without `prepare`, which reaches the protocol's empty default.
        #expect(try Data(contentsOf: placed) == Self.bytes)
        #expect(h.rig.inputs.last?.contains("kept at \(placed.path) (5 bytes)]") == true)
        #expect(await eventually { (try? await h.db.fetch(TurnAttachment.recordID(nonce: Self.nonce))) == nil })
        await hub.turnOff()
    }

    @Test func aFileThatNeverCameIsSaidSoToTheMind() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        let brain = NativeBrain(configuration)
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        _ = try await brain.answer(request(person))
        let input = try #require(rig.inputs.first)
        // The phone's line stands as written, and the line under it says why the file is not here.
        #expect(input.contains("/home/topo/shared/\(Self.nonce)/IMG_0022.jpeg (5 bytes)]\n[It is not on this Mac: no copy of it came with the turn."))
        await brain.shutdown()
    }

    /// The person attached a picture, then said more before the Mac answered: the picture's turn is
    /// told as context, and its path is this Mac's too.
    @Test func aFileOnATurnToldAsContextIsBroughtToo() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        let brain = NativeBrain(configuration)
        let picture = turn("phone", 1, .person, Self.said)
        let more = turn("phone", 2, .person, "and the one behind it?", parents: [picture.ref])
        await brain.prepare([more], context: [picture])
        _ = try await brain.answer(request(more, context: [picture]))
        let placed = rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg")
        #expect(try Data(contentsOf: placed) == Self.bytes)
        let input = try #require(rig.inputs.first)
        #expect(input.contains("kept at \(placed.path) (5 bytes)]"))
        #expect(!input.contains("/home/topo/"))
        await brain.shutdown()
    }

    /// A pass stopped while the file comes places nothing in the mind's home.
    @Test func aPassStoppedWhileTheFileComesPlacesNothing() async throws {
        let rig = try Rig()
        let gate = AsyncStream<Void>.makeStream()
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { _ in
            for await _ in gate.stream {}
            return .file(Self.bytes)
        }
        let brain = NativeBrain(configuration)
        let person = turn("phone", 1, .person, Self.said)
        let pass = Task { await brain.prepare([person], context: []) }
        try await Task.sleep(for: .milliseconds(50))
        pass.cancel()
        gate.continuation.finish()
        await pass.value
        #expect(!FileManager.default.fileExists(atPath: rig.work.appending(path: "shared/\(Self.nonce)").path))
        await brain.shutdown()
    }

    /// Once a reply over the file is in the log its record goes, since every device's feed downloads
    /// it while it stands; the turn asked again finds the file in the mind's home.
    @Test func theRecordGoesOnceTheReplyLandsAndTheHomesCopyServesAfter() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        configuration.attachmentsDone = { (try? await database.delete($0.map(TurnAttachment.recordID(nonce:)))) != nil }
        let brain = NativeBrain(configuration)
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        let asked = request(person)
        let reply = try await brain.answer(asked)
        // Nothing goes before the reply is in the log.
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) != nil)
        await brain.landed(turn("mac-hub", 1, .assistant, reply.text, parents: [person.ref]), nonce: asked.nonce)
        for _ in 0..<200 where try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil)
        // A fresh brain, as after a relaunch, asked of the same turn: the home's copy, not "no copy came".
        let again = NativeBrain(configuration)
        await again.prepare([person], context: [])
        _ = try await again.answer(request(person))
        let placed = rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg")
        #expect(rig.inputs.last?.contains("kept at \(placed.path) (5 bytes)]") == true)
        await brain.shutdown()
        await again.shutdown()
    }

    /// The delete is asked for once per record, and a reply landing never waits on it: a delete
    /// that does not return still leaves the ledger's input settled.
    @Test func aDeleteThatNeverReturnsHoldsNothingAndIsAskedOnce() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let asks = Counter()
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        configuration.attachmentsDone = { _ in
            asks.add()
            try? await Task.sleep(for: .seconds(3600))
            return true
        }
        let brain = NativeBrain(configuration)
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        let asked = request(person)
        let reply = try await brain.answer(asked)
        let landed = turn("mac-hub", 1, .assistant, reply.text, parents: [person.ref])
        await brain.landed(landed, nonce: asked.nonce)
        await brain.landed(landed, nonce: asked.nonce)
        for _ in 0..<200 where asks.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(asks.value == 1)
        #expect(await brain.owed() == nil)
        await brain.shutdown()
    }

    @Test func aStoreThatDoesNotAnswerIsToldApartFromAFileNeverSent() async throws {
        let line = try #require(AttachmentLine.find(in: Self.said))
        let work = try scratch()
        struct Down: Error {}
        let outcome = await MindAttachments.bring(line, under: work) { _ in throw Down() }
        #expect(outcome == .unreachable)
        #expect(MindAttachments.words(Self.said, line: line, outcome: outcome).hasSuffix("[It is not on this Mac: iCloud did not answer when this Mac asked for it.]"))
    }

    @Test func aBrainWithNoFetchGivesTheWordsAsWritten() async throws {
        let rig = try Rig()
        let brain = rig.brain()
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        _ = try await brain.answer(request(person))
        #expect(rig.inputs == [Self.said])
        await brain.shutdown()
    }

    @Test func placingFollowsNoLinkTheMindMade() throws {
        let work = try scratch()
        let elsewhere = try scratch()
        try FileManager.default.createSymbolicLink(at: work.appending(path: "shared"), withDestinationURL: elsewhere)
        #expect(MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    @Test func placingWritesNothingOverAFileOfTheMinds() throws {
        let work = try scratch()
        let folder = work.appending(path: "shared/\(Self.nonce)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "a.jpeg"))
        #expect(MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work) == nil)
        #expect(try Data(contentsOf: folder.appending(path: "a.jpeg")) == Data("mine".utf8))
        // The same bytes already there are an earlier pass's: the answer, and written again by nobody.
        let again = MindAttachments.place(Data("mine".utf8), nonce: Self.nonce, name: "a.jpeg", under: work)
        #expect(again == folder.appending(path: "a.jpeg").path)
        // Nothing half-written is left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.jpeg"])
    }

    @Test func placingRefusesANameOrNonceThatIsAPath() throws {
        let work = try scratch()
        #expect(MindAttachments.place(Self.bytes, nonce: "..", name: "a", under: work) == nil)
        #expect(MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "../a", under: work) == nil)
        #expect(MindAttachments.place(Self.bytes, nonce: Self.nonce, name: ".hidden", under: work) == nil)
    }
}
