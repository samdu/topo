import Foundation
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// The phone's half of a watch (docs/plans/activity-push.md, #1136): what it asks a hub to watch, and
/// takes back.
@MainActor
final class ActivityWatchRequestsTests: XCTestCase {
    private var host: FakeActivityHost!
    private var clock: FakeClock!
    private var login: LoginLife!
    private var keeper: ActivityKeeper!
    private var store: Store!
    private var database: InMemoryRecordDatabase { store.inner }
    private var defaults: UserDefaults!
    private var signedIn = true
    private var made: [ActivityWatchRequests] = []
    private let suite = "ActivityWatchRequestsTests"

    override func setUp() async throws {
        host = FakeActivityHost()
        clock = FakeClock()
        login = LoginLife()
        keeper = ActivityKeeper(host: host, fetcher: FakeTrackerFetcher([]), sleep: { [clock] in try await clock!.sleep($0) },
                                now: { [clock] in clock!.date }, login: login)
        store = Store()
        signedIn = true
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        host.running().forEach { keeper.forget($0.id) }
        made = []
        defaults.removePersistentDomain(forName: suite)
    }

    @discardableResult
    private func requests() -> ActivityWatchRequests {
        let requests = ActivityWatchRequests(keeper: keeper, login: login, device: DeviceID("ios-test"), defaults: defaults,
                                             now: { [clock] in clock!.date }, signedIn: { [unowned self] in signedIn })
        requests.install(database: store)
        made.append(requests)
        return requests
    }

    private func tool() -> ActivityTool {
        ActivityTool(host: { [host] in host! }, keeper: { [keeper] in keeper! }, fetcher: FakeTrackerFetcher([TrackerFixtures.wiki]),
                     now: { [clock] in clock!.date })
    }
    private func run(_ arguments: [String]) async -> ToolReply { await ToolCall.$context.withValue(login.epoch) { await tool().run(arguments) } }

    private func request(_ id: String) async -> ActivityWatch? {
        await database.current(ActivityWatch.recordID(for: id)).flatMap(ActivityWatch.init(record:))
    }
    private func eventually(_ why: String, _ holds: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await holds() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail(why)
    }
    private func started(poll: Bool = true) throws -> String {
        try host.start(TopoActivityAttributes(slot: "job-\(host.records.count)", poll: poll ? URL(string: "https://h/progress/x") : nil, started: clock.date),
                       ActivityNotice(state: ActivityState(), stale: nil, relevance: nil))
    }

    /// Through the tool, as the mind does it. Mutants: the keeper telling nobody of a start, an
    /// update or an end; an `until` moved and not written.
    func testAStartAsksAnUntilRewritesAndAnEndDeletes() async throws {
        requests()
        let until = ToolDates.write(clock.date.addingTimeInterval(600)), later = ToolDates.write(clock.date.addingTimeInterval(1200))
        let reply = await run(["start", "job", #"{"poll": "https://h/progress/x", "until": "\#(until)"}"#])
        XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
        let id = host.records[0].id
        try await eventually("a start asked for no watch") { await request(id) != nil }
        let first = await request(id)
        XCTAssertEqual(first?.url, "https://h/progress/x")
        XCTAssertEqual(first?.until, clock.date.addingTimeInterval(600))
        XCTAssertEqual(first?.shown.flatMap(TrackerCard.init(text:)), host.records[0].state.card)
        _ = await run(["update", id, #"{"until": "\#(later)"}"#])
        try await eventually("a moved until was not written") { [clock] in await request(id)?.until == clock!.date.addingTimeInterval(1200) }
        _ = await run(["end", id, "--dismiss", "now"])
        try await eventually("an end left the request") { await request(id) == nil }
    }

    /// Mutants: every wake writing what is written already; an activity with no source asked for.
    func testNothingMovedAsksNothing() async throws {
        let requests = requests()
        let polled = try started(), plain = try started(poll: false)
        await requests.sync()
        await requests.sync()
        // Another process, as after iOS ended this one.
        await self.requests().sync()
        let one = await request(polled), none = await request(plain)
        XCTAssertNotNil(one)
        XCTAssertNil(none)
        XCTAssertEqual(store.requests, 1)
    }

    /// The person's own swipe, which tells nobody: the next wake finds it.
    func testOneThePersonTookOffIsDeletedAtTheNextSync() async throws {
        let requests = requests()
        let id = try started()
        await requests.sync()
        host.records = []
        await requests.sync()
        let left = await request(id)
        XCTAssertNil(left)
    }

    /// Mutant: a save or a delete that failed noted as made.
    func testWhatFailedIsMadeAgain() async throws {
        let requests = requests()
        let id = try started()
        store.refuses = true
        await requests.sync()
        store.refuses = false
        await requests.sync()
        var found = await request(id)
        XCTAssertNotNil(found)
        host.records = []
        store.refuses = true
        await requests.sync()
        store.refuses = false
        await self.requests().sync()
        found = await request(id)
        XCTAssertNil(found)
        XCTAssertNil(defaults.data(forKey: ActivityWatchRequests.key))
    }

    /// Mutant: the request of a login that ended left for the hub to fetch.
    func testASignOutDeletesEveryRequest() async throws {
        let requests = requests()
        let id = try started()
        await requests.sync()
        await SigningOut.now(login)
        let left = await request(id)
        XCTAssertNil(left)
        XCTAssertNil(defaults.data(forKey: ActivityWatchRequests.key))
    }

    /// Mutant: a save that lands after the sign-out's own look kept, since nothing noted it.
    func testASaveInFlightAcrossASignOutIsDeleted() async throws {
        let requests = requests()
        let id = try started(), gate = HostGate()
        store.wait = { await gate.wait() }
        let saving = Task { await requests.sync() }
        for _ in 0..<500 where gate.held == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await SigningOut.midFlight(login, reached: { gate.held == 1 }) { gate.openUp() }
        await saving.value
        let left = await request(id), writes = await database.writes
        XCTAssertEqual(writes.count, 1, "nothing was in flight")
        XCTAssertNil(left)
        XCTAssertNil(defaults.data(forKey: ActivityWatchRequests.key))
    }

    func testSignedOutAsksForNothing() async throws {
        signedIn = false
        _ = try started()
        await requests().sync()
        XCTAssertEqual(store.requests, 0)
    }
}

/// A zone that counts what it is asked, and refuses or holds it.
private final class Store: ZoneDatabase, @unchecked Sendable {
    let inner = InMemoryRecordDatabase()
    private let lock = NSLock()
    private var state = (refuses: false, requests: 0, wait: nil as (@Sendable () async -> Void)?)
    var refuses: Bool { get { lock.withLock { state.refuses } } set { lock.withLock { state.refuses = newValue } } }
    var wait: (@Sendable () async -> Void)? { get { lock.withLock { state.wait } } set { lock.withLock { state.wait = newValue } } }
    var requests: Int { lock.withLock { state.requests } }

    private func asked() async throws {
        let (refused, wait) = lock.withLock { state.requests += 1; return (state.refuses, state.wait) }
        await wait?()
        if refused { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
    }
    func save(_ records: [Record]) async throws -> [Record] { try await asked(); return try await inner.save(records) }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { try await asked(); return try await inner.fetch(ids) }
    func query(_ query: RecordQuery) async throws -> [Record] { try await inner.query(query) }
    func records(ofType type: String) async throws -> [Record] { try await inner.records(ofType: type) }
    func delete(_ ids: [RecordID]) async throws { try await asked(); try await inner.delete(ids) }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges { try await inner.changes(ofType: type, since: token) }
}
