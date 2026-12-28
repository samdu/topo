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

    @Observable fileprivate final class Live { var turns: [Turn] = [] }

    fileprivate struct Hosted: View {
        let live: Live
        var body: some View {
            // Actions made afresh each time, as the chat makes them.
            TranscriptView(turns: live.turns, replay: Replay(canSpeak: true, say: { _ in }),
                           actions: TurnActions(edit: { _ in }))
        }
    }

    /// A reply growing runs its own row and none of the others.
    func testAGrowingReplyRunsOnlyItsRow() async throws {
        let live = Live()
        live.turns = (1...6).map { turn($0, $0.isMultiple(of: 2) ? .assistant : .person, "Turn \($0).") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = UIHostingController(rootView: Hosted(live: live))
        window.isHidden = false
        defer { window.isHidden = true }
        func settle() async throws {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
        }
        try await settle()
        let made = DebugRun.Runs.rows
        XCTAssertGreaterThanOrEqual(made, 6, "the rows were not made")
        for step in 1...10 {
            live.turns[5] = turn(6, .assistant, "Turn 6." + String(repeating: " More.", count: step))
            try await settle()
        }
        let ran = DebugRun.Runs.rows - made
        XCTAssertGreaterThanOrEqual(ran, 10, "the growing row was not run")
        XCTAssertLessThan(ran, 30, "the other five rows were run with it")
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
        XCTAssertEqual(edges.presence(held: false), 1)
        edges.contentBottom = 600
        edges.transcriptTop = 100
        XCTAssertEqual(edges.presence(held: false), 1, "the pane's own edge is not measured")
        edges.paneTop = 700
        XCTAssertEqual(edges.presence(held: false), 0)
        XCTAssertEqual(edges.presence(held: true), 1)
        edges.contentBottom = 624
        XCTAssertEqual(edges.presence(held: false), 0.5, accuracy: 0.0001)
        edges.rise = 96
        XCTAssertEqual(edges.presence(held: false), 0.25, accuracy: 0.0001)
    }

    /// A scroll that leaves the share as it is tells nobody of itself.
    func testAScrollAwayFromTheEndChangesNothingObserved() {
        let edges = PaneEdges()
        edges.rise = 48
        edges.transcriptTop = 100
        edges.paneTop = 700
        edges.contentBottom = 5000
        nonisolated(unsafe) var told = 0
        withObservationTracking { _ = edges.presence(held: false) } onChange: { told += 1 }
        for bottom in stride(from: 4990.0, to: 2000, by: -10) { edges.contentBottom = bottom }
        XCTAssertEqual(told, 0)
        edges.contentBottom = 600
        XCTAssertEqual(told, 1)
    }
}
