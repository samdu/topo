import CoreFoundation
import SwiftUI
import TopoCore
import XCTest

@testable import Topo

/// How much of a pane the pane is, read off the mapping rather than off a scroll. The chat hands
/// over two edges in one space and the look's rise; what comes back is what the composer draws
/// its surface at. It is a pure function precisely so the three cases are arithmetic here rather
/// than a scroll a simulator has to hold still at the right offset.
@MainActor
final class PanePresenceTests: XCTestCase {
    /// The pane's top edge, in the chat's space. The content's bottom edge is written relative
    /// to it in each test, which is the only relation the mapping has.
    private let paneTop: CGFloat = 700
    private let rise: CGFloat = 48

    /// The empty end of the transcript, and the resting end of a long one: the last turn stops
    /// above the pane because the bar insets the scroll view, so there is nothing under it to
    /// lens and no pane is drawn.
    func testContentThatEndsAboveThePaneIsNoPaneAtAll() {
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop - 200, paneTop: paneTop,
                                       rise: rise, open: false, keyboard: false), 0)
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop, paneTop: paneTop,
                                       rise: rise, open: false, keyboard: false), 0,
                       "content stopping exactly at the pane's edge is still nothing behind it")
    }

    /// Dragged far enough that the turns are behind the glass, the pane is a pane whole, and it
    /// stays one however much further the content runs.
    func testContentPastTheRiseIsThePaneWhole() {
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop + rise, paneTop: paneTop,
                                       rise: rise, open: false, keyboard: false), 1)
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop + rise * 20, paneTop: paneTop,
                                       rise: rise, open: false, keyboard: false), 1,
                       "the share is bounded, so a long transcript is not more than a pane")
    }

    /// The surface arrives as the content does: a share of the rise, not a step at the edge.
    func testContentHalfwayThroughTheRiseIsHalfAPane() {
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop + rise / 2, paneTop: paneTop,
                                       rise: rise, open: false, keyboard: false), 0.5, accuracy: 0.0001)
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop + rise / 4, paneTop: paneTop,
                                       rise: rise, open: false, keyboard: false), 0.25, accuracy: 0.0001)
    }

    /// The tinted pane is what says the microphone is open, so it does not depend on how much
    /// has been said: over an empty transcript it is the pane whole, like any other.
    func testAnOpenMicrophoneIsThePaneWholeWhateverIsBehindIt() {
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop - 400, paneTop: paneTop,
                                       rise: rise, open: true, keyboard: false), 1)
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop + rise / 2, paneTop: paneTop,
                                       rise: rise, open: true, keyboard: false), 1)
    }

    /// The pane goes short under the keyboard, and a pane that is not there cannot be seen to:
    /// with the keyboard up it is the pane whole wherever the content ends, over an empty
    /// Topo sitting on the glass is the pane whole over an empty transcript and at every other
    /// geometry: a Topo on invisible glass is a Topo floating.
    func testTopoOnTheGlassIsThePaneWholeWhateverIsBehindIt() {
        for bottom in [paneTop - 200, paneTop, paneTop + rise / 2, paneTop + rise * 3] {
            XCTAssertEqual(PanePresence.of(contentBottom: bottom, paneTop: paneTop, rise: rise, open: false,
                                           keyboard: false, holdsTopo: true), 1, "\(bottom)")
        }
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop - 200, paneTop: paneTop, rise: rise, open: false,
                                       keyboard: false, holdsTopo: false), 0, "without him, the geometry's answer")
    }

    /// transcript as much as a full one.
    func testTheKeyboardIsThePaneWholeWhateverTheGeometry() {
        for bottom in [paneTop - 400, paneTop, paneTop + rise / 4, paneTop + rise / 2, paneTop + rise * 20] {
            XCTAssertEqual(PanePresence.of(contentBottom: bottom, paneTop: paneTop, rise: rise,
                                           open: false, keyboard: true), 1, "\(bottom)")
            XCTAssertEqual(PanePresence.of(contentBottom: bottom, paneTop: paneTop, rise: 0,
                                           open: false, keyboard: true), 1, "\(bottom), no rise")
        }
    }

    /// An open microphone is still the pane whole with the keyboard up or down.
    func testAnOpenMicrophoneIsThePaneWholeWithTheKeyboardEitherWay() {
        for keyboard in [false, true] {
            XCTAssertEqual(PanePresence.of(contentBottom: paneTop - 400, paneTop: paneTop, rise: rise,
                                           open: true, keyboard: keyboard), 1, "\(keyboard)")
        }
    }

    /// The rise is a parameter of the mapping, so the look's value reaches what is drawn: one
    /// geometry, two rises, two answers. That the chat hands `PaneEdges`
    /// `look.composer.presenceRise` is by reading `ChatView`, not by this test.
    func testTheRiseChangesTheValueAtOneGeometry() {
        let geometry = paneTop + 24
        XCTAssertEqual(PanePresence.of(contentBottom: geometry, paneTop: paneTop,
                                       rise: 48, open: false, keyboard: false), 0.5, accuracy: 0.0001)
        XCTAssertEqual(PanePresence.of(contentBottom: geometry, paneTop: paneTop,
                                       rise: 96, open: false, keyboard: false), 0.25, accuracy: 0.0001)
    }

    /// A rise of nothing has no share to take, so it is the step the share cannot express rather
    /// than a division by zero. A look can be given one, so it is answered rather than assumed
    /// away.
    func testARiseOfNothingIsAStepAtThePanesEdge() {
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop, paneTop: paneTop,
                                       rise: 0, open: false, keyboard: false), 0)
        XCTAssertEqual(PanePresence.of(contentBottom: paneTop + 1, paneTop: paneTop,
                                       rise: 0, open: false, keyboard: false), 1)
    }

    /// The pane goes short on the keyboard's own safe area: the bottom inset past the screen's
    /// own is the keyboard on screen, the screen's own inset is not, and a launch that has not
    /// measured the screen's own inset yet, or a value that is not a number, is no keyboard.
    func testTheKeyboardIsTheBottomInsetPastTheScreensOwn() {
        XCTAssertFalse(KeyboardInset.isUp(bottom: 34, resting: 34), "the home indicator is not a keyboard")
        XCTAssertFalse(KeyboardInset.isUp(bottom: 0, resting: 0), "a phone with a home button")
        XCTAssertTrue(KeyboardInset.isUp(bottom: 336, resting: 34))
        XCTAssertTrue(KeyboardInset.isUp(bottom: 55, resting: 34), "a hardware keyboard's bar")
        XCTAssertFalse(KeyboardInset.isUp(bottom: 336, resting: nil), "nothing measured yet")
        XCTAssertFalse(KeyboardInset.isUp(bottom: .nan, resting: 34))
        XCTAssertFalse(KeyboardInset.isUp(bottom: 336, resting: .infinity))
    }
    // MARK: The way back to the newest turn

    /// A transcript 3000 points tall, 580 of it seen at once; at its end the bottom of what is
    /// seen is the content's, 3000.
    private func jump(_ seenBottom: CGFloat, content: CGFloat = 3000, screens: CGFloat = 1) -> Bool {
        JumpToLatest.shown(content: content, seenBottom: seenBottom, seen: 580, screens: screens)
    }

    /// Scrolled to the top of a long transcript, the way back is offered.
    func testFarAboveTheEndTheWayBackIsOffered() {
        XCTAssertTrue(jump(580), "at the top, 2420 points above the end")
        XCTAssertTrue(jump(2419), "a point more than a screen above the end")
    }

    /// At the end, pulled past it, and less than a screen above it, it is not.
    func testAtTheEndTheWayBackIsNotOffered() {
        XCTAssertFalse(jump(3000), "at the end")
        XCTAssertFalse(jump(3080), "pulled past the end")
        XCTAssertFalse(jump(2420), "exactly a screen above the end")
        XCTAssertFalse(jump(2680), "less than a screen above the end")
    }

    /// A transcript that fits what is seen has no end to be away from, however far it is pulled
    /// down from its top; nor does one a little taller, pulled down further than it is long.
    func testATranscriptThatFitsNeverOffersIt() {
        XCTAssertFalse(jump(580, content: 500, screens: 0.25), "resting")
        XCTAssertFalse(jump(280, content: 500, screens: 0.25), "pulled 300 points down from its top")
        XCTAssertFalse(jump(280, content: 600, screens: 0.25), "20 points taller than seen, pulled 300 down")
    }

    /// What the bar, the pane and the keyboard are over is not seen: a screen's 874 points with 116
    /// under the bar and 391 under the pane and the keyboard is 367 of the transcript, so the way back
    /// is offered that far above the end, and not at the end, whose turns stop above the pane.
    func testWhatThePaneAndTheKeyboardCoverIsNotSeen() {
        func shown(_ offset: CGFloat, bottom: CGFloat, screens: CGFloat = 1) -> Bool {
            JumpToLatest.shown(ScrollGeometry(contentOffset: CGPoint(x: 0, y: offset), contentSize: CGSize(width: 402, height: 2051),
                                              contentInsets: EdgeInsets(top: 116, leading: 0, bottom: bottom, trailing: 0),
                                              containerSize: CGSize(width: 402, height: 874)), screens: screens)
        }
        let over = 2051.0 + 391 - 874, rest = 2051.0 + 122 - 874
        XCTAssertFalse(shown(over, bottom: 391), "at the end, over the keyboard")
        XCTAssertFalse(shown(over - 366, bottom: 391), "less than what is seen above it")
        XCTAssertTrue(shown(over - 368, bottom: 391), "more than what is seen above it")
        XCTAssertTrue(shown(971, bottom: 391, screens: 0.25), "597 points above it, at a quarter")
        XCTAssertFalse(shown(rest, bottom: 122), "at the end, the keyboard down")
        XCTAssertFalse(shown(rest - 635, bottom: 122))
        XCTAssertTrue(shown(rest - 637, bottom: 122))
    }

    /// With Reduce Motion on, the way back neither fades nor scrolls in motion: both happen at once.
    func testUnderReduceMotionTheWayBackMovesAtOnce() {
        XCTAssertFalse(JumpToLatest.moves(reduceMotion: true))
        XCTAssertTrue(JumpToLatest.moves(reduceMotion: false))
    }

    /// The look's line moves it, and a number that is not one offers nothing.
    func testTheLooksScreensAreTheLineAndANonNumberOffersNothing() {
        XCTAssertTrue(jump(2680, screens: 0.5), "320 points above the end, over half a screen")
        XCTAssertFalse(jump(580, screens: 5), "2420 points above it, under five screens")
        XCTAssertFalse(JumpToLatest.shown(content: .nan, seenBottom: 580, seen: 580, screens: 1))
        XCTAssertFalse(JumpToLatest.shown(content: 3000, seenBottom: .infinity, seen: 580, screens: 1))
    }

    /// Where a reader is: at the end, or so far down the row on the line they read at.
    func testAReaderIsAtTheEndOrSoFarDownARow() {
        func place(_ frames: [String: ClosedRange<CGFloat>], below: CGFloat = 900) -> ReaderPlace? {
            .of(Dictionary(uniqueKeysWithValues: frames.map { (AnyHashable($0), CGRect(x: 0, y: $1.lowerBound, width: 300, height: $1.upperBound - $1.lowerBound)) }),
                seen: .init(size: CGSize(width: 300, height: 600), content: 5000, below: below))
        }
        XCTAssertEqual(place(["a": 0...600], below: 0), .end)
        XCTAssertEqual(place(["a": 0...600], below: 39), .end, "near it")
        XCTAssertEqual(place(["a": -100...100, "b": 110...310]), .row("b", down: .init(90, edges: [], height: 200)))
        XCTAssertEqual(place(["a": -1800...600]), .row("a", down: .init(2000, edges: [], height: 2400)), "one taller than the screen")
        XCTAssertEqual(place(["a": 100...196, "b": 208...300]), .row("a", down: .init(100, edges: [], height: 96)), "between two, the nearer, and the points under it")
        XCTAssertNil(place([:]))
    }

    /// The words on the line stay there when the row they are in has another height.
    func testARowIsScrolledToWhereItsWordsAreOnTheLine() throws {
        for (height, seen) in [(3700.0, 640.0), (200, 640), (900, 300), (640, 640), (639.5, 640)] {
            let anchor = try XCTUnwrap(ReaderPlace.anchor(down: .init(0.6 * height, edges: [], height: height), frame: CGRect(x: 0, y: 5000, width: 300, height: height), seen: seen))
            XCTAssertEqual(anchor * (seen - RowTop.height) + 0.6 * height, seen / 3, accuracy: 0.01)
        }
        XCTAssertNil(ReaderPlace.anchor(down: .init(100, edges: [], height: 200), frame: CGRect(x: 0, y: 100, width: 300, height: 200), seen: 600), "there already")
    }

    /// A picture keeps its height where the paragraph under it takes twice its own: what is a quarter of
    /// the way down the paragraph still is, and what is on the picture, between the two or off the row.
    func testAPlaceInARowIsInTheBlockItIsIn() {
        let was: [CGFloat] = [10, 310, 320, 420], now: [CGFloat] = [10, 310, 320, 520]
        for (y, then) in [(345.0, 370.0), (160, 160), (315, 315), (425, 525), (-7, -7), (436, 536), (430, 530), (0, 0), (320, 320)] as [(CGFloat, CGFloat)] {
            let down = ReaderPlace.Down(y, edges: was, height: 430)
            XCTAssertEqual(down.y(edges: was, height: 430), y, accuracy: 0.01, "\(y), laid out the same")
            XCTAssertEqual(down.y(edges: now, height: 530), then, accuracy: 0.01, "\(y)")
            // A picture that had not come, or a row whose blocks are not marked.
            for other in [[], [10, 420], [10, 310, 320, 420, 430, 520]] as [[CGFloat]] {
                XCTAssertEqual(down.y(edges: other, height: 530), y / 430 * 530, accuracy: 0.01, "\(y), cut into \(other.count)")
            }
        }
    }
}
