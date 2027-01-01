import Foundation
import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// The hub's watch of an activity's source (docs/plans/activity-push.md, #1136), in the phone's suite
/// since the hub's app has none.
final class ActivityWatcherTests: XCTestCase {
    private let database = InMemoryRecordDatabase()
    private let clock = FakeClock()
    private let hub = DeviceID("mac-test"), phone = DeviceID("ios-test")
    private let id = "6F9619FF-8B86-D011-B42D-00CF4FC964FF"
    private let source = Source()

    /// Made afresh for each look, as a hub that restarted between every two would be.
    private func round(holds: Bool = true, over store: (any ZoneDatabase)? = nil) async {
        await ActivityWatcher(hub: hub, database: store ?? database, holds: { holds }, fetcher: source, now: { [clock] in clock.date }).round()
    }

    private func ask(_ id: String? = nil, until: TimeInterval? = nil, shown: String? = TrackerFixtures.wiki, url: String = "https://h/progress/x") async throws {
        let card = shown.flatMap { ProgressTracker.read(Data($0.utf8)).tracker }.map(TrackerCard.init)
        try await ActivityWatch(activity: id ?? self.id, caller: phone, url: url, until: until.map { clock.date.addingTimeInterval($0) },
                                shown: card?.text, started: clock.date, askedAt: clock.date).save(in: database)
    }

    private func post(_ id: String? = nil) async -> ActivityPost? {
        await database.current(ActivityPost.recordID(for: id ?? self.id)).flatMap(ActivityPost.init(record:))
    }
    private func requested(_ id: String? = nil) async -> Bool { await database.current(ActivityWatch.recordID(for: id ?? self.id)) != nil }
    /// How many posts the hub has saved, each a push.
    private func posts() async -> Int { await database.writes.filter { $0.id.name.hasPrefix(ActivityPost.prefix) && $0.int("sequence") == 1 }.count }
    private func card(_ post: ActivityPost?) -> TrackerCard? {
        post?.ask.json.flatMap { ActivityDocument.read($0, now: clock.date, update: true).document.tracker }.map(TrackerCard.init)
    }
    private func apply(_ post: ActivityPost?) async throws {
        _ = try await ActivityPosts.mark(XCTUnwrap(post), status: 0, text: "", evidence: "", in: database)
    }

    private static func at(step: Int, note: String = "", eta: Double? = nil, state: String = "running", updated: Double = 1_793_580_100, title: String = "Node") -> String {
        let steps = ["Drain", "Reboot", "Ready"].enumerated().map { index, label in
            #"{"label": "\#(label)", "state": "\#(index < step ? "done" : index == step ? "running" : "waiting")", "note": "\#(index == step ? note : "")"}"#
        }
        return #"{"title": "\#(title)", "steps": [\#(steps.joined(separator: ","))], "current": \#(min(step, 2)), "state": "\#(state)", "eta": \#(eta.map { "\($0)" } ?? "null"), "started": 1793580000, "updated": \#(updated), "owner": {"session": "s", "address": "secret-host", "link": "https://secret"}, "history": [{"event": "posted"}]}"#
    }

    /// Mutants: the time a source was last heard from, or an estimate moved by seconds, taken as news.
    func testARepeatPostsNothing() async throws {
        try await ask(shown: Self.at(step: 0, eta: 1_793_590_000))
        for (updated, eta) in [(1_793_580_100.0, 1_793_590_000.0), (1_793_580_160, 1_793_590_030)] {
            source.answer = Self.at(step: 0, eta: eta, updated: updated)
            await round()
            clock.advance(300)
        }
        let count = await posts()
        XCTAssertEqual(source.fetched.count, 2)
        XCTAssertEqual(count, 0)
    }

