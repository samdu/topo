import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// Holds the next save of the lease alone, the next fetch of the lease, or the next read of the
/// log that has a turn saying `saying`, once it is answered, until released: a save held is sent, and lands after the release, as a
/// CloudKit request in flight would.
final class PassGate: ForwardingDatabase, @unchecked Sendable {
    enum Hold { case leaseSave, leaseFetch, logRead }
    let base: any RecordDatabase
    private let lock = NSLock()
    private var armed: Hold?
    private var saying = ""
    private var waiter: CheckedContinuation<Void, Never>?
    private var held = false
    init(_ base: any RecordDatabase) { self.base = base }
    /// A log's read is armed before the turn is said, so no read that has the turn goes by unheld.
    func arm(_ hold: Hold, saying: String = "") { lock.withLock { armed = hold; self.saying = saying } }
    var holding: Bool { lock.withLock { held } }
    func release() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { waiter = nil; held = false }; return waiter }
        w?.resume()
    }
    private func hold() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in lock.withLock { waiter = c; held = true } }
    }
    private func take(_ hold: Hold, if matches: Bool) -> Bool {
        lock.withLock {
            guard matches, armed == hold else { return false }
            armed = nil
            return true
        }
    }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if take(.leaseSave, if: records.count == 1 && records[0].id == Lease.recordID) { await hold() }
        return try await base.save(records)
    }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        if take(.leaseFetch, if: ids == [Lease.recordID]) { await hold() }
        return try await base.fetch(ids)
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        let read = try await base.records(ofType: type)
        let wanted = lock.withLock { saying }
        let said = read.contains { Turn(record: $0)?.text.contains(wanted) == true }
        if take(.logRead, if: type == Turn.recordType && said) { await hold() }
        return read
    }
}

/// The hub's own probe, as `SocketLeaseProbe` reaches it: the hub's `holds` answers.
final class SelfProbe: LeaseProbe, @unchecked Sendable {
    var hub: HubMind?
    func confirms(_ lease: Lease) async -> Bool {
        guard let hub else { return false }
        return await hub.holds(lease.holder, epoch: lease.epoch)
    }
}

