import Foundation
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// The probe the hub runs with, as far as a phone is concerned: a lease that names no endpoint
/// is never confirmed (`SocketLeaseProbe` has nowhere to ask), so `acquire()` claims over a
/// phone's fresh lease, and a hold that let a pass run would show it.
struct EndpointOnly: LeaseProbe {
    func confirms(_ lease: Lease) async -> Bool { lease.endpoint != nil }
}

extension HubRig {
    func waking(bound: Duration, check: Duration = .milliseconds(100)) -> HubMind {
        let configuration = self.configuration
        return HubMind(database: db, device: hubID, endpoint: "127.0.0.1:1", probe: EndpointOnly(),
                       brain: brain, login: { await MindLogin.check(configuration) },
                       model: { .sonnet }, timing: fast, poll: .milliseconds(100),
                       holdBound: bound, holdCheck: check)
    }

    /// The waking hub with its lease and its hold-off judged on `clock`, the phone's clock too
    /// (`phoneHoldingLease(on:)`): the phone's lease lapses, and the hold's bound passes, only
    /// when the test moves it, however the host stalls.
    func waking(bound: Duration, on clock: StillClock, over database: (any RecordDatabase)? = nil) -> HubMind {
        let configuration = self.configuration
        return HubMind(database: database ?? db, device: hubID, endpoint: "127.0.0.1:1", probe: EndpointOnly(),
                       brain: brain, login: { await MindLogin.check(configuration) },
                       model: { .sonnet }, timing: fast, poll: .milliseconds(100),
                       holdBound: bound, holdCheck: .milliseconds(100), now: clock.now, monotonic: clock.monotonic)
    }

    /// The phone's reply to `person`, written as the phone's runner writes it: in one batch with
    /// its lease's heartbeat.
    func phoneReplies(to person: Turn, under lease: PrimaryLease) async throws -> Turn? {
        let log = TurnLog(database: db)
        let writer = try await log.writer(for: phoneID)
        return try await writer.append(.assistant, "the phone's answer", parents: [person.ref],
                                       nonce: TurnRunner.replyNonce(for: [person.ref]), renewing: lease)
    }
}

/// Stands in for a lease's heartbeat sleep: the loop parks here, and each `tick()` lets one
/// parked heartbeat through.
actor Beats {
    private var sleepers: [CheckedContinuation<Void, Never>] = []

    nonisolated var sleep: @Sendable (TimeInterval) async throws -> Void {
        { [self] _ in await self.park() }
    }

    private func park() async { await withCheckedContinuation { sleepers.append($0) } }

    func tick() {
        guard !sleepers.isEmpty else { return }
        sleepers.removeFirst().resume()
    }

    var sleeping: Int { sleepers.count }
}

