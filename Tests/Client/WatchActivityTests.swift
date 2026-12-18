import SwiftUI
import TopoTools
import XCTest

@testable import Topo

/// A `topo activity` on the watch (#956): its small region, read with the lock screen's budget and
/// drawn from what the activity has.
@MainActor
final class WatchActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_580_000)

    private func read(_ json: String) -> ActivityDocument.Reading {
        ActivityDocument.read(json, now: now)
    }

    func testTheSmallRegionIsReadWithTheLockScreensBudgetAndNoControl() throws {
        let long = String(repeating: "w", count: 70)
        let reading = read("""
        {"families": {"lockScreen": {"kind": "text", "text": "Tea"}, "small": {"kind": "vstack", "children": [
            {"kind": "text", "text": "\(long)"},
            {"kind": "button", "id": "go", "label": "Go", "action": {"kind": "open"}},
            {"kind": "image", "name": "pic"}]}}}
        """)
        XCTAssertTrue(reading.readable)
        guard case .stack(let stack)? = reading.document.regions[.small] else { return XCTFail("no small tree: \(reading.notes)") }
        XCTAssertEqual(stack.children.count, 1, "the text alone is kept")
        guard case .text(let text)? = stack.children.first else { return XCTFail("the text was not kept") }
        XCTAssertEqual(text.text.count, WidgetDocument.accessoryTextLimit)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("families.small") && $0.contains("draws no control") }, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("families.small") && $0.contains("has no images") }, "\(reading.notes)")
        // And it travels in the state like every region.
        let layout = ActivityLayout.read(ActivityLayout(regions: reading.document.regions, tint: nil).text)
        XCTAssertNotNil(layout.regions[.small])
    }

    /// The small family draws its own tree, else the tracker, else the lock screen's tree, else the
    /// island's compact pair, else the mark; every other region keeps its own tree, the tracker or
    /// the mark.
    func testTheSmallRegionFallsBackToWhatTheActivityHas() throws {
        let card = TrackerCard(try XCTUnwrap(read(#"{"tracker": \#(TrackerFixtures.wiki)}"#).document.tracker))
        func layout(_ regions: [ActivityRegion]) -> ActivityLayout {
            ActivityLayout(regions: Dictionary(uniqueKeysWithValues: regions.map { ($0, WidgetNode.divider) }), tint: nil)
        }
        let everything = layout([.small, .islandCompactLeading, .islandCompactTrailing, .lockScreen])
        XCTAssertEqual(ActivityRegionView.source(.small, layout: everything, card: card), .tree(.small))
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout([.islandCompactLeading, .lockScreen]), card: card), .tracker)
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout([.islandCompactTrailing, .lockScreen]), card: nil), .tree(.lockScreen))
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout([.islandCompactLeading]), card: nil), .compactPair)
        XCTAssertEqual(ActivityRegionView.source(.small, layout: ActivityLayout(), card: nil), .mark)
        // The other regions are as they were: no borrowing.
        XCTAssertEqual(ActivityRegionView.source(.islandMinimal, layout: layout([.lockScreen, .islandCompactLeading]), card: nil), .mark)
        XCTAssertEqual(ActivityRegionView.source(.lockScreen, layout: layout([.small]), card: card), .tracker)
        XCTAssertEqual(ActivityRegionView.form(.small), .small)
        XCTAssertNil(ActivityRegionView.bound(.small))
    }

    /// The small tracker leaves the note out: the same card with and without a note draws the same
    /// height in the small form, where the lock screen's grows by the note's line.
    func testTheSmallTrackerDrawsTheCardWithoutItsNote() throws {
        // The wiki's example focused on its first step, whose note is "26.1 → 26.2 available".
        let focused = TrackerFixtures.wiki.replacingOccurrences(of: #""current": 1"#, with: #""current": 0"#)
        let card = TrackerCard(try XCTUnwrap(read(#"{"tracker": \#(focused)}"#).document.tracker))
        XCTAssertFalse(card.note.isEmpty, "the fixture's focused step has no note to leave out")
        var bare = card
        bare.note = ""
        func height(_ card: TrackerCard, _ form: TrackerView.Form) throws -> Int {
            let renderer = ImageRenderer(content: TrackerView(card: card, form: form))
            renderer.proposedSize = ProposedViewSize(width: 184, height: 120)
            renderer.scale = 1
            return try XCTUnwrap(renderer.cgImage, "\(form) drew nothing").height
        }
        XCTAssertGreaterThan(try height(card, .small), Int(TrackerView.ringSize), "the small card drew the ring or the mark")
        XCTAssertEqual(try height(card, .small), try height(bare, .small), "the small card drew the note")
        XCTAssertGreaterThan(try height(card, .lockScreen), try height(bare, .lockScreen), "the note is not a line on the lock screen")
    }
}
