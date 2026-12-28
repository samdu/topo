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
        /// How much of the transcript is below the screen, as a watcher outside it was last told.
        @ObservationIgnored var below: CGFloat = .infinity
        @ObservationIgnored weak var window: UIWindow?

        /// The transcript's own scroll view: the tallest content in the window.
        func scrollView() -> UIScrollView? {
            func all(_ view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return window.flatMap { all($0).max { $0.contentSize.height < $1.contentSize.height } }
        }
    }

    fileprivate struct Hosted: View {
        let live: Live
        var body: some View {
            // Actions made afresh each time, as the chat makes them.
            TranscriptView(turns: live.turns, replay: Replay(canSpeak: true, say: { _ in }),
                           actions: TurnActions(edit: { _ in }))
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

    /// A log read after the chat is drawn opens at its end, and what watches the scroll from
    /// outside the transcript is told of the scroll view the turns are in.
    func testALogReadAfterTheChatIsDrawnOpensAtItsEnd() async throws {
        // Turns of many heights, so that what the lazy stack guesses of the unmade ones is wrong.
        let log = turns(400).map { turn($0.ref.sequence, $0.role, String(repeating: "Some words. ", count: Int($0.ref.sequence * 37 % 90) + 1)) }
        var below: [CGFloat] = [], told: [CGFloat] = []
        for _ in 1...5 {
            try await hosting([]) { live, settle in
                live.turns = log
                for _ in 1...4 { try await settle() }
                let view = try XCTUnwrap(live.scrollView())
                below.append(view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.maxY)
                told.append(live.below)
            }
        }
        print("[runs] below the screen on opening: \(below), told \(told)")
        XCTAssertTrue(below.allSatisfy { abs($0) < 2 }, "opened short of the end: \(below)")
        XCTAssertTrue(told.allSatisfy { abs($0) < 2 }, "the scroll's watcher was not told of the end: \(told)")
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