/// A Mac that wakes, or is switched on, while a phone holds a fresh lease and is answering the
/// person's turn: the takeover waits for the phone's reply, its lapse, or the bound.
@Suite(.serialized) struct HubWakeTests {
    @Test func aWakeOverAPhoneMidAnswerRunsNoSecondAnswer() async throws {
        let h = try HubRig()
        let clock = StillClock()
        let phone = try await h.phoneHoldingLease(on: clock)
        let person = try await h.phoneSays("hello")
        let hub = h.waking(bound: .seconds(60), on: clock)
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .deferring })
        // Past several lease durations of the phone renewing: the hub claims nothing and asks nothing.
        // The clock moves a second at a time, each after a renewal at the time it stands at, so
        // the phone's lease is never lapsed by a host that stalled its heartbeat.
        for _ in 0..<6 {
            let now = clock.now()
            #expect(await eventually { await h.lease().map { $0.expiresAt > now + 1 } == true })
            clock.advance(1)
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await h.lease()?.holder == h.phoneID)
        #expect(await hub.snapshot().takeovers == 0)
        #expect(!h.rig.inputs.contains("hello"))

        // The phone's reply lands: the hub takes over, with nothing left to answer.
        #expect(try await h.phoneReplies(to: person, under: phone) != nil)
        #expect(await eventually { await h.lease()?.holder == h.hubID })
        #expect(await hub.snapshot().takeovers == 1)
        try await Task.sleep(for: .seconds(0.5))
        #expect(try await h.replies().count == 1)
        #expect(try await h.replies().first?.ref.device == h.phoneID)
        #expect(!h.rig.inputs.contains("hello"))

        // The next turn is the hub's.
        try await h.phoneSays("again")
        #expect(try await eventually { try await h.replies().count == 2 })
        #expect(try await h.replies().last?.ref.device == h.hubID)
        await phone.abandon()
        await hub.turnOff()
    }

    @Test func aWakeOverAPhoneThatNeverAnswersTakesOverAtTheBound() async throws {
        let h = try HubRig()
        let clock = StillClock()
        let phone = try await h.phoneHoldingLease(on: clock)
        try await h.phoneSays("hello")
        let bound = Duration.seconds(2)
        let hub = h.waking(bound: bound, on: clock)
        let marks = Marks()
        await Perf.$observer.withValue({ marks.add($0) }) { await hub.turnOn() }
        #expect(await eventually { await hub.snapshot().phase == .deferring })
        // Mutant: a takeover before the bound. Short of it by a tenth of a second none is due, over
        // the several looks (`holdCheck`, 0.1 s) the hub makes meanwhile.
        clock.advance(1.9)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await h.lease()?.holder == h.phoneID)
        #expect(await hub.snapshot().takeovers == 0)
        clock.advance(0.2)
        #expect(await eventually { await h.lease()?.holder == h.hubID })
        #expect(marks.all.contains { $0.hasPrefix("hub.lease.holdOff.end bound ") })
        #expect(try await eventually { try await h.replies().count == 1 })
        #expect(try await h.replies().first?.ref.device == h.hubID)
        await phone.abandon()
        await hub.turnOff()
    }

    @Test func aPhoneThatStopsRenewingIsTakenOverAtItsLapseNotTheBound() async throws {
        let h = try HubRig()
        let clock = StillClock()
        let phone = try await h.phoneHoldingLease(on: clock)
        try await h.phoneSays("hello")
        let hub = h.waking(bound: .seconds(60), on: clock)
        let marks = Marks()
        await Perf.$observer.withValue({ marks.add($0) }) { await hub.turnOn() }
        #expect(await eventually { await hub.snapshot().phase == .deferring })
        // The phone goes (killed, suspended): its lease lapses one duration after its last renewal,
        // and the clock is moved past it, nowhere near the bound.
        await phone.abandon()
        clock.advance(fast.duration + 0.1)
        #expect(await eventually { await h.lease()?.holder == h.hubID })
        // Mutant: the hold kept to the bound, or let go for another reason.
        #expect(marks.all.contains { $0.hasPrefix("hub.lease.holdOff.end lapsed ") })
        #expect(try await eventually { try await h.replies().count == 1 })
        #expect(try await h.replies().first?.ref.device == h.hubID)
        await hub.turnOff()
    }

    /// Mutant: a look's lease judged after the log's read rather than as it was read, so a phone
    /// that renewed while a slow read was out is taken for lapsed and the hub takes over mid-answer.
    @Test func aLookIsJudgedAsItsLeaseWasRead() async throws {
        let h = try HubRig()
        let clock = StillClock()
        let beats = Beats()
        let phone = PrimaryLease(database: h.db, device: h.phoneID, endpoint: nil, probe: NoSocketProbe(), timing: fast,
                                 now: clock.now, monotonic: clock.monotonic, sleep: beats.sleep)
        guard case .primary = try await phone.acquire() else { Issue.record("the phone's claim"); return }
        try await h.phoneSays("hello")
        let gated = GatedReads(h.db)
        let hub = h.waking(bound: .seconds(60), on: clock, over: gated)
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .deferring })
        // A look's read of the log is held, the lease it read beside it: the phone's, good until
        // two seconds from now.
        gated.close()
        #expect(await eventually { gated.holding == 1 })
        // While it is held the phone renews, and the clock passes the lease that look read.
        clock.advance(1.5)
        #expect(await eventually { await beats.sleeping == 1 })
        await beats.tick()
        let renewed = clock.now() + fast.duration
        #expect(await eventually { await h.lease()?.expiresAt == renewed })
        clock.advance(1)
        // The look goes on. As read, the lease was fresh: the hub holds, and looks again.
        gated.releaseHeld()
        #expect(await eventually { gated.holding == 1 })
        #expect(await h.lease()?.holder == h.phoneID)
        #expect(await hub.snapshot().takeovers == 0)
        #expect(await hub.snapshot().phase == .deferring)
        gated.open()
        await phone.abandon()
        await hub.turnOff()
    }

    @Test func aWakeOverAnIdlePhoneTakesOverAtOnce() async throws {
        let h = try HubRig()
        // The phone's lease stays fresh and the bound never passes while the clock stands, so a
        // takeover is the hold's verdict on the idle log.
        let clock = StillClock()
        let phone = try await h.phoneHoldingLease(on: clock)
        let person = try await h.phoneSays("hello")
        #expect(try await h.phoneReplies(to: person, under: phone) != nil)
        let hub = h.waking(bound: .seconds(60), on: clock)
        await hub.turnOn()
        #expect(await eventually { await h.lease()?.holder == h.hubID })
        #expect(await hub.snapshot().takeovers == 1)
        await phone.abandon()
        await hub.turnOff()
    }

    @Test func theVerdict() {
        let me = DeviceID("mac-" + UUID().uuidString.lowercased())
        let phone = DeviceID("ios-1a2b3c4d")
        let now = Date()
        let fresh = Lease(holder: phone, endpoint: nil, epoch: 3, expiresAt: now + 5)
        let said = Turn(ref: TurnRef(device: phone, sequence: 1), parents: [], role: .person, text: "x", at: now - 30)
        let log = Transcript(turns: [said])
        func verdict(_ lease: Lease?, _ t: Transcript?, read: Bool = true, began: Date = now, holding: Bool = false) -> HubMind.HoldOff {
            HubMind.holdOff(lease: lease, leaseRead: read, transcript: t, device: me, now: now, began: began,
                            bound: 600, holding: holding)
        }
        #expect(verdict(fresh, log) == .hold(said.ref))
        // Mutant: a log read short of its end taken as a log with nothing waiting.
        let behind = Transcript(turns: [], missing: [TurnRef(device: phone, sequence: 2)])
        #expect(verdict(fresh, behind) == .hold(nil))
        #expect(verdict(fresh, Transcript(turns: [])) == .go("none"))
        #expect(verdict(fresh, Transcript(turns: []), holding: true) == .go("replied"))
        let lapsed = Lease(holder: phone, endpoint: nil, epoch: 3, expiresAt: now - 1)
        #expect(verdict(lapsed, log, holding: true) == .go("lapsed"))
        let hub = Lease(holder: DeviceID("mac-" + UUID().uuidString), endpoint: "x:1", epoch: 3, expiresAt: now + 5)
        #expect(verdict(hub, log) == .go("none"))
        #expect(verdict(nil, log, holding: true) == .go("holder"))
        // An old turn, or a hold past its bound.
        let old = Turn(ref: TurnRef(device: phone, sequence: 1), parents: [], role: .person, text: "x", at: now - 601)
        #expect(verdict(fresh, Transcript(turns: [old]), holding: true) == .go("bound"))
        #expect(verdict(fresh, nil, began: now - 601, holding: true) == .go("bound"))
        // A read that failed holds, within the bound.
        #expect(verdict(fresh, nil) == .hold(nil))
        #expect(verdict(nil, nil, read: false) == .hold(nil))
    }
}
