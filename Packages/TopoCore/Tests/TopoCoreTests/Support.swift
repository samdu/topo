import Foundation
import os
import TopoCore
import TopoCoreTesting

/// A clock tests move by hand: a wall clock and a monotonic clock that
/// advance together, except that `wallStep` moves the wall clock alone.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var elapsed: TimeInterval = 0

    init(_ start: Date = tA) { current = start }

    var now: Date { lock.withLock { current } }

    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds; elapsed += seconds } }

    /// A clock correction: the wall clock jumps, the monotonic clock does not.
    func wallStep(_ seconds: TimeInterval) { lock.withLock { current += seconds } }

    var read: @Sendable () -> Date { { [self] in self.now } }

    var uptime: @Sendable () -> TimeInterval { { [self] in self.lock.withLock { self.elapsed } } }
}

/// Stands in for the heartbeat loop's sleep: the loop parks here and each
/// `tick()` lets one parked heartbeat through.
actor Ticker {
    private var sleepers: [CheckedContinuation<Void, Never>] = []

    nonisolated var sleep: @Sendable (TimeInterval) async throws -> Void {
        { [self] _ in await self.park() }
    }

    private func park() async {
        await withCheckedContinuation { sleepers.append($0) }
    }

    func tick() {
        guard !sleepers.isEmpty else { return }
        sleepers.removeFirst().resume()
    }

    var sleeping: Int { sleepers.count }
}

/// Yields until `condition` holds. Bounded by a deadline rather than by a count
/// of turns, so a wrong expectation fails instead of hanging, and something the
/// yields cannot advance — work handed to a queue of its own, as the mirror
/// hands its coordinated access — is waited for rather than spun past. Nothing
/// under test waits on real time, so the bound is never reached in a passing
/// test.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    var turns = 0
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        turns += 1
        if turns < 1_000 {
            await Task.yield()
        } else {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }
    return false
}

/// A probe with a scripted answer, counting who it was asked about.
actor StubProbe: LeaseProbe {
    private let alive: @Sendable (Lease) -> Bool
    private(set) var asked: [DeviceID] = []

    init(alive: @escaping @Sendable (Lease) -> Bool) { self.alive = alive }

    static var allAlive: StubProbe { StubProbe { _ in true } }
    static var allDead: StubProbe { StubProbe { _ in false } }

    func confirms(_ lease: Lease) async -> Bool {
        asked.append(lease.holder)
        return alive(lease)
    }
}

/// A probe answering from a mutable set of reachable devices.
actor SetProbe: LeaseProbe {
    private var reachable: Set<String>
    init(_ reachable: Set<String> = []) { self.reachable = reachable }
    func set(_ r: Set<String>) { reachable = r }
    func confirms(_ lease: Lease) async -> Bool { reachable.contains(lease.holder.rawValue) }
}

/// A probe that burns clock time before answering.
actor SlowProbe: LeaseProbe {
    let clock: ManualClock
    let cost: TimeInterval
    let answer: Bool
    init(clock: ManualClock, cost: TimeInterval, answer: Bool) {
        self.clock = clock; self.cost = cost; self.answer = answer
    }
    func confirms(_ lease: Lease) async -> Bool { clock.advance(cost); return answer }
}

/// A database whose next fetch of the lease can be held by the test, so something can happen
/// while that read of the record is out. Fetches after it go straight through.
actor ReadGate: ForwardingDatabase {
    let base: any RecordDatabase
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    init(_ inner: any RecordDatabase) { base = inner }

    func hold() { holding = true }
    var waiting: Bool { !held.isEmpty }
    func release() {
        holding = false
        held.forEach { $0.resume() }
        held = []
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        if holding, ids.contains(Lease.recordID) {
            holding = false
            await withCheckedContinuation { held.append($0) }
        }
        return try await base.fetch(ids)
    }
}

/// A database whose next save lands and is not answered until the test says: what a slow link
/// does to a save, seen by whatever asks the store meanwhile.
actor AnswerGate: ForwardingDatabase {
    let base: any RecordDatabase
    private var holding = false
    private var held: CheckedContinuation<Void, Never>?

    init(_ inner: any RecordDatabase) { base = inner }

    func hold() { holding = true }
    var waiting: Bool { held != nil }
    func release() {
        held?.resume()
        held = nil
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        if holding {
            holding = false
            await withCheckedContinuation { held = $0 }
        }
        return saved
    }
}

