import CoreGraphics
import ImageIO
import TopoCore
import TopoCoreTesting
import UniformTypeIdentifiers
import XCTest

@testable import Topo

/// A Mac's reply's picture on the phone (#989): the reader chosen by the writer, the record taken
/// only when it holds the picture the reply named, kept by record ID and never by path, asked for
/// again within its window, and dropped at a login's end.
@MainActor
final class HubReplyImagesTests: XCTestCase {
    private let me = DeviceID("phone-me")
    private let mac = DeviceID("mac-hub")
    private let pad = DeviceID("pad-other")
    private let nonce = "answer/" + String(repeating: "a", count: 64)
    private var db: InMemoryRecordDatabase!
    private var clock = Date(timeIntervalSince1970: 2_000_000_000)
    private var login: LoginLife!

    override func setUp() async throws {
        db = InMemoryRecordDatabase()
        login = LoginLife()
        let directory = DeviceDirectory(database: db)
        for (id, kind) in [(mac, Device.Kind.mac), (pad, .pad), (me, .phone)] {
            _ = try await directory.register(Device(id: id, name: id.rawValue, kind: kind, publicKey: "k",
                                                    registeredAt: clock, seenAt: clock))
        }
    }

    private func images(over database: (any RecordDatabase)? = nil) -> HubReplyImages {
        let database: any RecordDatabase = database ?? db
        return HubReplyImages(database: { database }, me: { [me] in me }, now: { [unowned self] in clock }, login: login)
    }

