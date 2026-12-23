import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import TopoTools
@testable import TopoMind

/// Review Focus 11 of docs/plans/preview-in-app.md: the hub takes only its own call's pictures,
/// saved by the phone the call went to, places them in the mind's home and deletes them, and its
/// sweep lets go of nothing but a preview's picture past its hour.
@Suite(.serialized) struct HubPreviewTests {
    static let hub = DeviceID("mac-test")
    static let phone = Device(id: DeviceID("phone-test"), name: "Phone", kind: .phone, publicKey: "",
                              registeredAt: Date(), seenAt: Date())
    static let other = DeviceID("phone-other")
    static let call = "0badf00d-0000-4000-8000-00000000c0de"

    let work: URL
    init() throws {
        work = FileManager.default.temporaryDirectory.appending(path: "hub-preview-\(UUID().uuidString)")
            .resolvingSymlinksInPath().appending(path: "home")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    /// The hub's previews over `database`, whose call to the phone runs `phone` (which may save
    /// records, as the phone's `widget preview` does) and answers `text` as call `id`.
    func previews(_ database: InMemoryRecordDatabase, id: String = Self.call, status: Int64 = 0,
                  phone: @escaping @Sendable () async throws -> String) -> HubPreviews {
        HubPreviews(hub: Self.hub, database: database, devices: { [Self.phone] }, work: work, call: { argv, target in
            #expect(argv.prefix(2) == ["widget", "preview"])
            #expect(target == Self.phone.id)
            var answered = RemoteCall(id: id, target: target, caller: Self.hub, argv: argv, expiresAt: Date().addingTimeInterval(45))
            answered.state = .done
            answered.status = status
            answered.text = try await phone()
            return answered
        })
    }

    static func line(_ n: Int, call: String = call) -> String {
        "\(PreviewImages.recordID(call: call, n: n).name) | Home Screen, small · 170×170 pt · light"
    }

    /// A call the phone never took, or took and did not answer, is said as that, with its own
    /// status. Mutant: the two answered alike.
    @Test func aCallThePhoneDidNotAnswerIsSaid() async throws {
        let cases: [(RemoteCalls.Failure, Int32, String)] = [
            (.unclaimed, ToolReply.unreachable, "topo: Phone did not pick the call up within 45 s, so nothing was drawn. It runs at once while Topo is open on the phone.\n"),
            (.unanswered, ToolReply.timedOut, "topo: Phone took the call and did not answer; any picture it drew is let go within the hour\n"),
            (.busy, ToolReply.failed, "topo: Phone is still on the call before this one; try again in a moment\n"),
        ]
        for (failure, status, text) in cases {
            let reply = await previews(InMemoryRecordDatabase()) { throw failure }.preview(["demo", "{}"])
            #expect(reply.status == status && reply.text == text)
        }
    }

    /// Mutant: the record left in place after the picture is written, or the path printed without
    /// the picture placed.
    @Test func placesThePhonesPicturesAndDeletesThem() async throws {
        let database = InMemoryRecordDatabase()
        let one = ReplyPicturesTests.png(4, 4), two = ReplyPicturesTests.png(6, 6)
        let reply = await previews(database) {
            try await PreviewImages.save(call: Self.call, n: 1, data: one, by: Self.phone.id, to: database)
            try await PreviewImages.save(call: Self.call, n: 2, data: two, by: Self.phone.id, to: database)
            return ["preview: demo: nothing was set", Self.line(1), Self.line(2)].joined(separator: "\n") + "\n"
        }.preview(["demo", "{}"])
        #expect(reply.status == 0)
        let lines = reply.text.split(separator: "\n").map(String.init)
        let folder = work.appending(path: HubPreviews.folder).appending(path: Self.call)
        #expect(lines[1] == "\(HubPreviews.folder)/\(Self.call)/1.png | Home Screen, small · 170×170 pt · light",
                "the path is not printed from the working directory")
        let placed = try (1...2).map { try Data(contentsOf: folder.appending(path: "\($0).png")) }
        #expect(placed == [one, two])
        #expect(lines.last == HubPreviews.showThem)
        for n in 1...2 {
            let left = try await database.fetch(PreviewImages.recordID(call: Self.call, n: n))
            #expect(left == nil)
        }
    }

