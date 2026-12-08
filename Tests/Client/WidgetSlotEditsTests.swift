import Foundation
import TopoTools
import XCTest

@testable import Topo

/// The writes the phone's `topo widget` and the hub's share (`WidgetSlotEdits`): each slot's record
/// owed before its files are written and told after, a refused run opening Topo instead, and a
/// slot's next revision past every one its writer has given, the one on its record included.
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
        return WidgetSlotEdits(store: store, expect: { slots in
            for slot in slots { told.add("expect \(slot) \(FileManager.default.fileExists(atPath: store.url(slot: slot).path) ? "on disk" : "absent")") }
        }, changed: { slots, cleared in
            for slot in slots { told.add("\(cleared ? "cleared" : "changed") \(slot) \(FileManager.default.fileExists(atPath: store.url(slot: slot).path) ? "on disk" : "absent")") }
        })
    }

    private let document = #"{"version": 1, "families": {"systemSmall": {"kind": "text", "text": "hi"}}}"#

    func testTheRecordIsOwedBeforeTheWriteAndToldAfter() async {
        let told = Told()
        let reply = await edits(told).set("demo", document) { _ in .ok }
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        XCTAssertEqual(reply.text, "set: demo, revision 1\n")
        XCTAssertEqual(told.lines, ["expect demo absent", "changed demo on disk"])
    }

    /// The hub passes the revision its own record holds, so a folder younger than the record never
    /// issues a revision the record has had.
    func testTheNextRevisionPassesTheOneAbove() async {
        let told = Told()
        let first = await edits(told).set("demo", document, above: 7) { _ in .ok }
        XCTAssertEqual(first.text, "set: demo, revision 8\n")
        let second = await edits(told).set("demo", document) { _ in .ok }
        XCTAssertEqual(second.text, "set: demo, revision 9\n")
        let lower = await edits(told).set("demo", document, above: 2) { _ in .ok }
        XCTAssertEqual(lower.text, "set: demo, revision 10\n")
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
        XCTAssertEqual(cleared.lines, ["expect alpha on disk", "expect beta on disk", "cleared alpha absent", "cleared beta absent"])
    }

    func testARefusedImageOwesNothing() async {
        let told = Told()
        let reply = await edits(told).image(slot: "demo", name: "photo") { throw WidgetSlotEdits.ImageRefusal("/x.png is not a PNG, JPEG or HEIC") }
        XCTAssertEqual(reply.status, ToolReply.refused)
        XCTAssertEqual(reply.text, "topo: /x.png is not a PNG, JPEG or HEIC; nothing was copied\n")
        XCTAssertEqual(told.lines, [])
    }
}
