import SwiftUI
import TopoCore
import UIKit
import XCTest

@testable import Topo

/// What of the chat is run again, which is what a scroll and a streaming reply cost the main thread.
@MainActor
final class TranscriptRunsTests: XCTestCase {
    private func turn(_ sequence: Int64, _ role: TurnRole, _ text: String) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("phone"), sequence: sequence), parents: [], role: role, text: text,
             at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "n\(sequence)")
    }

    @MainActor @Observable fileprivate final class Live {
        var turns: [Turn] = []
        var writing: Turn?
        var work: [String: [WorkStep]] = [:]
        var liveWork: String?
        var jumps = 0
        /// How much of the transcript is below the screen, as a watcher outside it was last told.
        @ObservationIgnored var below: CGFloat = .infinity
        @ObservationIgnored weak var window: UIWindow?

        func scrollView() -> UIScrollView? { window?.tallestScrollView }
    }

    fileprivate struct Hosted: View {
        let live: Live
        var body: some View {
            // Actions made afresh each time, as the chat makes them.
            TranscriptView(turns: live.turns, writing: live.writing, replay: Replay(canSpeak: true, say: { _ in }),
                           actions: TurnActions(edit: { _ in }), work: live.work, liveWork: live.liveWork, jumps: live.jumps)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height - $0.visibleRect.maxY }
                    action: { _, below in live.below = below }
        }
    }

    /// `turns` in a window of their own while `body` runs, given what lays them out and waits.
    private func hosting(_ turns: [Turn],
                         _ body: @MainActor (Live, @MainActor () async throws -> Void) async throws -> Void) async throws {
        let live = Live()
        live.turns = turns
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = UIHostingController(rootView: Hosted(live: live))
        window.isHidden = false
        live.window = window
        defer { window.isHidden = true }
        let settle: @MainActor () async throws -> Void = {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
        }
        try await settle()
        try await body(live, settle)
    }

    private func turns(_ count: Int64) -> [Turn] {
        (1...count).map { turn($0, $0.isMultiple(of: 2) ? .assistant : .person, "Turn \($0).") }
    }

    /// A reply growing runs its own row and none of the others. On some launches SwiftUI runs every
    /// row at the first few updates whatever the rows' `==` says, so the count is taken from the
    /// first update that ran the one row, which has to come.
    func testAGrowingReplyRunsOnlyItsRow() async throws {
        let before = DebugRun.Runs.rows
        try await hosting(turns(6)) { live, settle in
            XCTAssertGreaterThanOrEqual(DebugRun.Runs.rows - before, 6, "the rows were not made")
            var words = "Turn 6."
            @MainActor func grow() async throws -> Int {
                let made = DebugRun.Runs.rows
                words += " More."
                live.turns[5] = turn(6, .assistant, words)
                try await settle()
                return DebugRun.Runs.rows - made
            }
            var first: [Int] = []
            while !(1...2).contains(first.last ?? 0), first.count < 100 { first.append(try await grow()) }
            var ran: [Int] = []
            for _ in 1...10 { ran.append(try await grow()) }
            print("[runs] rows run by each update: \(first), then \(ran)")
            XCTAssertGreaterThanOrEqual(ran.reduce(0, +), 10, "the growing row was not run: \(ran)")
            XCTAssertLessThan(ran.reduce(0, +), 30, "the other five rows were run with it: \(first), then \(ran)")
        }
    }

    /// A reply growing at the end of a long transcript asks for the rows near the screen, not
    /// for every row of the log: each row is one view, so the lazy stack makes none to count them.
    func testAGrowingReplyDoesNotAskForEveryRowOfALongTranscript() async throws {
        try await hosting(turns(400)) { live, settle in
            let asked = DebugRun.Runs.asked
            for step in 1...5 {
                live.turns[399] = turn(400, .assistant, "Turn 400." + String(repeating: " More.", count: step))
                try await settle()
            }
            let more = DebugRun.Runs.asked - asked
            XCTAssertGreaterThan(more, 0, "the transcript was not run")
            XCTAssertLessThan(more, 5 * 200, "every row was asked for each time")
        }
    }

    private func writing(_ words: String) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("writing"), sequence: 0), parents: [], role: .assistant, text: words,
             at: Date(), nonce: TranscriptView.writingNonce)
    }

    /// A reply being written lists none of the log's rows, however long the log and whatever steps
    /// are laid out between its words. What the log's rows do draw lists them: a step before the
    /// reply's first word, which stands under the person's turn, and a turn landing.
    func testAReplyBeingWrittenLeavesTheLogsRowsAlone() async throws {
        try await hosting(turns(399)) { live, settle in
            live.liveWork = "n399"
            live.work = ["n399": [WorkStep(id: "a", kind: .thought(text: nil), at: 0), WorkStep(id: "b", kind: .thought(text: nil), at: 4)]]
            var words = "One.\n\nTwo."
            live.writing = writing(words)
            try await settle()
            @MainActor func listed(_ change: () -> Void) async throws -> Int {
                let before = DebugRun.Runs.listed
                change()
                try await settle()
                return DebugRun.Runs.listed - before
            }
            var first: [Int] = []
            while first.last != 0, first.count < 100 {
                words += " More."
                first.append(try await listed { live.writing = writing(words) })
            }
            let rows = DebugRun.Runs.rows, asked = DebugRun.Runs.asked
            var each: [Int] = []
            for _ in 1...10 {
                words += " More."
                each.append(try await listed { live.writing = writing(words) })
            }
            print("[runs] the log's rows listed by each piece of a reply: \(first), then \(each)")
            XCTAssertEqual(each.reduce(0, +), 0, "a piece of the reply listed the log's rows: \(first), then \(each)")
            XCTAssertGreaterThanOrEqual(DebugRun.Runs.rows - rows, 10, "the reply's own row was not run")
            XCTAssertLessThanOrEqual(DebugRun.Runs.asked - asked, 30, "the log's rows were asked for with it")

            let step = try await listed { live.work["n399"]?.insert(WorkStep(id: "c", kind: .thought(text: nil), at: 0), at: 1) }
            XCTAssertGreaterThan(step, 0, "a step under the person's turn did not reach the log's rows")
            let landed = try await listed {
                live.writing = nil
                live.turns.append(Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 400), parents: [turns(399)[398].ref],
                                       role: .assistant, text: words, at: Date(), nonce: "n400"))
            }
            XCTAssertGreaterThan(landed, 0, "the landed reply was not listed")
            for _ in 1...4 { try await settle() }
            XCTAssertEqual(below(try XCTUnwrap(live.scrollView())), 0, accuracy: 16, "the landed reply is not at the end")
        }
    }

    /// A step taken partway through a paragraph is drawn after the words, and goes under the
    /// person's turn, in the log's rows, once more words come: no turn and no step has changed.
    func testAStepMovingUnderThePersonsTurnReachesTheLogsRows() async throws {
        let work = ["n5": [WorkStep(id: "a", kind: .thought(text: nil), at: 8)]]
        let before = TranscriptView(turns: turns(5), writing: writing("Some wor"), work: work, liveWork: "n5").laid
        let after = TranscriptView(turns: turns(5), writing: writing("Some words here."), work: work, liveWork: "n5").laid
        XCTAssertEqual(before.layouts["n5"]?.lead.map(\.id), [])
        XCTAssertEqual(after.layouts["n5"]?.lead.map(\.id), ["a"])
        try await hosting(turns(5)) { live, settle in
            (live.liveWork, live.work, live.writing) = ("n5", work, writing("Some wor"))
            for _ in 1...3 { try await settle() }
            let listed = DebugRun.Runs.listed
            live.writing = writing("Some words here.")
            try await settle()
            XCTAssertGreaterThan(DebugRun.Runs.listed, listed, "the step is drawn nowhere")
        }
    }

    /// Whatever the log's rows are drawn from makes them another listing.
    func testTheLogsRowsAreComparedByEverythingTheyDraw() {
        let log = turns(4), step = [WorkStep(id: "a", kind: .thought(text: nil), at: 0)]
        let ask: @MainActor (String, String) -> Void = { _, _ in }
        func key(_ view: TranscriptView) -> LogKey { view.logKey(view.laid) }
        let plain = key(TranscriptView(turns: log))
        XCTAssertEqual(plain, key(TranscriptView(turns: log)))
        XCTAssertEqual(plain, key(TranscriptView(turns: log, writing: writing("Words."))), "the reply being written is not the log's")
        let others: [(String, TranscriptView)] = [
            ("turns", TranscriptView(turns: turns(5))),
            ("speaking", TranscriptView(turns: log, replay: Replay(speaking: true))),
            ("a voice", TranscriptView(turns: log, replay: Replay(canSpeak: true))),
            ("edit", TranscriptView(turns: log, actions: TurnActions(edit: { _ in }))),
            ("ask again", TranscriptView(turns: log, line: LineActions(askAgain: { _ in }))),
            ("stopped", TranscriptView(turns: log, stopped: [log[0].ref])),
            ("a cue", TranscriptView(turns: log, cue: CodeBlockCue(reply: log[1].ref, number: 1, serial: 1))),
            ("work", TranscriptView(turns: log, work: ["n1": step])),
            ("live work", TranscriptView(turns: log, liveWork: "n1")),
            ("what is open", TranscriptView(turns: log, workOpened: WorkOpened())),
            ("a call in full", TranscriptView(turns: log, askStep: ask)),
        ]
        for (what, view) in others { XCTAssertNotEqual(plain, key(view), what) }
    }

    /// The log is gone through once and not again while it and the steps are the same, also after a
    /// read has made an equal array of it: each keeper then holds that array, which the next piece
    /// of a reply is compared with at once.
    func testTheLogIsGoneThroughOnceForEachChange() throws {
        func buffer(_ turns: [Turn]?) -> UnsafePointer<Turn>? { turns?.withUnsafeBufferPointer { $0.baseAddress } }
        let person = turn(1, .person, "Why?")
        let reply = Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 2), parents: [person.ref], role: .assistant,
                         text: "One.\n\nTwo.", at: person.at, nonce: "n2")
        let step = WorkStep(id: "a", kind: .thought(text: nil), at: 4), work = ["n1": [step]], kept = KeptLayouts()
        XCTAssertNil(kept.log([person], work: work).layouts["n1"])
        let log = [person, reply], again = log.map { $0 }
        XCTAssertNotEqual(buffer(log), buffer(again), "the second read is the first array")
        XCTAssertEqual(kept.log(log, work: work).nonces[reply.ref], "n1", "a turn landed")
        XCTAssertEqual(kept.walked, 2)
        _ = kept.log(again, work: work)
        XCTAssertEqual(kept.walked, 2, "the same log was laid out again")
        XCTAssertEqual(buffer(kept.lastLog?.turns), buffer(again), "the layouts are kept against an array read before")

        XCTAssertTrue(kept.holds("n2", in: log))
        XCTAssertTrue(kept.holds("n2", in: again))
        XCTAssertEqual(kept.walked, 3, "the same nonce was searched for again")
        XCTAssertEqual(buffer(kept.lastHeld?.turns), buffer(again), "the nonce is kept against an array read before")
        XCTAssertFalse(kept.holds("n2", in: [person]), "the log changed")
        XCTAssertTrue(kept.holds("n1", in: log), "another nonce")
        XCTAssertTrue(kept.holds(nil, in: log))
        XCTAssertNil(kept.lastHeld, "the log is kept for a row that holds nothing")

        func drawn(_ turns: [Turn]) -> LogDrawn {
            let view = TranscriptView(turns: turns, work: work), laid = view.laid
            return kept.log(view.logKey(laid), view.drawing(laid))
        }
        let first = drawn(log)
        XCTAssertTrue(drawn(again) === first, "the same log was drawn as another")
        XCTAssertEqual(buffer(first.key.turns), buffer(again), "the rows are kept against an array read before")
        XCTAssertFalse(drawn([person]) === first)

        let other = kept.log(log, work: ["n1": [step, WorkStep(id: "b", kind: .thought(text: nil), at: 0)]])
        XCTAssertEqual(other.layouts["n1"]?.lead.map(\.id), ["b"], "a step came")
        _ = kept.log(log, work: [:])
        XCTAssertNil(kept.lastLog, "the steps were kept past their end")
    }

    /// 400 turns of many heights, so that what the lazy stack guesses of the unmade ones is wrong.
    private var long: [Turn] {
        turns(400).map { turn($0.ref.sequence, $0.role, String(repeating: "Some words. ", count: Int($0.ref.sequence * 37 % 90) + 1)) }
    }

    /// A reply far taller than the screen, and 39 short turns after it.
    private var tallFirst: [Turn] {
        [turn(1, .assistant, (1...30).map { "Paragraph \($0) of a long reply, which takes a line or two of the column." }.joined(separator: "\n\n"))]
            + (2...40).map { turn($0, $0.isMultiple(of: 2) ? .person : .assistant, "Turn \($0), long enough to take a line or two of the column.") }
    }

    /// A log read after the chat is drawn opens at its end, less the padding under it, and what
    /// watches the scroll from outside the transcript is told of the scroll view the turns are in.
    func testALogReadAfterTheChatIsDrawnOpensAtItsEnd() async throws {
        for (name, log) in [("long", long), ("tall first", tallFirst)] {
            for _ in 1...3 {
                try await hosting([]) { live, settle in
                    live.turns = log
                    for _ in 1...4 { try await settle() }
                    let view = try XCTUnwrap(live.scrollView())
                    XCTAssertEqual(below(view), 0, accuracy: 16, "\(name): opened short of the end")
                    XCTAssertEqual(live.below, 0, accuracy: 16, "\(name): the scroll's watcher was not told of the end")
                }
            }
        }
    }

    /// The scroll view the log's turns arrived in is the one later scrolls move: a new turn is
    /// followed, and the way back goes to the end.
    func testAnOpenedTranscriptFollowsANewTurnAndTheWayBack() async throws {
        try await hosting([]) { live, settle in
            live.turns = long
            for _ in 1...4 { try await settle() }
            let view = try XCTUnwrap(live.scrollView())
            live.turns.append(turn(401, .person, String(repeating: "A new turn. ", count: 40)))
            for _ in 1...6 { try await settle() }
            XCTAssertEqual(below(view), 0, accuracy: 16, "the new turn was not followed")
            // The layout after a followed turn can land that scroll once more, over the first move.
            for _ in 1...5 where below(view) < 500 {
                view.setContentOffset(CGPoint(x: 0, y: view.contentOffset.y - 600), animated: false)
                try await settle()
            }
            XCTAssertGreaterThan(below(view), 500, "the transcript was not scrolled away from its end")
            live.jumps += 1
            for _ in 1...6 { try await settle() }
            XCTAssertEqual(below(view), 0, accuracy: 16, "the way back did not reach the end")
        }
    }

    private func below(_ view: UIScrollView) -> CGFloat {
        view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.maxY
    }

    /// A step that arrives while the words stay the same is a new layout, and another row.
    func testAStepArrivingUnderTheSameWordsIsLaidOutAgain() {
        let words = "One.\n\nTwo.\n\nThree.", kept = KeptLayouts()
        let first = WorkStep(id: "a", kind: .thought(text: nil), at: 4), second = WorkStep(id: "b", kind: .thought(text: nil), at: 10)
        let one = kept.of(words, steps: [first], for: "n"), two = kept.of(words, steps: [first, second], for: "n")
        XCTAssertEqual(one, ReplyLayout.of(words, steps: [first]))
        XCTAssertEqual(two, ReplyLayout.of(words, steps: [first, second]))
        XCTAssertNotEqual(one, two)
        XCTAssertNotEqual(TurnRow.Between(layout: one, live: true), TurnRow.Between(layout: two, live: true))
    }

    /// A reply's layout is worked out once and again only for other words or steps, or once let go of.
    func testAReplysLayoutIsWorkedOutOnlyWhenItsWordsOrStepsChange() {
        let kept = KeptLayouts(), words = "One.\n\nTwo."
        let first = WorkStep(id: "a", kind: .thought(text: nil), at: 4), second = WorkStep(id: "b", kind: .thought(text: nil), at: 9)
        for _ in 1...3 { _ = kept.of(words, steps: [first], for: "n") }
        XCTAssertEqual(kept.worked, 1, "the same words and steps were laid out again")
        _ = kept.of(words + " More.", steps: [first], for: "n")
        XCTAssertEqual(kept.worked, 2, "other words")
        _ = kept.of(words + " More.", steps: [first, second], for: "n")
        XCTAssertEqual(kept.worked, 3, "other steps")
        _ = kept.of(words, steps: [first], for: "m")
        XCTAssertEqual(kept.worked, 4, "another reply")
        kept.keep(["m"])
        _ = kept.of(words, steps: [first], for: "m")
        XCTAssertEqual(kept.worked, 4, "a layout kept was let go of")
        _ = kept.of(words + " More.", steps: [first, second], for: "n")
        XCTAssertEqual(kept.worked, 5, "a layout let go of was still there")
    }

    /// Everything a row draws makes it another row, and an action only by being there or not.
    func testARowIsAnotherOnlyWhenWhatItDrawsChanges() {
        let reply = turn(1, .assistant, "Words.")
        func row(_ turn: Turn, replay: Replay = Replay(), actions: TurnActions = TurnActions(), cue: CodeBlockCue? = nil,
                 askAgain: (@MainActor () -> Void)? = nil, between: TurnRow.Between? = nil) -> TurnRow {
            TurnRow(turn: turn, replay: replay, actions: actions, cue: cue, askAgain: askAgain, between: between)
        }
        let step = WorkStep(id: "a", kind: .thought(text: nil), at: 3)
        let layout = ReplyLayout.of(reply.text, steps: [step])
        XCTAssertEqual(row(reply), row(reply))
        XCTAssertEqual(row(reply, actions: TurnActions(edit: { _ in })), row(reply, actions: TurnActions(edit: { _ in })))
        XCTAssertNotEqual(row(reply), row(turn(1, .assistant, "Other words.")))
        XCTAssertNotEqual(row(reply), row(reply, actions: TurnActions(edit: { _ in })))
        XCTAssertNotEqual(row(reply), row(reply, replay: Replay(canSpeak: true)))
        XCTAssertNotEqual(row(reply), row(reply, replay: Replay(speaking: true)))
        XCTAssertNotEqual(row(reply), row(reply, cue: CodeBlockCue(reply: reply.ref, number: 1, serial: 1)))
        XCTAssertNotEqual(row(reply), row(reply, askAgain: {}))
        XCTAssertNotEqual(row(reply), row(reply, between: .init(layout: layout, live: false)))
        XCTAssertNotEqual(row(reply, between: .init(layout: layout, live: true)), row(reply, between: .init(layout: layout, live: false)))
        XCTAssertNotEqual(row(reply, between: .init(layout: layout, live: false, held: WorkOpened())),
                          row(reply, between: .init(layout: layout, live: false, held: WorkOpened())))
    }

    /// The pane's share is whole until every edge is measured, follows them, and is whole while held.
    func testThePaneSharesWhatItsEdgesComeTo() {
        let edges = PaneEdges()
        edges.rise = 48
        XCTAssertEqual(edges.presence(.init()), 1)
        edges.contentBottom = 600
        edges.transcriptTop = 100
        XCTAssertEqual(edges.presence(.init()), 1, "the pane's own edge is not measured")
        edges.paneTop = 700
        XCTAssertEqual(edges.presence(.init()), 0)
        XCTAssertEqual(edges.presence(.init(open: true)), 1)
        XCTAssertEqual(edges.presence(.init(keyboard: true)), 1)
        XCTAssertEqual(edges.presence(.init(topo: true)), 1)
        edges.contentBottom = 624
        XCTAssertEqual(edges.presence(.init()), 0.5, accuracy: 0.0001)
        edges.rise = 96
        XCTAssertEqual(edges.presence(.init()), 0.25, accuracy: 0.0001)
    }

    /// A scroll that leaves the share as it is tells nobody of itself.
    func testAScrollAwayFromTheEndChangesNothingObserved() {
        let edges = PaneEdges()
        edges.rise = 48
        edges.transcriptTop = 100
        edges.paneTop = 700
        edges.contentBottom = 5000
        nonisolated(unsafe) var told = 0
        withObservationTracking { _ = edges.presence(.init()) } onChange: { told += 1 }
        for bottom in stride(from: 4990.0, to: 2000, by: -10) { edges.contentBottom = bottom }
        XCTAssertEqual(told, 0)
        edges.contentBottom = 600
        XCTAssertEqual(told, 1)
    }
}

extension UIWindow {
    /// The transcript's own scroll view: the tallest content in the window.
    var tallestScrollView: UIScrollView? {
        func all(_ view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(self).max { $0.contentSize.height < $1.contentSize.height }
    }
}