/// A probe the test answers: the asker waits until it does.
actor HeldProbe: LeaseProbe {
    private var waiter: CheckedContinuation<Bool, Never>?
    var asked: Bool { waiter != nil }
    func confirms(_ lease: Lease) async -> Bool { await withCheckedContinuation { waiter = $0 } }
    func answer(_ confirmed: Bool) {
        waiter?.resume(returning: confirmed)
        waiter = nil
    }
}

/// Releases every waiter once `parties` have arrived, then stays open.
actor Barrier {
    private let parties: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false

    init(parties: Int) { self.parties = parties }

    func arrive() async {
        if open { return }
        if waiting.count + 1 == parties {
            open = true
            waiting.forEach { $0.resume() }
            waiting = []
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }
}

/// A database whose query index has not caught up with the newest turn of
/// each device: every query drops the highest sequence it would return.
struct StaleTailDatabase: ForwardingDatabase {
    let base: any RecordDatabase
    init(inner: any RecordDatabase) { base = inner }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await query(RecordQuery(type: type), through: base)
    }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        let all = try await base.query(query)
        var newest: [String: Int64] = [:]
        for r in all {
            if let d = r.string("device"), let s = r.int("sequence") { newest[d] = max(newest[d] ?? 0, s) }
        }
        return all.filter { r in
            guard let d = r.string("device"), let s = r.int("sequence") else { return true }
            return s != newest[d]
        }
    }
}

/// A database whose query index is permanently cold.
struct BlindQueryDatabase: ForwardingDatabase {
    let base: any RecordDatabase
    init(inner: any RecordDatabase) { base = inner }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { [] }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] { [] }
}

/// Counts the fetches by ID that reach the store.
final class CountingFetchDatabase: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var fetches: Int { count.withLock { $0 } }
    init(inner: any RecordDatabase) { base = inner }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        count.withLock { $0 += 1 }
        return try await base.fetch(ids)
    }
}

/// A conforming adapter whose `save` echoes a record `Lease` cannot parse.
struct LossySaveDatabase: ForwardingDatabase {
    let base: any RecordDatabase
    init(inner: any RecordDatabase) { base = inner }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        var out = try await base.save(records)
        for i in out.indices { out[i].fields.removeValue(forKey: "expiresAt") }
        return out
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await base.query(RecordQuery(type: type))
    }
}

/// Commits the first save, then reports it as a transport failure.
final class FlakyOnceDatabase: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var fired = false
    init(inner: any RecordDatabase) { base = inner }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let out = try await base.save(records)
        let first = lock.withLock { () -> Bool in
            if fired { return false }
            fired = true
            return true
        }
        if first {
            struct Dropped: Error {}
            throw RecordDatabaseError.unavailable(underlying: Dropped())
        }
        return out
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await base.query(RecordQuery(type: type))
    }
}

/// Reports the first save as a transport failure without committing it.
final class DropOnceDatabase: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var fired = false
    init(inner: any RecordDatabase) { base = inner }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let first = lock.withLock { () -> Bool in
            if fired { return false }
            fired = true
            return true
        }
        if first {
            struct Dropped: Error {}
            throw RecordDatabaseError.unavailable(underlying: Dropped())
        }
        return try await base.save(records)
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await base.query(RecordQuery(type: type))
    }
}

/// A database whose link drops on request: the next save commits but
/// reports a transport failure, or fails the same way without reaching the
/// store or reaching it only ahead of the save after it, or the next fetch
/// fails outright.
final class LossyLinkDatabase: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var dropSaveAck = false
    private var dropFetch = false
    private var dropSave = false
    init(inner: any RecordDatabase) { base = inner }
    func commitButDropNextSaveAck() { lock.withLock { dropSaveAck = true } }
    func dropNextSaveUnsent() { lock.withLock { dropSave = true } }
    private var lateNext = false
    private var late: [Record]?
    func landNextSaveLate() { lock.withLock { lateNext = true } }
    func dropNextFetch() { lock.withLock { dropFetch = true } }
    private struct Dropped: Error {}
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let unsent = lock.withLock { () -> Bool in defer { dropSave = false }; return dropSave }
        if unsent { throw RecordDatabaseError.unavailable(underlying: Dropped()) }
        let held = lock.withLock { () -> Bool in
            defer { lateNext = false }
            if lateNext { late = records }
            return lateNext
        }
        if held { throw RecordDatabaseError.unavailable(underlying: Dropped()) }
        if let landing = lock.withLock({ () -> [Record]? in defer { late = nil }; return late }) {
            _ = try? await base.save(landing)
        }
        let out = try await base.save(records)
        let drop = lock.withLock { () -> Bool in defer { dropSaveAck = false }; return dropSaveAck }
        if drop { throw RecordDatabaseError.unavailable(underlying: Dropped()) }
        return out
    }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        let drop = lock.withLock { () -> Bool in defer { dropFetch = false }; return dropFetch }
        if drop { throw RecordDatabaseError.unavailable(underlying: Dropped()) }
        return try await base.fetch(ids)
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await base.query(RecordQuery(type: type))
    }
}

