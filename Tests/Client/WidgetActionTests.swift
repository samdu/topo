import Foundation
import HomeKit
import TopoTools
import WidgetKit
import XCTest

@testable import Topo

/// A tool the test scripts: what it answers, how long it takes, and whether it checks for
/// cancellation before its effect. It counts every call and every effect.
private final class CountingTool: Tool, @unchecked Sendable {
    let name: String
    let summary = "a tool the test counts"
    let usage = "anything"
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var _effects = 0
    var reply = ToolReply.ok("done\n")
    var delay: Duration?
    var calls: [[String]] { lock.withLock { _calls } }
    var effects: Int { lock.withLock { _effects } }

    init(_ name: String) { self.name = name }

    func run(_ arguments: [String]) async -> ToolReply {
        lock.withLock { _calls.append(arguments) }
        if let delay {
            try? await Task.sleep(for: delay)
            // What every phone tool does before its write (`HomeAccess.write`, `NotifyTool`).
            if Task.isCancelled { return PhoneTool.late }
        }
        lock.withLock { _effects += 1 }
        return reply
    }
}

/// A permission never asked for, which the prompt grants, counting its prompts.
private final class Undetermined: Authorizer, @unchecked Sendable {
    let name = "Alarms"
    private let lock = NSLock()
    private var granted = false
    private var _prompts = 0
    var prompts: Int { lock.withLock { _prompts } }
    func access() async -> Access { lock.withLock { granted ? .granted : .undetermined } }
    func request() async -> Bool { lock.withLock { _prompts += 1; granted = true }; return true }
}

/// `timer` as AlarmKit's first start makes it: the permission asked for through the broker,
/// then the effect.
private final class AskingTool: Tool, @unchecked Sendable {
    let name = "timer"
    let summary = "a timer that needs a permission"
    let usage = "anything"
    let authorizer = Undetermined()
    let broker = PermissionBroker()
    private let lock = NSLock()
    private var _effects = 0
    var effects: Int { lock.withLock { _effects } }

    func run(_ arguments: [String]) async -> ToolReply {
        if let refusal = await broker.admit(authorizer) { return refusal }
        lock.withLock { _effects += 1 }
        return .ok("started\n")
    }
}

/// `home` whose `on` is slow and `off` quick, recording each effect as it lands.
private final class EffectTool: Tool, @unchecked Sendable {
    let name = "home"
    let summary = "a home whose on is slow"
    let usage = "anything"
    private let lock = NSLock()
    private var _effects: [String] = []
    private var _failing: Set<String> = []
    var effects: [String] { lock.withLock { _effects } }
    var failing: Set<String> {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }

    func run(_ arguments: [String]) async -> ToolReply {
        let state = arguments.last ?? ""
        try? await Task.sleep(for: state == "on" ? .milliseconds(300) : .milliseconds(10))
        if failing.contains(state) { return ToolReply(status: ToolReply.denied, text: "topo: HomeKit is not allowed\n") }
        lock.withLock { _effects.append(state) }
        return .ok("done\n")
    }
}

/// A loaded home with a lock, a scene that unlocks it and one holding an action that cannot be
/// read, recording what it was asked to do.
@MainActor
private final class LockedHome: HomeStore {
    var authorization: HMHomeManagerAuthorizationStatus = []
    var changed: (@MainActor (HomeChange) -> Void)?
    var records: [HomeRecord] = []
    private(set) var writes: [String] = []
    private(set) var scenesRun: [String] = []
    func homes() -> [HomeRecord] { records }
    func read(_ characteristic: String) async throws -> HomeValue? { nil }
    func write(_ value: HomeValue, to characteristic: String) async throws { writes.append(characteristic) }
    func run(scene: String) async throws { scenesRun.append(scene) }

    static let house = HomeRecord(id: "H", name: "Home", primary: true, accessories: [
        HomeAccessory(id: "LOCK-1", name: "Front door", room: "Hall", category: "Door Lock", reachable: true, services: [
            HomeService(name: "Front door", kind: "Lock Mechanism", characteristics: [
                HomeCharacteristic(id: "LOCK-T", name: "lock", format: "uint8", readable: true, writable: true, minimum: nil,
                                   maximum: nil, step: nil, validValues: [0, 1], maxLength: nil, units: nil, value: nil,
                                   type: HMCharacteristicTypeTargetLockMechanismState),
            ]),
        ]),
    ], scenes: [HomeScene(id: "SC-LEAVE", name: "Leave", writes: [HMCharacteristicTypeTargetLockMechanismState]),
                HomeScene(id: "SC-LIGHTS", name: "Lights", writes: [HMCharacteristicTypePowerState]),
                HomeScene(id: "SC-ODD", name: "Odd", writes: [HMCharacteristicTypePowerState, HomeScene.unknownAction])])

    /// A `home` over this home, loaded as HomeKit would load it.
    static func tool() -> (LockedHome, HomeTool) {
        let fake = LockedHome()
        let access = HomeAccess {
            Task { @MainActor in
                fake.authorization = [.determined, .authorized]
                fake.changed?(.authorization)
                fake.records = [house]
                fake.changed?(.homes)
            }
            return fake
        }
        return (fake, HomeTool(home: access, authorizer: HomeAuthorizer(home: access), broker: PermissionBroker()))
    }
}

/// The forms a suite's `perform` was handed.
private final class Sent: @unchecked Sendable {
    private let lock = NSLock()
    private var _forms: [ControlRequest.Form] = []
    var forms: [ControlRequest.Form] { lock.withLock { _forms } }
    func add(_ form: ControlRequest.Form) { lock.withLock { _forms.append(form) } }
}

/// Review Focus 6 and 12: a `run` control's tap goes through `ToolService.bounded` once, answers
/// at the bound, does nothing after it, records a status and never a word the tool said, and a
/// tap on an old revision runs nothing.
@MainActor
final class WidgetActionTests: XCTestCase {
    private var folder: URL!
    private var reloads: [String] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-actions-\(UUID().uuidString)")
        reloads = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var store: SurfaceStore { SurfaceStore(folder: folder) }
    /// The slots whose record a tap owed a save.
    private var owedSaves: [String] = []

    private func actions(_ tools: [any Tool], bound: Duration = .seconds(5)) -> WidgetActions {
        let store = store
        let reloader = SurfaceReloader(reloadKind: { [unowned self] in reloads.append($0) }, reloadEverything: {},
                                       schedule: { _, body in body() })
        return WidgetActions(table: ToolTable(tools), store: { store }, reloader: reloader, bound: bound,
                             changed: { [unowned self] slot, control in owedSaves.append("\(slot)/\(control)") })
    }

    /// Writes a slot with one button running `argv`, as `topo widget set` would, and answers
    /// its revision.
    @discardableResult
    private func set(_ argv: [String], id: String = "go", kind: String = "button") throws -> Int {
        let words = argv.map { "\"\($0)\"" }.joined(separator: ", ")
        let text = #"{"families": {"systemSmall": {"kind": "\#(kind)", "id": "\#(id)", "label": "Go", "action": {"kind": "run", "topo": [\#(words)]}}}}"#
        let reading = WidgetDocument.read(text)
        XCTAssertEqual(reading.notes, [])
        return try store.write(reading.document, slot: "demo")
    }

