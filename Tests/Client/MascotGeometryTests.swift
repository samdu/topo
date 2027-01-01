import SwiftUI
import TopoCore
import TopoMascot
import UIKit
import XCTest

@testable import Topo

/// Topo never covers a word or the microphone. Where he stands is `MascotRoost.of`, a pure
/// function of the chat's geometry, held here over fixtures — an empty chat, long turns on both
/// sides, one gap only, no gap, the keyboard up, and the choice that moves him least — and at the
/// ends of the look's ranges for his size and his clearance; and the chat as drawn, with him over
/// it, is held to the same: his picture where the canvas draws it overlaps no turn and none of
/// the composer's pane, and the pane is the same pixels with him as without.
///
/// That a press on the well reaches the microphone with him beside it is `TopoOnTheGlassTests`',
/// which presses it; neither stands in for the other.
@MainActor
final class MascotGeometryTests: XCTestCase {
    // MARK: Fixtures

    /// A phone's transcript, 402 points wide, over a pane 320 wide and 80 tall with its 72-point
    /// well in the middle.
    static let visible = CGRect(x: 0, y: 0, width: 402, height: 628)
    static let pane = CGRect(x: 41, y: 540, width: 320, height: 80)
    static let well = CGRect(x: 165, y: 544, width: 72, height: 72)

    static func field(_ obstacles: [CGRect], keyboard: Bool = false) -> MascotField {
        if keyboard {
            // The keyboard is up from 400: the pane rides on it, short.
            return MascotField(visible: CGRect(x: 0, y: 0, width: 402, height: 400), obstacles: obstacles,
                               pane: CGRect(x: 41, y: 344, width: 320, height: 53),
                               well: CGRect(x: 177, y: 345, width: 48, height: 48),
                               keyboard: CGRect(x: 0, y: 400, width: 402, height: 474))
        }
        return MascotField(visible: visible, obstacles: obstacles, pane: pane, well: well)
    }

    /// Rows down the transcript, alternating sides, each `height` tall (Topo's `topoHeight`, when
    /// it is given) with 12 between: the person's on the right from `personMinX`, Topo's on the
    /// left to `topoMaxX`.
    nonisolated static func rows(height: CGFloat, topoHeight: CGFloat? = nil, personMinX: CGFloat, topoMaxX: CGFloat,
                                 until bottom: CGFloat = 628) -> [CGRect] {
        var rows: [CGRect] = []
        var y: CGFloat = 12
        var mine = true
        while y < bottom {
            let tall = mine ? height : topoHeight ?? height
            rows.append(mine ? CGRect(x: personMinX, y: y, width: 386 - personMinX, height: tall)
                             : CGRect(x: 16, y: y, width: topoMaxX - 16, height: tall))
            y += tall + 12
            mine.toggle()
        }
        return rows
    }

    struct Fixture {
        var name: String
        var field: MascotField
        /// Where he should stand at the default look, starting from nowhere.
        var roost: String
        /// Whether a place there clears the words; where none does, he stands over the least of
        /// them.
        var clears = true
    }

    static let fixtures: [Fixture] = [
        Fixture(name: "an empty chat", field: field([]), roost: "gap"),
        // Long turns on both sides, reaching under the pane as a scrolled transcript does: the
        // person's across the column, Topo's to 110 points short of the column's edge, so the
        // room beside a reply holds him.
        Fixture(name: "long turns on both sides",
                field: field(rows(height: 80, topoHeight: 160, personMinX: 60, topoMaxX: 276, until: 700)),
                roost: "gap"),
        // Every row full width but one short person's turn on the right with room to its left.
        Fixture(name: "one gap only",
                field: field([CGRect(x: 16, y: 0, width: 370, height: 200),
                              CGRect(x: 250, y: 212, width: 136, height: 120),
                              CGRect(x: 16, y: 344, width: 370, height: 284)]),
                roost: "gap"),
        Fixture(name: "no gap", field: field([CGRect(x: 0, y: 0, width: 402, height: 628)]), roost: "gap", clears: false),
        Fixture(name: "the keyboard up, turns above it", field: field(rows(height: 40, personMinX: 330, topoMaxX: 150, until: 400),
                                                                      keyboard: true), roost: "gap"),
        Fixture(name: "the keyboard up, no gap", field: field([CGRect(x: 0, y: 0, width: 402, height: 400)], keyboard: true),
                roost: "gap", clears: false),
    ]

    static let size = MascotSprite.size(scale: Look.Mascot().scale)

    // MARK: The roost

    func testEachFixtureHasTheRoostItShouldHave() {
        for fixture in Self.fixtures {
            let decision = MascotRoost.decide(fixture.field, size: Self.size, clearance: 8, from: nil)
            XCTAssertEqual(decision.roost.name, fixture.roost, fixture.name)
            XCTAssertEqual(decision.choice?.clears, fixture.clears, fixture.name)
            XCTAssertEqual(decision.roost, MascotRoost.of(fixture.field, size: Self.size, clearance: 8, from: nil),
                           "\(fixture.name): `of` is not the decision's roost")
        }
    }

    /// With one gap only he stands in it, whatever he stood nearest before.
    func testTheOneGapIsWhereHeStands() throws {
        let field = Self.fixtures[2].field
        for from in [nil, CGPoint.zero, CGPoint(x: 300, y: 500), CGPoint(x: 400, y: 0)] as [CGPoint?] {
            let frame = try XCTUnwrap(MascotRoost.of(field, size: Self.size, clearance: 8, from: from).frame)
            XCTAssertTrue(CGRect(x: 0, y: 200, width: 250, height: 144).contains(frame), "\(String(describing: from)): \(frame)")
        }
    }

    /// Of two gaps, the one nearer where he stands wins, so a new turn moves him the least; and the
    /// nearest place in a gap is the one closest to him, not its middle.
    func testTheGapNearestWhereHeStandsWins() throws {
        let field = Self.field([CGRect(x: 0, y: 150, width: 402, height: 250)])
        let size = Self.size
        let top = try XCTUnwrap(MascotRoost.of(field, size: size, clearance: 8, from: CGPoint(x: 200, y: 100)).frame)
        XCTAssertLessThanOrEqual(top.maxY, 150 - 8 + 0.001)
        XCTAssertEqual(top.minX, 200, accuracy: 0.001, "he moved sideways for nothing")
        let bottom = try XCTUnwrap(MascotRoost.of(field, size: size, clearance: 8, from: CGPoint(x: 20, y: 300)).frame)
        XCTAssertEqual(bottom.origin, CGPoint(x: 20, y: 408), "the nearest place clear of the turn is straight down")
        // Where he stands is already clear: he stays exactly there.
        let stay = try XCTUnwrap(MascotRoost.of(field, size: size, clearance: 8, from: CGPoint(x: 100, y: 20)).frame)
        XCTAssertEqual(stay.origin, CGPoint(x: 100, y: 20))
    }

    /// Of two places as near where he stands, the one on the right wins: a turn down the middle
    /// with room either side of it, and him over it.
    func testATieGoesToTheRight() throws {
        let field = Self.field([CGRect(x: 170, y: 0, width: 62, height: 628)])
        let from = CGPoint(x: 201 - Self.size.width / 2, y: 100)
        let frame = try XCTUnwrap(MascotRoost.of(field, size: Self.size, clearance: 8, from: from).frame)
        XCTAssertEqual(frame.minX, 232 + 8, accuracy: 0.001, "he went left: \(frame)")
        XCTAssertEqual(frame.minY, 100, accuracy: 0.001)
    }

    /// With no `from` he starts nearest the transcript's bottom trailing corner: the right margin,
    /// just above the glass and clear of it.
    func testWithNowhereToStartFromHeStartsInTheBottomTrailingCorner() throws {
        let frame = try XCTUnwrap(MascotRoost.of(Self.fixtures[0].field, size: Self.size, clearance: 8, from: nil).frame)
        XCTAssertEqual(frame.maxY, Self.pane.minY - 8, accuracy: 0.001, "he does not stand just over the glass")
        XCTAssertEqual(frame.maxX, Self.visible.maxX, accuracy: 0.001, "he does not stand flush in the right margin")
        XCTAssertFalse(MascotRoost.overlap(frame, Self.pane))
    }

    /// With the reach of his picture, the right margin keeps it from the screen's edge: a working
    /// pose's prop is drawn inside the transcript's frame, not cut off by it, while his box stays
    /// as near the words' clearance as before.
    func testTheScreensEdgeHoldsHisWholeReach() throws {
        let reach = MascotSprite.reach(scale: 1)
        let frame = try XCTUnwrap(MascotRoost.of(Self.fixtures[0].field, size: Self.size, clearance: 8, reach: reach,
                                                 from: nil).frame)
        XCTAssertEqual(frame.maxX, Self.visible.maxX - reach.right, accuracy: 0.001, "\(frame)")
        XCTAssertEqual(frame.maxY, Self.pane.minY - 8, accuracy: 0.001, "the reach moved him off the glass: \(frame)")
        XCTAssertTrue(Self.visible.contains(Self.reached(frame)), "\(Self.reached(frame)) is cut by \(Self.visible)")
        XCTAssertFalse(MascotRoost.holds(Self.fixtures[0].field, frame: frame.offsetBy(dx: 1, dy: 0), clearance: 8,
                                         reach: reach), "a box whose reach crosses the edge holds")
        XCTAssertGreaterThan(reach.left, 0)
        XCTAssertGreaterThan(reach.top, 0)
        XCTAssertGreaterThan(reach.right, 0)
    }

    /// The picture he can be drawn in, for his box at `frame`: `MascotSprite.reach` round it.
    static func reached(_ frame: CGRect) -> CGRect {
        let reach = MascotSprite.reach(scale: frame.width / MascotSprite.box.width)
        return CGRect(x: frame.minX - reach.left, y: frame.minY - reach.top,
                      width: frame.width + reach.left + reach.right, height: frame.height + reach.top + reach.bottom)
    }

