import Foundation
import Testing
import TopoCore
import TopoCoreTesting
@testable import TopoTurn

/// Who starts the mind when nobody runs it: only a message nobody has answered does, Macs first,
/// then the device in hand, then the rest by who ran it last.
@Suite struct ClaimOrderTests {
    static let macA = DeviceID("mac-" + UUID().uuidString.lowercased())
    static let macB = DeviceID("mac-" + UUID().uuidString.lowercased())
    static let phone = DeviceID("ios-1A2B3C4D"), pad = DeviceID("ios-5E6F7A8B"), watch = DeviceID("watch-1A2B3C4D")
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func turn(_ device: DeviceID, _ n: Int64, _ role: TurnRole, at: TimeInterval, after: [TurnRef] = []) -> Turn {
        Turn(ref: TurnRef(device: device, sequence: n), parents: after, role: role, text: "x", at: start + at)
    }

    static func ran(_ devices: DeviceID...) -> ClaimOrder {
        ClaimOrder(devices.enumerated().map { turn($1, 1, .assistant, at: -Double($0)) })
    }

    @Test func macsGoFirstTheMostRecentAheadThenTheDeviceInHandThenTheRest() {
        let order = Self.ran(Self.phone, Self.macB, Self.pad, Self.macA)
        func wait(_ device: DeviceID, from sender: DeviceID = Self.pad) -> TimeInterval { order.wait(for: device, sentBy: sender) }
        #expect(wait(Self.macB) == 0)
        #expect(wait(Self.macA) == ClaimOrder.macStep)
        // The device in hand waits for a Mac alone, though the phone ran the mind since.
        #expect(wait(Self.pad) == ClaimOrder.step)
        #expect(wait(Self.phone) == 2 * ClaimOrder.step)
        // Every place is its own: no two devices claim at once.
        let all = [Self.macA, Self.macB, Self.pad, Self.phone].map { wait($0) }
        #expect(Set(all).count == all.count)
    }

    /// Mutant: the device in hand claiming after four seconds however many Macs there are, beside
    /// the third and ahead of the fourth.
    @Test(arguments: 0...6) func everyMacThatRanGoesBeforeTheDeviceInHand(count: Int) {
        let macs = (0..<count).map { _ in DeviceID("mac-" + UUID().uuidString.lowercased()) }
        let order = ClaimOrder((macs + [Self.pad]).enumerated().map { Self.turn($1, 1, .assistant, at: -Double($0)) })
        let waits = (macs + [Self.phone, Self.pad]).map { order.wait(for: $0, sentBy: Self.phone) }
        #expect(waits == waits.sorted() && Set(waits).count == waits.count, "\(waits)")
    }

    /// A Mac that has never run it is in nobody's log, so the sender cannot leave it a place: past
    /// one Mac that has, the two claim together and the lease settles it.
    @Test func aMacThatNeverRanTakesThePlaceAfterTheOnesThatDid() {
        #expect(Self.ran(Self.macA).wait(for: Self.macB, sentBy: Self.phone) == ClaimOrder.macStep)
        let two = Self.ran(Self.macA, Self.macB), new = DeviceID("mac-" + UUID().uuidString.lowercased())
        #expect(two.wait(for: new, sentBy: Self.phone) == two.wait(for: Self.phone, sentBy: Self.phone))
    }

    @Test func aSenderThatRunsNoMindKeepsNoPlace() {
        let order = Self.ran(Self.phone, Self.pad)
        #expect(order.wait(for: Self.phone, sentBy: Self.watch) == 0)
        #expect(order.wait(for: Self.pad, sentBy: Self.watch) == ClaimOrder.step)
    }

    @Test func aPhoneAloneWaitsForNobody() {
        #expect(ClaimOrder().wait(for: Self.phone, sentBy: Self.phone) == 0)
        #expect(Self.ran(Self.phone).wait(for: Self.phone, sentBy: Self.phone) == 0)
        #expect(Self.ran(Self.macA, Self.phone).wait(for: Self.phone, sentBy: Self.phone, skippingMacs: true) == 0)
    }

