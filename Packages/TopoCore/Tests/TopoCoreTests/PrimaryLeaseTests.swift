import Foundation
import Testing
import TopoCore
import TopoCoreTesting

@Suite struct ContinuousUptimeTests {
    @Test func defaultMonotonicClockOnlyGoesForwardAndTracksRealTime() async throws {
        let a = PrimaryLease.continuousUptime()
        try await Task.sleep(for: .milliseconds(20))
        let b = PrimaryLease.continuousUptime()
        #expect(a > 0)
        #expect(b - a >= 0.02)
        #expect(b - a < 5)
    }

    /// The only test here on the real clocks, so its lease has to be longer than a loaded
    /// machine takes to claim one: at fifty milliseconds the claim itself could eat the lease
    /// and the holder was no longer primary by the line after it (#94).
    @Test func aLeaseOnTheDefaultClocksLapsesInRealTime() async throws {
        let db = InMemoryRecordDatabase()
        let p = PrimaryLease(database: db, device: phone, endpoint: nil, probe: StubProbe.allDead,
                             timing: LeaseTiming(duration: 1, heartbeat: 60), sleep: Ticker().sleep)
        _ = try await p.acquire()
        #expect(await p.isPrimary())
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(!(await p.isPrimary()))
    }
}

@Suite struct PrimaryLeaseTests {
    let db = InMemoryRecordDatabase()
    let clock = ManualClock()

    func lease(_ device: DeviceID, probe: StubProbe = .allAlive, ticker: Ticker = Ticker()) -> PrimaryLease {
        PrimaryLease(database: db, device: device, endpoint: "\(device.rawValue).local:1",
                     probe: probe, now: clock.read, monotonic: clock.uptime, sleep: ticker.sleep)
    }

    @Test func firstClaimCreatesTheRecord() async throws {
        let p = lease(phone)
        let outcome = try await p.acquire()
        let held = try #require(await p.held)
        #expect(outcome == .primary(held))
        #expect(held.holder == phone && held.epoch == 1)
        #expect(held.expiresAt == clock.now + 10)
        #expect(await p.isPrimary())
    }

    @Test func theFirstClaimIsWonByExactlyOneDevice() async throws {
        // A staked record names no endpoint, so no probe can confirm it.
        let p = lease(phone, probe: .allDead), h = lease(hub, probe: .allDead)
        let (a, b) = try await (p.claimIfNone(), h.claimIfNone())
        #expect(a != b)
        #expect(!(try await p.claimIfNone()))
        let pHeld = await p.held, hHeld = await h.held
        #expect(pHeld == nil && hHeld == nil)
        let record = try #require(await db.current(Lease.recordID))
        #expect(Lease(record: record)?.holder == (a ? phone : hub))
        // The winner takes it properly on its first turn; the loser defers.
        let winner = a ? p : h
        guard case .primary = try await winner.acquire() else { Issue.record("winner should hold"); return }
    }

    @Test func aClaimOverALapsedVersionFailsIfAHeartbeatLandedFirst() async throws {
        let h = lease(hub)
        _ = try await h.acquire()
        clock.advance(11)
        let lapsed = try #require(await db.current(Lease.recordID))
        // The holder heartbeats between the read and the claim: the version moved.
        clock.advance(-2)
        #expect(try await h.heartbeat())
        let p = lease(phone, probe: .allDead)
        clock.advance(2)
        #expect(!(try await p.claim(overLapsed: lapsed)))
        #expect(!(await p.isPrimary()))
        // Read again, lapsed for real, the claim goes through.
        clock.advance(11)
        let again = try #require(await db.current(Lease.recordID))
        #expect(try await p.claim(overLapsed: again))
        #expect(await p.isPrimary())
        #expect(await p.held?.epoch == 2)
        // Not over a fresh one, and not over its own.
        let fresh = try #require(await db.current(Lease.recordID))
        #expect(!(try await h.claim(overLapsed: fresh)))
    }

    @Test func anAbandonedLeaseStopsHeartbeatingAndLapses() async throws {
        let ticker = Ticker()
        let p = lease(phone, ticker: ticker)
        _ = try await p.acquire()
        #expect(await p.isPrimary())
        await p.abandon()
        #expect(!(await p.isPrimary()))
        #expect(await p.held == nil)
        let before = try #require(await db.current(Lease.recordID)).changeTag
        await ticker.tick(); await ticker.tick()
        #expect(try #require(await db.current(Lease.recordID)).changeTag == before)
        clock.advance(11)
        #expect(Lease(record: try #require(await db.current(Lease.recordID)))?.isExpired(at: clock.now) == true)
    }

    @Test func heartbeatExtendsWithoutChangingEpoch() async throws {
        let p = lease(phone)
        _ = try await p.acquire()
        clock.advance(5)
        #expect(try await p.heartbeat())
        let held = try #require(await p.held)
        #expect(held.epoch == 1 && held.expiresAt == clock.now + 10)
        clock.advance(9)
        #expect(await p.isPrimary())
    }

    @Test func heartbeatsRunOnTheirOwnOnceGranted() async throws {
        let ticker = Ticker()
        let p = lease(phone, ticker: ticker)
        _ = try await p.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        clock.advance(5)
        await ticker.tick()
        let due = clock.now + 10
        #expect(await eventually { await p.held?.expiresAt == due })
        #expect(await p.held?.epoch == 1)
        #expect(await eventually { await ticker.sleeping == 1 })
    }

    /// One renewal that fails does not lose the lease. Mutant: the next one an interval later, past
    /// the duration.
    @Test func aFailedHeartbeatIsTriedAgainInsideTheDuration() async throws {
        let refusing = RefusesSaves(base: db), waits = Waits(clock)
        let p = PrimaryLease(database: refusing, device: phone, endpoint: nil, probe: StubProbe.allAlive,
                             now: clock.read, monotonic: clock.uptime, sleep: waits.sleep)
        _ = try await p.acquire()
        await refusing.refuseNext()
        await waits.allow(1)
        #expect(await eventually { await refusing.refused == 1 })
        // The request took its time to fail.
        clock.advance(1)
        let due = clock.now + 1 + 10
        await waits.allow(1)
        #expect(await eventually { await p.held?.expiresAt == due })
        #expect(await p.held?.epoch == 1)
        #expect(await p.isPrimary())
        #expect(await eventually { await waits.asked == [5, 1, 5] })
    }

    @Test func heartbeatLoopEndsWhenDisplaced() async throws {
        let hubTicker = Ticker()
        let h = lease(hub, ticker: hubTicker)
        _ = try await h.acquire()
        #expect(await eventually { await hubTicker.sleeping == 1 })
        clock.advance(1)
        _ = try await lease(phone, probe: .allDead).acquire()
        await hubTicker.tick()
        #expect(await eventually { await h.held == nil })
        #expect(!(await h.isPrimary()))
        #expect(await hubTicker.sleeping == 0)
    }

    @Test func holderThatCannotHeartbeatIsNotPrimaryAfterExpiry() async throws {
        let p = lease(phone)
        _ = try await p.acquire()
        clock.advance(10)
        #expect(!(await p.isPrimary()))
        #expect(try await !p.heartbeat())
        #expect(await p.held == nil)
    }

    @Test func retakingOwnLapsedLeaseIsANewClaim() async throws {
        let p = lease(phone)
        _ = try await p.acquire()
        clock.advance(60)
        #expect(!(await p.isPrimary()))
        _ = try await p.acquire()
        #expect(await p.held?.epoch == 2)
        #expect(await p.isPrimary())
    }