    func testAStepAStateANoteAndAnEstimateAreEachNews() async throws {
        let eta = 1_793_590_000.0
        for (index, changed) in [Self.at(step: 1, eta: eta), Self.at(step: 0, eta: eta, state: "failed"), Self.at(step: 0, note: "2 pods", eta: eta),
                                 Self.at(step: 0, eta: eta + 120), Self.at(step: 0, eta: eta - 120), Self.at(step: 0),
                                 Self.at(step: 0, eta: eta, title: "Another node")].enumerated() {
            let id = "activity-\(index)"
            try await ask(id, shown: Self.at(step: 0, eta: eta))
            source.answer = changed
            await round()
            let found = await post(id)
            let source = try XCTUnwrap(ProgressTracker.read(Data(changed.utf8)).tracker)
            XCTAssertEqual(card(found)?.says(TrackerCard(source)), true, id)
            try await database.delete([ActivityWatch.recordID(for: id)])
            clock.advance(300)
        }
    }

    /// What the post holds of the source: less than its answer, which may be over a document's size.
    func testAPostCarriesOnlyWhatACardDraws() async throws {
        try await ask(shown: nil)
        source.answer = Self.at(step: 1, note: "waiting for ssh")
        await round()
        let json = await post()?.ask.json ?? ""
        for word in ["secret", "history"] { XCTAssertFalse(json.contains(word), json) }
        let reading = ActivityDocument.read(json, now: clock.date, update: true)
        XCTAssertEqual(reading.notes, [], "the phone refuses part of what the hub posts")
        XCTAssertEqual(reading.document.tracker?.focus.note, "waiting for ssh")
        XCTAssertEqual(reading.document.tracker?.owner.session, "s")
    }

    /// Mutants: each change posted as it comes; the spacing kept to each activity, where the pushes
    /// are the app's; the first after a quiet spell held.
    func testChangesInsideTheSpacingAreOnePost() async throws {
        try await ask(shown: Self.at(step: 0))
        source.answer = Self.at(step: 0, note: "one")
        await round()
        var count = await posts()
        XCTAssertEqual(count, 1, "the first change waited")
        try await ask("other", shown: Self.at(step: 0))
        for note in ["two", "three"] {
            clock.advance(40)
            source.answer = Self.at(step: 0, note: note)
            await round()
        }
        count = await posts()
        XCTAssertEqual(count, 1)
        clock.advance(40)
        await round()
        count = await posts()
        XCTAssertEqual(count, 2 + 1, "both activities' news, together")
        let latest = await post()
        XCTAssertEqual(card(latest)?.note, "three")
    }

    /// Mutant: another clock's date ahead holding every change until it comes.
    func testAPostDatedAheadHoldsNothing() async throws {
        try await ask(shown: Self.at(step: 0))
        _ = try await ActivityPosts.post(.update(json: "{}"), for: "other", from: hub, in: database, now: clock.date.addingTimeInterval(3600))
        source.answer = Self.at(step: 1)
        await round()
        let found = await post()
        XCTAssertNotNil(found)
    }

    /// Mutants: the end held by the spacing; the request left, so a source that is over is fetched on;
    /// the dismissal not the phone's own.
    func testTheEndIsNotHeldBackAndEndsTheWatch() async throws {
        try await ask(until: 600, shown: Self.at(step: 0))
        source.answer = Self.at(step: 1)
        await round()
        clock.advance(20)
        source.answer = Self.at(step: 3, state: "done")
        await round()
        guard case .end(let dismiss, .some)? = await post()?.ask else { return XCTFail("no end was posted") }
        XCTAssertEqual(dismiss.flatMap { ToolDates.read($0)?.date }, clock.date.addingTimeInterval(580))
        let ended = await post(), left = await requested()
        XCTAssertEqual(card(ended)?.state, .done)
        XCTAssertFalse(left)
        let fetches = source.fetched.count
        await round()
        XCTAssertEqual(source.fetched.count, fetches)
        try await ask("no-until", shown: Self.at(step: 0))
        await round()
        guard case .end(nil, .some)? = await post("no-until")?.ask else { return XCTFail("an end with no until takes the system's dismissal") }
    }

