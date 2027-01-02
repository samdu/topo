import CloudKit
import TopoCore
import TopoCoreTesting
import TopoTurn
import XCTest

@testable import Topo

/// Whether the person has Topo on another device, which decides what one that is not signed in to
/// Claude shows.
@MainActor
final class ArrivalTests: XCTestCase {
    private let me = DeviceID("ios-test")

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "topo.tests.\(UUID().uuidString)")! }

    private func lease(_ database: InMemoryRecordDatabase, holder: DeviceID) async throws {
        let lease = PrimaryLease(database: database, device: holder, endpoint: nil, probe: NoSocketProbe(),
                                 sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        guard case .primary = try await lease.acquire() else { return XCTFail("claim") }
    }

    private func register(_ database: InMemoryRecordDatabase, _ id: DeviceID, _ kind: Device.Kind, seen: Date = Date(),
                          signedIn: Bool? = true) async throws {
        _ = try await DeviceDirectory(database: database).register(Device(
            id: id, name: "x", kind: kind, publicKey: "", registeredAt: seen, seenAt: seen, signedIn: signedIn))
    }

    private func others(_ database: any RecordDatabase) async -> Bool? {
        let arrival = Arrival(database: database, device: me, defaults: defaults())
        await arrival.look()
        return arrival.others
    }

    func testAnotherDeviceIsFoundByItsRecordOrItsLeaseAndThisOneIsNot() async throws {
        let db = InMemoryRecordDatabase()
        try await register(db, me, .phone)
        try await register(db, DeviceID("tv-1"), .tv)
        // One put in a drawer long ago does not count.
        try await register(db, DeviceID("ios-old"), .phone, seen: Date(timeIntervalSinceNow: -40 * 24 * 3600))
        try await lease(db, holder: me)
        let alone = await others(db)
        XCTAssertEqual(alone, false)
        try await register(db, DeviceID("ios-pad"), .pad)
        let registered = await others(db)
        XCTAssertEqual(registered, true)

        let leased = InMemoryRecordDatabase()
        try await lease(leased, holder: DeviceID("mac-test"))
        let held = await others(leased)
        XCTAssertEqual(held, true)
    }

    /// Two devices never signed in to Claude. Mutant: each counting the other, so both show a chat
    /// nothing answers and neither offers the sign-in.
    func testADeviceNotSignedInCouldAnswerNothingAndDoesNotCount() async throws {
        let db = InMemoryRecordDatabase()
        let pad = DeviceID("ios-pad")
        try await register(db, pad, .pad, signedIn: false)
        let unsigned = await others(db)
        XCTAssertEqual(unsigned, false)
        // It ran the mind before its login ended.
        try await lease(db, holder: pad)
        let leased = await others(db)
        XCTAssertEqual(leased, false)
        try await register(db, pad, .pad, signedIn: true)
        let signed = await others(db)
        XCTAssertEqual(signed, true)
        // A Mac with its mind switched off or signed out, lease or not. Mutant: every Mac counted.
        let off = InMemoryRecordDatabase(), hub = DeviceID("mac-test")
        try await register(off, hub, .mac, signedIn: false)
        let switchedOff = await others(off)
        XCTAssertEqual(switchedOff, false)
        try await lease(off, holder: hub)
        let ran = await others(off)
        XCTAssertEqual(ran, false)
        try await register(off, hub, .mac, signedIn: true)
        let on = await others(off)
        XCTAssertEqual(on, true)
        // One whose build does not say counts.
        let macs = InMemoryRecordDatabase()
        try await register(macs, DeviceID("mac-test"), .mac, signedIn: nil)
        let mac = await others(macs)
        XCTAssertEqual(mac, true)
    }

    /// Mutant: the record written once a day whatever the login did since.
    func testADevicesRecordFollowsItsLogin() async throws {
        let db = InMemoryRecordDatabase()
        var login = false
        // Past the day's one write, which the app hosting the tests has made.
        let now = Date(timeIntervalSinceNow: 2 * DeviceRecord.interval)
        func keep() async -> Bool? {
            await DeviceRecord.keep(database: db, device: me, ensureZone: {}, signedIn: { login }, now: now)
            return try? await DeviceDirectory(database: db).device(me)?.signedIn
        }
        let before = await keep()
        XCTAssertEqual(before, false)
        login = true
        let after = await keep()
        XCTAssertEqual(after, true)
        login = false
        let ended = await keep()
        XCTAssertEqual(ended, false)
        // And says the build that wrote it. Mutant: left out.
        let build = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
        let said = try await DeviceDirectory(database: db).device(me)?.build
        XCTAssertEqual(said, build)
    }

    /// The teardown runs while the cache still says signed in. Mutant: the record written from the
    /// cache there, so the device is down as able to answer until it is next opened.
    func testALoginsEndIsWrittenByItsTeardown() async throws {
        let db = InMemoryRecordDatabase(), now = Date(timeIntervalSinceNow: 4 * DeviceRecord.interval)
        await DeviceRecord.keep(database: db, device: me, ensureZone: {}, signedIn: { true }, now: now)
        let login = LoginLife()
        DeviceRecord.follow(login, database: db, device: me, ensureZone: {})
        login.runTeardowns()
        await login.tornDown()
        let says = try await DeviceDirectory(database: db).device(me)?.signedIn
        XCTAssertEqual(says, false)
    }

    func testALookWritesNothingAndIsKept() async throws {
        let db = InMemoryRecordDatabase()
        let kept = defaults()
        let first = Arrival(database: db, device: me, defaults: kept)
        XCTAssertFalse(Arrival.hasDecided(kept))
        await first.look()
        XCTAssertEqual(first.others, false)
        XCTAssertTrue(Arrival.hasDecided(kept))
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease, "a first launch claimed the mind")
        try await register(db, DeviceID("ios-pad"), .pad)
        let second = Arrival(database: db, device: me, defaults: kept)
        XCTAssertEqual(second.others, false, "a relaunch did not draw from what was kept")
        await second.look()
        XCTAssertEqual(second.others, true)
    }

    /// A phone that found no other device, and is opened after a Mac was set up while iCloud is out
    /// of reach. Mutant: one attempt, and the sign-in up until the next launch. And while the
    /// person is signing in, nothing found takes the screen from under them.
    func testAReadThatFailedIsAskedAgainUntilTheRecordsAnswer() async throws {
        let db = InMemoryRecordDatabase(), kept = defaults()
        await Arrival(database: db, device: me, defaults: kept).look()
        try await register(db, DeviceID("mac-test"), .mac, signedIn: nil)
        let gate = Flaky(db, failures: 2)
        let arrival = Arrival(database: gate, device: me, defaults: kept)
        XCTAssertEqual(arrival.others, false)
        let pauses = Slept()
        await arrival.keepLooking(pause: { await pauses.add($0) })
        XCTAssertEqual(arrival.others, true)
        let slept = await pauses.all
        XCTAssertEqual(slept, [5, 5])

        let signing = Arrival(database: db, device: me, defaults: defaults())
        var asked = 0
        let found = await signing.look(unless: { asked += 1; return true })
        XCTAssertFalse(found)
        XCTAssertEqual(asked, 1)
        XCTAssertNil(signing.others)
    }

    func testNoZoneYetIsNoOtherDevice() async {
        let found = await others(ZoneGate(InMemoryRecordDatabase()))
        XCTAssertEqual(found, false)
    }

    func testAnUnreadableRecordDecidesNothing() async {
        let kept = defaults()
        let arrival = Arrival(database: Failing(), device: me, defaults: kept)
        await arrival.look()
        XCTAssertNil(arrival.others)
        XCTAssertNotNil(arrival.trouble)
        XCTAssertFalse(Arrival.hasDecided(kept))
    }

    /// #436: iCloud that does not answer decides nothing, the next attempt is given longer, and a
    /// request that ignores its cancellation holds nothing up.
    func testAReadThatRunsOutDecidesNothingAndIsGivenLonger() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("ios-phone"))
        let slow = Stalling(db, ignoresCancellation: true)
        let bounds = Slept()
        let arrival = Arrival(database: slow, device: me, defaults: defaults(), deadline: { bound in
            await bounds.add(bound)
            if await slow.answers { try await Task.sleep(for: .seconds(3600)) }
        })
        await arrival.look()
        XCTAssertNil(arrival.others)
        XCTAssertEqual(arrival.trouble, "iCloud hasn't answered in 5 seconds. Topo will keep asking.")
        await arrival.look()
        XCTAssertEqual(arrival.trouble, "iCloud hasn't answered in 10 seconds. Topo will keep asking.")
        await slow.answer()
        await arrival.look()
        XCTAssertEqual(arrival.others, true)
        XCTAssertNil(arrival.trouble)
        let asked = await bounds.all
        XCTAssertEqual(asked, [5, 10, 20])
        XCTAssertEqual((0...6).map(Arrival.readBound(after:)), [5, 10, 20, 40, 60, 60, 60])
    }
}

