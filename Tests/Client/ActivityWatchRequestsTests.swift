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
                     now: { [clock] in clock!.date }, canvas: { .chat(screenWidth: 393, scale: 1) })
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

    /// Topo polls for itself with the hub away, and is then suspended. Mutant: the request left with
    /// the card of the start, so the hub posts what the phone shows already; or written for a source
    /// that only said it is still there.
    func testACardThatMovedIsWrittenAndARepeatIsNot() async throws {
        let requests = requests()
        let id = try started()
        func show(_ steps: [(String, String)], updated: TimeInterval) throws {
            var card = TrackerCard(try XCTUnwrap(ProgressTracker.read(Data(TrackerFixtures.tracker(steps: steps).utf8)).tracker))
            card.updated = clock.date.addingTimeInterval(updated)
            host.records[0].state.card = card
        }
        try show([("a", "running"), ("b", "waiting")], updated: 0)
        await requests.sync()
        try show([("a", "running"), ("b", "waiting")], updated: 60)
        await requests.sync()
        XCTAssertEqual(store.requests, 1)
        try show([("a", "done"), ("b", "running")], updated: 80)
        await requests.sync()
        let found = await request(id)
        XCTAssertEqual(found?.shown.flatMap(TrackerCard.init(text:)), host.records[0].state.card)
    }

    /// Mutant: a save or a delete asked with no bound, so a stalled iCloud holds a wake past its time.
    func testEveryRequestIsBounded() async throws {
        let requests = requests()
        _ = try started()
        await requests.sync()
        host.records = []
        await requests.sync()
        XCTAssertEqual(store.bounds, [ActivityWatchRequests.bound, ActivityWatchRequests.bound])
    }

    /// Topo stays in front as the person takes the activity off. Mutant: the poll that finds it gone
    /// telling nobody.
    func testAPollThatFindsTheActivityGoneTakesTheRequestBack() async throws {
        requests()
        let id = try started()
        keeper.keep(id)
        try await eventually("the start asked for nothing") { await request(id) != nil }
        try await eventually("no poll stands") { clock.sleepers == 1 }
        host.records = []
        clock.advance(20)
        try await eventually("the request was left") { await request(id) == nil }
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

    private func wakes(_ requests: ActivityWatchRequests, instant: @escaping () -> ContinuousClock.Instant = { .now }) -> ActivityWakes {
        let wakes = ActivityWakes(keeper: keeper, watches: requests, login: login, defaults: defaults, now: { [clock] in clock!.date },
                                  instant: instant, signedIn: { true })
        wakes.install(tools: ToolTable([tool()]), database: database)
        return wakes
    }

    /// The person's own swipe, which tells nobody: the next wake finds it. Mutant: a pass that does
    /// not look, so the hub fetches on for twelve hours.
    func testOneThePersonTookOffIsDeletedAtTheNextWake() async throws {
        let requests = requests()
        let id = try started()
        await requests.sync()
        host.records = []
        await wakes(requests).pass(via: "push")
        let left = await request(id)
        XCTAssertNil(left)
    }

    /// Each request here takes 7 s. Mutant: the budget asked of the first alone, so a wake with several
    /// outlasts the system's 30 s; or what was left forgotten.
    func testAWakeStartsNoRequestItsBudgetDoesNotHold() async throws {
        let requests = requests(), start = ContinuousClock.now
        for _ in 0..<4 { _ = try started() }
        store.wait = { [store] in store!.elapsed += 7 }
        let wakes = wakes(requests, instant: { [store] in start + .seconds(store!.elapsed) })
        await wakes.pass(via: "push")
        XCTAssertEqual(store.requests, 2)
        await wakes.pass(via: "push")
        XCTAssertEqual(store.requests, 4)
        // With no pass running the time is Topo's own.
        store.elapsed += 1000
        _ = try started()
        await requests.sync()
        XCTAssertEqual(store.requests, 5)
        // One rewritten is two requests, the first refused for the record that is there. Mutant: the
        // budget asked once a record.
        for index in 0..<2 { host.records[index].state.until = clock.date.addingTimeInterval(3600) }
        await wakes.pass(via: "push")
        XCTAssertEqual(store.requests, 7)
        let written = await request(host.records[0].id), left = await request(host.records[1].id)
        XCTAssertNotNil(written?.until)
        XCTAssertNil(left?.until)
    }

    /// Mutant: a wake that carries nothing giving a card half an hour of reading current, though the hub
    /// never reached its source.
    func testAWakeThatCarriesNothingDoesNotFreshenTheCard() async throws {
        let id = try started()
        _ = try await ActivityPosts.post(ActivityWatcher.wake, for: id, from: DeviceID("mac-test"), in: database, now: clock.date)
        await wakes(requests()).pass(via: "push")
        XCTAssertEqual(host.updates, 1)
        XCTAssertEqual(host.records[0].stale, clock.date.addingTimeInterval(ActivityKeeper.staleAfter))
    }

    /// Topo stays in front, so no wake comes. Mutant: a poll's round telling nobody.
    func testAFailedSaveIsMadeAgainWhileTopoRuns() async throws {
        requests()
        let id = try started()
        store.refuses = true
        keeper.keep(id)
        try await eventually("the start asked for nothing") { store.requests == 1 }
        store.refuses = false
        try await eventually("no poll stands") { clock.sleepers == 1 }
        clock.advance(20)
        try await eventually("the save was not made again") { await request(id) != nil }
    }

    /// The hub's wake at an old `until`, in the phone's hands. Mutant: the wake ending an activity whose
    /// own `until` is ahead, or leaving up one whose `until` has come.
    func testAHubsWakeLeavesTheUntilToThePhone() async throws {
        let requests = requests(), hub = DeviceID("mac-test")
        for (ahead, ends) in [(3600.0, 0), (-1, 1)] {
            let id = try host.start(TopoActivityAttributes(slot: "until", poll: URL(string: "https://h/progress/x"), started: clock.date),
                                    ActivityNotice(state: ActivityState(until: clock.date.addingTimeInterval(ahead)), stale: nil, relevance: nil))
            _ = try await ActivityPosts.post(ActivityWatcher.wake, for: id, from: hub, in: database, now: clock.date)
            await wakes(requests).pass(via: "push")
            XCTAssertEqual(host.ends.count, ends)
        }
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

    /// The keeper's own teardown ends the activities, and may still be at it. Mutant: what runs taken as
    /// wanted whoever's login it is.
    func testALoginsEndWantsNothingHoweverMuchStillRuns() async throws {
        let ended = LoginLife()
        let requests = ActivityWatchRequests(keeper: keeper, login: ended, device: DeviceID("ios-test"), defaults: defaults,
                                             now: { [clock] in clock!.date }, signedIn: { true })
        requests.install(database: store)
        let id = try started()
        await requests.sync()
        await SigningOut.now(ended)
        XCTAssertFalse(host.records[0].ended)
        let left = await request(id)
        XCTAssertNil(left)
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
private final class Store: ForwardingDatabase, ZoneDatabase, @unchecked Sendable {
    let inner: InMemoryRecordDatabase
    private let holding: HoldingDatabase
    var base: any RecordDatabase { holding }
    private let lock = NSLock()
    private var state = (refuses: false, requests: 0, wait: nil as (@Sendable () async -> Void)?, taken: 0, deletes: [TimeInterval]())

    init() {
        inner = InMemoryRecordDatabase()
        holding = HoldingDatabase(inner)
    }

    var refuses: Bool { get { lock.withLock { state.refuses } } set { lock.withLock { state.refuses = newValue } } }
    var wait: (@Sendable () async -> Void)? { get { lock.withLock { state.wait } } set { lock.withLock { state.wait = newValue } } }
    var requests: Int { lock.withLock { state.requests } }
    /// Seconds the test says its requests have taken.
    var elapsed: Int { get { lock.withLock { state.taken } } set { lock.withLock { state.taken = newValue } } }
    /// The bounds that reached the store under this: the saves', then the deletes'.
    var bounds: [TimeInterval] { holding.bounds + lock.withLock { state.deletes } }

    private func asked() async throws {
        let (refused, wait) = lock.withLock { state.requests += 1; return (state.refuses, state.wait) }
        await wait?()
        if refused { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] { try await asked(); return try await base.save(records) }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { try await asked(); return try await base.fetch(ids) }
    func delete(_ ids: [RecordID]) async throws { try await asked(); try await inner.delete(ids) }
    func delete(_ ids: [RecordID], within seconds: TimeInterval) async throws {
        lock.withLock { state.deletes.append(seconds) }
        try await delete(ids)
    }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges { try await inner.changes(ofType: type, since: token) }
}
