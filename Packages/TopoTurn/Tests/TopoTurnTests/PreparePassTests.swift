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
        let store = InMemoryRecordDatabase()
        let brain = ScriptedBrain(.success("hello"))
        let clock = Elapsed()
        let (runner, lease) = try await makeRunner(database: store, device: "mac-hub", brain: brain, clock: clock)
        guard case .primary = try await lease.acquire() else { throw CancellationError() }
        let log = TurnLog(database: store)
        let person = try await log.writer(for: DeviceID("phone")).append(.person, "hi", continuing: try await log.read())
        // The file takes longer to come than any word of the lease may be old at the ask.
        brain.duringPrepare = { clock.advance(TurnRunner.askWithin(lease.timing) * 2) }
        let reply = try await runner.answerPending(model: .sonnet)
        #expect(reply?.text == "hello")
        // Mutant: prepare not called, or called after the lease is judged.
        #expect(brain.prepared == [[person.ref]])
        let age = try #require(brain.requests.first?.leaseAge)
        #expect(age <= TurnRunner.askWithin(lease.timing))
    }
}