/// The switch turned off while a pass with a turn to answer is in flight: nothing is claimed after
/// the stop's abandon, the brain is not asked, and the lease lapses one duration later.
@Suite struct HubStopMidPassTests {
    private func switchOff(during hold: PassGate.Hold) async throws {
        let h = try HubRig()
        let gate = PassGate(h.db)
        let probe = SelfProbe()
        let configuration = h.configuration
        // Heartbeats rare enough that the save of the lease the gate catches is the pass's renewal.
        let timing = LeaseTiming(duration: 8, heartbeat: 4)
        let hub = HubMind(database: gate, device: h.hubID, endpoint: "127.0.0.1:1", probe: probe,
                          brain: h.brain, login: { await MindLogin.check(configuration) },
                          model: { .sonnet }, timing: timing, poll: .milliseconds(100))
        probe.hub = hub
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().holds })
        #expect(await eventually { await hub.snapshot().phase == .answering })
        let before = try #require(await h.lease())
        gate.arm(hold, saying: "hello there")
        try await h.phoneSays("hello there")
        #expect(await eventually { gate.holding })
        let off = Task { await hub.turnOff() }
        #expect(await eventually { await hub.snapshot().holds == false })
        gate.release()
        await off.value
        let after = try #require(await h.lease())
        #expect(await hub.snapshot().phase == .off)
        // Mutant: a pass's claims made without the session's mark.
        #expect(after.epoch == before.epoch, "the lease was claimed after the switch went off")
        #expect(!(await hub.snapshot().holds), "the hub holds the lease with the switch off")
        #expect(!h.rig.inputs.contains { $0.contains("hello there") }, "the brain was asked after the switch went off")
        try await Task.sleep(for: .seconds(9))
        #expect(try #require(await h.lease()).isExpired(at: Date()), "the lease is still being renewed after the switch went off")
    }

    /// What an update waits for (`HubMind.rests`): a mind that is off or answering with nothing
    /// in hand rests, and one with a pass in flight does not.
    @Test func theMindRestsOnlyWithNoPassInHand() async throws {
        let h = try HubRig()
        let gate = PassGate(h.db)
        let probe = SelfProbe()
        let configuration = h.configuration
        let hub = HubMind(database: gate, device: h.hubID, endpoint: "127.0.0.1:1", probe: probe,
                          brain: h.brain, login: { await MindLogin.check(configuration) },
                          model: { .sonnet }, timing: LeaseTiming(duration: 8, heartbeat: 4), poll: .milliseconds(100))
        probe.hub = hub
        #expect(await hub.rests, "a mind that is off does not rest")
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        #expect(await eventually { await hub.rests }, "a mind answering with nothing to answer does not rest")
        gate.arm(.logRead, saying: "hello there")
        try await h.phoneSays("hello there")
        #expect(await eventually { gate.holding })
        // Mutant: `rests` answered from the phase alone.
        #expect(!(await hub.rests), "a mind with a pass in flight rests")
        gate.release()
        #expect(await eventually { await hub.rests }, "the mind never rests after its pass")
        await hub.turnOff()
        #expect(await hub.rests)
    }

    @Test func switchOffWhileAPassRenewsTheLeaseLeavesNoLeaseHeld() async throws {
        try await switchOff(during: .leaseSave)
    }

    @Test func switchOffWhileAPassReadsTheLogLeavesNoLeaseHeld() async throws {
        try await switchOff(during: .logRead)
    }

    /// A stop that lands while a pass asks for a lapsed lease, with a turn waiting: that `acquire()`
    /// is refused, and the runner the pass goes on to, under the session's mark, claims nothing
    /// either and asks the brain nothing.
    @Test func switchOffWhileAPassAsksForALapsedLeaseLeavesNoLeaseHeld() async throws {
        let h = try HubRig()
        let gate = PassGate(h.db)
        let configuration = h.configuration
        // No heartbeat runs, so the lease lapses a second after the start's takeover.
        let hub = HubMind(database: gate, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(),
                          brain: h.brain, login: { await MindLogin.check(configuration) }, model: { .sonnet },
                          timing: LeaseTiming(duration: 1, heartbeat: 3600), poll: .seconds(3600), answeringPoll: .seconds(3600),
                          leaseSleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        #expect(await eventually { await hub.snapshot().holds == false })
        let before = try #require(await h.lease())
        try await h.phoneSays("hello there")
        gate.arm(.leaseFetch)
        await hub.trigger(.push)
        #expect(await eventually { gate.holding })
        let abandons = await hub.lease.abandons
        let off = Task { await hub.turnOff() }
        #expect(await eventually { await hub.lease.abandons > abandons })
        gate.release()
        await off.value
        // Mutant: the runner handed no mark (`answerPending(since: nil, …)`), so it takes one after the abandon.
        #expect(try #require(await h.lease()).epoch == before.epoch, "the lease was claimed after the switch went off")
        #expect(await hub.lease.held == nil, "the hub holds the lease with the switch off")
        #expect(!h.rig.inputs.contains { $0.contains("hello there") }, "the brain was asked after the switch went off")
    }

    /// A heartbeat of the lease's own loop is out when the switch goes off, or the Mac goes to
    /// sleep: the stop returns only once it has been answered, and nothing moves the record after.
    @Test(arguments: [false, true])
    func aStopWaitsForAHeartbeatOut(sleeping: Bool) async throws {
        let h = try HubRig()
        let gate = PassGate(h.db)
        let configuration = h.configuration
        // No turn is written, so every save of the lease alone is a heartbeat of the loop's.
        let hub = HubMind(database: gate, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(),
                          brain: h.brain, login: { await MindLogin.check(configuration) }, model: { .sonnet },
                          timing: LeaseTiming(duration: 8, heartbeat: 0.2), poll: .seconds(3600), answeringPoll: .seconds(3600))
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        gate.arm(.leaseSave)
        #expect(await eventually { gate.holding })
        let before = await h.leaseTag()
        let stopped = Ended()
        let stop = Task {
            if sleeping { await hub.willSleep() } else { await hub.turnOff() }
            stopped.set()
        }
        try await Task.sleep(for: .milliseconds(300))
        // Mutant: `stop()` that does not wait for the lease to settle returns with the save out.
        #expect(!stopped.isSet, "the stop returned with a heartbeat out")
        gate.release()
        await stop.value
        let after = await h.leaseTag()
        #expect(after != before, "the heartbeat out at the stop landed")
        try await Task.sleep(for: .milliseconds(600))
        #expect(await h.leaseTag() == after, "the record moved after the stop returned")
        if sleeping { await hub.turnOff() }
    }

    /// The Mac wakes while the sleep before it is still waiting for a heartbeat out: the turn the
    /// process was in the middle of is cut all the same, and the mind starts once it has been.
    /// Mutant: a wake that starts a session at once, so the sleep returns without the cut and the
    /// old process carries its turn on, tools and all, beside whatever answers it next.
    @Test func aWakeWhileTheSleepIsStillStoppingDoesNotSpareTheTurnInFlight() async throws {
        let h = try HubRig(silence: .seconds(60))
        let gate = PassGate(h.db)
        let configuration = h.configuration
        let hub = HubMind(database: gate, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(),
                          brain: h.brain, login: { await MindLogin.check(configuration) }, model: { .sonnet },
                          timing: LeaseTiming(duration: 8, heartbeat: 0.2), poll: .milliseconds(100))
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        try await h.phoneSays("HANG hello")
        #expect(await eventually { h.rig.inputs.contains("HANG hello") })
        let pid = try #require(await hub.pid)
        gate.arm(.leaseSave)
        #expect(await eventually { gate.holding })
        let slept = Ended()
        let sleep = Task {
            await hub.willSleep()
            slept.set()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!slept.isSet)
        await hub.didWake()
        gate.release()
        await sleep.value
        #expect(gone(pid), "the process that slept with a turn was left running")
        // The wake was not lost: the mind stands by again, for a turn nobody has been asked.
        #expect(await eventually { await hub.snapshot().phase == .standby })
        #expect(await eventually { await hub.pid.map { $0 != pid } ?? false })
        await hub.turnOff()
    }

    /// A stop that lands between a pass's look at the lease and its `resume()` of a lapsed lease:
    /// the lease lapses as soon as it is claimed and heartbeats never run, so every pass asks for
    /// it, and the switch goes off and on again and again while the passes run back to back. After
    /// each stop the lease holds nothing. The window is one suspension of a pass's several,
    /// so a run hits it a few times rather than every time.
    @Test func aStopAmongPassesThatAskForTheLeaseLeavesNothingHeld() async throws {
        let h = try HubRig()
        let hub = HubMind(database: h.db, device: h.hubID, endpoint: "127.0.0.1:1", probe: Confirming(),
                          brain: h.brain, login: { .signedIn("test") }, model: { .sonnet },
                          timing: LeaseTiming(duration: 0.001, heartbeat: 3600), poll: .zero, answeringPoll: .zero,
                          leaseSleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        for round in 0..<100 {
            try await Task.sleep(for: .microseconds(Int.random(in: 0...3000)))
            await hub.turnOff()
            // Mutant: the pass's `resume()` of a lapsed lease made without the session's mark.
            if await hub.lease.held != nil {
                Issue.record("a claim landed after the stop's abandon, round \(round)")
                break
            }
            await hub.turnOn()
        }
        await hub.turnOff()
    }
}

/// Set once, from any task.
final class Ended: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func set() { lock.withLock { done = true } }
    var isSet: Bool { lock.withLock { done } }
}
