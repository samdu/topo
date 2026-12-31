import Foundation
import Testing
import TopoCore
import TopoCoreTesting
@testable import TopoTurn

/// Holds the next save of the lease alone until released, and then lets it reach the store, as a
/// CloudKit request in flight does; once armed, fails the next fetch by ID that names a turn, or
/// leaves records out of the change feed (a feed behind the log).
final class RenewalGate: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var holdLeaseSave = false, failTurnFetch = false
    private var hidden: Set<RecordID> = []
    private var waiter: CheckedContinuation<Void, Never>?
    private var held = false
    private var landed = 0
    init(_ base: any RecordDatabase) { self.base = base }
    func arm(holdLeaseSave: Bool = true, failTurnFetch: Bool = false, hide: Set<RecordID> = []) {
        lock.withLock { self.holdLeaseSave = holdLeaseSave; self.failTurnFetch = failTurnFetch; hidden = hide }
    }
    var holding: Bool { lock.withLock { held } }
    /// Saves of the lease alone that have reached the store.
    var leaseSavesLanded: Int { lock.withLock { landed } }
    func release() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { waiter = nil; held = false }; return waiter }
        w?.resume()
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let leaseOnly = records.count == 1 && records[0].id == Lease.recordID
        let hold = lock.withLock { () -> Bool in
            guard leaseOnly, holdLeaseSave else { return false }
            holdLeaseSave = false
            return true
        }
        if hold { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in lock.withLock { waiter = c; held = true } } }
        let saved = try await base.save(records)
        if leaseOnly { lock.withLock { landed += 1 } }
        return saved
    }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        let fail = lock.withLock { () -> Bool in
            guard failTurnFetch, ids.contains(where: { Turn.ref(ofRecordNamed: $0.name) != nil }) else { return false }
            failTurnFetch = false
            return true
        }
        if fail { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
        return try await base.fetch(ids)
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        let hide = lock.withLock { hidden }
        return try await base.records(ofType: type).filter { !hide.contains($0.id) }
    }
}

/// Set once, from any task.
final class Ended: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func set() { lock.withLock { done = true } }
    var isSet: Bool { lock.withLock { done } }
}

private func waitFor(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<2000 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return false
}

/// Every way out of a pass waits for the renewal it sent beside the log's fetch by ID, so a stop
/// that waits for the pass (the hub's `HubMind.stop`) returns with no write of the lease to land.
@Suite(.serialized) struct PassExitTests {
    private func limbSays(_ words: String, in store: InMemoryRecordDatabase, nonce: String) async throws -> Turn {
        let log = TurnLog(database: store)
        return try await log.writer(for: DeviceID("watch-1")).append(.person, words, continuing: try await log.read(), nonce: nonce)
    }

    /// Runs a pass with the renewal held, and says whether it ended before the renewal was let go.
    private func passEndsBeforeItsRenewal(_ arm: (RenewalGate, InMemoryRecordDatabase) async throws -> Void) async throws
        -> (endedEarly: Bool, landedBeforeEnd: Bool, asked: Int) {
        let store = InMemoryRecordDatabase()
        let gate = RenewalGate(store)
        let brain = ScriptedBrain(.success("never"))
        let (runner, lease) = try await makeRunner(database: gate, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { throw CancellationError() }
        try await arm(gate, store)
        let ended = Ended()
        let landedAtEnd = Ended()
        let pass = Task {
            _ = try? await runner.answerPending(model: .sonnet)
            if gate.leaseSavesLanded > 1 { landedAtEnd.set() }
            ended.set()
        }
        #expect(await waitFor { gate.holding })
        try await Task.sleep(for: .milliseconds(200))
        let early = ended.isSet
        gate.release()
        await pass.value
        await lease.abandon()
        return (early, landedAtEnd.isSet, brain.requests.count)
    }

    @Test func aPassWhoseFeedIsBehindWaitsForItsRenewal() async throws {
        let r = try await passEndsBeforeItsRenewal { gate, store in
            _ = try await limbSays("hi", in: store, nonce: "w1")
            let second = try await limbSays("and another", in: store, nonce: "w2")
            gate.arm(hide: [Turn.recordID(for: second.ref)])
        }
        // Mutant: the pass returns nil for a read still incomplete without waiting for the renewal.
        #expect(!r.endedEarly, "the pass returned with its renewal still out")
        #expect(r.landedBeforeEnd)
        #expect(r.asked == 0)
    }

    @Test func aPassWhoseProbeThrowsWaitsForItsRenewal() async throws {
        let r = try await passEndsBeforeItsRenewal { gate, store in
            _ = try await limbSays("hi", in: store, nonce: "w1")
            gate.arm(failTurnFetch: true)
        }
        // Mutant: a throw out of the pass leaves the renewal out.
        #expect(!r.endedEarly, "the pass threw with its renewal still out")
        #expect(r.landedBeforeEnd)
        #expect(r.asked == 0)
    }

    /// The renewal answered while the log's fetch by ID was out, and then the pass was stopped (the
    /// hub's order: cancelled, then the lease abandoned): the brain is asked nothing.
    @Test func aPassStoppedAfterItsRenewalAnsweredAsksNothing() async throws {
        let store = InMemoryRecordDatabase()
        let gate = MarkerGate(store)
        let brain = ScriptedBrain(.success("after the stop"))
        let (runner, lease) = try await makeRunner(database: gate, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        _ = try await limbSays("hi", in: store, nonce: "w1")
        gate.arm()
        let pass = Task { try await runner.answerPending(model: .sonnet) }
        #expect(await waitFor { gate.holding && gate.leaseSavesLanded > 0 })
        pass.cancel()
        await lease.abandon()
        gate.release()
        _ = await pass.result
        // Mutant: no check for cancellation before the brain is asked.
        #expect(brain.requests.isEmpty, "a stopped pass asked the brain")
        #expect(gate.turnSaves == 0)
    }

    /// The feed shows the watch's turn waiting, and only the fetch by ID sees the phone's newer
    /// turn continuing it: the pass answers from the read the probe made, which waits on that.
    @Test func aFeedBehindOnTheNewestTurnIsNotAnswered() async throws {
        let store = InMemoryRecordDatabase()
        let log = TurnLog(database: store)
        let phone = try await log.writer(for: DeviceID("phone"))
        let zero = try await phone.append(.person, "zero", parents: [])
        let a0 = try await log.writer(for: DeviceID("pad")).append(.assistant, "a0", parents: [zero.ref])
        let first = try await log.writer(for: DeviceID("watch-1")).append(.person, "first", parents: [a0.ref])
        _ = try await phone.append(.person, "second", parents: [first.ref])
        let db = FeedHidesNewest(base: store, device: "phone")
        #expect(TurnRunner.awaitsReply(try await TurnLog(database: db).feed()))
        let brain = ScriptedBrain(.success("answers only the first"))
        let (runner, lease) = try await makeRunner(database: db, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        // Mutant: the pass goes on with the feed's transcript rather than the probe's.
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(brain.requests.isEmpty)
        await lease.abandon()
    }

    /// An owed reply settled beside a waiting person's turn forks the log: the answer continues
    /// both heads, the owed reply and the person's turn, as read after the settle.
    @Test func anOwedReplyIsSettledAndTheTurnAnsweredOverTheLogAsReadAfter() async throws {
        let store = InMemoryRecordDatabase()
        let log = TurnLog(database: store)
        let watch = try await log.writer(for: DeviceID("watch-1"))
        let p1 = try await watch.append(.person, "q1", parents: [])
        let a1 = try await log.writer(for: DeviceID("pad")).append(.assistant, "a1", parents: [p1.ref])
        let p2 = try await watch.append(.person, "q2", parents: [a1.ref])
        let brain = ScriptedBrain(.success("r"))
        brain.owes = OwedReply(parents: [a1.ref], nonce: "owed-nonce", text: "owed")
        let (runner, lease) = try await makeRunner(database: store, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        let reply = try #require(try await runner.answerPending(model: .sonnet))
        let owed = try #require(try await log.read().ordered.first { $0.text == "owed" })
        // Mutant: no read of the log after the owed reply moved it.
        #expect(Set(reply.parents) == [owed.ref, p2.ref])
        #expect(reply.nonce == TurnRunner.replyNonce(for: [owed.ref, p2.ref]))
        await lease.abandon()
    }

    /// What the brain says unasked goes at the end of the log, once, and asks the brain nothing.
    @Test func wordsSaidUnaskedGoAtTheEndOfTheLogOnce() async throws {
        let store = InMemoryRecordDatabase()
        let log = TurnLog(database: store)
        let p1 = try await log.writer(for: DeviceID("watch")).append(.person, "q1", parents: [])
        let a1 = try await log.writer(for: DeviceID("pad")).append(.assistant, "a1", parents: [p1.ref])
        let brain = ScriptedBrain(.success("never"))
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, device: "mac-hub", brain: brain)
        let said = try #require(try await runner.answerPending(model: .sonnet))
        #expect(said.role == .assistant && said.text == "Your tracker is ready." && said.parents == [a1.ref])
        #expect(brain.landedNonces == ["unasked/m1"])
        // The acknowledgement lost: found by its nonce and written no second time.
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(brain.says == nil)
        #expect(try await log.read().ordered.map(\.text) == ["q1", "a1", "Your tracker is ready."])
        #expect(brain.requests.isEmpty)
        await lease.abandon()
    }

    /// The person's words waiting for a reply get it first: unasked words after them would read as it.
    @Test func wordsSaidUnaskedWaitForTheReplyThePersonIsOwed() async throws {
        let store = InMemoryRecordDatabase()
        let log = TurnLog(database: store)
        let p1 = try await log.writer(for: DeviceID("watch-1")).append(.person, "q1", parents: [])
        let brain = ScriptedBrain(.failure(Refused()), .success("a1"))
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, device: "mac-hub", brain: brain)
        _ = try? await runner.answerPending(model: .sonnet)
        #expect(try await log.read().ordered.map(\.text) == ["q1"], "said over a question with no reply")
        let reply = try #require(try await runner.answerPending(model: .sonnet))
        #expect(reply.text == "a1" && reply.parents == [p1.ref])
        let said = try #require(try await runner.answerPending(model: .sonnet))
        #expect(said.parents == [reply.ref])
        await lease.abandon()
    }

    /// Nor over a question that was cut off, which no pass answers: they would read as its reply.
    @Test func wordsSaidUnaskedAreNotWrittenOverAQuestionThatWasCutOff() async throws {
        let store = InMemoryRecordDatabase()
        let log = TurnLog(database: store)
        let p1 = try await log.writer(for: DeviceID("watch")).append(.person, "q1", parents: [])
        let brain = ScriptedBrain(.success("never"))
        brain.cutOff = [p1.ref]
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, device: "mac-hub", brain: brain)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(try await log.read().ordered.map(\.text) == ["q1"])
        #expect(brain.says != nil)
        await lease.abandon()
    }

    /// A lease that could not be asked after is no other device's: the next pass asks again.
    @Test func aFailedLookAfterTheLeaseHoldsUnaskedWordsForOnePassOnly() async throws {
        let inner = InMemoryRecordDatabase(), store = FailingOneLook(base: inner)
        let log = TurnLog(database: inner)
        let p1 = try await log.writer(for: DeviceID("watch")).append(.person, "q1", parents: [])
        _ = try await log.writer(for: DeviceID("pad")).append(.assistant, "a1", parents: [p1.ref])
        let brain = ScriptedBrain(.success("never"))
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, brain: brain)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(try await runner.answerPending(model: .sonnet)?.text == "Your tracker is ready.")
        await lease.abandon()
    }

    /// The first fetch of the lease fails, as over a network just come back.
    private actor FailingOneLook: ForwardingDatabase {
        nonisolated let base: any RecordDatabase
        private var failed = false
        init(base: any RecordDatabase) { self.base = base }
        func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
            if ids.contains(Lease.recordID), !failed {
                failed = true
                throw RecordDatabaseError.unavailable(underlying: CancellationError())
            }
            return try await base.fetch(ids)
        }
    }

    /// Another device's live lease is not taken for unasked words, and is not asked about again on
    /// every pass: once in `unaskedPause`. Nor is it taken once it has lapsed: silence moves no
    /// mind, so the words wait until this device is the one that answers.
    @Test func wordsSaidUnaskedLeaveALiveLeaseAloneAndSeldomAskAfterIt() async throws {
        let inner = InMemoryRecordDatabase(), store = RecordingDatabase(inner: inner), clock = Elapsed()
        let log = TurnLog(database: inner)
        let p1 = try await log.writer(for: DeviceID("watch")).append(.person, "q1", parents: [])
        _ = try await log.writer(for: DeviceID("pad")).append(.assistant, "a1", parents: [p1.ref])
        let pad = PrimaryLease(database: inner, device: DeviceID("pad"), endpoint: nil, probe: NoSocketProbe(),
                               now: clock.now, monotonic: clock.uptime, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        _ = try await pad.acquire()
        let brain = ScriptedBrain(.success("never"))
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, brain: brain, clock: clock)
        store.reset()
        for _ in 0..<5 { #expect(try await runner.answerPending(model: .sonnet) == nil) }
        #expect(store.leaseFetches == 1)
        #expect(store.saved.isEmpty, "the pad's lease was taken")
        clock.advance(TurnRunner.unaskedPause)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(store.leaseFetches == 2)
        #expect(store.saved.isEmpty, "the mind moved with nobody asking")
        guard case .primary = try await lease.takeOver() else { Issue.record("the take"); return }
        let said = try #require(try await runner.answerPending(model: .sonnet))
        #expect(said.text == "Your tracker is ready.")
        await lease.abandon()
        await pad.abandon()
    }

    /// This device was the last to answer as the pass asked, and then a pad claims and lapses before
    /// the pass claims: the mind has moved there, and unasked words do not bring it back.
    /// Mutant: the claim made without `ifFree`.
    @Test func wordsSaidUnaskedClaimNothingFromADeviceThatRanTheMindSinceTheyAsked() async throws {
        let inner = InMemoryRecordDatabase(), store = Meanwhile(inner), clock = Elapsed()
        let log = TurnLog(database: inner)
        let p1 = try await log.writer(for: DeviceID("watch")).append(.person, "q1", parents: [])
        _ = try await log.writer(for: DeviceID("pad")).append(.assistant, "a1", parents: [p1.ref])
        let brain = ScriptedBrain(.success("never"))
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, brain: brain, clock: clock)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        clock.advance(60)
        store.once(after: { $0.contains(Lease.recordID) }) { try await padRuns(inner, clock) }
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(store.ran, "control: the pad claimed inside the pass")
        #expect(try await inner.fetch(Lease.recordID).flatMap(Lease.init(record:))?.holder == DeviceID("pad"))
        #expect(try await log.read().ordered.map(\.text) == ["q1", "a1"])
        #expect(brain.says != nil, "the words wait")
        await lease.abandon()
    }

    /// A person's turn the pass began for is answered by a pad, whose lease then lapses, while the
    /// pass reads the log: nothing waits any more, so nothing is claimed, unasked words or not.
    /// Mutant: `ifFree` only for a pass that began for unasked words.
    @Test func aTurnAnsweredElsewhereWhileThePassReadsLeavesTheMindThere() async throws {
        let inner = InMemoryRecordDatabase(), store = Meanwhile(inner), clock = Elapsed()
        let log = TurnLog(database: inner)
        let phone = try await log.writer(for: DeviceID("phone")), pad = try await log.writer(for: DeviceID("pad"))
        let p0 = try await phone.append(.person, "q0", parents: [])
        let a0 = try await pad.append(.assistant, "a0", parents: [p0.ref])
        let p1 = try await phone.append(.person, "q1", parents: [a0.ref])
        let brain = ScriptedBrain(.success("never"))
        brain.says = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.")
        let (runner, lease) = try await makeRunner(database: store, brain: brain, clock: clock)
        store.once(before: { $0.contains { Turn.ref(ofRecordNamed: $0.name) != nil } }) {
            _ = try await pad.append(.assistant, "a1", parents: [p1.ref])
            try await padRuns(inner, clock)
        }
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(store.ran, "control: the pad answered inside the pass")
        #expect(try await inner.fetch(Lease.recordID).flatMap(Lease.init(record:))?.holder == DeviceID("pad"))
        #expect(try await log.read().ordered.map(\.text) == ["q0", "a0", "q1", "a1"])
        #expect(brain.requests.isEmpty)
        await lease.abandon()
    }

    /// A pad takes the lease and stops, and the lease lapses.
    private func padRuns(_ store: InMemoryRecordDatabase, _ clock: Elapsed) async throws {
        let pad = PrimaryLease(database: store, device: DeviceID("pad"), endpoint: nil, probe: NoSocketProbe(),
                               now: clock.now, monotonic: clock.uptime, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        guard case .primary = try await pad.takeOver() else { Issue.record("the pad should claim"); return }
        await pad.abandon()
        clock.advance(60)
    }

    /// Does something once beside a fetch by ID a test picks: before it reaches the store, or
    /// after it was answered and before the caller has the answer.
    private final class Meanwhile: ForwardingDatabase, @unchecked Sendable {
        typealias Pick = @Sendable ([RecordID]) -> Bool
        let base: any RecordDatabase
        private let lock = NSLock()
        private var before: Pick?, after: Pick?
        private var act: (@Sendable () async throws -> Void)?
        private var done = false
        init(_ base: any RecordDatabase) { self.base = base }
        var ran: Bool { lock.withLock { done } }
        func once(before: Pick? = nil, after: Pick? = nil, _ act: @escaping @Sendable () async throws -> Void) {
            lock.withLock { (self.before, self.after, self.act) = (before, after, act) }
        }
        private func take(_ ids: [RecordID], _ pick: Pick?) -> (@Sendable () async throws -> Void)? {
            guard let pick, pick(ids) else { return nil }
            return lock.withLock {
                defer { act = nil }
                if act != nil { done = true }
                return act
            }
        }
        func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
            try await take(ids, lock.withLock { before })?()
            let found = try await base.fetch(ids)
            try await take(ids, lock.withLock { after })?()
            return found
        }
    }

    /// The log's fetch by ID fails once the renewal has landed: the pass throws, the brain unasked.
    @Test func aProbeThatFailsAfterTheRenewalAsksTheBrainNothing() async throws {
        let store = InMemoryRecordDatabase()
        let gate = RenewalGate(store)
        let brain = ScriptedBrain(.success("never"))
        let (runner, lease) = try await makeRunner(database: gate, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        _ = try await limbSays("hi", in: store, nonce: "w1")
        let before = gate.leaseSavesLanded
        gate.arm(holdLeaseSave: false, failTurnFetch: true)
        await #expect(throws: RecordDatabaseError.self) { try await runner.answerPending(model: .sonnet) }
        #expect(brain.requests.isEmpty)
        #expect(gate.leaseSavesLanded == before + 1, "the renewal was sent beside the fetch")
        await lease.abandon()
    }
}

/// More of a pass's ways through the log, beside a renewal that has landed.
@Suite(.serialized) struct PassReadTests {
    private func limbSays(_ words: String, in store: InMemoryRecordDatabase, nonce: String) async throws {
        let log = TurnLog(database: store)
        _ = try await log.writer(for: DeviceID("watch-1")).append(.person, words, continuing: try await log.read(), nonce: nonce)
    }

    /// A reply comes to be owed while the log is fetched by ID, under a lease held fresh that a
    /// pad claimed since: the owed write is refused, and the brain is asked nothing.
    @Test func aReplyOwedMidPassUnderALeaseTakenAsksTheBrainNothing() async throws {
        let store = InMemoryRecordDatabase()
        let db = AfterRenewal(store)
        let brain = ScriptedBrain(.success("never"))
        let (runner, lease) = try await makeRunner(database: db, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        try await limbSays("hi", in: store, nonce: "w1")
        let first = try #require(try await TurnLog(database: store).read().heads.first)
        let pad = PrimaryLease(database: store, device: DeviceID("pad"), endpoint: nil, probe: NoSocketProbe(),
                               sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        _ = try await pad.takeOver()
        db.then = { brain.owes = OwedReply(parents: [first], nonce: "owed-nonce", text: "owed") }
        db.arm()
        do {
            _ = try await runner.answerPending(model: .sonnet)
            Issue.record("the pass answered")
        } catch TurnRunnerError.notPrimary {
        } catch TurnRunnerError.displaced {
        }
        #expect(brain.requests.isEmpty)
        #expect(try await TurnLog(database: store).read().ordered.map(\.text) == ["hi"])
        await lease.abandon(); await pad.abandon()
    }

    /// The same on a lease nobody took: the owed reply is written, then the turn answered once,
    /// over the log as read after it.
    @Test func aReplyOwedMidPassIsWrittenThenTheTurnAnswered() async throws {
        let store = InMemoryRecordDatabase()
        let db = AfterRenewal(store)
        let brain = ScriptedBrain(.success("answer"))
        let (runner, lease) = try await makeRunner(database: db, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        let log = TurnLog(database: store)
        let p0 = try await log.writer(for: DeviceID("watch-1")).append(.person, "zero", parents: [])
        let a0 = try await log.writer(for: DeviceID("pad")).append(.assistant, "a0", parents: [p0.ref])
        _ = try await log.writer(for: DeviceID("watch-1")).append(.person, "hi", parents: [a0.ref])
        db.then = { brain.owes = OwedReply(parents: [a0.ref], nonce: "owed-nonce", text: "owed") }
        db.arm()
        _ = try await runner.answerPending(model: .sonnet)
        #expect(brain.requests.count == 1)
        let texts = try await log.read().ordered.map(\.text)
        #expect(texts.contains("owed") && texts.contains("answer"))
        #expect(try await log.read().heads.count == 1)
        await lease.abandon()
    }

    /// The feed is behind on this device's own newest turn, which continues the waiting turn's
    /// parent beside it: nothing is answered this pass.
    @Test func aFeedBehindOnThisDevicesOwnNewestTurnIsNotAnswered() async throws {
        let store = InMemoryRecordDatabase()
        let log = TurnLog(database: store)
        let watch = try await log.writer(for: DeviceID("watch-1"))
        let hub = try await log.writer(for: DeviceID("mac-00000000-0000-4000-8000-000000000001"))
        let p1 = try await watch.append(.person, "q1", parents: [])
        let a1 = try await hub.append(.assistant, "a1", parents: [p1.ref], nonce: TurnRunner.replyNonce(for: [p1.ref]))
        _ = try await watch.append(.person, "q2", parents: [a1.ref])
        _ = try await hub.append(.assistant, "x", parents: [a1.ref], nonce: "x")
        let db = FeedHidesNewest(base: store, device: "mac-00000000-0000-4000-8000-000000000001")
        let brain = ScriptedBrain(.success("r"))
        let (runner, lease) = try await makeRunner(database: db, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain)
        guard case .primary = try await lease.acquire() else { Issue.record("the lease should be claimed"); return }
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(brain.requests.isEmpty)
        #expect(try await log.read().ordered.map(\.text) == ["q1", "a1", "q2", "x"])
        await lease.abandon()
    }
}

/// Once armed: the next fetch by ID naming a turn waits (2 s at most) for a save of the lease
/// alone to land, then runs `then` (which may throw) before answering.
final class AfterRenewal: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var armed = false, renewed = false
    private var _then: (@Sendable () async throws -> Void)?
    var then: (@Sendable () async throws -> Void)? {
        get { lock.withLock { _then } }
        set { lock.withLock { _then = newValue } }
    }
    init(_ base: any RecordDatabase) { self.base = base }
    func arm() { lock.withLock { armed = true; renewed = false } }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        if records.count == 1, records[0].id == Lease.recordID { lock.withLock { renewed = true } }
        return saved
    }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        let hit = lock.withLock { () -> Bool in
            guard armed, ids.contains(where: { Turn.ref(ofRecordNamed: $0.name) != nil }) else { return false }
            armed = false
            return true
        }
        if hit {
            for _ in 0..<200 where !lock.withLock({ renewed }) { try await Task.sleep(for: .milliseconds(10)) }
            try await then?()
        }
        return try await base.fetch(ids)
    }
}

/// The feed has not caught up with `device`'s newest turn alone.
struct FeedHidesNewest: ForwardingDatabase {
    let base: any RecordDatabase
    let device: String
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        let all = try await base.records(ofType: type)
        let newest = all.filter { $0.string("device") == device }.compactMap { $0.int("sequence") }.max()
        return all.filter { !($0.string("device") == device && $0.int("sequence") == newest) }
    }
}

/// Holds the next fetch by ID that names a reply's marker (the log's probe) until released,
/// counting saves of the lease alone that landed and saves of turns.
final class MarkerGate: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var armed = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var held = false
    private var leaseLanded = 0, turns = 0
    init(_ base: any RecordDatabase) { self.base = base }
    func arm() { lock.withLock { armed = true } }
    var holding: Bool { lock.withLock { held } }
    var leaseSavesLanded: Int { lock.withLock { leaseLanded } }
    var turnSaves: Int { lock.withLock { turns } }
    func release() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { waiter = nil; held = false }; return waiter }
        w?.resume()
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        lock.withLock {
            if records.count == 1, records[0].id == Lease.recordID { leaseLanded += 1 }
            if records.contains(where: { Turn.ref(ofRecordNamed: $0.id.name) != nil }) { turns += 1 }
        }
        return saved
    }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        let hold = lock.withLock { () -> Bool in
            guard armed, ids.contains(where: { $0.name.hasPrefix("append/") }) else { return false }
            armed = false
            return true
        }
        if hold { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in lock.withLock { waiter = c; held = true } } }
        return try await base.fetch(ids)
    }
}
