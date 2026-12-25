import Foundation
import ImageIO
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// A tool in the table with no argument reader of its own.
private struct NamedTool: Tool {
    let name: String
    var summary: String { name }
    var usage: String { name }
    func run(_ arguments: [String]) async -> ToolReply { .ok("") }
}

/// Review Focus 2, 4 and 5 of docs/plans/preview-in-app.md: `topo widget preview` judges a document
/// as `set` does and draws the families `set` would draw, writes nothing but its pictures, and
/// writes none of them under a login that ended.
@MainActor
final class WidgetPreviewTests: XCTestCase {
    private var folder: URL!
    private var home: URL!
    private var reloads: [String] = []
    private var scheduled: [@MainActor () -> Void] = []
    private var asked: [URL] = []
    private var sync: SurfaceSync!
    private var login: LoginLife!
    /// Run once the pictures are drawn and encoded, before the login is judged.
    private var onRendered: @MainActor () -> Void = {}

    static let canvas = PreviewSheet.Canvas(column: 400, maxHeight: 320, scale: 1)
    /// How many pictures an iPhone makes of a document whose `default` fills every family: its own
    /// families, the extra large only where the document gives it a tree, and the watch's.
    static let every = phoneFamilies.count + WatchPreview.families.count

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-preview-\(UUID().uuidString)")
        home = folder.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        reloads = []
        scheduled = []
        asked = []
        login = LoginLife()
        onRendered = {}
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func store(_ name: String = "Surfaces") -> SurfaceStore { SurfaceStore(folder: folder.appendingPathComponent(name)) }

    /// The tool over a store of its own, with a reloader, a sync and a local-network ask that
    /// each record what they are asked: `notify` has a reader, `calendar` none (and needs unlock).
    private func tool(_ store: SurfaceStore) -> WidgetTool {
        let reloader = SurfaceReloader(reloadKind: { [unowned self] in reloads.append($0) }, reloadEverything: {},
                                       schedule: { [unowned self] _, body in scheduled.append(body) })
        let records = InMemoryRecordDatabase()
        let sync = SurfaceSync(records: { SurfaceRecords(database: records) }, ensureZone: {}, store: { store },
                               runner: "phone-test", defaults: UserDefaults(suiteName: "widget-preview-\(UUID().uuidString)")!,
                               login: LoginLife())
        self.sync = sync
        let notify = NotifyTool(scheduler: UserNotificationScheduler(), authorizer: NotificationAuthorizer(), broker: PermissionBroker())
        let tools: [any Tool] = [notify, NamedTool(name: "calendar"), NamedTool(name: "widget")]
        let home = home!
        return WidgetTool(judge: WidgetRunJudge(home: nil, tools: { tools }), store: { store }, reloader: { reloader },
                          sync: { sync }, home: { home }, placed: { [] }, askLocal: { [unowned self] in asked.append($0) },
                          appearance: { .light }, canvas: { Self.canvas },
                          rendered: { [unowned self] in onRendered() })
    }

    private func run(_ tool: WidgetTool, _ arguments: [String]) async -> ToolReply {
        let epoch = login.epoch
        return await ToolCall.$context.withValue(epoch) { await tool.run(arguments) }
    }

    /// The families an iPhone previews of a document that gives the extra large no tree of its own.
    static let phoneFamilies = SurfacePresentation.families.map(WidgetFamilyName.init).filter { $0 != .systemExtraLarge }

    private var pictures: [URL] {
        let folder = home.appendingPathComponent(PreviewFiles.folder)
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
    }

