import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import TopoCore
import TopoCoreTesting
import UniformTypeIdentifiers
@testable import TopoMind

/// A hub reply's pictures (#989): read from beneath the mind's home and nowhere else, before the
/// reply is appended; saved beside it only when this Mac wrote it; stopped by a stop; let go
/// past their retention, and nothing else let go.
@Suite(.serialized) struct ReplyPicturesTests {
    static let mac = DeviceID("mac")
    static let nonce = "answer/" + String(repeating: "c", count: 64)

    /// A PNG of `width` × `height`, with alpha or without.
    static func png(_ width: Int, _ height: Int, alpha: Bool = false) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: info)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    struct Home {
        let root: URL
        let home: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "topo-pictures-\(UUID().uuidString)")
                .resolvingSymlinksInPath()
            home = root.appending(path: "home")
            try FileManager.default.createDirectory(at: home.appending(path: "charts"), withIntermediateDirectories: true)
        }
        func write(_ data: Data, _ path: String) throws {
            let url = home.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func read(_ path: String) -> Data? { HomeImage.read(path, under: home, limit: ReplyPictures.byteLimit) }
    }

    func reply(_ text: String, by device: DeviceID = mac) -> Turn {
        turn(device.rawValue, 7, .assistant, text)
    }

    func allPictures(_ db: InMemoryRecordDatabase) async throws -> [Record] {
        let ids = try await db.records(ofType: TurnAttachment.recordType).map(\.id)
        return try await db.fetch(ids).values.sorted { $0.id.name < $1.id.name }
    }

    func settle(_ pictures: ReplyPictures) async throws {
        for _ in 0..<500 where await pictures.isSaving { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: - The read

    @Test func readsNothingOutsideTheHome() throws {
        let h = try Home()
        let png = Self.png(4, 4)
        try h.write(png, "charts/a.png")
        // What is read: a nested file, by its absolute path or from the home.
        #expect(h.read(h.home.appending(path: "charts/a.png").path) == png)
        #expect(h.read("charts/a.png") == png)
        // A `.` component is passed over.
        #expect(h.read("./charts/a.png") == png)
        #expect(h.read("charts/./a.png") == png)
        // A link at the file, at a folder on the way, and at the home itself.
        try FileManager.default.createSymbolicLink(atPath: h.home.appending(path: "link.png").path,
                                                   withDestinationPath: h.home.appending(path: "charts/a.png").path)
        try FileManager.default.createSymbolicLink(atPath: h.home.appending(path: "via").path,
                                                   withDestinationPath: h.home.appending(path: "charts").path)
        #expect(h.read("link.png") == nil)
        #expect(h.read("via/a.png") == nil)
        let linkedHome = h.root.appending(path: "linked-home")
        try FileManager.default.createSymbolicLink(atPath: linkedHome.path, withDestinationPath: h.home.path)
        #expect(HomeImage.read("charts/a.png", under: linkedHome, limit: ReplyPictures.byteLimit) == nil)
        // Paths that leave it, as written or as the reply's percent escapes read.
        let sibling = h.root.appending(path: "home2")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try png.write(to: sibling.appending(path: "b.png"))
        try png.write(to: h.root.appending(path: "outside.png"))
        for path in ["~/charts/a.png", "/etc/hosts", "../outside.png", "charts/../../outside.png", ".",
                     "charts//a.png", sibling.appending(path: "b.png").path, h.root.appending(path: "outside.png").path, ""] {
            #expect(h.read(path) == nil, "\(path)")
        }
        guard case .file(let decoded) = ReplyImageSources.place(ofImage: "%2E%2E/outside.png") else {
            Issue.record("not a path"); return
        }
        #expect(h.read(decoded) == nil)
        // A "/" a mark joins into one Character is still a separator: a link behind one, and a
        // `..` before one, both raw and as the reply's escapes read.
        let elsewhere = h.root.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try png.write(to: elsewhere.appending(path: "private.png"))
        try FileManager.default.createSymbolicLink(atPath: h.home.appending(path: "x\u{0600}").path,
                                                   withDestinationPath: elsewhere.path)
        try png.write(to: h.root.appending(path: "\u{0301}x.png"))
        try h.write(png, "y\u{0600}/c.png")
        #expect(h.read("y\u{0600}/c.png") == png)
        for path in ["x\u{0600}/private.png", h.home.path + "/x\u{0600}/private.png", "../\u{0301}x.png"] {
            #expect(h.read(path) == nil, "\(path)")
        }
        for written in ["x%D8%80/private.png", "../%CC%81x.png"] {
            guard case .file(let path) = ReplyImageSources.place(ofImage: written) else {
                Issue.record("not a path: \(written)"); continue
            }
            #expect(h.read(path) == nil, "\(written)")
        }
        // Not a regular file, or over the limit.
        #expect(mkfifo(h.home.appending(path: "fifo.png").path, 0o600) == 0)
        #expect(h.read("fifo.png") == nil)
        #expect(h.read("charts") == nil)
        try Data(count: ReplyPictures.byteLimit + 1).write(to: h.home.appending(path: "big.png"))
        #expect(h.read("big.png") == nil)
    }

    @Test func aPictureIsSentAsItIsOrShrunkToTheChatsSide() throws {
        let small = Self.png(40, 30)
        #expect(ReplyPictures.shrunk(small) == small)
        let wide = try #require(ReplyPictures.shrunk(Self.png(3000, 20)))
        let source = try #require(CGImageSourceCreateWithData(wide as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == ReplyPictures.side)
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let clear = try #require(ReplyPictures.shrunk(Self.png(2500, 20, alpha: true)))
        #expect(CGImageSourceGetType(CGImageSourceCreateWithData(clear as CFData, nil)!) as String? == UTType.png.identifier)
        #expect(ReplyPictures.shrunk(Data("not a picture".utf8)) == nil)
    }

    // MARK: - The save

    @Test func bytesAreReadBeforeTheAppendAndSavedOnceItLands() async throws {
        let h = try Home()
        let first = Self.png(4, 4)
        try h.write(first, "charts/a.png")
        let db = InMemoryRecordDatabase()
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
        let text = "Here: ![a chart](charts/a.png) and ![again](\(h.home.appending(path: "charts/a.png").path))"
        await pictures.take(text, nonce: Self.nonce)
        // Rewritten after the reply was made: its record carries what the reply was made with.
        try h.write(Self.png(8, 8), "charts/a.png")
        #expect(try await allPictures(db).isEmpty)
        await pictures.landed(reply(text), nonce: Self.nonce)
        try await settle(pictures)
        let records = try await allPictures(db)
        #expect(records.count == 2)
        let relative = try #require(records.first { $0.string("name") == "charts/a.png" })
        #expect(relative.id == ReplyImageSources.recordID(nonce: Self.nonce, path: "charts/a.png"))
        #expect(relative.assets("file") == [first])
        #expect(relative.string("device") == "mac" && relative.date("at") != nil)
    }

    @Test func theReplyLandsBeforeAnyUpload() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "a.png")
        let inner = InMemoryRecordDatabase()
        let db = HoldingDatabase(inner)
        let pictures = ReplyPictures(root: h.home, database: db, zone: inner, device: Self.mac)
        await pictures.take("![a](a.png)", nonce: Self.nonce)
        // Nothing is saved by the read: the reply is appended with no save outstanding.
        #expect(try await allPictures(inner).isEmpty)
        db.holdNextSave()
        await pictures.landed(reply("![a](a.png)"), nonce: Self.nonce)
        for _ in 0..<200 where !db.holding { try await Task.sleep(for: .milliseconds(5)) }
        #expect(db.holding)
        db.release()
        try await settle(pictures)
    }

    @Test func anotherDevicesReplySendsNothing() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "a.png")
        let db = InMemoryRecordDatabase()
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
        await pictures.take("![a](a.png)", nonce: Self.nonce)
        await pictures.landed(reply("![a](a.png)", by: DeviceID("phone")), nonce: Self.nonce)
        await pictures.landed(turn("mac", 8, .person, "![a](a.png)"), nonce: Self.nonce)
        try await settle(pictures)
        #expect(try await allPictures(db).isEmpty)
    }

    @Test func anOwedReplySendsItsPictures() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "a.png")
        let db = InMemoryRecordDatabase()
        // A relaunch: nothing was held for the nonce, and the reply is written from the ledger.
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
        await pictures.landed(reply("![a](a.png)"), nonce: Self.nonce)
        try await settle(pictures)
        #expect(try await allPictures(db).map(\.id) == [ReplyImageSources.recordID(nonce: Self.nonce, path: "a.png")])
    }

    @Test func atMostEightPicturesAndNoneOutsideTheHome() async throws {
        let h = try Home()
        for n in 0..<10 { try h.write(Self.png(4, 4), "p\(n).png") }
        let db = InMemoryRecordDatabase()
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
        let text = "![x](/etc/hosts) " + (0..<10).map { "![\($0)](p\($0).png)" }.joined(separator: " ")
        await pictures.take(text, nonce: Self.nonce)
        await pictures.landed(reply(text), nonce: Self.nonce)
        try await settle(pictures)
        let names = try await allPictures(db).compactMap { $0.string("name") }
        #expect(Set(names) == Set((0..<8).map { "p\($0).png" }))
    }

    @Test func stopCancelsUploads() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "a.png")
        try h.write(Self.png(5, 5), "b.png")
        let inner = InMemoryRecordDatabase()
        let db = HoldingDatabase(inner)
        let pictures = ReplyPictures(root: h.home, database: db, zone: inner, device: Self.mac)
        db.holdNextSave()
        await pictures.take("![a](a.png) ![b](b.png)", nonce: Self.nonce)
        await pictures.landed(reply("![a](a.png) ![b](b.png)"), nonce: Self.nonce)
        for _ in 0..<200 where !db.holding { try await Task.sleep(for: .milliseconds(5)) }
        #expect(db.holding)
        await pictures.stop()
        #expect(await !pictures.isSaving)
        db.release()
        try await Task.sleep(for: .milliseconds(100))
        // The held save never landed, and the second was never begun.
        #expect(try await allPictures(inner).isEmpty)
    }

    @Test func aClosedSessionSavesNothingUntilALaterOneOpens() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "a.png")
        let db = InMemoryRecordDatabase()
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
        await pictures.close(2)
        // A reply landing while the stop waits, and the stopped session opening late.
        await pictures.take("![a](a.png)", nonce: "n1")
        await pictures.landed(reply("![a](a.png)"), nonce: "n1")
        await pictures.open(2)
        await pictures.landed(reply("![a](a.png)"), nonce: "n2")
        try await settle(pictures)
        #expect(try await allPictures(db).isEmpty)
        // The next session saves again.
        await pictures.open(3)
        await pictures.landed(reply("![a](a.png)"), nonce: "n3")
        try await settle(pictures)
        #expect(try await allPictures(db).map(\.id) == [ReplyImageSources.recordID(nonce: "n3", path: "a.png")])
    }

    @Test func anEarlierSessionsStopLandingLateClosesNothingOfALaterOnes() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "a.png")
        let db = InMemoryRecordDatabase()
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
        await pictures.open(1)
        // Session 2 opens before session 1's stop lands; session 2 still saves.
        await pictures.open(2)
        await pictures.close(1)
        await pictures.landed(reply("![a](a.png)"), nonce: "n2")
        try await settle(pictures)
        #expect(try await allPictures(db).map(\.id) == [ReplyImageSources.recordID(nonce: "n2", path: "a.png")])
    }

    @Test func theMarksCarryCountsAndNoPath() async throws {
        let h = try Home()
        try h.write(Self.png(4, 4), "secret-name.png")
        let db = InMemoryRecordDatabase()
        let marks = Marks()
        try await Perf.$observer.withValue({ marks.add($0) }) {
            let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac)
            await pictures.take("![a](secret-name.png) ![b](/etc/hosts)", nonce: Self.nonce)
            await pictures.landed(reply("![a](secret-name.png) ![b](/etc/hosts)"), nonce: Self.nonce)
            try await settle(pictures)
        }
        #expect(marks.all.contains("hub.reply.pictures.read taken=1 refused=1"))
        #expect(marks.all.contains("hub.reply.pictures.saved sent=1 failed=0"))
        #expect(!marks.all.contains { $0.contains("secret") || $0.contains("hosts") || $0.contains("answer/") })
    }

    // MARK: - The sweep

    @Test func theSweepDeletesOnlyReplyPicturesPastTheirRetention() async throws {
        let h = try Home()
        let db = InMemoryRecordDatabase()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let old = now.addingTimeInterval(-ReplyPictures.retention - 60)
        let fresh = now.addingTimeInterval(-60)
        func picture(_ nonce: String, by device: String, at: Date) -> Record {
            ReplyPictures.record(path: "a.png", data: Data("x".utf8), nonce: nonce, by: DeviceID(device), at: at)
        }
        let mine = picture("answer/old", by: "mac", at: old)
        let anothers = picture("answer/other", by: "retired-mac", at: old)
        let young = picture("answer/young", by: "mac", at: fresh)
        // A turn's attachment, however old, is the mind's own to let go.
        let attachment = Record(type: TurnAttachment.recordType, id: TurnAttachment.recordID(nonce: "abc"),
                                fields: ["name": .string("a.png"), "file": .assets([Data("y".utf8)]),
                                         "device": .string("phone"), "at": .date(old)])
        _ = try await db.save([mine, anothers, young, attachment])
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac, now: { now })
        #expect(await pictures.sweep() == 2)
        #expect(try await db.records(ofType: TurnAttachment.recordType).map(\.id).sorted { $0.name < $1.name }
                == [attachment.id, young.id].sorted { $0.name < $1.name })
    }

    @Test func theSweepRunsAtOnceAndAtEveryTick() async throws {
        let h = try Home()
        let db = InMemoryRecordDatabase()
        let ticks = Marks()
        let pictures = ReplyPictures(root: h.home, database: db, zone: db, device: Self.mac,
                                     now: { Date().addingTimeInterval(2 * ReplyPictures.retention) })
        _ = try await db.save([ReplyPictures.record(path: "a.png", data: Data("x".utf8), nonce: "answer/1", by: Self.mac, at: Date())])
        let left = AnswerBox<[Int]>()
        await pictures.keepSweeping(every: .seconds(3600)) { interval in
            ticks.add("\(interval)")
            let count = (try? await db.records(ofType: TurnAttachment.recordType).count) ?? -1
            left.lock.withLock { left.value = (left.value ?? []) + [count] }
            // A picture that expires after the first sweep goes at the tick's.
            if ticks.all.count == 1 {
                _ = try await db.save([ReplyPictures.record(path: "b.png", data: Data("x".utf8), nonce: "answer/2", by: Self.mac, at: Date())])
            }
            if ticks.all.count == 2 { throw CancellationError() }
        }
        #expect(ticks.all.count == 2)
        // Each pause comes after a sweep that left nothing: the first's record and the one saved in its pause.
        #expect(left.lock.withLock { left.value } == [0, 0])
    }

    // MARK: - Through the brain and the hub

    @Test func theBrainReadsBeforeItHandsTheReplyBackAndSavesOnceItLands() async throws {
        let rig = try Rig()
        let first = Self.png(4, 4)
        try first.write(to: rig.work.appending(path: "a.png"))
        let db = InMemoryRecordDatabase()
        let pictures = ReplyPictures(root: rig.work, database: db, zone: db, device: Self.mac)
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.pictures = pictures
        let brain = NativeBrain(configuration)
        let person = turn("phone", 1, .person, "draw ![a](a.png)")
        await brain.prepare([person], context: [])
        let asked = request(person)
        let reply = try await brain.answer(asked)
        #expect(reply.text.contains("![a](a.png)"))
        // Rewritten after the reply was handed back and before it was appended.
        try Self.png(8, 8).write(to: rig.work.appending(path: "a.png"))
        let landed = turn("mac", 2, .assistant, reply.text, parents: [person.ref])
        await brain.landed(landed, nonce: asked.nonce)
        try await settle(pictures)
        let records = try await allPictures(db)
        #expect(records.map(\.id) == [ReplyImageSources.recordID(nonce: asked.nonce, path: "a.png")])
        #expect(records.first?.assets("file") == [first])
        _ = await brain.shutdown()
    }

    /// A hub answering the phone, whose picture's save is held when `stopping` stops it.
    func aStopCancelsTheSave(_ stopping: (HubMind) async -> Void) async throws {
        let h = try HubRig()
        try Self.png(4, 4).write(to: h.rig.work.appending(path: "a.png"))
        let saves = HoldingDatabase(InMemoryRecordDatabase())
        let pictures = ReplyPictures(root: h.rig.work, database: saves, zone: saves.inner, device: h.hubID)
        var configuration = h.configuration
        configuration.pictures = pictures
        let brain = NativeBrain(configuration)
        let login = h.configuration
        let hub = HubMind(database: h.db, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(),
                          brain: brain, login: { await MindLogin.check(login) },
                          model: { .sonnet }, timing: fast, poll: .milliseconds(100), pictures: pictures)
        saves.holdNextSave()
        await hub.turnOn()
        try await h.phoneSays("draw ![a](a.png)")
        #expect(try await eventually { try await h.replies().count == 1 })
        #expect(await eventually { saves.holding })
        await stopping(hub)
        #expect(await !pictures.isSaving)
        saves.release()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await allPictures(saves.inner).isEmpty)
        await hub.turnOff()
    }

    @Test func theSwitchGoingOffCancelsTheSave() async throws {
        try await aStopCancelsTheSave { await $0.turnOff() }
    }

    @Test func aSleepCancelsTheSave() async throws {
        try await aStopCancelsTheSave { await $0.willSleep() }
    }
}