    /// Mutant: the device check or the name check taken out of `PreviewImages.fetch`, or the ID
    /// read from the answer's words rather than made from the call's id.
    @Test func takesNoPictureThatIsNotTheCalls() async throws {
        let database = InMemoryRecordDatabase()
        let picture = ReplyPicturesTests.png(4, 4)
        let elsewhere = "feedface-0000-4000-8000-00000000c0de"
        let reply = await previews(database) {
            // 1: saved by another phone. 2: named for another picture. 3: another call's, named in the words.
            try await PreviewImages.save(call: Self.call, n: 1, data: picture, by: Self.other, to: database)
            _ = try await database.save([Record(type: TurnAttachment.recordType, id: PreviewImages.recordID(call: Self.call, n: 2), fields: [
                "name": .string(PreviewImages.name(call: Self.call, n: 1)), "file": .assets([picture]),
                "device": .string(Self.phone.id.rawValue), "at": .date(Date()),
            ])])
            try await PreviewImages.save(call: elsewhere, n: 1, data: picture, by: Self.phone.id, to: database)
            _ = try await database.save([Record(type: TurnAttachment.recordType, id: TurnAttachment.recordID(nonce: "abc"), fields: [
                "name": .string("a.png"), "file": .assets([picture]), "device": .string(Self.phone.id.rawValue), "at": .date(Date()),
            ])])
            return [Self.line(1), Self.line(2), Self.line(1, call: elsewhere)].joined(separator: "\n") + "\n"
        }.preview(["demo", "{}"])
        let folder = work.appending(path: HubPreviews.folder).path
        let placed = FileManager.default.fileExists(atPath: folder)
            ? try FileManager.default.subpathsOfDirectory(atPath: folder).filter { $0.hasSuffix(".png") } : []
        #expect(placed.isEmpty, "a picture not the call's was placed")
        #expect(!reply.text.contains(HubPreviews.showThem))
        #expect(reply.text.contains(Self.line(1, call: elsewhere)), "another call's line was rewritten")
        // The other call's picture and the turn's attachment are left as they were.
        let others = try await database.fetch(PreviewImages.recordID(call: elsewhere, n: 1))
        #expect(others != nil)
        let turns = try await database.fetch(TurnAttachment.recordID(nonce: "abc"))
        #expect(turns != nil)
    }

    /// Mutant: the hourly sweep not sweeping previews (`keepSweeping`).
    @Test func theHourlySweepTakesPreviews() async throws {
        let database = InMemoryRecordDatabase()
        let now = Date()
        let old = PreviewImages.recordID(call: Self.call, n: 1)
        _ = try await database.save([Record(type: TurnAttachment.recordType, id: old, fields: [
            "name": .string(old.name), "file": .assets([ReplyPicturesTests.png(4, 4)]), "device": .string("phone-test"),
            "at": .date(now.addingTimeInterval(-PreviewImages.retention - 60)),
        ])])
        let pictures = ReplyPictures(root: work, database: database, zone: database, device: Self.hub, now: { now })
        await pictures.keepSweeping(pause: { _ in throw CancellationError() })
        let left = try await database.fetch(old)
        #expect(left == nil, "the hourly sweep left a preview past its hour")
    }

    /// Mutant: the sweep's prefix check taken out, or its retention read as the reply pictures' day.
    @Test func theSweepLetsGoOnlyAPreviewPastItsHour() async throws {
        let database = InMemoryRecordDatabase()
        let now = Date()
        let picture = ReplyPicturesTests.png(4, 4)
        func saved(_ id: String, at: Date) async throws {
            _ = try await database.save([Record(type: TurnAttachment.recordType, id: RecordID(id), fields: [
                "name": .string(id), "file": .assets([picture]), "device": .string("phone-test"), "at": .date(at),
            ])])
        }
        let old = PreviewImages.recordID(call: Self.call, n: 1).name
        let fresh = PreviewImages.recordID(call: Self.call, n: 2).name
        try await saved(old, at: now.addingTimeInterval(-PreviewImages.retention - 60))
        try await saved(fresh, at: now.addingTimeInterval(-PreviewImages.retention + 60))
        try await saved(ReplyImageSources.prefix + "n-1", at: now.addingTimeInterval(-2 * PreviewImages.retention))
        try await saved("attachment/abc", at: now.addingTimeInterval(-2 * PreviewImages.retention))
        let pictures = ReplyPictures(root: work, database: database, zone: database, device: Self.hub, now: { now })
        let gone = await pictures.sweep(prefix: PreviewImages.prefix, retention: PreviewImages.retention)
        #expect(gone == 1)
        let gotOld = try await database.fetch(RecordID(old))
        #expect(gotOld == nil)
        for kept in [fresh, ReplyImageSources.prefix + "n-1", "attachment/abc"] {
            let gotKept = try await database.fetch(RecordID(kept))
            #expect(gotKept != nil, "\(kept) was let go")
        }
    }

    /// A call the phone never took, or took and did not answer, places nothing and says so.
    @Test func aCallNotAnsweredPlacesNothing() async throws {
        let database = InMemoryRecordDatabase()
        let unanswered = HubPreviews(hub: Self.hub, database: database, devices: { [Self.phone] }, work: work,
                                     call: { _, _ in throw RemoteCalls.Failure.unanswered })
        let reply = await unanswered.preview(["demo", "{}"])
        #expect(reply.status == ToolReply.timedOut)
        #expect(reply.text.contains("let go within the hour"))
        let none = HubPreviews(hub: Self.hub, database: database, devices: { [] }, work: work, call: { _, _ in
            Issue.record("a call with no phone to take it")
            throw RemoteCalls.Failure.unclaimed
        })
        #expect(await none.preview(["demo", "{}"]).status == ToolReply.failed)
    }
}
