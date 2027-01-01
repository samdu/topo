import Foundation
import SwiftUI
import TopoAuth
import TopoCore
import TopoCoreTesting
import TopoTools
import TopoTurn
import XCTest

@testable import Topo

/// A Live Activity's buttons (#1137): read in the two regions ActivityKit runs one in, kept apart
/// from the activity for their taps, and run by the widgets' own path. The Review Focus: a turn
/// tapped as the activity is taken down is sent, an old drawing's tap runs nothing, a sensitive run
/// waits for the unlock, and a failed run is seen.
@MainActor
final class ActivityButtonTests: XCTestCase {
    private var folder: URL!
    private var host: FakeActivityHost!
    private var clock: FakeClock!
    private var keeper: ActivityKeeper!
    private var login: LoginLife!
    private let notify = CountingTool("notify")
    private let calendar = CountingTool("calendar")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("activity-buttons-\(UUID().uuidString)")
        host = FakeActivityHost()
        clock = FakeClock()
        login = LoginLife()
        keeper = ActivityKeeper(host: host, fetcher: FakeTrackerFetcher([]), sleep: { [clock] in try await clock!.sleep($0) },
                                now: { [clock] in clock!.date }, login: login)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var store: SurfaceStore { SurfaceStore(folder: folder) }
    private let slot = ActivitySlot.stored("tea")

    private func tool(judging tools: [any Tool] = [], store: SurfaceStore?) -> ActivityTool {
        ActivityTool(host: { [host] in host! }, keeper: { [keeper] in keeper! }, fetcher: FakeTrackerFetcher([]),
                     now: { [clock] in clock!.date }, judge: WidgetRunJudge(tools: { tools }), store: { store },
                     canvas: { .chat(screenWidth: 393, scale: 1) })
    }

    private func run(_ arguments: [String], judging tools: [any Tool] = []) async -> ToolReply {
        let tool = tool(judging: tools, store: store)
        return await ToolCall.$context.withValue(login.epoch) { await tool.run(arguments) }
    }

    private func actions(_ tools: [any Tool]) -> WidgetActions {
        let store = store, keeper = keeper!
        return WidgetActions(table: ToolTable(tools), store: { store }, reloader: reloader, bound: .seconds(5),
                             redraw: { slot in
                                 await keeper.mark(slot: slot) { store.failed(slot: ActivitySlot.stored(slot), revision: $0) }
                             }, login: login)
    }

    private var reloads: [String] = []
    private var reloader: SurfaceReloader {
        SurfaceReloader(reloadKind: { [unowned self] in reloads.append($0) }, reloadEverything: {}, schedule: { _, body in body() })
    }

    private func document(_ action: String, label: String = "Go", id: String = "go", extra: String = "") -> String {
        """
        {\(extra)"families": {"lockScreen": {"kind": "hstack", "children": [{"kind": "text", "text": "Tea"},
          {"kind": "button", "id": "\(id)", "label": "\(label)", "action": \(action)}]}}}
        """
    }

