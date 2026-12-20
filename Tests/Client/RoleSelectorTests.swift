import CloudKit
import TopoCore
import TopoCoreTesting
import XCTest

@testable import Topo

@MainActor
final class RoleSelectorTests: XCTestCase {
    private let me = DeviceID("ios-test")

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "topo.tests.\(UUID().uuidString)")! }

    private func selector(_ database: any RecordDatabase, defaults: UserDefaults? = nil,
                          signedIn: Bool = false, offline: Bool = false) -> RoleSelector {
        RoleSelector(database: database, device: me, defaults: defaults ?? self.defaults(), isSignedIn: { signedIn },
                     ensureZone: {}, offline: { offline })
    }

    private func lease(_ database: InMemoryRecordDatabase, holder: DeviceID) async throws {
        let lease = PrimaryLease(database: database, device: holder, endpoint: nil, probe: NoProbe(),
                                 sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        guard case .primary = try await lease.acquire() else { return XCTFail("claim") }
    }

    private let mac = DeviceID("mac-test")

    /// A hub as it brings itself up: its device record, then its lease.
    private func hub(_ database: InMemoryRecordDatabase) async throws {
        _ = try await DeviceDirectory(database: database).register(Device(
            id: mac, name: "Mac", kind: .mac, publicKey: "key", registeredAt: Date(), seenAt: Date()))
        try await lease(database, holder: mac)
    }

    /// A lease record with no epoch, which `Lease` does not read.
    private func malformed() async throws -> InMemoryRecordDatabase {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("ios-phone"))
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["epoch"] = nil
        _ = try await db.save(record)
        XCTAssertNil(Lease(record: record))
        return db
    }

    func testNoLeaseRecordMeansPrimaryAndStakesTheLease() async throws {
        let db = InMemoryRecordDatabase()
        let s = selector(db)
        await s.decide()
        XCTAssertEqual(s.role, .primary)
        let record = await db.current(Lease.recordID)
        XCTAssertEqual(Lease(record: try XCTUnwrap(record))?.holder, me)
    }

    func testTwoFreshDevicesLaunchingTogetherGetOnePrimary() async {
        let db = InMemoryRecordDatabase()
        let a = RoleSelector(database: db, device: DeviceID("ios-a"), defaults: defaults(), isSignedIn: { false }, ensureZone: {})
        let b = RoleSelector(database: db, device: DeviceID("ios-b"), defaults: defaults(), isSignedIn: { false }, ensureZone: {})
        async let da: Void = a.decide()
        async let db2: Void = b.decide()
        _ = await (da, db2)
        XCTAssertEqual([a.role, b.role].filter { $0 == .primary }.count, 1)
        XCTAssertEqual([a.role, b.role].filter { $0 == .viewer }.count, 1)
    }

    func testAnotherDevicesLeaseMeansViewerEvenWhenExpired() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("ipad"))
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
        _ = try await db.save(record)
        let s = selector(db)
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
    }

    func testOwnLeaseMeansPrimary() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: me)
        let own = selector(db)
        await own.decide()
        XCTAssertEqual(own.role, .primary)
    }

    /// #371: a reinstalled phone has no role in defaults and its old name from the keychain, so
    /// the lease that names it is its own, lapsed or fresh. It is primary, and writes no role.
    func testAReinstallWhoseNameIsTheLapsedLeasesHolderIsPrimary() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: me)
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
        _ = try await db.save(record)
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .primary)
        let roles = try await db.records(ofType: DeviceRole.recordType)
        XCTAssertTrue(roles.isEmpty)
    }

    func testAReinstallWhoseNameIsTheFreshLeasesHolderIsPrimary() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: me)
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .primary)
        let roles = try await db.records(ofType: DeviceRole.recordType)
        XCTAssertTrue(roles.isEmpty)
    }

    /// #351: a pad whose keychain kept a login from an earlier install, launched beside the phone
    /// that is primary. It was primary too, with no role record written for the phone.
    func testALoginFoundBesideAnotherDevicesLeaseMeansViewer() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("ios-phone"))
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
        // Nothing of the phone's was touched: its lease stands and no role record demotes it.
        let record = await db.current(Lease.recordID)
        XCTAssertEqual(Lease(record: try XCTUnwrap(record))?.holder, DeviceID("ios-phone"))
        let roles = try await db.records(ofType: DeviceRole.recordType)
        XCTAssertTrue(roles.isEmpty)
    }

    func testALoginBesideAnotherDevicesLapsedLeaseMeansViewer() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("ios-phone"))
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
        _ = try await db.save(record)
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
    }

    /// A phone reinstalled while a hub holds the lease keeps its name, but the lease names the
    /// hub, and the records cannot tell it from a second device carrying an old login: a viewer,
    /// like any other.
    func testALoginBesideAHubsLeaseMeansViewer() async throws {
        let db = InMemoryRecordDatabase()
        try await hub(db)
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
        // Nothing of the hub's was touched: its lease stands and no role record is written.
        let record = await db.current(Lease.recordID)
        XCTAssertEqual(Lease(record: try XCTUnwrap(record))?.holder, mac)
        let roles = try await db.records(ofType: DeviceRole.recordType)
        XCTAssertTrue(roles.isEmpty)
    }

    /// A lease record that does not parse names nobody.
    func testALoginBesideALeaseRecordThatDoesNotParseMeansPrimary() async throws {
        let s = selector(try await malformed(), signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .primary)
    }

    func testNoLoginBesideALeaseRecordThatDoesNotParseMeansViewer() async throws {
        let s = selector(try await malformed())
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
    }

    func testALoginWithNoLeaseRecordMeansPrimary() async {
        let s = selector(InMemoryRecordDatabase(), signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .primary)
    }

    /// A simulator with no iCloud account, and a phone out of reach at its first launch.
    func testALoginWhereTheRecordCannotBeReadMeansPrimary() async {
        let s = selector(Failing(), signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .primary)
        XCTAssertNil(s.undecided)
    }

    /// #436: iCloud that does not answer leaves the role open, with a login in the keychain or
    /// without, and writes nothing; the next attempt is given longer, and once the store answers
    /// another device's lease the role is viewer — which a login taken as the evidence would have
    /// made a second primary.
    func testFirstReadsThatRunOutDecideNothingAndWriteNothing() async throws {
        for signedIn in [true, false] {
            let db = InMemoryRecordDatabase()
            try await lease(db, holder: DeviceID("ios-phone"))
            let slow = Stalling(db)
            let bounds = Slept()
            let zones = Slept()
            let s = RoleSelector(database: slow, device: me, defaults: defaults(), isSignedIn: { signedIn },
                                 ensureZone: { await zones.add(0) },
                                 deadline: { bound in
                                     await bounds.add(bound)
                                     // Run out at once while the store stalls; once it answers, never.
                                     if await slow.answers { try await Task.sleep(for: .seconds(3600)) }
                                 }, offline: { false })
            await s.decide()
            XCTAssertNil(s.role, "signed in: \(signedIn)")
            XCTAssertEqual(s.undecided, .notAnswering)
            await s.decide()
            XCTAssertNil(s.role)
            XCTAssertEqual(s.undecided, .notAnswering)
            let saves = await slow.saves
            XCTAssertEqual(saves, 0, "a read that ran out wrote something")
            let made = await zones.all
            XCTAssertTrue(made.isEmpty, "a zone was made on a read that ran out")
            let record = await db.current(Lease.recordID)
            XCTAssertEqual(Lease(record: try XCTUnwrap(record))?.holder, DeviceID("ios-phone"))

            await slow.answer()
            await s.decide()
            XCTAssertEqual(s.role, .viewer, "signed in: \(signedIn)")
            XCTAssertNil(s.undecided)
            let asked = await bounds.all
            XCTAssertEqual(asked, [5, 10, 20])
        }
    }

    /// The bound covers each of the first reads, not only the first: the lease read stalling after
    /// the role record answered, and the zone stalling after no lease record was found, each by a
    /// request that does not stop when cancelled. Either runs out with the role open and nothing
    /// claimed; the zone the claim needs may have been made, which decides nothing.
    func testTheBoundCoversTheLeaseReadAndTheZone() async throws {
        // The lease read stalls, with a login in the keychain and another phone's lease standing.
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("ios-phone"))
        let slow = Stalling(db, only: [Lease.recordID], ignoresCancellation: true)
        let s = RoleSelector(database: slow, device: me, defaults: defaults(), isSignedIn: { true }, ensureZone: {},
                             deadline: { _ in
                                 // Run out only once the lease read is the one waiting.
                                 for _ in 0..<6000 { if await slow.stalled > 0 { break }; try await Task.sleep(for: .milliseconds(5)) }
                             }, offline: { false })
        await s.decide()
        XCTAssertNil(s.role, "a login was taken as the evidence over a lease read that ran out")
        XCTAssertEqual(s.undecided, .notAnswering)
        let saves = await slow.saves
        XCTAssertEqual(saves, 0)
        let reached = await slow.stalled
        XCTAssertEqual(reached, 1, "the lease read was never the one waiting")
        await slow.answer()

        // The zone stalls, with no login and no lease record: nothing is staked.
        let empty = InMemoryRecordDatabase()
        let zone = Gate()
        let fresh = RoleSelector(database: empty, device: me, defaults: defaults(), isSignedIn: { false },
                                 ensureZone: { await zone.wait() },
                                 deadline: { _ in
                                     for _ in 0..<6000 { if await zone.waiting > 0 { break }; try await Task.sleep(for: .milliseconds(5)) }
                                 })
        await fresh.decide()
        XCTAssertNil(fresh.role)
        XCTAssertNotNil(fresh.undecided)
        let staked = await empty.current(Lease.recordID)
        XCTAssertNil(staked, "a claim was staked after the zone ran out")
        let asked = await zone.waiting
        XCTAssertEqual(asked, 1, "the zone was never the one waiting")
        await zone.open()
    }

    func testTheFirstReadsBoundDoublesFromFiveSecondsToAMinute() {
        XCTAssertEqual((0...6).map(RoleSelector.firstReadBound(after:)), [5, 10, 20, 40, 60, 60, 60])
    }

    func testADecisionIsKeptAcrossLaunches() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = defaults()
        let first = selector(db, defaults: defaults)
        await first.decide()
        XCTAssertEqual(first.role, .primary)
        try await lease(db, holder: DeviceID("ipad"))
        let second = selector(db, defaults: defaults)
        XCTAssertEqual(second.role, .primary)
        await second.decide()
        XCTAssertEqual(second.role, .primary)
    }

    func testNoZoneYetMeansTheZoneIsMadeAndThisDeviceIsPrimary() async throws {
        let db = InMemoryRecordDatabase()
        let gate = ZoneGate(db)
        let s = RoleSelector(database: gate, device: me, defaults: defaults(), isSignedIn: { false },
                             ensureZone: { await gate.open() })
        await s.decide()
        XCTAssertEqual(s.role, .primary)
        let record = await db.current(Lease.recordID)
        XCTAssertNotNil(record)
    }

    func testTakingPrimaryFromALapsedLeaseClaimsAtOnce() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("lost-phone"))
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
        _ = try await db.save(record)
        let slept = Slept()
        let s = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                             sleep: { await slept.add($0) })
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
        await s.takePrimary()
        XCTAssertEqual(s.role, .primary)
        XCTAssertNil(s.trouble)
        let after = await db.current(Lease.recordID)
        let taken = try XCTUnwrap(Lease(record: try XCTUnwrap(after)))
        XCTAssertEqual(taken.holder, me)
        XCTAssertEqual(taken.epoch, 2)
        let waits = await slept.all
        XCTAssertTrue(waits.isEmpty)
    }

    func testTakingPrimaryFromAFreshLeaseWaitsOneDurationThenClaimsAndTheHolderYields() async throws {
        let db = InMemoryRecordDatabase()
        let holder = PrimaryLease(database: db, device: DeviceID("phone"), endpoint: nil, probe: NoProbe(),
                                  sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        guard case .primary = try await holder.acquire() else { return XCTFail("claim") }
        let slept = Slept()
        let s = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                             sleep: lapsing(db, slept))
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
        let taken = await s.takePrimary()
        XCTAssertEqual(s.role, .primary)
        // The instance that claimed is handed on, and it holds the lease.
        let holds = await taken?.isPrimary()
        XCTAssertEqual(holds, true)
        let waits = await slept.all
        XCTAssertEqual(waits.count, 1)
        XCTAssertGreaterThan(waits[0], 9)
        XCTAssertLessThanOrEqual(waits[0], 10)
        // The displaced phone learns on its next heartbeat and stops counting itself primary.
        let beat = try await holder.heartbeat()
        XCTAssertFalse(beat)
        let primary = await holder.isPrimary()
        XCTAssertFalse(primary)
    }

    /// A viewer whose lease's holder is gone, as a simulator on a shared Apple ID finds the device
    /// that ran before it: a debug launch that sends takes primary through the viewer's control
    /// and hands the harness the lease that claimed, so the arrival never drops its login.
    func testADebugSendOnAViewerTakesPrimaryAndHandsOnTheLease() async throws {
        DebugRun.takeRefused = false
        DebugRun.takeTried = false
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("erased-simulator"))
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
        _ = try await db.save(record)
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
        // The send waits on the role: nothing goes to the harness while this is still a viewer.
        let gate = Task { await DebugRun.primary(s, poll: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        var adopted: [PrimaryLease] = []
        let taken = await DebugRun.takePrimary(s, adopt: { adopted.append($0) },
                                               environment: ["TOPO_DEBUG_SEND": "hello"])
        XCTAssertTrue(taken)
        // A takeover that did not land never opens the gate; cancelled, it fails here rather than hangs.
        if !taken { gate.cancel() }
        let opened = await gate.value
        XCTAssertTrue(opened)
        // Asked again in the same process, it takes nothing.
        let again = await DebugRun.takePrimary(s, adopt: { adopted.append($0) },
                                               environment: ["TOPO_DEBUG_SEND": "hello"])
        XCTAssertFalse(again)
        XCTAssertEqual(s.role, .primary)
        XCTAssertFalse(DebugRun.takeRefused)
        XCTAssertEqual(adopted.count, 1)
        let holds = await adopted.first?.isPrimary()
        XCTAssertEqual(holds, true)
        let after = await db.current(Lease.recordID)
        XCTAssertEqual(Lease(record: try XCTUnwrap(after))?.holder, me)
    }

    /// Only a launch that sends takes over: any other viewer stays one, and nothing is written.
    func testALaunchThatDoesNotSendLeavesAViewerAViewer() async throws {
        DebugRun.takeRefused = false
        DebugRun.takeTried = false
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("phone"))
        let s = selector(db, signedIn: true)
        await s.decide()
        XCTAssertEqual(s.role, .viewer)
        let before = await db.current(Lease.recordID)
        var adopted = 0
        for environment in [[:], ["TOPO_DEBUG_SEND": "  "], ["TOPO_DEBUG_GUEST_TURN": "hi", "TOPO_CLAUDE_SETUP_TOKEN": "t"]] {
            let taken = await DebugRun.takePrimary(s, adopt: { _ in adopted += 1 }, environment: environment)
            XCTAssertFalse(taken)
        }
        XCTAssertEqual(s.role, .viewer)
        XCTAssertEqual(adopted, 0)
        XCTAssertFalse(DebugRun.takeRefused)
        let after = await db.current(Lease.recordID)
        XCTAssertEqual(after, before)
    }

    /// A holder that answers through the wait keeps primary: the send ends on an error rather than
    /// waiting on a guest that will never sign in.
    func testADebugSendRefusedByALiveHolderEndsTheSend() async throws {
        DebugRun.takeRefused = false
        DebugRun.takeTried = false
        defer { DebugRun.takeRefused = false; DebugRun.takeTried = false }
        let db = InMemoryRecordDatabase()
        let holder = PrimaryLease(database: db, device: DeviceID("phone"), endpoint: nil, probe: NoProbe(),
                                  sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        guard case .primary = try await holder.acquire() else { return XCTFail("claim") }
        let s = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { true }, ensureZone: {},
                             sleep: { _ in _ = try await holder.heartbeat() })
        await s.decide()
        var adopted = 0
        let gate = Task { await DebugRun.primary(s, poll: .milliseconds(5)) }
        let taken = await DebugRun.takePrimary(s, adopt: { _ in adopted += 1 }, environment: ["TOPO_DEBUG_SEND": "hello"])
        XCTAssertFalse(taken)
        XCTAssertTrue(DebugRun.takeRefused)
        if !DebugRun.takeRefused { gate.cancel() }
        // The send's wait ends with nothing sent rather than waiting on a guest that will never sign in.
        let opened = await gate.value
        XCTAssertFalse(opened)
        XCTAssertEqual(s.role, .viewer)
        XCTAssertEqual(adopted, 0)
        let stillHeld = await holder.isPrimary()
        XCTAssertTrue(stillHeld)
    }

    func testAHolderThatHeartbeatsThroughTheWaitKeepsPrimary() async throws {
        let db = InMemoryRecordDatabase()
        let holder = PrimaryLease(database: db, device: DeviceID("phone"), endpoint: nil, probe: NoProbe(),
                                  sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        guard case .primary = try await holder.acquire() else { return XCTFail("claim") }
        // The wait is where the holder heartbeats.
        let s = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                             sleep: { _ in _ = try await holder.heartbeat() })
        await s.decide()
        let taken = await s.takePrimary()
        XCTAssertNil(taken)
        XCTAssertEqual(s.role, .viewer)
        XCTAssertNotNil(s.trouble)
        let stillHeld = await holder.isPrimary()
        XCTAssertTrue(stillHeld)
        let recorded = try await DeviceRole.read(DeviceID("phone"), from: db)
        XCTAssertNil(recorded)
    }

    func testATakeoverWritesBothRolesAndTheOldPrimaryDemotesOnItsNextPass() async throws {
        let db = InMemoryRecordDatabase()
        let phone = DeviceID("phone")
        try await lease(db, holder: phone)
        let old = RoleSelector(database: db, device: phone, defaults: defaults(), isSignedIn: { true }, ensureZone: {})
        await old.decide()
        XCTAssertEqual(old.role, .primary)
        let pad = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                               sleep: lapsing(db))
        await pad.decide()
        let took = await pad.takePrimary()
        XCTAssertNotNil(took)
        let mine = try await DeviceRole.read(me, from: db)
        let theirs = try await DeviceRole.read(phone, from: db)
        XCTAssertEqual(mine?.role, .primary)
        XCTAssertEqual(theirs?.role, .viewer)
        XCTAssertEqual(theirs?.setBy, me)
        // The old primary finds its record on its next pass and drops to viewer; a relaunch too.
        let demoted = await old.checkDemotion()
        XCTAssertTrue(demoted)
        XCTAssertEqual(old.role, .viewer)
        let relaunched = RoleSelector(database: db, device: phone, defaults: defaults(), isSignedIn: { true }, ensureZone: {})
        await relaunched.decide()
        XCTAssertEqual(relaunched.role, .viewer)
        // The taker's own record does not demote it.
        let selfCheck = await pad.checkDemotion()
        XCTAssertFalse(selfCheck)
        XCTAssertEqual(pad.role, .primary)
    }

    func testATakeoverDemotesWhoeverHoldsTheLeaseAtTheClaimAndEveryRecordedPrimary() async throws {
        let db = InMemoryRecordDatabase()
        let phone = DeviceID("phone"), watchPad = DeviceID("old-pad")
        try await lease(db, holder: phone)
        // A device that once took primary and is recorded so, though it no longer holds the lease.
        _ = try await db.save(DeviceRole(device: watchPad, role: .primary, setBy: watchPad, at: Date()).record(changeTag: nil))
        // During the wait a third device takes the lease over the phone, and its lease lapses too.
        let third = PrimaryLease(database: db, device: DeviceID("third"), endpoint: nil, probe: NoProbe(),
                                 sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let s = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                             sleep: { _ in
                                 _ = try await third.acquire()
                                 if var record = await db.current(Lease.recordID) {
                                     record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
                                     _ = try await db.save(record)
                                 }
                             })
        await s.decide()
        let taken = await s.takePrimary()
        XCTAssertNotNil(taken)
        let thirdRole = try await DeviceRole.read(DeviceID("third"), from: db)
        let padRole = try await DeviceRole.read(watchPad, from: db)
        let mine = try await DeviceRole.read(me, from: db)
        XCTAssertEqual(thirdRole?.role, .viewer)
        XCTAssertEqual(padRole?.role, .viewer)
        XCTAssertEqual(mine?.role, .primary)
    }

    func testAFreshLeaseFromAnotherDeviceAfterTheWaitIsRefused() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("phone"))
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoProbe(),
                               sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        // A hub wakes and claims during the wait.
        let s = RoleSelector(database: db, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                             sleep: { _ in _ = try await hub.acquire() })
        await s.decide()
        let taken = await s.takePrimary()
        XCTAssertNil(taken)
        XCTAssertEqual(s.role, .viewer)
        XCTAssertEqual(s.trouble, "hub is answering right now and kept primary.")
        let hubHolds = await hub.isPrimary()
        XCTAssertTrue(hubHolds)
    }

    func testATakeoverWhoseRoleRecordsFailAbandonsTheLease() async throws {
        let db = InMemoryRecordDatabase()
        try await lease(db, holder: DeviceID("phone"))
        let current = await db.current(Lease.recordID)
        var record = try XCTUnwrap(current)
        record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -3600))
        _ = try await db.save(record)
        // The role save is refused: a stale role record for the taker, written between the read
        // and the batch, makes the compare-and-set fail.
        await db.setBeforeSave { records in
            guard records.contains(where: { $0.type == DeviceRole.recordType }) else { return }
            await db.setBeforeSave(nil)
            _ = try? await db.save(DeviceRole(device: DeviceID("ios-test"), role: .viewer, setBy: DeviceID("x"), at: Date()).record(changeTag: nil))
        }
        let s = selector(db)
        await s.decide()
        let taken = await s.takePrimary()
        XCTAssertNil(taken)
        XCTAssertEqual(s.role, .viewer)
        XCTAssertNotNil(s.trouble)
    }

    func testAnUnreadableRecordLeavesTheRoleUndecided() async {
        let s = selector(Failing())
        await s.decide()
        XCTAssertNil(s.role)
        XCTAssertEqual(s.undecided, .notAnswering)
    }

    /// Airplane mode: CloudKit answers `networkUnavailable` at once. With no login the role stays
    /// open, nothing is written, and the trouble is the device being offline, not iCloud silent.
    /// `networkFailure` is a network that is there with CloudKit out of reach on it.
    func testAReadThatFindsNoNetworkIsOfflineAndDecidesNothing() async throws {
        for (code, kind) in [(CKError.Code.networkUnavailable, RouteTrouble.Kind.offline), (.networkFailure, .notAnswering)] {
            let db = InMemoryRecordDatabase()
            let s = selector(Throwing(db, RecordDatabaseError.unavailable(underlying: CKError(code))))
            await s.decide()
            XCTAssertNil(s.role, "\(code)")
            XCTAssertEqual(s.undecided?.kind, kind, "\(code)")
            let lease = await db.current(Lease.recordID)
            XCTAssertNil(lease, "a claim was staked over a read that found no network")
        }
    }

    /// Two callers at once make one attempt: the second waits for the first's reads rather than
    /// reading beside it, so two first reads never race to keep different roles.
    func testTwoDecidesAtOnceMakeOneAttempt() async throws {
        let db = InMemoryRecordDatabase()
        let slow = Stalling(db)
        let s = RoleSelector(database: slow, device: me, defaults: defaults(), isSignedIn: { false }, ensureZone: {},
                             deadline: { _ in try await Task.sleep(for: .seconds(3600)) }, offline: { false })
        let first = Task { await s.decide() }
        let second = Task { await s.decide() }
        for _ in 0..<2000 { if await slow.stalled > 0 { break }; try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        let reading = await slow.stalled
        XCTAssertEqual(reading, 1, "two attempts read at once")
        await slow.answer()
        await first.value
        await second.value
        XCTAssertEqual(s.role, .primary)
    }

    /// A read that runs out, or iCloud unavailable for another reason, is offline when the device
    /// has no network path, and iCloud not answering when it has one.
    func testARunOutIsOfflineOnlyWithNoNetworkPath() async throws {
        for offline in [true, false] {
            let s = RoleSelector(database: Stalling(InMemoryRecordDatabase()), device: me, defaults: defaults(),
                                 isSignedIn: { false }, ensureZone: {}, deadline: { _ in }, offline: { offline })
            await s.decide()
            XCTAssertNil(s.role)
            XCTAssertEqual(s.undecided?.kind, offline ? .offline : .notAnswering, "offline: \(offline)")

            let busy = selector(Throwing(InMemoryRecordDatabase(), RecordDatabaseError.unavailable(underlying: CKError(.serviceUnavailable))),
                                offline: offline)
            await busy.decide()
            XCTAssertEqual(busy.undecided?.kind, offline ? .offline : .notAnswering, "offline: \(offline)")
        }
    }

    /// No iCloud account on a route that chose CloudKit, and a refusal, are each said as
    /// themselves.
    func testNoAccountAndARefusalAreToldApart() async {
        let none = selector(Throwing(InMemoryRecordDatabase(), RecordDatabaseError.rejected(underlying: CKError(.notAuthenticated))))
        await none.decide()
        XCTAssertNil(none.role)
        XCTAssertEqual(none.undecided?.kind, .noAccount)

        let refused = selector(Throwing(InMemoryRecordDatabase(), RecordDatabaseError.rejected(underlying: CKError(.permissionFailure))))
        await refused.decide()
        XCTAssertNil(refused.role)
        XCTAssertEqual(refused.undecided?.kind, .failed)
    }

    /// The loop the root runs while the role is open: a store that finds no network, then
    /// answers, decides the role on the attempt after it answers, clears the trouble, and asks no
    /// more once a role is kept.
    func testKeepDecidingGoesOnByItselfWhenTheRouteReturns() async throws {
        let db = InMemoryRecordDatabase()
        let down = Throwing(db, RecordDatabaseError.unavailable(underlying: CKError(.networkUnavailable)))
        let s = selector(down)
        // A loop that stops at the first trouble, or runs on after a role is kept, fails here.
        let pauses = Slept()
        await s.keepDeciding(pause: {
            await pauses.add(0)
            let count = await pauses.all.count
            if count == 1 {
                // The first attempt has failed offline: the screen has its trouble.
                let kind = await MainActor.run { s.undecided?.kind }
                XCTAssertEqual(kind, .offline)
                await down.heal()
            }
            if count > 5 { throw CancellationError() }
        })
        XCTAssertEqual(s.role, .primary, "the loop stopped before the route returned")
        XCTAssertNil(s.undecided)
        let paused = await pauses.all.count
        XCTAssertEqual(paused, 1, "the loop went on asking after a role was kept")
    }
}