    /// Mutant: a read of a part of the log forgetting the Mac whose replies are outside it.
    @Test func aReadOfAPartKeepsWhoRanOutsideIt() {
        var order = Self.ran(Self.macA, Self.phone)
        order.note([Self.turn(Self.pad, 9, .assistant, at: 50), Self.turn(Self.phone, 9, .person, at: 60)])
        #expect(order.ran == [Self.pad, Self.macA, Self.phone])
    }

    /// Mutant: a read of a part of the log putting whoever it holds first, however old the reply,
    /// so two devices that read different parts work out different orders.
    @Test func partsOfTheLogGiveTheWholeLogsOrderHoweverTheyAreRead() {
        let a = Self.turn(Self.macA, 1, .assistant, at: 100), b = Self.turn(Self.macB, 1, .assistant, at: 50)
        let c = Self.turn(Self.phone, 1, .assistant, at: 75)
        let whole = ClaimOrder([a, b, c])
        #expect(whole.ran == [Self.macA, Self.phone, Self.macB])
        for parts in [[[a], [b], [c]], [[a, c], [b]], [[b], [a], [b]] + [[c]], [[c], [b, a], []]] {
            var order = ClaimOrder()
            parts.forEach { order.note($0) }
            #expect(order == whole)
        }
    }

    // MARK: The runner

    /// A log whose last reply is `device`'s, then a message `sender` sent.
    static func log(_ db: InMemoryRecordDatabase, repliedBy device: DeviceID, sentBy sender: DeviceID?) async throws {
        let log = TurnLog(database: db)
        let asker = try await log.writer(for: phone)
        let person = try await asker.append(.person, "hello", continuing: try await log.read())
        let answerer = device == phone ? asker : try await log.writer(for: device)
        _ = try await answerer.append(.assistant, "hi", parents: [person.ref], nonce: "r1")
        guard let sender else { return }
        let writer = sender == phone ? asker : sender == device ? answerer : try await log.writer(for: sender)
        _ = try await writer.append(.person, "bins?", continuing: try await log.read())
    }

    static func lease(_ db: InMemoryRecordDatabase) async -> Lease? { await db.current(Lease.recordID).flatMap(Lease.init(record:)) }

