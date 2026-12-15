import AlarmKit
import SwiftUI
import TopoTools
import XCTest

@testable import Topo

/// The activities on the watch (#956): a `topo activity`'s small region, read with the lock screen's
/// budget and drawn from what the activity has; and a timer's watch card, whose Again starts the next
/// countdown and keeps a `--tell` turn once whichever way it arrives.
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

    /// The small family draws its own tree, else the tracker, else the island's compact pair, else
    /// the lock screen's tree, else the mark; every other region keeps its own tree, the tracker or
    /// the mark.
    func testTheSmallRegionFallsBackToWhatTheActivityHas() throws {
        let card = TrackerCard(try XCTUnwrap(read(#"{"tracker": \#(TrackerFixtures.wiki)}"#).document.tracker))
        func layout(_ regions: [ActivityRegion]) -> ActivityLayout {
            ActivityLayout(regions: Dictionary(uniqueKeysWithValues: regions.map { ($0, WidgetNode.divider) }), tint: nil)
        }
        let everything = layout([.small, .islandCompactLeading, .islandCompactTrailing, .lockScreen])
        XCTAssertEqual(ActivityRegionView.source(.small, layout: everything, card: card), .tree(.small))
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout([.islandCompactLeading, .lockScreen]), card: card), .tracker)
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout([.islandCompactTrailing, .lockScreen]), card: nil), .compactPair)
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout([.lockScreen]), card: nil), .tree(.lockScreen))
        XCTAssertEqual(ActivityRegionView.source(.small, layout: ActivityLayout(), card: nil), .mark)
        // The other regions are as they were: no borrowing.
        XCTAssertEqual(ActivityRegionView.source(.islandMinimal, layout: layout([.lockScreen, .islandCompactLeading]), card: nil), .mark)
        XCTAssertEqual(ActivityRegionView.source(.lockScreen, layout: layout([.small]), card: card), .tracker)
        XCTAssertEqual(ActivityRegionView.form(.small), .small)
        XCTAssertNil(ActivityRegionView.bound(.small))
    }

    /// The small tracker is the lock screen's card without the note: something drawn, and shorter.
    @MainActor
    func testTheSmallTrackerDrawsTheCardWithoutItsNote() throws {
        let tracker = try XCTUnwrap(read(#"{"tracker": \#(TrackerFixtures.wiki)}"#).document.tracker)
        let card = TrackerCard(tracker)
        XCTAssertFalse(card.note.isEmpty, "the fixture's focused step has no note to leave out")
        let state = ActivityState(card: card)
        func size(_ region: ActivityRegion) throws -> CGSize {
            let renderer = ImageRenderer(content: ActivityRegionView(region: region, slot: "s", state: state))
            renderer.proposedSize = ProposedViewSize(width: 184, height: 120)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage, "\(region) drew nothing")
            return CGSize(width: image.width, height: image.height)
        }
        let small = try size(.small)
        XCTAssertGreaterThan(small.height, TrackerView.ringSize, "the small card drew the ring or the mark")
        XCTAssertLessThan(small.height, try size(.lockScreen).height, "the small card kept the note")
    }

    private func plan() -> TimerPlan {
        TimerPlan(when: .after(180), label: "Stretch", title: "Other side", pausedTitle: "Held", buttonColor: .token(.text), tint: .token(.primary))
    }

    /// The card offers Again only where the alert's second button starts the next countdown.
    func testTheCardsAgainIsTheAlertsCountdownButton() {
        var plan = plan()
        XCTAssertNil(AlarmActivityView.again(AlarmKitScheduler.attributes(plan)), "no second button")
        plan.second = .init(text: "Tell", icon: "bubble.left")
        plan.tells = true
        XCTAssertNil(AlarmActivityView.again(AlarmKitScheduler.attributes(plan)), "a button that only tells Topo starts nothing")
        plan.second = .init(text: "Again", icon: "repeat")
        plan.again = 180
        let again = AlarmActivityView.again(AlarmKitScheduler.attributes(plan))
        XCTAssertEqual(again.map { String(localized: $0.text) }, "Again")
        XCTAssertEqual(again?.systemImageName, "repeat")
        XCTAssertEqual(TimerAction(rawValue: "again"), .again)
    }
}

/// AlarmKit's alarms as a press of the card meets them: `again` counts, and may run a hook as it
/// would set off the second button's intent.
private final class CardAlarms: AlarmScheduler, @unchecked Sendable {
    private(set) var agains = 0
    var refuses = false
    var duringAgain: (@MainActor () async -> Void)?

    private struct Granted: Authorizer {
        let name = "Alarms"
        func access() async -> Access { .granted }
        func request() async -> Bool { true }
    }