    private static func png(_ side: Int) -> Data {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    /// The record the hub saves for `path` in the reply under `nonce`.
    private func save(_ data: Data, path: String, nonce: String? = nil, name: String? = nil, files: [Data]? = nil) async throws {
        let id = ReplyImageSources.recordID(nonce: nonce ?? self.nonce, path: path)
        _ = try await db.save([Record(type: TurnAttachment.recordType, id: id, fields: [
            "name": .string(name ?? path), "file": .assets(files ?? [data]),
            "device": .string(mac.rawValue), "at": .date(clock),
        ])])
    }

    private func origin(_ writer: DeviceID, nonce: String? = nil, at: Date? = nil) -> ReplyOrigin {
        ReplyOrigin(Turn(ref: TurnRef(device: writer, sequence: 3), parents: [], role: .assistant, text: "",
                         at: at ?? clock, nonce: nonce ?? self.nonce))
    }

    /// A store whose reads fail until it is told to answer.
    private final class Away: ForwardingDatabase, @unchecked Sendable {
        let base: any RecordDatabase
        private let lock = NSLock()
        private var away = true
        init(_ base: any RecordDatabase) { self.base = base }
        func back() { lock.withLock { away = false } }
        func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
            if lock.withLock({ away }) { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
            return try await base.fetch(ids)
        }
    }

    func testTheReaderIsChosenByTheWriter() async throws {
        let images = images()
        let mine = await images.writer(of: origin(me).ref)
        let mac = await images.writer(of: origin(self.mac).ref)
        let pad = await images.writer(of: origin(self.pad).ref)
        let stranger = await images.writer(of: origin(DeviceID("no-record")).ref)
        XCTAssertEqual(mine, .me)
        XCTAssertEqual(mac, .mac)
        XCTAssertEqual(pad, .other, "another phone's or pad's reply was read")
        XCTAssertEqual(stranger, .other, "a writer with no record was taken for a Mac")
        XCTAssertEqual(images.known(origin(self.mac).ref), .mac)
    }

    func testAWriterWhoseRecordWasNotReadIsAskedAgain() async throws {
        let away = Away(db)
        let images = images(over: away)
        let first = await images.writer(of: origin(mac).ref)
        XCTAssertEqual(first, .unknown, "a read that failed was taken for an answer")
        XCTAssertNil(images.known(origin(mac).ref))
        away.back()
        let again = await images.writer(of: origin(mac).ref)
        XCTAssertEqual(again, .mac)
    }

    func testNameMustMatch() async throws {
        let png = Self.png(4)
        try await save(png, path: "a.png", name: "b.png")
        try await save(png, path: "two.png", files: [png, png])
        try await save(Data(count: HubReplyImages.limit + 1), path: "big.png")
        let images = images()
        for path in ["a.png", "two.png", "big.png"] {
            let fetched = await images.fetch(nonce: nonce, path: path)
            XCTAssertEqual(fetched, .none, "\(path) was taken")
        }
        try await save(png, path: "c.png")
        let taken = await images.fetch(nonce: nonce, path: "c.png")
        XCTAssertEqual(taken, .picture(png))
    }

    func testTwoRepliesNamingOnePathDrawTheirOwn() async throws {
        let first = Self.png(4), second = Self.png(6)
        let other = "answer/" + String(repeating: "b", count: 64)
        try await save(first, path: "chart.png")
        try await save(second, path: "chart.png", nonce: other)
        let images = images()
        let one = await images.fetch(nonce: nonce, path: "chart.png")
        let two = await images.fetch(nonce: other, path: "chart.png")
        XCTAssertEqual(one, .picture(first))
        XCTAssertEqual(two, .picture(second))
        XCTAssertEqual(images.kept(nonce: nonce, path: "chart.png"), first)
        XCTAssertEqual(images.kept(nonce: other, path: "chart.png"), second)
    }

    func testAMissIsNotKeptAndALaterPictureIsFound() async throws {
        let images = images()
        let early = await images.fetch(nonce: nonce, path: "a.png")
        XCTAssertEqual(early, .none)
        try await save(Self.png(4), path: "a.png")
        let late = await images.fetch(nonce: nonce, path: "a.png")
        XCTAssertEqual(late, .picture(Self.png(4)))
    }

    func testTheCaptionsByWriterAndTime() async throws {
        let images = images()
        // A Mac's picture not there yet: on its way, and asked again, for two minutes.
        let waiting = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        XCTAssertEqual(waiting?.drawn, .missing(.onItsWay))
        XCTAssertEqual(waiting?.again, true)
        clock += HubReplyImages.window + 1
        let late = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        XCTAssertEqual(late?.drawn, .missing(.notSent))
        XCTAssertEqual(late?.again, false)
        // Past the retention, with no record: no longer kept.
        let old = await ReplyImage.fromWriter("b.png", origin: origin(mac, at: clock - HubReplyImages.retention - 60), hub: images)
        XCTAssertEqual(old?.drawn, .missing(.noLongerKept))
        // Another device's reply reads nothing, and this device's own goes to its guest.
        let pads = await ReplyImage.fromWriter("a.png", origin: origin(pad), hub: images)
        XCTAssertEqual(pads?.drawn, .missing(.notHere))
        XCTAssertEqual(pads?.again, false)
        let mine = await ReplyImage.fromWriter("a.png", origin: origin(me), hub: images)
        XCTAssertNil(mine)
        // A picture that has come is drawn.
        try await save(Self.png(4), path: "c.png")
        let drawn = await ReplyImage.fromWriter("c.png", origin: origin(mac), hub: images)
        guard case .picture = drawn?.drawn else { return XCTFail("the picture was not drawn") }
    }

    func testTheGuestsOwnRowsHaveNoOriginAndAStreamsRowIsMarked() {
        // The guest's reply being written and one it wrote unsaved have no origin: the guest reads them.
        let writing = Turn(ref: TurnRef(device: DeviceID("writing"), sequence: 0), parents: [], role: .assistant,
                           text: "![a](a.png)", at: Date(), nonce: TranscriptView.writingNonce)
        XCTAssertNil(ReplyOrigin.of(writing))
        XCTAssertNil(ReplyOrigin.of(UnsavedReply.turn("![a](a.png)", place: 0)))
        // A hub's stream's row is on its way, and a turn of the log's has its writer.
        let streaming = Turn(ref: TurnRef(device: ReplyOrigin.streaming, sequence: 0), parents: [], role: .assistant,
                             text: "![a](a.png)", at: Date(), nonce: TranscriptView.writingNonce)
        XCTAssertEqual(ReplyOrigin.of(streaming)?.isStreaming, true)
        XCTAssertFalse(origin(mac).isStreaming)
    }

    func testACaptionCheckMarksNothingAndTheWindowRunsFromTheFirstAsking() {
        let images = images(over: db)
        XCTAssertTrue(images.stillAsking(nonce: nonce, path: "a.png"))
        // Checks long before the first asking start no window: a marking one would be past it here.
        clock += HubReplyImages.window + 1
        XCTAssertTrue(images.stillAsking(nonce: nonce, path: "a.png"))
        images.beginAsking(nonce: nonce, path: "a.png")
        clock += HubReplyImages.window - 1
        XCTAssertTrue(images.stillAsking(nonce: nonce, path: "a.png"))
        // A later asking moves nothing.
        images.beginAsking(nonce: nonce, path: "a.png")
        clock += 2
        XCTAssertFalse(images.stillAsking(nonce: nonce, path: "a.png"))
    }

    func testARequestIsGivenWhatIsLeftOfTheWindow() {
        let images = images(over: db)
        images.beginAsking(nonce: nonce, path: "a.png")
        XCTAssertEqual(images.bound(nonce: nonce, path: "a.png", inside: true), HubReplyImages.patience)
        clock += HubReplyImages.window - 10
        XCTAssertEqual(try XCTUnwrap(images.bound(nonce: nonce, path: "a.png", inside: true)), 10, accuracy: 0.001)
        clock += 9.5
        XCTAssertEqual(try XCTUnwrap(images.bound(nonce: nonce, path: "a.png", inside: true)), 1, accuracy: 0.001)
        // Ended: an asking begun inside asks nothing more, and an appearance past it is given the whole patience.
        clock += 20
        XCTAssertNil(images.bound(nonce: nonce, path: "a.png", inside: true))
        XCTAssertEqual(images.bound(nonce: nonce, path: "a.png", inside: false), HubReplyImages.patience)
    }

    func testARowWakesAtTheWindowsEnd() {
        let images = images(over: db)
        images.beginAsking(nonce: nonce, path: "a.png")
        XCTAssertEqual(images.pauseBeforeAsking(nonce: nonce, path: "a.png"), HubReplyImages.every)
        clock += HubReplyImages.window - 2
        XCTAssertEqual(images.pauseBeforeAsking(nonce: nonce, path: "a.png"), .seconds(2))
        clock += 3
        XCTAssertEqual(images.pauseBeforeAsking(nonce: nonce, path: "a.png"), .zero)
    }

    func testAskingAgainPastTheWindowAsksNothingAndAnAppearanceAsksOnce() async throws {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        let first = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        XCTAssertEqual(first?.drawn, .missing(.onItsWay))
        let asked = holding.bounds.count
        clock += HubReplyImages.window + 1
        // The row's pause ended past the window: "Not sent" at once, with nothing asked.
        let again = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images, again: true)
        XCTAssertEqual(again?.drawn, .missing(.notSent))
        XCTAssertEqual(again?.again, false)
        XCTAssertEqual(holding.bounds.count, asked, "a row asked again past its window")
        // The row appearing again asks once.
        let appearing = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        XCTAssertEqual(appearing?.drawn, .missing(.notSent))
        XCTAssertEqual(appearing?.again, false)
        XCTAssertEqual(holding.bounds.count, asked + 1)
    }

