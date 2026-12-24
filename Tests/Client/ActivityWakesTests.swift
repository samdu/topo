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
    private let suite = "ActivityWakesTests"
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

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func wakes(over store: (any RecordDatabase)? = nil) -> ActivityWakes {
        let wakes = ActivityWakes(keeper: keeper, login: login, defaults: defaults, now: { [clock] in clock!.date },
                                  signedIn: { [unowned self] in signedIn })
        let tool = ActivityTool(host: { [host] in host! }, keeper: { [keeper] in keeper! }, fetcher: FakeTrackerFetcher([]),
                                now: { [clock] in clock!.date })
        wakes.install(tools: ToolTable([tool]), database: store ?? database)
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

    /// Mutant: the pass run only for the activity's own push. The system keeps the newest silent
    /// push alone, so an activity's may arrive as a widget's; the delegate is read, since no suite
    /// can hand it a push of CloudKit's.
    func testAnyWakeApplies() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let delegate = try String(contentsOf: root.appending(path: "Apps/Topo/TopoAppDelegate.swift"), encoding: .utf8)
        let received = try XCTUnwrap(delegate.range(of: "didReceiveRemoteNotification userInfo"))
        let body = delegate[received.upperBound...].prefix(while: { $0 != "}" })
        let pass = try XCTUnwrap(body.range(of: "ActivityWakes.shared.pass"), "a push runs no pass")
        XCTAssertFalse(body[..<pass.lowerBound].contains("if "), "the pass is only for some pushes")
        let app = try String(contentsOf: root.appending(path: "Apps/Topo/TopoApp.swift"), encoding: .utf8)
        for via in ["refresh", "front"] { XCTAssertTrue(app.contains("ActivityWakes.shared.pass(via: \"\(via)\")"), via) }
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
        // The login's end forgets it.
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

private struct Refused: Error {}

/// The store with every save refused, as one whose network goes after the read.
private actor RefusesSaves: ForwardingDatabase {
    let inner: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { inner }
    init(inner: InMemoryRecordDatabase) { self.inner = inner }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] { throw Refused() }
}

private actor RefusesFetches: ForwardingDatabase {
    let inner: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { inner }
    init(inner: InMemoryRecordDatabase) { self.inner = inner }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { throw Refused() }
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