    /// Every family, a control `set` refuses (a tool the table lacks), one it cannot check and
    /// that asks for unlock, and a request to the home network, which `set` asks local network
    /// access for.
    static let document = #"""
    {"families": {
      "systemSmall": {"kind": "vstack", "children": [
        {"kind": "text", "text": "Small"},
        {"kind": "button", "id": "nope", "label": [{"kind": "text", "text": "No"}], "action": {"kind": "run", "topo": ["nosuchtool", "x"]}},
        {"kind": "button", "id": "cal", "label": [{"kind": "text", "text": "Cal"}], "action": {"kind": "run", "topo": ["calendar", "today"]}},
        {"kind": "button", "id": "lamp", "label": [{"kind": "text", "text": "Lamp"}], "action": {"kind": "request", "method": "POST", "url": "http://lamp.local/on"}}
      ]},
      "default": {"kind": "text", "text": "Everywhere else"}
    }}
    """#

    /// The lines both answers share: what the reader and the judge said.
    private static func judging(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("refused:") || $0.hasPrefix("unchecked:") || $0.hasPrefix("unlock:") }
    }

    /// Mutant: the preview reading the document itself rather than through `WidgetSlotEdits.judge`
    /// (a refused run kept, the slot limit or `_default` not judged).
    func testJudgesAsSet() async throws {
        let previewStore = store("preview"), setStore = store("set")
        let preview = await run(tool(previewStore), ["preview", "demo", Self.document])
        let set = await run(tool(setStore), ["set", "demo", Self.document])
        XCTAssertEqual(preview.status, set.status, preview.text)
        XCTAssertFalse(Self.judging(set.text).isEmpty)
        XCTAssertEqual(Self.judging(preview.text), Self.judging(set.text))
        XCTAssertTrue(preview.text.contains("refused: nope: its run"), preview.text)
        XCTAssertTrue(preview.text.contains("unlock: cal:"), preview.text)

        // The refusals before the reader are the set's, word for word.
        for (slot, text) in [("_default", Self.document), ("Not A Slot", Self.document), ("demo", "not json")] {
            let previewed = await run(tool(previewStore), ["preview", slot, text])
            let wouldSet = await run(tool(store("refusals")), ["set", slot, text])
            XCTAssertEqual(previewed.status, wouldSet.status, slot)
            XCTAssertEqual(previewed.text, wouldSet.text, slot)
        }
        // The limit is the set's, counted over the slots the copy holds.
        let full = store("full")
        let one = WidgetDocument.read(#"{"families": {"default": {"kind": "text", "text": "x"}}}"#).document
        for index in 0..<WidgetDocument.slotLimit { _ = try full.write(one, slot: "s\(index)") }
        let previewed = await run(tool(full), ["preview", "thirteenth", Self.document])
        XCTAssertEqual(previewed.status, ToolReply.refused)
        XCTAssertTrue(previewed.text.contains("slots already"), previewed.text)
    }

    /// Review Focus 10: a hub's call keeps its pictures in records named for the call and writes
    /// nothing into the guest's home, nor sweeps it; a login ended after the render saves none.
    /// Mutant: `RemotePreview.current` not read, so the call writes into `previews/`, or the
    /// guest's sweep run for it.
    func testAHubsCallKeepsItsPicturesInRecords() async throws {
        // An old picture of the tool's own, which the phone's own preview would sweep.
        let old = try PreviewFiles.write([("systemSmall", Data("old".utf8))], slot: "demo", at: Date(timeIntervalSinceNow: -8 * 86400), under: home)
        let oldFile = home.appendingPathComponent(PreviewFiles.folder).appendingPathComponent(try XCTUnwrap(old.first?.split(separator: "/").last.map(String.init)))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86400)], ofItemAtPath: oldFile.path)
        let database = InMemoryRecordDatabase()
        let phone = DeviceID("phone-test"), call = "0badf00d-0000-4000-8000-00000000c0de"
        let remote = RemotePreview(call: call, save: { n, png in
            try await PreviewImages.save(call: call, n: n, data: png, by: phone, to: database)
        })
        let widget = tool(store())
        let reply = await RemotePreview.$current.withValue(remote) { await run(widget, ["preview", "demo", Self.document]) }
        XCTAssertEqual(pictures.map(\.lastPathComponent), [oldFile.lastPathComponent], "a hub's preview wrote into the guest's home, or swept it")
        let named = reply.text.split(separator: "\n").map(String.init).filter { $0.hasPrefix(PreviewImages.prefix) }
        XCTAssertEqual(named.count, Self.every, reply.text)
        XCTAssertLessThanOrEqual(Self.every, PreviewImages.most, "more pictures than a hub's call carries")
        for n in named.indices.map({ $0 + 1 }) {
            XCTAssertTrue(named[n - 1].hasPrefix(PreviewImages.recordID(call: call, n: n).name + " | "), named[n - 1])
            let png = try await PreviewImages.fetch(call: call, n: n, from: phone, in: database)
            XCTAssertEqual(png?.prefix(4), Data([0x89, 0x50, 0x4e, 0x47]), "picture \(n) is no PNG")
        }
        XCTAssertFalse(reply.text.contains(WidgetTool.showThem), "the phone put the line that is the hub's to put")
        // A login that ends once the pictures are drawn saves none of them.
        let later = InMemoryRecordDatabase(), again = "feedface-0000-4000-8000-00000000c0de"
        let ending = RemotePreview(call: again, save: { n, png in
            try await PreviewImages.save(call: again, n: n, data: png, by: phone, to: later)
        })
        onRendered = { [unowned self] in login.runTeardowns() }
        let ended = await RemotePreview.$current.withValue(ending) { await run(widget, ["preview", "demo", Self.document]) }
        XCTAssertEqual(ended.status, ToolReply.failed, ended.text)
        XCTAssertTrue(ended.text.contains("has ended"), ended.text)
        let kept = try await later.records(ofType: TurnAttachment.recordType)
        XCTAssertEqual(kept, [], "a call whose login ended saved its pictures")
        XCTAssertEqual(pictures.map(\.lastPathComponent), [oldFile.lastPathComponent])
        try FileManager.default.removeItem(at: oldFile)
    }

    /// Review Focus 5 and 10: a hub's call judges its login and its bound before each save, so a
    /// call that ends or is given up on between two pictures saves no more. Mutant: either judged
    /// once, before the first save, or not at all.
    func testAHubsCallJudgesEachSave() async throws {
        let three = [Data("1".utf8), Data("2".utf8), Data("3".utf8)]
        let life = LoginLife()
        let ending = Saves()
        let ends = RemotePreview(call: "c", save: { n, _ in
            await ending.add(n)
            if n == 1 { await MainActor.run { life.moveEpoch() } }
        })
        guard case .ended = await ends.keep(three, login: life.epoch) else {
            return XCTFail("a login that ended between two saves was not said")
        }
        let endedSaves = await ending.made
        XCTAssertEqual(endedSaves, [1], "a picture was saved after the login ended")

        let quitting = Saves()
        let epoch = LoginLife().epoch
        let quits = RemotePreview(call: "c", save: { n, _ in
            await quitting.add(n)
            if n == 1 { withUnsafeCurrentTask { $0?.cancel() } }
        })
        // In a task of its own, so the cancel is the call's and not the test's.
        let given = await Task { await quits.keep(three, login: epoch) }.value
        guard case .givenUp = given else { return XCTFail("a call given up on between two saves was not said") }
        let quitSaves = await quitting.made
        XCTAssertEqual(quitSaves, [1], "a picture was saved after the call was given up on")
    }

    /// Review Focus 10: no argument of the guest's own `topo` makes a preview keep its pictures in
    /// records. Mutant: a `RemotePreview` made from a flag of the arguments.
    func testArgumentsCannotAskForRecords() async throws {
        let call = "0badf00d-0000-4000-8000-00000000c0de"
        for extra in [["--call", call], ["--records"], ["--appearance", "light", "--call", call], ["--remote", call]] {
            let reply = await run(tool(store()), ["preview", "demo", Self.document] + extra)
            XCTAssertFalse(reply.text.contains(PreviewImages.prefix), "\(extra): \(reply.text)")
        }
    }

    /// Mutant: a family an extension offers left out, or a tile saying its tree is its own when
    /// it is the default's.
    func testDrawsTheFamiliesSetWould() async throws {
        let reply = await run(tool(store()), ["preview", "demo", Self.document])
        let lines = reply.text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("\(PreviewFiles.guestHome)/") }
        XCTAssertEqual(lines.count, Self.every, reply.text)
        for (line, watch) in zip(lines.suffix(WatchPreview.families.count), WatchPreview.families) {
            XCTAssertTrue(line.contains("-demo-\(watch.surface)-") && line.contains("the default's tree"), line)
        }
        XCTAssertTrue(reply.text.contains(WatchPreview.unchecked + "\n" + WatchPreview.noCorner + "\n"), reply.text)
        // The answer tells the mind to show the pictures, not only Read them.
        XCTAssertEqual(reply.text.split(separator: "\n").last.map(String.init), WidgetTool.showThem, reply.text)
        for (line, family) in zip(lines, Self.phoneFamilies) {
            XCTAssertTrue(line.contains("-demo-\(family.rawValue)-"), line)
            XCTAssertTrue(line.contains(family == .systemSmall ? "its own tree" : "the default's tree"), line)
        }
        XCTAssertEqual(pictures.count, lines.count)
        for picture in pictures {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(picture as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), picture.lastPathComponent)
            XCTAssertEqual(CGFloat(image.width), Self.canvas.column * Self.canvas.scale, picture.lastPathComponent)
        }

        // A document of one family and no default fills that family alone.
        let one = await run(tool(store("one")), ["preview", "one", #"{"families": {"accessoryRectangular": {"kind": "text", "text": "Hi"}}}"#])
        XCTAssertEqual(one.status, ToolReply.ok, one.text)
        XCTAssertEqual(one.text.split(separator: "\n").filter { $0.hasPrefix("\(PreviewFiles.guestHome)/") }.count, 2, one.text)
        XCTAssertTrue(one.text.contains("-one-watchRectangular-"), one.text)
        XCTAssertFalse(one.text.contains(WatchPreview.noCorner), one.text)
        XCTAssertTrue(one.text.contains("not filled: systemSmall, systemMedium, systemLarge, accessoryCircular, accessoryInline"), one.text)
    }

    /// `preview` refuses what `set` would refuse for drawing nothing, and says so; what `set` takes
    /// with a family blank, a chart alone by default (whose loss on the Lock Screen's line the
    /// reader notes) or a tree a step fills, it draws and says beside the blank family why.
    /// Mutants: every blank family refused; a default blank in one family refused; the refusal not said.
    func testABlankFamilyIsJudgedAsSetJudgesIt() async throws {
        let made = tool(store())
        let chart = #"{"families": {"default": {"kind": "chart", "series": [{"points": [[0, 1], [1, 4], [2, 2]]}]}}}"#
        let line = "advice: layout: accessoryInline: the default's tree draws nothing here: this family keeps one text and one glyph\n"
        let drawn = await run(made, ["preview", "chart", chart])
        XCTAssertTrue(drawn.text.contains("blank: accessoryInline: preview drew nothing\n") && drawn.text.contains(line), drawn.text)
        XCTAssertFalse(drawn.text.contains("would refuse it"), drawn.text)
        XCTAssertEqual(pictures.count, Self.every - 2, "the line on the phone and on the watch are the only ones blank")
        let set = await run(made, ["set", "chart", chart])
        XCTAssertTrue(set.text.hasPrefix("set: chart, revision 1\n") && set.text.contains(line), set.text)
        // The reader notes the chart's loss on the line, which alone makes status 6. Words that a bar
        // the colour of the ground pushes past the edge of the Lock Screen's round and wide sizes are
        // noted by nothing, and the line has words of its own: the default is blank there, and taken.
        let pushed = ##"{"families": {"default": {"kind": "vstack", "children": [{"kind": "shape", "shape": "rectangle", "height": 300, "colour": ["#FFFFFF", "#FFFFFF"]}, {"kind": "text", "text": "Hello"}]}, "accessoryInline": {"kind": "text", "text": "Hi"}}, "tint": ["#FFFFFF", "#FFFFFF"]}"##
        for call in ["preview", "set"] {
            let reply = await run(made, [call, "pushed", pushed])
            XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
            XCTAssertTrue(reply.text.contains("advice: layout: accessoryCircular: the default's tree draws nothing here\n"), reply.text)
            XCTAssertFalse(reply.text.contains("systemLarge: the default's tree draws nothing"), reply.text)
        }
        let later = #"{"families": {"systemSmall": {"kind": "text", "id": "t", "text": " "}}, "timeline": [{"at": "2090-06-15T12:00:00Z", "set": {"t": {"text": "Noon"}}}]}"#
        for call in ["preview", "set"] {
            let reply = await run(made, [call, "later", later])
            XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
            XCTAssertTrue(reply.text.contains("advice: layout: systemSmall: its tree draws nothing here until 2090-06-15T"), reply.text)
        }
        let nothing = #"{"families": {"default": {"kind": "text", "text": " "}}}"#
        let why = "the default tree draws nothing in any family that uses it, so a widget would be empty"
        let blank = await run(made, ["preview", "empty", nothing])
        XCTAssertEqual(blank.status, ToolReply.refused, blank.text)
        XCTAssertTrue(blank.text.contains("refused: the phone's topo widget set would refuse it: \(why)\n"), blank.text)
        let refused = await run(made, ["set", "empty", nothing])
        XCTAssertEqual(refused.status, ToolReply.refused, refused.text)
        XCTAssertEqual(refused.text, "topo: \(why); nothing was written\n")
        XCTAssertFalse(store().slots().contains("empty"))
    }

    /// `scripts/hub-preview-measure.sh` draws a document the reader keeps whole: with a part refused
    /// a preview answers status 6, and the measurement stops at its first. Mutant: a node of a kind
    /// there is not.
    func testTheMeasuredDocumentIsKeptWhole() async throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/hub-preview-measure.sh")
        let line = try XCTUnwrap(String(contentsOf: script, encoding: .utf8).split(separator: "\n").first { $0.hasPrefix("doc='") })
        let document = String(line.dropFirst(5).dropLast())
        XCTAssertEqual(WidgetDocument.read(document).notes, [])
        let reply = await run(tool(store()), ["preview", "measure", document])
        XCTAssertEqual(reply.status, 0, reply.text)
        XCTAssertEqual(pictures.count, Self.every, reply.text)
    }

    /// A preview is drawn at this phone's sizes, and says what of it does not fit there. Mutants:
    /// the tiles drawn at the reference phone's sizes; the layout's lines left out of the answer.
    func testDrawsAtThePhonesSizesAndSaysTheLayout() async throws {
        var made = tool(store())
        made.phone = { WidgetPreview.Phone(screen: CGSize(width: 375, height: 667), typeSize: .large) }
        let tall = #"{"families": {"systemSmall": {"kind": "vstack", "children": [{"kind": "shape", "shape": "rectangle", "height": 120}]}}}"#
        let reply = await run(made, ["preview", "fit", tall])
        XCTAssertTrue(reply.text.contains("148×148 pt"), reply.text)
        XCTAssertTrue(reply.text.contains("advice: layout: systemSmall: the tree needs 116×120 pt and has 116×116 pt"), reply.text)
    }

    /// `preview` and `set` read the sizes the extension kept. Mutants: either call made without them; the
    /// placed widgets not asked for.
    func testThePhonesOwnSizesAreReadFromTheStore() async throws {
        let store = store()
        try store.keepSize(CGSize(width: 150, height: 150), family: .systemSmall, now: Date())
        let tall = #"{"families": {"systemSmall": {"kind": "vstack", "children": [{"kind": "shape", "shape": "rectangle", "height": 125}]}}}"#
        let line = "advice: layout: systemSmall: the tree needs 118×125 pt and has 118×118 pt"
        let preview = await run(tool(store), ["preview", "fit", tall])
        XCTAssertTrue(preview.text.contains("150×150 pt") && preview.text.contains("the size this phone draws it at"), preview.text)
        XCTAssertTrue(preview.text.contains(line), preview.text)
        let set = await run(tool(store), ["set", "fit", tall])
        XCTAssertTrue(set.text.contains(line), set.text)
        // A month on with no other size of the family's written, it lapses, unless one is placed.
        var later = tool(store)
        later.now = { Date().addingTimeInterval(30 * 24 * 60 * 60) }
        let lapsed = await run(later, ["preview", "fit", tall])
        XCTAssertFalse(lapsed.text.contains("the size this phone draws it at"), lapsed.text)
        later.placed = { [("systemSmall", nil)] }
        let placed = await run(later, ["preview", "fit", tall])
        XCTAssertTrue(placed.text.contains("150×150 pt") && placed.text.contains(line), placed.text)
    }

    /// Review Focus 2: the images said to be missing are those the tiles draw at the preview's
    /// moment, a step's node in its id's place, as `SurfaceProvider` draws them. Mutant: the walk
    /// over `tree(for:)`, the tree before any step.
    func testMissingImagesAreTheDrawnTrees() throws {
        let now = Date()
        var document = WidgetDocument.read(#"""
        {"families": {"default": {"kind": "vstack", "children": [
          {"kind": "text", "id": "t", "text": "x"}, {"kind": "image", "name": "old"}]}}}
        """#).document
        let image = try XCTUnwrap(WidgetDocument.read(#"{"families": {"default": {"kind": "image", "name": "new"}}}"#).document.families[.default])
        // A step already past draws the image "new" where the text was.
        document.steps = [WidgetStep(at: now.addingTimeInterval(-60), nodes: [.default: ["t": image]])]
        XCTAssertEqual(WidgetPreview.missingImages(document, at: now, images: { _ in nil }), ["new", "old"],
                       "a missing image a past step draws was not said")
        // One still to come draws nothing yet.
        document.steps = [WidgetStep(at: now.addingTimeInterval(60), nodes: [.default: ["t": image]])]
        XCTAssertEqual(WidgetPreview.missingImages(document, at: now, images: { _ in nil }), ["old"])
    }

    /// Mutant: the preview calling `set`'s write, `SurfaceWrites.expect`, the reloader or the
    /// local-network ask.
    func testPreviewTouchesNothing() async throws {
        let store = store()
        let before = try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)
        let reply = await run(tool(store), ["preview", "demo", Self.document])
        XCTAssertFalse(pictures.isEmpty, reply.text)
        XCTAssertEqual(store.slots(), [])
        XCTAssertNil(store.read(slot: "demo"))
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)) ?? [], before ?? [],
                       "the app group's folder changed")
        XCTAssertEqual(store.taps().count, 0)
        XCTAssertEqual(reloads, [])
        XCTAssertTrue(scheduled.isEmpty, "a reload was scheduled")
        XCTAssertEqual(sync.pending, [])
        XCTAssertEqual(asked, [], "local network access was asked for")
    }

    /// Mutant: the login judged before the render's and the encode's awaits, or not at all.
    func testEndedLoginWritesNothing() async throws {
        let store = store()
        // An old picture of the tool's own, which a preview's sweep would take: nothing is taken
        // under a login that ended either.
        let old = try PreviewFiles.write([("systemSmall", Data("old".utf8))], slot: "demo", at: Date(timeIntervalSinceNow: -8 * 86400), under: home)
        let oldFile = home.appendingPathComponent(PreviewFiles.folder).appendingPathComponent(try XCTUnwrap(old.first?.split(separator: "/").last.map(String.init)))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86400)], ofItemAtPath: oldFile.path)
        onRendered = { [unowned self] in login.end() }
        let reply = await run(tool(store), ["preview", "demo", Self.document])
        XCTAssertEqual(reply.status, ToolReply.failed, reply.text)
        XCTAssertTrue(reply.text.contains("has ended"), reply.text)
        XCTAssertEqual(pictures.map(\.lastPathComponent), [oldFile.lastPathComponent], "a picture was written, or the sweep ran, under a login that ended")
        try FileManager.default.removeItem(at: oldFile)

        // A call the tool service gave up on (its task cancelled at the bound) after the encode
        // writes nothing either, as `set` does (`PhoneTool.late`).
        login = LoginLife()
        onRendered = { withUnsafeCurrentTask { $0?.cancel() } }
        // In a task of its own, so the cancel is the call's and not the test's.
        let lateTool = tool(store)
        let late = await Task { await run(lateTool, ["preview", "demo", Self.document]) }.value
        XCTAssertEqual(late.status, PhoneTool.late.status, late.text)
        XCTAssertEqual(late.text, PhoneTool.late.text)
        XCTAssertEqual(pictures, [], "a call given up on wrote its pictures")

        // A call that carries no login draws nothing.
        onRendered = {}
        let bare = await tool(store).run(["preview", "demo", Self.document])
        XCTAssertEqual(bare.status, ToolReply.failed, bare.text)
        XCTAssertEqual(pictures, [])
    }
}

/// The pictures a `RemotePreview`'s save was handed, by number.
private actor Saves {
    var made: [Int] = []
    func add(_ n: Int) { made.append(n) }
}