    func testARowPastItsWindowDrawsAPictureAnotherRowTook() async throws {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        _ = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        clock += HubReplyImages.window + 1
        // Another row naming the same picture took it meanwhile.
        try await save(Self.png(4), path: "a.png")
        _ = await images.fetch(nonce: nonce, path: "a.png")
        let asked = holding.bounds.count
        let again = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images, again: true)
        guard case .picture = again?.drawn else { return XCTFail("a picture another row took was not drawn") }
        XCTAssertEqual(again?.again, false)
        XCTAssertEqual(holding.bounds.count, asked, "a row asked again past its window")
    }

    func testTheRecordsFetchIsGivenWhatIsLeft() async throws {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        _ = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        XCTAssertEqual(holding.bounds.last, HubReplyImages.patience)
        clock += HubReplyImages.window - 10
        _ = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images, again: true)
        XCTAssertEqual(try XCTUnwrap(holding.bounds.last), 10, accuracy: 0.001)
        // A writer not yet known, looked up with 10 s of the window left, is given those 10 s, as is the fetch after it.
        let fresh = self.images(over: holding)
        fresh.beginAsking(nonce: nonce, path: "a.png")
        clock += HubReplyImages.window - 10
        let before = holding.bounds.count
        _ = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: fresh, again: true)
        let asked = Array(holding.bounds.dropFirst(before))
        XCTAssertEqual(asked.count, 2)
        for bound in asked { XCTAssertEqual(bound, 10, accuracy: 0.001) }
        // Past the window, an appearance's one asking is given the whole patience.
        clock += 20
        _ = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)
        XCTAssertEqual(holding.bounds.last, HubReplyImages.patience)
    }

    func testAWindowThatEndsWhileTheWriterIsLookedUpAsksNothingMore() async throws {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        // The writer not yet known, so the held request is its lookup.
        holding.holdNextFetch()
        let asking = Task { await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images) }
        let deadline = Date() + 5
        while !holding.holding, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(holding.holding, "the writer's lookup was never made")
        // The one request made is the lookup, given the whole window's patience.
        XCTAssertEqual(holding.bounds, [HubReplyImages.patience])
        let asked = holding.bounds.count
        clock += HubReplyImages.window + 1
        holding.release()
        let answer = await asking.value
        XCTAssertEqual(answer?.drawn, .missing(.notSent))
        XCTAssertEqual(answer?.again, false)
        XCTAssertEqual(holding.bounds.count, asked, "an asking begun in the window fetched past it")
        XCTAssertEqual(images.known(origin(mac).ref), .mac)
    }

    func testThePicturesKeptAreBoundedAndOneNotKeptIsFetchedAgain() async throws {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        XCTAssertEqual(images.keptBounds.bytes, HubReplyImages.keptBytes)
        XCTAssertEqual(images.keptBounds.count, HubReplyImages.keptCount)
        XCTAssertEqual(HubReplyImages.keptBytes, 32 * 1024 * 1024)
        XCTAssertEqual(HubReplyImages.keptCount, 256)
        try await save(Self.png(4), path: "a.png")
        _ = await images.writer(of: origin(mac).ref)
        _ = await images.fetch(nonce: nonce, path: "a.png")
        let asked = holding.bounds.count
        // Kept: drawn with no asking.
        _ = await images.fetch(nonce: nonce, path: "a.png")
        XCTAssertEqual(holding.bounds.count, asked)
        // Not kept any more (here a login's end let it go): asked for again.
        images.forget()
        let before = holding.bounds.count
        let again = await images.fetch(nonce: nonce, path: "a.png")
        XCTAssertEqual(again, .picture(Self.png(4)))
        XCTAssertEqual(holding.bounds.count, before + 1, "a picture let go was not asked for again")
    }

    func testTheWindowStartsBeforeTheFetchIsAwaited() async throws {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        // The writer known first, so the held request is the record's.
        _ = await images.writer(of: origin(mac).ref)
        holding.holdNextFetch()
        let asking = Task { await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images) }
        let deadline = Date() + 5
        while !holding.holding, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(holding.holding, "the record's fetch was never made")
        XCTAssertEqual(holding.bounds.last, HubReplyImages.patience)
        // The window ran out while the fetch was out: the answer says so, and asks no more.
        clock += HubReplyImages.window + 1
        holding.release()
        let answer = await asking.value
        XCTAssertEqual(answer?.drawn, .missing(.notSent))
        XCTAssertEqual(answer?.again, false)
    }

    func testAStreamsRowAsksNothing() async {
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        let row = Turn(ref: TurnRef(device: ReplyOrigin.streaming, sequence: 0), parents: [], role: .assistant,
                       text: "![a](a.png)", at: Date(), nonce: TranscriptView.writingNonce)
        guard let streaming = ReplyOrigin.of(row) else { return XCTFail("a stream's row has no origin") }
        let answer = await ReplyImage.fromWriter("a.png", origin: streaming, hub: images)
        XCTAssertEqual(answer?.drawn, .missing(.onItsWay))
        XCTAssertEqual(answer?.again, false)
        XCTAssertTrue(holding.bounds.isEmpty, "a stream's row asked for a record")
        XCTAssertNil(images.known(streaming.ref), "a stream's row looked its writer up")
        clock += HubReplyImages.window + 1
        XCTAssertTrue(images.stillAsking(nonce: streaming.nonce, path: "a.png"), "a stream's row started a window")
    }

    func testALoginsEndKeepsNothing() async throws {
        let png = Self.png(4)
        try await save(png, path: "a.png")
        let holding = HoldingDatabase(db)
        let images = images(over: holding)
        _ = await images.writer(of: origin(mac).ref)
        XCTAssertEqual(images.known(origin(mac).ref), .mac)
        _ = await images.fetch(nonce: nonce, path: "a.png")
        XCTAssertNotNil(images.kept(nonce: nonce, path: "a.png"))
        guard case .picture = await ReplyImage.fromWriter("a.png", origin: origin(mac), hub: images)?.drawn else {
            return XCTFail("the picture was not drawn")
        }
        XCTAssertTrue(ReplyImage.keepsDecoded(png))
        await SigningOut.now(login)
        XCTAssertNil(images.kept(nonce: nonce, path: "a.png"), "a picture outlived the login")
        XCTAssertFalse(ReplyImage.keepsDecoded(png), "a decoded picture outlived the login")
        XCTAssertNil(images.known(origin(mac).ref), "a writer's kind outlived the login")
        // A fetch under way when the login ends keeps nothing when it lands.
        login.began()
        holding.holdNextFetch()
        let fetching = Task { await images.fetch(nonce: nonce, path: "a.png") }
        await SigningOut.midFlight(login, reached: { holding.holding }, release: { holding.release() })
        let landed = await fetching.value
        XCTAssertEqual(landed, .none)
        XCTAssertNil(images.kept(nonce: nonce, path: "a.png"), "a fetch that landed after the login's end was kept")
    }
}
