import Foundation
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// Review Focus of docs/plans/activity-push.md, the phone's half: what a hub posted is applied at a
/// wake, once, under its login, and an activity past its `until` goes with a hub or with none.
@MainActor
final class ActivityWakesTests: XCTestCase {
    private var host: FakeActivityHost!
    private var clock: FakeClock!
    private var login: LoginLife!
    private var keeper: ActivityKeeper!
    private var database: InMemoryRecordDatabase!
    private var defaults: UserDefaults!
    private var signedIn = true
    /// The passes made, held as the app holds its one: the keeper has it weakly.
    private var made: [ActivityWakes] = []
    private let budget = FakeInstant()
    private let suite = "ActivityWakesTests"
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("activity-wakes-\(UUID().uuidString)")
    private let hub = DeviceID("mac-test")

    override func setUp() async throws {
        host = FakeActivityHost()
        clock = FakeClock()
        login = LoginLife()
        keeper = ActivityKeeper(host: host, fetcher: FakeTrackerFetcher([]), sleep: { [clock] in try await clock!.sleep($0) },
                                now: { [clock] in clock!.date }, login: login)
        database = InMemoryRecordDatabase()
        signedIn = true
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        made = []
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A keeper whose source answers with `answers`, and an activity polled from it.
    private func polled(_ answers: [String?], updated: Double = 1_793_580_060) throws -> (id: String, fetcher: FakeTrackerFetcher) {
        let fetcher = FakeTrackerFetcher(answers)
        keeper = ActivityKeeper(host: host, fetcher: fetcher, sleep: { [clock] in try await clock!.sleep($0) },
                                now: { [clock] in clock!.date }, login: login)
        var card = TrackerCard(try XCTUnwrap(ProgressTracker.read(Data(TrackerFixtures.wiki.utf8)).tracker))
        card.updated = Date(timeIntervalSince1970: updated)
        let id = try host.start(TopoActivityAttributes(slot: "job", poll: URL(string: "https://h/progress/x"), started: clock.date),
                                ActivityNotice(state: ActivityState(card: card), stale: clock.date, relevance: nil))
        return (id, fetcher)
    }

    private func wakes(over store: (any RecordDatabase)? = nil) -> ActivityWakes {
        let wakes = ActivityWakes(keeper: keeper, login: login, defaults: defaults, now: { [clock] in clock!.date },
                                  instant: { [budget] in budget.now }, signedIn: { [unowned self] in signedIn })
        let tool = ActivityTool(host: { [host] in host! }, keeper: { [keeper] in keeper! }, fetcher: FakeTrackerFetcher([]),
                                now: { [clock] in clock!.date }, store: { [folder] in SurfaceStore(folder: folder) },
                                canvas: { .chat(screenWidth: 393, scale: 1) })
        wakes.install(tools: ToolTable([tool]), database: store ?? database)
        made.append(wakes)
        return wakes
    }

    private func started(until: Date? = nil) throws -> String {
        try host.start(TopoActivityAttributes(slot: "job", poll: nil, started: clock.date),
                       ActivityNotice(state: ActivityState(card: nil, until: until), stale: nil, relevance: nil))
    }

    private func post(_ ask: ActivityPost.Ask, for id: String) async throws {
        _ = try await ActivityPosts.post(ask, for: id, from: hub, in: database, now: clock.date)
    }

    private func at(_ seconds: TimeInterval) -> String { ToolDates.write(clock.date.addingTimeInterval(seconds)) }
    private func record(_ id: String) async -> ActivityPost? {
        await database.current(ActivityPost.recordID(for: id)).flatMap(ActivityPost.init(record:))
    }

    func testAnUpdateAndAnEndAreAppliedAndAnswered() async throws {
        let id = try started()
        let wakes = wakes()
        try await post(.update(json: #"{"tracker": \#(TrackerFixtures.wiki)}"#), for: id)
        let applied = await wakes.pass(via: "push")
        XCTAssertTrue(applied)
        XCTAssertEqual(host.records[0].state.card?.title, "macOS update on buddybox")
        let answer = await record(id)
        XCTAssertEqual(answer?.applied, true)
        XCTAssertEqual(answer?.status, 0)
        XCTAssertEqual(answer?.text, "updated \(id)\n")
        try await post(.end(dismiss: "now", json: nil), for: id)
        await wakes.pass(via: "push")
        XCTAssertEqual(host.ends, [.end(id: id, state: nil, dismissal: .now)])
    }

    /// A button a hub posts is kept for its taps as the phone's own update keeps one.
    func testAPostedButtonIsKeptForItsTaps() async throws {
        let id = try started()
        let wakes = wakes()
        try await post(.update(json: #"{"families": {"lockScreen": {"kind": "button", "id": "go", "label": "Go", "action": {"kind": "turn", "say": "done"}}}}"#), for: id)
        await wakes.pass(via: "push")
        let kept = try XCTUnwrap(SurfaceStore(folder: folder).read(slot: ActivitySlot.stored("job"))?.document)
        XCTAssertEqual(kept.controls["go"]?.action, .turn(say: "done"))
        XCTAssertEqual(host.records[0].state.revision, kept.revision)
    }

    /// The refresh and the return to the screen are the scene's, which no suite can drive, so their
    /// lines are read.
    func testTheRefreshAndTheFrontRunThePass() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appending(path: "Apps/Topo/TopoApp.swift"), encoding: .utf8)
        for via in ["refresh", "front"] { XCTAssertTrue(app.contains("ActivityWakes.shared.pass(via: \"\(via)\")"), via) }
    }

    /// The same, driven. Mutants: the pass run only for the pushes that are somebody's; its answer
    /// not awaited, so iOS suspends Topo mid-post; the push's own work held until it is done.
    func testAPushRunsThePassBesideItsOwnWork() async throws {
        let delegate = TopoAppDelegate(), gate = HostGate(), woken = HostGate()
        delegate.activities = { await gate.wait(); return true }
        let nobodys = Task { await delegate.application(UIApplication.shared, didReceiveRemoteNotification: ["aps": ["content-available": 1]]) }
        for _ in 0..<500 where gate.held == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(gate.held, 1, "a push nobody owns ran no pass")
        PushWake.install { await woken.wait() }
        defer { PushWake.remove() }
        // Shaped as CloudKit sends a query subscription's silent push (`HubPushKindTests`).
        let query: [String: Any] = ["dbs": 1, "fo": 1, "rid": "turn/ios-1/2", "zid": "Topo", "zoid": "_defaultOwner", "sid": TurnPush.subscriptionID]
        let turn: [AnyHashable: Any] = ["aps": ["content-available": 1],
                                        "ck": ["ce": 2, "cid": CloudKitRecordDatabase.containerIdentifier,
                                               "nid": "6e7a2b4c-0000-0000-0000-000000000000", "qry": query]]
        XCTAssertTrue(TurnPush.isOurs(turn))
        let finished = Finished()
        let owned = Task {
            let result = await delegate.application(UIApplication.shared, didReceiveRemoteNotification: turn)
            finished.done = true
            return result
        }
        for _ in 0..<500 where woken.held == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(woken.held, 1, "the pass held up the push's own work")
        woken.openUp()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(finished.done, "the wake was given back before the pass was done")
        gate.openUp()
        let one = await nobodys.value, two = await owned.value
        XCTAssertEqual(one, .newData)
        XCTAssertEqual(two, .newData)
    }

    /// Mutant: a mark's conflict taken as done, so the post that landed meanwhile waits for another push.
    func testANewerPostIsAppliedToo() async throws {
        let id = try started()
        let wakes = wakes()
        try await post(.update(json: #"{"relevance": 1}"#), for: id)
        let gate = HostGate()
        host.wait = { await gate.wait() }
        let pass = Task { await wakes.pass(via: "push") }
        for _ in 0..<500 where gate.held == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(gate.held, 1)
        try await post(.update(json: #"{"relevance": 2}"#), for: id)
        gate.openUp()
        _ = await pass.value
        XCTAssertEqual(host.records[0].state.relevance, 2)
        let answer = await record(id)
        XCTAssertEqual(answer?.applied, true)
    }

    /// Mutant: the answer not kept, so a post whose mark never landed is run again at the next wake
    /// over what the phone's own mind has changed.
    func testAnUnmarkedPostRunsOnce() async throws {
        let id = try started()
        try await post(.update(json: #"{"relevance": 1}"#), for: id)
        await wakes(over: RefusesSaves(inner: database)).pass(via: "push")
        XCTAssertEqual(host.updates, 1)
        let waiting = await record(id)
        XCTAssertEqual(waiting?.applied, false)
        // Another process, the mark now taken.
        await wakes().pass(via: "push")
        XCTAssertEqual(host.updates, 1, "the post was run twice")
        let answer = await record(id)
        XCTAssertEqual(answer?.applied, true)
        XCTAssertEqual(answer?.text, "updated \(id)\n")
        XCTAssertNil(defaults.data(forKey: ActivityWakes.key), "a marked answer was kept")
        // An answer still unmarked when the login ends goes with it.
        try await post(.update(json: #"{"relevance": 2}"#), for: id)
        await wakes(over: RefusesSaves(inner: database)).pass(via: "push")
        XCTAssertNotNil(defaults.data(forKey: ActivityWakes.key))
        await SigningOut.now(login)
        XCTAssertNil(defaults.data(forKey: ActivityWakes.key))
    }

    /// Mutant: the epoch not judged after the tool, so a post is marked and kept for a login that ended.
    func testASignOutMidPass() async throws {
        let id = try started()
        let wakes = wakes()
        try await post(.update(json: #"{"relevance": 1}"#), for: id)
        let gate = HostGate()
        host.wait = { await gate.wait() }
        let pass = Task { await wakes.pass(via: "push") }
        for _ in 0..<500 where gate.held == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await SigningOut.midFlight(login, reached: { gate.held == 1 }) { gate.openUp() }
        _ = await pass.value
        let left = await record(id)
        XCTAssertEqual(left?.applied, false)
        XCTAssertNil(defaults.data(forKey: ActivityWakes.key))
    }

    func testSignedOutAppliesNothing() async throws {
        let id = try started()
        try await post(.update(json: #"{"relevance": 1}"#), for: id)
        signedIn = false
        await wakes().pass(via: "push")
        XCTAssertEqual(host.updates, 0)
    }

    /// Mutant: the posts fetched whatever is running, so every silent push costs a request.
    func testNoActivityNoRead() async throws {
        let counting = CountsFetches(inner: database)
        await wakes(over: counting).pass(via: "push")
        let none = await counting.fetches
        XCTAssertEqual(none, 0)
        _ = try started()
        await wakes(over: counting).pass(via: "push")
        let one = await counting.fetches
        XCTAssertEqual(one, 1)
    }

    /// The phone alone: no post, and the store out of reach.
    func testAnActivityPastItsUntilGoesWithNoHub() async throws {
        let id = try started(until: clock.date.addingTimeInterval(60))
        clock.advance(120)
        await wakes(over: RefusesFetches(inner: database)).pass(via: "refresh")
        XCTAssertEqual(host.ends, [.end(id: id, state: nil, dismissal: .now)])
    }

    /// Mutant: the `until` judged before the posts, so one a post had moved on is ended.
    func testAPostThatMovesTheUntilIsAppliedFirst() async throws {
        let id = try started(until: clock.date.addingTimeInterval(60))
        try await post(.update(json: #"{"until": "\#(at(3600))"}"#), for: id)
        clock.advance(120)
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends, [])
        XCTAssertFalse(host.records[0].ended)
    }

    /// A wake stands the waits of what it leaves up, as a return to the screen does: a process iOS
    /// launched for the push has none. Mutant: the pass ending what is past and keeping nothing.
    func testAWakeKeepsWhatIsStillUp() async throws {
        let id = try started(until: clock.date.addingTimeInterval(60))
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends, [])
        // The wait begins in a task of its own, so the clock is moved until it has been met.
        for _ in 0..<500 where host.ends.isEmpty { clock.advance(61); try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(host.ends, [.end(id: id, state: nil, dismissal: .now)])
    }

    /// The wait stood at the start runs out behind the lock and returns at the wake a post's own push
    /// gives. Mutant: the wait ending the activity itself, before the post that moved its `until` is read.
    func testAWaitThatRanOutReadsThePostsFirst() async throws {
        let id = try started(until: clock.date.addingTimeInterval(60))
        let holding = HoldingDatabase(database)
        let wakes = wakes(over: holding)
        keeper.keep(id)
        for _ in 0..<500 where clock.sleepers == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try await post(.update(json: #"{"until": "\#(at(3600))"}"#), for: id)
        holding.holdNextFetch()
        clock.advance(120)
        for _ in 0..<500 where !holding.holding { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(holding.holding, "the wait asked for no pass")
        let push = Task { await wakes.pass(via: "push") }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(host.ends, [], "ended before the posts were read")
        holding.release()
        _ = await push.value
        XCTAssertEqual(host.ends, [])
        XCTAssertGreaterThan(try XCTUnwrap(host.records[0].state.until), clock.date)
        // And with nothing posted, it goes.
        for _ in 0..<500 where host.ends.isEmpty { clock.advance(3601); try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(host.ends, [.end(id: id, state: nil, dismissal: .now)])
    }

    /// Mutant: an end marked as run though its document, a waiting update's it was merged over, was
    /// refused and nothing ended.
    func testAnEndIsMetWithoutADocumentTheToolRefuses() async throws {
        let shown = try started()
        _ = await host.end(shown, nil, dismissal: .standard)
        try await post(.update(json: #"{"relevance": 1}"#), for: shown)
        try await post(.end(dismiss: "now", json: nil), for: shown)
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends.last, .end(id: shown, state: nil, dismissal: .now))
        let answer = await record(shown)
        XCTAssertEqual(answer?.status, Int64(ToolReply.refused))
        XCTAssertEqual(answer?.text?.hasPrefix("took down \(shown)\nnote: without its last document: "), true, answer?.text ?? "")
    }

    /// Mutant: the pass's `resume` taking down at once what a post ended with a later dismissal,
    /// because its `until` had passed.
    func testADismissalLaterThanTheUntilStands() async throws {
        let id = try started(until: clock.date.addingTimeInterval(60))
        let later = Date(timeIntervalSince1970: clock.date.timeIntervalSince1970 + 3600)
        clock.advance(120)
        try await post(.end(dismiss: ToolDates.write(later), json: #"{"relevance": 1}"#), for: id)
        await wakes().pass(via: "push")
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends.count, 1, "\(host.ends)")
        XCTAssertEqual(host.records[0].state.until, later)
    }

    /// The same for a default dismissal past the `until`, which leaves the last state for the system
    /// to take down. Mutant: the `until` left on it, so the pass takes it down at once.
    func testADefaultDismissalPastTheUntilStands() async throws {
        let id = try started(until: clock.date.addingTimeInterval(60))
        clock.advance(120)
        try await post(.end(dismiss: nil, json: nil), for: id)
        await wakes().pass(via: "push")
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends.count, 1, "\(host.ends)")
        XCTAssertNil(host.records[0].state.until)
    }

    /// Mutant: the budget not judged between posts, so a wake with many outlasts the system's 30 s.
    func testAPassStartsNothingPastItsBudget() async throws {
        let ids = [try started(), try started()]
        for id in ids { try await post(.update(json: #"{"relevance": 1}"#), for: id) }
        host.wait = { [budget] in budget.advance(.seconds(21)) }
        await wakes().pass(via: "push")
        XCTAssertEqual(host.updates, 1)
        await wakes().pass(via: "push")
        XCTAssertEqual(host.updates, 2, "what was left did not wait for the next wake")
        for id in ids { let kept = await record(id); XCTAssertNotNil(kept) }
    }

    /// What a phone with no hub gets. Mutants: no fetch on the refresh; one at every push, which has
    /// the hub's word already; a finished source not ending the activity.
    func testARefreshFetchesEachSourceOnce() async throws {
        let done = TrackerFixtures.tracker(steps: [("a", "done")], state: "done", ended: true)
        let (id, fetcher) = try polled([TrackerFixtures.tracker(steps: [("a", "running")]), done])
        let wakes = wakes(over: RefusesFetches(inner: database))
        await wakes.pass(via: "push")
        XCTAssertEqual(fetcher.fetched.count, 0)
        await wakes.pass(via: "refresh")
        XCTAssertEqual(fetcher.fetched.count, 1)
        XCTAssertEqual(host.records[0].state.card?.title, "A tracker")
        await wakes.pass(via: "refresh")
        guard case .end(id, .some, .standard)? = host.ends.first else { return XCTFail("\(host.ends)") }
        XCTAssertEqual(keeper.tasks, 0)
    }

    /// Mutants: a post's stale date a poll's own minute; the poll that runs on after the wake
    /// bringing it forward, or inheriting it for good.
    func testAPostedCardReadsCurrentForHalfAnHour() async throws {
        let (id, fetcher) = try polled(Array(repeating: TrackerFixtures.wiki, count: 3))
        try await post(.update(json: #"{"tracker": \#(TrackerFixtures.wiki)}"#), for: id)
        await wakes().pass(via: "push")
        let given = clock.date.addingTimeInterval(1800)
        XCTAssertEqual(host.records[0].stale, given)
        for _ in 0..<500 where clock.sleepers == 0 { try await Task.sleep(for: .milliseconds(5)) }
        clock.advance(20)
        for _ in 0..<500 where host.updates < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThanOrEqual(host.updates, 2)
        XCTAssertEqual(host.records[0].stale, given)
        keeper.forget(id)
    }

    /// Topo polled the source itself while the post waited. Mutant: the older card put back.
    func testAPostOlderThanWhatThePhoneReadChangesNoCard() async throws {
        let older = TrackerFixtures.tracker(steps: [("a", "running")])
        for (updated, title) in [(1_793_580_200.0, "macOS update on buddybox"), (1_793_580_050, "A tracker")] {
            let (id, _) = try polled([], updated: updated)
            try await post(.update(json: #"{"relevance": 7, "tracker": \#(older)}"#), for: id)
            await wakes().pass(via: "push")
            let state = host.records.first { $0.id == id }?.state
            XCTAssertEqual(state?.card?.title, title)
            XCTAssertEqual(state?.relevance, 7, "the rest of the post stands")
            keeper.forget(id)
        }
    }

    /// Mutant: a date that has passed since the post handed to the tool, which refuses it and leaves
    /// the activity up.
    func testADatePassedSinceThePostIsMetNow() async throws {
        let id = try started()
        try await post(.update(json: #"{"until": "\#(at(60))"}"#), for: id)
        clock.advance(120)
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends, [.end(id: id, state: nil, dismissal: .now)])
        let other = try started()
        try await post(.end(dismiss: at(60), json: nil), for: other)
        clock.advance(120)
        await wakes().pass(via: "push")
        XCTAssertEqual(host.ends.last, .end(id: other, state: nil, dismissal: .now))
    }
}

/// The time a pass's budget is counted in, moved by the test.
private final class FakeInstant: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now
    var now: ContinuousClock.Instant { lock.withLock { instant } }
    func advance(_ duration: Duration) { lock.withLock { instant += duration } }
}

@MainActor private final class Finished { var done = false }

/// The store with every save refused, as one whose network goes after the read.
actor RefusesSaves: ForwardingDatabase {
    let inner: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { inner }
    init(inner: InMemoryRecordDatabase) { self.inner = inner }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
}

private actor RefusesFetches: ForwardingDatabase {
    let inner: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { inner }
    init(inner: InMemoryRecordDatabase) { self.inner = inner }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
}

private actor CountsFetches: ForwardingDatabase {
    let inner: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { inner }
    private(set) var fetches = 0
    init(inner: InMemoryRecordDatabase) { self.inner = inner }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        fetches += 1
        return try await base.fetch(ids)
    }
}
