import TopoTools
import XCTest

@testable import Topo

/// A slot that polls a URL (`SlotPoll`, `SurfaceProvider`): what a fetch keeps and draws, that a
/// failure of any kind keeps the last good document and says why, and that the fetch made for a
/// timeline is its own slot's alone, shared by every widget on the slot.
final class SlotPollTests: XCTestCase {
    private var folder: URL!
    private var store: SurfaceStore!
    private var server: Server!
    private var clock: Clock!

    private let a = "https://example.com/a.json"
    private let b = "https://example.com/b.json"

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("slot-poll-\(UUID().uuidString)", isDirectory: true)
        store = SurfaceStore(folder: folder)
        server = Server()
        clock = Clock(Date(timeIntervalSince1970: 1_800_000_000))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// What the URLs answer, and which were asked, in order. A closed gate holds every fetch
    /// until it is opened.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: Result<Data, URLFetch.Failure>] = [:]
        private var log: [String] = []
        let gate = Gate()

        func answer(_ url: String, _ result: Result<Data, URLFetch.Failure>) { lock.withLock { answers[url] = result } }
        func answer(_ url: String, text: String) { answer(url, .success(Data(text.utf8))) }
        var asked: [String] { lock.withLock { log } }

        func fetch(_ url: URL) async -> Result<Data, URLFetch.Failure> {
            lock.withLock { log.append(url.absoluteString) }
            await gate.pass()
            return lock.withLock { answers[url.absoluteString] } ?? .failure(.status(404))
        }
    }

    private actor Gate {
        private var open = true
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func close() { open = false }
        func pass() async {
            guard !open else { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func release() {
            open = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    private final class Done: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func set() { lock.withLock { done = true } }
        var isSet: Bool { lock.withLock { done } }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        init(_ date: Date) { self.date = date }
        var now: Date { lock.withLock { date } }
        func advance(minutes: Int) { lock.withLock { date += TimeInterval(minutes * 60) } }
    }

    private func poller(flights: SlotPoll.Flights = SlotPoll.Flights()) -> SlotPoll {
        let (server, clock) = (server!, clock!)
        return SlotPoll(store: store, fetch: { await server.fetch($0) }, now: { clock.now }, flights: flights)
    }

    private static func document(_ words: String, extra: String = "") -> String {
        #"{"version": 1, \#(extra)"families": {"systemSmall": {"kind": "text", "text": "\#(words)"}}}"#
    }

    /// Sets `slot` as the mind would, its document saying `words` and polling `url`.
    @discardableResult
    private func set(_ slot: String, _ words: String, polling url: String?, every: Int = 15, extra: String = "") throws -> Int {
        var document = WidgetDocument.read(Self.document(words, extra: extra)).document
        document.poll = url.map { WidgetPoll(url: $0, every: every) }
        return try store.write(document, slot: slot)
    }

    private func drawn(_ slot: String, at date: Date? = nil) -> String? {
        guard case .drawn(let node, _, _, _) = SurfaceProvider.surface(slot: slot, family: .systemSmall, at: date ?? clock.now, store: store),
              case .text(let text) = node else { return nil }
        return text.text
    }

    private func refresh(_ slot: String, _ poller: SlotPoll? = nil) async throws {
        let poll = try XCTUnwrap(store.read(slot: slot)?.document.poll)
        await (poller ?? self.poller()).refresh(slot: slot, poll: poll)
    }

    private func state(_ slot: String) throws -> String {
        let poll = try XCTUnwrap(store.read(slot: slot)?.document.poll)
        return WidgetSlotEdits.pollState(slot: slot, poll: poll, store: store, now: clock.now)
    }

    // MARK: What a fetch keeps

    /// A 2xx is read as `topo widget set` reads a document and drawn in place of the set one, and
    /// the listing says when it was fetched.
    func testATwoHundredIsKeptAndDrawn() async throws {
        try set("news", "set", polling: a)
        XCTAssertEqual(drawn("news"), "set", "nothing fetched yet draws the set document")
        XCTAssertEqual(try state("news"), "not fetched yet; drawing the set document")
        server.answer(a, text: Self.document("fetched"))
        try await refresh("news")
        XCTAssertEqual(server.asked, [a])
        XCTAssertEqual(drawn("news"), "fetched")
        XCTAssertEqual(try state("news"), "fetched \(ToolDates.write(clock.now)): ok")
    }

    /// Every way a fetch fails keeps the last document fetched, drawn as it was, and the listing
    /// says why and whose drawing stands: never the default design, never blank.
    func testEveryFailureKeepsTheLastGoodDocument() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("good"))
        try await refresh("news")
        let good = clock.now
        let failures: [(Result<Data, URLFetch.Failure>, String)] = [
            (.failure(.status(503)), "answered 503"),
            (.failure(.timedOut(8)), "no answer within 8 s"),
            (.failure(.offline), "no network"),
            (.failure(.overCap(WidgetDocument.byteLimit)), "answered more than 16 KB"),
            (.failure(.encoded), "answered compressed, and only a plain body is taken"),
            (.failure(.status(302)), "answered 302, a redirect, not followed"),
            (.success(Data("{".utf8)), "the document is not JSON"),
            (.success(Data(#"{"version": 1, "families": {"systemSmall": {"kind": "toggle", "id": "x"}}}"#.utf8)),
             "the document draws no family: families.systemSmall.kind is toggle, and a polled document draws no control, since a tap is judged against the slot's set document, so it was dropped"),
        ]
        for (answer, why) in failures {
            clock.advance(minutes: 15)
            server.answer(a, answer)
            try await refresh("news")
            XCTAssertEqual(drawn("news"), "good", "\(why): the last good document was not drawn")
            XCTAssertEqual(try state("news"), "poll failed: \(why), drawing \(ToolDates.write(good))'s; tried \(ToolDates.write(clock.now))")
        }
        XCTAssertEqual(server.asked.count, failures.count + 1)
    }

    /// A slot whose poll has never answered draws its set document, and says so.
    func testAFailureWithNothingFetchedDrawsTheSetDocument() async throws {
        try set("news", "set", polling: a)
        server.answer(a, .failure(.noHost))
        try await refresh("news")
        XCTAssertEqual(drawn("news"), "set")
        XCTAssertEqual(try state("news"), "poll failed: host not found, drawing the set document; tried \(ToolDates.write(clock.now))")
    }

    /// A poll moved to another URL draws the set document until the new URL answers: what the old
    /// one fetched is never drawn under the new.
    func testAChangedURLDrawsTheSetDocumentUntilTheNewOneAnswers() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("from a"))
        try await refresh("news")
        XCTAssertEqual(drawn("news"), "from a")
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: b, every: 15), slot: "news"))
        XCTAssertEqual(drawn("news"), "set")
        try await refresh("news")
        XCTAssertEqual(server.asked, [a, b], "a new URL is due at once")
        XCTAssertEqual(drawn("news"), "set", "b failed, and a's document is not b's")
        clock.advance(minutes: 15)
        server.answer(b, text: Self.document("from b"))
        try await refresh("news")
        XCTAssertEqual(drawn("news"), "from b")
        XCTAssertTrue(try store.setPoll(nil, slot: "news"))
        XCTAssertEqual(drawn("news"), "set", "a slot that polls nothing draws its own document")
    }

    /// A polled document is drawn with the slot's revision, whole-widget tap and `until`, and none
    /// of its own: past the slot's `until` the default is drawn, as for any slot.
    func testThePolledDocumentTakesTheSlotsTapUntilAndRevision() async throws {
        let until = clock.now + 3600
        let revision = try set("news", "set", polling: a,
                               extra: #""tap": {"kind": "open"}, "until": "\#(WidgetReader.dates.string(from: until))", "#)
        server.answer(a, text: Self.document("fetched", extra: #""tap": {"kind": "turn"}, "until": "2099-01-01T00:00:00Z", "#))
        try await refresh("news")
        guard case .drawn(let node, let context, _, let tap) = SurfaceProvider.surface(slot: "news", family: .systemSmall, at: clock.now, store: store),
              case .text(let text) = node else { return XCTFail("not drawn") }
        XCTAssertEqual(text.text, "fetched")
        XCTAssertEqual(context.revision, revision)
        XCTAssertEqual(tap, .open)
        XCTAssertEqual(store.polledNotes(slot: "news"), ["tap is the slot's own, kept from the document set on it, and was not read",
                                                         "until is the slot's own, kept from the document set on it, and was not read"])
        XCTAssertNotEqual(drawn("news", at: until + 1), "fetched", "drawn past the slot's until")
    }

    /// A fetched document's advice is kept with its notes and listed as `set` lists it, so a
    /// chart the reader advises on says so whether it was set or fetched.
    func testAFetchedDocumentsAdviceIsKeptWithItsNotes() async throws {
        try set("news", "set", polling: a)
        let points = "[" + (0..<100).map { "[\($0),\(($0 * 37) % 100)]" }.joined(separator: ",") + "]"
        let chart = #"{"kind": "chart", "series": [{"points": \#(points)}], "x": {"min": -10}}"#
        let text = #"{"version": 1, "families": {"systemSmall": \#(chart)}}"#
        let advice = WidgetDocument.read(text, polled: true).advice
        XCTAssertFalse(advice.isEmpty, "the chart drew no advice")
        server.answer(a, text: text)
        try await refresh("news")
        XCTAssertEqual(store.polledNotes(slot: "news"), advice.map { "advice: \($0)" })
    }

    // MARK: When a fetch is made

    /// One fetch an interval: two asks at once make one, the next is made `every` minutes on,
    /// and a try marked and never answered (the extension stopped mid-fetch) is not made again
    /// at every ask.
    func testAFetchIsMadeOnlyWhenOneIsDue() async throws {
        try set("news", "set", polling: a, every: 30)
        server.answer(a, text: Self.document("fetched"))
        try await refresh("news")
        try await refresh("news")
        XCTAssertEqual(server.asked.count, 1)
        clock.advance(minutes: 29)
        try await refresh("news")
        XCTAssertEqual(server.asked.count, 1)
        clock.advance(minutes: 1)
        try await refresh("news")
        XCTAssertEqual(server.asked.count, 2)

        clock.advance(minutes: 30)
        XCTAssertTrue(try store.markPoll(slot: "news", url: a, every: 30, at: clock.now), "a try marked, then the process stopped")
        clock.advance(minutes: 1)
        try await refresh("news")
        XCTAssertEqual(server.asked.count, 2)
        XCTAssertEqual(try state("news"), "poll failed: no answer, drawing \(ToolDates.write(clock.now - 31 * 60))'s; tried \(ToolDates.write(clock.now - 60))")
    }

    /// Asks for one slot while its fetch is out, as two placed widgets or two families make,
    /// wait for that fetch and draw what it kept.
    func testAsksWhileAFetchIsOutShareIt() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("fetched"))
        await server.gate.close()
        let poller = poller()
        let poll = try XCTUnwrap(store.read(slot: "news")?.document.poll)
        let first = Task { await poller.refresh(slot: "news", poll: poll) }
        for _ in 0..<200 where server.asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let done = Done()
        let second = Task { await poller.refresh(slot: "news", poll: poll); done.set() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(done.isSet, "the second ask did not wait for the fetch out")
        await server.gate.release()
        await first.value
        await second.value
        XCTAssertEqual(server.asked, [a])
        XCTAssertEqual(drawn("news"), "fetched")
    }

    /// A fetch a clear, a new poll or a sign-out part-way overtook keeps nothing: the slot gone
    /// stays gone, and the old URL's answer is not kept under the new.
    func testAFetchOvertakenByAClearOrANewPollKeepsNothing() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("late"))
        await server.gate.close()
        let poller = poller()
        let poll = try XCTUnwrap(store.read(slot: "news")?.document.poll)
        let cleared = Task { await poller.refresh(slot: "news", poll: poll) }
        for _ in 0..<200 where server.asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try store.remove(slot: "news")
        await server.gate.release()
        await cleared.value
        XCTAssertNil(store.polls()["news"], "a fetch the clear overtook kept its document")

        await server.gate.close()
        try set("news", "set", polling: a)
        let moved = Task { await poller.refresh(slot: "news", poll: poll) }
        for _ in 0..<200 where server.asked.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: b, every: 15), slot: "news"))
        await server.gate.release()
        await moved.value
        XCTAssertNil(store.polled(slot: "news", url: a))
        XCTAssertEqual(drawn("news"), "set")

        // A sign-out part-way: the slot's document gone, `_polls.json` not yet.
        try store.remove(slot: "news")
        await server.gate.close()
        try set("news", "set", polling: a)
        let signedOut = Task { await poller.refresh(slot: "news", poll: poll) }
        for _ in 0..<200 where server.asked.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        try FileManager.default.removeItem(at: store.url(slot: "news"))
        await server.gate.release()
        await signedOut.value
        XCTAssertNil(store.polls()["news"]?.document, "a fetch a sign-out overtook kept its document")
    }

    /// A slow fetch landing after the poll moved away and back is not kept as the later try's:
    /// what a URL fetched is drawn only under the try that fetched it.
    func testASlowFetchLandingAfterThePollMovedAwayAndBackIsNotKept() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("from a"))
        try await refresh("news")
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: b, every: 15), slot: "news"))
        server.answer(b, text: Self.document("from b, late"))
        await server.gate.close()
        let poller = poller()
        let late = WidgetPoll(url: b, every: 15)
        let slow = Task { await poller.refresh(slot: "news", poll: late) }
        for _ in 0..<200 where server.asked.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: a, every: 15), slot: "news"))
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: b, every: 15), slot: "news"))
        XCTAssertTrue(try store.markPoll(slot: "news", url: b, every: 15, at: clock.now + 1), "b's next try, marked meanwhile")
        await server.gate.release()
        await slow.value
        XCTAssertNotEqual(drawn("news"), "from b, late")
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: a, every: 15), slot: "news"))
        XCTAssertNotEqual(drawn("news"), "from b, late", "b's document drawn under a")
    }

    /// A poll set off and back while its fetch is out, by any route that writes the slot (the
    /// mind's `poll`, its `set`, or a record followed from the hub), keeps nothing of that fetch,
    /// and the next fetch is due at once.
    func testAPollSetOffAndBackWhileItsFetchIsOutKeepsNothingAndFetchesAgain() async throws {
        let routes: [(String, () throws -> Void)] = [
            ("poll", {
                XCTAssertTrue(try self.store.setPoll(nil, slot: "news"))
                XCTAssertTrue(try self.store.setPoll(WidgetPoll(url: self.a, every: 15), slot: "news"))
            }),
            ("set", {
                try self.set("news", "set", polling: nil)
                try self.set("news", "set", polling: self.a)
            }),
            ("follow", {
                var document = try XCTUnwrap(self.store.read(slot: "news")?.document)
                let poll = document.poll
                document.poll = nil
                try self.store.keep(document, slot: "news")
                document.poll = poll
                try self.store.keep(document, slot: "news")
            }),
        ]
        for (route, offAndBack) in routes {
            try store.removeEverything()
            try set("news", "set", polling: a)
            server.answer(a, text: Self.document("late"))
            await server.gate.close()
            let poller = poller()
            let poll = try XCTUnwrap(store.read(slot: "news")?.document.poll)
            let asked = server.asked.count
            let slow = Task { await poller.refresh(slot: "news", poll: poll) }
            for _ in 0..<200 where server.asked.count == asked { try await Task.sleep(for: .milliseconds(10)) }
            try offAndBack()
            await server.gate.release()
            await slow.value
            XCTAssertNil(store.polled(slot: "news", url: a), "\(route): the overtaken fetch was kept")
            XCTAssertEqual(try state("news"), "not fetched since the poll was set; drawing the set document", route)
            XCTAssertEqual(SurfaceProvider.pollDue(slot: "news", store: store, now: clock.now), clock.now + SurfaceProvider.pollLeast, route)
            server.answer(a, text: Self.document("fresh"))
            try await refresh("news")
            XCTAssertEqual(server.asked.count, asked + 2, "\(route): no fetch made at once")
            XCTAssertEqual(drawn("news"), "fresh", route)
        }
    }

    /// A write of the slot that leaves its poll as it is overtakes no fetch.
    func testAWriteThatLeavesThePollKeepsItsFetch() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("fetched"))
        await server.gate.close()
        let poller = poller()
        let poll = try XCTUnwrap(store.read(slot: "news")?.document.poll)
        let out = Task { await poller.refresh(slot: "news", poll: poll) }
        for _ in 0..<200 where server.asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try set("news", "set again", polling: a)
        await server.gate.release()
        await out.value
        XCTAssertEqual(drawn("news"), "fetched")
    }

    /// After a poll moved away and back, the listing says the poll was set since and whose
    /// drawing stands, and the timeline is asked again a minute on.
    func testTheListingAfterThePollMovedAwayAndBackSaysWhatIsDrawn() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("from a"))
        try await refresh("news")
        let fetched = clock.now
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: b, every: 15), slot: "news"))
        try await refresh("news")
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: a, every: 15), slot: "news"))
        XCTAssertEqual(drawn("news"), "from a")
        XCTAssertEqual(try state("news"), "not fetched since the poll was set; drawing \(ToolDates.write(fetched))'s")
        XCTAssertEqual(SurfaceProvider.pollDue(slot: "news", store: store, now: clock.now), clock.now + SurfaceProvider.pollLeast)
    }

    /// A try is marked only while the slot still polls its URL, so a timeline that read the slot
    /// before a change of poll, a clear or a sign-out leaves no record behind.
    func testATryIsMarkedOnlyWhileTheSlotPollsItsURL() throws {
        try set("news", "set", polling: a)
        XCTAssertTrue(try store.setPoll(WidgetPoll(url: b, every: 15), slot: "news"))
        XCTAssertFalse(try store.markPoll(slot: "news", url: a, every: 15, at: clock.now))
        try store.remove(slot: "news")
        XCTAssertFalse(try store.markPoll(slot: "news", url: b, every: 15, at: clock.now))
        XCTAssertNil(store.polls()["news"])
    }

    /// A slot written where none was keeps no poll record, so a removal stopped after the
    /// document went leaves nothing a later slot of the same name draws or waits on.
    func testASlotWrittenWhereNoneWasKeepsNoPollRecord() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("old"))
        try await refresh("news")
        XCTAssertEqual(drawn("news"), "old")
        try FileManager.default.removeItem(at: store.url(slot: "news"))
        try set("news", "set", polling: a)
        XCTAssertEqual(drawn("news"), "set", "a removed slot's fetch drawn under the new one")
        server.answer(a, text: Self.document("new"))
        try await refresh("news")
        XCTAssertEqual(drawn("news"), "new", "the new slot's fetch waited on the removed one's")
    }

    /// A fetched document with no tree for the family drawn falls back to the set document's,
    /// never the default.
    func testAFamilyTheFetchedDocumentLacksDrawsTheSetDocument() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: #"{"version": 1, "families": {"systemMedium": {"kind": "text", "text": "medium"}}}"#)
        try await refresh("news")
        XCTAssertEqual(drawn("news"), "set")
        guard case .drawn(let node, _, _, _) = SurfaceProvider.surface(slot: "news", family: .systemMedium, at: clock.now, store: store),
              case .text(let text) = node else { return XCTFail("not drawn") }
        XCTAssertEqual(text.text, "medium")
    }

    /// A slot cleared takes what its poll fetched with it.
    func testAClearTakesThePolledDocument() async throws {
        try set("news", "set", polling: a)
        server.answer(a, text: Self.document("fetched"))
        try await refresh("news")
        XCTAssertNotNil(store.polls()["news"]?.document)
        try store.remove(slot: "news")
        XCTAssertNil(store.polls()["news"])
        XCTAssertEqual(store.slots(), [])
    }

    /// The fetch a slot's poll makes unless a test gives its own: 8 s for the whole, the reader's
    /// 16 KB, and the body plain.
    func testThePollsOwnFetchIsBoundedAndPlain() {
        XCTAssertEqual(SlotPoll.request.deadline, .seconds(8))
        XCTAssertEqual(WidgetPoll.deadline, .seconds(8))
        XCTAssertEqual(SlotPoll.request.cap, WidgetDocument.byteLimit)
        XCTAssertTrue(SlotPoll.request.plain)
    }

    // MARK: Per slot

    /// The fetch a timeline makes is its own slot's: two slots fetch two URLs, a second widget
    /// on a slot (or another family) shares the first's, and a slot that polls nothing, or none
    /// picked, fetches nothing.
    func testATimelineFetchesItsOwnSlotsURLAlone() async throws {
        try set("one", "one", polling: a)
        try set("two", "two", polling: b)
        try set("plain", "plain", polling: nil)
        server.answer(a, text: Self.document("from a"))
        server.answer(b, text: Self.document("from b"))
        let poller = poller()
        await SurfaceProvider.poll(slot: "one", store: store) { _ in poller }
        XCTAssertEqual(server.asked, [a])
        await SurfaceProvider.poll(slot: "one", store: store) { _ in poller }
        XCTAssertEqual(server.asked, [a], "a second widget on the slot fetched again")
        await SurfaceProvider.poll(slot: "plain", store: store) { _ in poller }
        await SurfaceProvider.poll(slot: nil, store: store) { _ in poller }
        XCTAssertEqual(server.asked, [a])
        await SurfaceProvider.poll(slot: "two", store: store) { _ in poller }
        XCTAssertEqual(server.asked, [a, b])
        XCTAssertEqual(drawn("one"), "from a")
        XCTAssertEqual(drawn("two"), "from b")
        XCTAssertEqual(drawn("plain"), "plain")
    }

    /// A polled slot's timeline is asked for again when its next fetch is due, and no sooner
    /// than a minute on when that has passed.
    func testAPolledSlotsTimelineIsAskedAgainAtItsNextFetch() async throws {
        try set("news", "set", polling: a, every: 20)
        let now = clock.now
        XCTAssertEqual(SurfaceProvider.timeline(slot: "news", family: .systemSmall, now: now, store: store).policy, .after(now + 20 * 60))
        server.answer(a, .failure(.offline))
        try await refresh("news")
        clock.advance(minutes: 5)
        XCTAssertEqual(SurfaceProvider.timeline(slot: "news", family: .systemSmall, now: clock.now, store: store).policy, .after(now + 20 * 60))
        clock.advance(minutes: 30)
        XCTAssertEqual(SurfaceProvider.timeline(slot: "news", family: .systemSmall, now: clock.now, store: store).policy,
                       .after(clock.now + SurfaceProvider.pollLeast))
        try set("plain", "plain", polling: nil)
        XCTAssertEqual(SurfaceProvider.timeline(slot: "plain", family: .systemSmall, now: clock.now, store: store).policy, .never)
    }
}