    /// With no place that clears the words he is still drawn: at the default size and every
    /// clearance he stands inside the transcript, clear of the pane, the well and the keyboard by
    /// his clearance or his reach, where the least of his box is over words of every place the
    /// decision weighed — the glass is never where he waits. At a scale of 4 his reach is wider
    /// than the transcript leaves him, so there is no place at all, and he stands nowhere.
    func testWithNoGapHeStandsWhereTheLeastOfHimIsOverWords() throws {
        for fixture in Self.fixtures where !fixture.clears {
            for clearance in [0, 8, 64] as [CGFloat] {
                let scale = Look.Mascot().scale
                let size = MascotSprite.size(scale: scale), reach = MascotSprite.reach(scale: scale)
                let label = "\(fixture.name), clearance \(clearance)"
                let decision = MascotRoost.decide(fixture.field, size: size, clearance: clearance, reach: reach, from: nil)
                let choice = try XCTUnwrap(decision.choice, "\(label): he stands nowhere")
                XCTAssertEqual(decision.roost, .gap(choice.frame), label)
                XCTAssertFalse(choice.clears, label)
                XCTAssertEqual(choice.frame.size, size, label)
                XCTAssertTrue(fixture.field.visible.insetBy(dx: -0.001, dy: -0.001).contains(reach.around(choice.frame)),
                              "\(label): his reach \(reach.around(choice.frame)) is cut by the screen's edge")
                XCTAssertTrue(MascotRoost.admits(fixture.field, frame: choice.frame, clearance: decision.relaxed ? 0 : clearance,
                                                 reach: reach),
                              "\(label): \(choice.frame) is not a place")
                for limit in fixture.field.offLimits {
                    XCTAssertFalse(MascotRoost.overlap(reach.around(choice.frame), limit), "\(label): over \(limit)")
                }
                let least = try XCTUnwrap(decision.candidates.map(\.cost).min())
                XCTAssertEqual(choice.cost, least, accuracy: 0.001, "\(label): a place less covered was weighed")
                XCTAssertEqual(choice.cost, Self.area(over: fixture.field.words, of: choice.frame), accuracy: 0.001, label)
            }
            XCTAssertEqual(MascotRoost.of(fixture.field, size: MascotSprite.size(scale: 4), clearance: 8,
                                          reach: MascotSprite.reach(scale: 4), from: nil), .none,
                           "\(fixture.name): a scale whose reach does not fit placed him")
        }
    }

    /// Where no place clears, the least covered place is the least covered anywhere, not only on
    /// the lattice: a word down the right of the column over the whole height, and a narrower one
    /// down the left, leave no gap his box fits, and he stands where his box overlaps the least,
    /// which is as far as he can get from both — measured against every whole point of the room.
    func testTheLeastCoveredPlaceIsTheLeastCoveredAnywhere() throws {
        let words = [CGRect(x: 0, y: 0, width: 150, height: 540), CGRect(x: 210, y: 0, width: 192, height: 540)]
        let field = Self.field(words)
        let decision = MascotRoost.decide(field, size: Self.size, clearance: 8, from: nil)
        let choice = try XCTUnwrap(decision.choice)
        XCTAssertFalse(choice.clears)
        let room = field.room(.none)
        var least = CGFloat.infinity
        for y in stride(from: room.minY, through: room.maxY - Self.size.height, by: 1) {
            for x in stride(from: room.minX, through: room.maxX - Self.size.width, by: 1) {
                let frame = CGRect(origin: CGPoint(x: x, y: y), size: Self.size)
                guard MascotRoost.admits(field, frame: frame, clearance: 8) else { continue }
                least = min(least, Self.area(over: field.words, of: frame))
            }
        }
        XCTAssertLessThanOrEqual(choice.cost, least + 0.001, "a place \(least) covered was missed for \(choice)")
    }

    /// The decision names every place weighed, the one chosen among them and the roost it comes
    /// to, and the geometry it was made from whole: a place that clears is chosen over any that
    /// does not, and one that clears costs nothing.
    func testTheDecisionNamesTheChosenPlaceAndEveryPlaceWeighed() throws {
        for fixture in Self.fixtures {
            let decision = MascotRoost.decide(fixture.field, size: Self.size, clearance: 8, from: nil)
            XCTAssertEqual(decision.field, fixture.field, fixture.name)
            XCTAssertFalse(decision.candidates.isEmpty, fixture.name)
            let choice = try XCTUnwrap(decision.choice, fixture.name)
            XCTAssertTrue(decision.candidates.contains(choice), fixture.name)
            XCTAssertEqual(decision.roost.frame, choice.frame, fixture.name)
            XCTAssertEqual(decision.clearing, decision.candidates.filter(\.clears).count, fixture.name)
            XCTAssertEqual(choice.clears, decision.clearing > 0,
                           "\(fixture.name): a place that clears was passed over, or none was and one was chosen")
            for candidate in decision.candidates {
                XCTAssertTrue(MascotRoost.admits(fixture.field, frame: candidate.frame, clearance: 8),
                              "\(fixture.name): \(candidate.frame) was weighed and is no place")
                XCTAssertEqual(candidate.clears, MascotRoost.holds(fixture.field, frame: candidate.frame, clearance: 8),
                               "\(fixture.name): \(candidate.frame)")
                if candidate.clears { XCTAssertEqual(candidate.cost, 0, fixture.name) }
            }
            // Round the trip a trace makes.
            let decoded = try JSONDecoder().decode(MascotRoost.Decision.self, from: JSONEncoder().encode(decision))
            XCTAssertEqual(decoded, decision, fixture.name)
        }
    }

    /// Where a decision found no place that clears, `frame` is the one it chose and covers words
    /// — by area, not only within his clearance of them — and no less than the least covered
    /// place weighed, nor than any admitted place at a whole point of the room.
    static func assertTrappedAtTheLeastCost(_ decision: MascotRoost.Decision, frame: CGRect, _ label: String,
                                            file: StaticString = #filePath, line: UInt = #line) throws {
        let field = decision.field
        let choice = try XCTUnwrap(decision.choice, "\(label): he stands nowhere", file: file, line: line)
        XCTAssertFalse(choice.clears, "\(label): a place cleared the words", file: file, line: line)
        XCTAssertEqual(frame, choice.frame, "\(label): he stands other than where the decision chose", file: file, line: line)
        let covered = area(over: field.words, of: frame)
        XCTAssertGreaterThan(covered, 0, "\(label): \(frame) is beside the words and over none", file: file, line: line)
        let weighed = try XCTUnwrap(decision.candidates.map(\.cost).min(), label, file: file, line: line)
        XCTAssertLessThanOrEqual(covered, weighed + 0.001, "\(label): a place \(weighed) covered was weighed", file: file, line: line)
        let room = field.room(decision.reach)
        let clearance = decision.relaxed ? 0 : decision.clearance
        var least = CGFloat.infinity
        for y in stride(from: room.minY.rounded(.up), through: room.maxY - decision.size.height, by: 1) {
            for x in stride(from: room.minX.rounded(.up), through: room.maxX - decision.size.width, by: 1) {
                let place = CGRect(origin: CGPoint(x: x, y: y), size: decision.size)
                guard MascotRoost.admits(field, frame: place, clearance: clearance, reach: decision.reach) else { continue }
                least = min(least, area(over: field.words, of: place))
            }
        }
        XCTAssertLessThanOrEqual(covered, least + 0.001, "\(label): a place \(least) covered was missed", file: file, line: line)
    }

    /// The area of `frame` over `words`.
    static func area(over words: [CGRect], of frame: CGRect) -> CGFloat {
        words.reduce(0) { sum, word in
            let over = word.intersection(frame)
            return over.isNull ? sum : sum + over.width * over.height
        }
    }

    /// A room that fits his box and his reach but not the clearance kept from the glass still
    /// holds him: at a scale of 1 and a clearance of 32, keyboard up, with 120 to 140 points above
    /// the pane, the pane, the well and the keyboard kept at the clearance forbid the whole room,
    /// and they keep his reach alone instead. He stands at the bottom of the room, his reach clear
    /// of all three and inside the screen's edge, and a roam settled there is drawn.
    func testWhereTheClearanceFromTheGlassLeavesNoPlaceHisReachAloneIsKept() throws {
        let size = MascotSprite.size(scale: 1), reach = MascotSprite.reach(scale: 1)
        for height in 120...140 {
            let top = CGFloat(height)
            let field = MascotField(visible: CGRect(x: 0, y: 0, width: 393, height: 700),
                                    pane: CGRect(x: 36, y: top, width: 320, height: 56),
                                    well: CGRect(x: 172, y: top + 4, width: 48, height: 48),
                                    keyboard: CGRect(x: 0, y: top + 64, width: 393, height: 336))
            let label = "\(height) points above the pane"
            let decision = MascotRoost.decide(field, size: size, clearance: 32, reach: reach, from: nil)
            let choice = try XCTUnwrap(decision.choice, "\(label): he stands nowhere")
            XCTAssertTrue(decision.relaxed, label)
            XCTAssertEqual(decision.roost, .gap(choice.frame), label)
            XCTAssertTrue(field.room(reach).insetBy(dx: -0.001, dy: -0.001).contains(choice.frame), label)
            XCTAssertTrue(field.visible.insetBy(dx: -0.001, dy: -0.001).contains(reach.around(choice.frame)), label)
            for limit in field.offLimits {
                XCTAssertFalse(MascotRoost.overlap(reach.around(choice.frame), limit), "\(label): his reach over \(limit)")
            }
            XCTAssertTrue(MascotRoost.admits(field, frame: choice.frame, clearance: 0, reach: reach), label)

            var roam = MascotRoam(MascotRoam.Settings(size: size, clearance: 32, reach: reach, settle: 0.6))
            roam.observe(field, at: 0)
            var time = 0.0
            while roam.needsTime, time < 10 { time += 1.0 / 30; roam.advance(to: time) }
            XCTAssertFalse(roam.hidden, "\(label): a roam settled here is not drawn")
            XCTAssertEqual(roam.picture, choice.frame, label)
        }
        // With room for the clearance, it is kept.
        let roomy = MascotField(visible: CGRect(x: 0, y: 0, width: 393, height: 700),
                                pane: CGRect(x: 36, y: 200, width: 320, height: 56),
                                keyboard: CGRect(x: 0, y: 264, width: 393, height: 336))
        XCTAssertFalse(MascotRoost.decide(roomy, size: size, clearance: 32, reach: reach, from: nil).relaxed)
    }

