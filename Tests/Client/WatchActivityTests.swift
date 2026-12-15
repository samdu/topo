import AlarmKit
import SwiftUI
import TopoTools
import XCTest

@testable import Topo

/// The activities on the watch (#956): a `topo activity`'s small region, read with the lock screen's
/// budget and drawn from what the activity has; and a timer's watch card, whose Again starts the next
/// countdown and keeps a `--tell` turn once whichever way it arrives.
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
    func testTheSmallTrackerDrawsTheCardWithoutItsNote() throws {
        // The wiki's example focused on its first step, whose note is "26.1 → 26.2 available".
        let focused = TrackerFixtures.wiki.replacingOccurrences(of: #""current": 1"#, with: #""current": 0"#)
        let tracker = try XCTUnwrap(read(#"{"tracker": \#(focused)}"#).document.tracker)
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
    /// What each alarm is, as AlarmKit lists it; one not named is sounding.
    var states: [UUID: TimerStatus.State] = [:]
    private var seen: Set<UUID> = []
    func sounds(_ id: UUID) { seen.insert(id) }
    var duringAgain: (@MainActor () async -> Void)?

    private struct Granted: Authorizer {
        let name = "Alarms"
        func access() async -> Access { .granted }
        func request() async -> Bool { true }
    }

    var authorizer: any Authorizer { Granted() }
    func schedule(id: UUID, plan: TimerPlan) async throws {}
    func alarms() async throws -> [TimerStatus] { seen.map { TimerStatus(id: $0, state: states[$0] ?? .sounding) } }
    func pause(id: UUID) async throws {}
    func resume(id: UUID) async throws {}
    func again(id: UUID) async throws {
        if refuses { throw CocoaError(.featureUnsupported) }
        agains += 1
        states[id] = .counting
        await duringAgain?()
    }
    func stop(id: UUID) async throws {}
    func cancel(id: UUID) async throws {}
}

/// What a test's closures saw, kept on the main actor.
@MainActor
private final class Seen {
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
    private func own(_ alarms: CardAlarms) -> @MainActor (UUID) async -> Void {
        TimerPresses.ownPress(records: records, scheduler: alarms, store: store, drain: nil, landed: nil)
    }

    private func told(_ id: UUID, words: String? = "the other side", again: TimeInterval = 180, _ alarms: CardAlarms) throws {
        try store.open(files: false)
        let login = try XCTUnwrap(store.door()?.login)
        try records.write(.init(label: "Stretch", span: 180, again: again, tell: words, second: "Again", login: login), for: id)
        alarms.sounds(id)
    }

    func testAgainStartsTheCountdownAndKeepsItsTurnOnce() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        try told(id, alarms)
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: own(alarms))
        XCTAssertEqual(alarms.agains, 1)
        let shares = store.shares()
        XCTAssertEqual(shares.count, 1)
        let text = shares.first.flatMap { ShareInbox.text($0, path: nil) }
        XCTAssertTrue(text?.hasSuffix("\nthe other side") == true, text ?? "nil")
        // AlarmKit's intent for the same press, arriving after: an echo.
        let late = await intent(id, alarms)
        XCTAssertEqual(late, .echo)
        XCTAssertEqual(store.shares().count, 1)
    }

    func testAnIntentDuringTheCountdownKeepsTheTurnAndTheAppKeepsNone() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        try told(id, alarms)
        let seen = Seen()
        alarms.duringAgain = { [unowned self] in seen.during = await self.intent(id, alarms) }
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: own(alarms))
        XCTAssertEqual(alarms.agains, 1)
        if case .kept? = seen.during {} else { XCTFail("the intent kept no turn: \(String(describing: seen.during))") }
        XCTAssertEqual(store.shares().count, 1, "the app kept a second turn")
    }

    /// A second press while the first's call runs (a double tap landing twice) is the same press.
    func testAPressDuringTheLastOnesCallIsThatPress() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        try told(id, alarms)
        alarms.duringAgain = { [unowned self, records] in
            try? await TimerPresses.again(id, records: records, scheduler: alarms, tell: self.own(alarms))
        }
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: own(alarms))
        XCTAssertEqual(alarms.agains, 1)
        XCTAssertEqual(store.shares().count, 1)
    }

    /// The echo window ends before the next countdown can sound, so the person's own press of the
    /// alert's Again then, however short the span, is their turn.
    func testTheNextSoundingsOwnPressIsATurn() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        try told(id, again: 1, alarms)
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: own(alarms))
        XCTAssertEqual(store.shares().count, 1)
        try await Task.sleep(for: .milliseconds(700))
        if case .kept = await intent(id, alarms) {} else { XCTFail("the person's press after the next sounding was taken for an echo") }
        XCTAssertEqual(store.shares().count, 2)
    }

    func testAgainOnAnAlarmNotSoundingDoesNothing() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        try told(id, alarms)
        alarms.states[id] = .counting
        try await TimerPresses.again(id, records: records, scheduler: alarms, tell: own(alarms))
        XCTAssertEqual(alarms.agains, 0)
        XCTAssertTrue(store.shares().isEmpty)
        // And leaves the person's own press of the alert, when it sounds, theirs.
        alarms.states[id] = .sounding
        if case .kept = await intent(id, alarms) {} else { XCTFail("the person's own press was taken for an echo") }
    }

    func testAnAgainWithNoWordsOrRefusedTellsNothing() async throws {
        let quiet = UUID()
        let alarms = CardAlarms()
        try told(quiet, words: nil, alarms)
        try await TimerPresses.again(quiet, records: records, scheduler: alarms, tell: own(alarms))
        XCTAssertEqual(alarms.agains, 1)
        XCTAssertTrue(store.shares().isEmpty)

        let refused = UUID()
        try told(refused, alarms)
        alarms.refuses = true
        do {
            try await TimerPresses.again(refused, records: records, scheduler: alarms, tell: own(alarms))
            XCTFail("a refused countdown was taken")
        } catch {}
        XCTAssertTrue(store.shares().isEmpty)
        // With nothing made by the app, a press of the alert's own Again is the person's turn.
        alarms.refuses = false
        if case .kept = await intent(refused, alarms) {} else { XCTFail("the person's own press was taken for an echo") }
    }

    /// The widget's button reaches the same path.
    func testTheControlRunsAgain() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        try told(id, words: nil, alarms)
        await TimerControls.act(id, .again, scheduler: alarms, records: records)
        XCTAssertEqual(alarms.agains, 1)
    }
}
