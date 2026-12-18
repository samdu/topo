import CoreGraphics
import TopoMascot
import UIKit
import XCTest

@testable import Topo

/// Where Topo sits is a policy (`Look.Mascot.placement`): roaming the gaps, on the glass, or at a
/// pin. Each is held here over the chat's geometry as the simulator reports it for a 402-point
/// phone — an empty chat, a full one, and the keyboard up — and the ways between them: a change
/// of policy is a glide, the keyboard lifts a pinned Topo only while it is up, and a drag pins him
/// where it lets go.
@MainActor
final class MascotPlacementTests: XCTestCase {
    static let scale: CGFloat = 1
    static let size = MascotSprite.size(scale: scale)
    static let reach = MascotSprite.reach(scale: scale)
    static let frame = 1.0 / 30

    /// The transcript ends above the lines under it; the pane below, with its well in the middle.
    static let visible = CGRect(x: 0, y: 0, width: 402, height: 586)
    static let pane = CGRect(x: 40, y: 636, width: 321, height: 80)
    static let well = CGRect(x: 165, y: 640, width: 72, height: 72)

    static func settings(_ placement: Look.Mascot.Placement, pin: CGPoint = Look.Mascot().pin,
                         reduceMotion: Bool = false) -> MascotRoam.Settings {
        MascotRoam.Settings(size: size, clearance: 8, reach: reach, settle: 0.6,
                            reduceMotion: reduceMotion, placement: placement, pin: pin)
    }

    /// Where the look puts him on the glass in `field`, at this suite's size and reach.
    static func glass(_ field: MascotField) -> CGRect? {
        MascotPerch.glass(field, size: size, inset: Look.Composer().perchInset, reach: reach)
    }

    /// An empty chat, a full one — words down the whole column — and either with the keyboard up,
    /// the pane riding on it as a row, short and wide with its well in its leading end, and the
    /// transcript ending above it.
    static func field(full: Bool = false, keyboard: Bool = false) -> MascotField {
        let words = full ? stride(from: 12.0, to: 580, by: 44).map { CGRect(x: 16, y: $0, width: 370, height: 32) } : []
        guard keyboard else { return MascotField(visible: visible, obstacles: words, pane: pane, well: well) }
        return MascotField(visible: CGRect(x: 0, y: 0, width: 402, height: 330), obstacles: words.filter { $0.maxY < 330 },
                           pane: CGRect(x: 14, y: 344, width: 374, height: 53),
                           well: CGRect(x: 17, y: 346, width: 48, height: 48),
                           keyboard: CGRect(x: 0, y: 400, width: 402, height: 474))
    }

    /// At each end of the range `perchInset` is read in, on a screen 320 points wide with the
    /// pane as a row over the keyboard: he stands on the pane's top edge with his reach inside
    /// the transcript's width at both sides.
    func testAtEachEndOfThePerchInsetHisReachIsInsideTheNarrowestScreen() throws {
        let field = MascotField(visible: CGRect(x: 0, y: 0, width: 320, height: 250), obstacles: [],
                                pane: CGRect(x: 11, y: 262, width: 298, height: 53),
                                well: CGRect(x: 14, y: 264, width: 48, height: 48),
                                keyboard: CGRect(x: 0, y: 320, width: 320, height: 248))
        for inset in [0, 200] as [CGFloat] {
            let box = try XCTUnwrap(MascotPerch.glass(field, size: Self.size, inset: inset, reach: Self.reach), "\(inset)")
            XCTAssertGreaterThanOrEqual(box.minX - Self.reach.left, -0.001, "\(inset): his reach is past the leading edge")
            XCTAssertLessThanOrEqual(box.maxX + Self.reach.right, 320.001, "\(inset): his reach is past the trailing edge")
            XCTAssertEqual(box.minY + (CGFloat(Topo.shelfY) - MascotSprite.box.minY) * Self.scale, 262, accuracy: 0.001,
                           "\(inset): his shelf is not the pane's top edge")
        }
    }

    /// A roam under `settings` handed `fields` in turn, each left to settle.
    private func settled(_ settings: MascotRoam.Settings, _ fields: [MascotField], time: inout Double) -> MascotRoam {
        var roam = MascotRoam(settings, frame: Self.frame)
        for field in fields { run(&roam, field, time: &time) }
        return roam
    }

    private func run(_ roam: inout MascotRoam, _ field: MascotField? = nil, time: inout Double, for seconds: Double = 60) {
        if let field { roam.observe(field, at: time) }
        let until = time + seconds
        repeat {
            time += Self.frame
            roam.advance(to: time)
        } while roam.needsTime && time < until
    }

    // MARK: Glass