/// Deterministic pseudo-random numbers for model checks.
struct LCG {
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s }
    mutating func int(_ n: Int) -> Int { Int(next() >> 33) % max(n, 1) }
}

extension InMemoryRecordDatabase {
    /// Turn records written, leaving out the append markers saved beside them.
    var turnWrites: Int { writes.filter { $0.type == Turn.recordType }.count }
}

func turnRecord(device: String, seq: Int64, parents: [String], role: String = "person",
                text: String = "t", at: Date = tA) -> Record {
    Record(type: Turn.recordType, id: RecordID("turn/\(device)/\(seq)"), fields: [
        "device": .string(device),
        "sequence": .int(seq),
        "parents": .strings(parents),
        "role": .string(role),
        "text": .string(text),
        "at": .date(at),
        "nonce": .string("n-\(device)-\(seq)"),
    ])
}

extension TurnRef {
    static func ref(_ device: String, _ seq: Int64) -> TurnRef {
        TurnRef(device: DeviceID(device), sequence: seq)
    }
}

let tA = Date(timeIntervalSince1970: 1_000_000)
let phone = DeviceID("phone")
let hub = DeviceID("hub")
let watch = DeviceID("watch")

/// Remembers what was asked of the query index.
actor QueryWatcher: ForwardingDatabase {
    let base: any RecordDatabase
    /// What was asked of the query index, which needs an index per field.
    private(set) var queries: [RecordQuery] = []
    /// What was read from the zone's change feed, which needs none.
    private(set) var feedReads: [String] = []

    init(inner: any RecordDatabase) { base = inner }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        feedReads.append(type)
        return try await base.records(ofType: type)
    }

    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        queries.append(query)
        return try await base.query(query)
    }
}

/// A database that holds the answer of the next save, its success or the conflict it threw, after
/// the store has judged it, or of the next read of the lease after the store has read it: what a
/// slow network does to an answer, with whatever the test does meanwhile done before it arrives.
actor LateAnswers: ForwardingDatabase {
    let base: any RecordDatabase
    private var holdSave = false, holdFetch = false
    private var saves: [CheckedContinuation<Void, Never>] = [], fetches: [CheckedContinuation<Void, Never>] = []

    init(_ inner: any RecordDatabase) { base = inner }

    func holdNextSaveAnswer() { holdSave = true }
    func holdNextFetchAnswer() { holdFetch = true }
    var savesOut: Int { saves.count }
    var fetchesOut: Int { fetches.count }
    /// Every save and fetch asked of it, answered or not.
    private(set) var calls = 0
    func releaseSaves() { saves.forEach { $0.resume() }; saves = [] }
    func releaseFetches() { fetches.forEach { $0.resume() }; fetches = [] }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        calls += 1
        let result: Result<[Record], any Error>
        do { result = .success(try await base.save(records)) } catch { result = .failure(error) }
        if holdSave {
            holdSave = false
            await withCheckedContinuation { saves.append($0) }
        }
        return try result.get()
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        calls += 1
        let out = try await base.fetch(ids)
        if holdFetch, ids.contains(Lease.recordID) {
            holdFetch = false
            await withCheckedContinuation { fetches.append($0) }
        }
        return out
    }
}