    func testRunGoesThroughBounded() async throws {
        let notify = CountingTool("notify")
        let revision = try set(["notify", "Bins", "--in", "1h"])
        await actions([notify]).run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        XCTAssertEqual(notify.calls, [["Bins", "--in", "1h"]], "the table saw another call, or it more than once")
        XCTAssertEqual(store.taps().map(\.status), ["0"])
        XCTAssertEqual(reloads, [SurfaceStore.kind])
    }

    func testAToggleRunsWithItsNewState() async throws {
        let home = CountingTool("home")
        let revision = try set(["home", "set", "LAMP", "power"], kind: "toggle")
        await actions([home]).run(slot: "demo", control: "go", revision: revision, turningOn: true)
        XCTAssertEqual(home.calls, [["set", "LAMP", "power", "on"]])
    }

    /// A toggle's state is part of its slot's document, so its record, and the watch, follow a
    /// tap as they follow a write: each flip, and each put back after a failed run, owes that
    /// toggle's state, laid on the record as it is.
    func testAToggleTapOwesItsRecordASave() async throws {
        let home = CountingTool("home")
        home.reply = ToolReply(status: ToolReply.denied, text: "topo: HomeKit is not allowed\n")
        let revision = try set(["home", "set", "LAMP", "power"], kind: "toggle")
        await actions([home]).run(slot: "demo", control: "go", revision: revision, turningOn: true)
        XCTAssertEqual(owedSaves, ["demo/go", "demo/go"], "a flip or a put-back owed the record nothing")
    }

    func testStalledToolAnswersAtBound() async throws {
        let notify = CountingTool("notify")
        notify.delay = .seconds(3600)
        let revision = try set(["notify", "Bins"])
        let started = ContinuousClock.now
        await actions([notify], bound: .milliseconds(200)).run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5), "the tap waited on the tool past its bound")
        XCTAssertEqual(store.taps().map(\.status), [String(ToolReply.timedOut)])
    }

    func testLateCancelDoesNothing() async throws {
        let notify = CountingTool("notify")
        notify.delay = .milliseconds(600)
        let revision = try set(["notify", "Bins"])
        await actions([notify], bound: .milliseconds(100)).run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        XCTAssertEqual(store.taps().map(\.status), [String(ToolReply.timedOut)])
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertEqual(notify.calls.count, 1)
        XCTAssertEqual(notify.effects, 0, "the tool took its effect after the bound had answered")
    }

    func testRunDeniedIsStatusNotSilence() async throws {
        let home = CountingTool("home")
        home.reply = ToolReply(status: ToolReply.denied, text: "topo: HomeKit is not allowed\n")
        let revision = try set(["home", "scene", "SC-1"])
        await actions([home]).run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        XCTAssertEqual(store.taps().map(\.status), [String(ToolReply.denied)])
        guard case .drawn(_, let context, _, _) = SurfaceProvider.surface(slot: "demo", family: .systemSmall, at: Date(), store: store) else {
            return XCTFail("the slot was not drawn")
        }
        XCTAssertEqual(context.failed, ["go"], "the next timeline does not mark the failed control")
    }

    func testTapsCarryNoOutput() async throws {
        let sentinel = "SENTINEL-\(UUID().uuidString)"
        let notify = CountingTool("notify")
        notify.reply = .ok("scheduled: \(sentinel)\n")
        let revision = try set(["notify", "Bins"])
        await actions([notify]).run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        let raw = try String(contentsOf: store.tapsURL, encoding: .utf8)
        XCTAssertFalse(raw.contains(sentinel), "a tool's words reached taps.jsonl")
        XCTAssertFalse(raw.contains("Bins"), "a call's argument reached taps.jsonl")
        XCTAssertEqual(store.taps().count, 1)
    }

    func testStaleRevisionRefused() async throws {
        let notify = CountingTool("notify")
        let reminders = CountingTool("reminders")
        let first = try set(["notify", "Bins"])
        // What the first render drew is a tap on `first`; the slot is set again, the id reused.
        try set(["reminders", "done", "R1"])
        await actions([notify, reminders]).run(slot: "demo", control: "go", revision: first, turningOn: nil)
        XCTAssertEqual(notify.calls, [])
        XCTAssertEqual(reminders.calls, [])
        XCTAssertEqual(store.taps().map(\.status), ["stale"])
        XCTAssertEqual(reloads, [SurfaceStore.kind], "a stale tap reloads the widget onto the slot as it is")
    }

    /// A sensitive call is run only on a tap that came through the system's unlock, whatever the
    /// document it is handed: here one whose `unlock` the reader would have set, handed past it
    /// with the flag off. A tap that did not come unlocked runs nothing and is made again in front.
    func testASensitiveRunWaitsForUnlock() async throws {
        let calendar = CountingTool("calendar")
        var document = WidgetDocument()
        document.revision = 4
        document.families[.systemSmall] = .control(WidgetControl(kind: .button, id: "go", label: [], action: .run(["calendar", "add", "x"])))
        let store = store
        let actions = WidgetActions(table: ToolTable([calendar]), store: { store },
                                    reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in }),
                                    read: { _, _ in document }, changed: { _, _ in })
        let locked = await actions.tap(slot: "demo", control: "go", revision: 4, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(locked, .again)
        XCTAssertEqual(calendar.calls, [], "the tap ran a sensitive call before the phone was unlocked")
        XCTAssertEqual(store.taps(), [], "a tap waiting on unlock was recorded")
        let unlocked = await actions.tap(slot: "demo", control: "go", revision: 4, turningOn: nil, unlocked: true, inFront: false)
        XCTAssertEqual(unlocked, .background)
        XCTAssertEqual(calendar.calls, [["add", "x"]])
        XCTAssertEqual(store.taps().map(\.status), ["0"])
    }

    /// Any call runs, whichever tool it names, with no allowlist: `topo timer 3m` from a button,
    /// straight away, with no unlock.
    func testAnyCallRunsStraightAway() async throws {
        let timer = CountingTool("timer")
        let revision = try set(["timer", "3m"])
        let outcome = await actions([timer]).tap(slot: "demo", control: "go", revision: revision, turningOn: nil,
                                                 unlocked: false, inFront: false)
        XCTAssertEqual(outcome, .background)
        XCTAssertEqual(timer.calls, [["3m"]])
        XCTAssertEqual(store.taps().map(\.status), ["0"])
    }

    /// A call that needs a permission never asked for asks nothing in the background: it does
    /// nothing, is recorded nowhere, and the tap is made again in front, where it asks and runs.
    func testACallThatNeedsAPromptIsMadeAgainInFront() async throws {
        let timer = AskingTool()
        let revision = try set(["timer", "3m"])
        let actions = actions([timer])
        let background = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(background, .again)
        XCTAssertEqual(timer.authorizer.prompts, 0, "a prompt was raised in the background")
        XCTAssertEqual(timer.effects, 0)
        XCTAssertEqual(store.taps(), [])
        let front = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: true, inFront: true)
        XCTAssertEqual(front, .background)
        XCTAssertEqual(timer.authorizer.prompts, 1)
        XCTAssertEqual(timer.effects, 1)
        XCTAssertEqual(store.taps().map(\.status), ["0"])
    }

    /// A call that puts something up on the screen (`files pick`, the phone's file picker) runs
    /// nothing in the background, even on a tap that came through the system's unlock, since
    /// nothing can show there: it is recorded nowhere and made again in front, where it runs.
    func testACallThatShowsSomethingIsMadeAgainInFront() async throws {
        let files = CountingTool("files")
        let revision = try set(["files", "pick"])
        let actions = actions([files])
        let background = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: true, inFront: false)
        XCTAssertEqual(background, .again)
        XCTAssertEqual(files.calls, [], "the picker's call ran in the background")
        XCTAssertEqual(store.taps(), [], "a tap waiting to come forward was recorded")
        let front = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: true, inFront: true)
        XCTAssertEqual(front, .background)
        XCTAssertEqual(files.calls, [["pick"]])
        XCTAssertEqual(store.taps().map(\.status), ["0"])
    }

    /// A toggle whose call waits on a prompt is put back as it was, so the tap made again in
    /// front turns it to the same state.
    func testAToggleWaitingOnAPromptIsPutBack() async throws {
        let timer = AskingTool()
        let revision = try set(["timer", "3m"], kind: "toggle")
        let actions = actions([timer])
        _ = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, false)
        _ = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: true, inFront: true)
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, true)
        XCTAssertEqual(timer.effects, 1)
    }

    /// A widget's request is the controls' (#283): made by `perform`, the form a toggle's state
    /// chose, only once unlocked, and recorded with its HTTP code and nothing it carried.
    func testAWidgetsRequestIsMadeOnceUnlocked() async throws {
        let text = #"{"families": {"systemSmall": {"kind": "button", "id": "go", "label": "Treat", "action": {"kind": "request", "method": "POST", "url": "http://homeassistant.local:8123/api/services/script/turn_on", "headers": {"Authorization": "${secret:ha}"}, "body": "{\"entity_id\": \"script.give_daphne_a_treat\"}"}}}}"#
        let reading = WidgetDocument.read(text)
        XCTAssertEqual(reading.notes, [])
        let revision = try store.write(reading.document, slot: "demo")
        let store = store
        let sent = Sent()
        var asked: [URL] = []
        let actions = WidgetActions(table: ToolTable([]), store: { store },
                                    reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in }),
                                    perform: { form in sent.add(form); return ControlRequest.Answer(status: 0, code: 200) },
                                    changed: { _, _ in }, askLocal: { asked.append($0) })
        let locked = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(locked, .again)
        XCTAssertEqual(sent.forms, [], "a request went before the phone was unlocked")
        let unlocked = await actions.tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: true, inFront: false)
        XCTAssertEqual(unlocked, .background)
        XCTAssertEqual(sent.forms.map(\.url), ["http://homeassistant.local:8123/api/services/script/turn_on"])
        XCTAssertEqual(sent.forms.first?.headers, [ControlRequest.Header(name: "Authorization", value: "${secret:ha}")],
                       "the document's form, its secret still a reference for perform to resolve")
        let tap = try XCTUnwrap(store.taps().last)
        XCTAssertEqual([tap.kind, tap.status], ["request", "0"])
        XCTAssertEqual(tap.code, 200)
        XCTAssertEqual(asked.map(\.host), ["homeassistant.local"], "a home-network host was not asked for")
    }

    /// A `url` button (#284) runs nothing and records nothing: the intent opens it with Topo in front.
    func testAURLIsHandedBackToOpen() async throws {
        let text = #"{"families": {"systemSmall": {"kind": "button", "id": "go", "label": "Podcasts", "action": {"kind": "url", "url": "shortcuts://run-shortcut?name=Play%20Podcasts"}}}}"#
        let revision = try store.write(WidgetDocument.read(text).document, slot: "demo")
        let outcome = await actions([]).tap(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: false, inFront: false)
        XCTAssertEqual(outcome, .open(URL(string: "shortcuts://run-shortcut?name=Play%20Podcasts")!))
        XCTAssertEqual(store.taps(), [])
    }

    /// Runs a lock's target set by id, a scene that unlocks the lock, a scene holding an action
    /// that cannot be read, and a lights scene through `table`, each from a widget's tap, and
    /// asserts the first three refused and only the lights run.
    private func assertRefusesLocks(_ table: ToolTable, _ fake: LockedHome, file: StaticString = #filePath, line: UInt = #line) async throws {
        let store = store
        let actions = WidgetActions(table: table, store: { store },
                                    reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in }),
                                    changed: { _, _ in })
        for argv in [["home", "set", "LOCK-1", "LOCK-T", "0"], ["home", "scene", "SC-LEAVE"], ["home", "scene", "SC-ODD"]] {
            let revision = try set(argv)
            await actions.run(slot: "demo", control: "go", revision: revision, turningOn: nil)
            XCTAssertEqual(store.taps().last?.status, String(ToolReply.refused), "\(argv) ran from a widget", file: file, line: line)
        }
        XCTAssertEqual(fake.writes, [], file: file, line: line)
        XCTAssertEqual(fake.scenesRun, [], file: file, line: line)
        let lights = try set(["home", "scene", "SC-LIGHTS"])
        await actions.run(slot: "demo", control: "go", revision: lights, turningOn: nil)
        XCTAssertEqual(fake.scenesRun, ["SC-LIGHTS"], "a scene that sets no lock is refused too", file: file, line: line)
    }

    /// The widgets' table (`WidgetActions.table`) refuses a lock's target named by id, a scene
    /// that unlocks it, and a scene it cannot read, at the tap: the reader passes all three,
    /// since only HomeKit's data says what they are.
    func testTheWidgetsTableRefusesALockAndASceneThatUnlocksOne() async throws {
        let (fake, home) = LockedHome.tool()
        try await assertRefusesLocks(WidgetActions.table([home]), fake)
    }

    /// A tap that came through the system's unlock runs on the guest's table as it is: the lock's
    /// target named by id is set, which the locked table refused.
    func testAnUnlockedTapSetsALock() async throws {
        let (fake, home) = LockedHome.tool()
        let store = store
        let actions = WidgetActions(table: WidgetActions.table([home]), unlocked: ToolTable([home]), store: { store },
                                    reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in }),
                                    changed: { _, _ in })
        let revision = try set(["home", "set", "LOCK-1", "LOCK-T", "0"])
        await actions.run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        XCTAssertEqual(fake.writes, [], "a lock was set on a tap that had not come unlocked")
        await actions.run(slot: "demo", control: "go", revision: revision, turningOn: nil, unlocked: true)
        XCTAssertEqual(fake.writes, ["LOCK-T"])
    }

    /// The handler the running app set at launch (`TopoApp.init`, which hosts this suite) runs
    /// its taps on the widgets' table: its `home` refuses what the widgets' does. It is run here
    /// over the fake home with the app's own refusals.
    func testTheAppsHandlerRunsOnTheWidgetsTable() async throws {
        let taps = try XCTUnwrap(WidgetIntents.handler as? WidgetTaps, "the app set no widget handler at launch")
        let appHome = try XCTUnwrap(taps.actions.table.tool(named: "home") as? HomeTool, "the app's widget table has no home")
        let (fake, home) = LockedHome.tool()
        var probe = home
        probe.refusing = appHome.refusing
        try await assertRefusesLocks(ToolTable([probe]), fake)
    }

    /// A toggle turns to the opposite of its stored state as each tap is handled, not of the
    /// state the tapped entry drew: two taps before any reload, both drawn off, are on and off.
    func testTwoToggleTapsBeforeAReloadAreOnThenOff() async throws {
        let home = CountingTool("home")
        home.delay = .milliseconds(200)
        let revision = try set(["home", "set", "LAMP", "power"], kind: "toggle")
        let actions = actions([home])
        async let first: Void = actions.run(slot: "demo", control: "go", revision: revision, turningOn: true)
        async let second: Void = actions.run(slot: "demo", control: "go", revision: revision, turningOn: true)
        _ = await (first, second)
        XCTAssertEqual(home.calls, [["set", "LAMP", "power", "on"], ["set", "LAMP", "power", "off"]])
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, false)
    }

    /// A toggle whose run failed is drawn as it was, so the next tap asks for the same state.
    func testAFailedToggleStaysAsItWas() async throws {
        let home = CountingTool("home")
        home.reply = ToolReply(status: ToolReply.denied, text: "topo: HomeKit is not allowed\n")
        let revision = try set(["home", "set", "LAMP", "power"], kind: "toggle")
        await actions([home]).run(slot: "demo", control: "go", revision: revision, turningOn: true)
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, false)
        XCTAssertEqual(store.read(slot: "demo")?.document.revision, revision, "a toggle's state moved the slot's revision")
        home.reply = .ok("done\n")
        await actions([home]).run(slot: "demo", control: "go", revision: revision, turningOn: true)
        XCTAssertEqual(home.calls.map(\.last), ["on", "on"])
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, true)
    }

    /// The drawn document's relevance reaches WidgetKit.
    func testRelevanceReachesTheTimeline() throws {
        let text = #"{"relevance": 1, "families": {"systemSmall": {"kind": "divider"}}}"#
        try store.write(WidgetDocument.read(text).document, slot: "demo")
        try store.write(WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "divider"}}}"#).document, slot: "plain")
        let timeline = SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: Date(), store: store)
        XCTAssertEqual(timeline.entries.first?.relevance?.score, 1)
        XCTAssertNil(SurfaceProvider.timeline(slot: "plain", family: .systemSmall, now: Date(), store: store).entries.first?.relevance)
    }

    /// Each entry's score is its own moment's, a step's that only scores included, and is offered to
    /// the stack until the next change, `until`, or `scoreHold` where neither is ahead.
    func testAnEntryCarriesItsMomentsScoreForAsLongAsItHolds() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> String { WidgetReader.dates.string(from: now + minutes * 60) }
        func document(_ until: String) -> String {
            #"""
            {"relevance": 0.2, \#(until)"families": {"systemSmall": {"kind": "text", "id": "t", "text": "a"}}, "timeline": [
              {"at": "\#(at(-10))", "relevance": 0.4}, {"at": "\#(at(10))", "relevance": 0.9},
              {"at": "\#(at(20))", "set": {"t": {"text": "b"}}}, {"at": "\#(at(30))", "relevance": 0.1}]}
            """#
        }
        func told(_ timeline: Timeline<SurfaceEntry>) -> [String] {
            timeline.entries.map { entry in
                "\(Int(entry.date.timeIntervalSince(now) / 60)): " + (entry.relevance.map { String(format: "%.1f for %.0f", $0.score, $0.duration / 60) } ?? "none")
            }
        }
        XCTAssertEqual(told(try timeline(document(""), now: now)), ["0: 0.4 for 10", "10: 0.9 for 20", "20: 0.9 for 10", "30: 0.1 for 1440"])
        // A step that only draws keeps the document's own score.
        XCTAssertEqual(told(try timeline(#"{"relevance": 0.5, "families": {"systemSmall": {"kind": "text", "id": "t", "text": "a"}}, "timeline": [{"at": "\#(at(10))", "set": {"t": {"text": "b"}}}]}"#, now: now)),
                       ["0: 0.5 for 1440", "10: 0.5 for 1440"])
        // `until`'s entry draws the default, which scores nothing here.
        XCTAssertEqual(told(try timeline(document(#""until": "\#(at(45))", "#), now: now)),
                       ["0: 0.4 for 10", "10: 0.9 for 20", "20: 0.9 for 10", "30: 0.1 for 15", "45: none"])
    }

    /// A fetched document's drawing has no steps, so the set document's own score holds and its
    /// steps' do not; until one is fetched the set document is drawn, and its steps score it.
    func testAPolledDrawingTakesNoStepsScore() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let set = WidgetDocument.read(#"{"relevance": 0.3, "families": {"systemSmall": {"kind": "divider"}}, "timeline": [{"at": "\#(WidgetReader.dates.string(from: now))", "relevance": 1}]}"#).document
        XCTAssertEqual(set.relevance(at: now), 1)
        let polled = WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "divider"}}}"#, from: .mind, polled: true).document
        XCTAssertEqual(SurfaceProvider.drawing(polled, over: set).relevance(at: now), 0.3)
        let unfetched = try timeline(#"{"poll": {"url": "https://example.com/n"}, "relevance": 0.2, "families": {"systemSmall": {"kind": "divider"}}, "timeline": [{"at": "\#(WidgetReader.dates.string(from: now + 600))", "relevance": 0.9}]}"#, now: now)
        XCTAssertEqual(unfetched.entries.map { $0.relevance?.score }, [0.2, 0.9])
    }

    /// A running mark is an entry every step, each drawing the caret at its own moment, up to the
    /// window's end; a document with none is one entry, read again only when the app reloads it.
    func testARunningMarkMovesTheCaretWithNoReload() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let to = now + 40 * 60
        let dates = WidgetReader.dates
        let text = #"{"families": {"systemSmall": {"kind": "progress", "value": 0.4, "mark": {"from": "\#(dates.string(from: now - 60 * 60))", "to": "\#(dates.string(from: to))"}}}}"#
        try store.write(WidgetDocument.read(text).document, slot: "demo")
        let timeline = SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: now, store: store)
        let steps = timeline.entries.map { $0.date.timeIntervalSince(now) / 60 }
        XCTAssertEqual(steps, [0, 5, 10, 15, 20, 25, 30, 35, 40])
        for entry in timeline.entries {
            guard case .drawn(_, let context, _, _) = entry.surface else { return XCTFail("not drawn") }
            XCTAssertEqual(context.now, entry.date)
        }

        try store.write(WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "progress", "value": 0.4}}}"#).document, slot: "plain")
        let plain = SurfaceProvider.timeline(slot: "plain", family: .systemSmall, now: now, store: store)
        XCTAssertEqual(plain.entries.count, 1)
    }

    /// A long window is made as far as the horizon, then the provider is asked again.
    func testALongMarkIsMadeAsFarAsTheHorizon() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = WidgetReader.dates
        let text = #"{"families": {"systemSmall": {"kind": "progress", "value": 0.6, "mark": {"from": "\#(dates.string(from: now - 86_400))", "to": "\#(dates.string(from: now + 3 * 86_400))"}}}}"#
        try store.write(WidgetDocument.read(text).document, slot: "demo")
        let timeline = SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: now, store: store)
        XCTAssertEqual(timeline.entries.count, Int(SurfaceProvider.markHorizon / SurfaceProvider.markStep) + 1)
        XCTAssertEqual(timeline.entries.last?.date, now + SurfaceProvider.markHorizon, "the horizon is an entry")
        XCTAssertEqual(timeline.policy, .after(now + SurfaceProvider.markHorizon))
    }

    /// A long window under a later `until` is asked again at the horizon, not at `until`, so the
    /// caret keeps moving past it; the `until` entry stands.
    func testALongMarkUnderALaterUntilIsAskedAgainAtTheHorizon() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = WidgetReader.dates
        let until = now + 86_400
        let text = #"{"until": "\#(dates.string(from: until))", "families": {"systemSmall": {"kind": "progress", "value": 0.6, "mark": {"from": "\#(dates.string(from: now - 86_400))", "to": "\#(dates.string(from: now + 3 * 86_400))"}}}}"#
        try store.write(WidgetDocument.read(text).document, slot: "demo")
        let timeline = SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: now, store: store)
        XCTAssertEqual(timeline.policy, .after(now + SurfaceProvider.markHorizon))
        XCTAssertEqual(timeline.entries.last?.date, until)
    }

    private func minutes(_ date: Date, past: String = "gone") -> String {
        #"{"kind": "text", "date": "\#(WidgetReader.fractionalDates.string(from: date))", "dateStyle": "minutes", "past": "\#(past)"}"#
    }

    /// What each entry of a timeline draws for its `minutes` texts, by its seconds from `now`.
    private func counted(_ timeline: Timeline<SurfaceEntry>, from now: Date) -> [String] {
        timeline.entries.map { entry in
            guard case .drawn(let node, let context, _, _) = entry.surface else { return "not drawn" }
            XCTAssertEqual(context.now, entry.date)
            var words: [String] = []
            node.walk { each in
                if case .text(let text) = each, text.dateStyle == .minutes, let date = text.date {
                    words.append(text.minutes(to: date, at: context.now))
                }
            }
            return "\(Int(entry.date.timeIntervalSince(now).rounded())): " + words.joined(separator: ", ")
        }
    }

    private func timeline(_ text: String, now: Date) throws -> Timeline<SurfaceEntry> {
        let reading = WidgetDocument.read(text)
        XCTAssertEqual(reading.notes, [])
        try store.write(reading.document, slot: "demo")
        return SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: now, store: store)
    }

    /// An entry at each moment a number changes, each time's own, the last at the last time; then
    /// nothing is left to count and the provider is not asked again.
    func testMinutesCountDownWithNoReload() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000.4)
        let one = try timeline(#"{"families": {"systemSmall": \#(minutes(Date(timeIntervalSince1970: 1_800_000_090)))}}"#, now: now)
        XCTAssertEqual(counted(one, from: now), ["0: 1", "30: 0", "90: gone"])
        XCTAssertEqual(one.policy, .never)

        // Three departures, one with minutes that turn at other seconds, inside a control's label.
        let whole = Date(timeIntervalSince1970: 1_800_000_000)
        let label = #"{"kind": "button", "id": "b", "label": [\#(minutes(whole + 100))], "action": {"kind": "open"}}"#
        let three = try timeline(#"{"families": {"systemSmall": {"kind": "hstack", "children": [\#(minutes(whole + 20)), \#(label), \#(minutes(whole + 140))]}}}"#, now: whole)
        XCTAssertEqual(counted(three, from: whole), ["0: 0, 1, 2", "20: gone, 1, 1", "40: gone, 0, 1", "80: gone, 0, 0", "100: gone, gone, 0",
                                                     "140: gone, gone, gone"])

        let past = try timeline(#"{"families": {"systemSmall": \#(minutes(whole - 60))}}"#, now: whole)
        XCTAssertEqual(counted(past, from: whole), ["0: gone"])
        XCTAssertEqual(past.policy, .never)
    }

    /// A time past the entries one timeline holds is asked again at the last of them, whatever
    /// mark or `until` runs later; an earlier `until` ends the count.
    func testMinutesPastTheirEntriesAreAskedAgain() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = WidgetReader.dates
        let far = minutes(now + 5 * 3600 + 30)
        let mark = #"{"kind": "progress", "value": 0.4, "mark": {"from": "\#(dates.string(from: now - 3600))", "to": "\#(dates.string(from: now + 4 * 3600))"}}"#
        let last = now + TimeInterval((SurfaceProvider.minuteEntries - 1) * 60 + 30) + WidgetNode.Text.instant
        let alone = try timeline(#"{"families": {"systemSmall": \#(far)}}"#, now: now)
        XCTAssertEqual(alone.entries.count, SurfaceProvider.minuteEntries + 1)
        XCTAssertEqual(alone.entries.last?.date, last)
        XCTAssertEqual(alone.policy, .after(last))

        // A caret and minutes together are cut to `entryLimit`, the entry now and the one at `until`
        // kept, and asked again at the last moment kept.
        let both = try timeline(#"{"until": "\#(dates.string(from: now + 86_400))", "families": {"systemSmall": {"kind": "vstack", "children": [\#(far), \#(mark)]}}}"#, now: now)
        XCTAssertEqual(both.entries.count, SurfaceProvider.entryLimit)
        XCTAssertEqual(both.entries.first?.date, now)
        XCTAssertEqual(both.entries.last?.date, now + 86_400, "the until entry was cut")
        let lastMoment = both.entries[both.entries.count - 2].date
        XCTAssertLessThan(lastMoment, last)
        XCTAssertEqual(both.policy, .after(lastMoment))
        XCTAssertEqual(both.entries.map(\.date), both.entries.map(\.date).sorted())
        XCTAssertEqual(Set(both.entries.map(\.date)).count, both.entries.count, "two entries at one moment")

        let cut = try timeline(#"{"until": "\#(dates.string(from: now + 130))", "families": {"systemSmall": \#(far)}}"#, now: now)
        XCTAssertEqual(cut.entries.map { $0.date.timeIntervalSince(now).rounded() }, [0, 30, 90, 130])
        XCTAssertEqual(cut.policy, .after(now + 130))
        let onAMinute = try timeline(#"{"until": "\#(dates.string(from: now + 90))", "families": {"systemSmall": \#(far)}}"#, now: now)
        XCTAssertEqual(onAMinute.entries.map { $0.date.timeIntervalSince(now).rounded() }, [0, 30, 90])
    }

    /// Four departures whose minutes fit in the entries (about 16 of 30) have every one of their
    /// minutes, each number right until the next entry; a date too far off to count takes no entries from them.
    func testEveryTimeThatFitsIsRightUntilTheNextEntry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let times = [100, 161, 222, 283].map { now + TimeInterval($0) }
        let far = #"{"kind": "text", "date": "1000000-01-01T00:00:17Z", "dateStyle": "minutes"}"#
        let texts = (times.map { minutes($0) } + [far]).joined(separator: ", ")
        let made = try timeline(#"{"families": {"systemSmall": {"kind": "vstack", "children": [\#(texts)]}}}"#, now: now)
        XCTAssertLessThan(made.entries.count, SurfaceProvider.minuteEntries)
        XCTAssertEqual(made.policy, .never)
        XCTAssertEqual(made.entries.last?.date, try XCTUnwrap(times.last) + WidgetNode.Text.instant)
        for (entry, next) in zip(made.entries, made.entries.dropFirst()) {
            XCTAssertLessThan(entry.date, next.date)
            let justBefore = next.date - 0.5
            for time in times where time > justBefore {
                let drawn = WidgetNode.Text().minutes(to: time, at: entry.date)
                XCTAssertEqual(drawn, String(Int(time.timeIntervalSince(justBefore) / 60)), "at \(entry.date.timeIntervalSince(now)) s")
            }
        }
    }

    /// The issue's large dashboard (#1015): two bars with running marks, two bus times counted in
    /// `minutes` and the house weather chart, 85 entries uncut, which the phone refused. Its
    /// timeline keeps to `entryLimit`, with every minute of both buses, and is asked again at the
    /// last entry kept, so the caret goes on. The reader takes it whole: its estimated archive
    /// (2.4 MB measured on the simulator at 32 entries) is within the budget with room for images.
    func testALargeDashboardsTimelineFitsChronodsArchive() throws {
        let reading = WidgetDocument.read(Self.dashboard)
        XCTAssertEqual(reading.notes, [])
        let large = try XCTUnwrap(reading.document.families[.systemLarge])
        XCTAssertLessThanOrEqual(WidgetArchive.estimate(large) + WidgetArchive.imageBudget, WidgetArchive.budget)
        try store.write(reading.document, slot: "dash")
        let now = try XCTUnwrap(WidgetReader.dates.date(from: "2026-12-18T06:50:30Z"))
        let timeline = SurfaceProvider.timeline(slot: "dash", family: .systemLarge, now: now, store: store)
        XCTAssertEqual(timeline.entries.count, SurfaceProvider.entryLimit)
        XCTAssertEqual(timeline.entries.first?.date, now)
        XCTAssertEqual(timeline.entries.map(\.date), timeline.entries.map(\.date).sorted())
        XCTAssertEqual(timeline.policy, .after(try XCTUnwrap(timeline.entries.last).date))
        guard case .drawn(let node, _, _, _) = try XCTUnwrap(timeline.entries.first).surface else { return XCTFail("not drawn") }
        let minutes = SurfaceProvider.minuteMoments(.drawn(node: node, context: WidgetContext(slot: "dash", revision: 1, family: .systemLarge),
                                                           tint: nil, tap: nil), after: now, before: .distantFuture)
        XCTAssertFalse(minutes.isEmpty)
        XCTAssertTrue(Set(minutes).isSubset(of: Set(timeline.entries.map(\.date))), "a bus's minute was cut")
    }

    static let dashboard = ##"{"version":1,"tint":"#0B1B2E","relevant":[{"place":"home"}],"families":{"systemLarge":{"kind":"vstack","spacing":10,"alignment":"leading","children":[{"kind":"vstack","spacing":2,"alignment":"leading","children":[{"kind":"hstack","children":[{"kind":"text","text":"Session","style":"caption","colour":"#E4F1F5"},{"kind":"spacer"},{"kind":"text","text":"no window open","style":"caption","colour":"#8DB0BE"}]},{"kind":"progress","value":0,"thickness":4,"track":"#FFFFFF22","colour":"#00A4BB"}]},{"kind":"vstack","spacing":2,"alignment":"leading","children":[{"kind":"hstack","children":[{"kind":"text","text":"Weekly \u00b7 all models","style":"caption","colour":"#E4F1F5"},{"kind":"spacer"},{"kind":"text","text":"20% \u00b7 resets in 5d 1h","style":"caption","colour":"#8DB0BE"}]},{"kind":"progress","value":0.2,"thickness":4,"track":"#FFFFFF22","colour":"#00A4BB","mark":{"from":"2026-12-16T08:00:00Z","to":"2026-12-23T08:00:00Z"}}]},{"kind":"vstack","spacing":2,"alignment":"leading","children":[{"kind":"hstack","children":[{"kind":"text","text":"Weekly \u00b7 Fable","style":"caption","colour":"#E4F1F5"},{"kind":"spacer"},{"kind":"text","text":"13%","style":"caption","colour":"#8DB0BE"}]},{"kind":"progress","value":0.13,"thickness":4,"track":"#FFFFFF22","colour":"#00A4BB","mark":{"from":"2026-12-16T08:00:00Z","to":"2026-12-23T08:00:00Z"}}]},{"kind":"hstack","alignment":"top","spacing":16,"children":[{"kind":"vstack","spacing":4,"alignment":"leading","children":[{"kind":"text","text":"DOWNTOWN","style":"caption2","weight":"semibold","colour":"#8DB0BE"},{"kind":"hstack","spacing":8,"alignment":"center","children":[{"kind":"zstack","children":[{"kind":"shape","shape":"capsule","colour":"#86a7ff","width":40,"height":20},{"kind":"text","text":"38","style":"caption","weight":"bold","colour":"#0b0e0b"}]},{"kind":"text","text":"","date":"2026-12-18T07:01:49Z","dateStyle":"minutes","past":"gone","style":"title3","weight":"bold","colour":"#E4F1F5"},{"kind":"text","text":", 44, 59","style":"callout","colour":"#8DB0BE"}]},{"kind":"hstack","spacing":8,"alignment":"center","children":[{"kind":"zstack","children":[{"kind":"shape","shape":"capsule","colour":"#ff7265","width":40,"height":20},{"kind":"text","text":"38R","style":"caption","weight":"bold","colour":"#0b0e0b"}]},{"kind":"text","text":"none soon","style":"callout","colour":"#8DB0BE"}]}]},{"kind":"vstack","spacing":4,"alignment":"leading","children":[{"kind":"text","text":"WEST","style":"caption2","weight":"semibold","colour":"#8DB0BE"},{"kind":"hstack","spacing":8,"alignment":"center","children":[{"kind":"zstack","children":[{"kind":"shape","shape":"capsule","colour":"#86a7ff","width":40,"height":20},{"kind":"text","text":"38","style":"caption","weight":"bold","colour":"#0b0e0b"}]},{"kind":"text","text":"","date":"2026-12-18T06:58:49Z","dateStyle":"minutes","past":"gone","style":"title3","weight":"bold","colour":"#E4F1F5"},{"kind":"text","text":", 19, 38","style":"callout","colour":"#8DB0BE"}]}]}]},{"kind":"text","text":"FEELS 44\u00b0 \u00b7 7\u00b0C  \u00b7  HIGH 55\u00b0 AT 15:00  \u00b7  LOW 40\u00b0","style":"caption2","weight":"semibold","colour":"#8DB0BE"},{"kind":"chart","band":{"points":[[6,35.2,47.3],[7,35.3,46.1],[8,37.5,45.9],[9,39.2,46.8],[10,41.7,47.8],[11,43.2,49.4],[12,43.8,52.2],[13,44.8,52.7],[14,45.0,53.6],[15,44.5,54.0],[16,45.5,52.9],[17,43.7,49.1],[18,42.2,47.8],[19,40.7,48.4],[20,39.7,49.0],[21,39.8,47.3],[22,39.3,47.6],[23,38.8,46.7]],"colour":"#AAB0AB57"},"series":[{"points":[[6,35.9],[7,35.8],[8,39.8],[9,44.0],[10,46.5],[11,49.7],[12,52.1],[13,53.3],[14,54.0],[15,56.7],[16,56.9],[17,52.2],[18,49.5],[19,45.5],[20,44.6],[21,45.1],[22,43.8],[23,42.4]],"colour":"#86a7ffCC","width":1},{"points":[[6,41.9],[7,44.2],[8,43.6],[9,45.0],[10,46.9],[11,47.9],[12,49.5],[13,53.2],[14,54.2],[15,55.3],[16,54.3],[17,50.2],[18,49.3],[19,46.3],[20,44.7],[21,44.0],[22,43.7],[22.816666666666666,43.9]],"colour":"#00b042","width":1.75},{"points":[[22.816666666666666,43.9],[23,44.0]],"colour":"#00b042","width":1.75,"dashed":true},{"points":[[7.316666666666666,33.7],[16.866666666666667,33.7]],"colour":"#8DB0BE","width":1.5}],"markers":[{"x":15,"y":55.3,"text":"55\u00b0","side":"above","colour":"#ff7265"},{"x":6,"y":41.9,"text":"42\u00b0","side":"below","colour":"#00d5b3"},{"x":22.816666666666666,"y":43.9,"text":"44\u00b0","side":"above","colour":"#00b042"}],"x":{"min":6,"max":24,"labels":[{"at":6,"text":"06"},{"at":12,"text":"12"},{"at":18,"text":"18"},{"at":24,"text":"24"}]},"y":{"min":32,"max":60}},{"kind":"hstack","spacing":6,"children":[{"kind":"button","id":"treat","label":[{"kind":"text","text":"Treat","style":"caption2"}],"action":{"kind":"request","method":"POST","url":"http://home.example.ts.net:8900/shortcut/treat?device=phone"}},{"kind":"button","id":"pause","label":[{"kind":"text","text":"Pause","style":"caption2"}],"action":{"kind":"request","method":"POST","url":"http://home.example.ts.net:8900/shortcut/play_pause?device=phone"}},{"kind":"button","id":"stretch","label":[{"kind":"text","text":"Stretch","style":"caption2"}],"action":{"kind":"run","topo":["timer","20s","Stretch","--again","same"]}},{"kind":"button","id":"normalise","label":[{"kind":"text","text":"Normalise","style":"caption2"}],"action":{"kind":"turn","say":"run the volume normaliser (the Home Assistant script)"}},{"kind":"button","id":"podcasts","label":[{"kind":"text","text":"Podcasts","style":"caption2"}],"action":{"kind":"url","url":"shortcuts://run-shortcut?name=Play%20Podcasts"}}]},{"kind":"hstack","children":[{"kind":"spacer"},{"kind":"link","id":"refresh","label":[{"kind":"text","text":"Updated","date":"2026-12-18T06:50:19Z","dateStyle":"relative","style":"caption2","colour":"#8DB0BE"},{"kind":"glyph","symbol":"arrow.clockwise","colour":"#8DB0BE","size":10}],"action":{"kind":"turn","say":"refresh the dashboard"}}]}]}}}"##

    /// More times than have entries of their own: an entry at each minute of the soonest three
    /// still ahead, a later one taking its place among them as each is gone.
    func testManyTimesKeepToTheSoonestsMinutes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let times = (0..<20).map { 70 + $0 * 61 }
        let many = times.map { minutes(now + TimeInterval($0)) }.joined(separator: ", ")
        let made = try timeline(#"{"families": {"systemSmall": {"kind": "vstack", "children": [\#(many)]}}}"#, now: now)
        // Told second by second, not by the provider's own steps.
        let expected = (1...3_000).filter { second in
            times.filter { $0 >= second }.prefix(3).contains { ($0 - second) % 60 == 0 }
        }.prefix(SurfaceProvider.minuteEntries)
        XCTAssertGreaterThan(try XCTUnwrap(expected.last), times[5], "no time is gone within the entries")
        XCTAssertEqual(made.entries.dropFirst().map { Int($0.date.timeIntervalSince(now).rounded()) }, Array(expected))
        XCTAssertEqual(made.policy, .after(try XCTUnwrap(made.entries.last).date))
    }

    /// The words of the one text a timeline's entry draws, in whatever stack holds it.
    private func words(_ entry: SurfaceEntry) -> String {
        guard case .drawn(let node, _, _, _) = entry.surface else { return "not drawn" }
        var found: [String] = []
        node.walk { if case .text(let text) = $0, text.id == "t" { found.append(text.text) } }
        return found.joined(separator: "|")
    }

    /// Every entry draws the step that holds at its own moment, a caret's and `until`'s included:
    /// the step already come at now, each later step from its own entry, which the timeline makes
    /// beside the caret's, and the default past `until`.
    func testEveryEntryDrawsTheStepAtItsMoment() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let dates = WidgetReader.dates
        func at(_ minutes: Double) -> String { dates.string(from: now + minutes * 60) }
        let text = #"""
        {"until": "\#(at(50))", "families": {"systemSmall": {"kind": "vstack", "children": [
          {"kind": "text", "id": "t", "text": "base"},
          {"kind": "progress", "value": 0.4, "mark": {"from": "\#(at(-60))", "to": "\#(at(120))"}}]}},
         "timeline": [{"at": "\#(at(-10))", "set": {"t": {"text": "a"}}},
                      {"at": "\#(at(12))", "set": {"t": {"text": "b"}}},
                      {"at": "\#(at(31))", "set": {"t": {"text": "c"}}},
                      {"at": "\#(at(49.5))", "set": {"t": {"text": "d"}}}]}
        """#
        try store.write(WidgetDocument.read(text).document, slot: "demo")
        let timeline = SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: now, store: store)
        let minutes = timeline.entries.map { $0.date.timeIntervalSince(now) / 60 }
        XCTAssertEqual(minutes, [0, 5, 10, 12, 15, 20, 25, 30, 31, 35, 40, 45, 49.5, 50])
        for entry in timeline.entries.dropLast() {
            let at = entry.date.timeIntervalSince(now) / 60
            let expected = at >= 49.5 ? "d" : at >= 31 ? "c" : at >= 12 ? "b" : "a"
            XCTAssertEqual(words(entry), expected, "at \(at) minutes")
            guard case .drawn(_, let context, _, _) = entry.surface else { return XCTFail("not drawn") }
            XCTAssertEqual(context.now, entry.date)
        }
        XCTAssertFalse(["base", "a", "b", "c", "d"].contains(words(try XCTUnwrap(timeline.entries.last))), "the slot's tree was drawn past until")
    }

    /// Steps past what one timeline holds are cut from the latest, the provider asked again at the
    /// last kept, and the timeline then made draws each later step at its own moment.
    func testStepsPastTheTimelineAreDrawnAfterAReload() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let steps = (1...40).map { #"{"at": "\#(WidgetReader.dates.string(from: now + Double($0) * 1800))", "set": {"t": {"text": "s\#($0)"}}}"# }
        let text = #"{"families": {"systemSmall": {"kind": "text", "id": "t", "text": "base"}}, "timeline": [\#(steps.joined(separator: ", "))]}"#
        let made = try timeline(text, now: now)
        XCTAssertEqual(made.entries.count, SurfaceProvider.entryLimit)
        let last = try XCTUnwrap(made.entries.last)
        XCTAssertEqual(made.policy, .after(last.date))
        XCTAssertEqual(made.entries.map(words), ["base"] + (1...31).map { "s\($0)" })
        let again = SurfaceProvider.timeline(slot: "demo", family: .systemSmall, now: last.date, store: store)
        XCTAssertEqual(again.entries.map(words), (31...40).map { "s\($0)" })
        XCTAssertEqual(again.policy, .never, "nothing moves after the last step")
    }

    /// A toggle's tap writes its slot's document again, and the steps and their ids stand in it.
    func testAToggleTapKeepsTheTimeline() async throws {
        let home = CountingTool("home")
        let text = #"{"families": {"systemSmall": {"kind": "vstack", "children": [{"kind": "toggle", "id": "go", "label": "Go", "action": {"kind": "run", "topo": ["home", "set", "LAMP", "power"]}}, {"kind": "text", "id": "t", "text": "base"}]}}, "timeline": [{"at": "2030-06-15T12:00:00Z", "set": {"t": {"text": "later"}}}]}"#
        let reading = WidgetDocument.read(text)
        XCTAssertEqual(reading.notes, [])
        let revision = try store.write(reading.document, slot: "demo")
        await actions([home]).run(slot: "demo", control: "go", revision: revision, turningOn: true)
        let kept = try XCTUnwrap(store.read(slot: "demo")?.document)
        XCTAssertEqual(kept.controls["go"]?.on, true)
        XCTAssertEqual(kept.steps, reading.document.steps)
    }

    /// A control's runs land in the order its taps were handled, whichever call is quicker, and a
    /// run that fails holds up none after it.
    func testAControlsRunsLandInTheOrderItsTapsWere() async throws {
        let home = EffectTool()
        let revision = try set(["home", "set", "LAMP", "power"], kind: "toggle")
        let actions = actions([home])
        // Two taps, answered within a deadline, so a chain that stalls fails rather than hangs.
        func twoTaps() async {
            let answered = expectation(description: "both taps answered")
            Task { @MainActor in
                async let first: Void = actions.run(slot: "demo", control: "go", revision: revision, turningOn: true)
                async let second: Void = actions.run(slot: "demo", control: "go", revision: revision, turningOn: true)
                _ = await (first, second)
                answered.fulfill()
            }
            await fulfillment(of: [answered], timeout: 10)
        }
        await twoTaps()
        XCTAssertEqual(home.effects, ["on", "off"], "the quicker off landed before the on tapped first")

        home.failing = ["on"]
        await twoTaps()
        XCTAssertEqual(home.effects, ["on", "off", "off"], "a failed run held up the tap after it")
        XCTAssertEqual(store.taps().suffix(2).map(\.status), [String(ToolReply.denied), "0"])
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, false)
    }

    /// A failed run puts a toggle back to its confirmed state — the last a run succeeded at, or
    /// the stored one before its taps began — not to the state its own tap flipped from.
    func testAFailedToggleGoesBackToItsConfirmedState() async throws {
        let home = EffectTool()
        let revision = try set(["home", "set", "LAMP", "power"], kind: "toggle")
        let actions = actions([home])
        func twoTaps() async {
            let answered = expectation(description: "both taps answered")
            Task { @MainActor in
                async let first: Void = actions.run(slot: "demo", control: "go", revision: revision, turningOn: true)
                async let second: Void = actions.run(slot: "demo", control: "go", revision: revision, turningOn: true)
                _ = await (first, second)
                answered.fulfill()
            }
            await fulfillment(of: [answered], timeout: 10)
        }
        home.failing = ["on", "off"]
        await twoTaps()
        XCTAssertEqual(home.effects, [])
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, false, "two failed taps left the switch on")

        home.failing = ["on"]
        await twoTaps()
        XCTAssertEqual(home.effects, ["off"])
        XCTAssertEqual(store.read(slot: "demo")?.document.controls["go"]?.on, false, "the switch is not at the second tap's state")
    }

    /// A control's failure is marked until that control runs again or the slot is written anew,
    /// however many other taps the log has kept since.
    func testAFailureOutlivesFiftyOtherTaps() throws {
        func tap(_ id: String, _ status: String, revision: Int = 1) throws {
            try store.appendTap(SurfaceStore.Tap(time: Date(), slot: "demo", id: id, revision: revision, kind: "run", status: status))
        }
        try tap("a", String(ToolReply.denied))
        for _ in 0..<50 { try tap("b", "0") }
        XCTAssertFalse(store.taps().contains { $0.id == "a" }, "the log still holds a's tap, so this holds nothing")
        XCTAssertEqual(store.failed(slot: "demo", revision: 1), ["a"])
        XCTAssertEqual(store.failed(slot: "demo", revision: 2), [], "a failure outlived its revision")
        try tap("a", "0")
        XCTAssertEqual(store.failed(slot: "demo", revision: 1), [])
    }

    /// A run still in flight when the login ends is cancelled before its effect, and writes no
    /// tap and no outcome once it answers, so the next login sees nothing of it. The login here is
    /// lost to the phase leaving signed in (`SignIn.refresh` finding it gone), which reaches the
    /// runs through `DefaultSurface.follow`.
    func testARunInFlightAtSignOutLeavesNothing() async throws {
        let notify = CountingTool("notify")
        notify.delay = .milliseconds(600)
        let revision = try set(["notify", "Bins"])
        let store = store
        let reloader = SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in })
        let login = LoginLife()
        let actions = WidgetActions(table: ToolTable([notify]), store: { store }, reloader: reloader, changed: { _, _ in }, login: login)
        let tap = Task { @MainActor in await actions.run(slot: "demo", control: "go", revision: revision, turningOn: nil) }
        try await Task.sleep(for: .milliseconds(150))
        DefaultSurface(store: { store }, reloader: reloader, login: login).follow(from: .signedIn, to: .idle, latest: nil)
        await tap.value
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(notify.effects, 0, "the run took its effect after the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.tapsURL.path), "a tap outlived the login")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.outcomesURL.path), "an outcome outlived the login")
    }

    /// A stale tap from an older revision is logged but leaves the newer failure marked.
    func testAStaleTapLeavesANewerFailureMarked() throws {
        try store.appendTap(SurfaceStore.Tap(time: Date(), slot: "demo", id: "a", revision: 2, kind: "run", status: String(ToolReply.denied)))
        try store.appendTap(SurfaceStore.Tap(time: Date(), slot: "demo", id: "a", revision: 1, kind: "run", status: "stale"))
        try store.appendTap(SurfaceStore.Tap(time: Date(), slot: "demo", id: "a", revision: 1, kind: "run", status: "0"))
        XCTAssertEqual(store.taps().count, 3)
        XCTAssertEqual(store.failed(slot: "demo", revision: 2), ["a"], "an older tap cleared the newer failure")
    }

    /// Two taps on a slow control, the second waiting behind the first, and a sign-out while the
    /// first runs: neither takes its effect, and neither leaves a tap or an outcome.
    func testEveryRunInFlightIsCancelledAtSignOut() async throws {
        let notify = CountingTool("notify")
        notify.delay = .milliseconds(600)
        let revision = try set(["notify", "Bins"])
        let store = store
        let reloader = SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in })
        let login = LoginLife()
        let actions = WidgetActions(table: ToolTable([notify]), store: { store }, reloader: reloader, changed: { _, _ in }, login: login)
        let first = Task { @MainActor in await actions.run(slot: "demo", control: "go", revision: revision, turningOn: nil) }
        let second = Task { @MainActor in await actions.run(slot: "demo", control: "go", revision: revision, turningOn: nil) }
        try await Task.sleep(for: .milliseconds(150))
        login.end()
        reloader.forget(store, because: .signOut)
        await first.value
        await second.value
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(notify.effects, 0, "a run took its effect after the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.tapsURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.outcomesURL.path))
    }

    /// A run control tapped on a widget still drawn after a sign-out is recorded nowhere.
    func testARunTappedAfterSignOutIsRecordedNowhere() async throws {
        let notify = CountingTool("notify")
        let revision = try set(["notify", "Bins"])
        try store.removeEverything()
        await actions([notify]).run(slot: "demo", control: "go", revision: revision, turningOn: nil)
        XCTAssertEqual(notify.calls, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.tapsURL.path), "a tap after the sign-out was recorded")
    }
}