    /// On the glass he stands on the pane's top edge over its leading end — his body's axis the
    /// look's inset in from the pane's leading edge, as far as keeps his reach inside the
    /// transcript's width, and the engine's shelf on the pane's top edge — over an empty chat, a
    /// full one, and on the row with the keyboard up. Where he stands is the pane's and the look's
    /// alone: the well going from the middle of the pane to its end moves nothing of his. Once
    /// placed, he is put at once as the pane moves: he rides it, with no glide and no settle.
    /// Words are not his to keep clear of there, so nothing is over him; he faces left, his centre
    /// being left of the transcript's middle.
    func testOnTheGlassHeStandsOverThePanesLeadingEndAndRidesThePane() throws {
        var time = 0.0
        var roam = settled(Self.settings(.glass), [Self.field()], time: &time)
        for (label, field) in [("empty", Self.field()), ("full", Self.field(full: true)),
                               ("keyboard up", Self.field(keyboard: true)), ("full, keyboard up", Self.field(full: true, keyboard: true)),
                               ("keyboard down", Self.field())] {
            let moves = roam.moves
            roam.observe(field, at: time)
            // At once: the geometry it arrives in, before any tick of the clock.
            let box = try XCTUnwrap(roam.picture, label)
            let pane = try XCTUnwrap(field.pane), well = try XCTUnwrap(field.well)
            XCTAssertEqual(roam.roost.name, "glass", label)
            XCTAssertEqual(roam.moves, moves, "\(label): he glided rather than riding the pane")
            XCTAssertFalse(roam.swimming, label)
            XCTAssertEqual(box.minY + (CGFloat(Topo.shelfY) - MascotSprite.box.minY) * Self.scale, pane.minY,
                           accuracy: 0.001, "\(label): his shelf is not the pane's top edge")
            let axis = max(pane.minX + Look.Composer().perchInset, field.visible.minX + Self.reach.left + Self.size.width / 2)
            XCTAssertEqual(box.midX, axis, accuracy: 0.001, "\(label): his body is not the look's inset from the pane's leading edge")
            XCTAssertGreaterThanOrEqual(box.minX - Self.reach.left, field.visible.minX - 0.001, "\(label): his reach is past the screen's edge")
            XCTAssertLessThan(box.midX, pane.midX, "\(label): not over the pane's leading end")
            // A function of the pane and the look alone.
            var moved = field
            moved.well = well.offsetBy(dx: 90, dy: 0)
            XCTAssertEqual(Self.glass(moved), box, "\(label): the well moved him")
            moved.well = nil
            XCTAssertEqual(Self.glass(moved), box, "\(label): he needs a well to stand on the glass")
            // What he is drawn in on the glass is what is above the pane, and nothing on it.
            let slot = try XCTUnwrap(MascotPerch.glassSlot(field))
            XCTAssertFalse(MascotRoost.overlap(slot, pane), label)
            XCTAssertFalse(MascotRoost.overlap(slot, well), label)
            XCTAssertEqual(slot.maxY, pane.minY, accuracy: 0.001, label)
            XCTAssertEqual(slot.minX, field.visible.minX, label)
            XCTAssertEqual(slot.maxX, field.visible.maxX, label)
            XCTAssertTrue(slot.contains(CGPoint(x: box.midX, y: 0)), "\(label): the slot does not reach the top of the screen")
            XCTAssertFalse(roam.covered, "\(label): words or glass counted over him on the glass")
            XCTAssertEqual(roam.facing, .left, label)
            run(&roam, time: &time, for: 2)
            XCTAssertEqual(roam.picture, box, "\(label): he moved off the glass on the clock")
        }
        XCTAssertEqual(roam.moves, 0)
    }

    /// The look's inset reaches where he stands, and a pane at the screen's very edge still keeps
    /// his reach inside the transcript's width.
    func testTheLooksInsetIsWhereHeStandsAndTheScreensEdgeHoldsHim() throws {
        let field = Self.field()
        let near = try XCTUnwrap(MascotPerch.glass(field, size: Self.size, inset: 60, reach: Self.reach))
        let far = try XCTUnwrap(MascotPerch.glass(field, size: Self.size, inset: 160, reach: Self.reach))
        XCTAssertEqual(far.midX - near.midX, 100, accuracy: 0.001)
        XCTAssertEqual(near.midX, Self.pane.minX + 60, accuracy: 0.001)
        var edge = field
        edge.pane = CGRect(x: 0, y: 636, width: 402, height: 80)
        for inset in [0, 200] as [CGFloat] {
            let box = try XCTUnwrap(MascotPerch.glass(edge, size: Self.size, inset: inset, reach: Self.reach))
            XCTAssertGreaterThanOrEqual(box.minX - Self.reach.left, edge.visible.minX - 0.001, "\(inset): his reach is past the leading edge")
            XCTAssertLessThanOrEqual(box.maxX + Self.reach.right, edge.visible.maxX + 0.001, "\(inset): his reach is past the trailing edge")
        }
    }

    /// With no pane to sit on he stands nowhere and is not drawn.
    func testOnTheGlassWithNoPaneHeIsNotDrawn() {
        var roam = MascotRoam(Self.settings(.glass), frame: Self.frame)
        roam.observe(MascotField(visible: Self.visible), at: 0)
        XCTAssertTrue(roam.hidden)
        XCTAssertEqual(roam.roost, .none)
    }

    /// A placed Topo is put where the look places him once the transcript has been read and the
    /// chat has held still for a settle, at once, and never walks there: the geometries of a chat
    /// still laying itself out — a transcript 47 points wide, the glass not yet up — place him
    /// nowhere, and the pin is read in the frame the chat settled on, not the first it reported.
    func testAPlacedTopoIsPlacedAtOnceWhenTheChatIsLaidOut() throws {
        let early = MascotField(visible: CGRect(x: 0, y: 0, width: 47, height: 60),
                                pane: CGRect(x: 4, y: 20, width: 40, height: 30), well: CGRect(x: 14, y: 22, width: 20, height: 20))
        for placement in [Look.Mascot.Placement.pinned, .glass] {
            var time = 0.0
            var roam = MascotRoam(Self.settings(placement, pin: CGPoint(x: 0.3, y: 0.5)), frame: Self.frame)
            roam.wait(true, at: time)
            roam.observe(early, at: time)
            run(&roam, time: &time, for: 2)
            XCTAssertTrue(roam.hidden, "\(placement): drawn before the transcript was read")
            roam.wait(false, at: time)
            roam.observe(early, at: time)
            time += Self.frame
            roam.advance(to: time)
            XCTAssertTrue(roam.hidden, "\(placement): drawn before the chat held still")
            let field = Self.field()
            roam.observe(field, at: time)
            XCTAssertTrue(roam.hidden, "\(placement): drawn in a geometry that had not held still")
            var first: CGRect?
            while roam.hidden, time < 10 {
                time += Self.frame
                roam.advance(to: time)
            }
            first = roam.picture
            run(&roam, time: &time, for: 2)
            let box = try XCTUnwrap(first, "\(placement): never placed")
            XCTAssertEqual(roam.picture, box, "\(placement): he moved after he was first drawn")
            XCTAssertEqual(roam.moves, 0, "\(placement): a glide began")
            let expected = placement == .glass
                ? Self.glass(field)
                : MascotPerch.pinned(CGPoint(x: 0.3, y: 0.5), in: field.pinFrame, keyboard: nil, size: Self.size,
                                     reach: Self.reach, clearance: 8)
            XCTAssertEqual(box, expected, "\(placement): first drawn somewhere other than where he is placed")
        }
    }

