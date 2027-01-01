import ImageIO
import SwiftUI
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// Review Focus 1, 3, 4, 5 and 10 of docs/plans/preview-in-app.md for `topo activity preview`: it
/// draws the state a start would send, through the presentation the extension draws, starts and holds
/// nothing, and keeps no picture under a login that ended.
@MainActor
final class ActivityPreviewTests: XCTestCase {
    private var host: FakeActivityHost!
    private var keeper: ActivityKeeper!
    private var clock: FakeClock!
    private var login: LoginLife!
    private var home: URL!
    /// Where a start keeps its buttons (`ActivitySlot`).
    private var slots: URL!
    /// The state each preview drew, and what a test does once its pictures are drawn and encoded.
    private var drew: [ActivityState] = []
    private var onRendered: @MainActor () -> Void = {}

    static let canvas = PreviewSheet.Canvas(column: 600, maxHeight: 600, scale: 1)
    /// The surfaces of a preview, in order.
    static let surfaces = ["lockScreen", "islandExpanded", "islandCompact", "islandMinimal", "watchSmall"]

    override func setUp() async throws {
        host = FakeActivityHost()
        clock = FakeClock()
        login = LoginLife()
        keeper = ActivityKeeper(host: host, fetcher: FakeTrackerFetcher([]), sleep: { [clock] in try await clock!.sleep($0) },
                                now: { [clock] in clock!.date }, login: login)
        home = FileManager.default.temporaryDirectory.appendingPathComponent("activity-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        slots = FileManager.default.temporaryDirectory.appendingPathComponent("activity-preview-slots-\(UUID().uuidString)", isDirectory: true)
        drew = []
        onRendered = {}
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: slots)
    }

    private func tool(_ fetcher: TrackerFetcher = FakeTrackerFetcher([])) -> ActivityTool {
        let home = home!, slots = slots!
        return ActivityTool(host: { [host] in host! }, keeper: { [keeper] in keeper! }, fetcher: fetcher, now: { [clock] in clock!.date },
                            store: { SurfaceStore(folder: slots) }, home: { home }, appearance: { .light }, canvas: { Self.canvas }, phone: { .reference },
                            rendered: { [unowned self] state in drew.append(state); onRendered() })
    }

    private func run(_ tool: ActivityTool, _ arguments: [String]) async -> ToolReply {
        await ToolCall.$context.withValue(login.epoch) { await tool.run(arguments) }
    }

