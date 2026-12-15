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

/// AlarmKit's alarms as a press of the card meets them: `again` counts, and the list says what
/// each alarm is doing.
private final class CardAlarms: AlarmScheduler, @unchecked Sendable {
    private struct Granted: Authorizer {
        let name = "Alarms"
        func access() async -> Access { .granted }
        func request() async -> Bool { true }
    }

    private let lock = NSLock()
    private var _agains = 0
    private var states: [UUID: TimerStatus.State] = [:]
    var refuses = false

    var agains: Int { lock.withLock { _agains } }
    func holds(_ id: UUID, _ state: TimerStatus.State) { lock.withLock { states[id] = state } }

    var authorizer: any Authorizer { Granted() }
    func schedule(id: UUID, plan: TimerPlan) async throws {}
    func alarms() async throws -> [TimerStatus] { lock.withLock { states.map { TimerStatus(id: $0.key, state: $0.value) } } }
    func pause(id: UUID) async throws {}
    func resume(id: UUID) async throws {}
    func again(id: UUID) async throws {
        if refuses { throw CocoaError(.featureUnsupported) }
        lock.withLock {
            _agains += 1
            states[id] = .counting
        }
    }
    func stop(id: UUID) async throws {}
    func cancel(id: UUID) async throws {}
}

/// The card's Again is `topo timer again`: AlarmKit's next countdown on a sounding alarm, reached
/// through the card's `TimerControlIntent`, and no turn of the app's own.
@MainActor
final class WatchAgainTests: XCTestCase {
    private var root: URL!
    private var records: TimerRecords { TimerRecords(folder: root.appendingPathComponent("Timers")) }
    private var store: ShareStore { ShareStore(folder: root.appendingPathComponent("Shares")) }
    private var kept: (@MainActor (UUID, TimerAction) async -> Void)?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("watch-again-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        kept = TimerIntents.control
    }

    override func tearDown() async throws {
        TimerIntents.control = kept
        try? FileManager.default.removeItem(at: root)
    }

    /// The card's button, as the system runs it.
    private func press(_ id: UUID, _ alarms: CardAlarms) async throws {
        TimerIntents.control = { [records] in await TimerControls.act($0, $1, scheduler: alarms, records: records) }
        _ = try await TimerControlIntent(alarm: id, action: .again).perform()
    }

    func testTheCardsAgainStartsTheNextCountdownOfASoundingAlarm() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        alarms.holds(id, .sounding)
        try await press(id, alarms)
        XCTAssertEqual(alarms.agains, 1)
        // A second tap on a card not yet redrawn finds it counting, and starts nothing more.
        try await press(id, alarms)
        XCTAssertEqual(alarms.agains, 1)
    }

    func testAgainOnAnAlarmNotSoundingOrRefusedDoesNothing() async throws {
        let id = UUID()
        let alarms = CardAlarms()
        for state in [TimerStatus.State.counting, .paused, .set] {
            alarms.holds(id, state)
            try await press(id, alarms)
        }
        try await press(UUID(), alarms)
        XCTAssertEqual(alarms.agains, 0)
        alarms.holds(id, .sounding)
        alarms.refuses = true
        try await press(id, alarms)
        XCTAssertEqual(alarms.agains, 0)
    }

    /// A timer whose second button also tells Topo: the card's Again keeps no turn itself, so
    /// whatever turn comes is the second button's intent's, as for `topo timer again`.
    func testAgainKeepsNoTurnOfItsOwn() async throws {
        let id = UUID()
        try store.open(files: false)
        let login = try XCTUnwrap(store.door()?.login)
        try records.write(.init(label: "Stretch", span: 180, again: 180, tell: "the other side", second: "Again", login: login), for: id)
        let alarms = CardAlarms()
        alarms.holds(id, .sounding)
        try await press(id, alarms)
        XCTAssertEqual(alarms.agains, 1)
        XCTAssertTrue(store.shares().isEmpty)
    }
}
