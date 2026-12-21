import CoreGraphics
import Foundation
import ImageIO
import TopoCore
import TopoTools
import UniformTypeIdentifiers
import XCTest

@testable import Topo

/// The writes the phone's `topo widget` and the hub's share (`WidgetSlotEdits`): each slot's record
/// owed before its files are written and told after (a set the whole slot, an image that image), a
/// refused run opening Topo instead, a slot's next revision past the one the copy holds from its
/// record, and the slot limit counted over the person's slots, whichever device wrote them.
final class WidgetSlotEditsTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("slot-edits-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private var store: SurfaceStore { SurfaceStore(folder: folder) }

    /// What the edits told their caller, in order, and whether the slot's document was on disk then.
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var said: [String] = []
        func add(_ line: String) { lock.withLock { said.append(line) } }
        var lines: [String] { lock.withLock { said } }
    }

    private func edits(_ told: Told) -> WidgetSlotEdits {
        let store = store
        @Sendable func name(_ owed: SurfaceOwed) -> String {
            switch owed {
            case .whole: "whole"
            case .clear: "clear"
            case .parts(let toggles, let images): "parts " + (toggles.sorted() + images.sorted()).joined(separator: ",")
            }
        }
        return WidgetSlotEdits(store: store, expect: { slots, owed in
            for slot in slots { told.add("expect \(name(owed)) \(slot) \(FileManager.default.fileExists(atPath: store.url(slot: slot).path) ? "on disk" : "absent")") }
        }, changed: { slots, owed in
            for slot in slots { told.add("owe \(name(owed)) \(slot) \(FileManager.default.fileExists(atPath: store.url(slot: slot).path) ? "on disk" : "absent")") }
        })
    }

    private let document = #"{"version": 1, "families": {"systemSmall": {"kind": "text", "text": "hi"}}}"#

    func testTheRecordIsOwedBeforeTheWriteAndToldAfter() async {
        let told = Told()
        let reply = await edits(told).set("demo", document) { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertEqual(reply.text, "set: demo, revision 1\n")
        XCTAssertEqual(told.lines, ["expect whole demo absent", "owe whole demo on disk"])
    }

    /// What the slot owes that cannot be kept refuses the write: nothing is written and the expect
    /// is taken back. A call given up on before its write writes nothing either.
    func testAWriteWhoseDebtCannotBeKeptOrWhoseCallWasGivenUpOnIsNotMade() async {
        let told = Told()
        let refusing = WidgetSlotEdits(store: store, expect: { _, _ in throw CocoaError(.fileWriteUnknown) },
                                       changed: { slots, _ in for slot in slots { told.add("owe \(slot)") } },
                                       unexpect: { slots in for slot in slots { told.add("unexpect \(slot)") } })
        let reply = await refusing.set("demo", document) { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.failed, reply.text)
        XCTAssertFalse(store.slots().contains("demo"), "written though what it owes was not kept")
        XCTAssertEqual(told.lines, ["unexpect demo"])

        // The tool service gives up on the call while its expect hops to the main actor.
        let cancelled = WidgetSlotEdits(store: store, expect: { _, _ in withUnsafeCurrentTask { $0?.cancel() } }, changed: { slots, _ in for slot in slots { told.add("owe \(slot)") } },
                                        unexpect: { slots in for slot in slots { told.add("unexpect \(slot)") } })
        let document = document
        let late = await Task { await cancelled.set("late", document) { _ in .ok } }.value
        XCTAssertEqual(late.text, PhoneTool.late.text)
        XCTAssertFalse(store.slots().contains("late"), "written after the call was given up on")
        XCTAssertEqual(told.lines, ["unexpect demo", "unexpect late"])
    }

    /// A slot another device wrote is kept in the copy at the record's revision, and the next
    /// write here is the slot's next: the revision is the slot's, not this device's.
    func testTheNextRevisionPassesTheRecordsKeptHere() async {
        let told = Told()
        let record = SurfaceRecord(slot: "demo", document: document, revision: 7, updated: Date(), runner: "mac-hub")
        XCTAssertEqual(store.keep(record: record, me: "ios-phone", counting: true), .changed)
        XCTAssertEqual(store.read(slot: "demo")?.document.revision, 7)
        let first = await edits(told).set("demo", document) { _ in .ok }
        XCTAssertEqual(first.text, "set: demo, revision 8\n")
        let second = await edits(told).set("demo", document) { _ in .ok }
        XCTAssertEqual(second.text, "set: demo, revision 9\n")
    }

    /// Twelve slots are the person's, not a device's: slots another device wrote, followed into
    /// the copy, count with this device's own, and a thirteenth is refused with nothing owed.
    func testTheSlotLimitIsCountedOverThePersonsSlots() async {
        let told = Told()
        for index in 0..<(WidgetDocument.slotLimit - 1) {
            let record = SurfaceRecord(slot: "hub-\(index)", document: document, revision: 1, updated: Date(), runner: "mac-hub")
            XCTAssertEqual(store.keep(record: record, me: "ios-phone"), .changed)
        }
        let own = await edits(told).set("mine", document) { _ in .ok }
        XCTAssertEqual(own.status, ToolReply.ok, own.text)
        let refused = Told()
        let over = await edits(refused).set("one-more", document) { _ in .ok }
        XCTAssertEqual(over.status, ToolReply.refused)
        XCTAssertEqual(over.text, "topo: there are \(WidgetDocument.slotLimit) slots already; clear one first\n")
        XCTAssertEqual(refused.lines, [])
        // A slot another device wrote is the person's to rewrite from here.
        let rewrite = await edits(refused).set("hub-0", document) { _ in .ok }
        XCTAssertEqual(rewrite.status, ToolReply.ok, rewrite.text)
    }

    /// #1041: a clock in a zone this system does not know is refused at the set with the zone
    /// named, as the phone's tool and the hub's both answer it (they share this set), and the rest
    /// of the slot is written; a known zone is taken without a word.
    func testAnUnknownZoneIsRefusedAtTheSetWithTheZoneNamed() async throws {
        let told = Told()
        let clocks = #"{"version": 1, "families": {"systemSmall": {"kind": "vstack", "children": [{"kind": "text", "text": "London", "clock": "Europe/Lodnon"}, {"kind": "text", "text": "Chicago", "clock": "America/Chicago", "format": "h:mm a"}]}}}"#
        let reply = await edits(told).set("clocks", clocks) { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.refused, reply.text)
        XCTAssertTrue(reply.text.contains(#"clock is "Europe/Lodnon", not a time zone this system knows"#), reply.text)
        let kept = try XCTUnwrap(store.read(slot: "clocks")).document
        guard case .stack(let stack) = try XCTUnwrap(kept.families[.systemSmall]),
              case .text(let london) = stack.children[0], case .text(let chicago) = stack.children[1] else { return XCTFail("not two texts") }
        XCTAssertNil(london.clock)
        XCTAssertEqual(london.text, "London")
        XCTAssertEqual(chicago.clock, .init(zone: TimeZone(identifier: "America/Chicago")!, format: .hours12))
        let known = await edits(Told()).set("clocks", clocks.replacingOccurrences(of: "Lodnon", with: "London")) { _ in .ok }
        XCTAssertEqual(known.status, ToolReply.ok, known.text)
    }

    func testARefusedRunOpensTopoInsteadAndAnUncheckedOneIsSaid() async throws {
        let told = Told()
        let controls = #"""
        {"version": 1, "families": {"systemSmall": {"kind": "hstack", "children": [
          {"kind": "button", "id": "a", "label": [{"kind": "text", "text": "A"}], "action": {"kind": "run", "topo": ["home", "scene", "Night"]}},
          {"kind": "button", "id": "b", "label": [{"kind": "text", "text": "B"}], "action": {"kind": "run", "topo": ["notify", "hi"]}}
        ]}}}
        """#
        let reply = await edits(told).set("demo", controls) { control in
            control.id == "a" ? .refused("is not allowed here") : .unchecked("judged at the tap")
        }
        XCTAssertEqual(reply.status, ToolReply.refused)
        XCTAssertEqual(reply.text, """
        set: demo, revision 1
        refused: a: its run is not allowed here; it opens Topo instead
        unchecked: b: judged at the tap

        """)
        let kept = try XCTUnwrap(store.read(slot: "demo")).document
        XCTAssertEqual(kept.controls["a"]?.action, .open)
        XCTAssertEqual(kept.controls["b"]?.action, .run(["notify", "hi"]))
    }

    /// A chart whose x axis runs past its lines is set as written, with status 0 and an advice line,
    /// which the slot's notes keep.
    func testAStretchedChartIsSetWithAdvice() async throws {
        let told = Told()
        let chart = #"{"version": 1, "families": {"systemSmall": {"kind": "chart", "series": [{"points": [[0, 10], [7, 14], [14, 18]]}], "band": {"points": [[0, 8, 12], [24, 9, 14]]}}}}"#
        let reply = await edits(told).set("demo", chart) { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        let advice = "advice: families.systemSmall.x runs 0.0 to 24.0 for the band, past the series' 0.0 to 14.0, so the lines stop short of the plot's sides; with the band, the markers and x's min and max within 0.0 to 14.0 they reach them"
        XCTAssertEqual(reply.text, "set: demo, revision 1\n\(advice)\n")
        XCTAssertEqual(store.notes(slot: "demo"), [advice])
    }

    /// Steps past what the first timeline holds are set as written, with status 0 and an advice
    /// line saying how far that timeline reaches and that the rest waits on WidgetKit's reloads,
    /// which the slot's notes keep; a step the reader refuses is said as refused, the rest written.
    /// Both minds' `set` say this, since both call here.
    func testStepsPastTheFirstTimelineAreAdvised() async throws {
        let told = Told()
        let start = Date().addingTimeInterval(3600)
        let steps = (0..<40).map { #"{"at": "\#(WidgetReader.dates.string(from: start + Double($0) * 1800))", "set": {"t": {"text": "s\#($0)"}}}"# }
        let document = #"{"version": 1, "families": {"systemSmall": {"kind": "text", "id": "t", "text": "base"}}, "timeline": [\#(steps.joined(separator: ", "))]}"#
        let reply = await edits(told).set("demo", document) { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        let lines = reply.text.split(separator: "\n").map(String.init)
        let advice = try XCTUnwrap(lines.first { $0.hasPrefix("advice: timeline: ") }, reply.text)
        let reach = WidgetReader.dates.string(from: start + 30 * 1800)
        XCTAssertTrue(advice.contains("its steps run to \(WidgetReader.dates.string(from: start + 39 * 1800))"), advice)
        XCTAssertTrue(advice.contains("systemSmall's first, with its caret's and minutes' moments, reaches \(reach)"), advice)
        XCTAssertEqual(store.notes(slot: "demo"), [advice])
        XCTAssertEqual(store.read(slot: "demo")?.document.steps.count, 40)

        let few = #"{"version": 1, "families": {"systemSmall": {"kind": "text", "id": "t", "text": "base"}}, "timeline": [\#(steps[0]), {"at": "never", "set": {"t": {"text": "x"}}}]}"#
        let refused = await edits(told).set("other", few) { _ in .ok }
        XCTAssertEqual(refused.status, ToolReply.refused, refused.text)
        XCTAssertTrue(refused.text.contains("refused: timeline[1].at is not an ISO 8601 date and time, and the step was dropped"), refused.text)
        XCTAssertFalse(refused.text.contains("advice:"), refused.text)
        XCTAssertEqual(store.read(slot: "other")?.document.steps.count, 1)
    }

    /// A run the judge finds sensitive keeps its call and asks for unlock, said with status 0, as
    /// does a request, which asks whatever the judge says; the kept document carries it.
    func testAnUnlockIsSaidAndKept() async throws {
        let told = Told()
        let controls = #"""
        {"version": 1, "families": {"systemSmall": {"kind": "hstack", "children": [
          {"kind": "button", "id": "a", "label": [{"kind": "text", "text": "A"}], "action": {"kind": "run", "topo": ["home", "scene", "Leave"]}},
          {"kind": "button", "id": "r", "label": [{"kind": "text", "text": "R"}], "action": {"kind": "request", "url": "https://a.example/x"}}
        ]}}}
        """#
        let reply = await edits(told).set("demo", controls) { control in
            control.id == "a" ? .unlock("runs a scene that sets a lock") : .ok
        }
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertTrue(reply.text.contains("unlock: a: runs a scene that sets a lock"), reply.text)
        XCTAssertTrue(reply.text.contains("unlock: r: makes a request"), reply.text)
        let kept = try XCTUnwrap(store.read(slot: "demo")).document
        XCTAssertEqual(kept.controls["a"]?.unlock, true)
        XCTAssertEqual(kept.controls["a"]?.action, .run(["home", "scene", "Leave"]))
        XCTAssertEqual(kept.controls["r"]?.unlock, true)
    }

    /// A call kept unread that asks for unlock is said as both, whether the judge says both (the
    /// phone's, for a sensitive tool with no reader or a lock's target with no home loaded) or
    /// only unchecked while the action asks for unlock itself (the hub's, which judges every run
    /// unchecked): `unchecked:` and `unlock:` lines, the unchecked kept in the notes, and the
    /// control's unlock kept.
    func testAnUncheckedUnlockIsSaidAsBoth() async throws {
        let told = Told()
        let controls = #"""
        {"version": 1, "families": {"systemSmall": {"kind": "hstack", "children": [
          {"kind": "button", "id": "p", "label": [{"kind": "text", "text": "P"}], "action": {"kind": "run", "topo": ["home", "set", "Door", "lock", "1"]}},
          {"kind": "button", "id": "h", "label": [{"kind": "text", "text": "H"}], "action": {"kind": "run", "topo": ["control", "secret", "set"]}}
        ]}}}
        """#
        let reply = await edits(told).set("demo", controls) { control in
            control.id == "p" ? .unchecked("no home is loaded", unlock: "sets a lock's target") : .unchecked("runs on the phone")
        }
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        for line in ["unchecked: p: no home is loaded", "unlock: p: sets a lock's target",
                     "unchecked: h: runs on the phone", "unlock: h: "] {
            XCTAssertTrue(reply.text.contains(line), "\(line): \(reply.text)")
        }
        XCTAssertEqual(store.notes(slot: "demo").filter { $0.hasPrefix("unchecked: ") }.count, 2, "\(store.notes(slot: "demo"))")
        let kept = try XCTUnwrap(store.read(slot: "demo")).document
        XCTAssertEqual(kept.controls["p"]?.unlock, true)
        XCTAssertEqual(kept.controls["h"]?.unlock, true)
    }

    func testAnUnreadableDocumentOwesNothing() async {
        let told = Told()
        let reply = await edits(told).set("demo", "not json") { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.usage)
        XCTAssertEqual(told.lines, [])
    }

    func testClearingEverySlotOwesEachAClear() async {
        let told = Told()
        _ = await edits(told).set("alpha", document) { _ in .ok }
        _ = await edits(told).set("beta", document) { _ in .ok }
        let cleared = Told()
        let reply = await edits(cleared).clear(nil)
        XCTAssertEqual(reply.text, "cleared: alpha, beta\n")
        XCTAssertEqual(cleared.lines, ["expect whole alpha on disk", "expect whole beta on disk", "owe clear alpha absent", "owe clear beta absent"])
    }

    func testARefusedImageOwesNothing() async {
        let told = Told()
        let reply = await edits(told).image(slot: "demo", name: "photo") { throw WidgetSlotEdits.ImageRefusal("/x.png is not a PNG, JPEG or HEIC") }
        XCTAssertEqual(reply.status, ToolReply.refused)
        XCTAssertEqual(reply.text, "topo: /x.png is not a PNG, JPEG or HEIC; nothing was copied\n")
        XCTAssertEqual(told.lines, [])
    }

    /// An image owes that image alone, laid on the slot's record as it is when it is saved.
    func testAnImageOwesThatImage() async {
        let told = Told()
        _ = await edits(told).set("demo", document) { _ in .ok }
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let reply = await edits(told).image(slot: "demo", name: "photo") { png }
        XCTAssertEqual(reply.text, "image: demo/photo\n")
        XCTAssertEqual(Array(told.lines.suffix(2)), ["expect parts photo demo on disk", "owe parts photo demo on disk"])
    }

    /// A picture of noise `side` pixels square, as a JPEG small enough to pass the input's bound,
    /// whose kept PNG is many times larger: what the input's bound does not hold (#1019).
    private func noise(_ side: Int) throws -> URL {
        var pixels = (0..<side * side * 4).map { $0 % 4 == 3 ? UInt8(255) : UInt8.random(in: 0...255) }
        let context = try XCTUnwrap(CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("noise.jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.2] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// A slot's kept PNGs are held to `WidgetArchive.imageBudget` together, since WidgetKit
    /// archives each one a widget draws at its kept bytes: a JPEG of noise within the input's
    /// 512 KB keeps a PNG of over a quarter of it, so the slot's fourth image would once have
    /// been taken and drawn a blank widget. The one past the budget is refused with a reply that
    /// names the condition, and an image put again under its own name is counted in its place.
    func testASlotsImagesAreHeldToTheArchiveBudget() async throws {
        let url = try noise(768)
        let png = try WidgetSlotEdits.png(file: open(url.path, O_RDONLY), path: url.path)
        XCTAssertGreaterThan(png.count, WidgetArchive.imageBudget / 4, "four of these pass the input's bound and not the archive")
        let fit = WidgetArchive.imageBudget / png.count
        XCTAssertGreaterThanOrEqual(fit, 1)
        let writes = edits(Told())
        for index in 0..<fit {
            let reply = await writes.image(slot: "demo", name: "noise\(index)") { png }
            XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        }
        let past = await writes.image(slot: "demo", name: "past") { png }
        XCTAssertEqual(past.status, ToolReply.refused, past.text)
        XCTAssertTrue(past.text.hasPrefix("topo: past is kept as a PNG of \(WidgetArchive.megabytes(png.count)), and with the slot's other images (\(WidgetArchive.megabytes(fit * png.count))) \(WidgetArchive.megabytes((fit + 1) * png.count)), past the 3.0 MB a slot's images may come to: "), past.text)
        XCTAssertTrue(past.text.contains("WidgetKit archives a widget's images in its timeline and draws a widget whose timeline passes 10.0 MB as a blank box"), past.text)
        XCTAssertTrue(past.text.hasSuffix("; nothing was copied\n"), past.text)
        XCTAssertFalse(store.imageNames(slot: "demo").contains("past"))
        let again = await writes.image(slot: "demo", name: "noise0") { png }
        XCTAssertEqual(again.status, ToolReply.ok, again.text)
    }

    /// Two image calls for one slot that both pass the first look, each waiting on `expect` until
    /// the other has passed it too, are judged again as each writes: the slot keeps to the
    /// budget, and the call refused takes back what it told `expect`.
    func testImageCallsRacingOnOneSlotKeepToTheBudget() async throws {
        let url = try noise(768)
        let png = try WidgetSlotEdits.png(file: open(url.path, O_RDONLY), path: url.path)
        let fit = WidgetArchive.imageBudget / png.count
        let edits = edits(Told())
        for index in 0..<(fit - 1) {
            let reply = await edits.image(slot: "demo", name: "noise\(index)") { png }
            XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        }
        // Room for one more: each call passes the first look, then waits until both have.
        let gate = Gate(count: 2)
        let unexpected = Told()
        var made = WidgetSlotEdits(store: store, expect: { _, _ in await gate.arrive() }, changed: { _, _ in })
        made.unexpect = { slots in unexpected.add(slots.joined()) }
        let racing = made
        async let first = racing.image(slot: "demo", name: "first") { png }
        async let second = racing.image(slot: "demo", name: "second") { png }
        let replies = await [first, second]
        XCTAssertEqual(replies.filter { $0.status == ToolReply.ok }.count, 1, replies.map(\.text).joined())
        XCTAssertEqual(replies.filter { $0.status == ToolReply.refused }.count, 1, replies.map(\.text).joined())
        XCTAssertTrue(replies.contains { $0.text.contains("past the 3.0 MB a slot's images may come to") }, replies.map(\.text).joined())
        let kept = store.imageNames(slot: "demo").reduce(0) { $0 + (store.imageData(slot: "demo", name: $1)?.count ?? 0) }
        XCTAssertLessThanOrEqual(kept, WidgetArchive.imageBudget)
        XCTAssertEqual(store.imageNames(slot: "demo").count, fit)
        XCTAssertEqual(unexpected.lines, ["demo"])
    }

    /// Holds each arrival until `count` have arrived.
    private actor Gate {
        let count: Int
        private var arrived = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(count: Int) { self.count = count }
        func arrive() async {
            arrived += 1
            if arrived >= count {
                for waiter in waiting { waiter.resume() }
                waiting = []
            } else {
                await withCheckedContinuation { waiting.append($0) }
            }
        }
    }
}