    private var pictures: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(PreviewFiles.folder).path)) ?? []).sorted()
    }

    /// What was said of the document: its notes, and of its buttons' runs.
    private static func notes(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { line in ["note:", "unchecked:", "unlock:"].contains { line.hasPrefix($0) } }
    }

    /// Mutants: the preview reading the document itself rather than through `ActivityTool.prepare`;
    /// the state drawn as asked for rather than as fitted; `started` left as the moment of the call,
    /// so a preview is let through where the start that follows is refused; what a button's run is
    /// said to need left out of the preview's answer.
    func testPreviewsWhatStartWouldSend() async throws {
        let long = (0..<20).map { _ in (String(repeating: "語", count: 40), "waiting") }
        func words(_ count: Int) -> String {
            #"{"kind": "vstack", "children": [\#(Array(repeating: #"{"kind": "text", "text": "\#(String(repeating: "語", count: 58))"}"#, count: count).joined(separator: ", "))]}"#
        }
        var documents = ActivityTool.examples(now: clock.date).map(\.json)
        let button = documents.count
        documents.append(##"{"families": {"lockScreen": {"kind": "button", "id": "day", "label": "Today", "action": {"kind": "run", "topo": ["calendar"]}}}}"##)
        documents.append(#"{"tracker": \#(TrackerFixtures.tracker(steps: long)), "families": {"lockScreen": \#(words(7))}, "tint": "mauve"}"#)
        for (index, json) in documents.enumerated() {
            let polled = { FakeTrackerFetcher([TrackerFixtures.wiki]) }
            let preview = await run(tool(polled()), ["preview", "s\(index)", json])
            let start = await run(tool(polled()), ["start", "s\(index)", json])
            XCTAssertEqual(preview.status, start.status, preview.text)
            XCTAssertEqual(Self.notes(preview.text), Self.notes(start.text))
            if index == button { XCTAssertTrue(preview.text.contains("\nunlock: day:"), preview.text) }
            guard case .start(_, _, var sent, _)? = host.calls.last else { return XCTFail("\(index) did not start: \(start.text)") }
            // The revision a start keeps its buttons under is given as it starts, and draws nothing.
            sent.revision = nil
            XCTAssertEqual(drew.last, sent, "\(index): another state was drawn than was sent")
        }
        XCTAssertEqual(drew.count, documents.count)
        // The last is over the budget with its labels, so it is drawn as a start sends it, without.
        let card = try XCTUnwrap(drew.last?.card)
        XCTAssertEqual(card, card.withoutLabels)

        // What a start refuses is refused in the same words, and nothing is drawn.
        let over = #"{"families": {"lockScreen": \#(words(40))}}"#
        let drawn = pictures
        func bytes(_ text: String) throws -> Int { try XCTUnwrap(text.firstMatch(of: /is (\d+) bytes/).flatMap { Int($0.output.1) }, text) }
        for (slot, json) in [("over", over), ("bad", "not json"), ("bad", #"{"tint": "primary"}"#), ("Not A Slot", documents[0]),
                             ("poll", documents[1])] {
            let preview = await run(tool(), ["preview", slot, json])
            let start = await run(tool(), ["start", slot, json])
            XCTAssertTrue(start.text.hasPrefix("topo: "), start.text)
            XCTAssertEqual(preview.status, start.status, slot)
            // The size said of one over the budget is a preview's own: its beginning is encoded at
            // its longest, where this clock's whole second is encoded at its shortest.
            if slot == "over" {
                func began(_ date: Date) -> Int {
                    ActivityPayload.bytes(TopoActivityAttributes(slot: slot, poll: nil, started: date), ActivityState())
                }
                let longer = began(ActivityTool.longest(clock.date)) - began(clock.date)
                XCTAssertGreaterThan(longer, 0)
                XCTAssertEqual(try bytes(preview.text), try bytes(start.text) + longer)
            }
            func words(_ text: String) -> String { text.replacing(/is \d+ bytes/, with: "is N bytes") }
            XCTAssertEqual(words(preview.text), words(start.text), slot)
        }
        XCTAssertEqual(pictures, drawn)
    }

    /// No start's moment encodes longer than the one a preview is judged with. Mutant: `longest`
    /// giving back the date it was handed.
    func testAPreviewsStartIsEncodedAtItsLongest() {
        func bytes(_ date: Date) -> Int {
            ActivityPayload.bytes(TopoActivityAttributes(slot: "s", poll: nil, started: date), ActivityState())
        }
        let whole = Date(timeIntervalSince1970: 1_793_580_000)
        let longest = bytes(ActivityTool.longest(whole))
        XCTAssertGreaterThan(longest, bytes(whole))
        for step in 0..<500 { XCTAssertLessThanOrEqual(bytes(whole.addingTimeInterval(Double(step) * 0.0137931)), longest) }
    }

    /// One picture a surface, each named for the slot and the surface under a name the sweep takes.
    /// Mutant: a surface left out, or named so that `PreviewFiles.isOurs` leaves it at a sign-out.
    func testDrawsEverySurface() async throws {
        let reply = await run(tool(), ["preview", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        let lines = reply.text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.last, WidgetTool.showThem)
        let named = lines.filter { $0.hasPrefix("\(PreviewFiles.guestHome)/") }
        XCTAssertEqual(named.count, Self.surfaces.count, reply.text)
        for (line, surface) in zip(named, Self.surfaces) { XCTAssertTrue(line.contains("-job-\(surface)-"), line) }
        XCTAssertTrue(named[0].contains("408×") && named[0].contains("light") && named[0].contains("the tracker"), named[0])
        XCTAssertTrue(named[4].contains("41 mm 165×72.5 pt, 45 mm 184×80.5 pt") && named[4].contains("dark"), named[4])
        for line in named { XCTAssertTrue(line.contains("approximate: "), line) }
        XCTAssertEqual(pictures.count, Self.surfaces.count)
        for name in pictures { XCTAssertTrue(PreviewFiles.isOurs(name), name) }
        let dark = await run(tool(), ["preview", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#, "--appearance", "dark"])
        XCTAssertFalse(dark.text.contains("· light"), dark.text)
        let neither = await run(tool(), ["preview", "job", "{}", "--appearance", "mauve"])
        XCTAssertEqual(neither.status, ToolReply.usage, neither.text)
    }

    /// Review Focus 4. Mutants: the slot reserved for a preview; the host asked to start.
    func testPreviewTouchesNothing() async throws {
        host.enabled = false
        var free = false
        onRendered = { [unowned self] in
            free = keeper.reserve("job")
            keeper.release("job")
        }
        let reply = await run(tool(), ["preview", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertTrue(free, "a preview held its slot")
        XCTAssertEqual(host.calls, [])

        // Nor while its poll is out: a start of the slot goes ahead.
        host.enabled = true
        let slow = GatedTrackerFetcher()
        let polled = #"{"poll": "https://pane.example.ts.net/x"}"#
        let waiting = Task { await run(tool(slow), ["preview", "job", polled]) }
        while slow.pending == 0 { await Task.yield() }
        let start = await run(tool(), ["start", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#])
        XCTAssertEqual(start.status, ToolReply.ok, start.text)
        slow.release(TrackerFixtures.wiki)
        let drawn = await waiting.value
        XCTAssertEqual(drawn.status, ToolReply.ok, drawn.text)
        XCTAssertEqual(host.starts, 1)
    }

    /// Review Focus 5. Mutants: the login judged before the poll or the drawing alone, or not at all.
    func testEndedLoginWritesNothing() async throws {
        let slow = GatedTrackerFetcher()
        let waiting = Task { await run(tool(slow), ["preview", "job", #"{"poll": "https://pane.example.ts.net/x"}"#]) }
        while slow.pending == 0 { await Task.yield() }
        login.end()
        slow.release(TrackerFixtures.wiki)
        let polled = await waiting.value
        XCTAssertEqual(polled.status, ToolReply.failed, polled.text)
        XCTAssertEqual(drew.count, 0)

        login = LoginLife()
        onRendered = { [unowned self] in login.end() }
        let ended = await run(tool(), ["preview", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#])
        XCTAssertEqual(ended.status, ToolReply.failed, ended.text)
        XCTAssertTrue(ended.text.contains("has ended"), ended.text)

        onRendered = {}
        let bare = await tool().run(["preview", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#])
        XCTAssertEqual(bare.status, ToolReply.failed, bare.text)
        XCTAssertEqual(pictures, [])
    }

    /// Review Focus 10. Mutant: a hub's call writing into the guest's home.
    func testAHubsCallKeepsItsPicturesInRecords() async throws {
        let database = InMemoryRecordDatabase(), phone = DeviceID("phone-test"), call = "0badf00d-0000-4000-8000-00000000c0de"
        let remote = RemotePreview(call: call, save: { n, png in
            try await PreviewImages.save(call: call, n: n, data: png, by: phone, to: database)
        })
        let made = tool()
        let reply = await RemotePreview.$current.withValue(remote) { await run(made, ["preview", "job", #"{"tracker": \#(TrackerFixtures.wiki)}"#]) }
        XCTAssertEqual(pictures, [], "a hub's preview wrote into the guest's home")
        let named = reply.text.split(separator: "\n").map(String.init).filter { $0.hasPrefix(PreviewImages.prefix) }
        XCTAssertEqual(named.count, Self.surfaces.count, reply.text)
        for n in 1...Self.surfaces.count {
            let png = try await PreviewImages.fetch(call: call, n: n, from: phone, in: database)
            XCTAssertEqual(png?.prefix(4), Data([0x89, 0x50, 0x4e, 0x47]), "picture \(n) is no PNG")
        }
        XCTAssertFalse(reply.text.contains(WidgetTool.showThem), "the phone put the line that is the hub's to put")
    }

    // MARK: The tiles

    private static func state(_ json: String) -> ActivityState {
        let document = ActivityDocument.read(json, now: Date(timeIntervalSince1970: 1_793_580_000)).document
        return ActivityState(document, tracker: document.tracker)
    }

    private static func tiles(_ state: ActivityState, screen: CGSize = WidgetPreview.reference) -> (tiles: [PreviewSheet.Tile], advice: [String]) {
        ActivityPreview.tiles(state, slot: "s", on: .init(screen: screen, typeSize: .large), appearance: .light)
    }

    private static func pixels(_ view: some View, _ size: CGSize) throws -> [UInt8] {
        PreviewSheet.pixels(try XCTUnwrap(PreviewSheet.image(of: view.frame(width: size.width, height: size.height), scale: 2)))
    }

    /// Review Focus 3. Mutant: a region drawn bare (`ActivityRegionView`), or with a wrapper of the
    /// preview's own that moves it.
    func testTilesAreThePresentation() throws {
        let text = #"{"kind": "hstack", "children": [{"kind": "text", "text": "Tea", "style": "headline"}, {"kind": "spacer"}, {"kind": "text", "text": "4"}]}"#
        let state = Self.state(##"{"tint": "#204060", "families": {"lockScreen": \##(text), "small": \##(text), "islandExpanded": \##(text), "islandMinimal": {"kind": "text", "text": "7"}, "islandCompactLeading": {"kind": "text", "text": "W"}}}"##)
        let tint = try XCTUnwrap(ActivityPresentation.tint(state))
        let tiles = Self.tiles(state).tiles
        XCTAssertEqual(tiles.map(\.surface), Self.surfaces)
        let lock = tiles[0]
        let alone = ActivityPresentation(region: .lockScreen, slot: "s", state: state)
            .frame(width: lock.size.width, height: lock.size.height).background(tint)
            .clipShape(RoundedRectangle(cornerRadius: ActivityPreview.lockCorner, style: .continuous)).environment(\.colorScheme, .light)
        XCTAssertLessThanOrEqual(WidgetSnapshotTests.changed(try Self.pixels(lock.view, lock.size), try Self.pixels(alone, lock.size)),
                                 WidgetSnapshotTests.changedTolerance)
        let cards = VStack(alignment: .leading, spacing: WatchPreview.gap) {
            ForEach([CGSize(width: 165, height: 72.5), CGSize(width: 184, height: 80.5)], id: \.width) { size in
                ActivityPresentation(region: .small, slot: "s", state: state)
                    .frame(width: size.width, height: size.height).background(tint)
                    .clipShape(RoundedRectangle(cornerRadius: ActivityPreview.cardCorner, style: .continuous))
            }
        }.environment(\.colorScheme, .dark)
        XCTAssertLessThanOrEqual(WidgetSnapshotTests.changed(try Self.pixels(tiles[4].view, tiles[4].size), try Self.pixels(cards, tiles[4].size)),
                                 WidgetSnapshotTests.changedTolerance)

        // The expanded island under the camera's band, 16 points in from each side, and the minimal one.
        func island(_ region: some View) -> some View {
            region.frame(width: 376).padding(.top, 37).frame(width: 408, height: tiles[1].size.height, alignment: .top).background(.black)
                .clipShape(RoundedRectangle(cornerRadius: ActivityPreview.expandedCorner, style: .continuous)).environment(\.colorScheme, .dark)
        }
        XCTAssertEqual(tiles[1].size.width, 408)
        let expanded = try Self.pixels(tiles[1].view, tiles[1].size)
        XCTAssertLessThanOrEqual(WidgetSnapshotTests.changed(expanded, try Self.pixels(island(ActivityPresentation(region: .islandExpanded, slot: "s", state: state)), tiles[1].size)),
                                 WidgetSnapshotTests.changedTolerance)
        XCTAssertGreaterThan(WidgetSnapshotTests.changed(expanded, try Self.pixels(island(ActivityRegionView(region: .islandExpanded, slot: "s", state: state)), tiles[1].size)),
                             WidgetSnapshotTests.changedTolerance, "the presentation's inset is too little to be seen here")
        func small(_ region: ActivityRegion) -> some View {
            ActivityPresentation(region: region, slot: "s", state: state).frame(minWidth: 37, minHeight: 37)
                .background(.black, in: Capsule()).environment(\.colorScheme, .dark)
        }
        let minimal = try Self.pixels(tiles[3].view, tiles[3].size)
        XCTAssertLessThanOrEqual(WidgetSnapshotTests.changed(minimal, try Self.pixels(small(.islandMinimal), tiles[3].size)), WidgetSnapshotTests.changedTolerance)
        XCTAssertGreaterThan(WidgetSnapshotTests.changed(minimal, try Self.pixels(small(.islandCompactLeading), tiles[3].size)), WidgetSnapshotTests.changedTolerance)
    }

    /// The compact pair stands either side of the camera, each region in its own place. Mutant: the
    /// two swapped, or drawn from one region.
    func testTheCompactPairStandsEitherSideOfTheCamera() throws {
        let state = Self.state(##"{"families": {"lockScreen": {"kind": "text", "text": "x"}, "islandCompactLeading": {"kind": "shape", "shape": "rectangle", "colour": "#FF0000"}, "islandCompactTrailing": {"kind": "shape", "shape": "rectangle", "colour": "#0000FF"}}}"##)
        let tile = Self.tiles(state).tiles[2]
        let image = try XCTUnwrap(PreviewSheet.image(of: tile.view.frame(width: tile.size.width, height: tile.size.height), scale: 1))
        let bytes = PreviewSheet.pixels(image)
        var red: [Int] = [], blue: [Int] = []
        for x in 0..<image.width {
            let pixel = (image.height / 2 * image.width + x) * 4
            if bytes[pixel] > 200, bytes[pixel + 2] < 60 { red.append(x) }
            if bytes[pixel + 2] > 200, bytes[pixel] < 60 { blue.append(x) }
        }
        let gap = CGFloat(try XCTUnwrap(blue.first) - (try XCTUnwrap(red.last)))
        XCTAssertEqual(gap, ActivityPreview.camera, accuracy: 3)
        XCTAssertEqual(CGFloat(red.count), ActivityRegionView.compactBound.width, accuracy: 2)
        XCTAssertEqual(CGFloat(blue.count), ActivityRegionView.compactBound.width, accuracy: 2)
    }

    /// Mutants: one width for every phone; a card taller than the system draws; the loss not said.
    func testIsAsWideAsThePhoneAndNoTallerThanTheSystemDraws() throws {
        XCTAssertEqual(ActivityPreview.width(on: CGSize(width: 430, height: 932)), 408)
        XCTAssertEqual(ActivityPreview.width(on: CGSize(width: 852, height: 393)), 371)
        XCTAssertEqual(ActivityPreview.width(on: .zero), 371)
        // Apple's iPadOS table.
        for (screen, card) in [(CGSize(width: 1366, height: 1024), 500.0), (CGSize(width: 834, height: 1194), 425), (CGSize(width: 1024, height: 768), 425)] {
            XCTAssertEqual(ActivityPreview.width(on: screen), card)
        }
        let short = Self.state(#"{"families": {"lockScreen": {"kind": "text", "text": "x"}}}"#)
        let fits = Self.tiles(short)
        XCTAssertEqual(fits.tiles[0].size, CGSize(width: 408, height: 84))
        XCTAssertEqual(fits.advice, [])
        XCTAssertFalse(fits.tiles[0].approximate.contains { $0.contains("estimate") })
        XCTAssertTrue(Self.tiles(short, screen: CGSize(width: 402, height: 874)).tiles[0].approximate.contains { $0.contains("estimate") })
        let tall = Self.tiles(Self.state(#"{"families": {"lockScreen": {"kind": "shape", "shape": "rectangle", "height": 200}}}"#))
        XCTAssertEqual(tall.tiles[0].size.height, 160)
        XCTAssertEqual(tall.advice, ["advice: layout: lockScreen: it needs 232 pt of height and has 160; what does not fit is cut off or shortened"])

        // Words offered too little height are shortened to fit, which is a loss all the same.
        let words = Array(repeating: #"{"kind": "text", "style": "title2", "text": "\#(String(repeating: "wordy ", count: 9))"}"#, count: 6).joined(separator: ", ")
        let wrapped = Self.tiles(Self.state(#"{"families": {"lockScreen": {"kind": "vstack", "children": [\#(words)]}, "islandExpanded": {"kind": "shape", "shape": "rectangle", "height": 107}}}"#))
        XCTAssertEqual(wrapped.advice.count, 1, "\(wrapped.advice)")
        XCTAssertTrue(wrapped.advice.first?.hasPrefix("advice: layout: lockScreen: ") == true, "\(wrapped.advice)")
        // The expanded island has 107 points under the camera's band and above its lower margin.
        XCTAssertEqual(wrapped.tiles[1].size.height, 160)
        let over = Self.tiles(Self.state(##"{"families": {"lockScreen": {"kind": "text", "text": "x"}, "islandExpanded": {"kind": "shape", "shape": "rectangle", "height": 120, "colour": "#FF0000"}}}"##))
        XCTAssertEqual(over.advice, ["advice: layout: islandExpanded: it needs 120 pt of height and has 107; what does not fit is cut off or shortened"])
        // And what is said to be cut off is not in the picture.
        let image = try XCTUnwrap(PreviewSheet.image(of: over.tiles[1].view.frame(width: 408, height: 160), scale: 1))
        let bytes = PreviewSheet.pixels(image)
        let red = (0..<image.height).filter { bytes[($0 * image.width + 204) * 4] > 200 }
        XCTAssertEqual(red.first, 37)
        XCTAssertEqual(red.last, 143)
    }

    /// Each caption says what its region is drawn from. Mutant: the region's own fallback order
    /// not followed (`ActivityRegionView.source`).
    func testTheCaptionSaysWhatEachRegionIsDrawnFrom() {
        let state = Self.state(#"{"families": {"lockScreen": {"kind": "text", "text": "x"}, "islandCompactLeading": {"kind": "text", "text": "y"}}}"#)
        XCTAssertEqual(Self.tiles(state).tiles.map(\.notes),
                       [["its own tree"], ["Topo's mark, having no tree"], ["leading: its own tree", "trailing: Topo's mark, having no tree"],
                        ["Topo's mark, having no tree"], ["the lock screen's tree"]])
    }

    /// Mutant: a surface that drew nothing kept as a picture.
    func testBlankIsNoPicture() async throws {
        let blank = #"{"kind": "text", "text": " "}"#
        let reply = await run(tool(), ["preview", "job", #"{"families": {"lockScreen": {"kind": "text", "text": "x"}, "islandExpanded": \#(blank), "islandCompactLeading": \#(blank), "islandCompactTrailing": \#(blank), "islandMinimal": \#(blank), "small": \#(blank)}}"#])
        XCTAssertEqual(pictures.count, 1, reply.text)
        for surface in Self.surfaces.dropFirst() { XCTAssertTrue(reply.text.contains("blank: \(surface): preview drew nothing\n"), reply.text) }
    }
}
