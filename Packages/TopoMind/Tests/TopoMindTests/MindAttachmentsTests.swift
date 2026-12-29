import Darwin
import Foundation
import os
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// A file attached on the phone reaches the mind on the Mac: the phone's record (`TurnAttachment`)
/// is fetched, placed in the mind's home, and the words the mind is given name that path (#859).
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

    /// A turn told as context whose file did not come is said so too, so the mind is never handed
    /// a path in the phone's guest with nothing to say it is not here.
    @Test func aContextTurnsFileThatNeverCameIsSaidSo() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let brain = NativeBrain(configured(rig, database))
        let picture = turn("phone", 1, .person, Self.said)
        let more = turn("phone", 2, .person, "and the one behind it?", parents: [picture.ref])
        await brain.prepare([more], context: [picture])
        _ = try await brain.answer(request(more, context: [picture]))
        let input = try #require(rig.inputs.first)
        #expect(input.contains("/home/topo/shared/\(Self.nonce)/IMG_0022.jpeg (5 bytes)]\n[It is not on this Mac: no copy of it came with the turn."))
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
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil })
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
        let asks = Marks()
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        configuration.attachmentsDone = { _ in
            asks.add("delete")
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
        #expect(await eventually { !asks.all.isEmpty })
        #expect(asks.all.count == 1)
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
        #expect(try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    @Test func placingWritesNothingOverAFileOfTheMinds() throws {
        let work = try scratch()
        let folder = work.appending(path: "shared/\(Self.nonce)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: folder.appending(path: "a.jpeg"))
        #expect(try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work) == nil)
        #expect(try Data(contentsOf: folder.appending(path: "a.jpeg")) == Data("mine".utf8))
        // The same bytes already there are an earlier pass's: the answer, and written again by nobody.
        let again = try MindAttachments.place(Data("mine".utf8), nonce: Self.nonce, name: "a.jpeg", under: work)
        #expect(again?.0 == folder.appending(path: "a.jpeg").path)
        // Nothing half-written is left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["a.jpeg"])
    }

    @Test func placingRefusesANameOrNonceThatIsAPath() throws {
        let work = try scratch()
        #expect(try MindAttachments.place(Self.bytes, nonce: "..", name: "a", under: work) == nil)
        #expect(try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "../a", under: work) == nil)
        #expect(try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: ".hidden", under: work) == nil)
    }

    /// A call cancelled while it waited or wrote leaves nothing under the name, and no part file.
    @Test func placingCancelledLeavesNothing() throws {
        let work = try scratch()
        let cancellation = Cancellation()
        cancellation.cancel()
        #expect(throws: CancellationError.self) {
            try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work, cancellation: cancellation)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.appending(path: "shared/\(Self.nonce)").path).isEmpty)
    }

    /// Cancelled once the file is written and before it is renamed: nothing under the name.
    @Test func placingCancelledMidWriteLeavesNothing() throws {
        let work = try scratch()
        let cancellation = Cancellation()
        #expect(throws: CancellationError.self) {
            try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work, cancellation: cancellation) { step in
                if step == .written { cancellation.cancel() }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.appending(path: "shared/\(Self.nonce)").path).isEmpty)
    }

    /// A file put at the name between the rename and the look after it is not the one written:
    /// refused, so no copy of it is recorded as the turn's.
    @Test func placingRefusesAFileSwappedInAfterTheRename() throws {
        let work = try scratch()
        let folder = work.appending(path: "shared/\(Self.nonce)")
        let placed = try MindAttachments.place(Self.bytes, nonce: Self.nonce, name: "a.jpeg", under: work) { step in
            guard step == .renamed else { return }
            try? FileManager.default.removeItem(at: folder.appending(path: "a.jpeg"))
            try? Data("other".utf8).write(to: folder.appending(path: "a.jpeg"))
        }
        #expect(placed == nil)
    }

    func configured(_ rig: Rig, _ database: InMemoryRecordDatabase, done: (@Sendable ([String]) async -> Bool)? = nil) -> NativeBrain.Configuration {
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.attachments = { try await TurnAttachment.fetch($0, from: database) }
        configuration.attachmentsDone = done ?? { (try? await database.delete($0.map(TurnAttachment.recordID(nonce:)))) != nil }
        return configuration
    }

    var placed: String { "shared/\(Self.nonce)/IMG_0022.jpeg" }

    /// A file of other bytes standing at the name before the record came is not the file: the mind
    /// is told it could not be placed, and the record is not let go.
    @Test func aFileOfOtherBytesAtTheNameIsNotTakenAndTheRecordStays() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let folder = rig.work.appending(path: "shared/\(Self.nonce)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("other".utf8).write(to: folder.appending(path: "IMG_0022.jpeg"))
        let brain = NativeBrain(configured(rig, database))
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        let asked = request(person)
        let reply = try await brain.answer(asked)
        #expect(rig.inputs.last?.hasSuffix("[It is not on this Mac: it came, and could not be written into this Mac's home.]") == true)
        await brain.landed(turn("mac-hub", 1, .assistant, reply.text, parents: [person.ref]), nonce: asked.nonce)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) != nil)
        #expect(try Data(contentsOf: folder.appending(path: "IMG_0022.jpeg")) == Data("other".utf8))
        await brain.shutdown()
    }

    /// The home's copy is the file only while it is the copy placed: taken away before its record
    /// went, it is fetched again; taken away after, the mind is told it is gone.
    @Test func aCopyTakenFromTheHomeIsFetchedAgainOrSaidGone() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let brain = NativeBrain(configured(rig, database))
        let person = turn("phone", 1, .person, Self.said)
        let file = rig.work.appending(path: placed)
        await brain.prepare([person], context: [])
        try FileManager.default.removeItem(at: file)
        await brain.prepare([person], context: [])
        #expect(try Data(contentsOf: file) == Self.bytes)
        let asked = request(person)
        let reply = try await brain.answer(asked)
        await brain.landed(turn("mac-hub", 1, .assistant, reply.text, parents: [person.ref]), nonce: asked.nonce)
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil })
        // Released, then changed by the mind: not the file any more.
        #expect(await eventually { (try? MindLedger.load(rig.config.appending(path: "mind.json")))?.files?[Self.nonce]?.released == true })
        try Data("edited".utf8).write(to: file)
        let forgot = NativeBrain(configured(rig, database))
        await forgot.prepare([person], context: [])
        _ = try await forgot.answer(request(person))
        #expect(rig.inputs.last?.hasSuffix("[It is not on this Mac any more: the copy this Mac kept of it is gone from its home or was changed.]") == true)
        await brain.shutdown()
        await forgot.shutdown()
    }

    /// A removal that failed is the ledger's to ask again: at the next reply, whichever turn it
    /// answers, and after a relaunch.
    @Test func aRemovalThatFailedIsAskedAgainAtTheNextReplyAndAfterARelaunch() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let asks = Marks()
        let refuse: @Sendable ([String]) async -> Bool = { nonces in asks.add(nonces.joined(separator: ",")); return false }
        let brain = NativeBrain(configured(rig, database, done: refuse))
        let person = turn("phone", 1, .person, Self.said)
        await brain.prepare([person], context: [])
        let asked = request(person)
        let reply = try await brain.answer(asked)
        let answer = turn("mac-hub", 1, .assistant, reply.text, parents: [person.ref])
        await brain.landed(answer, nonce: asked.nonce)
        #expect(await eventually { asks.all.count == 1 })
        // An ordinary turn after it: its reply asks again for the record still owed.
        try await Task.sleep(for: .milliseconds(100))
        let ordinary = turn("phone", 2, .person, "thanks", parents: [answer.ref])
        await brain.prepare([ordinary], context: [person, answer])
        let second = request(ordinary, context: [person, answer])
        let thanks = try await brain.answer(second)
        await brain.landed(turn("mac-hub", 2, .assistant, thanks.text, parents: [ordinary.ref]), nonce: second.nonce)
        #expect(await eventually { asks.all.count == 2 })
        #expect(asks.all == [Self.nonce, Self.nonce])
        await brain.shutdown()
        // Relaunched: what is owed is on disk, and the next reply asks it.
        let again = NativeBrain(configured(rig, database))
        let third = turn("phone", 3, .person, "bye", parents: [ordinary.ref])
        let context = [person, answer, ordinary, turn("mac-hub", 2, .assistant, thanks.text, parents: [ordinary.ref])]
        await again.prepare([third], context: context)
        let bye = request(third, context: context)
        let said = try await again.answer(bye)
        await again.landed(turn("mac-hub", 3, .assistant, said.text, parents: [third.ref]), nonce: bye.nonce)
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil })
        await again.shutdown()
    }

    /// A resumed conversation is told every turn it has not seen, more than a fresh one's forty:
    /// the file on the oldest of them is brought too.
    @Test func aFileOnTheOldestOfManyUnseenTurnsIsBrought() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let brain = NativeBrain(configured(rig, database))
        let first = turn("phone", 1, .person, "hello")
        let asked = request(first)
        let hello = try await brain.answer(asked)
        let answer = turn("mac-hub", 1, .assistant, hello.text, parents: [first.ref])
        await brain.landed(answer, nonce: asked.nonce)
        var context = [first, answer, turn("phone", 2, .person, Self.said, parents: [answer.ref])]
        for sequence in 3...(Int64(NativeBrain.contextLimit) + 2) {
            context.append(turn("phone", sequence, .person, "more \(sequence)", parents: [context.last!.ref]))
        }
        let last = turn("phone", Int64(NativeBrain.contextLimit) + 3, .person, "well?", parents: [context.last!.ref])
        await brain.prepare([last], context: context)
        _ = try await brain.answer(request(last, context: context))
        let input = try #require(rig.inputs.last)
        #expect(input.contains("kept at \(rig.work.appending(path: placed).path) (5 bytes)]"))
        #expect(!input.contains("/home/topo/"))
        await brain.shutdown()
    }

    /// A conversation Claude Code no longer has starts fresh, told turns the old one had seen: a
    /// file on one of those is brought though the old conversation was told the phone's words.
    @Test func aFreshConversationAfterOneWasLostIsGivenItsSeenTurnsFiles() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let picture = turn("phone", 1, .person, Self.said)
        let asked = request(picture)
        let answer: Turn
        do {
            // A brain with nothing to fetch with: the conversation is told the phone's words.
            let brain = rig.brain()
            let reply = try await brain.answer(asked)
            answer = turn("mac-hub", 1, .assistant, reply.text, parents: [picture.ref])
            await brain.landed(answer, nonce: asked.nonce)
            await brain.shutdown()
        }
        try FileManager.default.removeItem(at: rig.config.appending(path: "fake-sessions"))
        let brain = NativeBrain(configured(rig, database))
        let next = turn("phone", 2, .person, "and?", parents: [answer.ref])
        await brain.prepare([next], context: [picture, answer])
        _ = try await brain.answer(request(next, context: [picture, answer]))
        let input = try #require(rig.inputs.last)
        #expect(input.hasPrefix("[The conversation so far"))
        #expect(input.contains("kept at \(rig.work.appending(path: placed).path) (5 bytes)]"))
        await brain.shutdown()
    }

    /// A fresh conversation counts the history it was not told as seen: a file on a turn it was
    /// not told keeps its record when the reply lands.
    @Test func aFileOnATurnAFreshConversationWasNotToldKeepsItsRecord() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let brain = NativeBrain(configured(rig, database))
        let first = turn("phone", 1, .person, "hello")
        let asked = request(first)
        let hello = try await brain.answer(asked)
        let answer = turn("mac-hub", 1, .assistant, hello.text, parents: [first.ref])
        await brain.landed(answer, nonce: asked.nonce)
        var context = [first, answer, turn("phone", 2, .person, Self.said, parents: [answer.ref])]
        for sequence in 3...(Int64(NativeBrain.contextLimit) + 2) {
            context.append(turn("phone", sequence, .person, "more \(sequence)", parents: [context.last!.ref]))
        }
        let last = turn("phone", Int64(NativeBrain.contextLimit) + 3, .person, "well?", parents: [context.last!.ref])
        // Prepared for the conversation as it stands; Claude Code no longer has it when asked.
        await brain.prepare([last], context: context)
        await brain.shutdown()
        try FileManager.default.removeItem(at: rig.config.appending(path: "fake-sessions"))
        let again = NativeBrain(configured(rig, database))
        await again.prepare([last], context: context)
        let ask = request(last, context: context)
        let reply = try await again.answer(ask)
        let input = try #require(rig.inputs.last)
        #expect(input.hasPrefix("[The conversation so far"))
        #expect(!input.contains("IMG_0022.jpeg"), "the picture's turn is past the fresh conversation's 40")
        await again.landed(turn("mac-hub", 2, .assistant, reply.text, parents: [last.ref]), nonce: ask.nonce)
        try await Task.sleep(for: .milliseconds(200))
        // Mutant: released by `seen`, which the fresh conversation's covers include.
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) != nil)
        await again.shutdown()
    }

    /// A ledger written before there were files reads, rather than stopping the mind.
    @Test func aLedgerWithNoFilesReads() throws {
        let work = try scratch()
        let url = work.appending(path: "mind.json")
        try Data(#"{"session":"s","seen":{"runs":{}}}"#.utf8).write(to: url)
        let ledger = try MindLedger.load(url)
        #expect(ledger.session == "s")
        #expect(ledger.files == nil)
    }

    func ledger(_ rig: Rig) -> MindLedger? { try? MindLedger.load(rig.config.appending(path: "mind.json")) }

    @Test func anInputLeftUnresolvedThatNamedTheFileLetsItsRecordGoOnceTheNextReplyLands() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let said = "FAIL " + Self.said
        let line = try #require(AttachmentLine.find(in: said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let brain = NativeBrain(configured(rig, database))
        let p1 = turn("phone", 1, .person, said)
        await brain.prepare([p1], context: [])
        await #expect(throws: (any Error).self) { _ = try await brain.answer(request(p1)) }
        #expect(ledger(rig)?.pending?.state == .unresolved)
        #expect(ledger(rig)?.pending?.files == [Self.nonce])
        let p2 = turn("phone", 2, .person, "again", parents: [p1.ref])
        await brain.prepare([p2], context: [p1])
        let asked = request(p2, context: [p1])
        let reply = try await brain.answer(asked)
        await brain.landed(turn("mac-hub", 2, .assistant, reply.text, parents: [p2.ref]), nonce: asked.nonce)
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil })
        await brain.shutdown()
    }

    @Test func aDeleteOwedForACopyThatIsPlacedAgainIsStillAsked() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let asks = Marks()
        let brain = NativeBrain(configured(rig, database, done: { nonces in
            asks.add(nonces.joined(separator: ","))
            if asks.all.count == 1 { return false }
            return (try? await database.delete(nonces.map(TurnAttachment.recordID(nonce:)))) != nil
        }))
        let p1 = turn("phone", 1, .person, Self.said)
        await brain.prepare([p1], context: [])
        let asked = request(p1)
        let reply = try await brain.answer(asked)
        let a1 = turn("mac-hub", 1, .assistant, reply.text, parents: [p1.ref])
        await brain.landed(a1, nonce: asked.nonce)
        #expect(await eventually { asks.all.count == 1 })
        #expect(await eventually { ledger(rig)?.files?[Self.nonce]?.told == true })
        // The mind moved its copy away, so the next pass places the file again.
        try FileManager.default.removeItem(at: rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg"))
        let p2 = turn("phone", 2, .person, "more", parents: [a1.ref])
        await brain.prepare([p2], context: [p1, a1])
        #expect(FileManager.default.fileExists(atPath: rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg").path))
        let ask = request(p2, context: [p1, a1])
        let r = try await brain.answer(ask)
        await brain.landed(turn("mac-hub", 2, .assistant, r.text, parents: [p2.ref]), nonce: ask.nonce)
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil })
        #expect(asks.all.count == 2)
        await brain.shutdown()
    }

    @Test func aContextTurnToldAfterAnUnresolvedInputMovedTheSessionIsBrought() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let line = try #require(AttachmentLine.find(in: Self.said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let brain = NativeBrain(configured(rig, database))
        let a = turn("phone", 1, .person, "FAIL hello")
        await brain.prepare([a], context: [])
        await #expect(throws: (any Error).self) { _ = try await brain.answer(request(a)) }
        #expect(ledger(rig)?.pending?.state == .unresolved)
        #expect(ledger(rig)?.session == nil)
        #expect(ledger(rig)?.pending?.session != nil)
        // The picture's turn is older than the last `contextLimit` turns a fresh conversation is told.
        var context = [a, turn("phone", 2, .person, Self.said, parents: [a.ref])]
        for n in Int64(3)...Int64(NativeBrain.contextLimit + 3) {
            context.append(turn("phone", n, .person, "elsewhere \(n)", parents: [context.last!.ref]))
        }
        let b = turn("phone", Int64(NativeBrain.contextLimit + 4), .person, "well?", parents: [context.last!.ref])
        await brain.prepare([b], context: context)
        _ = try await brain.answer(request(b, context: context))
        let placed = rig.work.appending(path: "shared/\(Self.nonce)/IMG_0022.jpeg")
        #expect(try Data(contentsOf: placed) == Self.bytes)
        let input = try #require(rig.inputs.last)
        #expect(input.contains("kept at \(placed.path) (5 bytes)]"))
        #expect(!input.contains("/home/topo/"))
        await brain.shutdown()
    }

    @Test func aRecordTheStoreWillNotLetGoHoldsNoOtherBack() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let other = "0a1b2c3d-0000-4000-8000-00000000beef"
        let otherSaid = "and this\n\n[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(other)/IMG_0023.jpeg (5 bytes)]"
        for said in [Self.said, otherSaid] {
            let line = try #require(AttachmentLine.find(in: said))
            try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        }
        let refusals = OSAllocatedUnfairLock(initialState: 1)
        let brain = NativeBrain(configured(rig, database, done: { nonces in
            if nonces.contains(Self.nonce), refusals.withLock({ n in defer { n -= 1 }; return n > 0 }) { return false }
            return (try? await database.delete(nonces.map(TurnAttachment.recordID(nonce:)))) != nil
        }))
        // One input tells both: the first turn as context, the second as the one answered.
        let p1 = turn("phone", 1, .person, Self.said)
        let p2 = turn("phone", 2, .person, otherSaid, parents: [p1.ref])
        await brain.prepare([p2], context: [p1])
        let asked = request(p2, context: [p1])
        let reply = try await brain.answer(asked)
        let a2 = turn("mac-hub", 2, .assistant, reply.text, parents: [p2.ref])
        await brain.landed(a2, nonce: asked.nonce)
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: other)) == nil })
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) != nil)
        let p3 = turn("phone", 3, .person, "more", parents: [a2.ref])
        await brain.prepare([p3], context: [p1, p2, a2])
        let ask = request(p3, context: [p1, p2, a2])
        let r = try await brain.answer(ask)
        await brain.landed(turn("mac-hub", 3, .assistant, r.text, parents: [p3.ref]), nonce: ask.nonce)
        #expect(try await eventually { try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) == nil })
        await brain.shutdown()
    }

    @Test func aFirstInputCutOffBeforeItsSessionWasKnownKeepsItsRecord() async throws {
        let rig = try Rig()
        let database = InMemoryRecordDatabase()
        let said = Self.said + "\n\nHANG"
        let line = try #require(AttachmentLine.find(in: said))
        try await TurnAttachment.save(line, data: Self.bytes, by: DeviceID("phone"), to: database)
        let brain = NativeBrain(configured(rig, database))
        let p1 = turn("phone", 1, .person, said)
        await brain.prepare([p1], context: [])
        let asking = Task { try await brain.answer(request(p1)) }
        #expect(await eventually { ledger(rig)?.pending?.state == .received })
        #expect(await brain.cutTurnInFlight())
        _ = try? await asking.value
        #expect(ledger(rig)?.pending?.session == nil)
        let p2 = turn("phone", 2, .person, "again", parents: [p1.ref])
        await brain.prepare([p2], context: [p1])
        let ask = request(p2, context: [p1])
        let reply = try await brain.answer(ask)
        await brain.landed(turn("mac-hub", 2, .assistant, reply.text, parents: [p2.ref]), nonce: ask.nonce)
        try await Task.sleep(for: .seconds(1))
        #expect(try await database.fetch(TurnAttachment.recordID(nonce: Self.nonce)) != nil)
        #expect(ledger(rig)?.files?[Self.nonce]?.told == nil)
        await brain.shutdown()
    }
}
