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
        let events = Marks()
        let store = LeaseWrites(InMemoryRecordDatabase(), clock: clock, events: events)
        let brain = ScriptedBrain(.success("hello"))
        let (runner, lease) = try await makeRunner(database: store, device: "mac-00000000-0000-4000-8000-000000000001", brain: brain, clock: clock)
        guard case .primary = try await lease.acquire() else { throw CancellationError() }
        let log = TurnLog(database: store)
        let person = try await log.writer(for: DeviceID("phone")).append(.person, "hi", continuing: try await log.read())
        // The file takes longer to come than any word of the lease may be old at the ask.
        brain.duringPrepare = {
            clock.advance(TurnRunner.askWithin(lease.timing) * 2)
            events.add("prepared \(clock.uptime())")
        }
        brain.duringAnswer = { events.add("asked \(clock.uptime())") }
        let reply = try await runner.answerPending(model: .sonnet)
        #expect(reply?.text == "hello")
        #expect(brain.prepared == [[person.ref]])
        // Judged at the brain's boundary, not from what the runner hands it: the lease was written
        // after the prepare ended and before the ask, so the ask stands on a word younger than the
        // prepare. Mutant: prepare moved after the lease is judged.
        // Each event as its name and the test's clock at it, in the order they happened.
        let all = events.all.map { mark -> (String, TimeInterval) in
            let parts = mark.split(separator: " ")
            return (String(parts[0]), TimeInterval(String(parts[1])) ?? .nan)
        }
        let prepared = try #require(all.firstIndex { $0.0 == "prepared" })
        let asked = try #require(all.firstIndex { $0.0 == "asked" })
        #expect(prepared < asked)
        let renewed = all[prepared..<asked].filter { $0.0 == "lease" }.map(\.1)
        let askedAt = all[asked].1
        guard let last = renewed.last else {
            Issue.record("no write of the lease between the prepare and the ask: \(events.all)")
            return
        }
        #expect(askedAt - last <= TurnRunner.askWithin(lease.timing))
    }

    /// Words said on this device are made ready for as a turn in the log is, unless the brain was
    /// given them ahead. Mutant: `run` asking with no prepare, so a conversation that came with the
    /// mind is never gone on with by the first words typed here.
    @Test func wordsSaidHereArePreparedForUnlessHeardAhead() async throws {
        let brain = ScriptedBrain(.success("one"), .success("two"))
        let (runner, _) = try await makeRunner(database: InMemoryRecordDatabase(), brain: brain)
        brain.duringPrepare = { #expect(brain.requests.isEmpty, "asked before it was ready") }
        let first = try await runner.run("first", model: .sonnet)
        #expect(brain.prepared == [[first.person.ref]])
        brain.duringPrepare = nil
        brain.hears = true
        _ = try await runner.run("second", model: .sonnet, known: [first.person, first.assistant])
        #expect(brain.heard.count == 1)
        #expect(brain.prepared == [[first.person.ref]])
    }
}

/// Records each write of the lease's record, with the test's clock, as it answers.
private actor LeaseWrites: ForwardingDatabase {
    private let inner: InMemoryRecordDatabase
    private let clock: Elapsed
    private let events: Marks
    nonisolated var base: any RecordDatabase { inner }

    init(_ inner: InMemoryRecordDatabase, clock: Elapsed, events: Marks) {
        self.inner = inner
        self.clock = clock
        self.events = events
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        if records.contains(where: { $0.id == Lease.recordID }) { events.add("lease \(clock.uptime())") }
        return saved
    }
}
