import SwiftUI
import TopoCore
import UIKit
import XCTest

@testable import Topo

/// Where a reader is after the transcript is laid out at another size: as a divider's drag, a fold, a
/// turn of the device and the keyboard do it, over rows of a line and rows taller than the screen.
@MainActor
final class ReaderPlaceTests: XCTestCase {
    @MainActor @Observable final class Pane {
        var size = CGSize(width: 500, height: 800)
        var inset: CGFloat = 100
        var landed: [Turn] = []
        var writing: Turn?
        var jumps = 0
        var draft: Draft?
        var answer: Turn?
        var work: [String: [WorkStep]] = [:]
        var liveWork: String?
        var cue: CodeBlockCue?
        var queued: [QueuedTurn] = []
        @ObservationIgnored let made = TranscriptView.MadeRows()
    }

    private struct Hosted: View {
        let pane: Pane
        let turns: [Turn]

        var body: some View {
            TranscriptView(turns: turns + pane.landed, writing: pane.writing, draft: pane.draft, queued: ([], pane.queued), answer: pane.answer, cue: pane.cue, work: pane.work, liveWork: pane.liveWork, jumps: pane.jumps, made: pane.made)
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: pane.inset) }
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 60) }
                .frame(width: pane.size.width, height: pane.size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
        }
    }

    private func reply(_ i: Int, _ text: String) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("phone"), sequence: Int64(i)), parents: [], role: .assistant, text: text,
             at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "n\(i)")
    }

    private var turns: [Turn] {
        (1...200).map { i in
            let words = "Turn \(i). " + String(repeating: "The bins go out on Tuesday, the plants on the stairs want water, and the post is by the door. ", count: 1 + i * 7 % 5)
            let text = i.isMultiple(of: 2) ? Array(repeating: words, count: 1 + i * 5 % 12).joined(separator: "\n\n") : "Question \(i), and a few more words to it"
            return Turn(ref: TurnRef(device: DeviceID("phone"), sequence: Int64(i)), parents: [], role: i.isMultiple(of: 2) ? .assistant : .person,
                        text: text, at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "n\(i)")
        }
    }

    private var window: UIWindow?

    private func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func scrollView(in window: UIWindow) throws -> UIScrollView {
        try XCTUnwrap(window.tallestScrollView)
    }

    /// Opens at the end, scrolls `up` from it as a finger does, changes the pane, and says where the
    /// words that were on the line are from it, to within half a line: nothing for a reader who was at the end and is.
    private func check(up: CGFloat, _ name: String, on pane: Pane = Pane(), endsAtTheEnd: Bool = false, redraws: ClosedRange<Int> = 0...0, _ change: (Pane) async throws -> Void) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: turns))
        window.isHidden = false
        self.window = window
        defer { window.isHidden = true }
        try await pause(600)
        if up > 0 {
            // SwiftUI hears of a finger from the scroll view's delegate.
            let scroll = try scrollView(in: window)
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            for _ in 0..<Int(up / 200) {
                scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 200), animated: false)
                try await pause(30)
            }
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            try await pause(300)
        }
        let made = pane.made, was = ReaderPlace.of(made.frames, edges: made.edges, seen: made.seen)
        try await change(pane)
        try await pause(1200)
        let at = "up \(Int(up)), \(name)"
        XCTAssertTrue(redraws.contains(made.redraws), "\(at): drawn again \(made.redraws) times")
        if endsAtTheEnd { return XCTAssertLessThan(abs(made.seen.below), ReaderPlace.near, "\(at): the end is not on the screen") }
        switch try XCTUnwrap(was, at) {
        case .end:
            XCTAssertEqual(up, 0, "\(at): the scroll up did not leave the end")
            XCTAssertLessThan(abs(made.seen.below), ReaderPlace.near, "\(at): the end is not on the screen")
        case .row(let id, let down):
            XCTAssertGreaterThan(up, 0, "\(at): it did not open at its end")
            let frame = try XCTUnwrap(made.frames[id], "\(at): the turn being read is not made; kept \(made.place), shows \(String(describing: ReaderPlace.of(made.frames, edges: made.edges, seen: made.seen))), \(made.phase)")
            XCTAssertEqual(frame.minY + down.y(edges: made.edges(id), height: frame.height), made.seen.size.height * ReaderPlace.line, accuracy: 10, at)
        }
    }

    private let places: [CGFloat] = [0, 800, 1400, 3000, 9000]

    func testADividersDragKeepsTheReadersPlace() async throws {
        for up in places {
            try await check(up: up, "a point wider") { $0.size.width = 501 }
            try await check(up: up, "narrower at once") { $0.size.width = 320 }
            try await check(up: up, "narrower and back, as the halves follow the line") { pane in
                for width in [440.0, 380, 320, 380, 440, 500] { pane.size.width = width; try await self.pause(150) }
            }
            try await check(up: up, "wider with every frame") { pane in
                for width in stride(from: 510.0, through: 680, by: 10) { pane.size.width = width; try await self.pause(30) }
            }
        }
    }

    /// The stack can stop making rows in one of these by itself, and is then drawn again.
    func testATurnOfTheDeviceKeepsTheReadersPlace() async throws {
        for up in places {
            try await check(up: up, "turned", redraws: 0...2) { pane in
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 500) }
            }
            try await check(up: up, "turned and back", redraws: 0...2) { pane in
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 500) }
                try await self.pause(900)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 500, height: 800) }
            }
        }
    }

    /// Room taken under the turns brings the end up with it, and leaves one further up where they are.
    func testRoomTakenUnderTheTurnsKeepsTheReadersPlace() async throws {
        try await check(up: 0, "the keyboard") { $0.inset = 400 }
        try await check(up: 0, "a shorter pane") { pane in
            for height in stride(from: 790.0, through: 500, by: -10) { pane.size.height = height; try await self.pause(30) }
        }
        for up in places.dropFirst() {
            try await check(up: up, "the keyboard and away") { pane in
                pane.inset = 400
                try await self.pause(500)
                pane.inset = 100
            }
        }
    }

    /// The line is another place once the pane is another height, so the place is taken again.
    func testANudgeOfTheDividerAfterTheKeyboardMovesNothing() async throws {
        for up in places.dropFirst() {
            let pane = Pane()
            var before: CGRect?, id: AnyHashable?
            try await check(up: up, "the keyboard, then a point wider", on: pane) { pane in
                pane.inset = 400
                try await self.pause(700)
                guard case .row(let row, _) = pane.made.place else { return XCTFail("up \(Int(up)): no turn is being read") }
                (id, before) = (row, pane.made.frames[row])
                pane.size.width = 501
                try await self.pause(900)
                XCTAssertEqual(try XCTUnwrap(pane.made.frames[row]).minY, try XCTUnwrap(before).minY, accuracy: 3, "up \(Int(up))")
                pane.inset = 100
            }
            XCTAssertNotNil(id)
        }
    }

    /// A turn that lands is followed by a reader at the end, and by one in the middle of a layout.
    func testATurnThatLandsIsTheEnd() async throws {
        try await check(up: 0, "a turn landed") { $0.landed = [self.reply(201, String(repeating: "A new reply. ", count: 80))] }
        try await check(up: 0, "a turn landed as the pane narrows") { pane in
            pane.size.width = 400
            try await self.pause(100)
            pane.landed = [self.reply(201, String(repeating: "A new reply. ", count: 80))]
        }
    }

    /// Back at the end by the way back, the row they were reading has no hold on the next layout. Once in
    /// a while the animated layout leaves room under the last row that no scroll takes back, and the chat is
    /// drawn again for it; more than one of these in a run is something else.
    func testTheWayBackThenALayoutIsStillTheEnd() async throws {
        var redraws = 0
        for up in places.dropFirst() {
            let pane = Pane()
            try await check(up: up, "then the way back", on: pane, endsAtTheEnd: true, redraws: 0...1) { pane in
                pane.jumps += 1
                try await self.pause(1200)
                pane.inset = 400
                try await self.pause(700)
                pane.size.width = 420
                try await self.pause(700)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 600) }
            }
            let last = try XCTUnwrap(pane.made.frames[AnyHashable(turns[199].ref)], "up \(Int(up)): the last turn is not made")
            XCTAssertEqual(last.maxY, pane.made.seen.size.height, accuracy: ReaderPlace.near, "up \(Int(up)): the last turn is not at the foot of the screen")
            redraws += pane.made.redraws
        }
        XCTAssertLessThan(redraws, 2, "drawn again more than once")
    }

    /// The keyboard has the words from the row and gives them back: a reader further up is left there,
    /// and one at the end is kept at it. A turn sent takes either to it.
    func testTheKeyboardLeavesAReaderFurtherUpAndASentTurnDoesNot() async throws {
        func draft(_ text: String, typing: Bool, sending: Bool = false) -> Draft {
            Draft(text: .constant(text), typing: .constant(typing), sending: sending, row: typing)
        }
        for up in places {
            try await check(up: up, "typed and left") { pane in
                pane.draft = draft("", typing: false)
                try await self.pause(300)
                (pane.inset, pane.draft) = (400, draft("", typing: true))
                try await self.pause(500)
                pane.draft = draft("bins", typing: true)
                try await self.pause(300)
                (pane.inset, pane.draft) = (100, draft("bins", typing: false))
                try await self.pause(500)
            }
        }
        try await check(up: 3000, "sent", endsAtTheEnd: true) { pane in
            pane.draft = draft("bins", typing: true)
            try await self.pause(300)
            pane.draft = draft("bins", typing: false, sending: true)
        }
    }

    /// The keyboard as it rises: its room taken in an animation, with the draft's own scroll to the
    /// end in the same pass. The end stays over it, and the device turned then still has the chat.
    func testTheEndIsOverARisingKeyboardAndAfterATurnWithItUp() async throws {
        func draft(typing: Bool) -> Draft { Draft(text: .constant(""), typing: .constant(typing), row: typing) }
        for turned in [false, true] {
            let pane = Pane()
            pane.draft = draft(typing: false)
            try await check(up: 0, turned ? "turned with the keyboard up" : "the keyboard rising", on: pane) { pane in
                pane.draft = draft(typing: true)
                withAnimation(.easeInOut(duration: 0.25)) { pane.inset = 400 }
                guard turned else { return }
                try await self.pause(1500)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 600) }
            }
        }
    }

    /// A chat that fits on the screen stays at the top of it, whatever is laid out again, and one that
    /// just does not is at one end or the other and never off it.
    func testAChatThatFitsStaysAtTheTop() async throws {
        func draft(_ text: String, typing: Bool) -> Draft { Draft(text: .constant(text), typing: .constant(typing), row: typing) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for spare in [nil, 40, 8, 0, -4, -12, -20] as [CGFloat?] {
            let pane = Pane()
            pane.size = CGSize(width: 393, height: 852)
            pane.draft = draft("", typing: false)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
            window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: PreviewTurns.links))
            window.isHidden = false
            defer { window.isHidden = true }
            func isInPlace(_ step: String) throws {
                let scroll = try scrollView(in: window), inset = scroll.adjustedContentInset
                let top = scroll.contentOffset.y + inset.top
                let room = scroll.contentSize.height + inset.top + inset.bottom - scroll.bounds.height
                XCTAssertGreaterThan(top, -1, "spare \(String(describing: spare)), \(step): pushed down")
                XCTAssertLessThan(top, max(room, 0) + 1, "spare \(String(describing: spare)), \(step): pushed up")
            }
            try await pause(600)
            try isInPlace("opened")
            if let spare {
                // The pane as tall as the chat and this much more.
                pane.size.height = try scrollView(in: window).contentSize.height + 160 + spare
                try await pause(1300)
                try isInPlace("as tall as the chat")
                for width in [394.0, 393, 394, 393] { pane.size.width = width; try await pause(250); try isInPlace("a point wider and back") }
                try await pause(1200)
                try isInPlace("settled")
            } else {
                // The keyboard's room is taken a moment before the glass becomes the row it is typed in.
                pane.inset = 400
                try await pause(5)
                pane.draft = draft("", typing: true)
                for tenth in 1...13 { try await pause(100); try isInPlace("the keyboard, \(tenth)") }
                for text in ["b", "bi", "bin", "bins"] {
                    pane.draft = draft(text, typing: true)
                    try await pause(250)
                    try isInPlace("typed \(text)")
                }
                // A turn too long for the screen is followed to its end.
                let draftWas = pane.draft
                pane.landed = [reply(900, String(repeating: "A new reply. ", count: 200))]
                try await pause(1500)
                XCTAssertLessThan(abs(pane.made.seen.below), ReaderPlace.near, "the long turn's end is not on the screen")
                (pane.landed, pane.draft) = ([], draftWas)
                try await pause(1500)
                try isInPlace("the long turn gone")
                pane.size.width = 380
                try await pause(50)
                pane.landed = [reply(900, String(repeating: "A new reply. ", count: 200))]
                try await pause(1500)
                XCTAssertLessThan(abs(pane.made.seen.below), ReaderPlace.near, "the long turn's end is not on the screen after one landed in a layout")
                pane.landed = []
                try await pause(1500)
                (pane.inset, pane.draft) = (100, draft("bins", typing: false))
                for tenth in 1...13 { try await pause(100); try isInPlace("left, \(tenth)") }
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 600) }
                try await pause(1500)
                try isInPlace("turned")
            }
            XCTAssertEqual(pane.made.redraws, 0)
        }
    }

    /// One that opens over words in the draft's row, left there or on their way, is at its top as well,
    /// whether its turns are there from the first or arrive under the words.
    func testAChatThatFitsOpensAtItsTopOverWords() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for sending in [false, true] {
            for late in [nil, 50, 600] as [Int?] {
                let pane = Pane()
                pane.size = CGSize(width: 393, height: 852)
                pane.draft = Draft(text: .constant("bins"), typing: .constant(false), sending: sending)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
                window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: late == nil ? PreviewTurns.links : []))
                window.isHidden = false
                defer { window.isHidden = true }
                if let late {
                    try await pause(late)
                    pane.landed = PreviewTurns.links
                }
                for wait in [600, 900] {
                    try await pause(wait)
                    let scroll = try scrollView(in: window), inset = scroll.adjustedContentInset
                    XCTAssertLessThan(scroll.contentSize.height + inset.top + inset.bottom, scroll.bounds.height, "it does not fit")
                    XCTAssertEqual(scroll.contentOffset.y + inset.top, 0, accuracy: 1, "sending \(sending), turns after \(String(describing: late)), \(wait)")
                }
            }
        }
    }

    /// The lazy stack at times makes no row after its width changes, and the scroll view says it is at
    /// its end: a new one takes its place, with the reader where they were.
    func testAChatThatDrawsNothingIsDrawnAgain() async throws {
        for up in places {
            let pane = Pane()
            try await check(up: up, "nothing drawn", on: pane, redraws: 1...1) { pane in
                let window = try XCTUnwrap(self.window), before = try self.scrollView(in: window)
                pane.size.width = 420
                try await self.pause(500)
                pane.made.drawn = [:]
                XCTAssertTrue(pane.made.isBlank)
                try await self.pause(900)
                XCTAssertFalse(try self.scrollView(in: window) === before, "up \(Int(up)): the scroll view is the same one")
                XCTAssertFalse(pane.made.isBlank, "up \(Int(up)): nothing is drawn")
            }
        }
    }

    /// A new scroll view opens at the end of what it draws, whatever the one before it held: the log
    /// arriving over an empty chat still being laid out, and a chat drawn again that had come to nothing.
    func testANewScrollViewOpensAtItsEndWhileALayoutSettles() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func check(_ name: String, turns: [Turn], words: String? = nil, _ change: (Pane) async throws -> Void) async throws {
            let pane = Pane()
            if let words { pane.draft = Draft(text: .constant(words), typing: .constant(false)) }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
            window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: turns))
            window.isHidden = false
            defer { window.isHidden = true }
            try await pause(600)
            try await change(pane)
            for wait in [400, 1500] {
                try await pause(wait)
                let scroll = try scrollView(in: window), inset = scroll.adjustedContentInset
                let below = scroll.contentSize.height + inset.bottom - scroll.bounds.maxY
                XCTAssertLessThan(abs(below), ReaderPlace.near, "\(name), \(wait): the end is not on the screen")
                // Words are after the last turn.
                if words != nil { continue }
                let last = try XCTUnwrap(pane.made.frames[AnyHashable(self.turns[199].ref)], "\(name), \(wait): the last turn is not made")
                XCTAssertEqual(last.maxY, pane.made.seen.size.height, accuracy: ReaderPlace.near, "\(name), \(wait)")
            }
        }
        for wait in [0, 5, 50, 150, 300, 600, 950] {
            try await check("the log \(wait) ms after a resize", turns: []) { pane in
                pane.size.width = 420
                if wait > 0 { try await self.pause(wait) }
                XCTAssertTrue(wait < 50 || pane.made.settle != nil, "\(wait): the layout had settled")
                pane.landed = self.turns
            }
            try await check("the log \(wait) ms after the keyboard", turns: []) { pane in
                pane.inset = 400
                if wait > 0 { try await self.pause(wait) }
                pane.landed = self.turns
            }
        }
        // Over words already in the row at the end, left there or being said.
        for wait in [50, 600] {
            try await check("the log \(wait) ms after the keyboard, over words", turns: [], words: "and the bins") { pane in
                pane.inset = 400
                try await self.pause(wait)
                pane.landed = self.turns
            }
        }
        try await check("opened over words", turns: turns, words: "and the bins") { XCTAssertEqual($0.made.redraws, 0) }
        try await check("drawn again", turns: turns) { pane in
            pane.size.width = 420
            try await self.pause(500)
            // As an empty chat says it is.
            for _ in 0..<40 where pane.made.redraws == 0 {
                pane.made.drawn = [:]
                pane.made.seen.content = 0
                try await self.pause(10)
            }
            XCTAssertEqual(pane.made.redraws, 1)
        }
    }

    /// A scroll view that never gets there is not drawn again for ever.
    func testAChatIsDrawnAgainTwiceAtMost() async throws {
        let pane = Pane()
        try await check(up: 0, "never drawn", on: pane, redraws: 2...2) { pane in
            pane.size.width = 420
            for _ in 0..<60 { pane.made.drawn = [:]; try await self.pause(20) }
        }
    }

    /// What is under or after the log's last turn while a turn runs is the end, and not a miss of it.
    func testALiveTurnTurnedAndBackIsNotDrawnAgain() async throws {
        let step = WorkStep(id: "a", kind: .thought(text: nil), at: 0)
        func live(_ name: String, endsAtTheEnd: Bool = true, _ set: (Pane) -> Void, grow: @escaping (Pane, Int) -> Void = { _, _ in }) async throws {
            let pane = Pane()
            set(pane)
            try await check(up: 0, name, on: pane, endsAtTheEnd: endsAtTheEnd, redraws: 0...0) { pane in
                for width in [420.0, 340, 420, 500] {
                    pane.size.width = width
                    for tick in 0..<10 { grow(pane, tick); try await self.pause(30) }
                }
                pane.size.width = 501
            }
            XCTAssertTrue(pane.made.isBack, name)
        }
        let asked = Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 201), parents: [], role: .person, text: "And the bins?",
                         at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "asked")
        try await live("work under the last turn", { ($0.landed, $0.work) = ([asked], ["asked": [step]]) })
        try await live("an answer under the row", { $0.answer = self.reply(202, String(repeating: "An answer. ", count: 60)) })
        var words = 10
        try await live("a reply growing", { $0.writing = self.reply(202, "A new") }, grow: { pane, _ in
            words += 6
            pane.writing = self.reply(202, String(repeating: "A new reply. ", count: words))
        })
    }

    /// Turned and back at the end, where one time in fifty nothing was drawn.
    func testAChatTurnedAndBackIsDrawn() async throws {
        for _ in 1...3 {
            let pane = Pane()
            try await check(up: 0, "turned and back", on: pane, redraws: 0...2) { pane in
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 500) }
                try await self.pause(900)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 500, height: 800) }
                try await self.pause(700)
            }
            print("[redraws] \(pane.made.redraws)")
            XCTAssertFalse(pane.made.isBlank)
            XCTAssertEqual(try XCTUnwrap(pane.made.frames[AnyHashable(turns[199].ref)]).maxY, pane.made.seen.size.height, accuracy: ReaderPlace.near)
        }
    }

    /// Opens one long turn among others, with more than a screen of them after it, and scrolls so that what is `y` down it is on the line.
    private func read(_ text: String, on pane: Pane, _ at: (TranscriptView.MadeRows, AnyHashable) throws -> CGFloat) async throws -> AnyHashable {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let turn = reply(199, text)
        window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: Array(turns.prefix(6)) + [turn] + Array(turns[10..<20])))
        window.isHidden = false
        self.window = window
        try await pause(600)
        let id = AnyHashable(turn.ref)
        try await scroll(-200, to: id, on: pane, at)
        return id
    }

    /// Scrolls as a finger does, by `step` until the row is made, and then to what is `y` down it.
    private func scroll(_ step: CGFloat, to id: AnyHashable, on pane: Pane, _ at: (TranscriptView.MadeRows, AnyHashable) throws -> CGFloat) async throws {
        let made = pane.made, scroll = try scrollView(in: XCTUnwrap(window))
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        for _ in 0..<60 where made.frames[id] == nil {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + step), animated: false)
            try await pause(30)
        }
        for _ in 0..<60 {
            let off = try XCTUnwrap(made.frames[id]).minY + at(made, id) - made.seen.size.height * ReaderPlace.line
            if abs(off) < 1 { break }
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + min(max(off, -200), 200)), animated: false)
            try await pause(30)
        }
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
        try await pause(300)
    }

    /// The paragraph being read is still on the line when the code over it keeps its height and the
    /// paragraphs take more: which one that is is asked of where they are drawn, and not of `ReaderPlace`.
    func testTheParagraphUnderABlockThatKeepsItsHeightIsStillOnTheLine() async throws {
        let code = "```\n" + (1...40).map { "line \($0)" }.joined(separator: "\n") + "\n```"
        let paragraphs = (1...12).map { "Paragraph \($0). " + String(repeating: "The bins go out on Tuesday, and the post is by the door. ", count: 4) }
        let pane = Pane()
        pane.size.width = 800
        defer { window?.isHidden = true }
        // The code, then the paragraphs: the sixth of them.
        func sixth(_ made: TranscriptView.MadeRows, _ id: AnyHashable) throws -> ClosedRange<CGFloat> {
            let blocks = try XCTUnwrap(made.drawn[id]).blocks.values.sorted { $0.lowerBound < $1.lowerBound }
            XCTAssertEqual(blocks.count, 13)
            return try XCTUnwrap(blocks.dropFirst(6).first)
        }
        func middle(_ made: TranscriptView.MadeRows, _ id: AnyHashable) throws -> CGFloat {
            let block = try sixth(made, id)
            return (block.lowerBound + block.upperBound) / 2
        }
        let id = try await read(([code] + paragraphs).joined(separator: "\n\n"), on: pane, middle)
        let made = pane.made, tall = try sixth(made, id)
        for (i, width) in [380.0, 800, 500, 380, 800, 380, 800, 380].enumerated() {
            if i == 5 || i == 7 {
                // Out of sight, past where the stack keeps the row, and back: down the chat, and up it.
                let away: CGFloat = i == 5 ? -200 : 200, scroll = try scrollView(in: XCTUnwrap(window))
                scroll.delegate?.scrollViewWillBeginDragging?(scroll)
                for _ in 0..<40 where made.drawn[id] != nil {
                    scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + away), animated: false)
                    try await pause(30)
                }
                scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
                XCTAssertNil(made.drawn[id], "the row is still made")
                try await pause(300)
                try await self.scroll(-away, to: id, on: pane, middle)
            }
            pane.size.width = width
            try await pause(1300)
            let block = try sixth(made, id), frame = try XCTUnwrap(made.frames[id], "\(width)")
            if width == 380 { XCTAssertGreaterThan(block.upperBound - block.lowerBound, 1.5 * (tall.upperBound - tall.lowerBound)) }
            XCTAssertEqual(frame.minY + (block.lowerBound + block.upperBound) / 2, made.seen.size.height * ReaderPlace.line, accuracy: 3, "\(width) wide")
        }
        XCTAssertEqual(made.redraws, 0)
    }

    /// A row as tall as the screen goes back to its place too.
    func testARowAsTallAsTheScreenKeepsTheReadersPlace() async throws {
        let text = (1...6).map { "Paragraph \($0). " + String(repeating: "The bins go out on Tuesday, and the post is by the door. ", count: 5) }.joined(separator: "\n\n")
        let pane = Pane()
        defer { window?.isHidden = true }
        let id = try await read(text, on: pane) { made, id in try XCTUnwrap(made.frames[id]).height * 0.8 }
        let made = pane.made
        pane.size.width = 420
        try await pause(1300)
        let height = try XCTUnwrap(made.frames[id]).height
        pane.size.width = 500
        try await pause(1300)
        guard case .row(id, let down) = made.place else { return XCTFail("\(made.place)") }
        // The insets are 160 of the pane.
        pane.size = CGSize(width: 420, height: height + 160)
        try await pause(1300)
        let frame = try XCTUnwrap(made.frames[id])
        XCTAssertEqual(frame.height, made.seen.size.height, accuracy: 0.5, "the row is not as tall as the screen")
        XCTAssertEqual(frame.minY + down.y(edges: made.edges(id), height: frame.height), made.seen.size.height * ReaderPlace.line, accuracy: 3)
        XCTAssertEqual(made.redraws, 0)
    }

    /// Words the microphone writes at the end keep a reader there with them, and leave one further up,
    /// or scrolling up, where they are until the words are sent.
    func testWordsBeingSaidMoveNobodyFurtherUpUntilTheyAreSent() async throws {
        func said(_ count: Int, sending: Bool = false) -> Draft {
            Draft(text: .constant(Array(repeating: "and the bins go out on Tuesday", count: count).joined(separator: " ")), typing: .constant(false), sending: sending)
        }
        for up in places {
            let pane = Pane()
            pane.draft = said(0)
            try await check(up: up, "words being said", on: pane) { pane in
                for count in 1...20 { pane.draft = said(count); try await self.pause(80) }
            }
        }
        let sent = Pane()
        sent.draft = said(0)
        try await check(up: 3000, "said and sent", on: sent, endsAtTheEnd: true) { pane in
            for count in 1...20 { pane.draft = said(count); try await self.pause(80) }
            try await self.pause(500)
            XCTAssertNotEqual(pane.made.place, .end)
            XCTAssertGreaterThan(pane.made.seen.below, 2000, "the words took them to the end")
            pane.draft = said(20, sending: true)
        }
        let pane = Pane()
        pane.draft = said(0)
        try await check(up: 0, "a scroll up through them", on: pane, endsAtTheEnd: true) { pane in
            pane.draft = said(1)
            try await self.pause(1000)
            let scroll = try self.scrollView(in: try XCTUnwrap(self.window)), from = scroll.contentOffset.y
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            // Up and back to just off the end: SwiftUI undoes a small jump from where it last scrolled.
            for off in [60, 120, 60, 20] as [CGFloat] {
                scroll.setContentOffset(CGPoint(x: 0, y: from - off), animated: false)
                try await self.pause(30)
            }
            XCTAssertEqual(pane.made.place, .end)
            // The same line of them, so that the end is where it was.
            let words = pane.draft?.text ?? ""
            for more in [" a", " a b"] {
                pane.draft = Draft(text: .constant(words + more), typing: .constant(false))
                try await self.pause(500)
                XCTAssertEqual(scroll.contentOffset.y, from - 20, accuracy: 2, "pulled back under the finger")
            }
            scroll.setContentOffset(CGPoint(x: 0, y: from - 200), animated: false)
            try await self.pause(30)
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            for count in 2...10 { pane.draft = said(count); try await self.pause(80) }
            XCTAssertEqual(scroll.contentOffset.y, from - 200, accuracy: 10, "pulled back after it")
            // Back at the end, they are followed again.
            pane.jumps += 1
            try await self.pause(1000)
            for count in 11...30 { pane.draft = said(count); try await self.pause(80) }
        }
    }

    /// Words said under a finger that rests on the transcript and has not moved it: nothing scrolls while
    /// it is there, and the reader is still at the end, where they are put when it lifts.
    func testWordsSaidUnderAFingerAtRestAreCaughtUpWithWhenItLifts() async throws {
        func said(_ count: Int) -> Draft {
            Draft(text: .constant(Array(repeating: "and the bins go out on Tuesday", count: count).joined(separator: " ")), typing: .constant(false))
        }
        let pane = Pane()
        pane.draft = said(0)
        try await check(up: 0, "words under a finger", on: pane, endsAtTheEnd: true) { pane in
            pane.draft = said(1)
            try await self.pause(1000)
            let made = pane.made, scroll = try self.scrollView(in: try XCTUnwrap(self.window)), from = scroll.contentOffset.y
            // Up and back to the end: until the reader scrolls, SwiftUI can hold the last scroll to the end
            // through one more line, whatever asks for it.
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            for off in [60, 120, 60, 0] as [CGFloat] {
                scroll.setContentOffset(CGPoint(x: 0, y: from - off), animated: false)
                try await self.pause(30)
            }
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            try await self.pause(300)
            XCTAssertEqual(made.place, .end)
            XCTAssertEqual(scroll.contentOffset.y, from, accuracy: 1)
            // The phase a touch gives before it scrolls, which nothing but a touch does.
            made.phase = .tracking
            for count in 2...12 { pane.draft = said(count); try await self.pause(80) }
            XCTAssertEqual(scroll.contentOffset.y, from, accuracy: 1, "scrolled under the finger")
            XCTAssertGreaterThan(made.seen.below, ReaderPlace.near)
            XCTAssertEqual(made.place, .end, "the words took the reader from the end")
            XCTAssertTrue(made.stopped())
            XCTAssertEqual(made.place, .end)
            made.phase = .idle
            for count in 13...20 { pane.draft = said(count); try await self.pause(80) }
        }
        let made = pane.made, was = made.seen
        made.phase = .decelerating
        (made.seen.content, made.seen.below) = (was.content + 500, was.below + 500)
        made.moved(from: was)
        XCTAssertEqual(made.place, .end, "words that came as the scroll ran on took them from the end")
        XCTAssertTrue(made.stopped(), "not caught up with after the scroll")
        made.seen = was
        made.seen.below += 500
        made.moved(from: was)
        XCTAssertNotEqual(made.place, .end)
        XCTAssertFalse(made.stopped(), "a scroll leaves them where it stops")
    }

    /// What grows at the end as a reply is written: the reply, in the log's rows or under words the log
    /// does not have yet, and the work before it.
    private var growing: [(name: String, start: (Pane) -> Void, grow: (Pane, Int) -> Void, land: (Pane, Int) -> Void)] {
        func asked(_ text: String) -> Turn {
            Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 201), parents: [], role: .person, text: text,
                 at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "asked")
        }
        func words(_ count: Int) -> String {
            (0...count / 8).map { String(repeating: "A new reply. ", count: $0 == count / 8 ? count % 8 * 5 + 1 : 40) }.joined(separator: "\n\n")
        }
        return [
            ("a reply", { $0.writing = self.reply(900, "A new") }, { $0.writing = self.reply(900, words($1)) },
             { ($0.landed, $0.writing) = ([self.reply(202, words($1))], nil) }),
            ("a reply under words not in the log", {
                $0.draft = Draft(text: .constant("bins"), typing: .constant(false), sending: true)
                $0.answer = self.reply(900, "A new")
            }, { $0.answer = self.reply(900, words($1)) },
             { ($0.landed, $0.draft, $0.answer) = ([asked("bins"), self.reply(202, words($1))], Draft(text: .constant(""), typing: .constant(false)), nil) }),
            ("work", { pane in
                pane.landed = [asked("And the bins?")]
                pane.liveWork = "asked"
                pane.work["asked"] = [WorkStep(id: "0", kind: .thought(text: nil))]
            }, { pane, count in pane.work["asked"] = (0...count).map { WorkStep(id: "\($0)", kind: .thought(text: nil)) } },
             { ($0.landed, $0.liveWork) = ($0.landed + [self.reply(202, words($1))], nil) }),
        ]
    }

    /// A reply being written takes a reader at the end down with it, at every step of the way.
    func testAReaderAtTheEndIsKeptThereAsAReplyIsWritten() async throws {
        for (name, start, grow, land) in growing {
            let pane = Pane()
            start(pane)
            try await check(up: 0, name, on: pane) { pane in
                var behind = 0
                for count in 1...60 {
                    grow(pane, count)
                    try await self.pause(30)
                    if pane.made.seen.below > 700 { behind += 1 }
                }
                // SwiftUI guesses the log's height again as it leaves the screen, and for a few frames what is
                // below is counted by one guess or the other.
                XCTAssertLessThan(behind, 12, "\(name): left behind on the way")
                try await self.pause(1000)
                XCTAssertLessThan(pane.made.seen.below, 20, "\(name): the last line is not whole")
                XCTAssertEqual(pane.made.phase, .idle, "\(name): a scroll that never ends")
                land(pane, 60)
                try await self.pause(1000)
                XCTAssertLessThan(pane.made.seen.below, 20, "\(name): left behind as it landed")
            }
        }
    }

    /// It moves nobody who is reading further up, whenever they went there.
    func testAReplyBeingWrittenMovesNobodyFurtherUp() async throws {
        for (name, start, grow, land) in growing {
            for up in places.dropFirst() {
                let pane = Pane()
                start(pane)
                try await check(up: up, name, on: pane) { pane in
                    for count in 1...20 { grow(pane, count); try await self.pause(30) }
                    land(pane, 20)
                }
            }
            let pane = Pane()
            start(pane)
            try await check(up: 0, "up through \(name)", on: pane, endsAtTheEnd: true) { pane in
                for count in 1...20 { grow(pane, count); try await self.pause(30) }
                // A finger stops a scroll under way, and this one is none.
                try await self.pause(1000)
                let made = pane.made, scroll = try self.scrollView(in: try XCTUnwrap(self.window))
                scroll.delegate?.scrollViewWillBeginDragging?(scroll)
                for count in 21...25 {
                    scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 100), animated: false)
                    try await self.pause(30)
                    grow(pane, count)
                }
                scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
                try await self.pause(300)
                guard case .row(let id, let down) = made.place else { return XCTFail("\(name): the scroll up did not leave the end") }
                for count in 26...45 { grow(pane, count); try await self.pause(30) }
                try await self.pause(500)
                let frame = try XCTUnwrap(made.frames[id], "\(name): pulled back")
                // The reply itself can be the row they read, and its last paragraph grows.
                if id != AnyHashable(self.reply(900, "").ref) {
                    XCTAssertEqual(frame.minY + down.y(edges: made.edges(id), height: frame.height), made.seen.size.height * ReaderPlace.line, accuracy: 10, "\(name): pulled back")
                }
                XCTAssertNotEqual(made.place, .end, "\(name): pulled back")
                XCTAssertGreaterThan(made.seen.below, 200, "\(name): pulled back")
                // Back at the end, they are taken along again.
                pane.jumps += 1
                try await self.pause(1000)
                for count in 46...60 { grow(pane, count); try await self.pause(30) }
                land(pane, 60)
            }
        }
    }

    /// A finger that rests on a reply as it is written, for a link or the menu, holds it still, and the
    /// reader is at its end again once it lifts.
    func testATouchOnAReplyBeingWrittenHoldsItStillAndLosesNobody() async throws {
        let pane = Pane(), (name, start, grow, _) = growing[0]
        start(pane)
        try await check(up: 0, name, on: pane) { pane in
            let made = pane.made, scroll = try self.scrollView(in: try XCTUnwrap(self.window))
            for count in 1...20 { grow(pane, count); try await self.pause(30) }
            // A finger stops a scroll under way, and this one is none.
            try await self.pause(1000)
            let from = scroll.contentOffset.y
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            for count in 21...40 { grow(pane, count); try await self.pause(30) }
            // SwiftUI can hold its last scroll to the end through one more line, whatever asks for it.
            XCTAssertEqual(scroll.contentOffset.y, from, accuracy: 30, "scrolled under the finger")
            XCTAssertEqual(made.place, .end)
            XCTAssertGreaterThan(made.seen.below, 200)
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            try await self.pause(1000)
            XCTAssertLessThan(made.seen.below, 20, "not caught up with as it lifted")
            for count in 41...60 { grow(pane, count); try await self.pause(30) }
        }
    }

    /// A reader some way up a reply longer than the screen is at the same words once it has landed, which
    /// is another row, and one further up than it is left there by its first word too.
    func testAReplyLandsUnderAReaderInTheMiddleOfIt() async throws {
        let long = (1...16).map { "\($0). " + String(repeating: "A new reply. ", count: 40) }.joined(separator: "\n\n")
        let asked = Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 201), parents: [], role: .person, text: "bins",
                         at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "asked")
        let sending = Draft(text: .constant("bins"), typing: .constant(false), sending: true)
        let rest = Draft(text: .constant(""), typing: .constant(false))
        let written = reply(900, long), ahead = reply(901, long), landed = reply(202, long)
        // Each step is where the words are next, and the row that has them.
        let cases: [(name: String, start: (Pane) -> Void, steps: [(Turn, (Pane) -> Void)])] = [
            ("a reply", { $0.writing = written }, [(landed, { ($0.landed, $0.writing) = ([landed], nil) })]),
            ("a reply under words not in the log", { ($0.draft, $0.answer) = (sending, written) },
             [(landed, { ($0.landed, $0.draft, $0.answer) = ([asked, landed], rest, nil) })]),
            ("a reply whose words land before it", { ($0.draft, $0.answer) = (sending, written) },
             [(ahead, { ($0.landed, $0.draft, $0.answer, $0.writing) = ([asked], rest, nil, ahead) }),
              (landed, { ($0.landed, $0.writing) = ([asked, landed], nil) })]),
            ("a reply to a turn on the line", { $0.queued = [QueuedTurn(text: "bins", nonce: "asked", reply: written)] },
             [(landed, { ($0.landed, $0.queued) = ([asked, landed], []) })]),
        ]
        for (name, start, steps) in cases {
            for up in [8, 20] {
                let pane = Pane()
                start(pane)
                try await check(up: 0, "up \(up) in the middle of \(name)", on: pane, endsAtTheEnd: true) { pane in
                    let made = pane.made, scroll = try self.scrollView(in: try XCTUnwrap(self.window))
                    XCTAssertLessThan(made.seen.below, ReaderPlace.near, "\(name): it did not open at its end")
                    scroll.delegate?.scrollViewWillBeginDragging?(scroll)
                    for _ in 0..<up { scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 100), animated: false); try await self.pause(30) }
                    scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
                    try await self.pause(500)
                    guard case .row(let id, let down) = made.place else { return XCTFail("\(name): the scroll up did not leave the end") }
                    XCTAssertEqual(id, AnyHashable(written.ref), name)
                    @MainActor func isThere(_ turn: Turn, _ when: String) throws {
                        let id = AnyHashable(turn.ref), frame = try XCTUnwrap(made.frames[id], "\(name), up \(up), \(when): not made")
                        XCTAssertEqual(frame.minY + down.y(edges: made.edges(id), height: frame.height), made.seen.size.height * ReaderPlace.line,
                                       accuracy: 10, "\(name), up \(up), \(when)")
                    }
                    try isThere(written, "before it landed")
                    for (turn, step) in steps {
                        step(pane)
                        try await self.pause(1500)
                        try isThere(turn, "landed")
                    }
                    pane.size.width = 420
                    try await self.pause(1200)
                    try isThere(landed, "a layout later")
                    pane.jumps += 1
                }
            }
        }
        for up in [800, 3000] as [CGFloat] {
            let pane = Pane(), (name, start, grow, land) = growing[0]
            try await check(up: up, "\(name) from its first word", on: pane) { pane in
                start(pane)
                for count in 1...10 { grow(pane, count); try await self.pause(30) }
                land(pane, 10)
            }
        }
    }

    /// A scroll to the end that the app is too busy to finish in time, and that stops short, has still been
    /// asked for: the reader is at the end and is taken there.
    func testAScrollToTheEndThatStopsShortLateIsStillToTheEnd() async throws {
        for up in [800, 3000, 9000] as [CGFloat] {
            try await check(up: up, "the way back, late and short", endsAtTheEnd: true) { pane in
                let made = pane.made, scroll = try self.scrollView(in: try XCTUnwrap(self.window))
                pane.jumps += 1
                for _ in 0..<50 where made.phase != .animating { try await self.pause(5) }
                XCTAssertEqual(made.phase, .animating)
                made.askedToEnd -= 2
                scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 300), animated: false)
                try await self.pause(1500)
                XCTAssertEqual(made.place, .end, "up \(Int(up)): taken for where they went")
            }
        }
    }

    /// A tap on the status bar takes a reader at the end to the top, and the reply still being written
    /// does not take them back.
    func testAReaderTheStatusBarTookToTheTopIsLeftThere() async throws {
        let pane = Pane(), (name, start, grow, _) = growing[0]
        start(pane)
        try await check(up: 0, name, on: pane, endsAtTheEnd: true) { pane in
            let scroll = try self.scrollView(in: try XCTUnwrap(self.window)), tap = NSSelectorFromString("_scrollToTopIfPossible:")
            try XCTSkipUnless(scroll.responds(to: tap), "no way to tap the status bar from here")
            scroll.perform(tap, with: true as NSNumber)
            try await self.pause(2500)
            XCTAssertNotEqual(pane.made.place, .end)
            for count in 1...30 { grow(pane, count); try await self.pause(30) }
            try await self.pause(600)
            XCTAssertGreaterThan(pane.made.seen.below, 400, "taken back to the end")
            pane.jumps += 1
        }
    }

    /// Words said while others are on their way take their sender to them, and ones that have landed
    /// take nobody anywhere.
    func testWordsSentBehindOthersAreGoneToAndLandedOnesAreNot() async throws {
        let first = QueuedTurn(text: "the post", nonce: "a"), second = QueuedTurn(text: "and the plants", nonce: "b")
        let pane = Pane()
        pane.queued = [first]
        try await check(up: 3000, "one of two landed", on: pane) { $0.queued = [] }
        let sent = Pane()
        sent.queued = [first]
        try await check(up: 3000, "another sent", on: sent, endsAtTheEnd: true) { $0.queued = [first, second] }
    }

    /// The voice takes the reader to the block it has reached, and a reply being written does not take
    /// them back.
    func testTheVoicesBlockIsNotLeftForAReplyBeingWritten() async throws {
        let pane = Pane(), (name, start, grow, _) = growing[0]
        start(pane)
        let read = reply(200, "```\nbins\n```\n\n" + Array(repeating: String(repeating: "And the post. ", count: 30), count: 8).joined(separator: "\n\n"))
        pane.landed = [Turn(ref: TurnRef(device: DeviceID("mac"), sequence: 1), parents: [], role: .assistant, text: read.text, at: read.at, nonce: "read")]
        try await check(up: 0, name, on: pane, endsAtTheEnd: true) { pane in
            XCTAssertEqual(pane.made.place, .end)
            pane.cue = CodeBlockCue(reply: pane.landed[0].ref, number: 1, serial: 1)
            for count in 1...30 { grow(pane, count); try await self.pause(30) }
            try await self.pause(1000)
            XCTAssertNotEqual(pane.made.place, .end, "taken back to the end")
            XCTAssertGreaterThan(pane.made.seen.below, 400, "taken back to the end")
            pane.jumps += 1
        }
    }

    /// A chat that fits on the screen stays at its top as its reply is written, until that no longer fits.
    func testAReplyBeingWrittenInAChatThatFitsIsFollowedOnceItDoesNot() async throws {
        let pane = Pane(), (_, start, grow, _) = growing[0]
        pane.size = CGSize(width: 393, height: 852)
        start(pane)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: PreviewTurns.links))
        window.isHidden = false
        defer { window.isHidden = true }
        try await pause(600)
        let scroll = try scrollView(in: window), inset = scroll.adjustedContentInset
        var fitted = 0
        for count in 1...60 {
            grow(pane, count)
            try await pause(30)
            guard scroll.contentSize.height + inset.top + inset.bottom < scroll.bounds.height else { continue }
            fitted += 1
            XCTAssertEqual(scroll.contentOffset.y + inset.top, 0, accuracy: 1, "moved at \(count), and it fits")
        }
        XCTAssertGreaterThan(fitted, 0, "it never fitted, so this holds nothing")
        try await pause(1000)
        XCTAssertGreaterThan(pane.made.seen.content, pane.made.seen.size.height * 2)
        XCTAssertLessThan(abs(pane.made.seen.below), 16, "not at its end")
    }
}