private struct NoProbe: LeaseProbe {
    func confirms(_ lease: Lease) async -> Bool { false }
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

/// A zone made only once `open()` is called: until then `wait()` does not return, cancelled or not.
private actor Gate {
    private(set) var waiting = 0
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        waiting += 1
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// A wait as real time would leave the record: the sleep is instant, so the lease that the wait
/// was for is backdated to lapsed, as it would have by the end of a real one.
private func lapsing(_ db: InMemoryRecordDatabase, _ slept: Slept? = nil) -> @Sendable (TimeInterval) async throws -> Void {
    { seconds in
        await slept?.add(seconds)
        if var record = await db.current(Lease.recordID) {
            record.fields["expiresAt"] = .date(Date(timeIntervalSinceNow: -1))
            _ = try await db.save(record)
        }
    }
}

private actor Slept {
    private(set) var all: [TimeInterval] = []
    func add(_ seconds: TimeInterval) { all.append(seconds) }
}

/// A database that throws `error` on every call until `heal()`, then is `base`.
private actor Throwing: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    let error: any Error
    nonisolated var base: any RecordDatabase { wrapped }
    private var healed = false
    init(_ wrapped: InMemoryRecordDatabase, _ error: any Error) {
        self.wrapped = wrapped
        self.error = error
    }
    func heal() { healed = true }
    private func check() throws { if !healed { throw error } }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.save(records) }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { try check(); return try await base.fetch(ids) }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.query(query) }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { try check(); return try await base.records(ofType: type) }
}