/// A database whose first `failures` listings fail.
private actor Flaky: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var failures: Int
    init(_ wrapped: InMemoryRecordDatabase, failures: Int) { (self.wrapped, self.failures) = (wrapped, failures) }
    private func check() throws {
        guard failures > 0 else { return }
        failures -= 1
        throw RecordDatabaseError.unavailable(underlying: Failing.Down())
    }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.query(query) }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.records(ofType: type) }
}

private struct Failing: RecordDatabase {
    struct Down: Error {}
    func save(_ records: [Record]) async throws -> [Record] { throw RecordDatabaseError.unavailable(underlying: Down()) }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { throw RecordDatabaseError.unavailable(underlying: Down()) }
    func query(_ query: RecordQuery) async throws -> [Record] { throw RecordDatabaseError.unavailable(underlying: Down()) }
    func records(ofType type: String) async throws -> [Record] { throw RecordDatabaseError.unavailable(underlying: Down()) }
}

/// A database whose zone does not exist until `open()`: every call before that is CloudKit's
/// `zoneNotFound`, which is what a fresh Apple ID answers.
private actor ZoneGate: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var isOpen = false
    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }
    func open() { isOpen = true }
    private func check() throws {
        if !isOpen { throw RecordDatabaseError.rejected(underlying: CKError(.zoneNotFound)) }
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.save(records) }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { try check(); return try await base.fetch(ids) }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.query(query) }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.records(ofType: type) }
}

/// A database that never answers until `answer()`: every call before that waits until it is
/// cancelled, as a CloudKit that keeps a first launch waiting does.
private actor Stalling: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    /// The records whose fetch stalls; nil stalls every call.
    let only: Set<RecordID>?
    /// Whether a stalled call goes on waiting when it is cancelled, as a request that does not
    /// stop when it is no longer wanted does.
    let ignoresCancellation: Bool
    private(set) var answers = false
    private(set) var saves = 0
    /// Calls that reached a stall.
    private(set) var stalled = 0
    init(_ wrapped: InMemoryRecordDatabase, only: Set<RecordID>? = nil, ignoresCancellation: Bool = false) {
        self.wrapped = wrapped
        self.only = only
        self.ignoresCancellation = ignoresCancellation
    }
    /// The calls waiting out a cancellation, resumed by `answer()`. A continuation, not a loop of
    /// sleeps: a cancelled task's sleep returns at once, and the loop would spin on the actor.
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func answer() {
        answers = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
    private func stall(_ ids: [RecordID]? = nil) async throws {
        if let only, let ids, only.isDisjoint(with: ids) { return }
        guard !answers else { return }
        stalled += 1
        if ignoresCancellation {
            await withCheckedContinuation { waiting.append($0) }
            return
        }
        while !answers { try await Task.sleep(for: .milliseconds(10)) }
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] { saves += 1; try await stall(); return try await base.save(records) }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { try await stall(ids); return try await base.fetch(ids) }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] { try await stall(); return try await base.query(query) }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { try await stall(); return try await base.records(ofType: type) }
}

private actor Slept {
    private(set) var all: [TimeInterval] = []
    func add(_ seconds: TimeInterval) { all.append(seconds) }
}