    /// Under the keyboard the glass rides on it, short, and it is off limits as it is at the foot
    /// of the screen: with room above it he stands above its top edge, and with none clear of the
    /// words he stands over them, above the glass still. A frame reaching one point into the glass
    /// is not a roost.
    func testUnderTheKeyboardTheShortGlassIsOffLimits() throws {
        let roomy = Self.fixtures[4].field
        let pane = try XCTUnwrap(roomy.pane)
        let frame = try XCTUnwrap(MascotRoost.of(roomy, size: Self.size, clearance: 8, from: nil).frame)
        XCTAssertLessThanOrEqual(frame.maxY, pane.minY - 8 + 0.001, "\(frame) is not above the short glass")
        XCTAssertTrue(MascotRoost.holds(roomy, frame: frame, clearance: 8))
        let into = CGRect(x: frame.minX, y: pane.minY - frame.height + 1, width: frame.width, height: frame.height)
        XCTAssertFalse(MascotRoost.holds(roomy, frame: into, clearance: 0), "a frame over the glass holds")
        XCTAssertTrue(roomy.covers(into), "the glass does not cover him")
        let crowded = Self.fixtures[5].field
        let over = try XCTUnwrap(MascotRoost.of(crowded, size: Self.size, clearance: 8, from: nil).frame)
        XCTAssertLessThanOrEqual(over.maxY, try XCTUnwrap(crowded.pane).minY - 8 + 0.001, "\(over) is not above the short glass")
        XCTAssertLessThanOrEqual(over.maxY, try XCTUnwrap(crowded.keyboard).minY + 0.001, "\(over) is over the keyboard")
    }

    // MARK: The bounds, from geometry, at every end

    /// At every fixture, at the ends of the look's ranges for his size (0.25 and 4, and the
    /// default) and his clearance (0 and 64, and the default), from nowhere and from four corners:
    /// his whole picture — every point of it, top to bottom — overlaps none of the composer's pane
    /// and stays in the transcript above the glass; where a place clears the words he stands in
    /// one, overlapping no turn and no row and keeping the clearance from every one; and the whole of what he can be drawn in, his reach, is
    /// inside the transcript's frame, so the screen's edge cuts none of it, and clear of the
    /// pane, the well and the keyboard, at no clearance as at every other.
    func testHisPictureExcludesEveryObstacleAndThePaneAtEveryEnd() {
        for fixture in Self.fixtures {
            for scale in [0.25, Look.Mascot().scale, 4] as [CGFloat] {
                for clearance in [0, 8, 64] as [CGFloat] {
                    for from in [nil, CGPoint.zero, CGPoint(x: 400, y: 0), CGPoint(x: 0, y: 700), CGPoint(x: 400, y: 700)] as [CGPoint?] {
                        let size = MascotSprite.size(scale: scale)
                        let decision = MascotRoost.decide(fixture.field, size: size, clearance: clearance,
                                                          reach: MascotSprite.reach(scale: scale), from: from)
                        let roost = decision.roost
                        let label = "\(fixture.name), scale \(scale), clearance \(clearance), from \(String(describing: from))"
                        // Over words only where no place cleared them.
                        let clears = decision.choice?.clears ?? true
                        if !clears { XCTAssertEqual(decision.clearing, 0, "\(label): a place that clears was passed over") }
                        assertClear(roost, in: fixture.field, size: size, clearance: clearance, words: clears, label)
                        if let frame = roost.frame {
                            let reached = Self.reached(frame)
                            XCTAssertTrue(fixture.field.visible.insetBy(dx: -0.001, dy: -0.001).contains(reached),
                                          "\(label): his reach \(reached) is cut by \(fixture.field.visible)")
                            for limit in fixture.field.offLimits {
                                XCTAssertFalse(MascotRoost.overlap(reached, limit), "\(label): his reach \(reached) over \(limit)")
                            }
                        }
                    }
                }
            }
        }
    }

    private func assertClear(_ roost: MascotRoost, in field: MascotField, size: CGSize, clearance: CGFloat,
                             words: Bool = true, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let frame = roost.frame else { return }
        XCTAssertEqual(frame.size, size, label, file: file, line: line)
        XCTAssertEqual(roost.name, "gap", label, file: file, line: line)
        XCTAssertFalse(MascotRoost.overlap(frame, field.pane ?? .null), "\(label): over the pane", file: file, line: line)
        XCTAssertFalse(MascotRoost.overlap(frame, field.well ?? .null), "\(label): over the well", file: file, line: line)
        let room = frame.insetBy(dx: -clearance, dy: -clearance)
        XCTAssertTrue(field.open.insetBy(dx: -0.001, dy: -0.001).contains(frame), "\(label): out of the transcript",
                      file: file, line: line)
        for limit in field.offLimits {
            XCTAssertFalse(MascotRoost.overlap(room, limit), "\(label): within the clearance of \(limit)", file: file, line: line)
        }
        guard words else { return }
        for obstacle in field.obstacles where MascotRoost.overlap(obstacle, field.seen) {
            XCTAssertFalse(MascotRoost.overlap(frame, obstacle.intersection(field.seen)), "\(label): over \(obstacle)",
                           file: file, line: line)
        }
        for obstacle in field.covering {
            XCTAssertFalse(MascotRoost.overlap(room, obstacle), "\(label): within the clearance of \(obstacle)",
                           file: file, line: line)
        }
    }

    /// A line under the transcript — the error line, the one saying what is waiting, the offer
    /// card — is outside the transcript's frame and above the glass, and it covers him as a turn
    /// does; a turn scrolled under the glass or the navigation bar is not over him.
    func testALineUnderTheTranscriptCoversHimAndTextUnderTheGlassDoesNot() {
        let field = MascotField(visible: CGRect(x: 0, y: 0, width: 402, height: 500),
                                obstacles: [CGRect(x: 16, y: 510, width: 300, height: 20),
                                            CGRect(x: 16, y: 560, width: 370, height: 40),
                                            CGRect(x: 16, y: -60, width: 370, height: 50)],
                                pane: Self.pane, well: Self.well)
        XCTAssertTrue(field.covers(CGRect(x: 20, y: 480, width: 60, height: 40)), "the line under the transcript")
        XCTAssertFalse(field.covers(CGRect(x: 362, y: 560, width: 24, height: 40)), "a turn under the glass, beside the pane")
        XCTAssertTrue(field.covers(CGRect(x: 290, y: 560, width: 60, height: 40)), "the pane itself")
        XCTAssertFalse(field.covers(CGRect(x: 20, y: -50, width: 60, height: 40)), "a turn under the bar")
    }

    /// Nothing the roost is handed that is not a size puts him anywhere.
    func testNoSizeIsNoTopo() {
        for size in [CGSize.zero, CGSize(width: -1, height: 10), CGSize(width: CGFloat.infinity, height: 10),
                     CGSize(width: CGFloat.nan, height: 10)] {
            XCTAssertEqual(MascotRoost.of(Self.fixtures[0].field, size: size, clearance: 8, from: nil), .none, "\(size)")
        }
    }

    // MARK: His picture

    /// The runs both engine tests make: every facing, every head, and one token count in each
    /// load band (default, warning, reset, untrusted), each with its own seeds. The heads are the
    /// engine's four and not the models' three: the brain is no model's, and the box and the reach
    /// keep its room, so a model that takes it moves nothing on the page.
    private struct Run: Sendable {
        let facing: MascotFacing, level: Double, tokens: Double, m: Int, b: Int
        var label: String { "head \(Int(level)) \(tokens) facing \(facing.rawValue)" }

        static let heads: [Double] = [1, 2, 3, 4]
        static let all: [Run] = MascotFacing.allCases.flatMap { facing in
            heads.enumerated().flatMap { m, level in
                [1_000.0, 210_000, 260_000, 320_000].enumerated().map { b, tokens in
                    Run(facing: facing, level: level, tokens: tokens, m: m, b: b)
                }
            }
        }
    }

    /// A sign reaches past every pose, so the roam is given `MascotSprite.signReach` while he holds
    /// one: every frame of taking up and holding the largest board the engine makes (three lines
    /// of eleven), the first-run question and a short one, on every head and load band and in both
    /// facings, is inside it, and the largest board reaches past `reach`.
    func testEverySignIsDrawnInsideTheSignReach() {
        let signReach = MascotSprite.signReach
        XCTAssertTrue(signReach.contains(MascotSprite.reach), "the sign's reach is smaller than a pose's")
        XCTAssertEqual(signReach.midX, MascotSprite.box.midX, accuracy: 0.5, "the sign's reach is not symmetric about his axis")
        XCTAssertEqual(MascotSprite.reach(sign: nil), MascotSprite.reach)
        XCTAssertEqual(MascotSprite.reach(sign: "hello"), signReach)
        let signs = ["MMMMMMMMMMM MMMMMMMMMMM MMMMMMMMMMM", FirstRun.question, "ABCD-1234"]
        let reached = Self.each(Run.all) { run -> [Reach] in
            signs.enumerated().map { i, sign in
                var random = Mulberry32(seed: UInt32(run.m * 4 + run.b + 1 + 16 * i))
                let engine = Topo(random: { random.next() })
                var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
                var reach = Reach()
                for _ in 0..<(6 * 30) {
                    engine.update(1.0 / 30, TopoInput(tokens: run.tokens, level: run.level, activity: "sign", sign: sign,
                                                      corner: 0, facing: run.facing.rawValue))
                    engine.draw(&rgba)
                    reach.add(rgba)
                }
                return reach
            }
        }
        for (run, result) in zip(Run.all, reached) {
            for (sign, reach) in zip(signs, result) {
                XCTAssertTrue(signReach.contains(reach.rect), "\(run.label) \"\(sign)\": drawn in \(reach.rect), outside \(signReach)")
            }
            XCTAssertFalse(MascotSprite.reach.contains(result[0].rect), "\(run.label): the largest board reaches no further than a pose")
        }
    }

    /// `work` for each run, on as many cores as there are: every run owns its engine and its
    /// seeds, and the engine's globals are all constants, so the runs share nothing. The results
    /// come back in the runs' order, for the assertions to be made on the main actor.
    nonisolated private static func each<T: Sendable>(_ runs: [Run], _ work: @Sendable (Run) -> T) -> [T] {
        let slots = Slots<T>(runs.count)
        DispatchQueue.concurrentPerform(iterations: runs.count) { i in
            let value = work(runs[i])
            slots.lock.lock()
            slots.values[i] = value
            slots.lock.unlock()
        }
        return slots.values.map { $0! }
    }

    /// Where `each` puts each run's result, one slot per run, written under a lock.
    private final class Slots<T>: @unchecked Sendable {
        let lock = NSLock()
        var values: [T?]
        init(_ count: Int) { values = Array(repeating: nil, count: count) }
    }