/// A database whose answers arrive after a number of turns of the scheduler drawn from `seed`,
/// before and after the store judges each call, so calls made together are answered in an order
/// the seed picks. Each save moves `clock` on a little, so no two writes of the lease are equal.
actor Jitter: ForwardingDatabase {
    let base: any RecordDatabase
    private let clock: ManualClock
    private var random: LCG

    init(_ inner: any RecordDatabase, seed: UInt64, clock: ManualClock) {
        base = inner
        self.clock = clock
        random = LCG(seed &+ 977)
    }

    private func wander() async {
        for _ in 0..<random.int(5) { await Task.yield() }
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        await wander()
        clock.advance(0.001)
        let result: Result<[Record], any Error>
        do { result = .success(try await base.save(records)) } catch { result = .failure(error) }
        await wander()
        return try result.get()
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        await wander()
        let out = try await base.fetch(ids)
        await wander()
        return out
    }
}

/// A database that records what bound it was asked to answer within, and counts the saves and
/// fetches that reached it without one.
final class AsksWithin: RecordDatabase, @unchecked Sendable {
    private let inner: InMemoryRecordDatabase
    private let lock = NSLock()
    private var _bounds: [TimeInterval] = [], _unbounded = 0
    init(_ inner: InMemoryRecordDatabase) { self.inner = inner }
    var bounds: [TimeInterval] { lock.withLock { _bounds } }
    var unbounded: Int { lock.withLock { _unbounded } }
    func answering(within seconds: TimeInterval) -> any RecordDatabase {
        lock.withLock { _bounds.append(seconds) }
        return inner
    }
    func save(_ records: [Record]) async throws -> [Record] {
        lock.withLock { _unbounded += 1 }
        return try await inner.save(records)
    }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] {
        lock.withLock { _unbounded += 1 }
        return try await inner.fetch(ids)
    }
    func query(_ query: RecordQuery) async throws -> [Record] { try await inner.query(query) }
    func records(ofType type: String) async throws -> [Record] { try await inner.records(ofType: type) }
}

/// A database whose next save stalls until the test gives it up: it then fails as a request
/// that ran out of time does. The store never hears of it, or, `landing`, applied it first.
actor Stalls: ForwardingDatabase {
    let base: any RecordDatabase
    private var stallNext = false
    private var landing = false
    private var waiter: CheckedContinuation<Void, Never>?
    private struct RanOut: Error {}
    init(_ inner: any RecordDatabase) { base = inner }
    func stallNextSave(landing: Bool = false) {
        stallNext = true
        self.landing = landing
    }
    var stalled: Bool { waiter != nil }
    func giveUp() {
        waiter?.resume()
        waiter = nil
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if stallNext {
            stallNext = false
            if landing { _ = try await base.save(records) }
            await withCheckedContinuation { waiter = $0 }
            throw RecordDatabaseError.unavailable(underlying: RanOut())
        }
        return try await base.save(records)
    }
}

/// A database whose next save fails as a dropped connection does and reaches the store late:
/// after the read that follows it, ahead of the next save.
final class LandsLate: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var lateNext = false
    private var late: [Record]?
    private struct Dropped: Error {}
    init(inner: any RecordDatabase) { base = inner }
    func landNextSaveLate() { lock.withLock { lateNext = true } }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let hold = lock.withLock { () -> Bool in
            defer { lateNext = false }
            if lateNext { late = records }
            return lateNext
        }
        if hold { throw RecordDatabaseError.unavailable(underlying: Dropped()) }
        if let landing = lock.withLock({ () -> [Record]? in defer { late = nil }; return late }) {
            _ = try await base.save(landing)
        }
        return try await base.save(records)
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try await base.query(RecordQuery(type: type))
    }
}

/// A probe answered by the holder itself, as the hub answers one.
struct AsksTheHolder: LeaseProbe {
    let holder: PrimaryLease
    func confirms(_ lease: Lease) async -> Bool {
        guard await holder.isPrimary(), let held = await holder.held else { return false }
        return held.holder == lease.holder && held.epoch == lease.epoch
    }
}

/// A database whose next save is held unsent until `release`, and then reaches the store: a
/// CloudKit request in flight, which lands whatever became of the call that sent it.
final class LandsOnRelease: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var holdNext = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var held = false
    init(_ inner: any RecordDatabase) { base = inner }
    func holdNextSave() { lock.withLock { holdNext = true } }
    var holding: Bool { lock.withLock { held } }
    func release() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { waiter = nil; held = false }; return waiter }
        w?.resume()
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let hold = lock.withLock { () -> Bool in defer { holdNext = false }; return holdNext }
        if hold { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in lock.withLock { waiter = c; held = true } } }
        return try await base.save(records)
    }
}
