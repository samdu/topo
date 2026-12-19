import Foundation
import TopoCore
import TopoTools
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
}