    /// He rests inside `MascotSprite.box`: sitting on the shelf at home, breathing, blinking,
    /// looking about and his arms drifting, on every head and every load band, nothing is drawn
    /// outside it. Each run is two minutes of the idle cycle, which is more than one turn of the
    /// slowest arm's drift, drawn only while he has sat at home for a second — an excursion's
    /// walk home, the corner and yoga are not rest.
    func testHeRestsInsideTheBox() {
        let box = MascotSprite.box
        let runs = Self.each(Run.all) { run -> (reached: Reach, otherFacing: Int) in
            var random = Mulberry32(seed: UInt32(run.m * 4 + run.b + 1))
            let engine = Topo(random: { random.next() })
            var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
            var reached = Reach(), otherFacing = 0
            var home = 0.0
            for frame in 0..<(120 * 30) {
                engine.update(1.0 / 30, TopoInput(tokens: run.tokens, level: run.level, activity: "idle", corner: 0,
                                                  facing: run.facing.rawValue))
                let resting = engine.poseName == "shelf" && engine.x == 0 && engine.outing == nil
                home = resting ? home + 1.0 / 30 : 0
                // The head and the load settle from the engine's start in under two seconds,
                // and he has turned by then.
                guard frame >= 60, home > 1 else { continue }
                if engine.facing != run.facing.rawValue { otherFacing += 1 }
                engine.draw(&rgba)
                reached.add(rgba)
            }
            return (reached, otherFacing)
        }
        var reached = Reach()
        for (run, result) in zip(Run.all, runs) {
            XCTAssertEqual(result.otherFacing, 0, "\(run.label): frames drawn at rest in another facing")
            reached.add(result.reached)
        }
        XCTAssertFalse(reached.isEmpty, "he never rested")
        let rest = reached.rect
        XCTAssertTrue(box.contains(rest), "at rest he reaches \(rest), outside the box \(box)")
        // Two pixels round him and no more, so the box is his rest and not a guess.
        XCTAssertEqual(box, rest.insetBy(dx: -2, dy: -2), "the box is not his rest with two pixels round it")
        // Symmetric about his body's axis, which is the mirror's: the box's centre is where his body
        // stands in either facing.
        XCTAssertEqual(box.midX, CGFloat(Topo.bodyX))
        XCTAssertEqual(MascotSprite.reach.midX, CGFloat(Topo.bodyX))
    }

    /// Everything the app can ask the engine for is drawn inside `MascotSprite.reach`: the idle
    /// cycle with its corner and yoga, the walk, and every working pose, on every head and load
    /// band, and the ways from one to another — on every head and band a schedule that goes idle
    /// through the cycle's first excursion and then into every activity in turn, the walk the
    /// roam puts on him for a glide among them, and then more at random, drawn every frame, and
    /// held to have entered each. How far each pose
    /// reaches past the box is recorded. The sign is recorded and not held: nothing in the app
    /// sets one.
    func testEveryPoseTheAppAsksForIsDrawnInsideTheReach() {
        let reach = MascotSprite.reach, box = MascotSprite.box
        let runs = Self.each(Run.all) { run -> (poses: [String: Reach], entered: Set<String>) in
            let activities = ["idle", "walk", "thinking", "searching", "building", "writing", "calendar"]
            var random = Mulberry32(seed: UInt32(run.m * 4 + run.b + 1))
            var schedule = Mulberry32(seed: UInt32(100 + run.m * 4 + run.b))
            let engine = Topo(random: { random.next() })
            var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
            // Idle through the cycle's first excursion, then every activity in turn, idle and
            // the walk between some of them, then the rest of the run at random.
            var fixed: [(String, Double)] = [("idle", 32), ("walk", 3), ("thinking", 4), ("idle", 2), ("searching", 4),
                                             ("walk", 2), ("building", 4), ("writing", 4), ("idle", 2), ("calendar", 4)]
            var activity = "idle", until = 0.0, time = 0.0
            var poses: [String: Reach] = [:], entered: Set<String> = []
            for _ in 0..<(90 * 30) {
                time += 1.0 / 30
                if time > until {
                    if !fixed.isEmpty {
                        let (next, hold) = fixed.removeFirst()
                        activity = next
                        until = time + hold
                    } else {
                        activity = activities[Int(schedule.next() * Double(activities.count))]
                        until = time + (activity == "idle" ? 20 + schedule.next() * 40 : schedule.next() * 5)
                    }
                }
                engine.update(1.0 / 30, TopoInput(tokens: run.tokens, level: run.level, activity: activity, corner: 0,
                                                  facing: run.facing.rawValue))
                engine.draw(&rgba)
                let pose = engine.poseName
                entered.insert(pose)
                poses[pose, default: Reach()].add(rgba)
            }
            return (poses, entered)
        }
        var poses: [String: Reach] = [:]
        for (run, result) in zip(Run.all, runs) {
            for (pose, reached) in result.poses.sorted(by: { $0.key < $1.key }) where !reached.isEmpty {
                XCTAssertTrue(reach.contains(reached.rect),
                              "\(run.label) \(pose): drawn in \(reached.rect), outside the reach \(reach)")
                poses[pose, default: Reach()].add(reached)
            }
            let missing = ["shelf", "walk", "thinking", "searching", "building", "writing", "calendar"]
                .filter { !result.entered.contains($0) }
            XCTAssertEqual(missing, [], "\(run.label): the schedule never entered these")
            XCTAssertTrue(result.entered.contains("yoga") || result.entered.contains("corner"),
                          "\(run.label): the schedule never took him on an excursion")
        }
        XCTAssertNotNil(poses["yoga"], "no run took him to yoga")
        XCTAssertNotNil(poses["corner"], "no run took him to the corner")
        var sign = Reach()
        for level in Run.heads {
            let engine = Topo(random: { 0.5 })
            var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
            for _ in 0..<(6 * 30) {
                engine.update(1.0 / 30, TopoInput(tokens: 1_000, level: level, activity: "sign", sign: "updating memory", corner: 0))
                engine.draw(&rgba)
                sign.add(rgba)
            }
        }
        poses["sign (not reachable)"] = sign
        for (pose, reached) in poses.sorted(by: { $0.key < $1.key }) {
            let r = reached.rect
            let line = "\(pose): past the box by \(Int(max(0, box.minX - r.minX))) left, \(Int(max(0, box.minY - r.minY))) up, "
                + "\(Int(max(0, r.maxX - box.maxX))) right, \(Int(max(0, r.maxY - box.maxY))) down, in art pixels"
            print("[topo-debug] mascot reach: \(line)")
            XCTContext.runActivity(named: line) { _ in }
        }
    }