    /// Mutants: a source out of reach holding the wake its `until` asks for, or saying anything before
    /// it; an end posted, which takes off an activity whose later `until` never reached the request;
    /// the wake posted at every look, or the source of one that is over fetched on.
    func testASourceOutOfReachChangesNothingUntilTheUntil() async throws {
        try await ask(until: 60)
        source.answer = nil
        await round()
        let none = await post()
        XCTAssertNil(none)
        clock.advance(61)
        await round()
        let woken = await post(), fetches = source.fetched.count
        XCTAssertEqual(woken?.ask, ActivityWatcher.wake)
        try await apply(woken)
        clock.advance(300)
        await round()
        let count = await posts()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(source.fetched.count, fetches)
        // The phone knew of a later one, and says so now.
        clock.advance(1)
        try await ask(until: 600)
        await round()
        XCTAssertEqual(source.fetched.count, fetches + 1)
    }

    /// The source moves after the mind's post was applied and before the phone rewrote the request.
    /// Mutant: the watcher's own post taking the place of the only record of the later `until`, so the
    /// source is no longer fetched once the first has come.
    func testALaterUntilOutlivesTheWatchersOwnPost() async throws {
        try await ask(until: 60, shown: Self.at(step: 0))
        clock.advance(10)
        let later = clock.date.addingTimeInterval(3600)
        try await apply(ActivityPosts.post(.update(json: #"{"until": "\#(ToolDates.write(later))"}"#), for: id, from: hub, in: database, now: clock.date))
        source.answer = Self.at(step: 1)
        clock.advance(300)
        await round()
        var found = await post()
        XCTAssertEqual(card(found)?.current, 1)
        try await apply(found)
        source.answer = Self.at(step: 2)
        clock.advance(300)
        await round()
        found = await post()
        XCTAssertEqual(card(found)?.current, 2)
        let request = await database.current(ActivityWatch.recordID(for: id)).flatMap(ActivityWatch.init(record:))
        XCTAssertEqual(request?.until, later)
        XCTAssertNotNil(request?.shown)
    }

    /// Mutant: the lease asked after only as a look begins, so a hub that lost it posts and deletes.
    func testALeaseLostDuringTheFetchWritesNothing() async throws {
        try await ask(shown: Self.at(step: 0))
        source.answer = Self.at(step: 3, state: "done")
        let lease = HeldLease()
        source.during = { lease.held = false }
        let before = await database.writes.count
        await ActivityWatcher(hub: hub, database: database, holds: { lease.held }, fetcher: source, now: { [clock] in clock.date }).round()
        let after = await database.writes.count, left = await requested()
        XCTAssertEqual(source.fetched.count, 1)
        XCTAssertEqual(after, before)
        XCTAssertTrue(left)
    }

    /// Mutant: the lease not asked after again once the request has the later `until`, so a hub that lost
    /// it meanwhile posts.
    func testALeaseLostAsTheUntilIsMovedPostsNothing() async throws {
        try await ask(until: 60, shown: Self.at(step: 0))
        clock.advance(10)
        let later = clock.date.addingTimeInterval(3600)
        let moved = try await ActivityPosts.post(.update(json: #"{"until": "\#(ToolDates.write(later))"}"#), for: id, from: hub, in: database, now: clock.date)
        try await apply(moved)
        source.answer = Self.at(step: 1)
        clock.advance(300)
        let lease = HeldLease(), requestID = ActivityWatch.recordID(for: id)
        await ActivityWatcher(hub: hub, database: database, holds: { [database] in
            // Gone as soon as the request says the later one.
            if await database.current(requestID).flatMap(ActivityWatch.init(record:))?.until == later { lease.held = false }
            return lease.held
        }, fetcher: source, now: { [clock] in clock.date }).round()
        let request = await database.current(requestID).flatMap(ActivityWatch.init(record:)), found = await post()
        XCTAssertEqual(request?.until, later)
        XCTAssertEqual(found?.id, moved.id)
    }

    /// Mutant: a card the phone cut to the system's budget taken as other news than the whole one, which
    /// is then posted, cut and written back for ever.
    func testACardWithoutItsLabelsIsNoNews() async throws {
        let whole = TrackerCard(try XCTUnwrap(ProgressTracker.read(Data(Self.at(step: 1).utf8)).tracker))
        try await ActivityWatch(activity: id, caller: phone, url: "https://h/progress/x", until: nil, shown: whole.withoutLabels.text,
                                started: clock.date, askedAt: clock.date).save(in: database)
        source.answer = Self.at(step: 1)
        await round()
        var count = await posts()
        XCTAssertEqual(count, 0)
        source.answer = Self.at(step: 2)
        await round()
        count = await posts()
        XCTAssertEqual(count, 1)
    }

    /// The other way about: the phone's own word after a post's. Mutant: any post taken for the later.
    func testARequestsUntilAfterAPostIsTheLaterWord() async throws {
        let soon = ToolDates.write(clock.date.addingTimeInterval(60))
        let moved = try await ActivityPosts.post(.update(json: #"{"until": "\#(soon)"}"#), for: id, from: hub, in: database, now: clock.date)
        try await apply(moved)
        clock.advance(10)
        try await ask(until: 3600)
        source.answer = TrackerFixtures.wiki
        clock.advance(300)
        await round()
        let found = await post()
        XCTAssertEqual(found?.id, moved.id)
        XCTAssertEqual(source.fetched.count, 1)
    }

    /// A later `until` posted while the sources were being fetched. Mutant: the wake put over it.
    func testAnUntilPostedDuringTheFetchStands() async throws {
        try await ask(until: 60)
        clock.advance(55)
        let later = ToolDates.write(clock.date.addingTimeInterval(3600))
        source.during = { [database, clock, hub, id] in
            clock.advance(10)
            _ = try? await ActivityPosts.post(.update(json: #"{"until": "\#(later)"}"#), for: id, from: hub, in: database, now: clock.date)
        }
        await round()
        let found = await post()
        let until = found?.ask.json.flatMap { ActivityDocument.read($0, now: clock.date, update: true).document.until }
        XCTAssertEqual(found?.isEnd, false)
        XCTAssertEqual(until, clock.date.addingTimeInterval(3590))
    }

    /// Mutant: the request's `until` gone by though the mind has posted a later one, waiting or
    /// applied and not yet in the request.
    func testAPostedUntilIsTheLaterWord() async throws {
        try await ask(until: 60)
        source.answer = TrackerFixtures.wiki
        clock.advance(10)
        let later = ToolDates.write(clock.date.addingTimeInterval(3600))
        let moved = try await ActivityPosts.post(.update(json: #"{"until": "\#(later)"}"#), for: id, from: hub, in: database, now: clock.date)
        clock.advance(300)
        await round()
        var found = await post()
        XCTAssertEqual(found?.id, moved.id)
        try await apply(moved)
        await round()
        found = await post()
        XCTAssertEqual(found?.id, moved.id)
        clock.advance(3600)
        await round()
        found = await post()
        XCTAssertEqual(found?.ask, ActivityWatcher.wake)
    }

    /// Mutants: a restarted hub saying again what it posted, applied or not; or taking its first fetch
    /// for what the phone shows, so what moved while it was away is never said.
    func testARestartedHubCarriesOn() async throws {
        try await ask(shown: Self.at(step: 0))
        source.answer = Self.at(step: 1)
        await round()
        clock.advance(600)
        await round()
        try await apply(await post())
        await round()
        var count = await posts()
        XCTAssertEqual(count, 1)
        source.answer = Self.at(step: 2)
        await round()
        count = await posts()
        XCTAssertEqual(count, 2)
    }

    /// Mutants: the source fetched with no request; the mind off and the source watched.
    func testADeletedRequestOrAMindElsewhereStopsTheFetching() async throws {
        try await ask()
        source.answer = TrackerFixtures.wiki
        await round(holds: false)
        XCTAssertEqual(source.fetched.count, 0)
        await round()
        XCTAssertEqual(source.fetched.count, 1)
        try await database.delete([ActivityWatch.recordID(for: id)])
        await round()
        XCTAssertEqual(source.fetched.count, 1)
    }

    /// Mutant: an end of the mind's followed by the watch, or fetched for again once it is applied.
    func testTheMindsOwnEndEndsTheWatch() async throws {
        try await ask()
        let end = try await ActivityPosts.post(.end(dismiss: nil, json: nil), for: id, from: hub, in: database, now: clock.date)
        try await apply(end)
        source.answer = Self.at(step: 1)
        await round()
        let left = await requested(), found = await post()
        XCTAssertFalse(left)
        XCTAssertEqual(source.fetched.count, 0)
        XCTAssertEqual(found?.id, end.id)
    }

    /// Nobody tells anyone the person took the activity off. Mutant: a request with no end of its own.
    func testARequestIsOverTwelveHoursAfterTheStart() async throws {
        try await ask()
        source.answer = TrackerFixtures.wiki
        clock.advance(12 * 3600 + 1)
        await round()
        let left = await requested()
        XCTAssertFalse(left)
        XCTAssertEqual(source.fetched.count, 0)
    }

    /// Mutant: the request deleted though its end was never saved, so the activity is left up.
    func testAnEndThatWasNotSavedKeepsTheRequest() async throws {
        try await ask(shown: Self.at(step: 0))
        source.answer = Self.at(step: 3, state: "done")
        await round(over: RefusesPosts(inner: database))
        let kept = await requested()
        XCTAssertTrue(kept)
        await round()
        let found = await post(), left = await requested()
        XCTAssertEqual(found?.isEnd, true)
        XCTAssertFalse(left)
    }

    /// Mutant: a change whose save failed taken as said.
    func testASaveThatFailedIsMadeAgain() async throws {
        try await ask(shown: Self.at(step: 0))
        source.answer = Self.at(step: 1)
        await round(over: RefusesPosts(inner: database))
        var found = await post()
        XCTAssertNil(found)
        await round()
        found = await post()
        XCTAssertNotNil(found)
    }

    /// Any writer of the private database can write a request. Mutant: its URL fetched unjudged.
    func testOnlyASourceTheReaderTakesIsFetched() async throws {
        source.answer = TrackerFixtures.wiki
        for (index, url) in ["file:///etc/hosts", "ftp://h/x", "https://", "https://h/" + String(repeating: "x", count: 600)].enumerated() {
            try await ask("bad-\(index)", url: url)
        }
        await round()
        XCTAssertEqual(source.fetched, [])
    }
}

/// A source whose answer the test sets; nil is one out of reach.
private final class Source: TrackerFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var said: String?
    private var asked: [URL] = []
    var answer: String? { get { lock.withLock { said } } set { lock.withLock { said = newValue } } }
    var fetched: [URL] { lock.withLock { asked } }
    /// What happens while a fetch is out.
    var during: (@Sendable () async -> Void)? { get { lock.withLock { meanwhile } } set { lock.withLock { meanwhile = newValue } } }
    private var meanwhile: (@Sendable () async -> Void)?
    func fetch(_ url: URL) async -> Data? {
        await during?()
        return lock.withLock {
            asked.append(url)
            return said.map { Data($0.utf8) }
        }
    }
}

private final class HeldLease: @unchecked Sendable {
    private let lock = NSLock()
    private var here = true
    var held: Bool { get { lock.withLock { here } } set { lock.withLock { here = newValue } } }
}

private struct RefusesPosts: ForwardingDatabase, ZoneDatabase {
    let inner: InMemoryRecordDatabase
    var base: any RecordDatabase { inner }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet))
    }
    func delete(_ ids: [RecordID]) async throws { try await inner.delete(ids) }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges { try await inner.changes(ofType: type, since: token) }
}