    private let turn = #"{"kind": "turn", "say": "poured"}"#
    private func runs(_ argv: String...) -> String { #"{"kind": "run", "topo": [\#(argv.map { "\"\($0)\"" }.joined(separator: ", "))]}"# }

    private func revision(_ index: Int = 0) throws -> Int { try XCTUnwrap(host.records[index].state.revision, "the activity carries no revision") }

    // MARK: Reading

    func testButtonsAreReadWhereActivityKitRunsThem() throws {
        let button = #"{"kind": "button", "id": "go", "label": "Go", "action": {"kind": "run", "topo": ["notify", "x"]}}"#
        let regions = ActivityRegion.allCases.map { #""\#($0.rawValue)": {"kind": "vstack", "children": [{"kind": "text", "text": "Tea"}, \#(button)]}"# }
        let reading = ActivityDocument.read("{\"families\": {\(regions.joined(separator: ", "))}}", now: clock.date)
        for region in ActivityRegion.allCases {
            var held = false
            reading.document.regions[region]?.walk { if $0.control != nil { held = true } }
            XCTAssertEqual(held, region == .lockScreen || region == .islandExpanded, region.rawValue)
        }
        XCTAssertEqual(reading.notes.count, 4, "\(reading.notes)")
        XCTAssertTrue(reading.notes.allSatisfy { $0.contains("lockScreen and islandExpanded draw buttons") }, "\(reading.notes)")
        // The extension reads the kept layout with the same reader.
        XCTAssertEqual(ActivityLayout.read(reading.document.layout.text), reading.document.layout)
    }

    func testAToggleAndALinkAreRefusedAndTheRestStands() throws {
        let reading = ActivityDocument.read("""
        {"families": {"lockScreen": {"kind": "vstack", "children": [{"kind": "text", "text": "Tea"},
          {"kind": "toggle", "id": "t", "label": "T", "on": true, "action": {"kind": "open"}},
          {"kind": "link", "id": "l", "label": "L", "action": {"kind": "open"}}]}}}
        """, now: clock.date)
        XCTAssertEqual(reading.document.layout.buttons.count, 0)
        XCTAssertEqual(reading.notes.count, 2, "\(reading.notes)")
        XCTAssertTrue(reading.notes.allSatisfy { $0.contains("no control but a button") }, "\(reading.notes)")
    }

    /// The watch and CarPlay draw the lock screen's tree when an activity has no small one, and run
    /// no button from it.
    func testTheSmallFamilyDrawsTheLockScreensTreeWithoutItsButtons() throws {
        func layout(_ tree: String) -> ActivityLayout {
            ActivityDocument.read("{\"families\": {\"lockScreen\": \(tree)}}", now: clock.date).document.layout
        }
        let button = #"{"kind": "button", "id": "go", "label": "Go", "action": {"kind": "open"}}"#
        let text = #"{"kind": "text", "text": "Tea"}"#
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout(button), card: nil), .mark)
        XCTAssertEqual(ActivityRegionView.source(.small, layout: layout(#"{"kind": "vstack", "children": [\#(button)]}"#), card: nil), .mark)
        let both = layout(#"{"kind": "vstack", "children": [\#(text), \#(button)]}"#)
        XCTAssertEqual(ActivityRegionView.source(.small, layout: both, card: nil), .tree(.lockScreen))
        func drawn(_ region: ActivityRegion, _ layout: ActivityLayout) throws -> [UInt8] {
            let renderer = ImageRenderer(content: ActivityPresentation(region: region, slot: "tea", state: ActivityState(layout: layout.text))
                .frame(width: 184, height: 80))
            return WidgetSnapshotTests.pixels(try XCTUnwrap(renderer.cgImage))
        }
        let bare = layout(#"{"kind": "vstack", "children": [\#(text)]}"#)
        XCTAssertEqual(try drawn(.small, both), try drawn(.small, bare), "the watch's card drew the button")
        XCTAssertNotEqual(try drawn(.lockScreen, both), try drawn(.lockScreen, bare), "the lock screen drew no button")
    }

    // MARK: Keeping

    func testAStartKeepsWhatItsButtonsDo() async throws {
        let reply = await run(["start", "tea", document(turn)])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        let kept = try XCTUnwrap(store.read(slot: slot)?.document)
        XCTAssertEqual(kept.revision, try revision())
        XCTAssertEqual(kept.controls["go"]?.action, .turn(say: "poured"))
        XCTAssertEqual(store.slots(), [], "an activity's buttons are listed as a widget")
    }

    func testAnUpdateMovesTheRevisionOnlyWhenATapDoesSomethingElse() async throws {
        _ = await run(["start", "tea", document(turn)])
        let first = try revision()
        _ = await run(["update", "A1", document(turn, label: "Poured it")])
        XCTAssertEqual(try revision(), first, "new words made the tap on the old ones stale")
        _ = await run(["update", "A1", #"{"tint": "primary"}"#])
        XCTAssertEqual(try revision(), first)
        _ = await run(["update", "A1", document(#"{"kind": "turn", "say": "again"}"#)])
        XCTAssertGreaterThan(try revision(), first)
        _ = await run(["update", "A1", #"{"families": {"lockScreen": {"kind": "text", "text": "Done"}}}"#])
        XCTAssertNil(host.records[0].state.revision)
        XCTAssertNil(store.read(slot: slot), "a withdrawn button's call was kept")
    }

    /// The host refuses a start (Topo is not on the screen): the ended activity still shown in the
    /// slot keeps its buttons, and a slot that had none is left with none.
    func testARefusedStartLeavesTheSlotsButtonsAsTheyWere() async throws {
        _ = await run(["start", "tea", document(turn)])
        let before = try XCTUnwrap(store.read(slot: slot)?.document)
        _ = await run(["end", "A1"])
        host.refusal = .notOnScreen
        for json in [document(#"{"kind": "turn", "say": "again"}"#), #"{"families": {"lockScreen": {"kind": "text", "text": "Tea"}}}"#] {
            let reply = await run(["start", "tea", json])
            XCTAssertNotEqual(reply.status, ToolReply.ok)
            XCTAssertEqual(store.read(slot: slot)?.document, before)
        }
        _ = await run(["start", "job", document(turn)])
        XCTAssertNil(store.read(slot: ActivitySlot.stored("job")))
        XCTAssertTrue(try store.recordCue(WidgetCueIntent(slot: slot, control: "go", revision: before.revision).cue()))
    }

    func testWithNowhereToKeepTheButtonsNothingStarts() async throws {
        let tool = tool(store: nil)
        let reply = await ToolCall.$context.withValue(login.epoch) { await tool.run(["start", "tea", document(turn)]) }
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertTrue(reply.text.contains("could not be kept"), reply.text)
        XCTAssertEqual(host.starts, 0)
    }

    func testARunItsToolRefusesOpensTopoAndASensitiveOneSaysItAsks() async throws {
        let refused = await run(["start", "tea", document(runs("nosuch", "x"))], judging: [notify])
        XCTAssertEqual(refused.status, ToolReply.refused, refused.text)
        XCTAssertTrue(refused.text.contains("note: go: its run names topo nosuch"), refused.text)
        XCTAssertEqual(store.read(slot: slot)?.document.controls["go"]?.action, .open)
        XCTAssertEqual(ActivityLayout.read(try XCTUnwrap(host.records[0].state.layout)).buttons["go"]?.action, .open)
        let asks = await run(["update", "A1", document(runs("calendar"))], judging: [calendar])
        XCTAssertEqual(asks.status, ToolReply.ok, asks.text)
        XCTAssertTrue(asks.text.contains("unlock: go: runs topo calendar"), asks.text)
    }

    /// A login that ends while a button's run is judged starts nothing under the next.
    func testALoginEndingWhileARunIsJudgedStartsNothing() async throws {
        let (login, store) = (login!, store)
        let tool = ActivityTool(host: { [host] in host! }, keeper: { [keeper] in keeper! }, fetcher: FakeTrackerFetcher([]),
                                now: { [clock] in clock!.date },
                                judge: WidgetRunJudge(tools: { await MainActor.run { login.end(); login.began() }; return [] }), store: { store },
                                canvas: { .chat(screenWidth: 393, scale: 1) })
        let reply = await ToolCall.$context.withValue(login.epoch) { await tool.run(["start", "tea", document(runs("notify", "x"))]) }
        XCTAssertEqual(reply.status, ToolReply.failed, reply.text)
        XCTAssertEqual(host.starts, 0)
        XCTAssertNil(store.read(slot: slot))
    }

    func testAStartClearsTheButtonsOfActivitiesNoLongerShown() async throws {
        _ = await run(["start", "tea", document(turn)])
        _ = await run(["start", "job", document(turn)])
        XCTAssertNotNil(store.read(slot: slot), "a running activity's buttons were taken")
        host.records.removeAll { $0.attributes.slot == "tea" }
        _ = await run(["start", "two", document(turn)])
        XCTAssertNil(store.read(slot: slot))
        XCTAssertNotNil(store.read(slot: ActivitySlot.stored("job")))
    }

    // MARK: Taps

    /// The tap that brings Topo forward is also what ends an activity past its `until`, before the
    /// harness has read the log and drained the cue.
    func testATurnTappedAsTheActivityIsTakenDownIsStillSent() async throws {
        let until = ToolDates.write(clock.date.addingTimeInterval(60))
        _ = await run(["start", "tea", document(turn, extra: "\"until\": \"\(until)\", ")])
        let cue = WidgetCueIntent(slot: slot, control: "go", revision: try revision()).cue()
        XCTAssertTrue(try store.recordCue(cue), "the tap was not kept")
        clock.advance(120)
        await keeper.resume()
        host.records = []
        let harness = harness()
        let store = store
        let cues = WidgetCues(harness: harness, store: { store }, reloader: reloader, changed: { _, _ in })
        await cues.drain()
        await cues.drain()
        XCTAssertEqual(harness.owed.map(\.text), ["activity tea: poured"])
        XCTAssertEqual(store.cues(), [])
        XCTAssertEqual(reloads, [], "an activity's tap asked for the widgets again")
    }

    /// The tap that opens Topo also has it apply what a hub posted, which may take the button away
    /// before the cue is drained; the slot may be started again before it, too.
    func testATurnTappedBeforeItsButtonIsTakenAwayIsSentOnce() async throws {
        for (index, last) in [#"{"families": {"lockScreen": {"kind": "text", "text": "Done"}}}"#, document(#"{"kind": "turn", "say": "again"}"#)].enumerated() {
            _ = await run(["start", "tea", document(turn)])
            let id = host.records[index].id
            let cue = WidgetCueIntent(slot: slot, control: "go", revision: try revision(index)).cue()
            XCTAssertTrue(try store.recordCue(cue))
            _ = await run(["update", id, last])
            XCTAssertFalse(try store.recordCue(WidgetCueIntent(slot: slot, control: "go", revision: cue.revision).cue()), "an old drawing's tap was kept")
            _ = await run(["end", id])
            let harness = harness(), store = store
            let cues = WidgetCues(harness: harness, store: { store }, reloader: reloader, changed: { _, _ in })
            await cues.drain()
            await cues.drain()
            XCTAssertEqual(harness.owed.map(\.text), ["activity tea: poured"])
            XCTAssertEqual(store.cues(), [])
        }
        XCTAssertEqual(store.taps().map(\.status), ["cued", "cued"])
    }

    /// Words in a cue are the store's own reading of an activity's button, whoever hands them in, and
    /// go with the login they were tapped under.
    func testACuesWordsAreTheStoresAndItsLogins() async throws {
        _ = await run(["start", "tea", document(turn)])
        var cue = WidgetCueIntent(slot: slot, control: "go", revision: try revision()).cue()
        cue.words = "activity tea: something else"
        XCTAssertTrue(try store.recordCue(cue))
        XCTAssertEqual(store.cues().map(\.words), ["activity tea: poured"])
        let kept = try XCTUnwrap(store.cues().first)
        let url = try XCTUnwrap(URL(string: "topo://cue?slot=\(slot)&control=go&revision=\(cue.revision)&words=mine"))
        XCTAssertNil(try XCTUnwrap(WidgetURL.cue(from: url)).words)

        try store.removeEverything()
        XCTAssertEqual(store.cues(), [], "a sign-out left a tap")
        // One that reached the file all the same, and one for a widget's slot.
        var widgets = kept
        (widgets.nonce, widgets.slot, widgets.revision) = ("w", "main", 1_000)
        try store.appendCue(kept)
        try store.appendCue(widgets)
        let harness = harness(), store = store
        await WidgetCues(harness: harness, store: { store }, reloader: reloader, changed: { _, _ in }).drain()
        XCTAssertEqual(harness.owed.map(\.text), [], "an earlier login's tap was sent")
        XCTAssertEqual(store.cues(), [])
    }

    /// Any page can open a `topo://` URL. One naming an activity's button, at its revision, sends
    /// no turn: the button's tap is its intent.
    func testACueURLNamingAnActivitysButtonSendsNothing() async throws {
        _ = await run(["start", "tea", document(turn)])
        let revision = try revision(), harness = harness(), store = store
        XCTAssertNotNil(store.read(slot: slot)?.document.turn(slot: slot, control: "go", turningOn: nil))
        await harness.refresh()
        await WidgetCues(harness: harness, store: { store }, reloader: reloader, changed: { _, _ in })
            .open(WidgetURL.cue(slot: slot, control: "go", revision: revision))
        XCTAssertEqual(harness.owed.map(\.text), [])
        XCTAssertEqual(store.cues(), [])
    }

    /// Nor does one open the address an activity's button holds.
    func testAnOpenURLNamingAnActivitysButtonOpensNothing() async throws {
        _ = await run(["start", "tea", document(#"{"kind": "url", "url": "https://example.com"}"#)])
        let revision = try revision(), harness = harness(), store = store
        XCTAssertNotNil(store.read(slot: slot)?.document.url(control: "go"))
        var opened: [URL] = []
        await WidgetCues(harness: harness, store: { store }, reloader: reloader, changed: { _, _ in }, opener: { opened.append($0) })
            .open(WidgetURL.opening(slot: slot, control: "go", revision: revision))
        XCTAssertEqual(opened, [])
    }

    /// An open button's intent carries no revision a document has, so it leaves no cue.
    func testAnOpenButtonsTapLeavesNoCue() async throws {
        _ = await run(["start", "tea", document(#"{"kind": "open"}"#)])
        XCTAssertGreaterThan(try revision(), 0)
        XCTAssertFalse(try store.recordCue(WidgetCueIntent(slot: slot, control: "go", revision: 0).cue()))
        XCTAssertEqual(store.cues(), [])
    }

    func testARunTapRunsOnceAndAnOldDrawingsRunsNothing() async throws {
        _ = await run(["start", "tea", document(runs("notify", "one"))])
        let old = try revision()
        let actions = actions([notify])
        let outcome = await actions.tap(slot: slot, control: "go", revision: old, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(outcome, .background)
        XCTAssertEqual(notify.calls, [["one"]])
        _ = await run(["update", "A1", document(runs("notify", "two"))])
        _ = await actions.tap(slot: slot, control: "go", revision: old, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(notify.calls, [["one"]], "a tap on the old drawing ran the new call")
        let listed = await run(["taps", "tea"])
        XCTAssertTrue(listed.text.contains("| go | revision \(old) | run | 0"), listed.text)
        XCTAssertTrue(listed.text.contains("| stale"), listed.text)
        let other = await run(["taps", "job"])
        XCTAssertEqual(other.text, "no taps\n")
        XCTAssertEqual(reloads, [])
    }

    /// An activity that ended is still shown when its slot is started again: its button is not the
    /// new one's, though both do the same.
    func testAnEndedActivitysButtonRunsNothingOnceItsSlotIsStartedAgain() async throws {
        _ = await run(["start", "tea", document(runs("notify", "one"))])
        let old = try revision()
        _ = await run(["end", "A1"])
        _ = await run(["start", "tea", document(runs("notify", "one"))])
        XCTAssertGreaterThan(try revision(1), old)
        _ = await actions([notify]).tap(slot: slot, control: "go", revision: old, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(notify.calls, [])
        // Nor once it is started with no button, and then given the same one.
        let second = try revision(1)
        _ = await run(["end", "A2"])
        _ = await run(["start", "tea", #"{"families": {"lockScreen": {"kind": "text", "text": "Tea"}}}"#])
        _ = await actions([notify]).tap(slot: slot, control: "go", revision: second, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(notify.calls, [], "a button of an ended activity ran under one that has none")
        _ = await run(["update", "A3", document(runs("notify", "one"))])
        XCTAssertGreaterThan(try revision(2), second)
    }

    func testASensitiveRunWaitsForTheUnlock() async throws {
        _ = await run(["start", "tea", document(runs("calendar"))], judging: [calendar])
        let actions = actions([calendar])
        let locked = await actions.tap(slot: slot, control: "go", revision: try revision(), turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(locked, .again)
        XCTAssertEqual(calendar.calls, [], "a sensitive call ran before the phone was unlocked")
        XCTAssertEqual(store.taps(), [])
        _ = await actions.tap(slot: slot, control: "go", revision: try revision(), turningOn: nil, unlocked: true, inFront: false)
        XCTAssertEqual(calendar.calls.count, 1)
    }

    /// A failed run is marked on the activity itself, whose stale date stands, and the next that
    /// succeeds takes the mark off.
    func testAFailedRunIsMarkedOnTheActivityUntilOneSucceeds() async throws {
        let until = clock.date.addingTimeInterval(600)
        _ = await run(["start", "tea", document(runs("notify", "x"), extra: "\"until\": \"\(ToolDates.write(until))\", ")])
        let stale = host.records[0].stale
        XCTAssertNotNil(stale)
        let actions = actions([notify])
        host.records[0].stale = stale?.addingTimeInterval(-45)
        notify.reply = .failed("no\n")
        _ = await actions.tap(slot: slot, control: "go", revision: try revision(), turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(host.records[0].state.failed, ["go"])
        XCTAssertEqual(host.records[0].stale, stale?.addingTimeInterval(-45), "a tap moved the stale date")
        notify.reply = .ok("done\n")
        _ = await actions.tap(slot: slot, control: "go", revision: try revision(), turningOn: nil, unlocked: false, inFront: false)
        XCTAssertNil(host.records[0].state.failed)
        let updates = host.updates
        _ = await actions.tap(slot: slot, control: "go", revision: try revision(), turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(host.updates, updates, "a tap that changes no mark drew the activity again")
    }

    /// A failed run is marked however full the activity is: the room for every button's mark is kept
    /// when the document is taken, and one that would leave none is refused.
    func testTheFullestActivityHasRoomForItsFailureMarks() async throws {
        let ids = ["a", "b"].map { $0 + String(repeating: "x", count: 31) }
        func document(_ texts: Int, _ last: Int) -> String {
            let words = Array(repeating: 40, count: texts) + [last]
            let nodes = words.map { #"{"kind": "text", "text": "\#(String(repeating: "w", count: $0))"}"# }
                + ids.map { #"{"kind": "button", "id": "\#($0)", "label": "Go", "action": \#(runs("notify", "x"))}"# }
            return "{\"families\": {\"lockScreen\": {\"kind\": \"vstack\", \"children\": [\(nodes.joined(separator: ", "))]}}}"
        }
        let attributes = TopoActivityAttributes(slot: "tea", poll: nil, started: clock.date)
        func state(_ json: String) -> ActivityState {
            ActivityState(ActivityDocument.read(json, now: clock.date).document, tracker: nil)
        }
        func fits(_ json: String) -> Bool { ActivityPayload.fit(state(json), with: attributes).state != nil }
        let texts = try XCTUnwrap((1...55).last { fits(document($0, 1)) })
        XCTAssertLessThan(texts, 55, "the texts never fill the payload")
        // The longest last text that fits, or one text more when even the longest does.
        let last = try XCTUnwrap((1...60).last { fits(document(texts, $0)) })
        let over = last < 60 ? document(texts, last + 1) : document(texts + 1, 1)
        XCTAssertLessThan(ActivityPayload.bytes(attributes, state(over)), ActivityDocument.payloadLimit, "refused for more than its marks")
        let refused = await run(["start", "tea", over])
        XCTAssertEqual(refused.status, ToolReply.refused)
        XCTAssertTrue(host.records.isEmpty)

        let started = await run(["start", "tea", document(texts, last)])
        XCTAssertEqual(started.status, 0, started.text)
        notify.reply = .failed("no\n")
        let actions = actions([notify])
        for id in ids {
            _ = await actions.tap(slot: slot, control: id, revision: try revision(), turningOn: nil, unlocked: false, inFront: false)
        }
        XCTAssertEqual(host.records[0].state.failed, ids)
        XCTAssertLessThanOrEqual(ActivityPayload.bytes(host.records[0].attributes, host.records[0].state), ActivityDocument.payloadLimit)
    }

    /// A button may end the activity it is on: its call carries the login, as the guest's does.
    func testAButtonEndsItsOwnActivity() async throws {
        _ = await run(["start", "tea", document(turn)])
        _ = await run(["update", "A1", document(runs("activity", "end", "A1", "--dismiss", "now"))])
        let actions = actions([tool(store: store)])
        _ = await actions.tap(slot: slot, control: "go", revision: try revision(), turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(store.taps().map(\.status), ["0"])
        XCTAssertEqual(host.ends, [.end(id: "A1", state: nil, dismissal: .now)])
    }

    // MARK: -

    private func harness() -> Harness {
        let name = "topo.tests.activity-buttons.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return Harness(database: InMemoryRecordDatabase(), device: DeviceID("phone"), ensureZone: { throw Unexpected() },
                       defaults: UserDefaults(suiteName: name)!, brain: guestBrain(over: NoTransport()), leaseSleep: parked,
                       pause: { _ in throw CancellationError() })
    }
}

private struct NoTransport: Transport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
    }
}

private struct Unexpected: Error {}

private let parked: @Sendable (TimeInterval) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }
