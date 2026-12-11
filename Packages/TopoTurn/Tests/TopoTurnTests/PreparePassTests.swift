import Foundation
import Testing
import TopoCore
import TopoCoreTesting
@testable import TopoTurn

/// A brain brings what the turns it is about to be asked need (a file a turn names, #859) before
/// the lease is judged for the ask, so however long that takes, the ask is on a word from the
/// lease no older than `askWithin`.
@Suite struct PreparePassTests {
    @Test func aSlowPrepareIsFollowedByAFreshWordOfTheLease() async throws {
        let clock = Elapsed()
        let events = Events()
        let store = LeaseWrites(InMemoryRecordDatabase(), clock: clock, events: events)
        let brain = ScriptedBrain(.success("hello"))
        let (runner, lease) = try await makeRunner(database: store, device: "mac-hub", brain: brain, clock: clock)
        guard case .primary = try await lease.acquire() else { throw CancellationError() }
        let log = TurnLog(database: store)
        let person = try await log.writer(for: DeviceID("phone")).append(.person, "hi", continuing: try await log.read())
        // The file takes longer to come than any word of the lease may be old at the ask.
        brain.duringPrepare = {
            clock.advance(TurnRunner.askWithin(lease.timing) * 2)
            events.add(.prepared(clock.uptime()))
        }
        brain.duringAnswer = { events.add(.asked(clock.uptime())) }
        let reply = try await runner.answerPending(model: .sonnet)
        #expect(reply?.text == "hello")
        #expect(brain.prepared == [[person.ref]])
        // Judged at the brain's boundary, not from what the runner hands it: the lease was written
        // after the prepare ended and before the ask, so the ask stands on a word younger than the
        // prepare. Mutant: prepare moved after the lease is judged.
        let all = events.all
        let prepared = try #require(all.firstIndex { if case .prepared = $0 { true } else { false } })
        let asked = try #require(all.firstIndex { if case .asked = $0 { true } else { false } })
        #expect(prepared < asked)
        let renewed = all[prepared..<asked].compactMap { if case .leaseWritten(let at) = $0 { at } else { nil } }
        guard case .asked(let askedAt) = all[asked], let last = renewed.last else {
            Issue.record("no write of the lease between the prepare and the ask: \(all)")
            return
        }
        #expect(askedAt - last <= TurnRunner.askWithin(lease.timing))
    }
}

/// What happened, in order, with the test's clock at each.
private final class Events: @unchecked Sendable {
    enum Event { case prepared(TimeInterval), asked(TimeInterval), leaseWritten(TimeInterval) }
    private let lock = NSLock()
    private var events: [Event] = []
    var all: [Event] { lock.withLock { events } }
    func add(_ event: Event) { lock.withLock { events.append(event) } }
}

/// Records each write of the lease's record, with the test's clock, as it answers.
private actor LeaseWrites: ForwardingDatabase {
    private let inner: InMemoryRecordDatabase
    private let clock: Elapsed
    private let events: Events
    nonisolated var base: any RecordDatabase { inner }

    init(_ inner: InMemoryRecordDatabase, clock: Elapsed, events: Events) {
        self.inner = inner
        self.clock = clock
        self.events = events
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        if records.contains(where: { $0.id == Lease.recordID }) { events.add(.leaseWritten(clock.uptime())) }
        return saved
    }
}