    /// Every frame of a swim is drawn inside `MascotSprite.reach` once the canvas has turned it by
    /// the lean about `MascotSprite.pivot`: on every head, load band and facing, from idle and from
    /// a working pose, eight ways round the clock, as the canvas runs it at a sixtieth — the ball
    /// with nowhere yet to go, the shot and the glide with his arms trailing as the lean turns to
    /// the way he goes, a kick a third of a turn off it halfway there, and the arrival back into
    /// the pose he swam from while the lean rights itself. A pixel is its whole square, turned.
    func testEverySwimFrameIsDrawnInsideTheReach() {
        let reach = MascotSprite.reach
        let pivot = CGPoint(x: MascotSprite.pivot.x * CGFloat(Topo.width), y: MascotSprite.pivot.y * CGFloat(Topo.height))
        XCTAssertEqual(pivot, CGPoint(x: 80, y: 110))
        let runs = Self.each(Run.all) { run -> (extent: CGRect, frames: Int) in
            var random = Mulberry32(seed: UInt32(run.m * 4 + run.b + 1))
            let engine = Topo(random: { random.next() })
            var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
            var x0 = CGFloat.infinity, y0 = CGFloat.infinity, x1 = -CGFloat.infinity, y1 = -CGFloat.infinity
            var frames = 0
            let dt = 1.0 / 60
            var lean = MascotLean()
            var lastTrail: Double?
            func frame(_ activity: String, course: CGVector?, righting: Bool = false) {
                lean.step(dt, heading: course)
                if righting, let t = lastTrail { lastTrail = MascotLean.righting(t, dt) }
                let trail = course.map { lean.trail($0) } ?? (righting ? lastTrail : nil)
                if course != nil { lastTrail = trail }
                engine.update(dt, TopoInput(tokens: run.tokens, level: run.level, activity: activity, corner: 0,
                                            facing: run.facing.rawValue, trail: trail))
                engine.draw(&rgba)
                frames += 1
                let c = cos(lean.angle), s = sin(lean.angle)
                rgba.withUnsafeBufferPointer { buffer in
                    let alpha = buffer.baseAddress! + 3
                    var y = 0
                    while y < Topo.height {
                        let row = alpha + y * Topo.width * 4
                        var left = 0
                        while left < Topo.width, row[left * 4] == 0 { left += 1 }
                        if left < Topo.width {
                            var right = Topo.width - 1
                            while row[right * 4] == 0 { right -= 1 }
                            for px in [left, right] {
                                for (cx, cy) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)] {
                                    let dx = Double(px) + cx - Double(pivot.x), dy = Double(y) + cy - Double(pivot.y)
                                    let tx = CGFloat(Double(pivot.x) + dx * c - dy * s), ty = CGFloat(Double(pivot.y) + dx * s + dy * c)
                                    x0 = min(x0, tx); x1 = max(x1, tx); y0 = min(y0, ty); y1 = max(y1, ty)
                                }
                            }
                        }
                        y += 1
                    }
                }
            }
            for from in ["idle", "writing", "building", "searching", "thinking", "calendar"] {
                for way in 0..<8 {
                    let angle = Double(way) * .pi / 4
                    let heading = CGVector(dx: 300 * cos(angle), dy: 300 * sin(angle))
                    // Settled into the pose he swims from, and upright.
                    for _ in 0..<60 { frame(from, course: nil) }
                    // From the ball, held as long as the roam holds it before the shot, then from
                    // the pose itself, a placed swim turning him at once.
                    for scrunched in [true, false] {
                    if scrunched {
                        for _ in 0...Int((MascotRoam.scrunchMin / dt).rounded(.up)) { frame(MascotSwim.Phase.open.rawValue, course: nil) }
                    }
                    // The shot, hurried; halfway there a kick a third of a turn off.
                    var swim = MascotSwim(from: .zero, to: CGPoint(x: heading.dx, y: heading.dy), stride: 93, pace: 1.7,
                                          scrunched: scrunched)
                    let kickAt = swim.elapsed + swim.duration / 2
                    // Without the ball, bent inside its scrunch a quarter turn round.
                    let bendAt = scrunched ? -1 : 0.5 * MascotSwim.open / swim.pace
                    var kicked = false, bent = false
                    while !swim.done {
                        if !bent, bendAt >= 0, swim.elapsed >= bendAt {
                            bent = true
                            let here = swim.point, turn = angle + .pi / 2
                            swim.bend(from: here, to: CGPoint(x: here.x + 300 * cos(turn), y: here.y + 300 * sin(turn)))
                        }
                        if !kicked, swim.elapsed >= kickAt {
                            kicked = true
                            let here = swim.point, turn = angle + 2 * .pi / 3
                            swim = MascotSwim(from: here, to: CGPoint(x: here.x + 200 * cos(turn), y: here.y + 200 * sin(turn)),
                                              stride: 93, pace: 1.7, scrunched: true)
                        }
                        frame(swim.phase.rawValue, course: swim.leads ? swim.heading : nil)
                        swim.elapsed += dt
                    }
                    // Arrived, he rights himself in the glide, his arms coming in to straight behind
                    // him, as the canvas has him (`MascotCanvas.sync`, `step`), and is upright
                    // before the pose he swam from.
                    var righting = 0
                    while lean.angle != 0 {
                        frame(MascotSwim.Phase.trail.rawValue, course: nil, righting: true)
                        righting += 1
                        XCTAssertLessThan(righting, 120, "\(run.label): never upright")
                        if righting >= 120 { break }
                    }
                    for _ in 0..<60 { frame(from, course: nil) }
                    }
                }
            }
            return (CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), frames)
        }
        var all = CGRect.null
        for (run, result) in zip(Run.all, runs) {
            XCTAssertGreaterThan(result.frames, 1000, run.label)
            XCTAssertTrue(reach.insetBy(dx: -1e-9, dy: -1e-9).contains(result.extent),
                          "\(run.label): a swim drawn in \(result.extent), outside the reach \(reach)")
            all = all.union(result.extent)
        }
        let line = String(format: "swim: drawn in x %.1f–%.1f, y %.1f–%.1f, in art pixels", all.minX, all.maxX, all.minY, all.maxY)
        print("[topo-debug] mascot reach: \(line)")
        XCTContext.runActivity(named: line) { _ in }
    }

    /// The union of the pixels drawn across frames of the engine's picture.
    private struct Reach: Sendable {
        var x0 = Topo.width, y0 = Topo.height, x1 = -1, y1 = -1
        var isEmpty: Bool { x1 < 0 }
        var rect: CGRect { CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) }

        mutating func add(_ other: Reach) {
            guard !other.isEmpty else { return }
            x0 = min(x0, other.x0); y0 = min(y0, other.y0); x1 = max(x1, other.x1); y1 = max(y1, other.y1)
        }

        /// Only what is outside the union so far is looked at: a row outside it, from each end to
        /// its first drawn pixel; a row inside it, only past its ends. The scan is `while` loops
        /// over a pointer to the alpha bytes because this bundle is built `-Onone`, where a `for`
        /// over a range goes through the generic iterator on every pixel of every frame.
        mutating func add(_ rgba: [UInt8]) {
            let width = Topo.width
            rgba.withUnsafeBufferPointer { buffer in
                let alpha = buffer.baseAddress! + 3
                var y = 0
                while y < Topo.height {
                    let row = alpha + y * width * 4
                    if isEmpty || y < y0 || y > y1 {
                        var left = 0
                        while left < width, row[left * 4] == 0 { left += 1 }
                        if left < width {
                            var right = width - 1
                            while row[right * 4] == 0 { right -= 1 }
                            x0 = min(x0, left); y0 = min(y0, y); x1 = max(x1, right); y1 = max(y1, y)
                        }
                    } else {
                        var x = 0
                        while x < x0 {
                            if row[x * 4] > 0 { x0 = x; break }
                            x += 1
                        }
                        x = width - 1
                        while x > x1 {
                            if row[x * 4] > 0 { x1 = x; break }
                            x -= 1
                        }
                    }
                    y += 1
                }
            }
        }
    }

    // MARK: The chat as drawn

    private let screen = CGSize(width: 402, height: 874)

    private struct Stage {
        let window: UIWindow
        let image: UIImage
        let canvas: MascotCanvas?
    }

    /// `atEnd` scrolls the transcript to its end, where the chat rests; a hosted window does not
    /// run the chat's own scroll to the newest turn.
    private func stage(_ turns: [Turn], mascot: Look.Mascot?, size: CGSize? = nil, atEnd: Bool = false,
                       until ready: ((MascotField) -> Bool)? = nil) throws -> Stage {
        let screen = size ?? screen
        var look = Look()
        look.composer.surface = .flat
        if let mascot { look.mascot = mascot }
        let view = ChatCanvas(turns: turns, mascot: mascot == nil ? nil : MascotState(model: "claude-opus-5", activity: .searching))
            .environment(\.look, look)
            // A view hosted outside the app's scene reads as backgrounded, and he draws nothing there.
            .environment(\.scenePhase, .active)
            .transaction { $0.animation = nil }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: screen)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        window.layoutIfNeeded()
        if atEnd, let scroll = find(UIScrollView.self, in: window) {
            // As a finger does it, which SwiftUI hears of from the scroll view's delegate: the transcript
            // undoes any other move (`TranscriptView.keep`, `TopRowStays`).
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.setContentOffset(CGPoint(x: 0, y: max(end, -scroll.adjustedContentInset.top)), animated: false)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            window.layoutIfNeeded()
        }
        let canvas = find(MascotCanvas.self, in: window)
        // The field the caller waits for, up to five seconds: a text's lines are reported after it
        // is drawn (`MascotLines`), so on a loaded runner a field read at a fixed time can still
        // hold a paragraph's whole frame where its lines will be.
        if let ready, let canvas {
            let until = Date().addingTimeInterval(5)
            while Date() < until, !(canvas.roam?.field.map(ready) ?? false) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                window.layoutIfNeeded()
            }
        }
        // The roam settled and a frame of him drawn, on the canvas's own clock.
        if let canvas { for _ in 0..<60 { canvas.step(1.0 / 30) } }
        CATransaction.flush()
        let image = UIGraphicsImageRenderer(size: screen).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return Stage(window: window, image: image, canvas: canvas)
    }

    private func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let view = view as? T { return view }
        for sub in view.subviews { if let found = find(type, in: sub) { return found } }
        return nil
    }

    /// Over an empty chat, a chat with room beside its turns and one with none, at the default
    /// look and the ends of the ranges for his size and clearance: he is drawn exactly where a
    /// roost holds him — at every look here but a scale of 4, whose 616-point picture no phone
    /// holds — and a look at which he is not drawn fails unless no roost holds him; his picture as
    /// the canvas draws it overlaps none of the pane, and no turn wherever a place clears the
    /// words, measured from the frames the views report as drawn — the full chat at the default
    /// look traps him, its reply margin narrower than his picture, so there he stands over the
    /// least of its words; and every pixel of the pane is the same with him as without.
    func testTheChatAsDrawnHasHimClearOfEveryWordAndTheMicrophone() throws {
        for (name, turns, roost) in [("empty", [Turn](), "gap"), ("full", PreviewTurns.full, "gap"),
                                     ("fitting", PreviewTurns.fitting, nil)] as [(String, [Turn], String?)] {
            let without = try stage(turns, mascot: nil)
            defer { without.window.isHidden = true }
            XCTAssertNil(without.canvas)
            var looks = [Look.Mascot()]
            for (scale, clearance) in [(0.25, 0), (0.25, 64), (4, 0), (2.0 / 3, 8)] as [(CGFloat, CGFloat)] {
                var mascot = Look.Mascot()
                mascot.scale = scale
                mascot.clearance = clearance
                looks.append(mascot)
            }
            for mascot in looks {
                let label = "\(name), scale \(mascot.scale), clearance \(mascot.clearance)"
                let with = try stage(turns, mascot: mascot)
                defer { with.window.isHidden = true }
                let canvas = try XCTUnwrap(with.canvas, label)
                let roam = try XCTUnwrap(canvas.roam, label)
                let field = try XCTUnwrap(roam.field, "\(label): the chat reported no geometry")
                XCTAssertNotNil(field.pane, label)
                XCTAssertNotNil(field.well, label)
                if name != "empty" { XCTAssertFalse(field.obstacles.isEmpty, "\(label): no turn reported its frame") }
                if let roost, mascot == Look.Mascot() {
                    XCTAssertEqual(roam.roost.name, roost, label)
                    XCTAssertFalse(roam.hidden, label)
                }
                let decision = MascotRoost.decide(field, size: MascotSprite.size(scale: mascot.scale),
                                                  clearance: mascot.clearance, reach: MascotSprite.reach(scale: mascot.scale),
                                                  from: nil)
                let expected = decision.roost
                XCTAssertEqual(roam.roost, expected, label)
                if name == "full", mascot == Look.Mascot() {
                    try Self.assertTrappedAtTheLeastCost(decision, frame: canvas.spriteFrame, label)
                }
                XCTAssertEqual(canvas.showing, expected != .none,
                               "\(label): drawn \(canvas.showing), where a roost \(expected.name == "none" ? "holds nothing" : "holds him")")
                // Every look here holds him but the largest, whose reach is wider than the screen;
                // where no place clears, he stands over the least of the words.
                let held = mascot.scale < 4
                XCTAssertEqual(canvas.showing, held, "\(label): \(expected.name)")
                if canvas.showing {
                    let drawn = canvas.spriteFrame
                    XCTAssertEqual(drawn.size, MascotSprite.size(scale: mascot.scale), label)
                    // The whole picture is drawn, its box where the roost has him.
                    let whole = canvas.drawnFrame
                    XCTAssertEqual(whole.width, CGFloat(Topo.width) * mascot.scale, accuracy: 0.001, label)
                    XCTAssertEqual(whole.height, CGFloat(Topo.height) * mascot.scale, accuracy: 0.001, label)
                    XCTAssertEqual(whole.minX + MascotSprite.box.minX * mascot.scale, drawn.minX, accuracy: 0.001, label)
                    XCTAssertEqual(whole.minY + MascotSprite.box.minY * mascot.scale, drawn.minY, accuracy: 0.001, label)
                    XCTAssertTrue(field.visible.insetBy(dx: -0.001, dy: -0.001).contains(Self.reached(drawn)),
                                  "\(label): his reach \(Self.reached(drawn)) is cut by \(field.visible)")
                    for limit in field.offLimits {
                        XCTAssertFalse(MascotRoost.overlap(Self.reached(drawn), limit),
                                       "\(label): his reach \(Self.reached(drawn)) over \(limit)")
                    }
                    XCTAssertFalse(MascotRoost.overlap(drawn, field.well!), "\(label): drawn over the well")
                    XCTAssertFalse(MascotRoost.overlap(drawn, field.pane!), "\(label): drawn over the pane")
                    if decision.choice?.clears == true {
                        for obstacle in field.covering {
                            XCTAssertFalse(MascotRoost.overlap(drawn, obstacle), "\(label): drawn over \(obstacle)")
                        }
                    }
                }
                try assertPaneUnchanged(without, with, field: field, canvas: canvas, label)
            }
        }
    }

    /// The whole pane, pixel for pixel, with a shade for the render server's rounding on a curve's
    /// edge.
    private func assertPaneUnchanged(_ without: Stage, _ with: Stage, field: MascotField, canvas: MascotCanvas,
                                     _ label: String) throws {
        let controls = canvas.convert(try XCTUnwrap(field.pane), to: with.window)
            .intersection(CGRect(origin: .zero, size: screen))
        let bare = try LookStage.bytes(without.image)
        let drawn = try LookStage.bytes(with.image)
        let scale = Int(with.image.scale)
        let width = Int(screen.width) * scale
        var differing = 0
        // `while` over pointers: this bundle is `-Onone`, where ranges cost seconds a picture.
        bare.withUnsafeBufferPointer { bare in
            drawn.withUnsafeBufferPointer { drawn in
                var y = Int(controls.minY) * scale
                while y < Int(controls.maxY) * scale {
                    var i = (y * width + Int(controls.minX) * scale) * 4
                    let end = (y * width + Int(controls.maxX) * scale) * 4
                    while i < end {
                        if abs(Int(drawn[i]) - Int(bare[i])) > 2 { differing += 1 }
                        i += 1
                    }
                    y += 1
                }
            }
        }
        XCTAssertEqual(differing, 0, "\(label): the pane changed with him over the chat")
    }

    /// A person's turn reports its bubble and not the row's width, so the room a short bubble
    /// leaves on its left is room. On the 393-point phone Sam's screenshot came from
    /// (`device-a70490e-trapped-on-flank.png`), the turn "Nothing, just testing the continuity
    /// feature :p" keeps the person's inset (`personLeadingInset`, 70 points, with the column's
    /// 16) and wraps within it, so its bubble starts at least 86 points in and ends at the
    /// column's edge, and the room left of it holds his picture 60 points wide with its clearance
    /// but not at his own size, so he can be trapped beside it. A narrower turn of two lines in the same place (`continuityShort`) leaves room a
    /// picture 74 points wide fits.
    func testTheRoomBesideAShortBubbleIsAGap() throws {
        let phone = CGSize(width: 393, height: 852)
        let clearance = Look.Mascot().clearance
        /// His picture `width` points wide, left of `bubble` by the clearance and level with its middle.
        func beside(_ bubble: CGRect, width: CGFloat) -> CGRect {
            let size = MascotSprite.size(scale: width / MascotSprite.box.width)
            return CGRect(x: bubble.minX - clearance - size.width, y: bubble.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
        let screenshot = try stage(PreviewTurns.continuity, mascot: Look.Mascot(), size: phone)
        defer { screenshot.window.isHidden = true }
        let field = try XCTUnwrap(screenshot.canvas?.roam?.field)
        let bubble = try XCTUnwrap(field.obstacles.first { $0.minX > 40 }, "no turn reported less than the row: \(field.obstacles)")
        let inset = Look().transcript.horizontalPadding + Look().transcript.personLeadingInset
        XCTAssertGreaterThanOrEqual(bubble.minX, inset - 0.5, "the bubble does not keep the person's inset: \(bubble)")
        XCTAssertEqual(bubble.maxX, 377, accuracy: 2)
        XCTAssertTrue(MascotRoost.holds(field, frame: beside(bubble, width: 60), clearance: clearance),
                      "the room left of the bubble is not room: \(field.covering)")
        XCTAssertFalse(MascotRoost.holds(field, frame: beside(bubble, width: MascotSprite.box.width), clearance: clearance),
                       "the room left of the bubble holds him at his own size: \(field.covering)")

        let short = try stage(PreviewTurns.continuityShort, mascot: Look.Mascot(), size: phone)
        defer { short.window.isHidden = true }
        let shortField = try XCTUnwrap(short.canvas?.roam?.field)
        let shortBubble = try XCTUnwrap(shortField.obstacles.first { $0.minX > 150 }, "\(shortField.obstacles)")
        XCTAssertTrue(MascotRoost.holds(shortField, frame: beside(shortBubble, width: 74), clearance: clearance),
                      "the room left of the narrow bubble is not room: \(shortField.covering)")
    }

    func testProbeFinger() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for off in [false, true] { for way in ["bare", "finger", "held", "up first", "up first slow", "1.5s later", "up first 1.5s later"] {
            TranscriptView.MadeRows.off = off
            TranscriptView.MadeRows.lines = []
            let view = ChatCanvas(turns: PreviewTurns.ragged, mascot: MascotState(model: "claude-opus-5", activity: .searching))
                .environment(\.scenePhase, .active).transaction { $0.animation = nil }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.rootViewController = UIHostingController(rootView: view)
            window.isHidden = false
            func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)); window.layoutIfNeeded() }
            wait(way.hasSuffix("later") ? 2 : 0.5)
            let s = try XCTUnwrap(find(UIScrollView.self, in: window))
            let end = s.contentSize.height + s.adjustedContentInset.bottom - s.bounds.height
            func to(_ y: CGFloat) { s.setContentOffset(CGPoint(x: 0, y: y), animated: false); TranscriptView.MadeRows.note("SET \(y)") }
            if way != "bare" { s.delegate?.scrollViewWillBeginDragging?(s); wait(0.1) }
            if way.hasPrefix("up first") { let slow = way.contains("slow") ? 20 : 2; for i in 1...slow { to(end - 120 * CGFloat(i) / CGFloat(slow)); wait(0.03) }; for i in 1...slow { to(end - 120 + 120 * CGFloat(i) / CGFloat(slow)); wait(0.03) } }
            to(end); wait(0.1)
            if way != "bare", way != "held" { s.delegate?.scrollViewDidEndDragging?(s, willDecelerate: false) }
            TranscriptView.MadeRows.note("DONE")
            var at: [CGFloat] = []
            for _ in 0..<8 { wait(0.25); at.append(s.contentOffset.y) }
            print("[probe] off=\(off) \(way): end \(end), then \(at)\n  " + TranscriptView.MadeRows.lines.joined(separator: "\n  "))
            window.isHidden = true
        } }
        TranscriptView.MadeRows.off = false
    }

    /// Topo's reply reports its lines and not its frame, which is as wide as its widest line, and
    /// keeps a margin after them (`replyTrailingInset`, 70 points on the phone): with the
    /// column's padding, 86 points on the 393-point phone, too narrow for his picture at a scale
    /// of 1 with its clearance and his reach, so a reply whose lines run to the column's edge
    /// traps him, and the ends of short lines add to it. `PreviewTurns.continuity` scrolled to its
    /// end, as the phone Sam's screenshot came from rests, has him trapped: once any glide has ended he is
    /// drawn on the right beside the reply, over the least of its words. `PreviewTurns.ragged`, whose last reply ends
    /// in two short paragraphs, frees him beside them, clear of every line.
    func testTheMarginBesideAReplyTrapsHimUnlessItsLinesEndShort() throws {
        let phone = CGSize(width: 393, height: 852)
        var original = Look.Mascot()
        original.scale = 1
        let clearance = original.clearance
        let size = MascotSprite.size(scale: 1)
        let look = Look()
        for (name, turns) in [("continuity", PreviewTurns.continuity), ("ragged", PreviewTurns.ragged)] {
            let chat = try stage(turns, mascot: original, size: phone, atEnd: true)
            defer { chat.window.isHidden = true }
            let field = try XCTUnwrap(chat.canvas?.roam?.field, name)
            let lines = field.covering.filter { $0.minX == 16 && $0.height > 18 && $0.height < 24 }
            XCTAssertGreaterThan(lines.count, 10, "\(name): Topo's replies did not report their lines: \(field.covering)")
            let edge = field.visible.maxX - look.transcript.horizontalPadding - look.transcript.replyTrailingInset
            XCTAssertLessThanOrEqual(lines.map(\.maxX).max() ?? 0, edge + 0.5, "\(name): a line ran into the margin")
            XCTAssertGreaterThan(size.width + MascotSprite.reach(scale: 1).right + clearance, field.visible.maxX - edge,
                                 "\(name): the margin alone holds him")
            // The scroll may have sent him gliding: let him arrive, then measure where he is drawn.
            let canvas = try XCTUnwrap(chat.canvas, name)
            var frames = 0
            while canvas.roam?.needsTime == true, frames < 900 { canvas.step(1.0 / 30); frames += 1 }
            XCTAssertEqual(canvas.roam?.needsTime, false, "\(name): still moving after 30 seconds")
            let roost = try XCTUnwrap(canvas.roam?.roost.frame, "\(name): he stands nowhere")
            let spot = canvas.spriteFrame
            XCTAssertEqual(spot, roost, "\(name): drawn at \(spot), not where he stands, \(roost)")
            XCTAssertEqual(canvas.roam?.roost.name, "gap", name)
            XCTAssertTrue(canvas.showing, name)
            XCTAssertGreaterThan(spot.midX, field.visible.midX, "\(name): not on the right: \(spot)")
            let alongside = lines.filter { $0.minY < spot.maxY + clearance && $0.maxY > spot.minY - clearance }
            XCTAssertFalse(alongside.isEmpty, "\(name): not beside the reply: \(spot)")
            let decision = try XCTUnwrap(canvas.roam?.decision, "\(name): no decision")
            if name == "continuity" {
                try Self.assertTrappedAtTheLeastCost(decision, frame: spot, name)
            } else {
                XCTAssertEqual(decision.choice?.clears, true, "\(name): \(spot)")
                for line in alongside {
                    XCTAssertGreaterThanOrEqual(spot.minX, line.maxX + clearance - 0.001, "\(name): over \(line): \(spot)")
                }
                let short = lines.sorted { $0.minY < $1.minY }.suffix(2)
                XCTAssertTrue(short.allSatisfy { $0.maxX < 150 }, "the two short paragraphs: \(lines)")
                for line in short {
                    XCTAssertTrue(spot.minY < line.maxY && spot.maxY > line.minY, "not beside \(line): \(spot)")
                }
            }
        }
    }

    /// A quote inside a quote reports a bar for each level, so Topo stands clear of both: they are
    /// in two columns, not one, and the words beside them report their lines as any other words do
    /// (`PreviewTurns.nestedQuote`).
    func testANestedQuoteReportsABarPerLevel() throws {
        let phone = CGSize(width: 393, height: 852)
        let look = Look()
        let chat = try stage(PreviewTurns.nestedQuote, mascot: Look.Mascot(), size: phone)
        defer { chat.window.isHidden = true }
        let field = try XCTUnwrap(chat.canvas?.roam?.field)
        let edge = field.visible.maxX - look.transcript.horizontalPadding - look.transcript.replyTrailingInset
        let reply = field.covering.filter { $0.minX < 100 && $0 != field.pane && $0 != field.well }
        let bars = reply.filter { $0.width <= look.markdown.quoteBarWidth + 0.5 && $0.height > 10 }
        XCTAssertGreaterThanOrEqual(bars.count, 3, "the nested quote's bars were not all reported: \(reply)")
        let columns = Set(bars.map { ($0.minX * 2).rounded() / 2 })
        XCTAssertGreaterThanOrEqual(columns.count, 2, "every bar was reported in one column: \(bars)")
        let inner = look.transcript.horizontalPadding + look.markdown.quoteBarWidth + look.markdown.quoteIndent
        XCTAssertTrue(columns.contains { abs($0 - inner) < 1.5 },
                      "no bar stands where the second level's does (\(inner)): \(columns.sorted())")
        let lines = reply.filter { $0.height < 30 && $0.width > look.markdown.quoteBarWidth + 1 }
        XCTAssertGreaterThanOrEqual(lines.count, 4, "the quote's words did not report their lines: \(reply)")
        for rect in reply {
            XCTAssertLessThanOrEqual(rect.maxX, edge + 0.5, "a block ran into the margin: \(rect)")
        }
        let spot = try XCTUnwrap(chat.canvas?.roam?.roost.frame, "he stands nowhere")
        XCTAssertTrue(MascotRoost.holds(field, frame: spot, clearance: look.mascot.clearance),
                      "he stands over a block: \(spot) \(field.covering)")
    }

    /// A reply drawn as markdown reports its blocks: each text's lines one at a time — the
    /// heading's, the paragraphs', each list item's marker and words — and what draws a shape of
    /// its own whole: the fence's enclosure and the quote's bar. None of it runs into the reply's
    /// margin, and he stands in a gap clear of every one of them (`PreviewTurns.markdown`).
    func testAMarkdownReplyReportsItsBlocks() throws {
        let phone = CGSize(width: 393, height: 852)
        let look = Look()
        func reply(_ field: MascotField) -> [CGRect] {
            field.covering.filter { $0.minX < 100 && $0 != field.pane && $0 != field.well }
        }
        // Read once the reply has reported what it holds with every text's lines read: 18 rects —
        // the heading's line, the paragraph's four, each list item's marker and words, the quote's
        // bar and its two lines, the fence's enclosure, and the turn's time.
        let chat = try stage(PreviewTurns.markdown, mascot: Look.Mascot(), size: phone,
                             until: { reply($0).count >= 18 })
        defer { chat.window.isHidden = true }
        let field = try XCTUnwrap(chat.canvas?.roam?.field)
        let edge = field.visible.maxX - look.transcript.horizontalPadding - look.transcript.replyTrailingInset
        let reply = reply(field)
        let fence = reply.filter { $0.height > 30 && $0.width > edge - 16 - 2 }
        XCTAssertEqual(fence.count, 1, "the fence's enclosure was not reported whole: \(reply)")
        let lines = reply.filter { $0.height < 30 }
        XCTAssertGreaterThanOrEqual(lines.count, 12, "the reply's blocks did not report their lines: \(reply)")
        let markers = lines.filter { $0.width < 20 }
        XCTAssertGreaterThanOrEqual(markers.count, 4, "the list's markers were not reported: \(lines)")
        XCTAssertTrue(reply.contains { $0.width < 5 && $0.height > 18 }, "the quote's bar was not reported: \(reply)")
        for rect in reply {
            XCTAssertLessThanOrEqual(rect.maxX, edge + 0.5, "a block ran into the margin: \(rect)")
        }
        let spot = try XCTUnwrap(chat.canvas?.roam?.roost.frame, "he stands nowhere")
        XCTAssertEqual(chat.canvas?.roam?.roost.name, "gap")
        XCTAssertTrue(MascotRoost.holds(field, frame: spot, clearance: look.mascot.clearance),
                      "he stands over a block: \(spot) \(field.covering)")
    }

    /// With him drawn somewhere, the stage is different somewhere: the test above is not holding
    /// two pictures of nothing.
    func testHeIsDrawnAtAll() throws {
        for turns in [[], PreviewTurns.full] {
            let without = try stage(turns, mascot: nil)
            defer { without.window.isHidden = true }
            let with = try stage(turns, mascot: Look.Mascot())
            defer { with.window.isHidden = true }
            XCTAssertTrue(with.canvas?.showing ?? false)
            XCTAssertTrue(try LookStage.differ(try LookStage.bytes(without.image), try LookStage.bytes(with.image)),
                          "Topo drew nothing on the stage")
        }
    }

    // MARK: Beside a code block the voice has reached

    /// A code block left of the transcript's midline, one right of it, and one across the
    /// column as a reply draws it, each with a line of the reply over it.
    static let leftHeavy = CGRect(x: 16, y: 220, width: 240, height: 120)
    static let rightHeavy = CGRect(x: 146, y: 220, width: 240, height: 120)
    static let acrossTheColumn = CGRect(x: 16, y: 220, width: 300, height: 120)

    private func beside(_ block: CGRect, in field: MascotField) -> MascotRoost.Decision {
        MascotRoost.beside(block, in: field, size: MascotSprite.size(scale: Look.Mascot().scale),
                           clearance: Look.Mascot().clearance, reach: MascotSprite.reach(scale: Look.Mascot().scale))
    }

    /// With the voice at a block left of the midline he stands right of it, and at one right of
    /// the midline left of it: on the other side of the block's frame, level with it, clear of
    /// it and of every word — where the roost chooser alone, from where he stood, keeps him on
    /// the block's own side.
    func testBesideABlockHeStandsOnTheOtherSideOfIt() throws {
        let size = MascotSprite.size(scale: Look.Mascot().scale)
        let clearance = Look.Mascot().clearance
        let reach = MascotSprite.reach(scale: Look.Mascot().scale)
        for (name, block, standing) in [("left-heavy", Self.leftHeavy, CGPoint(x: 30, y: 40)),
                                        ("right-heavy", Self.rightHeavy, CGPoint(x: 280, y: 40))] {
            let field = Self.field([CGRect(x: 16, y: 190, width: 200, height: 20), block])
            // Where he stands already is a gap on the block's side: the chooser alone keeps him.
            let kept = try XCTUnwrap(MascotRoost.decide(field, size: size, clearance: clearance, reach: reach,
                                                        from: standing).choice, name)
            XCTAssertEqual(kept.frame.midX < Self.visible.midX, block.midX < Self.visible.midX,
                           "\(name): the fixture does not start him on the block's side")

            let decision = beside(block, in: field)
            let chosen = try XCTUnwrap(decision.choice, "\(name): nowhere to stand")
            XCTAssertTrue(chosen.clears, "\(name): \(chosen.frame) is over words")
            if block.midX <= Self.visible.midX {
                XCTAssertGreaterThanOrEqual(chosen.frame.minX, block.maxX + clearance - 0.001,
                                            "\(name): \(chosen.frame) is not right of \(block)")
            } else {
                XCTAssertLessThanOrEqual(chosen.frame.maxX, block.minX - clearance + 0.001,
                                         "\(name): \(chosen.frame) is not left of \(block)")
            }
            XCTAssertTrue(chosen.frame.maxY > block.minY && chosen.frame.minY < block.maxY,
                          "\(name): \(chosen.frame) is not level with \(block)")
            XCTAssertTrue(MascotRoost.holds(field, frame: chosen.frame, clearance: clearance, reach: reach),
                          "\(name): \(chosen.frame) is not a roost of the whole transcript")
        }
    }

    /// A block across the column, as a reply draws one, leaves a margin narrower than he is: he
    /// still stands on its other side, over the least of it, inside the screen and off the glass.
    func testBesideABlockAcrossTheColumnHeStandsInItsMarginOverTheLeastOfIt() throws {
        let block = Self.acrossTheColumn
        // The reply above and below it, across the column too and meeting it: nowhere clears,
        // and every place in the margin is over as much.
        let field = Self.field([CGRect(x: 16, y: 0, width: 300, height: 220), block,
                                CGRect(x: 16, y: 340, width: 300, height: 288)])
        let chosen = try XCTUnwrap(beside(block, in: field).choice)
        let reach = MascotSprite.reach(scale: Look.Mascot().scale)
        XCTAssertFalse(chosen.clears, "the fixture leaves a gap")
        XCTAssertGreaterThanOrEqual(chosen.frame.minX, block.midX, "\(chosen.frame) reaches the block's own side")
        XCTAssertEqual(chosen.frame.midY, block.midY, accuracy: 0.001, "not level with the block")
        XCTAssertEqual(chosen.frame.maxX, Self.visible.maxX - reach.right, accuracy: 0.001,
                       "not flush with the edge of his room, the least of him over the block")
        XCTAssertTrue(MascotRoost.admits(field, frame: chosen.frame, clearance: Look.Mascot().clearance, reach: reach))
    }

    /// Through the roam: a block the voice reaches, reported with the geometry, sends him across
    /// the transcript to its other side in one glide once the geometry has settled; the same
    /// block scrolled is not visited again; the next cue, at a block on the other side, sends him
    /// back. Placed on the glass or at a pin he is not moved.
    func testTheRoamGoesToStandBesideEachBlockTheVoiceReaches() throws {
        let settings = MascotRoam.Settings(Look.Mascot(), reduceMotion: false)
        let lines = [CGRect(x: 16, y: 190, width: 200, height: 20)]
        var roam = MascotRoam(settings)
        var time = 0.0
        func run(_ field: MascotField) {
            roam.observe(field, at: time)
            let until = time + 30
            while roam.needsTime, time < until {
                time += 1.0 / 30
                roam.advance(to: time)
            }
        }
        var field = Self.field(lines + [Self.rightHeavy])
        run(field)
        let start = try XCTUnwrap(roam.roost.frame)
        XCTAssertGreaterThan(start.midX, Self.visible.midX, "he starts on the right")

        field.beside = MascotField.Beside(frame: Self.rightHeavy, serial: 1)
        run(field)
        let left = try XCTUnwrap(roam.roost.frame)
        XCTAssertLessThanOrEqual(left.maxX, Self.rightHeavy.minX, "\(left) is not left of the right-heavy block")
        XCTAssertEqual(roam.picture, left, "the glide did not end where it was going")
        XCTAssertEqual(roam.moves, 1, "not one glide")
        XCTAssertEqual(roam.visited, 1)

        // The same cue, the transcript scrolled a little: not a second visit.
        var scrolled = Self.field((lines + [Self.rightHeavy]).map { $0.offsetBy(dx: 0, dy: -4) })
        scrolled.beside = MascotField.Beside(frame: Self.rightHeavy.offsetBy(dx: 0, dy: -4), serial: 1)
        run(scrolled)
        XCTAssertEqual(roam.moves, 1, "the same block visited again")

        // The next reply lands with its block on the left, and he settles as he would; then the
        // voice reaches it.
        var next = Self.field(lines + [Self.leftHeavy])
        run(next)
        let before = roam.moves
        XCTAssertEqual(roam.visited, 1)
        next.beside = MascotField.Beside(frame: Self.leftHeavy, serial: 2)
        run(next)
        let right = try XCTUnwrap(roam.roost.frame)
        XCTAssertGreaterThanOrEqual(right.minX, Self.leftHeavy.maxX, "\(right) is not right of the left-heavy block")
        XCTAssertEqual(roam.picture, right)
        XCTAssertEqual(roam.moves, before + 1, "not one glide")
        XCTAssertEqual(roam.visited, 2)
        XCTAssertEqual(roam.facing, .right)

        var pinLook = Look.Mascot()
        pinLook.placement = .pinned
        var pinned = MascotRoam(MascotRoam.Settings(pinLook, reduceMotion: false))
        var placed = Self.field(lines + [Self.leftHeavy])
        pinned.observe(placed, at: 0)
        var clock = 0.0
        while pinned.needsTime, clock < 30 { clock += 1.0 / 30; pinned.advance(to: clock) }
        let pin = try XCTUnwrap(pinned.roost.frame)
        placed.beside = MascotField.Beside(frame: Self.leftHeavy, serial: 1)
        pinned.observe(placed, at: clock)
        while pinned.needsTime, clock < 60 { clock += 1.0 / 30; pinned.advance(to: clock) }
        XCTAssertEqual(pinned.roost.frame, pin, "a pinned Topo went to the block")
        XCTAssertNil(pinned.visited)
    }

    /// A reply with two blocks across the column and prose between them, as the phone draws one:
    /// a line over the first block, two short lines between them that leave a gap on the right
    /// exactly his height and clearance tall, and the reply running on under the second block to
    /// the glass.
    static let firstBlock = CGRect(x: 16, y: 50, width: 370, height: 100)
    static let secondBlock = CGRect(x: 16, y: 255, width: 370, height: 120)
    static let twoBlockReply = [CGRect(x: 16, y: 20, width: 284, height: 20), firstBlock,
                                CGRect(x: 16, y: 160, width: 134, height: 20),
                                CGRect(x: 16, y: 184, width: 124, height: 20), secondBlock,
                                CGRect(x: 16, y: 385, width: 370, height: 155)]

    /// Beside each block of a reply he stands level with that block, whatever gap the prose
    /// between them leaves: a gap that clears but is level with neither is not beside either,
    /// and the one gap nearest both would have him stand in the same place for each.
    func testBesideEachOfTwoBlocksHeStandsLevelWithThatBlock() throws {
        let field = Self.field(Self.twoBlockReply)
        var chosen: [CGRect] = []
        for (name, block) in [("first", Self.firstBlock), ("second", Self.secondBlock)] {
            let frame = try XCTUnwrap(beside(block, in: field).choice, "\(name): nowhere to stand").frame
            XCTAssertTrue(frame.maxY > block.minY && frame.minY < block.maxY,
                          "\(name): \(frame) is not level with \(block)")
            XCTAssertGreaterThanOrEqual(frame.minX, block.midX, "\(name): \(frame) reaches the block's own side")
            chosen.append(frame)
        }
        XCTAssertNotEqual(chosen[0], chosen[1], "the same place beside both blocks")
    }

    /// Through the roam, the voice reaching the first block of a reply and then the second: he
    /// goes beside the first, then on to the second, one glide each.
    func testTheRoamGoesOnFromTheFirstBlockToTheSecond() throws {
        let settings = MascotRoam.Settings(Look.Mascot(), reduceMotion: false)
        var roam = MascotRoam(settings)
        var time = 0.0
        func run(_ field: MascotField) {
            roam.observe(field, at: time)
            let until = time + 30
            while roam.needsTime, time < until {
                time += 1.0 / 30
                roam.advance(to: time)
            }
        }
        var field = Self.field(Self.twoBlockReply)
        run(field)

        field.beside = MascotField.Beside(frame: Self.firstBlock, serial: 1)
        run(field)
        let first = try XCTUnwrap(roam.picture)
        XCTAssertEqual(roam.visited, 1)
        XCTAssertTrue(first.maxY > Self.firstBlock.minY && first.minY < Self.firstBlock.maxY,
                      "\(first) is not level with the first block")
        let moves = roam.moves

        field.beside = MascotField.Beside(frame: Self.secondBlock, serial: 2)
        run(field)
        let second = try XCTUnwrap(roam.picture)
        XCTAssertEqual(roam.visited, 2)
        XCTAssertTrue(second.maxY > Self.secondBlock.minY && second.minY < Self.secondBlock.maxY,
                      "\(second) is not level with the second block: he stayed at \(first)")
        XCTAssertEqual(roam.moves, moves + 1, "not one glide to the second block")
        XCTAssertEqual(roam.roost.frame, second, "the glide did not end where it was going")
    }

    // MARK: Facing

    /// The facing is which half of the transcript his centre is in: right of the midline faces
    /// right, which the engine draws mirrored with the sign held out to the left; left of it, and
    /// on it, is the picture as drawn. A measure that is not a number decides the picture as drawn.
    func testTheFacingIsTheHalfOfTheTranscriptHisCentreIsIn() {
        XCTAssertEqual(MascotFacing.of(centreX: 161, midlineX: 160), .right, "the right half")
        XCTAssertEqual(MascotFacing.of(centreX: 160.01, midlineX: 160), .right, "just right of the line")
        XCTAssertEqual(MascotFacing.of(centreX: 159, midlineX: 160), .left, "the left half")
        XCTAssertEqual(MascotFacing.of(centreX: 160, midlineX: 160), .left, "on the line")
        XCTAssertEqual(MascotFacing.of(centreX: .nan, midlineX: 160), .left)
        XCTAssertEqual(MascotFacing.of(centreX: 200, midlineX: .infinity), .left)
        XCTAssertEqual(MascotFacing.of(centreX: .infinity, midlineX: 160), .left)
    }

    /// A roam over `field` left to settle, at the default look.
    private func settled(_ field: MascotField, from start: MascotField? = nil) -> MascotRoam {
        var roam = MascotRoam(MascotRoam.Settings(Look.Mascot(), reduceMotion: false))
        var time = 0.0
        for next in [start, field].compactMap({ $0 }) {
            roam.observe(next, at: time)
            let until = time + 30
            while roam.needsTime, time < until {
                time += 1.0 / 30
                roam.advance(to: time)
            }
        }
        return roam
    }

    /// A column of turns the whole height of the transcript, leaving room for him only between
    /// `left` and `right`.
    private func only(between left: CGFloat, and right: CGFloat) -> MascotField {
        Self.field([CGRect(x: 0, y: 0, width: left, height: 628),
                    CGRect(x: right, y: 0, width: 402 - right, height: 628)])
    }

    /// Through the roost path: the roam decides the facing with the roost, from the roost's centre
    /// against the transcript's midline. An empty chat puts him in the bottom trailing corner,
    /// right of the line, facing right; a gap only on the left half faces him left; a gap whose
    /// centre is exactly on the line is the picture as drawn; and a new roost across the line turns
    /// him at the decision, before the glide there has ended, and back again.
    func testTheRoostDecidesTheFacingEitherSideOfTheMidlineAndOnIt() throws {
        let size = MascotSprite.size(scale: Look.Mascot().scale)
        let clearance = Look.Mascot().clearance
        let midline = Self.visible.midX

        let empty = settled(Self.field([]))
        let right = try XCTUnwrap(empty.roost.frame)
        XCTAssertGreaterThan(right.midX, midline)
        XCTAssertEqual(empty.facing, .right, "an empty chat")

        let leftField = only(between: 8, and: midline - 4)
        let onLeft = settled(leftField)
        let left = try XCTUnwrap(onLeft.roost.frame, "no gap on the left half")
        XCTAssertLessThan(left.midX, midline)
        XCTAssertEqual(onLeft.facing, .left, "a gap on the left half")

        // A gap exactly his width and his clearance either side, centred on the midline.
        let edge = midline - size.width / 2 - clearance
        let onLine = settled(only(between: edge, and: 2 * midline - edge))
        let centred = try XCTUnwrap(onLine.roost.frame, "the centred gap does not hold him")
        XCTAssertEqual(centred.midX, midline, accuracy: 0.001)
        XCTAssertEqual(onLine.facing, .left, "on the line")

        // From the right to the left half: the facing is the new roost's from the decision on,
        // while he is still gliding there.
        var across = MascotRoam(MascotRoam.Settings(Look.Mascot(), reduceMotion: false))
        across.observe(Self.field([]), at: 0)
        var time = 0.0
        while across.needsTime, time < 30 { time += 1.0 / 30; across.advance(to: time) }
        XCTAssertEqual(across.facing, .right)
        across.observe(leftField, at: time)
        var turnedMidGlide = false
        while across.needsTime, time < 60 {
            time += 1.0 / 30
            across.advance(to: time)
            if across.swimming, across.facing == .left { turnedMidGlide = true }
        }
        XCTAssertTrue(turnedMidGlide, "the facing waited for the glide to end")
        XCTAssertEqual(across.facing, .left)
        XCTAssertEqual(across.moves, 1)
    }

    /// Facing right his picture's reach is mirrored, so what reaches past his box on his left
    /// reaches as far on his right: the reach is the same on both sides of the box, and a roost in
    /// the bottom trailing corner keeps the whole of it inside the transcript's frame and off the
    /// glass in either facing.
    func testTheReachHoldsHisPictureInsideTheScreenInEitherFacing() throws {
        let reach = MascotSprite.reach(scale: Look.Mascot().scale)
        XCTAssertEqual(reach.left, reach.right, accuracy: 0.001)
        let roam = settled(Self.field([]))
        XCTAssertEqual(roam.facing, .right)
        let frame = try XCTUnwrap(roam.roost.frame)
        let drawn = reach.around(frame)
        XCTAssertLessThanOrEqual(drawn.maxX, Self.visible.maxX + 0.001, "his reach runs past the screen's edge")
        XCTAssertGreaterThanOrEqual(drawn.minX, Self.visible.minX - 0.001)
        XCTAssertFalse(MascotRoost.overlap(drawn, Self.pane), "his reach is on the glass")
        XCTAssertFalse(MascotRoost.overlap(drawn, Self.well))
    }
}
