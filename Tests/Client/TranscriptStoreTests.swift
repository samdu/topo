import TopoCore
import TopoCoreTesting
import XCTest

@testable import Topo

@MainActor
final class TranscriptStoreTests: XCTestCase {
    private let device = DeviceID("watch-test")

    /// Defaults of its own per test, so a remembered send in one does not
    /// reach another — and so the suite never writes to the real ones.
    private func makeDefaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: "topo.tests.\(UUID().uuidString)")!
        return defaults
    }

    private func store(_ database: any RecordDatabase,
                       ensureZone: @escaping @Sendable () async throws -> Void = {},
                       defaults: UserDefaults? = nil) -> TranscriptStore {
        TranscriptStore(database: database, device: device, ensureZone: ensureZone,
                        defaults: defaults ?? makeDefaults())
    }

    /// Puts turns in the log the way another device would have.
    private func write(_ database: any RecordDatabase, _ lines: [(TurnRole, String)],
                       device: DeviceID = DeviceID("phone")) async throws {
        let writer = try await TurnLog(database: database).writer(for: device)
        var parents: [TurnRef] = []
        for (index, line) in lines.enumerated() {
            let turn = try await writer.append(line.0, line.1, parents: parents,
                                               at: Date(timeIntervalSince1970: TimeInterval(index + 1)))
            parents = [turn.ref]
        }
    }

    func testReadsTheLogInOrder() async throws {
        let database = InMemoryRecordDatabase()
        try await write(database, [(.person, "first"), (.assistant, "second")])

        let store = store(database)
        await store.refresh()

        XCTAssertEqual(store.phase, .ready)
        XCTAssertEqual(store.turns.map(\.text), ["first", "second"])
        XCTAssertNil(store.notice)
    }

    func testAnEmptyLogIsReadyAndEmpty() async {
        let store = store(InMemoryRecordDatabase())
        await store.refresh()
        XCTAssertEqual(store.phase, .ready)
        XCTAssertTrue(store.turns.isEmpty)
    }

    func testSendingAppendsAPersonTurnFromThisDevice() async throws {
        let database = InMemoryRecordDatabase()
        try await write(database, [(.person, "first"), (.assistant, "second")])
        let store = store(database)
        await store.refresh()

        await store.send("  what did I forget  ")

        XCTAssertEqual(store.turns.map(\.text), ["first", "second", "what did I forget"])
        let last = try XCTUnwrap(store.turns.last)
        XCTAssertEqual(last.role, .person, "a limb writes the person's turn, never the assistant's")
        XCTAssertEqual(last.ref.device, device)
        XCTAssertEqual(last.parents, [store.turns[1].ref], "it continues from the head it read")
        XCTAssertNil(store.notice)
    }

    /// A limb's typed turn in the spoken mark's form is written escaped (`SpokenMark.typed`), so
    /// no mind reads it as spoken, and its words read back whole.
    func testATypedTurnInTheSpokenMarksFormIsWrittenEscaped() async throws {
        let database = InMemoryRecordDatabase()
        let store = store(database)
        await store.refresh()
        let literal = SpokenMark.marked("not said")
        await store.send(literal)
        let last = try XCTUnwrap(store.turns.last)
        XCTAssertEqual(last.text, SpokenMark.typed(literal))
        XCTAssertFalse(SpokenMark.isSpoken(last.text))
        XCTAssertEqual(SpokenMark.words(in: last.text), literal)
    }

    func testSendingNothingWritesNothing() async {
        let database = InMemoryRecordDatabase()
        let store = store(database)
        await store.send("   ")
        await store.refresh()
        XCTAssertTrue(store.turns.isEmpty)
    }

    func testAFailedZoneCreationIsSaidAndTheTurnIsKept() async {
        let database = InMemoryRecordDatabase()
        let store = store(database, ensureZone: { throw RecordDatabaseError.unavailable(underlying: CancellationError()) })

        await store.send("hello")

        XCTAssertTrue(store.turns.isEmpty)
        XCTAssertEqual(store.outbox, ["hello"], "nothing said is dropped")
        XCTAssertNotNil(store.notice, "a send that did not land says so")
    }

    func testAForkIsSaid() async throws {
        let database = InMemoryRecordDatabase()
        let log = TurnLog(database: database)
        let phone = try await log.writer(for: DeviceID("phone"))
        let root = try await phone.append(.person, "root", parents: [], at: Date(timeIntervalSince1970: 1))
        _ = try await phone.append(.assistant, "left", parents: [root.ref], at: Date(timeIntervalSince1970: 2))
        let hub = try await log.writer(for: DeviceID("hub"))
        _ = try await hub.append(.assistant, "right", parents: [root.ref], at: Date(timeIntervalSince1970: 3))

        let store = store(database)
        await store.refresh()

        XCTAssertEqual(store.turns.count, 3, "both branches are shown")
        XCTAssertEqual(store.notice, "Two devices carried on from the same point. Both are below.")
    }

    func testARetryAfterALostAcknowledgementDoesNotWriteTheTurnTwice() async throws {
        // CloudKit can lose the acknowledgement and keep the write. The
        // person presses send again; the same nonce recovers the turn that
        // is already there rather than saying it twice.
        let database = FailingDatabase(InMemoryRecordDatabase())
        let store = store(database)
        await database.setFailAfterSave(true)

        await store.send("call Helen")

        XCTAssertEqual(store.outbox, ["call Helen"], "the send is queued because it was not acknowledged")
        await database.setFailAfterSave(false)
        await store.flush()

        XCTAssertEqual(store.turns.map(\.text), ["call Helen"], "one turn, not two")
        XCTAssertTrue(store.outbox.isEmpty)
    }

    /// A watch cue drained twice is one turn: a nonce already queued, or already in the log, is
    /// answered as sent and queues nothing, and a store that has not read the log queues nothing.
    func testSendWithNonceDeduplicates() async throws {
        let database = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let unread = store(database, defaults: defaults)
        let refusedUnread = await unread.send("widget lamp: on", nonce: "cue-1")
        XCTAssertFalse(refusedUnread, "a store that has not read the log answered for it")
        XCTAssertTrue(unread.outbox.isEmpty)

        let first = store(database, defaults: defaults)
        await first.refresh()
        let queued = await first.send("widget lamp: on", nonce: "cue-1")
        XCTAssertTrue(queued)
        let again = await first.send("widget lamp: on", nonce: "cue-1")
        XCTAssertTrue(again)
        await first.refresh()
        XCTAssertEqual(first.turns.filter { $0.nonce == "cue-1" }.count, 1)

        // Landed: a relaunch that drains the same cue finds the nonce in the log.
        let relaunched = store(database, defaults: makeDefaults())
        await relaunched.refresh()
        let landed = await relaunched.send("widget lamp: on", nonce: "cue-1")
        XCTAssertTrue(landed)
        XCTAssertTrue(relaunched.outbox.isEmpty, "a nonce in the log was queued again")
        await relaunched.refresh()
        XCTAssertEqual(relaunched.turns.filter { $0.nonce == "cue-1" }.count, 1)
    }

    /// Pending: with the nonce still on the line (every save refused), the same cue answers as
    /// queued without a second entry, and a relaunch holding that outbox does too; a store whose
    /// read failed answers for nothing.
    func testSendWithNoncePendingIsNotQueuedTwice() async throws {
        let database = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        let first = store(database, defaults: defaults)
        await first.refresh()
        await database.setFailure(RecordDatabaseError.unavailable(underlying: CancellationError()))
        let queued = await first.send("widget lamp: on", nonce: "cue-2")
        XCTAssertTrue(queued)
        let again = await first.send("widget lamp: on", nonce: "cue-2")
        XCTAssertTrue(again)
        XCTAssertEqual(first.outbox, ["widget lamp: on"])

        let relaunched = store(database, defaults: defaults)
        let pending = await relaunched.send("widget lamp: on", nonce: "cue-2")
        XCTAssertTrue(pending, "a nonce on the line was not answered as queued")
        XCTAssertEqual(relaunched.outbox, ["widget lamp: on"])

        let unread = store(database, defaults: makeDefaults())
        await unread.refresh()
        let refused = await unread.send("widget lamp: on", nonce: "cue-3")
        XCTAssertFalse(refused, "a store whose read failed answered for the log")
        XCTAssertTrue(unread.outbox.isEmpty)
    }

    func testDifferentWordsAreADifferentTurn() async throws {
        let database = FailingDatabase(InMemoryRecordDatabase())
        let store = store(database)
        await database.setFailAfterSave(true)
        await store.send("call Helen")
        await database.setFailAfterSave(false)

        await store.send("call Helen back")

        XCTAssertEqual(store.turns.map(\.text), ["call Helen", "call Helen back"],
                       "the first turn committed; the second is a new thing said")
    }

    func testSayingSomethingNewDoesNotDropWhatDidNotSend() async throws {
        // A turn that failed outright is still owed. Speaking again queues
        // behind it rather than taking its place.
        let database = FailingDatabase(InMemoryRecordDatabase())
        let store = store(database)
        await database.setFailure(RecordDatabaseError.unavailable(underlying: CancellationError()))

        await store.send("call Helen")
        await store.send("and book the flights")
        XCTAssertEqual(store.outbox, ["call Helen", "and book the flights"])

        await database.setFailure(nil)
        await store.flush()

        XCTAssertEqual(store.turns.map(\.text), ["call Helen", "and book the flights"],
                       "both, in the order they were said")
        XCTAssertTrue(store.outbox.isEmpty)
    }

    func testTheQueueDrainsOnTheNextRead() async throws {
        let database = FailingDatabase(InMemoryRecordDatabase())
        let store = store(database)
        await database.setFailure(RecordDatabaseError.unavailable(underlying: CancellationError()))
        await store.send("call Helen")
        await database.setFailure(nil)

        let loop = Task { await store.refreshing(every: .milliseconds(10)) }
        defer { loop.cancel() }
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(store.turns.map(\.text), ["call Helen"],
                       "a send that failed on a bad minute goes with the next read")
        XCTAssertTrue(store.outbox.isEmpty)
    }

    func testRefreshingStopsWhenItsTaskIsCancelled() async throws {
        let database = InMemoryRecordDatabase()
        try await write(database, [(.person, "first")])
        let store = store(database)

        let loop = Task { await store.refreshing(every: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.turns.map(\.text), ["first"])
        loop.cancel()
        _ = await loop.value

        // A turn written after the loop stopped is not picked up: the loop
        // is the only thing reading.
        try await write(database, [(.assistant, "second")], device: DeviceID("hub"))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(store.turns.map(\.text), ["first"])
    }

    func testRefreshingPicksUpTurnsWrittenWhileTheScreenIsOpen() async throws {
        let database = InMemoryRecordDatabase()
        try await write(database, [(.person, "first")])
        let store = store(database)
        let loop = Task { await store.refreshing(every: .milliseconds(10)) }
        defer { loop.cancel() }

        try await Task.sleep(for: .milliseconds(30))
        try await write(database, [(.assistant, "second")], device: DeviceID("hub"))
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(Set(store.turns.map(\.text)), ["first", "second"])
    }

    func testAnUnsentTurnSurvivesARelaunch() async throws {
        // The app went away between the write and its acknowledgement. What
        // the person said is still owed an answer, so the next launch knows
        // about it.
        let database = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        await database.setFailAfterSave(true)
        await store(database, defaults: defaults).send("call Helen")

        let relaunched = store(database, defaults: defaults)

        XCTAssertEqual(relaunched.outbox, ["call Helen"])
    }

    func testARelaunchedRetryFindsTheCommittedTurnInsteadOfWritingASecond() async throws {
        // The marker TopoCore saves under the nonce is what makes the retry
        // exactly-once; keeping the nonce across the launch is what makes it
        // reachable at all.
        let database = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        await database.setFailAfterSave(true)
        await store(database, defaults: defaults).send("call Helen")
        await database.setFailAfterSave(false)

        let relaunched = store(database, defaults: defaults)
        await relaunched.flush()

        XCTAssertEqual(relaunched.turns.map(\.text), ["call Helen"], "one turn, not two")
        XCTAssertTrue(relaunched.outbox.isEmpty)
        XCTAssertNil(defaults.data(forKey: "topo.outbox"), "and nothing is still owed")
    }

    func testAFailedRefreshKeepsTheTurnsAlreadyRead() async throws {
        let database = FailingDatabase(InMemoryRecordDatabase())
        try await write(database.wrapped, [(.person, "first")])
        let store = store(database)
        await store.refresh()
        XCTAssertEqual(store.turns.map(\.text), ["first"])

        await database.setFailure(RecordDatabaseError.unavailable(underlying: CancellationError()))
        await store.refresh()

        XCTAssertEqual(store.turns.map(\.text), ["first"], "what the log last said is still what it said")
        XCTAssertEqual(store.phase, .ready)
        XCTAssertEqual(store.notice, "Could not read just now. Showing the last read.")
    }

    func testAFailedFirstReadSaysWhy() async {
        let database = FailingDatabase(InMemoryRecordDatabase())
        await database.setFailure(RecordDatabaseError.rejected(underlying: CancellationError()))
        let store = store(database)
        await store.refresh()

        guard case .failed(let reason) = store.phase else { return XCTFail("the read should have failed") }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(store.turns.isEmpty)
    }
}

/// An in-memory database that can be told to start failing, so a refresh
/// after a good read has something to fail on.
private actor FailingDatabase: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var failure: (any Error)?
    /// Commits the save and then throws, which is what a lost
    /// acknowledgement looks like from the writer's side.
    private var failAfterSave = false

    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }

    func setFailure(_ error: (any Error)?) { failure = error }

    func setFailAfterSave(_ on: Bool) { failAfterSave = on }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if let failure { throw failure }
        let saved = try await base.save(records)
        if failAfterSave { throw RecordDatabaseError.unavailable(underlying: CancellationError()) }
        return saved
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        if let failure { throw failure }
        return try await base.fetch(ids)
    }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { try await query(RecordQuery(type: type), through: base) }

    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        if let failure { throw failure }
        return try await base.query(query)
    }
}