    /// While the transcript is still to be read, a placed Topo asks nothing of the clock, so the
    /// display link stops as a roaming one's does: the read, when it comes, asks again.
    func testAPlacedTopoWaitingOnTheReadAsksNothingOfTheClock() throws {
        for placement in [Look.Mascot.Placement.pinned, .glass] {
            var time = 0.0
            var roam = MascotRoam(Self.settings(placement), frame: Self.frame)
            roam.wait(true, at: time)
            roam.observe(Self.field(), at: time)
            for _ in 0..<3 {
                time += Self.frame
                roam.advance(to: time)
            }
            XCTAssertFalse(roam.needsTime, "\(placement): the clock kept running with the transcript unread")
            XCTAssertTrue(roam.hidden)
            roam.wait(false, at: time)
            XCTAssertTrue(roam.needsTime, "\(placement): the read asked nothing of the clock")
            run(&roam, time: &time)
            XCTAssertFalse(roam.hidden, "\(placement): not placed after the read")
            XCTAssertFalse(roam.needsTime)
        }
    }

    // MARK: Pinned

    /// Pinned, his box's centre is the pin — a fraction across and down the transcript's frame
    /// carried to the pane's foot — over an empty chat and a full one alike: the words are not
    /// obstacles, and nothing is over him, since a person put him there. He faces the half his
    /// centre is in.
    func testPinnedHisCentreIsThePinWhateverTheWords() throws {
        let within = Self.field().pinFrame
        XCTAssertEqual(within, CGRect(x: 0, y: 0, width: 402, height: 716), "the frame a pin is a fraction of")
        for full in [false, true] {
            for pin in [CGPoint(x: 0.3, y: 0.4), CGPoint(x: 0.7, y: 0.25), CGPoint(x: 0.5, y: 0.6)] {
                var time = 0.0
                let roam = settled(Self.settings(.pinned, pin: pin), [Self.field(full: full)], time: &time)
                let box = try XCTUnwrap(roam.picture)
                XCTAssertEqual(box.midX, within.minX + pin.x * within.width, accuracy: 0.001, "\(pin), full \(full)")
                XCTAssertEqual(box.midY, within.minY + pin.y * within.height, accuracy: 0.001, "\(pin), full \(full)")
                XCTAssertEqual(roam.roost.name, "pinned")
                XCTAssertFalse(roam.covered, "words counted over a pinned Topo")
                XCTAssertEqual(roam.moves, 0, "the first placement glided")
                XCTAssertEqual(roam.facing, pin.x > 0.5 ? .right : .left, "\(pin)")
            }
        }
    }