    /// The owner's rule: silence moves nothing. The Mac's lease has lapsed and nothing waits, so no
    /// pass of a phone's touches the lease, however long it goes on.
    @Test func withNothingWaitingNoPassEverClaims() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: nil)
        let hub = PrimaryLease(database: db, device: Self.macA, endpoint: nil, answers: true, probe: HolderProbe(),
                               now: clock.now, monotonic: clock.uptime, sleep: HubLeaseTests.parked)
        guard case .primary = try await hub.takeOver() else { Issue.record("the hub's claim"); return }
        let before = await Self.lease(db)
        let (runner, lease) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(), probe: HolderProbe(), clock: clock)
        for _ in 0..<50 {
            clock.advance(60)
            #expect(try await runner.answerPending(model: .sonnet) == nil)
        }
        #expect(await Self.lease(db) == before)
        #expect(!(await lease.isPrimary()))
    }

    /// Mutant: a phone's fresh lease claimed over by another phone's send, as when only a Mac's
    /// was deferred to: two minds at once.
    @Test func aPhoneDefersToAnotherPhoneThatIsAnswering() async throws {
        let db = InMemoryRecordDatabase()
        let pad = PrimaryLease(database: db, device: Self.pad, endpoint: nil, answers: true, probe: HolderProbe(), sleep: HubLeaseTests.parked)
        guard case .primary = try await pad.acquire() else { Issue.record("the pad's claim"); return }
        let brain = ScriptedBrain(.success("no"))
        brain.hears = true
        let (runner, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: brain, probe: HolderProbe())
        do {
            _ = try await runner.run("bins?", model: .sonnet, nonce: "n1", known: [])
            Issue.record("expected not primary")
        } catch TurnRunnerError.notPrimary(.held(let by)) {
            #expect(by.holder == Self.pad)
        }
        #expect(brain.heard.isEmpty && brain.requests.isEmpty)
        #expect(await pad.isPrimary())
    }

    @Test func aSendWithNobodyRunningIsLeftToTheMacAndThenAnsweredHere() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: nil)
        let known = try await TurnLog(database: db).read().ordered
        let brain = ScriptedBrain(.success("from the phone"), .success("at once"))
        brain.hears = true
        let (runner, lease) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(),
                                                   clock: clock, standing: .mine)
        // Mutant: the brain told the words ahead of the Mac's place, since this phone ran last.
        do {
            _ = try await runner.run("bins?", model: .sonnet, nonce: "n1", known: known)
            Issue.record("expected the turn to be left to the Mac")
        } catch TurnRunnerError.notPrimary(.vacant) {}
        #expect(brain.heard.isEmpty)
        #expect(await Self.lease(db) == nil)
        // The caller writes it as a limb's.
        let log = TurnLog(database: db)
        _ = try await log.writer(for: Self.phone).append(.person, "bins?", continuing: try await log.read(), nonce: "n1")

        clock.advance(ClaimOrder.step - 0.5)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(await runner.claimsIn == 0.5)
        #expect(await Self.lease(db) == nil)
        clock.advance(0.5)
        #expect(try await runner.answerPending(model: .sonnet)?.text == "from the phone")
        #expect(await lease.isPrimary())
        #expect(await runner.claimsIn == nil)

        // The Mac did not come: once this lease has lapsed too, the next send is not held up for it.
        clock.advance(TurnRunner.macsSkipped - 10)
        let next = try await runner.run("and now?", model: .sonnet, nonce: "n2", known: try await log.read().ordered)
        #expect(next.assistant.text == "at once")

        // The Mac may have woken since: it has its place again.
        clock.advance(TurnRunner.macsSkipped + 1)
        do {
            _ = try await runner.run("still there?", model: .sonnet, nonce: "n3", known: try await log.read().ordered)
            Issue.record("expected the turn to be left to the Mac")
        } catch TurnRunnerError.notPrimary(.vacant) {}
    }

    /// Mutant: the Mac's place kept while this phone is the one answering, which would hold up
    /// every turn of a running mind.
    @Test func aPhoneThatHoldsTheLeaseAnswersAtOnceAndHearsAhead() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: nil)
        let known = try await TurnLog(database: db).read().ordered
        let brain = ScriptedBrain(.success("at once"))
        brain.hears = true
        let (runner, lease) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(),
                                                   clock: clock, standing: .mine)
        guard case .primary = try await lease.takeOver() else { Issue.record("the phone's claim"); return }
        #expect(try await runner.run("bins?", model: .sonnet, nonce: "n1", known: known).assistant.text == "at once")
        #expect(brain.heard.count == 1)
    }

    /// The app relaunched inside its own lease: the mind was here a moment ago, so the turn is not
    /// left to a Mac, which would defer to that lease.
    @Test func aRelaunchInsideItsOwnLeaseIsNotVacant() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: nil)
        let known = try await TurnLog(database: db).read().ordered
        let before = PrimaryLease(database: db, device: Self.phone, endpoint: nil, answers: true, probe: HolderProbe(),
                                  now: clock.now, monotonic: clock.uptime, sleep: HubLeaseTests.parked)
        guard case .primary = try await before.takeOver() else { Issue.record("the last launch's claim"); return }
        let (runner, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(.success("here")),
                                               probe: HolderProbe(for: Self.phone), clock: clock, standing: .mine)
        #expect(try await runner.run("bins?", model: .sonnet, nonce: "n1", known: known).assistant.text == "here")
    }

    /// Mutant: the probe asked of this device's own lease, which says it answers, so a relaunch
    /// defers to the launch before it and writes the turn as a limb's.
    @Test func aRelaunchThatHasNotReadTheLogClaimsItsOwnLease() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        let before = PrimaryLease(database: db, device: Self.phone, endpoint: nil, answers: true, probe: HolderProbe(),
                                  now: clock.now, monotonic: clock.uptime, sleep: HubLeaseTests.parked)
        guard case .primary = try await before.takeOver() else { Issue.record("the last launch's claim"); return }
        let (runner, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(.success("here")),
                                               probe: HolderProbe(for: Self.phone), clock: clock)
        #expect(try await runner.run("bins?", model: .sonnet, nonce: "n1").assistant.text == "here")
    }

    @Test func aMacThatClaimsInItsPlaceIsLeftToAnswer() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: Self.phone)
        let brain = ScriptedBrain(.success("no"))
        let (runner, lease) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(), clock: clock)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        let hub = PrimaryLease(database: db, device: Self.macA, endpoint: nil, answers: true, probe: HolderProbe(),
                               now: clock.now, monotonic: clock.uptime, sleep: HubLeaseTests.parked)
        guard case .primary = try await hub.acquire() else { Issue.record("the hub's claim"); return }
        clock.advance(ClaimOrder.step)
        await #expect(throws: TurnRunnerError.self) { try await runner.answerPending(model: .sonnet) }
        #expect(!(await lease.isPrimary()))
        #expect(brain.requests.isEmpty)
    }

    @Test func aWatchsMessageIsAnsweredByThePhoneThatRanLast() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.phone, sentBy: Self.watch)
        let (pad, _) = try await makeRunner(database: db, device: Self.pad.rawValue, brain: ScriptedBrain(.success("pad")), probe: HolderProbe(), clock: clock)
        #expect(try await pad.answerPending(model: .sonnet) == nil)
        let (phone, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(.success("phone")), probe: HolderProbe(), clock: clock)
        #expect(try await phone.answerPending(model: .sonnet)?.text == "phone")
    }

    @Test func aPhoneWhoseBrainKeepsFailingLetsTheLeaseGo() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.phone, sentBy: Self.phone)
        let brain = ScriptedBrain()
        let (runner, lease) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(), clock: clock)
        for n in 1...TurnRunner.failuresBeforeStandingDown {
            let holds = await lease.isPrimary()
            #expect(n == 1 || holds)
            await #expect(throws: TurnRunnerError.self) { try await runner.answerPending(model: .sonnet) }
        }
        #expect(!(await lease.isPrimary()))
        // Another device has its chance: nothing here claims meanwhile.
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(brain.requests.count == TurnRunner.failuresBeforeStandingDown)
        // The person asks here: it tries again at once.
        await runner.personAsked()
        await #expect(throws: TurnRunnerError.self) { try await runner.answerPending(model: .sonnet) }
        #expect(brain.requests.count == TurnRunner.failuresBeforeStandingDown + 1)
    }

    // MARK: What starts no mind

    /// A login found gone while the turn looks at the lease abandons it. Mutant: the claim made
    /// under a mark taken after that, whose heartbeats then lock every other device out.
    @Test func aTurnWhoseLoginEndsBeforeItsClaimClaimsNothing() async throws {
        let store = InMemoryRecordDatabase(), clock = Elapsed()
        let feed = FeedBehind(store)
        let brain = ScriptedBrain(.success("never"))
        let (runner, lease) = try await makeRunner(database: feed, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(), clock: clock)
        feed.beforeFetch = {
            feed.beforeFetch = nil
            await lease.abandon()
        }
        await #expect(throws: TurnRunnerError.self) { try await runner.run("bins?", model: .sonnet, nonce: "n1", known: []) }
        #expect(!(await lease.isPrimary()))
        #expect(await Self.lease(store) == nil)
        #expect(brain.requests.isEmpty)
    }

    /// The login ends while a take, or a pass, is at the store. Mutant: the claim written after the
    /// abandon, and renewed by a device with no login.
    @Test func aTakeOrAPassWhoseLoginEndsAsItBeginsClaimsNothing() async throws {
        for taking in [true, false] {
            let store = InMemoryRecordDatabase(), clock = Elapsed()
            try await Self.log(store, repliedBy: Self.phone, sentBy: Self.phone)
            let feed = FeedBehind(store)
            let brain = ScriptedBrain(.success("never"))
            let (runner, lease) = try await makeRunner(database: feed, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(), clock: clock)
            feed.beforeFetch = {
                feed.beforeFetch = nil
                await lease.abandon()
            }
            if taking {
                let outcome = try await runner.takeHere()
                if case .primary = outcome { Issue.record("taken after the login ended") }
            } else {
                _ = try? await runner.answerPending(model: .sonnet)
            }
            #expect(!(await lease.isPrimary()))
            #expect(brain.requests.isEmpty)
        }
    }

    /// The login a take was asked under ended before the take began. Mutant: `since` dropped, and
    /// the lease claimed by a mark from after the end.
    @Test func aTakeAskedForBeforeTheLoginEndedClaimsNothing() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        let (runner, lease) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(.success("never")), probe: HolderProbe(), clock: clock)
        let mark = await runner.leaseMark
        await lease.abandon()
        if case .primary = try await runner.takeHere(since: mark) { Issue.record("taken for a login that ended") }
        #expect(await Self.lease(db) == nil)
        guard case .primary = try await runner.takeHere() else { Issue.record("control: a take asked for now"); return }
        await lease.abandon()
    }

    /// The hub's inbox writes a person's turn, and a Mac that slept before answering it leaves it
    /// at the log's head. Mutant: a phone starting the mind for it.
    @Test func theInboxsWordsStartNoMindAndAPersonsAfterThemDo() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: nil)
        let log = TurnLog(database: db)
        let mac = try await log.writer(for: Self.macA)
        _ = try await mac.append(.person, Inbox.heading + "\n\na parcel came", continuing: try await log.read())
        let (runner, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(.success("here")), probe: HolderProbe(), clock: clock)
        for _ in 0..<5 {
            clock.advance(60)
            #expect(try await runner.answerPending(model: .sonnet) == nil)
        }
        #expect(await Self.lease(db) == nil)
        _ = try await log.writer(for: Self.watch).append(.person, "bins?", continuing: try await log.read())
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        clock.advance(ClaimOrder.step)
        #expect(try await runner.answerPending(model: .sonnet)?.text == "here")
    }

    /// Displaced as its reply was ready, a phone holds the reply as owed though the Mac has written
    /// it. Mutant: the Mac's lapsed lease claimed, with nobody having sent, to find that out.
    @Test func anOwedReplyAnotherDeviceWroteIsOwedNoMoreAndClaimsNothing() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: nil)
        let brain = ScriptedBrain()
        brain.owes = OwedReply(parents: [TurnRef(device: Self.phone, sequence: 1)], nonce: "r1", text: "hi")
        let (runner, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: brain, probe: HolderProbe(), clock: clock)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(brain.owes == nil)
        #expect(await Self.lease(db) == nil)
    }

    /// The app leaves the front inside the Mac's place: this device answers now.
    @Test func aHurriedPassWaitsForNobody() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: Self.phone)
        let (runner, _) = try await makeRunner(database: db, device: Self.phone.rawValue, brain: ScriptedBrain(.success("here")), probe: HolderProbe(), clock: clock)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        await runner.hurry()
        #expect(try await runner.answerPending(model: .sonnet)?.text == "here")
    }

    /// The hub's loop sleeps until its place. Mutant: the place left standing once the turn was
    /// answered elsewhere, which would have the loop ask without a pause.
    @Test func aSecondMacsPlaceIsSaidAndGoesOnceNothingWaits() async throws {
        let db = InMemoryRecordDatabase(), clock = Elapsed()
        try await Self.log(db, repliedBy: Self.macA, sentBy: Self.phone)
        let (runner, _) = try await makeRunner(database: db, device: Self.macB.rawValue, brain: ScriptedBrain(), probe: HolderProbe(), clock: clock)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(await runner.claimsIn == ClaimOrder.macStep)
        let log = TurnLog(database: db)
        _ = try await log.writer(for: Self.macA).append(.assistant, "tonight", continuing: try await log.read())
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        #expect(await runner.claimsIn == nil)
    }
}