    var authorizer: any Authorizer { Granted() }
    func schedule(id: UUID, plan: TimerPlan) async throws {}
    func alarms() async throws -> [TimerStatus] { [] }
    func pause(id: UUID) async throws {}
    func resume(id: UUID) async throws {}
    func again(id: UUID) async throws {
        if refuses { throw CocoaError(.featureUnsupported) }
        agains += 1
        await duringAgain?()
    }
    func stop(id: UUID) async throws {}
    func cancel(id: UUID) async throws {}
}

/// What a test's closures saw, kept on the main actor.
@MainActor
private final class Seen {
    var owned = 0
    var during: TimerPresses.Outcome?
}

@MainActor
final class WatchAgainTests: XCTestCase {
    private var root: URL!
    private var records: TimerRecords { TimerRecords(folder: root.appendingPathComponent("Timers")) }
    private var store: ShareStore { ShareStore(folder: root.appendingPathComponent("Shares")) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("watch-again-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// The second button's intent as AlarmKit runs it, under a nonce of its own.
    private func intent(_ id: UUID, _ alarms: CardAlarms) async -> TimerPresses.Outcome {
        await TimerPresses.press(id, .second, restarts: true, records: records, scheduler: alarms, store: store, drain: nil, landed: nil)
    }

    /// The app's own press, as `again` makes it, under another nonce.
    private func own(_ id: UUID, _ alarms: CardAlarms) -> @MainActor (UUID) async -> Void {
        { [records, store] in
            _ = await TimerPresses.press($0, .second, restarts: true, own: true, records: records, scheduler: alarms, store: store,
                                         drain: nil, landed: nil)
        }
    }

    private func told(_ id: UUID, words: String? = "the other side") throws {
        try store.open(files: false)
        let login = try XCTUnwrap(store.door()?.login)
        try records.write(.init(label: "Stretch", span: 180, again: 180, tell: words, second: "Again", login: login), for: id)
    }

    func testAgainStartsTheCountdownAndKeepsItsTurnOnce() async throws {
        let id = UUID()
        try told(id)
        let alarms = CardAlarms()
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: own(id, alarms))
        XCTAssertEqual(alarms.agains, 1)
        XCTAssertEqual(store.shares().count, 1)
        // AlarmKit's intent for the same press, arriving after: an echo.
        let late = await intent(id, alarms)
        XCTAssertEqual(late, .echo)
        XCTAssertEqual(store.shares().count, 1)
    }

    func testAnIntentDuringTheCountdownKeepsTheTurnAndTheAppKeepsNone() async throws {
        let id = UUID()
        try told(id)
        let alarms = CardAlarms()
        let seen = Seen()
        alarms.duringAgain = { [unowned self] in seen.during = await self.intent(id, alarms) }
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: { _ in seen.owned += 1 })
        XCTAssertEqual(alarms.agains, 1)
        if case .kept? = seen.during {} else { XCTFail("the intent kept no turn: \(String(describing: seen.during))") }
        XCTAssertEqual(seen.owned, 0, "the app kept a second turn")
        XCTAssertEqual(store.shares().count, 1)
    }

    func testAnAgainWithNoWordsOrRefusedTellsNothing() async throws {
        let quiet = UUID()
        try told(quiet, words: nil)
        let alarms = CardAlarms()
        let seen = Seen()
        try await TimerPresses.again(quiet, records: records, scheduler: alarms, tell: { _ in seen.owned += 1 })
        XCTAssertEqual(alarms.agains, 1)
        XCTAssertEqual(seen.owned, 0)

        let refused = UUID()
        try records.write(.init(label: "Stretch", span: 180, again: 180, tell: "next", second: "Again", login: "l"), for: refused)
        alarms.refuses = true
        do {
            try await TimerPresses.again(refused, records: records, scheduler: alarms, tell: { _ in seen.owned += 1 })
            XCTFail("a refused countdown was taken")
        } catch {}
        XCTAssertEqual(seen.owned, 0)
        // With nothing made by the app, a press of the alert's own Again is the person's turn.
        alarms.refuses = false
        try records.write(.init(label: "Stretch", span: 180, again: 180, tell: "next", second: "Again",
                                login: try XCTUnwrap(store.door()?.login)), for: refused)
        if case .kept = await intent(refused, alarms) {} else { XCTFail("the person's own press was taken for an echo") }
    }

    /// The widget's button reaches the same path.
    func testTheControlRunsAgain() async throws {
        let id = UUID()
        try told(id, words: nil)
        let alarms = CardAlarms()
        await TimerControls.act(id, .again, scheduler: alarms, records: records)
        XCTAssertEqual(alarms.agains, 1)
    }
}