    /// A pin at the frame's corners, or one outside `0...1` handed straight to the roam, keeps his
    /// whole reach inside the frame: the screen's edge holds him wherever the pin is.
    func testAPinAtOrPastTheEdgeKeepsHisReachInsideTheFrame() throws {
        let within = Self.field().pinFrame
        let pins = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0),
                    CGPoint(x: 5, y: -3), CGPoint(x: -1, y: 9), CGPoint(x: CGFloat.nan, y: CGFloat.infinity)]
        for pin in pins {
            var time = 0.0
            let roam = settled(Self.settings(.pinned, pin: pin), [Self.field()], time: &time)
            let box = try XCTUnwrap(roam.picture, "\(pin)")
            XCTAssertTrue(within.insetBy(dx: -0.001, dy: -0.001).contains(Self.reach.around(box)),
                          "\(pin): his reach \(Self.reach.around(box)) is outside \(within)")
            XCTAssertTrue(box.minX.isFinite && box.minY.isFinite, "\(pin)")
        }
    }

    /// The keyboard coming up over a pinned Topo lifts him clear of it in a hurried swim, keeping
    /// his clearance or his reach from its top edge; the pin he goes back to is the keyboard-down
    /// frame's and is never rewritten; the keyboard going sends him back to it in another, to the
    /// very frame he stood in.
    func testTheKeyboardLiftsAPinnedTopoAndHeGoesBackToThePin() throws {
        let pin = CGPoint(x: 0.8, y: 0.85)
        var time = 0.0
        var roam = settled(Self.settings(.pinned, pin: pin), [Self.field()], time: &time)
        let home = try XCTUnwrap(roam.picture)
        let resting = try XCTUnwrap(roam.resting)

        let up = Self.field(keyboard: true)
        roam.observe(up, at: time)
        let lift = try XCTUnwrap(roam.move, "the keyboard came up over him and he did not go")
        XCTAssertEqual(lift.pace, Double(Look.Mascot().hurry), "not in a hurry")
        XCTAssertEqual(roam.moves, 1)
        run(&roam, time: &time)
        let lifted = try XCTUnwrap(roam.picture)
        let keyboard = try XCTUnwrap(up.keyboard)
        XCTAssertLessThanOrEqual(lifted.maxY + max(8, Self.reach.bottom), keyboard.minY + 0.001, "still over the keyboard")
        XCTAssertEqual(lifted.midX, home.midX, accuracy: 0.001, "the lift moved him across")
        XCTAssertEqual(roam.settings.pin, pin, "the keyboard rewrote the pin")
        XCTAssertEqual(roam.resting, resting, "the keyboard moved the frame the pin is read in")

        roam.observe(Self.field(), at: time)
        let back = try XCTUnwrap(roam.move, "the keyboard went and he stayed lifted")
        XCTAssertEqual(back.pace, Double(Look.Mascot().hurry), "not in a hurry")
        run(&roam, time: &time)
        XCTAssertEqual(roam.picture, home, "not back at the pin")
        XCTAssertEqual(roam.settings.pin, pin)
    }

    /// Once he stands at a pin, a geometry that moves the frame under him and is not the keyboard
    /// — the offer card coming, the screen turning — moves him with it at once, and a new size or
    /// clearance places him at once too: only a drag, the policy or the pin, and the keyboard glide.
    func testAtAPinOnlyTheKeyboardOrANewPlaceGlides() throws {
        var time = 0.0
        let pin = CGPoint(x: 0.4, y: 0.6)
        var roam = settled(Self.settings(.pinned, pin: pin), [Self.field()], time: &time)
        var taller = Self.field()
        taller.visible = CGRect(x: 0, y: 60, width: 402, height: 526)
        roam.observe(taller, at: time)
        XCTAssertNil(roam.move, "a geometry that is not the keyboard began a glide")
        XCTAssertEqual(roam.picture, MascotPerch.pinned(pin, in: taller.pinFrame, keyboard: nil, size: Self.size,
                                                        reach: Self.reach, clearance: 8))
        var larger = Self.settings(.pinned, pin: pin)
        larger.size = MascotSprite.size(scale: 2)
        larger.reach = MascotSprite.reach(scale: 2)
        roam.use(larger)
        XCTAssertNil(roam.move, "a new size began a glide")
        XCTAssertEqual(roam.moves, 0)
    }

    // MARK: Between policies

    /// A change of policy is one hurried swim from where he is to where the new one puts him, as
    /// a roost change is: roaming to the glass, the glass to a pin, and the pin back to
    /// roaming, which decides a roost from where he stands — the nearest gap to him.
    func testAChangeOfPolicyIsAHurriedSwim() throws {
        var time = 0.0
        let field = Self.field()
        var roam = settled(Self.settings(.roam), [field], time: &time)
        XCTAssertEqual(roam.roost.name, "gap")
        for (placement, name) in [(Look.Mascot.Placement.glass, "glass"), (.pinned, "pinned")] {
            let from = try XCTUnwrap(roam.position)
            let moves = roam.moves
            roam.use(Self.settings(placement, pin: CGPoint(x: 0.2, y: 0.3)))
            let glide = try XCTUnwrap(roam.move, "\(name): placed rather than glided")
            XCTAssertEqual(glide.from, from, name)
            XCTAssertEqual(glide.pace, Double(Look.Mascot().hurry), name)
            XCTAssertEqual(roam.moves, moves + 1, name)
            XCTAssertEqual(roam.roost.name, name)
            run(&roam, time: &time)
            XCTAssertEqual(roam.position, glide.to, name)
        }
        // Pinned among the words, roaming takes him from where he stands to the nearest gap to him,
        // in the margin the words leave on the right.
        var full = Self.field()
        full.obstacles = stride(from: 12.0, to: 580, by: 44).map { CGRect(x: 16, y: $0, width: 234, height: 32) }
        roam.observe(full, at: time)
        let pinned = try XCTUnwrap(roam.position)
        roam.use(Self.settings(.roam))
        // The roam's own decision from where he stands: a word over him sends him to its far side,
        // so the gap is the roam's, and it is a gap, reached by a glide from the pin.
        let gap = try XCTUnwrap(roam.roost.frame, "from a pin, roaming put him nowhere")
        XCTAssertEqual(roam.roost.name, "gap")
        XCTAssertTrue(MascotRoost.holds(full, frame: gap, clearance: 8, reach: Self.reach), "\(gap) is not a gap")
        let glide = try XCTUnwrap(roam.move, "from a pin to roaming, placed rather than glided")
        XCTAssertEqual(glide.from, pinned)
        run(&roam, time: &time)
        XCTAssertEqual(roam.picture, gap)
    }

    /// A new pin is the same: a glide to it. Under Reduce Motion, a change of policy places him at
    /// once.
    func testANewPinIsAGlideAndReduceMotionPlacesHimAtOnce() throws {
        var time = 0.0
        var roam = settled(Self.settings(.pinned, pin: CGPoint(x: 0.2, y: 0.2)), [Self.field()], time: &time)
        roam.use(Self.settings(.pinned, pin: CGPoint(x: 0.8, y: 0.6)))
        XCTAssertNotNil(roam.move)
        run(&roam, time: &time)

        var still = settled(Self.settings(.roam, reduceMotion: true), [Self.field()], time: &time)
        still.use(Self.settings(.glass, reduceMotion: true))
        XCTAssertNil(still.move)
        XCTAssertEqual(still.picture, Self.glass(Self.field()))
    }

    /// A look that moves only the perch moves a Topo on the glass, with no other geometry
    /// changing: on the resting pane a glide to the new inset from the pane's leading edge, on
    /// the pane's top edge still. One roaming or pinned stands where he stood, the perch being
    /// no part of his place.
    func testANewPerchInsetMovesATopoOnTheGlassAndNoOther() throws {
        var time = 0.0
        let field = Self.field()
        var roam = settled(Self.settings(.glass), [field], time: &time)
        let before = try XCTUnwrap(roam.picture)
        XCTAssertEqual(before, Self.glass(field))

        var moved = Self.settings(.glass)
        moved.perch = 120
        XCTAssertFalse(moved.samePlace(as: Self.settings(.glass)), "a new perch is the same place on the glass")
        roam.use(moved)
        XCTAssertNotNil(roam.move, "a new perch left him at the old one")
        run(&roam, time: &time)
        let after = try XCTUnwrap(roam.picture)
        XCTAssertEqual(after, MascotPerch.glass(field, size: Self.size, inset: 120, reach: Self.reach))
        XCTAssertEqual(after.midX, try XCTUnwrap(field.pane).minX + 120, accuracy: 0.001)
        XCTAssertEqual(after.minY, before.minY, "the perch moved him off the pane's top edge")
        XCTAssertEqual(roam.roost.name, "glass")

        for placement in [Look.Mascot.Placement.roam, .pinned] {
            var other = Self.settings(placement)
            other.perch = 120
            XCTAssertTrue(other.samePlace(as: Self.settings(placement)), "\(placement): the perch is part of a place off the glass")
            var standing = settled(Self.settings(placement), [field], time: &time)
            let stood = standing.picture
            standing.use(other)
            XCTAssertNil(standing.move, "\(placement): a new perch moved a Topo who is not on the glass")
            XCTAssertEqual(standing.picture, stood)
        }
    }

    /// The same change with a keyboard in the field: on the short pane he is put at the new
    /// inset at once and glides nowhere, a glide there crossing the well.
    func testANewPerchInsetOverAKeyboardPutsHimThereAtOnce() throws {
        var time = 0.0
        let field = Self.field(keyboard: true)
        var roam = settled(Self.settings(.glass), [field], time: &time)
        let before = try XCTUnwrap(roam.picture)
        XCTAssertEqual(before, MascotPerch.glass(field, size: Self.size, inset: Self.settings(.glass).perch, reach: Self.reach))
        let moves = roam.moves

        var moved = Self.settings(.glass)
        moved.perch = 120
        roam.use(moved)
        XCTAssertNil(roam.move, "a new perch over a keyboard is a glide across the well")
        XCTAssertEqual(roam.moves, moves, "a placement counted as a glide")
        let after = try XCTUnwrap(roam.picture)
        XCTAssertEqual(after, MascotPerch.glass(field, size: Self.size, inset: 120, reach: Self.reach))
        XCTAssertNotEqual(after, before, "a new perch over a keyboard left him at the old one")
        XCTAssertEqual(after.minY, before.minY, "the perch moved him off the pane's top edge")
        XCTAssertEqual(roam.roost.name, "glass")
    }

    // MARK: A drag

    /// A drag: picked up on his box, never on the well, carried at his size wherever the finger
    /// takes him with nothing decided on the way — a geometry arriving mid-drag moves nothing — and
    /// let go, which pins him there: the pin is where his centre is in the keyboard-down frame, the
    /// policy is `pinned` from that moment, and the clock moves him nowhere after it.
    func testADragPinsHimWhereItLetsGo() throws {
        var time = 0.0
        var roam = settled(Self.settings(.roam), [Self.field()], time: &time)
        let start = try XCTUnwrap(roam.picture)
        XCTAssertTrue(roam.grabbable(at: CGPoint(x: start.midX, y: start.midY)))
        XCTAssertFalse(roam.grabbable(at: CGPoint(x: start.maxX + 5, y: start.midY)), "off his box")
        XCTAssertTrue(roam.grab())
        XCTAssertEqual(roam.drags, 1)
        roam.drag(to: CGPoint(x: 60, y: 200))
        XCTAssertEqual(roam.picture?.origin, CGPoint(x: 60, y: 200))
        roam.observe(Self.field(full: true), at: time)
        run(&roam, time: &time, for: 2)
        XCTAssertEqual(roam.picture?.origin, CGPoint(x: 60, y: 200), "a geometry moved him in the finger")
        XCTAssertEqual(roam.facing, .left, "he did not turn crossing the middle")
        let pin = try XCTUnwrap(roam.drop())
        let within = Self.field().pinFrame
        XCTAssertEqual(pin.x, (60 + Self.size.width / 2) / within.width, accuracy: 1e-9)
        XCTAssertEqual(pin.y, (200 + Self.size.height / 2) / within.height, accuracy: 1e-9)
        XCTAssertEqual(roam.settings.placement, .pinned)
        XCTAssertEqual(roam.settings.pin, pin)
        XCTAssertFalse(roam.dragging)
        run(&roam, time: &time)
        XCTAssertEqual(roam.picture?.origin, CGPoint(x: 60, y: 200), "the pin did not hold him where he was let go")
        // The look catching up with the same pin moves nothing.
        roam.use(Self.settings(.pinned, pin: pin))
        XCTAssertNil(roam.move)
        XCTAssertEqual(roam.picture?.origin, CGPoint(x: 60, y: 200))
    }

    /// A finger carrying him off the screen's edge takes him only as far as his reach stays inside
    /// the frame, and that is where he is pinned.
    func testADragPastTheEdgeStopsAtIt() throws {
        var time = 0.0
        var roam = settled(Self.settings(.roam), [Self.field()], time: &time)
        XCTAssertTrue(roam.grab())
        roam.drag(to: CGPoint(x: 900, y: -400))
        let box = try XCTUnwrap(roam.picture)
        let within = Self.field().pinFrame
        XCTAssertTrue(within.insetBy(dx: -0.001, dy: -0.001).contains(Self.reach.around(box)), "\(box)")
        let pin = try XCTUnwrap(roam.drop())
        XCTAssertTrue((0...1).contains(pin.x) && (0...1).contains(pin.y), "\(pin)")
    }

    // MARK: The way back to the newest turn

    /// The way back as `Composer` draws it over `pane`: `size` across, flush with the pane's
    /// trailing end, its foot `gap` over the pane's top edge.
    static func jump(over pane: CGRect, _ jump: Look.Composer.Jump = Look.Composer.Jump()) -> CGRect {
        CGRect(x: pane.maxX - jump.size, y: pane.minY - jump.gap - jump.size, width: jump.size, height: jump.size)
    }

    /// On the glass he stands over the pane's leading end and the way back is over its trailing
    /// one, so no pose of his reaches it: at rest and as a row over the keyboard, on this phone and
    /// on one 320 points wide, at the look's own size for him.
    func testOnTheGlassHisReachIsClearOfTheWayBack() throws {
        let narrow = CGRect(x: 0, y: 0, width: 320, height: 250)
        let fields = [
            Self.field(), Self.field(keyboard: true),
            MascotField(visible: CGRect(x: 0, y: 0, width: 320, height: 470), pane: CGRect(x: 32, y: 500, width: 256, height: 80),
                        well: CGRect(x: 124, y: 504, width: 72, height: 72)),
            MascotField(visible: narrow, pane: CGRect(x: 11, y: 262, width: 298, height: 53),
                        well: CGRect(x: 14, y: 264, width: 48, height: 48), keyboard: CGRect(x: 0, y: 320, width: 320, height: 248)),
        ]
        let scale = Look.Mascot().scale
        let (size, reach) = (MascotSprite.size(scale: scale), MascotSprite.reach(scale: scale))
        for var field in fields {
            let pane = try XCTUnwrap(field.pane)
            field.jump = Self.jump(over: pane)
            let box = try XCTUnwrap(MascotPerch.glass(field, size: size, inset: Look.Composer().perchInset, reach: reach))
            XCTAssertFalse(MascotRoost.overlap(reach.around(box), field.jump!),
                           "over the pane \(pane) his reach \(reach.around(box)) is on the way back \(field.jump!)")
        }
    }

    /// Roaming, the way back appearing where he stands moves him off it on the geometry it arrives
    /// in: on no frame after is his reach over it, and he ends standing clear of it. It is off
    /// limits as the pane is, so it is never his place while it is drawn.
    func testTheWayBackAppearingWhereHeStandsPlacesHimOffIt() throws {
        var time = 0.0
        var roam = settled(Self.settings(.roam), [Self.field()], time: &time)
        let standing = try XCTUnwrap(roam.picture)
        var shown = Self.field()
        shown.jump = CGRect(x: standing.midX - 22, y: standing.midY - 22, width: 44, height: 44)
        let jump = try XCTUnwrap(shown.jump)
        roam.observe(shown, at: time)
        let until = time + 60
        repeat {
            if let picture = roam.picture {
                XCTAssertFalse(MascotRoost.overlap(Self.reach.around(picture), jump),
                               "at \(time) his reach \(Self.reach.around(picture)) is on the way back \(jump)")
            }
            time += Self.frame
            roam.advance(to: time)
        } while roam.needsTime && time < until
        let clear = try XCTUnwrap(roam.picture, "nowhere once the way back is drawn")
        XCTAssertNotEqual(clear, standing)
        XCTAssertTrue(shown.offLimits.contains(jump))
    }

    /// Pinned over the way back, a press on it is the transcript's: he is not picked up by it,
    /// and is by his box off it.
    func testOverTheWayBackThePressIsItsOwn() throws {
        var field = Self.field()
        let jump = Self.jump(over: Self.pane)
        field.jump = jump
        let within = field.pinFrame
        let pin = CGPoint(x: jump.midX / within.width, y: jump.midY / within.height)
        var time = 0.0
        let roam = settled(Self.settings(.pinned, pin: pin), [field], time: &time)
        let box = try XCTUnwrap(roam.picture)
        XCTAssertTrue(MascotRoost.overlap(box, jump), "not over the way back: \(box)")
        XCTAssertFalse(roam.grabbable(at: CGPoint(x: jump.midX, y: jump.midY)), "the way back's middle")
        let off = CGPoint(x: box.minX + 2, y: box.minY + 2)
        XCTAssertFalse(jump.contains(off))
        XCTAssertTrue(roam.grabbable(at: off), "his box off the way back")
    }

    /// Pinned over the well, he can be picked up by his box and not by the well: a press on the
    /// well is the microphone's whatever is drawn over it. He is drawn over the well, and not
    /// covered by it.
    func testOverTheWellThePressIsTheMicrophones() throws {
        let field = Self.field()
        let within = field.pinFrame
        let pin = CGPoint(x: Self.well.midX / within.width, y: Self.well.midY / within.height)
        var time = 0.0
        let roam = settled(Self.settings(.pinned, pin: pin), [field], time: &time)
        let box = try XCTUnwrap(roam.picture)
        XCTAssertTrue(MascotRoost.overlap(box, Self.well), "not over the well: \(box)")
        XCTAssertFalse(roam.grabbable(at: CGPoint(x: Self.well.midX, y: Self.well.midY)), "the well's middle")
        XCTAssertFalse(roam.grabbable(at: CGPoint(x: Self.well.maxX - 1, y: Self.well.minY + 1)), "the well's corner")
        XCTAssertTrue(roam.grabbable(at: CGPoint(x: box.minX + 2, y: box.minY + 2)), "his box off the well")
        XCTAssertFalse(roam.covered)
    }

    /// A drop with the keyboard up pins him where he was let go, read in the frame with the
    /// keyboard down, and lifts him clear of the keyboard; the keyboard going sends him to the pin,
    /// which is where the finger let him go, and the pin is unchanged.
    func testADropWithTheKeyboardUpPinsInTheRestingFrame() throws {
        var time = 0.0
        var roam = settled(Self.settings(.roam), [Self.field()], time: &time)
        let up = Self.field(keyboard: true)
        roam.observe(up, at: time)
        run(&roam, time: &time)
        XCTAssertTrue(roam.grab())
        // Down over where the keyboard is: the resting frame lets him go there.
        roam.drag(to: CGPoint(x: 150, y: 500))
        let pin = try XCTUnwrap(roam.drop())
        let within = Self.field().pinFrame
        XCTAssertEqual(pin.y, (500 + Self.size.height / 2) / within.height, accuracy: 1e-9, "not read in the resting frame")
        run(&roam, time: &time)
        let lifted = try XCTUnwrap(roam.picture)
        let keyboard = try XCTUnwrap(up.keyboard)
        XCTAssertLessThanOrEqual(lifted.maxY, keyboard.minY, "left over the keyboard")
        XCTAssertEqual(roam.settings.pin, pin)
        roam.observe(Self.field(), at: time)
        run(&roam, time: &time)
        XCTAssertEqual(roam.picture?.origin.y ?? 0, 500, accuracy: 0.001, "not back where the finger let him go")
        XCTAssertEqual(roam.settings.pin, pin)
    }

    /// A press cancelled rather than let go pins nothing: the policy and the pin are as they
    /// were, and he goes back to his place with a glide.
    func testACancelledDragPinsNothing() throws {
        var time = 0.0
        let pin = CGPoint(x: 0.3, y: 0.4)
        var roam = settled(Self.settings(.pinned, pin: pin), [Self.field()], time: &time)
        let home = try XCTUnwrap(roam.picture)
        XCTAssertTrue(roam.grab())
        roam.drag(to: CGPoint(x: 250, y: 100))
        roam.cancelDrag()
        XCTAssertFalse(roam.dragging)
        XCTAssertEqual(roam.settings.placement, .pinned)
        XCTAssertEqual(roam.settings.pin, pin)
        XCTAssertNotNil(roam.move, "he jumped back rather than gliding")
        run(&roam, time: &time)
        XCTAssertEqual(roam.picture, home)

        var roaming = settled(Self.settings(.roam), [Self.field()], time: &time)
        XCTAssertTrue(roaming.grab())
        roaming.drag(to: CGPoint(x: 60, y: 200))
        roaming.cancelDrag()
        XCTAssertEqual(roaming.settings.placement, .roam, "a cancelled drag pinned him")
        run(&roaming, time: &time)
        XCTAssertEqual(roaming.roost.name, "gap")
    }

    /// A still press on him — picked up and let go where it took him — pins nothing: a pin kept at
    /// the frame's corner, where the edge holds him short of it, is not rewritten to the fraction
    /// he was held at, and a roaming Topo is still roaming.
    func testAStillPressPinsNothing() throws {
        var time = 0.0
        let corner = CGPoint(x: 1, y: 1)
        var roam = settled(Self.settings(.pinned, pin: corner), [Self.field()], time: &time)
        let home = try XCTUnwrap(roam.picture)
        XCTAssertTrue(roam.grab())
        roam.drag(to: home.origin)
        XCTAssertNil(roam.drop(), "a still press handed a pin on")
        XCTAssertEqual(roam.settings.pin, corner)
        XCTAssertEqual(roam.settings.placement, .pinned)
        XCTAssertFalse(roam.dragging)
        run(&roam, time: &time)
        XCTAssertEqual(roam.picture, home)

        var roaming = settled(Self.settings(.roam), [Self.field()], time: &time)
        let there = try XCTUnwrap(roaming.picture)
        XCTAssertTrue(roaming.grab())
        roaming.drag(to: there.origin)
        XCTAssertNil(roaming.drop())
        XCTAssertEqual(roaming.settings.placement, .roam)
    }

    /// Nothing is picked up where he is not drawn.
    func testNothingIsPickedUpWhereHeIsNotDrawn() {
        var roam = MascotRoam(Self.settings(.roam), frame: Self.frame)
        XCTAssertFalse(roam.grab())
        XCTAssertEqual(roam.drags, 0)
        XCTAssertNil(roam.drop())
    }

    // MARK: The canvas

    private let seen = MascotDriver.Conditions(active: true, onScreen: true, opacity: 1, covered: false,
                                               reduceMotion: false)

    /// The canvas drags him as the recognizer does, and hands the pin to whoever keeps it; a press
    /// starting on the well hands nothing. The recognizer lives on the window the canvas is in, and
    /// is handed only touches the canvas would pick him up by.
    func testTheCanvasHandsTheDragsPinOnAndNotTheWells() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.isHidden = false
        defer { window.isHidden = true }
        let canvas = MascotCanvas(frame: window.bounds)
        window.addSubview(canvas)
        XCTAssertTrue(window.gestureRecognizers?.contains(canvas.grab) ?? false, "the recognizer is not on the window")
        var pinned: [CGPoint] = []
        canvas.onPin = { pinned.append($0) }
        let field = Self.field()
        let within = field.pinFrame
        let overWell = CGPoint(x: Self.well.midX / within.width, y: Self.well.midY / within.height)
        canvas.apply(input: MascotState(model: "claude-sonnet-5").input, field: field,
                     settings: Self.settings(.pinned, pin: overWell), interval: Self.frame, conditions: seen)
        settle(canvas)
        XCTAssertTrue(canvas.showing)
        XCTAssertNil(canvas.drag(from: CGPoint(x: Self.well.midX, y: Self.well.midY), to: CGPoint(x: 100, y: 100)))
        XCTAssertEqual(pinned, [])
        XCTAssertEqual(canvas.roam?.drags, 0, "a press on the well began a drag")
        let box = canvas.spriteFrame
        let pin = try XCTUnwrap(canvas.drag(from: CGPoint(x: box.minX + 4, y: box.minY + 4), to: CGPoint(x: 104, y: 204)))
        XCTAssertEqual(pinned, [pin])
        XCTAssertEqual(canvas.spriteFrame.origin, CGPoint(x: 100, y: 200))
        // A press cancelled rather than let go hands nothing on.
        let now = canvas.spriteFrame
        XCTAssertTrue(canvas.cancelledDrag(from: CGPoint(x: now.minX + 4, y: now.minY + 4), to: CGPoint(x: 300, y: 50)))
        XCTAssertEqual(pinned, [pin], "a cancelled press handed a pin on")
        // With a sheet over the chat, nothing is picked up.
        var covered = seen
        covered.covered = true
        canvas.apply(input: MascotState(model: "claude-sonnet-5").input, field: field,
                     settings: Self.settings(.pinned, pin: pin), interval: Self.frame, conditions: covered)
        settle(canvas)
        let under = canvas.spriteFrame
        XCTAssertFalse(canvas.grabbable(at: CGPoint(x: under.midX, y: under.midY)), "picked up under a sheet")
        XCTAssertNil(canvas.drag(from: CGPoint(x: under.midX, y: under.midY), to: CGPoint(x: 10, y: 10)))
        XCTAssertEqual(pinned, [pin])
        canvas.removeFromSuperview()
        XCTAssertFalse(window.gestureRecognizers?.contains(canvas.grab) ?? false, "the recognizer outlived the canvas")
    }

    /// The clock run past the settle, a frame at a time.
    private func settle(_ canvas: MascotCanvas) {
        for _ in 0..<60 { canvas.step(Self.frame) }
    }

    /// On the glass the picture is drawn in the stage SwiftUI places from the pane: inside the
    /// trailing flank only, nothing of it over the well, and at the same place in the stage as the
    /// pane moves, so the stage carries him wherever it is drawn.
    func testOnTheGlassHeIsDrawnInTheStageThePaneCarries() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.isHidden = false
        defer { window.isHidden = true }
        let canvas = MascotCanvas(frame: window.bounds)
        window.addSubview(canvas)
        let port = MascotGlassPort()
        canvas.glass = port
        // As SwiftUI lays them out: the clip of what is above the pane, and the stage the picture's
        // size inside it.
        let flank = UIView()
        flank.clipsToBounds = true
        window.addSubview(flank)
        let stageView = UIView()
        flank.addSubview(stageView)
        port.view = stageView
        var inside: CGRect?
        for (label, field) in [("resting", Self.field()), ("keyboard up", Self.field(keyboard: true))] {
            let stage = try XCTUnwrap(MascotPerch.glassStage(field, size: Self.size, inset: Look.Composer().perchInset,
                                                             reach: Self.reach))
            let slot = try XCTUnwrap(MascotPerch.glassSlot(field))
            let clip = CGRect(x: slot.minX, y: stage.minY, width: slot.width, height: slot.maxY - stage.minY)
            flank.frame = clip
            stageView.frame = stage.offsetBy(dx: -clip.minX, dy: -clip.minY)
            canvas.apply(input: MascotState(model: "claude-sonnet-5").input, field: field,
                         settings: Self.settings(.glass), interval: Self.frame, conditions: seen)
            settle(canvas)
            XCTAssertTrue(canvas.onGlassStage, "\(label): not drawn in the glass's stage")
            let pane = try XCTUnwrap(field.pane)
            let shown = canvas.shownFrame
            XCTAssertFalse(shown.isEmpty, label)
            XCTAssertLessThanOrEqual(shown.maxY, pane.minY + 0.001, "\(label): drawn on the pane: \(shown)")
            XCTAssertGreaterThanOrEqual(shown.minX, field.visible.minX - 0.001, "\(label): drawn off the screen: \(shown)")
            XCTAssertEqual(canvas.drawnFrame, MascotSprite.drawn(around: try XCTUnwrap(Self.glass(field))),
                           "\(label): not drawn where he stands")
            let here = canvas.drawnFrame.offsetBy(dx: -stage.minX, dy: -stage.minY)
            XCTAssertEqual(here, CGRect(origin: .zero, size: stage.size), "\(label): he does not fill the stage")
            if let inside { XCTAssertEqual(here, inside, "\(label): he moved inside the stage, which is the pane's to move") }
            inside = here
        }
        // A glide off the glass is drawn over the chat again.
        canvas.apply(input: MascotState(model: "claude-sonnet-5").input, field: Self.field(keyboard: true),
                     settings: Self.settings(.pinned, pin: CGPoint(x: 0.2, y: 0.2)), interval: Self.frame, conditions: seen)
        XCTAssertFalse(canvas.onGlassStage, "gliding off the glass, still in its stage")
    }

    /// With no stage from SwiftUI, on the glass the picture is still drawn above the pane only:
    /// nothing of it on the pane, where the well and the field are.
    func testOnTheGlassNothingOfHimIsDrawnOnThePane() throws {
        let canvas = MascotCanvas(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        for field in [Self.field(), Self.field(keyboard: true)] {
            canvas.apply(input: MascotState(model: "claude-sonnet-5").input, field: field,
                         settings: Self.settings(.glass), interval: Self.frame, conditions: seen)
            settle(canvas)
            let pane = try XCTUnwrap(field.pane)
            let shown = canvas.shownFrame
            XCTAssertFalse(shown.isEmpty)
            XCTAssertLessThanOrEqual(shown.maxY, pane.minY + 0.001, "drawn on the pane: \(shown)")
            XCTAssertGreaterThan(canvas.drawnFrame.maxY, pane.minY, "the whole picture would reach the pane, so the clip is what is held")
        }
    }
}