    @Test func liveHolderKeepsTheLease() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(3)
        let probe = StubProbe.allAlive
        let p = lease(phone, probe: probe)
        let outcome = try await p.acquire()
        guard case .held(let by) = outcome else { Issue.record("expected .held, got \(outcome)"); return }
        #expect(by.holder == hub)
        #expect(await probe.asked == [hub])
        #expect(!(await p.isPrimary()))
    }

    @Test func deadHolderIsReplacedOnAFailedProbeBeforeExpiry() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(1)
        let probe = StubProbe.allDead
        let p = lease(phone, probe: probe)
        let outcome = try await p.acquire()
        let held = try #require(await p.held)
        #expect(outcome == .primary(held))
        #expect(held.holder == phone && held.epoch == 2)
        #expect(await probe.asked == [hub])
    }

    @Test func expiredLeaseIsClaimedWithoutProbing() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(10)
        let probe = StubProbe.allAlive
        let p = lease(phone, probe: probe)
        _ = try await p.acquire()
        #expect(await p.held?.holder == phone)
        #expect(await probe.asked.isEmpty)
    }

    @Test func slowProbeStillMintsAFreshLease() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(1)
        let slow = SlowProbe(clock: clock, cost: 12, answer: false)
        let p = PrimaryLease(database: db, device: phone, endpoint: nil, probe: slow, now: clock.read, sleep: Ticker().sleep)
        guard case .primary(let l) = try await p.acquire() else { Issue.record("expected .primary"); return }
        #expect(l.expiresAt == clock.now + 10)
        #expect(await p.isPrimary())
    }

    @Test func displacedHolderLearnsOnHeartbeat() async throws {
        let h = lease(hub)
        _ = try await h.acquire()
        clock.advance(1)
        _ = try await lease(phone, probe: .allDead).acquire()
        #expect(await h.isPrimary())
        #expect(try await !h.heartbeat())
        #expect(!(await h.isPrimary()))
        #expect(await h.held == nil)
    }

    @Test func aBatchSavedWithAHeartbeatLandsOnlyWhileTheLeaseIsHeld() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        let first = Record(type: "Note", id: RecordID("note/1"))
        clock.advance(2)
        let saved = try #require(try await h.heartbeat(saving: [first]))
        #expect(saved.map(\.id) == [first.id])
        #expect(await db.current(first.id) != nil)
        let held = try #require(await h.held)
        #expect(held.epoch == 1 && held.expiresAt == clock.now + 10)

        clock.advance(1)
        _ = try await lease(phone, probe: .allDead).acquire()
        let second = Record(type: "Note", id: RecordID("note/2"))
        #expect(try await h.heartbeat(saving: [second]) == nil)
        #expect(await db.current(second.id) == nil)
        #expect(!(await h.isPrimary()))
        // Displaced, so it yields to the taker rather than claiming back.
        guard case .unreachable(let taker) = try await h.acquire() else { Issue.record("should yield"); return }
        #expect(taker.holder == phone)
    }

    @Test func aConflictOnTheBatchItselfLeavesTheLeaseHeldAndPropagates() async throws {
        let h = lease(hub)
        _ = try await h.acquire()
        let taken = Record(type: "Note", id: RecordID("note/1"))
        _ = try await db.save([taken])
        await #expect(throws: RecordDatabaseError.self) { try await h.heartbeat(saving: [taken]) }
        #expect(await h.isPrimary())
    }

    @Test func aBatchNotHeldIsRefusedWithoutAWrite() async throws {
        let h = lease(hub)
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) == nil)
        #expect(await db.current(RecordID("note/1")) == nil)
    }

    @Test func aBatchAfterHeartbeatsRanLateClaimsAfreshWhileNobodyElseHasClaimed() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        // No heartbeat landed inside the duration: not primary, and nobody took the lease.
        clock.advance(11)
        #expect(!(await h.isPrimary()))
        let note = Record(type: "Note", id: RecordID("note/1"))
        let saved = try #require(try await h.heartbeat(saving: [note]))
        #expect(saved.map(\.id) == [note.id])
        #expect(await db.current(note.id) != nil)
        // A fresh claim, one epoch on, in the batch's own save.
        let held = try #require(await h.held)
        #expect(held.epoch == 2 && held.expiresAt == clock.now + 10)
        #expect(await h.isPrimary())
        let record = try #require(await db.current(Lease.recordID))
        #expect(Lease(record: record) == held)
    }

    @Test func aBatchClaimsAfreshAfterTheHeartbeatLoopFoundTheLeaseLapsed() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        // The late heartbeat itself finds the lapse: the lease is no longer held.
        #expect(try await !h.heartbeat())
        #expect(await h.held == nil)
        let note = Record(type: "Note", id: RecordID("note/1"))
        #expect(try await h.heartbeat(saving: [note]) != nil)
        #expect(await h.held?.epoch == 2)
        #expect(await h.isPrimary())
    }

    @Test func aBatchClaimsAfreshOverALateHeartbeatOfItsOwnThatLanded() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        // A heartbeat that reached the server and whose answer never came back: the record is
        // this lease at a version the holder never saw.
        let mine = try #require(await db.current(Lease.recordID))
        _ = try await db.save([mine])
        clock.advance(11)
        let note = Record(type: "Note", id: RecordID("note/1"))
        #expect(try await h.heartbeat(saving: [note]) != nil)
        #expect(await db.current(note.id) != nil)
        #expect(await h.held?.epoch == 2)
    }

    @Test func aBatchAfterTheLeaseLapsedIsRefusedOnceAnotherDeviceHasClaimed() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        // The lapsed lease is anybody's: the phone claims it without a probe.
        guard case .primary = try await lease(phone, probe: .allDead).acquire() else { Issue.record("phone should claim"); return }
        let note = Record(type: "Note", id: RecordID("note/1"))
        #expect(try await h.heartbeat(saving: [note]) == nil)
        #expect(await db.current(note.id) == nil)
        #expect(!(await h.isPrimary()))
        let record = try #require(await db.current(Lease.recordID))
        #expect(Lease(record: record)?.holder == phone)
        // It yields to the claimant, as a displaced holder does.
        guard case .unreachable(let taker) = try await h.acquire() else { Issue.record("should yield"); return }
        #expect(taker.holder == phone)
        // And nothing is left to claim over: a second batch is refused without a read deciding it.
        #expect(try await h.heartbeat(saving: [note]) == nil)
        #expect(await db.current(note.id) == nil)
    }

    @Test func aClaimLandingBetweenTheLapsedHoldersReadAndItsBatchRefusesTheBatch() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        let p = lease(phone, probe: .allDead)
        let note = Record(type: "Note", id: RecordID("note/1"))
        // The phone claims after the hub has read the record and before the hub's batch is judged.
        let db = db
        await db.setBeforeSave { records in
            guard records.contains(where: { $0.id == note.id }) else { return }
            await db.setBeforeSave(nil)
            _ = try? await p.acquire()
        }
        #expect(try await h.heartbeat(saving: [note]) == nil)
        #expect(await db.current(note.id) == nil)
        #expect(await p.isPrimary())
        #expect(!(await h.isPrimary()))
        let record = try #require(await db.current(Lease.recordID))
        #expect(Lease(record: record)?.holder == phone)
    }

    @Test func aLeaseAbandonedWhileTheBatchReadsTheRecordIsNotClaimedAfresh() async throws {
        let reads = ReadGate(db)
        let h = PrimaryLease(database: reads, device: hub, endpoint: "hub.local:1", probe: StubProbe.allDead,
                             now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        _ = try await h.acquire()
        clock.advance(11)
        #expect(try await !h.heartbeat())
        // The batch's read of the record is out when the claim is abandoned.
        await reads.hold()
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        #expect(await eventually { await reads.waiting })
        await h.abandon()
        await reads.release()
        #expect(try await batch.value == nil)
        #expect(await db.current(note.id) == nil)
        #expect(!(await h.isPrimary()))
        let record = try #require(await db.current(Lease.recordID))
        #expect(Lease(record: record)?.epoch == 1)
    }

    private func lease(_ device: DeviceID, on database: any RecordDatabase, ticker: Ticker = Ticker()) -> PrimaryLease {
        PrimaryLease(database: database, device: device, endpoint: "\(device.rawValue).local:1", probe: StubProbe.allDead,
                     now: clock.read, monotonic: clock.uptime, sleep: ticker.sleep)
    }

    @Test func aLeaseAbandonedWhileItsHeartbeatIsOutStaysAbandoned() async throws {
        let slow = LateAnswers(db)
        let ticker = Ticker()
        let h = lease(hub, on: slow, ticker: ticker)
        _ = try await h.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        clock.advance(5)
        // The loop's own heartbeat lands and its answer does not come back.
        await slow.holdNextSaveAnswer()
        await ticker.tick()
        #expect(await eventually { await slow.savesOut == 1 })
        await h.abandon()
        #expect(await h.held == nil)
        await slow.releaseSaves()
        for _ in 0..<500 { await Task.yield() }
        #expect(await h.held == nil)
        #expect(!(await h.isPrimary()))
        // Nothing renews the record after it.
        let before = await db.current(Lease.recordID)?.changeTag
        clock.advance(4)
        await ticker.tick()
        await ticker.tick()
        for _ in 0..<500 { await Task.yield() }
        #expect(await db.current(Lease.recordID)?.changeTag == before)
    }

    /// A heartbeat the loop sent before an abandon lands after it, as a CloudKit request in flight
    /// does; `settled()` returns only once it has been answered, and the record it wrote expires
    /// within one duration of the abandon, since it was built before it.
    @Test func settledWaitsForAHeartbeatOutAtTheAbandon() async throws {
        let gate = LandsOnRelease(db)
        let ticker = Ticker()
        let h = lease(hub, on: gate, ticker: ticker)
        _ = try await h.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        clock.advance(5)
        gate.holdNextSave()
        await ticker.tick()
        #expect(await eventually { gate.holding })
        let before = await db.current(Lease.recordID)?.changeTag
        await h.abandon()
        let abandonedAt = clock.now
        let settled = Flag()
        let settling = Task { await h.settled(); _ = settled.set() }
        for _ in 0..<500 { await Task.yield() }
        // Mutant: `settled()` that does not wait at the gate returns with the save still out.
        #expect(!settled.isSet, "settled() returned with a heartbeat still out")
        #expect(await db.current(Lease.recordID)?.changeTag == before)
        clock.advance(3)
        gate.release()
        await settling.value
        let landed = try #require(await db.current(Lease.recordID).flatMap(Lease.init(record:)))
        #expect(await db.current(Lease.recordID)?.changeTag != before, "the heartbeat out at the abandon landed")
        #expect(landed.expiresAt <= abandonedAt + LeaseTiming.standard.duration)
        #expect(await h.held == nil)
    }

    /// A request that is never answered holds `settled()` no longer than the lease's patience and
    /// a second, whatever the database under it does.
    @Test func settledGivesUpAtItsBound() async throws {
        let gate = LandsOnRelease(db)
        let timing = LeaseTiming(duration: 3, heartbeat: 1)
        let h = PrimaryLease(database: gate, device: hub, endpoint: "hub.local:1", probe: StubProbe.allDead,
                             timing: timing, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        _ = try await h.acquire()
        gate.holdNextSave()
        let beat = Task { try? await h.heartbeat() }
        #expect(await eventually { gate.holding })
        await h.abandon()
        let began = ContinuousClock.now
        let settled = Flag()
        Task { await h.settled(); _ = settled.set() }
        // Mutant: `settled()` with no bound of its own waits for the request for ever.
        while !settled.isSet, ContinuousClock.now - began < .seconds(timing.patience + 3) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let took = ContinuousClock.now - began
        #expect(settled.isSet, "settled() outlived its bound")
        #expect(took >= .seconds(timing.patience), "settled() returned with the save out: \(took)")
        gate.release()
        _ = await beat.value
    }

    @Test func aBatchWhoseLeaseWasAbandonedWhileItsSaveWasOutLeavesNothingHeld() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        await slow.holdNextSaveAnswer()
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        #expect(await eventually { await slow.savesOut == 1 })
        await h.abandon()
        await slow.releaseSaves()
        // The save had landed, so its records are reported; the lease is not taken back.
        #expect(try await batch.value?.map(\.id) == [note.id])
        #expect(await h.held == nil)
        #expect(!(await h.isPrimary()))
    }

    @Test func twoTurnsAtOnceOnADeviceHoldingNothingLeaveItPrimary() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        // The first claim lands and its answer does not come back; the second waits for it.
        await slow.holdNextSaveAnswer()
        let first = Task { try await h.acquire() }
        #expect(await eventually { await slow.savesOut == 1 })
        let second = Task { try await h.acquire() }
        for _ in 0..<500 { await Task.yield() }
        await slow.releaseSaves()
        _ = try await (first.value, second.value)
        #expect(await h.isPrimary())
        guard case .primary = try await h.acquire() else { Issue.record("should be primary"); return }
    }

    // MARK: One operation at a time

    @Test func aCallMadeWhileAnotherIsOutWaitsForItsAnswer() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        clock.advance(4)
        // A heartbeat lands and its answer does not come back.
        await slow.holdNextSaveAnswer()
        let renewal = Task { try await h.heartbeat() }
        #expect(await eventually { await slow.savesOut == 1 })
        let calls = await slow.calls
        // A turn and a reply's batch are asked for meanwhile: neither reads or writes the record.
        let turn = Task { try await h.acquire() }
        let batch = Task { try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) }
        for _ in 0..<500 { await Task.yield() }
        #expect(await slow.calls == calls)
        await slow.releaseSaves()
        #expect(try await renewal.value)
        guard case .primary(let kept) = try await turn.value else { Issue.record("the turn should keep the lease"); return }
        #expect(kept.epoch == 1)
        #expect(try await batch.value != nil)
        #expect(await h.isPrimary())
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func overlappingHeartbeatsKeepTheLease() async throws {
        let p = lease(phone)
        _ = try await p.acquire()
        clock.advance(1)
        async let h1 = p.heartbeat()
        async let h2 = p.heartbeat()
        let results = try await [h1, h2]
        #expect(results == [true, true])
        #expect(await p.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func aBatchWhoseClaimWasAbandonedIsNotWrittenUnderALeaseTakenSince() async throws {
        let reads = ReadGate(db)
        let h = lease(hub, on: reads)
        _ = try await h.acquire()
        clock.advance(11)
        #expect(try await !h.heartbeat())
        await reads.hold()
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        #expect(await eventually { await reads.waiting })
        // The claim is abandoned and a turn asks for the lease again, all while the batch's
        // read is out: the turn waits for the batch, which ends with nothing written.
        await h.abandon()
        let turn = Task { try await h.acquire() }
        for _ in 0..<500 { await Task.yield() }
        await reads.release()
        #expect(try await batch.value == nil)
        guard case .primary(let again) = try await turn.value else { Issue.record("should claim again"); return }
        #expect(again.epoch == 2)
        #expect(await db.current(note.id) == nil)
        #expect(await h.held == again)
        #expect(await h.isPrimary())
    }

    @Test func aTurnBehindAFreshClaimWhoseAnswerIsLateRenewsThatClaim() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        clock.advance(11)
        // The batch's fresh claim lands at epoch 2 and its answer does not come back.
        await slow.holdNextSaveAnswer()
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        #expect(await eventually { await slow.savesOut == 1 })
        // A turn asks for the lease meanwhile. It reads nothing until the answer is in, so
        // it finds epoch 2 held and renews it rather than claiming a third over it.
        let turn = Task { try await h.acquire() }
        for _ in 0..<500 { await Task.yield() }
        await slow.releaseSaves()
        #expect(try await batch.value?.map(\.id) == [note.id])
        guard case .primary(let kept) = try await turn.value else { Issue.record("should be primary"); return }
        #expect(kept.epoch == 2)
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
        #expect(await h.isPrimary())
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/2"))]) != nil)
    }

    @Test func aHeartbeatAnsweredAfterItsLeaseRanOutIsFalseAndTheBatchBehindItClaimsAfresh() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        clock.advance(4)
        // The heartbeat lands, good to 14 s, and its answer does not come back until 15 s.
        await slow.holdNextSaveAnswer()
        let late = Task { try await h.heartbeat() }
        #expect(await eventually { await slow.savesOut == 1 })
        clock.advance(11)
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        for _ in 0..<500 { await Task.yield() }
        #expect(await db.current(note.id) == nil)
        await slow.releaseSaves()
        #expect(try await !late.value)
        #expect(try await batch.value != nil)
        #expect(await h.held?.epoch == 2)
        #expect(await h.isPrimary())
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func twoTurnsAtOnceOverAnExpiredLeaseStillHeldLeaveItPrimary() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        // Expired with no heartbeat having found it so: still the record held.
        clock.advance(11)
        await slow.holdNextSaveAnswer()
        let first = Task { try await h.acquire() }
        #expect(await eventually { await slow.savesOut == 1 })
        let second = Task { try await h.acquire() }
        for _ in 0..<500 { await Task.yield() }
        await slow.releaseSaves()
        guard case .primary = try await first.value else { Issue.record("the first turn should be primary"); return }
        guard case .primary(let kept) = try await second.value else { Issue.record("the second turn should be primary"); return }
        #expect(kept.epoch == 2)
        #expect(await h.held?.epoch == 2)
        #expect(await h.isPrimary())
    }

    @Test func aTurnKeepsALeaseWhoseHeartbeatLandedAndWasNeverAnswered() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(2)
        // The record is this device's lease at a version it has not heard of: renewed over.
        let mine = try #require(await db.current(Lease.recordID))
        _ = try await db.save([mine])
        clock.advance(2)
        let outcome = try await h.acquire()
        guard case .primary(let kept) = outcome else { Issue.record("acquire() answered \(outcome)"); return }
        #expect(kept.epoch == 1)
        #expect(await h.isPrimary())
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) != nil)
    }

    @Test func aTurnRetakesItsLapsedLeaseAfterAHeartbeatThatLandedAndWasNeverAnswered() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(2)
        let mine = try #require(await db.current(Lease.recordID))
        _ = try await db.save([mine])
        clock.advance(11)
        let outcome = try await h.acquire()
        guard case .primary(let again) = outcome else { Issue.record("acquire() answered \(outcome)"); return }
        #expect(again.epoch == 2)
        #expect(await h.isPrimary())
    }

    @Test func aLoopOutlivedByAnAbandonLeavesTheNextClaimOneLoop() async throws {
        let ticker = Ticker()
        let h = lease(hub, probe: .allDead, ticker: ticker)
        _ = try await h.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        await h.abandon()
        clock.advance(11)
        _ = try await h.acquire()
        #expect(await eventually { await ticker.sleeping == 2 })
        // The abandoned claim's loop wakes and ends; the handle it leaves is the new loop's.
        await ticker.tick()
        for _ in 0..<500 { await Task.yield() }
        #expect(await ticker.sleeping == 1)
        clock.advance(1)
        _ = try await h.acquire()
        for _ in 0..<500 { await Task.yield() }
        #expect(await ticker.sleeping == 1)
    }

    @Test func callsGoInTheOrderTheyWereMade() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        await slow.holdNextSaveAnswer()
        let renewal = Task { try await h.heartbeat() }
        #expect(await eventually { await slow.savesOut == 1 })
        var batches: [Task<[Record]?, any Error>] = []
        for n in 1...4 {
            batches.append(Task { try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/\(n)"))]) })
            for _ in 0..<200 { await Task.yield() }
        }
        await slow.releaseSaves()
        _ = try await renewal.value
        for batch in batches { #expect(try await batch.value != nil) }
        #expect(await db.writes.filter { $0.type == "Note" }.map(\.id) == (1...4).map { RecordID("note/\($0)") })
    }

    @Test func callsWaitingTheirTurnWhenTheLeaseIsAbandonedHoldAndWriteNothing() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        clock.advance(4)
        await slow.holdNextSaveAnswer()
        let renewal = Task { try await h.heartbeat() }
        #expect(await eventually { await slow.savesOut == 1 })
        let turn = Task { try await h.acquire() }
        for _ in 0..<500 { await Task.yield() }
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        for _ in 0..<500 { await Task.yield() }
        let calls = await slow.calls
        await h.abandon()
        await slow.releaseSaves()
        #expect(try await !renewal.value)
        guard case .contended = try await turn.value else { Issue.record("a turn asked for before the abandon claimed"); return }
        #expect(try await batch.value == nil)
        #expect(await slow.calls == calls)
        #expect(await db.current(note.id) == nil)
        #expect(await h.held == nil)
        #expect(!(await h.isPrimary()))
        // A turn asked for after it claims as any other.
        clock.advance(11)
        guard case .primary = try await h.acquire() else { Issue.record("should claim"); return }
    }

    /// `ifFree` claims what is nobody's or this device's own, and leaves another device's lease as
    /// it is, live or lapsed, though the lease was free when it was last asked after.
    @Test func aClaimOfAFreeLeaseLeavesAnotherDevicesAloneLiveOrLapsed() async throws {
        let mine = lease(hub), other = lease(phone)
        guard case .primary = try await mine.acquire(ifFree: true) else { Issue.record("nobody's is free"); return }
        clock.advance(60)
        guard case .primary = try await mine.acquire(ifFree: true) else { Issue.record("its own, lapsed, is free"); return }
        clock.advance(60)
        #expect(try await mine.isFree())
        _ = try await other.takeOver()
        await other.abandon()
        let before = try #require(await db.current(Lease.recordID))
        guard case .held(let by) = try await mine.acquire(ifFree: true) else { Issue.record("live"); return }
        #expect(by.holder == phone)
        clock.advance(60)
        guard case .vacant(let last) = try await mine.acquire(ifFree: true) else { Issue.record("lapsed"); return }
        #expect(last?.holder == phone)
        #expect(try #require(await db.current(Lease.recordID)).changeTag == before.changeTag, "nothing written")
        guard case .primary = try await mine.acquire() else { Issue.record("control: any other claim takes it"); return }
        await mine.abandon()
    }

    /// A claim asked for after an abandon, under a mark of `abandons` taken before it, is refused
    /// with nothing read or written; one under a mark taken since claims as ever.
    @Test func aClaimUnderAMarkFromBeforeAnAbandonIsRefused() async throws {
        let p = lease(hub)
        _ = try await p.acquire()
        let mark = await p.abandons
        await p.abandon()
        let before = try #require(await db.current(Lease.recordID))
        // Mutant: `since` not read (`let began = generation`).
        #expect(try await p.acquire(since: mark) == .contended)
        #expect(try await p.takeOver(since: mark) == .contended)
        #expect(!(await p.isPrimary()))
        #expect(try #require(await db.current(Lease.recordID)).changeTag == before.changeTag)
        guard case .primary = try await p.takeOver(since: await p.abandons) else { Issue.record("a fresh mark claims"); return }
        await p.abandon()
    }

    @Test func aLeaseAbandonedWhileATurnProbesTheHolderIsNotClaimed() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(1)
        let probe = HeldProbe()
        let p = PrimaryLease(database: db, device: phone, endpoint: "phone.local:1", probe: probe,
                             now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        let turn = Task { try await p.acquire() }
        #expect(await eventually { await probe.asked })
        await p.abandon()
        await probe.answer(false)
        guard case .contended = try await turn.value else { Issue.record("claimed after the abandon"); return }
        #expect(!(await p.isPrimary()))
        let record = try #require(await db.current(Lease.recordID))
        #expect(Lease(record: record)?.holder == hub)
    }

    @Test func aBatchCancelledWhileItWaitsItsTurnIsNotWritten() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        clock.advance(4)
        await slow.holdNextSaveAnswer()
        let renewal = Task { try await h.heartbeat() }
        #expect(await eventually { await slow.savesOut == 1 })
        let note = Record(type: "Note", id: RecordID("note/1"))
        let batch = Task { try await h.heartbeat(saving: [note]) }
        for _ in 0..<500 { await Task.yield() }
        batch.cancel()
        await slow.releaseSaves()
        #expect(try await renewal.value)
        await #expect(throws: CancellationError.self) { try await batch.value }
        #expect(await db.current(note.id) == nil)
        // The gate is handed on: the next call goes through, on the lease still held.
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/2"))]) != nil)
    }

    @Test func aReplyCancelledWhileItWaitsItsTurnIsNotWritten() async throws {
        let slow = LateAnswers(db), log = TurnLog(database: db)
        let w = try await log.writer(for: hub)
        let h = lease(hub, on: slow)
        _ = try await h.acquire()
        let person = try #require(try await w.append(.person, "hi", parents: [], at: tA, renewing: h))
        clock.advance(4)
        await slow.holdNextSaveAnswer()
        let renewal = Task { try await h.heartbeat() }
        #expect(await eventually { await slow.savesOut == 1 })
        let reply = Task { try await w.append(.assistant, "reply", parents: [person.ref], at: tA + 1, renewing: h) }
        for _ in 0..<500 { await Task.yield() }
        reply.cancel()
        for _ in 0..<500 { await Task.yield() }
        await slow.releaseSaves()
        _ = try await renewal.value
        await #expect(throws: CancellationError.self) { try await reply.value }
        #expect(try await log.read().ordered.map(\.text) == ["hi"])
    }

    @Test func aHeartbeatAfterOneThatLandedUnansweredKeepsTheLease() async throws {
        let link = LossyLinkDatabase(inner: db)
        let h = lease(hub, on: link)
        _ = try await h.acquire()
        clock.advance(2)
        link.commitButDropNextSaveAck()
        await #expect(throws: RecordDatabaseError.self) { try await h.heartbeat() }
        clock.advance(1)
        #expect(try await h.heartbeat())
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func aTurnAfterAFreshClaimThatLandedUnansweredIsPrimary() async throws {
        let link = LossyLinkDatabase(inner: db)
        let h = lease(hub, on: link)
        _ = try await h.acquire()
        clock.advance(11)
        link.commitButDropNextSaveAck()
        _ = try? await h.acquire()
        #expect(Lease(record: try #require(await db.current(Lease.recordID)))?.epoch == 2)
        clock.advance(1)
        // Epoch 2 is a claim it sent and never heard of: not held, and claimed over.
        let retry = try await h.acquire()
        guard case .primary(let kept) = retry else { Issue.record("the retry answered \(retry)"); return }
        #expect(kept.epoch == 3)
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    /// A phone in front takes its lapsed lease back, and the answer is lost. Mutant: the epoch held
    /// alone taken as its own, so it gives the mind up to its own claim. Another device's is left.
    @Test func aTakeBackThatLandedUnansweredIsTakenBackAgainAndAnothersIsNot() async throws {
        let link = LossyLinkDatabase(inner: db)
        let p = lease(phone, on: link)
        _ = try await p.acquire()
        let mark = await p.abandons
        clock.advance(11)
        link.commitButDropNextSaveAck()
        await #expect(throws: RecordDatabaseError.self) { try await p.resume(since: mark) }
        #expect(Lease(record: try #require(await db.current(Lease.recordID)))?.epoch == 2, "control: the claim never landed")
        #expect(try await p.resume(since: mark))
        #expect(await p.isPrimary())
        #expect(await p.held?.epoch == 3)

        clock.advance(11)
        let h = lease(hub, on: db)
        guard case .primary = try await h.acquire() else { Issue.record("claim"); return }
        #expect(try await !p.resume(since: mark))
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func aBatchAfterItsFreshClaimLandedUnansweredYieldsToNobodyAndTheNextTurnClaims() async throws {
        let link = LossyLinkDatabase(inner: db)
        let h = lease(hub, on: link)
        _ = try await h.acquire()
        clock.advance(11)
        link.commitButDropNextSaveAck()
        let note = Record(type: "Note", id: RecordID("note/1"))
        await #expect(throws: RecordDatabaseError.self) { try await h.heartbeat(saving: [note]) }
        // The record is this device's own claim at epoch 2, which it never heard landed.
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/2"))]) == nil)
        guard case .primary = try await h.acquire() else { Issue.record("yielded to its own claim"); return }
        #expect(await h.isPrimary())
    }

    @Test func aDroppedInstanceThatLosesToItsSuccessorsClaimStopsRenewing() async throws {
        // Two instances of one phone at one endpoint: the harness dropped the first without
        // abandoning it, and its loop is still running when the second claims.
        let ticker = Ticker()
        let old = PrimaryLease(database: db, device: phone, endpoint: nil, probe: StubProbe.allDead,
                               now: clock.read, monotonic: clock.uptime, sleep: ticker.sleep)
        let new = PrimaryLease(database: db, device: phone, endpoint: nil, probe: StubProbe.allDead,
                               now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        _ = try await old.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        clock.advance(3)
        #expect(try await old.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) != nil)
        clock.advance(1.9)
        guard case .primary(let claim) = try await new.acquire() else { Issue.record("the successor should claim"); return }
        #expect(claim.epoch == 2)
        clock.advance(0.1)
        await ticker.tick()
        #expect(await eventually { await old.held == nil })
        #expect(!(await old.isPrimary()))
        for _ in 0..<500 { await Task.yield() }
        #expect(await ticker.sleeping == 0)
        #expect(await new.isPrimary())
        #expect(await new.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func claimsWaitingTheirTurnWhenTheLeaseIsAbandonedWriteNothing() async throws {
        let reads = ReadGate(db)
        let h = lease(hub, on: reads)
        await reads.hold()
        let turn = Task { try await h.acquire() }
        #expect(await eventually { await reads.waiting })
        let first = Task { try await h.claimIfNone() }
        let taking = Task { try await h.takeOver() }
        for _ in 0..<500 { await Task.yield() }
        await h.abandon()
        await reads.release()
        guard case .contended = try await turn.value else { Issue.record("claimed after the abandon"); return }
        #expect(try await !first.value)
        guard case .contended = try await taking.value else { Issue.record("took over after the abandon"); return }
        #expect(await db.current(Lease.recordID) == nil)
    }

    @Test func aBatchAfterARenewalAndAClaimBothLandedUnansweredYieldsToNobodyAndTheNextTurnSavesIt() async throws {
        let link = LossyLinkDatabase(inner: db)
        let h = lease(hub, on: link)
        _ = try await h.takeOver()
        clock.advance(5)
        link.commitButDropNextSaveAck()
        _ = try? await h.heartbeat()
        clock.advance(1)
        link.commitButDropNextSaveAck()
        _ = try? await h.takeOver()
        #expect(Lease(record: try #require(await db.current(Lease.recordID)))?.epoch == 2)
        clock.advance(1)
        // Epoch 2 is this instance's own claim, and nothing in the record says so: the batch
        // is refused with nothing held, and nothing yielded to.
        let note = Record(type: "Note", id: RecordID("note/1"))
        #expect(try await h.heartbeat(saving: [note]) == nil)
        #expect(await db.current(note.id) == nil)
        #expect(!(await h.isPrimary()))
        let turn = try await h.acquire()
        guard case .primary(let claimed) = turn else { Issue.record("yielded to its own claim: \(turn)"); return }
        #expect(claimed.epoch == 3)
        #expect(try await h.heartbeat(saving: [note])?.map(\.id) == [note.id])
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    /// An instance holding epoch 1 whose renewal landed unanswered and whose claim of epoch 2
    /// never reached the store, and a second instance of the same device, with the same
    /// endpoint, that claimed epoch 2 since: the record the first now finds is one it sent and
    /// did not write.
    private func anInstanceAndTheSuccessorThatClaimedTheEpochItSent(
        probe: (PrimaryLease) -> any LeaseProbe = { _ in StubProbe.allDead }
    ) async throws -> (old: PrimaryLease, new: PrimaryLease, link: LossyLinkDatabase) {
        let link = LossyLinkDatabase(inner: db)
        let new = PrimaryLease(database: db, device: phone, endpoint: nil, probe: StubProbe.allDead,
                               now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        let old = PrimaryLease(database: link, device: phone, endpoint: nil, probe: probe(new),
                               now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        _ = try await old.takeOver()
        clock.advance(5)
        link.commitButDropNextSaveAck()
        _ = try? await old.heartbeat()
        clock.advance(1)
        link.dropNextSaveUnsent()
        await #expect(throws: RecordDatabaseError.self) { try await old.takeOver() }
        #expect(Lease(record: try #require(await db.current(Lease.recordID)))?.epoch == 1)
        guard case .primary(let claim) = try await new.takeOver() else { throw Unclaimed() }
        #expect(claim.epoch == 2)
        clock.advance(1)
        #expect(await old.isPrimary(), "by its own clocks the first instance still holds epoch 1")
        return (old, new, link)
    }
    private struct Unclaimed: Error {}

    /// The successor is the one primary, and stays so through each instance's next heartbeat.
    private func expectTheSuccessorAlone(_ old: PrimaryLease, _ new: PrimaryLease) async throws {
        #expect(!(await old.isPrimary()))
        #expect(await old.held == nil)
        #expect(await new.isPrimary())
        #expect(await new.held?.epoch == 2)
        #expect(await new.held == Lease(record: try #require(await db.current(Lease.recordID))))
        clock.advance(1)
        #expect(try await new.heartbeat())
        #expect(try await !old.heartbeat())
        #expect(await new.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func aBatchDoesNotTakeASuccessorsClaimAtAnEpochItSentAndNeverLandedAsItsOwn() async throws {
        let (old, new, _) = try await anInstanceAndTheSuccessorThatClaimedTheEpochItSent()
        let note = Record(type: "Note", id: RecordID("note/1"))
        #expect(try await old.heartbeat(saving: [note]) == nil)
        #expect(await db.current(note.id) == nil)
        try await expectTheSuccessorAlone(old, new)
    }

    @Test func aHeartbeatDoesNotTakeASuccessorsClaimAtAnEpochItSentAndNeverLandedAsItsOwn() async throws {
        let (old, new, _) = try await anInstanceAndTheSuccessorThatClaimedTheEpochItSent()
        #expect(try await !old.heartbeat())
        try await expectTheSuccessorAlone(old, new)
    }

    @Test func aBatchRefusedByAClaimThatMayBeItsOwnYieldsToNobodyAndTheNextTurnClaimsOverIt() async throws {
        let (old, new, _) = try await anInstanceAndTheSuccessorThatClaimedTheEpochItSent()
        #expect(try await old.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) == nil)
        // Nobody answers a probe for epoch 2, and the first instance has not yielded to it: its
        // turn claims over it, as any instance's would, and the successor learns at its heartbeat.
        let turn = try await old.acquire()
        guard case .primary(let claimed) = turn else { Issue.record("the turn answered \(turn)"); return }
        #expect(claimed.epoch == 3)
        #expect(try await !new.heartbeat())
        #expect(!(await new.isPrimary()))
        #expect(await old.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    /// An instance holding epoch 1 that sent a claim of epoch 2 which never landed, and
    /// `other`, which claimed epoch 2 since.
    private func yieldsTo(_ other: PrimaryLease, sending: Bool = true) async throws {
        let link = LossyLinkDatabase(inner: db)
        let old = PrimaryLease(database: link, device: phone, endpoint: "phone:1", probe: StubProbe.allDead,
                               now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        _ = try await old.takeOver()
        clock.advance(5)
        link.commitButDropNextSaveAck()
        _ = try? await old.heartbeat()
        clock.advance(1)
        if sending {
            link.dropNextSaveUnsent()
            await #expect(throws: RecordDatabaseError.self) { try await old.takeOver() }
        }
        guard case .primary(let claim) = try await other.takeOver() else { throw Unclaimed() }
        #expect(claim.epoch == 2)
        clock.advance(1)
        #expect(try await old.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) == nil)
        #expect(!(await old.isPrimary()))
        // Yielded to: not claimed over while that lease is fresh, whatever the probe says.
        let turn = try await old.acquire()
        guard case .unreachable(let by) = turn else { Issue.record("the turn answered \(turn)"); return }
        #expect(by.epoch == 2)
        #expect(await other.isPrimary())
    }

    @Test func aClaimByAnotherDeviceAtAnEpochThisInstanceSentIsYieldedTo() async throws {
        try await yieldsTo(PrimaryLease(database: db, device: watch, endpoint: "phone:1", probe: StubProbe.allDead,
                                        now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep))
    }

    @Test func aClaimFromAnotherEndpointAtAnEpochThisInstanceSentIsYieldedTo() async throws {
        try await yieldsTo(PrimaryLease(database: db, device: phone, endpoint: "phone:2", probe: StubProbe.allDead,
                                        now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep))
    }

    @Test func aClaimOfThisDevicesAtAnEpochThisInstanceNeverSentIsYieldedTo() async throws {
        try await yieldsTo(PrimaryLease(database: db, device: phone, endpoint: "phone:1", probe: StubProbe.allDead,
                                        now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep), sending: false)
    }

    @Test func aLoneDeviceWhoseClaimOverItsOwnUnansweredClaimLandsLateIsNotLockedOut() async throws {
        let link = LossyLinkDatabase(inner: db)
        let p = lease(phone, on: link)
        _ = try await p.acquire()
        clock.advance(11)
        // A fresh claim at epoch 2 lands unanswered.
        link.commitButDropNextSaveAck()
        _ = try? await p.acquire()
        clock.advance(1)
        // The next turn disowns epoch 2 and claims epoch 3, which runs out and is still on its way.
        link.landNextSaveLate()
        await #expect(throws: RecordDatabaseError.self) { try await p.acquire() }
        #expect(!(await p.isPrimary()))
        clock.advance(1)
        // It lands between this turn's read and its write: a record this instance holds nothing by.
        let turn = try await p.acquire()
        guard case .primary(let claimed) = turn else { Issue.record("locked out of its own lease: \(turn)"); return }
        #expect(claimed.epoch == 4)
        #expect(await p.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func aTakeOverOverAClaimThatMayBeItsOwnHoldsNothingWhileItsClaimIsOut() async throws {
        let (old, _, link) = try await anInstanceAndTheSuccessorThatClaimedTheEpochItSent()
        link.dropNextSaveUnsent()
        await #expect(throws: RecordDatabaseError.self) { try await old.takeOver() }
        #expect(!(await old.isPrimary()))
        #expect(await old.held == nil)
    }

    @Test func aTurnDefersToASuccessorsClaimAtAnEpochItSentAndNeverLanded() async throws {
        let (old, new, _) = try await anInstanceAndTheSuccessorThatClaimedTheEpochItSent { AsksTheHolder(holder: $0) }
        guard case .held(let by) = try await old.acquire() else { Issue.record("took the successor's claim as its own"); return }
        #expect(by.epoch == 2)
        try await expectTheSuccessorAlone(old, new)
    }

    @Test func aFirstClaimAnsweredAfterTheLeaseWasAbandonedIsFalse() async throws {
        let slow = LateAnswers(db)
        let h = lease(hub, on: slow)
        await slow.holdNextSaveAnswer()
        let first = Task { try await h.claimIfNone() }
        #expect(await eventually { await slow.savesOut == 1 })
        await h.abandon()
        await slow.releaseSaves()
        #expect(try await !first.value)
    }

    @Test func aTurnWhoseProbeIsConfirmedAfterTheLeaseWasAbandonedIsContended() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(1)
        let probe = HeldProbe()
        let p = PrimaryLease(database: db, device: phone, endpoint: "phone.local:1", probe: probe,
                             now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        let turn = Task { try await p.acquire() }
        #expect(await eventually { await probe.asked })
        await p.abandon()
        await probe.answer(true)
        guard case .contended = try await turn.value else { Issue.record("answered as if not abandoned"); return }
    }

    @Test func theLeaseAsksItsDatabaseBoundedByItsPatience() async throws {
        let asked = AsksWithin(db)
        let h = PrimaryLease(database: asked, device: hub, endpoint: nil, probe: StubProbe.allDead,
                             timing: LeaseTiming(duration: 10, heartbeat: 5), now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        #expect(asked.bounds == [4])
        _ = try await h.acquire()
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) != nil)
        #expect(asked.unbounded == 0, "a read or write of the lease went round the bound")
    }

    /// The bound the lease asks for fires by itself: a renewal held unanswered is given up at
    /// `LeaseTiming.patience`, the request still out, and the next one goes through.
    @Test func aRenewalHeldUnansweredIsGivenUpAtThePatience() async throws {
        let held = HoldingDatabase(db)
        let timing = LeaseTiming(duration: 3, heartbeat: 1)
        let h = PrimaryLease(database: held, device: hub, endpoint: nil, probe: StubProbe.allDead,
                             timing: timing, now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        #expect(held.bounds == [timing.patience])
        _ = try await h.acquire()
        held.holdNextSave()
        // A lease that did not bound the request would wait on it for ever; this lets it go late,
        // so that lease fails on the time it took rather than hangs.
        let late = Task { try await Task.sleep(for: .seconds(timing.patience * 3)); held.release() }
        defer { late.cancel() }
        let began = ContinuousClock.now
        await #expect(throws: RecordDatabaseError.self) { try await h.takeOver() }
        let took = ContinuousClock.now - began
        #expect(took >= .seconds(timing.patience), "given up before its bound: \(took)")
        #expect(took < .seconds(timing.patience * 3), "not given up at its bound: \(took)")
        #expect(held.holding, "the request is still out: only the lease gave it up")
        held.release()
        guard case .primary = try await h.takeOver() else { Issue.record("the renewal after the one given up did not go through"); return }
    }

    /// A wrapper between the lease and that store passes the bound on (`ForwardingDatabase`): the
    /// held renewal is still given up at the patience, and the lease's reads went through the
    /// wrapper's own hook rather than round it.
    @Test func aRenewalHeldUnderAWrapperIsGivenUpAtThePatience() async throws {
        let held = HoldingDatabase(db)
        let counting = CountingFetchDatabase(inner: held)
        let timing = LeaseTiming(duration: 3, heartbeat: 1)
        let h = PrimaryLease(database: counting, device: hub, endpoint: nil, probe: StubProbe.allDead,
                             timing: timing, now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        #expect(held.bounds == [timing.patience], "the wrapper did not pass the bound on")
        _ = try await h.acquire()
        #expect(counting.fetches > 0, "the lease's reads went round the wrapper")
        held.holdNextSave()
        let late = Task { try await Task.sleep(for: .seconds(timing.patience * 3)); held.release() }
        defer { late.cancel() }
        let began = ContinuousClock.now
        await #expect(throws: RecordDatabaseError.self) { try await h.takeOver() }
        let took = ContinuousClock.now - began
        #expect(took >= .seconds(timing.patience), "given up before its bound: \(took)")
        #expect(took < .seconds(timing.patience * 3), "not given up at its bound: \(took)")
        #expect(held.holding, "the request is still out: only the lease gave it up")
        held.release()
    }

    @Test func aRequestThatStallsAndIsGivenUpDoesNotCostAHealthyHolderTheLease() async throws {
        let stalls = Stalls(db), ticker = Ticker()
        let h = lease(hub, on: stalls, ticker: ticker)
        _ = try await h.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        clock.advance(4)
        // The hub's timer renews at 4 s and the request stalls before the store hears of it.
        await stalls.stallNextSave()
        let timer = Task { try await h.takeOver() }
        #expect(await eventually { await stalls.stalled })
        // The loop's heartbeat at 5 s waits behind it.
        clock.advance(1)
        await ticker.tick()
        for _ in 0..<500 { await Task.yield() }
        // At 8 s the request runs out of its four seconds and the heartbeat goes through.
        clock.advance(3)
        await stalls.giveUp()
        await #expect(throws: RecordDatabaseError.self) { try await timer.value }
        #expect(await eventually { await ticker.sleeping == 1 })
        #expect(await h.held?.expiresAt == clock.now + 10)
        clock.advance(4)
        #expect(await h.isPrimary())
        let p = PrimaryLease(database: db, device: phone, endpoint: nil, probe: AsksTheHolder(holder: h),
                             now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        guard case .held = try await p.acquire() else { Issue.record("a phone took the lease from a live hub"); return }
    }

    @Test func aRequestThatLandedAndIsGivenUpDoesNotCostAHealthyHolderTheLease() async throws {
        let stalls = Stalls(db), ticker = Ticker()
        let h = lease(hub, on: stalls, ticker: ticker)
        _ = try await h.acquire()
        #expect(await eventually { await ticker.sleeping == 1 })
        clock.advance(4)
        // The hub's timer renews at 4 s; the store applies it and the answer never comes.
        await stalls.stallNextSave(landing: true)
        let timer = Task { try await h.takeOver() }
        #expect(await eventually { await stalls.stalled })
        clock.advance(1)
        await ticker.tick()
        for _ in 0..<500 { await Task.yield() }
        // At 8 s the request is given up. The heartbeat behind it finds the version that
        // landed, and renews over it rather than leave the deadline where it was.
        clock.advance(3)
        await stalls.giveUp()
        await #expect(throws: RecordDatabaseError.self) { try await timer.value }
        #expect(await eventually { await ticker.sleeping == 1 })
        #expect(await h.held?.expiresAt == clock.now + 10)
        clock.advance(4)
        #expect(await h.isPrimary())
        let p = PrimaryLease(database: db, device: phone, endpoint: nil, probe: AsksTheHolder(holder: h),
                             now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
        guard case .held = try await p.acquire() else { Issue.record("a phone took the lease from a live hub"); return }
    }

    @Test func aTurnWhoseEarlierClaimLandsUnderItsOwnClaimsOverIt() async throws {
        let link = LandsLate(inner: db)
        let p = lease(phone, on: link)
        _ = try await p.acquire()
        clock.advance(11)
        link.landNextSaveLate()
        await #expect(throws: RecordDatabaseError.self) { try await p.acquire() }
        clock.advance(1)
        // The claim at epoch 2 reaches the store between this turn's read and its write.
        let retry = try await p.acquire()
        guard case .primary(let kept) = retry else { Issue.record("the retry answered \(retry)"); return }
        #expect(kept.epoch == 3)
        #expect(await p.isPrimary())
        #expect(await p.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    @Test func aHeartbeatAfterARenewalAndAClaimBothLandedUnansweredYieldsToNobodyAndTheNextTakeOverClaims() async throws {
        let link = LossyLinkDatabase(inner: db)
        let h = lease(hub, on: link)
        _ = try await h.takeOver()
        clock.advance(5)
        link.commitButDropNextSaveAck()
        _ = try? await h.heartbeat()
        clock.advance(1)
        // The record is at a version the hub has not heard of, so its timer claims epoch 2.
        link.commitButDropNextSaveAck()
        _ = try? await h.takeOver()
        #expect(Lease(record: try #require(await db.current(Lease.recordID)))?.epoch == 2)
        clock.advance(1)
        #expect(try await !h.heartbeat())
        #expect(!(await h.isPrimary()))
        let timer = try await h.takeOver()
        guard case .primary(let claimed) = timer else { Issue.record("yielded to its own claim: \(timer)"); return }
        #expect(claimed.epoch == 3)
        #expect(await h.held == Lease(record: try #require(await db.current(Lease.recordID))))
    }

    /// Calls made in any order, their answers arriving in any order, on one device with nobody
    /// else writing: once everything is answered the lease held is the record as the store has
    /// it. An answer taken over a later write of this device's would leave an older one held.
    @Test func whateverOrderCallsAndAnswersComeInTheLeaseHeldIsTheRecordsOwn() async throws {
        for seed in 1...300 {
            let db = InMemoryRecordDatabase(), clock = ManualClock()
            let h = PrimaryLease(database: Jitter(db, seed: UInt64(seed), clock: clock), device: hub, endpoint: "hub.local:1",
                                 probe: StubProbe.allDead, now: clock.read, monotonic: clock.uptime, sleep: Ticker().sleep)
            var random = LCG(UInt64(seed))
            await withTaskGroup(of: Void.self) { group in
                for step in 0..<14 {
                    switch random.int(7) {
                    case 0, 1: group.addTask { _ = try? await h.acquire() }
                    case 2: group.addTask { _ = try? await h.heartbeat() }
                    case 3, 4: group.addTask { _ = try? await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/\(step)"))]) }
                    case 5: group.addTask { _ = try? await h.takeOver() }
                    default: clock.advance(TimeInterval(random.int(12)))
                    }
                    for _ in 0..<random.int(6) { await Task.yield() }
                }
            }
            guard let held = await h.held else { continue }
            let record = await db.current(Lease.recordID)
            #expect(record.flatMap(Lease.init(record:)) == held, "seed \(seed)")
        }
    }

    @Test func aBatchIsRefusedWhenTheRecordIsThisDevicesAtAnotherEpoch() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        // The phone held the lease in between, and a second instance of the hub holds it now:
        // the record names this device, at an epoch this instance never held.
        _ = try await lease(phone, probe: .allDead).acquire()
        clock.advance(11)
        let second = lease(hub, probe: .allDead)
        guard case .primary(let theirs) = try await second.acquire() else { Issue.record("second should claim"); return }
        #expect(theirs.epoch == 3)
        let note = Record(type: "Note", id: RecordID("note/1"))
        #expect(try await h.heartbeat(saving: [note]) == nil)
        #expect(await db.current(note.id) == nil)
        #expect(await second.isPrimary())
    }

    @Test func aBatchGoesAgainWhenALateHeartbeatOfItsOwnLandsBetweenItsReadAndItsSave() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        let note = Record(type: "Note", id: RecordID("note/1"))
        let db = db
        await db.setBeforeSave { records in
            guard records.contains(where: { $0.id == note.id }) else { return }
            await db.setBeforeSave(nil)
            // The heartbeat sent before the lapse reaches the server now: same lease, new version.
            if let mine = await db.current(Lease.recordID) { _ = try? await db.save([mine]) }
        }
        #expect(try await h.heartbeat(saving: [note]) != nil)
        #expect(await db.current(note.id) != nil)
        #expect(await h.held?.epoch == 2)
        #expect(await h.isPrimary())
    }

    @Test func aFreshClaimSlowerThanTheLeaseIsNotPrimaryWhenItLands() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        let clock = clock, db = db
        // The save takes longer than the lease is good for, and the wall clock is then set back:
        // the deadline was fixed before the save, on the clock that only goes forward.
        await db.setBeforeSave { _ in
            await db.setBeforeSave(nil)
            clock.advance(11)
            clock.wallStep(-11)
        }
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) != nil)
        #expect(!(await h.isPrimary()))
    }

    @Test func anAbandonedLeaseIsNotClaimedAfreshByABatch() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(11)
        #expect(try await !h.heartbeat())
        await h.abandon()
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) == nil)
        #expect(await db.current(RecordID("note/1")) == nil)
    }

    @Test func aLeaseLapsedOnTheMonotonicClockAloneIsClaimedAfreshByABatch() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        // The wall clock stepped back across the lapse: the record reads as unexpired, and the
        // holder is not primary all the same.
        clock.advance(11)
        clock.wallStep(-11)
        #expect(!(await h.isPrimary()))
        #expect(try await h.heartbeat(saving: [Record(type: "Note", id: RecordID("note/1"))]) != nil)
        #expect(await h.held?.epoch == 2)
        #expect(await h.isPrimary())
    }

    @Test func displacedHolderDefersToALiveOrUnreachableTakerAndRetakesFromADeadOne() async throws {
        let h = lease(hub, probe: .allDead)
        _ = try await h.acquire()
        clock.advance(1)
        _ = try await lease(phone, probe: .allDead).acquire()

        // The phone took it while the hub was alive; the hub cannot reach
        // the phone but the phone is heartbeating, so the hub yields.
        guard case .unreachable(let taker) = try await h.acquire() else { Issue.record("expected .unreachable"); return }
        #expect(taker.holder == phone && taker.epoch == 2)
        #expect(!(await h.isPrimary()))
        clock.advance(3)
        guard case .unreachable = try await h.acquire() else { Issue.record("expected .unreachable"); return }

        // The phone stops heartbeating: its lease lapses and the hub claims.
        clock.advance(7)
        guard case .primary(let mine) = try await h.acquire() else { Issue.record("expected .primary"); return }
        #expect(mine.epoch == 3)
    }

    @Test func twoColdInstancesOfOneDeviceCreatingTogetherYieldOnePrimary() async throws {
        let none = SetProbe([])
        let a = PrimaryLease(database: db, device: phone, endpoint: "phone:1", probe: none, now: clock.read, sleep: Ticker().sleep)
        let b = PrimaryLease(database: db, device: phone, endpoint: "phone:1", probe: none, now: clock.read, sleep: Ticker().sleep)
        let barrier = Barrier(parties: 2)
        await db.setBeforeSave { _ in await barrier.arrive() }
        async let oa = a.acquire()
        async let ob = b.acquire()
        let outcomes = try await [oa, ob]
        await db.setBeforeSave(nil)
        let primaries = outcomes.filter { if case .primary = $0 { true } else { false } }
        let unreachable = outcomes.filter { if case .unreachable = $0 { true } else { false } }
        #expect(primaries.count == 1)
        #expect(unreachable.count == 1)
        var both = 0.0
        for _ in 0..<10 {
            clock.advance(4)
            _ = try? await a.heartbeat(); _ = try? await b.heartbeat()
            if await a.isPrimary(), await b.isPrimary() { both += 4 }
        }
        #expect(both == 0)
        let aPrimary = await a.isPrimary(), bPrimary = await b.isPrimary()
        #expect(aPrimary != bPrimary)
    }

    @Test func twoInstancesOfOneDeviceAreNotBothPrimary() async throws {
        let a = PrimaryLease(database: db, device: phone, endpoint: "a:1", probe: StubProbe.allDead, now: clock.read, sleep: Ticker().sleep)
        let b = PrimaryLease(database: db, device: phone, endpoint: "b:1", probe: StubProbe.allDead, now: clock.read, sleep: Ticker().sleep)
        _ = try await a.acquire()
        clock.advance(1)
        guard case .primary(let taken) = try await b.acquire() else { Issue.record("expected b to claim"); return }
        #expect(taken.epoch == 2)
        guard case .unreachable = try await a.acquire() else { Issue.record("expected a to yield"); return }
        #expect(!(await a.isPrimary()))
        #expect(await b.isPrimary())
    }

    @Test func restartedHolderReclaimsWhenItsOldEndpointDeniesTheLease() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(2)
        // A fresh instance on the same device: its probe server holds nothing, so it answers no.
        let again = lease(hub, probe: .allDead)
        guard case .primary(let l) = try await again.acquire() else { Issue.record("expected .primary"); return }
        #expect(l.epoch == 2)
    }

    @Test func unparseableLeaseRecordIsClaimedOver() async throws {
        _ = try await db.save(Record(type: Lease.recordType, id: Lease.recordID, fields: ["holder": .string("hub"), "epoch": .int(7)]))
        let p = lease(phone)
        guard case .primary(let l) = try await p.acquire() else { Issue.record("expected .primary"); return }
        #expect(l.epoch == 8)
    }

    @Test func lossySaveEchoDoesNotTrap() async throws {
        let lossy = LossySaveDatabase(inner: db)
        let p = PrimaryLease(database: lossy, device: phone, endpoint: nil, probe: StubProbe.allDead, now: clock.read, sleep: Ticker().sleep)
        guard case .primary = try await p.acquire() else { Issue.record("expected .primary"); return }
        #expect(await p.isPrimary())
        #expect(try await p.heartbeat())
    }

    @Test func theHubTakesOverALiveHolderWhoThenYields() async throws {
        let p = lease(phone, probe: .allAlive)
        _ = try await p.acquire()
        clock.advance(2)
        let h = lease(hub, probe: .allAlive)
        guard case .primary(let taken) = try await h.takeOver() else { Issue.record("expected .primary"); return }
        #expect(taken.epoch == 2)
        #expect(await h.isPrimary())
        // The phone learns at its heartbeat, and its next turn defers to the hub.
        #expect(try await !p.heartbeat())
        #expect(!(await p.isPrimary()))
        guard case .held(let by) = try await p.acquire() else { Issue.record("expected .held"); return }
        #expect(by.holder == hub && by.epoch == 2)
        // The hub's next take-over is a renewal, not a new claim.
        clock.advance(5)
        guard case .primary(let again) = try await h.takeOver() else { Issue.record("expected .primary"); return }
        #expect(again.epoch == 2 && again.expiresAt == clock.now + 10)
    }

    @Test func takeOverCreatesWhenNobodyHolds() async throws {
        let h = lease(hub)
        guard case .primary(let l) = try await h.takeOver() else { Issue.record("expected .primary"); return }
        #expect(l.epoch == 1)
        #expect(await h.isPrimary())
    }

    @Test func twoClaimantsRacingForADeadHolderProduceOnePrimary() async throws {
        _ = try await lease(hub).acquire()
        clock.advance(2)

        // Both claimants fetch the same version, then save together.
        let barrier = Barrier(parties: 2)
        await db.setBeforeSave { _ in await barrier.arrive() }
        let hubIsDead = StubProbe { $0.holder != hub }
        let phoneLease = lease(phone, probe: hubIsDead)
        let watchLease = lease(watch, probe: hubIsDead)

        async let a = phoneLease.acquire()
        async let b = watchLease.acquire()
        let outcomes = try await [a, b]

        let primaries = outcomes.compactMap { if case .primary(let l) = $0 { l } else { nil } }
        let deferred = outcomes.compactMap { if case .held(let l) = $0 { l } else { nil } }
        #expect(primaries.count == 1)
        #expect(deferred.count == 1)
        #expect(deferred.first == primaries.first)
        #expect(primaries.first?.epoch == 2)

        let asked = await hubIsDead.asked
        #expect(asked.filter { $0 == hub }.count == 2)
        #expect(asked.contains(primaries.first!.holder))

        let phonePrimary = await phoneLease.isPrimary()
        let watchPrimary = await watchLease.isPrimary()
        #expect(phonePrimary != watchPrimary)
    }

    @Test func losingTheClaimToAHeartbeatingHolderYieldsToIt() async throws {
        let mover = lease(hub)
        _ = try await mover.acquire()
        // Every time the phone tries to write, the hub has just heartbeated.
        await db.setBeforeSave { records in
            if records.first?.string("holder") == phone.rawValue {
                _ = try? await mover.heartbeat()
            }
        }
        let p = lease(phone, probe: .allDead)
        guard case .unreachable(let by) = try await p.acquire() else { Issue.record("expected .unreachable"); return }
        #expect(by.holder == hub)
        #expect(!(await p.isPrimary()))
        #expect(await mover.isPrimary())
    }
}

/// Refuses one save when told to, as iCloud does for a moment.
private actor RefusesSaves: ForwardingDatabase {
    let base: any RecordDatabase
    private var refusing = false
    private(set) var refused = 0
    init(base: any RecordDatabase) { self.base = base }
    func refuseNext() { refusing = true }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if refusing {
            refusing = false
            refused += 1
            throw RecordDatabaseError.unavailable(underlying: CancellationError())
        }
        return try await base.save(records)
    }
}

/// The heartbeat loop's sleep: each wait it is allowed moves the clock by what was asked for.
private actor Waits {
    private let clock: ManualClock
    private(set) var asked: [TimeInterval] = []
    private var allowed = 0
    private var parked: CheckedContinuation<Void, Never>?
    init(_ clock: ManualClock) { self.clock = clock }

    nonisolated var sleep: @Sendable (TimeInterval) async throws -> Void { { [self] in await self.wait($0) } }

    private func wait(_ seconds: TimeInterval) async {
        asked.append(seconds)
        if allowed == 0 { await withCheckedContinuation { parked = $0 } }
        allowed -= 1
        clock.advance(seconds)
    }

    func allow(_ waits: Int) {
        allowed += waits
        parked?.resume()
        parked = nil
    }
}
