import AVFoundation
import CloudKit
import Observation
import TopoAuth
import TopoCore
import TopoCoreTesting
import TopoTurn
import XCTest

@testable import Topo

/// The lines the chat shows when a turn does not finish on this device. The words are in the log
/// by the time any of them is shown, so none of them may read as "say it again": a second send is
/// a second turn, and the one already in the log is answered by whichever primary next runs a pass.
@MainActor
final class HarnessTests: XCTestCase {
    private let outcomes: [LeaseOutcome] = [
        .held(by: Lease(holder: DeviceID("hub"), endpoint: nil, epoch: 2, expiresAt: Date())),
        .unreachable(Lease(holder: DeviceID("hub"), endpoint: nil, epoch: 2, expiresAt: Date())),
        .contended,
        .held(by: Lease(holder: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, epoch: 2, expiresAt: Date(), answers: true)),
        .unreachable(Lease(holder: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, epoch: 2, expiresAt: Date(), answers: true)),
    ]

    func testNoLeaseOutcomeAsksThePersonToSayItAgain() {
        for outcome in outcomes {
            let line = Harness.limbInfo(outcome)
            XCTAssertFalse(line.lowercased().contains("try again"), "\(outcome): \(line)")
            XCTAssertTrue(line.hasSuffix("."), "\(outcome): \(line)")
        }
    }

    /// A hub's lease is the Mac answering, never a device out of reach, and the bar says so in
    /// words rather than by the hub's device ID.
    func testAHubsLeaseSaysTheMacAnswers() {
        let hub = Lease(holder: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, epoch: 2, expiresAt: Date(), answers: true)
        for outcome in [LeaseOutcome.held(by: hub), .unreachable(hub)] {
            let line = Harness.limbInfo(outcome)
            XCTAssertEqual(line, "Saved. Your Mac will answer here.", "\(outcome)")
            XCTAssertFalse(line.contains(hub.holder.rawValue), line)
            XCTAssertFalse(line.contains("out of reach"), line)
        }
        let phone = Lease(holder: DeviceID("ios-1A2B3C4D"), endpoint: nil, epoch: 2, expiresAt: Date())
        XCTAssertEqual(Harness.limbInfo(.held(by: phone)), "Saved. ios-1A2B3C4D will answer here.")
        XCTAssertEqual(Harness.limbInfo(.unreachable(phone)), "Saved. ios-1A2B3C4D will answer; it's out of reach now.")
    }

    func testDisplacementSaysTheWordsAreInTheLog() {
        let line = Harness.describe(TurnRunnerError.displaced)
        XCTAssertTrue(line.contains("in the log"), line)
        XCTAssertFalse(line.lowercased().contains("try again"), line)
    }
}

/// The phone harness as an orchestrator: the persistent line of unsettled turns, the relaunch that
/// finds it, the answering loop, and the handover between primary and viewer. Each test drives a
/// real `Harness` over the in-memory log, with the guest as the brain — a `GuestBridge` over a
/// `ScriptedGuest` answering from a scripted transport, its ledger and its home kept per device and
/// across that device's relaunches — and holds what landed in the log, what the harness shows, and
/// what the guest was told.
@MainActor
final class HarnessIntegrationTests: XCTestCase {
    fileprivate let phone = DeviceID("phone")
    private var homes: [String: URL] = [:]

    /// The brain a harness in these scenarios answers with, over the scenario's scripted answers.
    /// `defaults` and `device` say which device, and which launch of it, the harness is.
    fileprivate func brain(_ transport: ScriptedTransport, device: DeviceID, defaults: UserDefaults) -> any Brain {
        let key = "\(ObjectIdentifier(defaults).hashValue)/\(device.rawValue)"
        let directory: URL
        if let known = homes[key] {
            directory = known
        } else {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("guest-\(UUID().uuidString)")
            homes[key] = directory
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        }
        let guest = ScriptedGuest(home: directory.appendingPathComponent("home"), transport: transport)
        return GuestBridge(conversation: guest, ledger: directory.appendingPathComponent("ledger.json"))
    }

    /// The line the chat shows when the model failed with `message` before the guest received the
    /// turn, in the bridge's words: the scripted guest's process ends with it as its stderr.
    fileprivate func failureShown(_ message: String) -> String {
        GuestBridgeError.failed("the process ended mid-turn: \(message)").description
    }

    fileprivate func makeDefaults() -> UserDefaults {
        let name = "topo.tests.harness.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    fileprivate func harness(_ database: any RecordDatabase, device: DeviceID? = nil, defaults: UserDefaults,
                             transport: ScriptedTransport,
                             ensureZone: @escaping @Sendable () async throws -> Void = {},
                             pause: @escaping @Sendable (Duration) async throws -> Void = { _ in throw CancellationError() },
                             now: @escaping @Sendable () -> TimeInterval = PrimaryLease.continuousUptime,
                             life: LoginLife = LoginLife()) -> Harness {
        Harness(database: database, device: device ?? phone, ensureZone: ensureZone,
                defaults: defaults, brain: brain(transport, device: device ?? phone, defaults: defaults),
                leaseSleep: parked, pause: pause, now: now, life: life)
    }

    fileprivate func log(_ database: any RecordDatabase) async throws -> [Turn] {
        try await TurnLog(database: database).read().ordered
    }

    /// A person's turn written the way a watch or a pad writes one: a limb continuing the log.
    @discardableResult
    fileprivate func limb(_ database: any RecordDatabase, _ text: String, device: String = "watch-1") async throws -> Turn {
        let log = TurnLog(database: database)
        let writer = try await log.writer(for: DeviceID(device))
        return try await writer.append(.person, text, continuing: try await log.read())
    }

    /// Another device's lease, claimed over whoever holds it: a hub waking, or a device with no socket.
    fileprivate func claim(_ database: any RecordDatabase, as device: String) async throws -> PrimaryLease {
        let lease = PrimaryLease(database: database, device: DeviceID(device), endpoint: nil,
                                 answers: HolderProbe.isHub(DeviceID(device)), probe: NoSocketProbe(),
                                 sleep: parked)
        guard case .primary = try await lease.acquire() else {
            XCTFail("\(device) should have claimed the lease")
            throw Unexpected()
        }
        return lease
    }

    // MARK: The first read

    /// The transcript is the log's once it has been read: `hasRead` is false until the first
    /// refresh ends, true after it whether the log held anything, and false again after a
    /// sign-out, which empties what the transcript draws.
    func testTheFirstReadIsMarkedAndASignOutClearsIt() async throws {
        let db = InMemoryRecordDatabase()
        try await limb(db, "Anything from Helen?")
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        XCTAssertFalse(harness.hasRead)
        XCTAssertTrue(harness.turns.isEmpty)
        await harness.refresh()
        XCTAssertTrue(harness.hasRead)
        XCTAssertEqual(harness.turns.map(\.text), ["Anything from Helen?"])
        await harness.forget()
        XCTAssertFalse(harness.hasRead)
    }

    /// A sign-out takes the first-run answer with the login: `firstRunAnswered`, and the answer a
    /// build before #386 kept in the person's own words under `firstRunAnswer`, which nothing
    /// reads now but a device that has not signed out since may still hold.
    func testASignOutClearsTheFirstRunAnswerAndTheWordsAnEarlierBuildKept() async throws {
        let standard = UserDefaults.standard
        addTeardownBlock {
            standard.removeObject(forKey: "firstRunAnswered")
            standard.removeObject(forKey: "firstRunAnswer")
        }
        standard.set(true, forKey: "firstRunAnswered")
        standard.set("Call me Sam, and keep it short.", forKey: "firstRunAnswer")
        let harness = harness(InMemoryRecordDatabase(), defaults: makeDefaults(), transport: ScriptedTransport())
        await harness.refresh()
        await harness.forget()
        XCTAssertNil(standard.object(forKey: "firstRunAnswered"), "the answer outlived the sign-out")
        XCTAssertNil(standard.object(forKey: "firstRunAnswer"), "an earlier build's words outlived the sign-out")
    }

    /// A read that threw is not a read: with no connection on a launch over a log that holds
    /// turns, `hasRead` stays false and the transcript empty, so Topo is not placed into a page
    /// about to fill; the first read that gets through marks it and brings the turns.
    func testAFailedFirstReadIsNotARead() async throws {
        let db = InMemoryRecordDatabase()
        try await limb(db, "Anything from Helen?")
        let flaky = ReadFailingDatabase(db)
        await flaky.setFailing(true)
        let harness = harness(flaky, defaults: makeDefaults(), transport: ScriptedTransport())
        let first = await harness.refresh()
        XCTAssertFalse(first)
        XCTAssertFalse(harness.hasRead, "a read that threw was taken for the log")
        XCTAssertTrue(harness.turns.isEmpty)
        // The bar's notice, in the log's own words: the two lines `ChatNotices` holds them to.
        XCTAssertEqual(harness.error, "iCloud is out of reach. Topo will try again.")
        await harness.refresh()
        XCTAssertFalse(harness.hasRead, "a second failure marked it")
        await flaky.setFailing(false)
        let read = await harness.refresh()
        XCTAssertTrue(read)
        XCTAssertTrue(harness.hasRead)
        XCTAssertEqual(harness.turns.map(\.text), ["Anything from Helen?"])
    }

    /// A read in flight across a sign-out, a demotion or a takeover's adoption reads a log that
    /// belonged to what came before: it lands on nothing, and `hasRead` stays as the change left
    /// it, so the first run is not decided from it (`FirstRun.asks`).
    func testAReadInFlightAcrossASignOutOrAnAdoptionIsNotARead() async throws {
        for ending in ["forget", "adopt", "client"] {
            let db = InMemoryRecordDatabase()
            let held = HeldReads(db)
            let harness = harness(held, defaults: makeDefaults(), transport: ScriptedTransport())
            await held.holdNext()
            let read = Task { await harness.refresh() }
            try await eventually("\(ending): the read to be held") { await held.holding }
            switch ending {
            case "forget": await harness.forget()
            case "client": await harness.becomeClient()
            default: harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(), sleep: parked))
            }
            await held.release()
            let answered = await read.value
            XCTAssertFalse(answered, "\(ending): a read from before was answered")
            XCTAssertFalse(harness.hasRead, "\(ending): a read from before was taken for the log")
        }
    }

    /// A read from before a sign-out or an adoption that fails lands on nothing either: one out
    /// of reach does not put the log's failure on the bar, and one that finds no log yet does not
    /// mark the log read.
    func testAReadInFlightAcrossASignOutOrAnAdoptionThatFailsLandsOnNothing() async throws {
        let failures: [(String, any Error)] = [
            ("out of reach", RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet))),
            ("no log yet", RecordDatabaseError.unavailable(underlying: CKError(.zoneNotFound))),
        ]
        for ending in ["forget", "adopt"] {
            for (name, failure) in failures {
                let db = InMemoryRecordDatabase()
                let held = HeldReads(db)
                let harness = harness(held, defaults: makeDefaults(), transport: ScriptedTransport())
                await held.holdNext()
                let read = Task { await harness.refresh() }
                try await eventually("\(ending), \(name): the read to be held") { await held.holding }
                if ending == "forget" {
                    await harness.forget()
                } else {
                    harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(), sleep: parked))
                }
                XCTAssertNil(harness.error, "\(ending), \(name)")
                await held.release(throwing: failure)
                let answered = await read.value
                XCTAssertFalse(answered, "\(ending), \(name): a read from before was answered")
                XCTAssertNil(harness.error, "\(ending), \(name): a read from before put its failure on the bar")
                XCTAssertFalse(harness.hasRead, "\(ending), \(name): a read from before was taken for the log")
            }
        }
    }

    /// What a read from before brings is not drawn: an earlier login's turns stay off the screen a
    /// sign-out cleared, and a read from before an adoption does not draw over a read made since.
    func testAReadInFlightAcrossASignOutOrAnAdoptionDrawsNothing() async throws {
        let db = InMemoryRecordDatabase()
        try await limb(db, "the last login's")
        let held = HeldReads(db)
        let signedOut = harness(held, defaults: makeDefaults(), transport: ScriptedTransport())
        await held.holdNext()
        let before = Task { await signedOut.refresh() }
        try await eventually("the read to be held") { await held.holding }
        await signedOut.forget()
        await held.release()
        _ = await before.value
        XCTAssertEqual(signedOut.turns.map(\.text), [], "a read from before the sign-out drew the last login's turns")

        let adopting = harness(held, defaults: makeDefaults(), transport: ScriptedTransport())
        await held.holdNext(afterReading: true)
        let stale = Task { await adopting.refresh() }
        try await eventually("the read to be held with what it read") { await held.holding }
        adopting.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(), sleep: parked))
        try await limb(db, "said since")
        let fresh = await adopting.refresh()
        XCTAssertTrue(fresh)
        XCTAssertEqual(adopting.turns.map(\.text), ["the last login's", "said since"])
        await held.release()
        _ = await stale.value
        XCTAssertEqual(adopting.turns.map(\.text), ["the last login's", "said since"],
                       "a read from before the adoption drew over the read made since")
        XCTAssertTrue(adopting.hasRead)
    }

    // MARK: The first run

    /// The first-run question is asked over a log that was read and found empty, and never over a
    /// read that failed: a returning person launching with no connection gets the placeholder,
    /// and when a read gets through, their turns, with the question at no point between.
    func testAFailedReadAsksNothingAndTheReadThatFollowsBringsTheTurns() async throws {
        let db = InMemoryRecordDatabase()
        try await limb(db, "Anything from Helen?")
        let flaky = ReadFailingDatabase(db)
        await flaky.setFailing(true)
        let harness = harness(flaky, defaults: makeDefaults(), transport: ScriptedTransport())
        func asks() -> Bool {
            FirstRun.asks(read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting,
                          busy: harness.busy, answered: false)
        }
        XCTAssertFalse(asks(), "asked before any read")
        XCTAssertTrue(ReadingLog.stands(read: harness.hasRead, drawn: false))
        await harness.refresh()
        XCTAssertFalse(asks(), "a read that threw was taken for an empty log")
        XCTAssertTrue(ReadingLog.stands(read: harness.hasRead, drawn: false))
        await flaky.setFailing(false)
        await harness.refresh()
        XCTAssertFalse(asks(), "asked over a log that holds turns")
        XCTAssertFalse(ReadingLog.stands(read: harness.hasRead, drawn: !harness.turns.isEmpty))
    }

    /// The placeholder does not stand for good with iCloud away: every pass of the answering
    /// loop reads again, so the pass after the connection is back is the read that takes it down.
    func testThePlaceholderGoesWhenALaterPassOfTheLoopReads() async throws {
        let db = InMemoryRecordDatabase()
        try await limb(db, "Anything from Helen?")
        let flaky = ReadFailingDatabase(db)
        await flaky.setFailing(true)
        let beats = Beats()
        let phone = harness(flaky, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("Nothing yet."))),
                            pause: { try await beats.pause($0) })
        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes >= 1 }
        XCTAssertFalse(phone.hasRead)
        XCTAssertTrue(ReadingLog.stands(read: phone.hasRead, drawn: !phone.turns.isEmpty))
        await flaky.setFailing(false)
        await phone.wake()
        open.cancel()
        await open.value
        XCTAssertTrue(phone.hasRead, "the loop's next pass did not read the log")
        XCTAssertFalse(ReadingLog.stands(read: phone.hasRead, drawn: !phone.turns.isEmpty))
        XCTAssertEqual(phone.turns.first?.text, "Anything from Helen?")
    }

    /// A new account's log is read as empty, and that is when the question is asked.
    func testAnEmptyLogReadIsWhenTheQuestionIsAsked() async throws {
        let harness = harness(InMemoryRecordDatabase(), defaults: makeDefaults(), transport: ScriptedTransport())
        await harness.refresh()
        XCTAssertTrue(FirstRun.asks(read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting,
                                    busy: harness.busy, answered: false))
    }

    /// A device that read an empty log, was demoted while another answered the question, and takes
    /// primary back in the same process has not read the log as it is now: nothing is asked
    /// until it has, and then the turns are there.
    func testTakingPrimaryBackAsksNothingUntilTheLogIsReadAgain() async throws {
        let db = InMemoryRecordDatabase()
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        await harness.refresh()
        XCTAssertTrue(harness.hasRead)
        await harness.becomeClient()
        let log = TurnLog(database: db)
        try await log.writer(for: DeviceID("other")).append(.person, "the bins", continuing: try await log.read())
        harness.adopt(PrimaryLease(database: db, device: DeviceID("phone"), endpoint: nil, probe: NoSocketProbe()))
        XCTAssertFalse(FirstRun.asks(read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting,
                                     busy: harness.busy, answered: false),
                       "asked over a read made before the takeover")
        await harness.refresh()
        XCTAssertEqual(harness.turns.map(\.text), ["the bins"])
        XCTAssertFalse(FirstRun.asks(read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting,
                                     busy: harness.busy, answered: false))
    }

    /// The answer is the person's first turn, sent as any turn is: on the line under one nonce,
    /// which ends the asking and marks the question answered, and a relaunch that finds it still
    /// waiting does not ask again even with the device's own mark of having answered lost.
    func testTheFirstRunAnswerIsATurnOnTheLine() async throws {
        let db = InMemoryRecordDatabase(), defaults = makeDefaults()
        let harness = harness(db, defaults: defaults, transport: ScriptedTransport())
        await harness.refresh()
        func asks(_ harness: Harness) -> Bool {
            FirstRun.asks(read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting,
                          busy: harness.busy, answered: false)
        }
        XCTAssertTrue(asks(harness))
        harness.willSend("The bins")
        XCTAssertEqual(harness.waiting, ["The bins"])
        XCTAssertFalse(asks(harness), "asked over the answer on the line")
        XCTAssertTrue(FirstRun.answered(asked: true, read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting))
        let relaunched = self.harness(db, defaults: defaults, transport: ScriptedTransport())
        await relaunched.refresh()
        XCTAssertEqual(relaunched.waiting, ["The bins"])
        XCTAssertFalse(asks(relaunched), "asked again over an answer still on the line")
    }

    // MARK: A turn as primary

    func testSendingAsPrimaryWritesThePersonsTurnAndTheReplyAsItsChild() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("Put them out tonight.")))
        let harness = harness(db, defaults: defaults, transport: transport)

        await harness.send("  I forgot the bins  ")

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["I forgot the bins", "Put them out tonight."])
        XCTAssertEqual(turns.map(\.role), [.person, .assistant])
        guard turns.count == 2 else { return XCTFail("expected 2 turns in the log, found \(turns.map(\.text))") }
        XCTAssertEqual(turns[0].ref.device, phone)
        XCTAssertEqual(turns[1].parents, [turns[0].ref], "the reply answers the person's turn")
        XCTAssertEqual(harness.turns.map(\.ref), turns.map(\.ref), "the screen shows what is in the log")
        XCTAssertFalse(harness.busy)
        XCTAssertNil(harness.error)
        XCTAssertNil(harness.status)
        XCTAssertTrue(harness.waiting.isEmpty)
        XCTAssertNil(defaults.data(forKey: "topo.harness.outbox"), "nothing is owed on disk")
        XCTAssertEqual(transport.sent, [["I forgot the bins"]])
        let lease = await db.current(Lease.recordID)
        XCTAssertEqual(Lease(record: try XCTUnwrap(lease))?.holder, phone)
    }

    /// A nonce minted elsewhere (a widget's cue) goes on the line once: again while it is
    /// outstanding is nothing, and again once its turn is in the log is nothing.
    func testWillSendWithNonceDeduplicates() async throws {
        let db = InMemoryRecordDatabase()
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("Out tonight."))))
        await harness.refresh()
        XCTAssertTrue(harness.willSend("widget bins: tapped done", nonce: "N1"))
        XCTAssertTrue(harness.willSend("widget bins: tapped done", nonce: "N1"))
        XCTAssertEqual(harness.owed.map(\.nonce), ["N1"], "outstanding: a second entry for one nonce")
        await harness.retry()
        XCTAssertTrue(harness.said("N1"))
        XCTAssertTrue(harness.willSend("widget bins: tapped done", nonce: "N1"))
        XCTAssertEqual(harness.owed.count, 0, "landed: the nonce went on the line again")
        await harness.retry()
        let people = try await log(db).filter { $0.role == .person }
        XCTAssertEqual(people.map(\.nonce), ["N1"])
    }

    /// The context Topo wears is everything the reply was written over: input and both cache
    /// counts. A cached conversation is mostly cache reads, so input alone would show him a
    /// nearly empty context on a nearly full one.
    func testTheContextOfAReplyCountsItsCacheAndReachesTopo() async throws {
        let db = InMemoryRecordDatabase()
        let cached = #"{"id":"msg","type":"message","model":"claude-haiku-4-5","content":[{"type":"text","text":"Tonight."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"cache_read_input_tokens":90000,"cache_creation_input_tokens":2500,"output_tokens":4}}"#
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, cached)))

        await harness.send("When are the bins?")

        XCTAssertNil(harness.error)
        XCTAssertEqual(harness.context, 92_510)
        let mascot = Mascot(model: "claude-haiku-4-5")
        mascot.harness(model: "claude-haiku-4-5", tokens: harness.context)
        XCTAssertEqual(mascot.state.tokens, 92_510)
    }

    /// A sign-out takes the last reply's context with it. The app keeps one `Mascot` across logins
    /// and the chat hands it the harness's context as it appears, so a context left behind is the
    /// last person's load worn by the next one until their first reply.
    func testASignOutTakesTheContextAndTopoWearsNone() async throws {
        let db = InMemoryRecordDatabase()
        let full = #"{"id":"msg","type":"message","model":"claude-haiku-4-5","content":[{"type":"text","text":"Tonight."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"cache_read_input_tokens":259000,"cache_creation_input_tokens":0,"output_tokens":4}}"#
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, full)))
        let mascot = Mascot(model: "claude-haiku-4-5")

        await harness.send("When are the bins?")
        mascot.harness(model: "claude-haiku-4-5", tokens: harness.context)
        XCTAssertEqual(mascot.state.tokens, 259_010)

        await harness.forget()
        XCTAssertNil(harness.context, "the last login's context outlived the sign-out")
        // The next sign-in's chat appears and hands Topo what the harness has.
        mascot.harness(model: "claude-haiku-4-5", tokens: harness.context)
        XCTAssertEqual(mascot.state.tokens, 0, "Topo wore the last login's load after a sign-out")
    }

    // MARK: A turn open

    /// A turn is open from its first step, while iCloud is still being reached and the guest has
    /// been told nothing, through the wait on the model with no word from it, until the reply is
    /// in the log; Topo, following the harness, is at work for all of it and idle once it is
    /// over. Nothing is drawn here: he hears of the turn from the harness itself.
    func testATurnIsOpenFromItsFirstStepUntilItsReplyAndTopoIsNotIdleMeanwhile() async throws {
        let db = InMemoryRecordDatabase()
        let seen = Seen()
        let mascot = Mascot(model: "claude-haiku-4-5")
        let reaching = Answers(), posedReaching = Answers(), asking = Answers(), posedAsking = Answers()
        let pose: @Sendable () async -> Bool = {
            // The change reaches him a hop behind the harness.
            for _ in 0..<200 {
                if await MainActor.run(body: { mascot.state.input.activity == "thinking" }) { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }
        let transport = ScriptedTransport((200, reply("Tonight.")))
        transport.duringRequest = {
            // The model has the turn and has said nothing.
            await asking.set(await MainActor.run { seen.harness?.turnOpen ?? false })
            await posedAsking.set(await pose())
        }
        let harness = harness(db, defaults: makeDefaults(), transport: transport, ensureZone: {
            await reaching.set(await MainActor.run { seen.harness?.turnOpen ?? false })
            await posedReaching.set(await pose())
        })
        seen.harness = harness
        mascot.follow(harness)
        XCTAssertFalse(harness.turnOpen)
        XCTAssertEqual(mascot.state.input.activity, "idle")

        await harness.send("When are the bins?")

        let (wasReaching, wasAsking) = await (reaching.value, asking.value)
        let (topoReaching, topoAsking) = await (posedReaching.value, posedAsking.value)
        XCTAssertEqual(wasReaching, true, "no turn was open while iCloud was being reached")
        XCTAssertEqual(topoReaching, true, "Topo was idle while iCloud was being reached")
        XCTAssertEqual(wasAsking, true, "no turn was open while the model had it")
        XCTAssertEqual(topoAsking, true, "Topo was idle with the turn waiting on the model")
        XCTAssertFalse(harness.turnOpen, "the turn stayed open after its reply")
        try await eventually("Topo idle after the reply") { mascot.state.input.activity == "idle" }
    }

    /// A turn is on its way, for a press released behind it to bleep (`Speaker.sounded(release:)`),
    /// while its words are on the line and after the log has them, through the wait on the model,
    /// until its reply is shown — and not through the memory's pass after it, where its words
    /// are still on the line.
    func testATurnIsOnItsWayFromTheLineUntilItsReply() async throws {
        let db = InMemoryRecordDatabase()
        let seen = Seen()
        let asking = Answers(), passing = Answers()
        let transport = ScriptedTransport((200, reply("Tonight.")))
        transport.duringRequest = {
            await asking.set(await MainActor.run { seen.harness?.turnOnItsWay ?? false })
        }
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        seen.harness = harness
        harness.onPass = { await passing.set(harness.turnOnItsWay) }
        XCTAssertFalse(harness.turnOnItsWay)
        _ = harness.willSend("When are the bins?")
        XCTAssertTrue(harness.turnOnItsWay, "words on the line were not on their way")

        await harness.retry()

        let wasAsking = await asking.value
        XCTAssertEqual(wasAsking, true, "the turn was not on its way while the model had it")
        let wasPassing = await passing.value
        XCTAssertEqual(wasPassing, false, "the turn was still on its way with its reply shown")
        let turns = try await log(db).map(\.text)
        XCTAssertEqual(turns, ["When are the bins?", "Tonight."])
        XCTAssertFalse(harness.turnOnItsWay, "the turn was still on its way after its reply")
        XCTAssertFalse(harness.turnOpen)
    }

    /// A second turn, sent over the runner the first one made, is open before any of its steps
    /// has said where it is: here while a debug launch holds the reply, which is before the
    /// runner is asked anything.
    func testALaterTurnIsOpenBeforeItsFirstStep() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("One.")), (200, reply("Two.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let mascot = Mascot(model: "claude-haiku-4-5")
        mascot.follow(harness)
        await harness.send("one")
        XCTAssertFalse(harness.turnOpen)

        setenv(DebugRun.replyDelayVariable, "0.5", 1)
        defer { unsetenv(DebugRun.replyDelayVariable) }
        let second = Task { await harness.send("two") }
        try await eventually("the second turn open with no step taken") { harness.turnOpen && harness.status == nil }
        XCTAssertEqual(transport.sent.count, 1, "the model already had the second turn")
        try await eventually("Topo at work for it") { mascot.state.input.activity == "thinking" }
        await second.value
        XCTAssertFalse(harness.turnOpen)
        let turns = try await log(db).map(\.text)
        XCTAssertEqual(turns, ["one", "One.", "two", "Two."])
    }

    /// A turn whose reply failed is closed as the failure is put up, before the reads that
    /// follow it: no turn is open while the chat is told the turn failed.
    func testATurnWhoseReplyFailedIsClosedBeforeTheReadsThatFollow() async throws {
        let db = InMemoryRecordDatabase()
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((500, "{}")))
        var openWhenFailed: Bool?
        harness.onTurnFailed = { [weak harness] _ in openWhenFailed = harness?.turnOpen }
        await harness.send("When are the bins?")
        XCTAssertNotNil(harness.error)
        XCTAssertEqual(openWhenFailed, false, "the turn was still open as its failure was told")
        XCTAssertFalse(harness.turnOpen)
    }

    /// A turn that never reached the log is not open either: the line has stopped, and nothing
    /// is waiting on a model.
    func testATurnThatFailedIsNotOpen() async throws {
        let db = InMemoryRecordDatabase()
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("never"))),
                              ensureZone: { throw Unexpected() })
        var openWhenFailed: Bool?
        harness.onTurnFailed = { [weak harness] _ in openWhenFailed = harness?.turnOpen }
        await harness.send("When are the bins?")
        XCTAssertNotNil(harness.error)
        XCTAssertTrue(harness.hasWaiting)
        XCTAssertEqual(openWhenFailed, false)
        XCTAssertFalse(harness.turnOpen)
    }

    /// A failure for the person is told as one (`onTurnFailure`), once, before the turn is told
    /// over (`onTurnFailed`), on the attempt's own catch: a zone that cannot be made.
    func testAnAttemptThatThrowsTellsTheFailureOnceBeforeTheTurnIsOver() async throws {
        let db = InMemoryRecordDatabase()
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("never"))),
                              ensureZone: { throw Unexpected() })
        let told = Said()
        harness.onTurnFailure = { told.add("failure \($0)") }
        harness.onTurnFailed = { told.add("over \($0)") }
        let nonce = harness.willSend("When are the bins?")
        await harness.retry()
        XCTAssertNotNil(harness.error)
        XCTAssertEqual(told.texts, ["failure \(nonce)", "over \(nonce)"])
    }

    /// The same of a turn this device is not primary for, whose words could not be saved into
    /// the log: the phone answered once as primary, yielded to the hub's claim, and its next
    /// turn's words are refused by the store. No model was asked for it, and the failure is the
    /// person's.
    func testALimbsTurnWhoseWordsCannotBeSavedTellsTheFailureOnceBeforeTheTurnIsOver() async throws {
        let db = InMemoryRecordDatabase()
        let refusing = RefusingSaves(db)
        let transport = ScriptedTransport((200, reply("one back")))
        let harness = harness(refusing, defaults: makeDefaults(), transport: transport)
        await harness.send("one")
        _ = try await claim(db, as: "hub")
        let told = Said()
        harness.onTurnFailure = { told.add("failure \($0)") }
        harness.onTurnFailed = { told.add("over \($0)") }
        await refusing.refuse()
        let nonce = harness.willSend("two")
        await harness.retry()
        XCTAssertEqual(transport.sent.count, 1, "a device that is not primary asked the model")
        XCTAssertNotNil(harness.error)
        XCTAssertEqual(told.texts, ["failure \(nonce)", "over \(nonce)"])
        XCTAssertNil(harness.info, "the refused words were said saved for the hub")
        let turns = try await log(db).map(\.text)
        XCTAssertEqual(turns, ["one", "one back"], "the refused words reached the log after all")
    }

    /// A new phone: the zone's feed has answered nothing, and the conversation's end is drawn, a
    /// turn is saved and answered, and the guest is told the last turns and none of the rest as
    /// news once the whole log is in.
    func testANewPhoneAnswersBeforeItsHistoryIsIn() async throws {
        let db = InMemoryRecordDatabase()
        let log = TurnLog(database: db)
        let writer = try await log.writer(for: DeviceID("ios-earlier"))
        var last: [TurnRef] = []
        for n in 1...200 {
            last = [try await writer.append(n % 2 == 1 ? .person : .assistant, "line \(n).", parents: last).ref]
        }
        let slow = UnansweredFeed(db)
        addTeardownBlock { slow.open() }
        let transport = ScriptedTransport((200, reply("here")), (200, reply("still here")))
        let defaults = makeDefaults()
        let harness = Harness(database: slow, device: phone, ensureZone: {}, defaults: defaults,
                              brain: brain(transport, device: phone, defaults: defaults), leaseSleep: parked,
                              pause: { _ in throw CancellationError() }, readPatience: .milliseconds(50))
        let read = await harness.refresh()
        XCTAssertTrue(read)
        XCTAssertTrue(harness.hasRead)
        XCTAssertEqual(harness.turns.count, 45)
        XCTAssertEqual(harness.turns.last?.text, "line 200.")
        XCTAssertEqual(harness.notice, TranscriptStore.earlierComing)
        // The memory's pass lists the zone too, so it waits as long as the feed does.
        harness.onPass = { _ = try? await slow.records(ofType: Note.recordType) }

        await harness.send("are you there")
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["are you there", "here"])
        XCTAssertNil(harness.error)
        let first = try XCTUnwrap(transport.sent.first).joined()
        XCTAssertTrue(first.contains("line 200."), "the guest was not told the conversation so far")
        XCTAssertFalse(first.contains("line 100."), "the guest was told more than a new session is")

        slow.open()
        try await eventually("the whole log read") {
            await harness.refresh()
            return harness.turns.count == 202
        }
        XCTAssertNil(harness.notice)
        await harness.send("and now")
        let second = try XCTUnwrap(transport.sent.last).joined()
        XCTAssertEqual(transport.sent.count, 2)
        XCTAssertFalse(second.contains("line 100."), "the history was told as news once it was in")
        XCTAssertEqual(harness.turns.last?.text, "still here")
        // Read whole once, the transcript never goes back to its end alone.
        XCTAssertEqual(harness.turns.count, 204)
    }

    /// Where the log's end does not show whether an old turn was ever answered, what is said waits
    /// for the rest of the log, as it does on a phone that reads no end, and does not fail.
    func testWordsSaidOverAnUnsureEndWaitForTheHistory() async throws {
        let db = InMemoryRecordDatabase()
        let log = TurnLog(database: db)
        let old = try await log.writer(for: DeviceID("ios-old")), writer = try await log.writer(for: DeviceID("ios-earlier"))
        let left = try await old.append(.person, "left unanswered", parents: [], at: Date(timeIntervalSinceNow: -9_000_000))
        var last: [TurnRef] = []
        for n in 1...600 {
            last = [try await writer.append(n % 2 == 1 ? .person : .assistant, "line \(n).", parents: last).ref]
        }
        let slow = UnansweredFeed(db)
        addTeardownBlock { slow.open() }
        let defaults = makeDefaults()
        let harness = Harness(database: slow, device: phone, ensureZone: {}, defaults: defaults,
                              brain: brain(ScriptedTransport((200, reply("here"))), device: phone, defaults: defaults), leaseSleep: parked,
                              pause: { _ in throw CancellationError() }, readPatience: .milliseconds(50))
        let sending = Task { await harness.send("are you there") }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertNil(harness.error)
        let before = try await log.read()
        XCTAssertFalse(before.turns.values.contains { $0.text == "are you there" })
        slow.open()
        await sending.value
        XCTAssertNil(harness.error)
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["are you there", "here"])
        let after = try await log.read()
        XCTAssertFalse(after.heads.contains(left.ref), "the turn left unanswered was passed over")
    }

    /// A sign-out during a turn closes it.
    func testASignOutClosesAnOpenTurn() async throws {
        let db = InMemoryRecordDatabase()
        let seen = Seen()
        let transport = ScriptedTransport((200, reply("never")))
        transport.duringRequest = { await seen.harness?.forget() }
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        seen.harness = harness
        let mascot = Mascot(model: "claude-haiku-4-5")
        mascot.follow(harness)
        await harness.send("When are the bins?")
        XCTAssertFalse(harness.turnOpen)
        try await eventually("Topo idle after the sign-out") { mascot.state.input.activity == "idle" }
    }

    /// A sign-out while the loop asks the brain whether there is anything to do ends the loop
    /// there: the pass would be the next login's, on a log the sign-out has left.
    func testASignOutAsTheLoopLooksForWorkStartsNoPass() async throws {
        let db = InMemoryRecordDatabase()
        try await limb(db, "When are the bins?")
        let seen = Seen(), asked = LockedBox(0)
        let harness = Harness(database: db, device: phone, ensureZone: {}, defaults: makeDefaults(),
                              brain: SignsOutWhenAsked(asked: asked) { await seen.harness?.forget() },
                              leaseSleep: parked, pause: { _ in throw CancellationError() }, now: PrimaryLease.continuousUptime)
        seen.harness = harness
        await harness.answering(every: .seconds(5))
        XCTAssertEqual(asked.with { $0 }, 0, "a pass ran after the sign-out")
        let turns = try await log(db).map(\.text)
        XCTAssertEqual(turns, ["When are the bins?"])
    }

    /// With a runner there and nothing of the person's waiting, the loop's next pass writes what the
    /// brain has said unasked since the last.
    func testTheLoopWritesWhatTheBrainSaysUnasked() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats(), brain = SaysUnasked()
        try await limb(db, "make me a tracker")
        let log = TurnLog(database: db)
        _ = try await log.writer(for: DeviceID("pad")).append(.assistant, "It's under way.", continuing: try await log.read())
        let harness = Harness(database: db, device: phone, ensureZone: {}, defaults: makeDefaults(), brain: brain,
                              leaseSleep: parked, pause: { try await beats.pause($0) }, now: PrimaryLease.continuousUptime)
        let loop = Task { await harness.answering(every: .seconds(5)) }
        defer { loop.cancel() }
        // The first makes the runner; the second finds nothing to do.
        try await eventually("the first pass") { await beats.passes == 1 }
        await beats.tick()
        try await eventually("the second pass") { await beats.passes == 2 }
        brain.says.with { $0 = UnaskedWords(nonce: "unasked/m1", text: "Your tracker is ready.") }
        await beats.tick()
        try await eventually("the pass that says it") { await beats.passes == 3 }
        let turns = try await self.log(db).map(\.text)
        XCTAssertEqual(turns, ["make me a tracker", "It's under way.", "Your tracker is ready."])
        XCTAssertNil(brain.says.with { $0 })
    }

    // MARK: A failed model call

    func testAFailedModelCallLeavesTheTurnInTheLogAndTheNextPassAnswersItOnce() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let transport = ScriptedTransport(
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            (200, reply("Here now.")))
        let harness = harness(db, defaults: defaults, transport: transport)

        await harness.send("bins?")

        let read1 = try await log(db).map(\.text)
        XCTAssertEqual(read1, ["bins?"], "the words are in the log without a reply")
        XCTAssertEqual(harness.error, failureShown("Overloaded"))
        XCTAssertTrue(harness.waiting.isEmpty, "a turn in the log is settled: sending it again would be a second turn")
        XCTAssertFalse(harness.hasWaiting)
        XCTAssertNil(defaults.data(forKey: "topo.harness.outbox"))

        await harness.answerPending()
        let answered = try await log(db)
        XCTAssertEqual(answered.map(\.text), ["bins?", "Here now."])
        guard answered.count == 2 else { return XCTFail("expected 2 turns in the log, found \(answered.map(\.text))") }
        XCTAssertEqual(answered[1].parents, [answered[0].ref])
        XCTAssertNil(harness.error, "an answer clears the failure")
        XCTAssertEqual(harness.turns.map(\.text), ["bins?", "Here now."])

        await harness.answerPending()
        let read2 = try await log(db).map(\.text)
        XCTAssertEqual(read2, ["bins?", "Here now."], "one reply, not two")
        XCTAssertEqual(transport.sent, [["bins?"], ["bins?"]], "the second pass found nothing to answer")
    }

    // MARK: A turn that did not reach the log

    func testATurnWhoseWriteWasNotAcknowledgedIsKeptAndItsRetryWritesItOnce() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("Calling.")))
        let harness = harness(db, defaults: defaults, transport: transport)
        await db.loseAcknowledgementOfNextTurn()

        await harness.send("call Helen")

        let read3 = try await log(db.wrapped).map(\.text)
        XCTAssertEqual(read3, ["call Helen"], "the write committed")
        XCTAssertEqual(harness.waiting, ["call Helen"], "but the harness does not know it did, so it is still owed")
        XCTAssertTrue(harness.hasWaiting)
        XCTAssertNotNil(harness.error)
        XCTAssertTrue(transport.sent.isEmpty, "no model call for a turn not known to be in the log")

        await harness.retry()

        let read4 = try await log(db.wrapped).map(\.text)
        XCTAssertEqual(read4, ["call Helen", "Calling."], "one person turn, one reply")
        XCTAssertTrue(harness.waiting.isEmpty)
        XCTAssertNil(harness.error)
        XCTAssertEqual(transport.sent, [["call Helen"]], "the model heard the words once")
    }

    func testWordsSaidBehindAStoppedTurnWaitInOrder() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let zone = Switch()
        await zone.set(false)
        let transport = ScriptedTransport((200, reply("one")), (200, reply("two")))
        let harness = harness(db, defaults: defaults, transport: transport, ensureZone: {
            guard await zone.isOn else { throw RecordDatabaseError.unavailable(underlying: Unexpected()) }
        })

        await harness.send("call Helen")
        await harness.send("and book the flights")
        XCTAssertEqual(harness.waiting, ["call Helen", "and book the flights"])
        let read5 = try await log(db).isEmpty
        XCTAssertTrue(read5)

        await zone.set(true)
        await harness.retry()

        let read6 = try await log(db).map(\.text)
        XCTAssertEqual(read6, ["call Helen", "one", "and book the flights", "two"])
        XCTAssertTrue(harness.waiting.isEmpty)
    }

    // MARK: Relaunch

    func testARelaunchRecoversATurnThatCommittedWithoutWritingItTwice() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        await db.loseAcknowledgementOfNextTurn()
        let before = harness(db, defaults: defaults, transport: ScriptedTransport())
        await before.send("call Helen")
        XCTAssertEqual(before.waiting, ["call Helen"])

        // The app goes away; a new harness starts over the same disk and the same log.
        let transport = ScriptedTransport((200, reply("Calling.")))
        let relaunched = harness(db, defaults: defaults, transport: transport)
        XCTAssertEqual(relaunched.waiting, ["call Helen"], "the unsettled turn survived the launch")
        XCTAssertTrue(relaunched.hasWaiting)

        await relaunched.retry()

        let turns = try await log(db.wrapped)
        XCTAssertEqual(turns.map(\.text), ["call Helen", "Calling."], "the retry found the committed turn")
        guard turns.count == 2 else { return XCTFail("expected 2 turns in the log, found \(turns.map(\.text))") }
        XCTAssertEqual(turns[1].parents, [turns[0].ref])
        XCTAssertTrue(relaunched.waiting.isEmpty)
        XCTAssertNil(defaults.data(forKey: "topo.harness.outbox"))
        XCTAssertEqual(transport.sent, [["call Helen"]])
    }

    /// #371: a reinstalled phone keeps its name and nothing else, so its harness starts with no
    /// outbox and a new guest beside a log that already holds its turns. It writes after them.
    func testAHarnessMadeNewUnderANameWithTurnsInTheLogAppendsAfterThem() async throws {
        let db = InMemoryRecordDatabase()
        let before = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("Out tonight."))))
        await before.send("the bins")
        let earlier = try await log(db)
        XCTAssertEqual(earlier.count, 2)

        // The app is deleted and installed again: new defaults, so a new guest home and no outbox.
        let reinstalled = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("Calling."))))
        await reinstalled.send("call Helen")

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["the bins", "Out tonight.", "call Helen", "Calling."])
        XCTAssertTrue(turns.allSatisfy { $0.ref.device == phone })
        let sequences = turns.map(\.ref.sequence)
        XCTAssertEqual(Set(sequences).count, sequences.count, "a sequence number written twice")
        let latest = try XCTUnwrap(earlier.map(\.ref.sequence).max())
        XCTAssertTrue(turns.dropFirst(2).allSatisfy { $0.ref.sequence > latest }, "the new turns come after the old")
    }

    func testARelaunchSendsATurnThatNeverReachedTheLog() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let offline = harness(db, defaults: defaults, transport: ScriptedTransport(),
                              ensureZone: { throw RecordDatabaseError.unavailable(underlying: Unexpected()) })
        await offline.send("water the plants")
        XCTAssertEqual(offline.waiting, ["water the plants"])
        let read7 = try await log(db).isEmpty
        XCTAssertTrue(read7)

        let transport = ScriptedTransport((200, reply("Done.")))
        let relaunched = harness(db, defaults: defaults, transport: transport)
        await relaunched.retry()

        let read8 = try await log(db).map(\.text)
        XCTAssertEqual(read8, ["water the plants", "Done."])
        XCTAssertTrue(relaunched.waiting.isEmpty)
    }

    func testARelaunchAfterASettledTurnOwesNothing() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let first = ScriptedTransport((500, "{}"))
        await harness(db, defaults: defaults, transport: first).send("bins?")
        let read9 = try await log(db).map(\.text)
        XCTAssertEqual(read9, ["bins?"])

        let transport = ScriptedTransport((200, reply("Tonight.")))
        let relaunched = harness(db, defaults: defaults, transport: transport)
        XCTAssertTrue(relaunched.waiting.isEmpty, "a turn known to be in the log is not carried across the launch")
        await relaunched.retry()
        let read10 = try await log(db).map(\.text)
        XCTAssertEqual(read10, ["bins?"], "and the retry writes nothing")
        XCTAssertTrue(transport.sent.isEmpty)

        // The reply it is owed comes from the answering pass, once.
        await relaunched.answerPending()
        let read11 = try await log(db).map(\.text)
        XCTAssertEqual(read11, ["bins?", "Tonight."])
    }

    // MARK: The row at the end of the transcript

    /// The row draws the turn it holds until that turn is in the log. A write that never reached
    /// the log leaves the words owed under their own nonce, so the row stays in flight, the
    /// harness sends them again from the outbox, and the way back is offered.
    func testAWriteThatNeverReachedTheLogLeavesOneOutboxEntryAndTheRowInFlight() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let zone = Switch()
        await zone.set(false)
        let harness = harness(db, defaults: defaults, transport: ScriptedTransport(), ensureZone: {
            guard await zone.isOn else { throw RecordDatabaseError.unavailable(underlying: Unexpected()) }
        })

        let nonce = harness.willSend("water the plants")
        await harness.retry()

        let turns = try await log(db)
        XCTAssertTrue(turns.isEmpty, "nothing reached the log: \(turns.map(\.text))")
        XCTAssertEqual(harness.waiting, ["water the plants"], "one entry on the line, not two")
        XCTAssertFalse(harness.said(nonce), "the row is in flight: the turn is not in the log")
        XCTAssertTrue(harness.canWithdraw(nonce), "the words can be taken back off a stopped line")

        // And the line's own way forward still works: the same words, the same nonce, one turn.
        await zone.set(true)
        await harness.retry()
        let sent = try await log(db).map(\.text)
        XCTAssertEqual(sent, ["water the plants"])
        XCTAssertTrue(harness.said(nonce))
        XCTAssertTrue(harness.waiting.isEmpty)
    }

    /// Taking the words back and saying them again is one turn under one nonce: the entry the
    /// first send made is off the line before the second is put on it.
    func testTakingBackATurnThatNeverLandedMakesTheResendOneTurn() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let zone = Switch()
        await zone.set(false)
        let transport = ScriptedTransport((200, reply("Done.")))
        let harness = harness(db, defaults: defaults, transport: transport, ensureZone: {
            guard await zone.isOn else { throw RecordDatabaseError.unavailable(underlying: Unexpected()) }
        })

        let first = harness.willSend("water the plans")
        await harness.retry()
        XCTAssertEqual(harness.waiting, ["water the plans"])

        let taken = await harness.withdraw(first)
        XCTAssertTrue(taken, "the words were not taken back")
        XCTAssertTrue(harness.waiting.isEmpty, "the entry is still on the line")
        XCTAssertNil(defaults.data(forKey: "topo.harness.outbox"), "and still on disk")
        XCTAssertFalse(harness.canWithdraw(first), "there is nothing left to take back")

        // The words, changed, said again: a second nonce, and the first one sends nothing.
        await zone.set(true)
        let second = harness.willSend("water the plants")
        XCTAssertNotEqual(second, first)
        await harness.retry()

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["water the plants", "Done."], "one turn, not two")
        XCTAssertEqual(turns.filter { $0.role == .person }.count, 1)
        XCTAssertTrue(harness.said(second))
        XCTAssertFalse(harness.said(first), "the withdrawn nonce wrote a turn of its own")
        XCTAssertEqual(transport.sent, [["water the plants"]], "the model heard the words once")
        XCTAssertTrue(harness.waiting.isEmpty)
    }

    /// The write committed and the acknowledgement was lost. The read that follows the failure
    /// finds the turn, so the row clears on it: the words are said, whatever this device is still
    /// owed on disk, and what is left is the reply, which the retry brings under the same nonce.
    func testALostAcknowledgementIsFoundByTheReadAfterItAndClearsTheRow() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("Calling.")))
        let harness = harness(db, defaults: defaults, transport: transport)
        await db.loseAcknowledgementOfNextTurn()

        let row = NextTurn()
        row.text = "call Helen"
        let nonce = try XCTUnwrap(row.send(via: harness))
        await harness.retry()

        XCTAssertEqual(harness.waiting, ["call Helen"], "the turn is still owed on this device")
        XCTAssertTrue(harness.said(nonce), "the read after the failure found the committed turn")
        XCTAssertFalse(row.canWithdraw(in: harness), "so there is nothing to take back")
        XCTAssertFalse(row.sending(in: harness), "the row is still drawing a turn that is in the log")
        XCTAssertTrue(row.clearIfLanded(in: harness), "the row kept the words of a turn that landed")
        XCTAssertEqual(row.text, "", "the words stayed in the row")
        XCTAssertNil(row.sent, "the row is still holding the turn")

        await harness.retry()
        let turns = try await log(db.wrapped)
        XCTAssertEqual(turns.map(\.text), ["call Helen", "Calling."], "one person's turn, one reply")
        XCTAssertEqual(turns.filter { $0.role == .person }.count, 1)
        XCTAssertEqual(transport.sent, [["call Helen"]])
        XCTAssertTrue(harness.waiting.isEmpty)
    }

    /// The same lost acknowledgement, with the read after it lost too: this device has every
    /// reason to believe the words never landed, and the row offers the way back. The withdrawal
    /// asks the log itself, and that is what refuses it — the entry stays, so the retry goes
    /// under the nonce the turn already carries and writes nothing twice.
    func testTakingBackIsRefusedByTheLogItselfWhenTheTurnIsAlreadyThere() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("Calling.")))
        let harness = harness(db, defaults: defaults, transport: transport)
        await db.goDarkAfterTheNextTurn()

        let nonce = harness.willSend("call Helen")
        await harness.retry()
        XCTAssertEqual(harness.waiting, ["call Helen"])
        XCTAssertFalse(harness.said(nonce), "nothing this device could read said the turn had landed")
        XCTAssertTrue(harness.canWithdraw(nonce), "so the row offers the way back")

        await db.refuseReads(false)
        let taken = await harness.withdraw(nonce)
        XCTAssertFalse(taken, "the words were taken back although they are in the log")
        XCTAssertTrue(harness.said(nonce), "asking the log is what found the turn, and the row clears")
        XCTAssertEqual(harness.waiting, ["call Helen"], "the entry stays, so the retry is under this nonce")
        XCTAssertFalse(harness.canWithdraw(nonce), "and the way back is gone")

        await harness.retry()
        let turns = try await log(db.wrapped)
        XCTAssertEqual(turns.map(\.text), ["call Helen", "Calling."], "one person's turn, one reply")
        XCTAssertEqual(turns.filter { $0.role == .person }.count, 1)
        XCTAssertEqual(transport.sent, [["call Helen"]], "the model heard the words once")
    }

    /// A read that failed is not an answer either: the words stay owed under their own nonce and
    /// the line's own retry is what sends them, so nothing is taken back on what this device
    /// merely hopes is true.
    func testTakingBackIsRefusedWhenTheLogCannotBeRead() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults, transport: ScriptedTransport(),
                              ensureZone: { throw RecordDatabaseError.unavailable(underlying: Unexpected()) })

        let nonce = harness.willSend("water the plants")
        await harness.retry()
        XCTAssertEqual(harness.waiting, ["water the plants"])

        await db.refuseReads(true)
        let taken = await harness.withdraw(nonce)
        XCTAssertFalse(taken, "the words were taken back on a log nobody could read")
        XCTAssertEqual(harness.waiting, ["water the plants"], "and they are still owed")
        XCTAssertNotNil(harness.error)
    }

    /// An attempt is a write that may be landing as the way back is asked for, so it is not
    /// offered while one is running. The moment that matters is the one before the turn is
    /// written — the zone, the lease, the read — where the words are owed and no turn of theirs
    /// is in the log yet, and that is where this asks.
    func testTakingBackIsNotOfferedWhileAnAttemptIsInFlight() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("Tonight.")))
        let probe = Probe()
        let answer = Answers()
        let harness = harness(db, defaults: defaults, transport: transport,
                              ensureZone: { await answer.set(await MainActor.run { probe.ask() }) })
        let nonce = harness.willSend("bins?")
        probe.set { harness.canWithdraw(nonce) }
        XCTAssertTrue(harness.canWithdraw(nonce), "the words are owed and nothing is attempting them")

        await harness.retry()

        let offered = await answer.value
        XCTAssertEqual(offered, false, "the way back was offered while the turn was being written")
        let answered = try await log(db).map(\.text)
        XCTAssertEqual(answered, ["bins?", "Tonight."])
    }

    // MARK: The margin beside a turn on its way

    /// A turn that stopped the line is drawn as failed, with a resend in its margin and no
    /// spinner; what waits behind it offers a cancel. The resend sends the same words under the
    /// same nonce, and they land as one turn.
    func testATurnThatStoppedTheLineOffersAResendAndTheTurnsBehindItACancel() async throws {
        let db = InMemoryRecordDatabase()
        let zone = Switch()
        await zone.set(false)
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("Done.")), (200, reply("And done."))),
                              ensureZone: { guard await zone.isOn else { throw RecordDatabaseError.unavailable(underlying: Unexpected()) } })

        let first = harness.willSend("water the plants")
        let second = harness.willSend("and the ferns")
        XCTAssertEqual(harness.margin(first), .cancel, "words not yet attempted cannot be taken back")
        await harness.retry()

        XCTAssertEqual(harness.margin(first), .resend, "the turn that stopped the line is not drawn as failed")
        XCTAssertTrue(harness.stoppedOnFailure(first))
        XCTAssertEqual(harness.margin(second), .cancel, "the turn waiting behind it offers no cancel")
        XCTAssertFalse(harness.stoppedOnFailure(second), "a turn never attempted is drawn as failed")

        await zone.set(true)
        await harness.retry()
        let turns = try await log(db)
        XCTAssertEqual(turns.filter { $0.role == .person }.map(\.text), ["water the plants", "and the ferns"], "the resend made other turns than the two said")
        XCTAssertTrue(harness.said(first) && harness.said(second), "the resend went under other nonces")
        XCTAssertFalse(harness.stoppedOnFailure(first))
    }

    /// A turn queued behind one whose attempt is running can be cancelled: nothing is writing
    /// it, so it comes off the line and is never sent, while the attempt on the head goes on. The
    /// head itself is the spinner's, and cannot be taken back while its attempt runs.
    func testATurnQueuedBehindAnAttemptInFlightIsCancelledAndNeverSent() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("Tonight.")), (200, reply("EXTRA")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let head = harness.willSend("bins?")
        let queued = harness.willSend("and the recycling")

        let seen = Margins()
        transport.duringRequest = {
            guard await seen.first() else { return }
            await seen.note(head: await MainActor.run { harness.margin(head) },
                            queued: await MainActor.run { harness.margin(queued) },
                            headWithdrawable: await MainActor.run { harness.canWithdraw(head) })
            await seen.took(await harness.withdraw(queued, unsent: true))
        }
        await harness.retry()

        let margins = await seen.value
        XCTAssertEqual(margins?.head, .sending, "the turn being attempted is not the spinner's")
        XCTAssertEqual(margins?.queued, .cancel, "the turn waiting behind the attempt offers no cancel")
        let took = await seen.taken
        XCTAssertEqual(took, true, "the queued turn was not taken back")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["bins?", "Tonight."], "the cancelled turn was sent")
        XCTAssertTrue(harness.waiting.isEmpty, "the cancelled turn is still on the line")
        XCTAssertFalse(transport.sent.contains { $0.contains("and the recycling") }, "the model heard the cancelled words")
    }

    /// An attempt that begins while a withdrawal reads the log refuses the withdrawal, whatever
    /// the log said: the read predates the attempt's write. Here the attempt writes the turn and
    /// loses its acknowledgement with the log gone dark, so nothing after the held read can see
    /// the turn either, and only the count of attempts keeps the words owed.
    func testAnAttemptBegunWhileAWithdrawalReadsRefusesIt() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let transport = ScriptedTransport((200, reply("Calling.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let nonce = harness.willSend("call Helen")
        XCTAssertTrue(harness.canWithdraw(nonce))

        await db.holdNextRead()
        let withdrawal = Task { await harness.withdraw(nonce) }
        try await eventually("the withdrawal's read is held") { await db.readHeld }
        await db.goDarkAfterTheNextTurn()
        await harness.retry()
        XCTAssertEqual(harness.waiting, ["call Helen"], "the attempt did not stop the line")
        XCTAssertFalse(harness.said(nonce), "nothing this device could read said the turn had landed")

        await db.releaseRead()
        let taken = await withdrawal.value
        XCTAssertFalse(taken, "words were taken back on a read made before their attempt began")
        XCTAssertEqual(harness.waiting, ["call Helen"], "the entry left the line, so its retry would be a second turn")

        await db.refuseReads(false)
        await harness.retry()
        let turns = try await log(db.wrapped)
        XCTAssertEqual(turns.filter { $0.role == .person }.count, 1, "one person's turn: \(turns.map(\.text))")
    }

    /// A withdrawal whose caller has moved on to other words while the log was read refuses:
    /// the row that took up a spoken turn over the one it held does not lose that turn's words,
    /// and the words it held stay on the line.
    func testAWithdrawalRefusesOnceItsCallerHoldsOtherWords() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let row = NextTurn()
        row.text = "water the plans"
        let first = try XCTUnwrap(row.send(via: harness))

        await db.holdNextRead()
        let edit = Task { await row.withdraw(via: harness) }
        try await eventually("the withdrawal's read is held") { await db.readHeld }
        let spoken = try XCTUnwrap(row.send(heard: "and the ferns", via: harness))
        await db.releaseRead()
        let taken = await edit.value

        XCTAssertNil(taken, "the row's way back took words it no longer held")
        XCTAssertEqual(harness.owed.map(\.nonce), [first, spoken], "words came off the line under a row holding others")
        XCTAssertEqual(row.sent, spoken, "the row let go of the turn it took up")
        XCTAssertEqual(row.text, "and the ferns")
    }

    /// A queued turn's cancel with its own `while` answering false is refused at the last check,
    /// whatever the log said: the words stay owed under their nonce.
    func testACancelWhoseCallerSaysNoAtTheLastCheckIsRefused() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nonce = harness.willSend("call Helen")
        let row = NextTurn()

        await db.holdNextRead()
        let cancel = Task { await harness.withdraw(nonce, unsent: true, while: { row.sent != nonce }) }
        try await eventually("the withdrawal's read is held") { await db.readHeld }
        XCTAssertTrue(row.resume(from: harness), "the row did not take the words up")
        await db.releaseRead()
        let taken = await cancel.value

        XCTAssertFalse(taken, "the words came off the line under a row that holds them")
        XCTAssertEqual(harness.waiting, ["call Helen"])
    }

    /// While a later attempt on a turn that stopped the line runs, the margin is the spinner, and
    /// the resend is back once it fails the same way.
    func testAFailedTurnStaysFailedThroughTheAttemptsAfter() async throws {
        let db = InMemoryRecordDatabase()
        let zone = Switch()
        await zone.set(false)
        let probe = Probe()
        let answer = Answers()
        let watching = Switch()
        await watching.set(false)
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                              ensureZone: {
            // The first time the zone is asked for once the test is watching: the attempt's.
            if await watching.isOn, await answer.value == nil { await answer.set(await MainActor.run { probe.ask() }) }
            guard await zone.isOn else { throw RecordDatabaseError.unavailable(underlying: Unexpected()) }
        })
        let nonce = harness.willSend("water the plants")
        await harness.retry()
        XCTAssertEqual(harness.margin(nonce), .resend)

        probe.set { harness.margin(nonce) == .sending }
        await watching.set(true)
        await harness.retry()
        let spinning = await answer.value
        XCTAssertEqual(spinning, true, "the margin was not the spinner while the attempt ran")
        XCTAssertEqual(harness.margin(nonce), .resend, "the second failure left the turn drawn as waiting")
    }

    /// The reply failed after the person's turn was saved, and the read after it fails too — the
    /// network gone mid-turn, as in Airplane Mode: the save said the turn is in the log, so the
    /// row clears on it rather than drawing a settled turn as on its way with nothing on the line.
    func testAFailedReplyWithTheLogUnreadableAfterItStillClearsTheRow() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let transport = ScriptedTransport(
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
        transport.duringRequest = { await db.refuseReads(true) }
        let harness = harness(db, defaults: makeDefaults(), transport: transport)

        let row = NextTurn()
        row.text = "bins?"
        let nonce = try XCTUnwrap(row.send(via: harness))
        await harness.retry()

        XCTAssertTrue(harness.waiting.isEmpty, "the settled turn is still on the line")
        XCTAssertTrue(harness.said(nonce), "the saved turn is not known to be in the log")
        XCTAssertFalse(row.sending(in: harness), "the row draws a settled turn as on its way")
        XCTAssertTrue(row.clearIfLanded(in: harness))
        XCTAssertEqual(harness.repliesStopped.count, 1, "the landed turn whose reply failed is not drawn as stopped")
        let turns = try await log(db.wrapped)
        XCTAssertEqual(turns.map(\.text), ["bins?"])
    }

    /// A turn whose reply failed is drawn as stopped until a reply is on its way: asking again
    /// through its margin runs the answering pass now, under no new nonce and with no second
    /// person's turn, and the reply landing takes the mark down.
    func testATurnWhoseReplyFailedIsStoppedUntilAskingAgainBringsIt() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport(
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            (200, reply("Tonight.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let nonce = harness.willSend("bins?")
        await harness.retry()

        let person = try XCTUnwrap(harness.turns.first { $0.nonce == nonce })
        XCTAssertEqual(harness.repliesStopped, [person.ref], "the turn whose reply failed is not drawn as stopped")
        await harness.answerAgain(person.ref)

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["bins?", "Tonight."], "asking again did not bring one reply to the one turn")
        XCTAssertEqual(turns.filter { $0.role == .person }.count, 1)
        XCTAssertTrue(harness.repliesStopped.isEmpty, "the turn is still drawn as stopped under its reply")
    }

    /// A person's turn another device wrote, answered by the pass here, whose reply fails: the
    /// pass's own failure, which no send wraps, still draws the turn as stopped, and asking
    /// again brings its one reply.
    func testATurnWhoseReplyFailedInThePassIsStoppedUntilAskingAgainBringsIt() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport(
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            (200, reply("Tonight.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let person = try await TurnLog(database: db).writer(for: DeviceID("tv-1")).append(.person, "bins?", parents: [], nonce: "p1")
        await harness.refresh()
        await harness.answerPending()

        let failed = try await log(db).map(\.text)
        XCTAssertEqual(failed, ["bins?"], "the reply did not fail")
        XCTAssertEqual(harness.repliesStopped, [person.ref], "the turn whose reply failed in the pass is not drawn as stopped")
        await harness.answerAgain(person.ref)
        let answered = try await log(db).map(\.text)
        XCTAssertEqual(answered, ["bins?", "Tonight."], "asking again did not bring one reply")
        XCTAssertTrue(harness.repliesStopped.isEmpty, "the turn is still drawn as stopped under its reply")
    }

    /// The turns marked stopped are the ones the pass asked about, as it read them, and not the
    /// screen's last read: a turn a limb wrote after that read is the one whose reply failed.
    func testATurnWhoseReplyFailedInAPassReadingPastTheScreenIsStopped() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport(
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        await harness.refresh()
        let person = try await TurnLog(database: db).writer(for: DeviceID("tv-1")).append(.person, "bins?", parents: [], nonce: "p1")
        await harness.answerPending()

        let failed = try await log(db).map(\.text)
        XCTAssertEqual(failed, ["bins?"], "the reply did not fail")
        await harness.refresh()
        XCTAssertEqual(harness.repliesStopped, [person.ref], "a turn the screen had not read when its reply failed is not drawn as stopped")
    }

    /// A pass the bridge refused because a reply it finished is still owed the log stops no turn:
    /// the next pass writes that reply, then answers.
    func testAPassRefusedForAnOwedReplyStopsNoTurn() async throws {
        let db = InMemoryRecordDatabase()
        let harness = Harness(database: db, ensureZone: {}, defaults: makeDefaults(),
                              brain: AnswerFails(error: GuestBridgeError.failed(GuestBridge.owedFirst)))
        _ = try await TurnLog(database: db).writer(for: DeviceID("tv-1")).append(.person, "bins?", parents: [], nonce: "p1")
        await harness.refresh()
        await harness.answerPending()

        XCTAssertNotNil(harness.error, "control: the pass did not fail")
        XCTAssertTrue(harness.repliesStopped.isEmpty, "a pass refused for an owed reply drew its turn as stopped")
    }

    /// A pass that was stopped fails no turn, whatever the brain threw as it stopped.
    func testAStoppedPassStopsNoTurn() async throws {
        let db = InMemoryRecordDatabase()
        let brain = FailsOnceStopped()
        let harness = Harness(database: db, ensureZone: {}, defaults: makeDefaults(), brain: brain)
        _ = try await TurnLog(database: db).writer(for: DeviceID("tv-1")).append(.person, "bins?", parents: [], nonce: "p1")
        await harness.refresh()
        let pass = Task { await harness.answerPending() }
        try await eventually("the brain asked") { brain.asked }
        pass.cancel()
        await pass.value

        XCTAssertTrue(brain.threw, "control: the brain did not throw as the pass stopped")
        XCTAssertTrue(harness.repliesStopped.isEmpty, "a stopped pass drew its turn as stopped")
    }

    /// A cancel clears the row of the words it cancelled and of nothing else: a row that takes
    /// other words while the brain hears of the withdrawal keeps them.
    func testACancelLeavesWordsTheRowTookWhileTheBrainHeardOfIt() async throws {
        let row = NextTurn()
        let taker = RowTaker()
        let harness = Harness(database: InMemoryRecordDatabase(), ensureZone: {}, defaults: makeDefaults(),
                              brain: TakesTheRowOnWithdrawal(taker: taker))
        taker.act = { _ = row.send(heard: "second", via: harness) }
        row.text = "first"
        let first = try XCTUnwrap(row.send(via: harness))
        let cancelled = await row.cancel(via: harness)
        XCTAssertEqual(cancelled, first)
        try await eventually("the brain heard of the withdrawal") { row.sent != nil }
        XCTAssertNotEqual(row.sent, first)
        XCTAssertEqual(row.text, "second", "the cancel cleared words the row took after it")
        XCTAssertEqual(harness.owed.map(\.text), ["second"])
    }

    /// The reply failed and the person's turn is in the log: the words are said, so the row
    /// clears and the bubble that lands is the one that was being written in. Nothing is owed on
    /// this device, and the answering pass is what brings the reply.
    func testAFailedModelReplyClearsTheRowAndLeavesTheTurnToTheNextPass() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let transport = ScriptedTransport(
            (529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
            (200, reply("Tonight.")))
        let harness = harness(db, defaults: defaults, transport: transport)

        let row = NextTurn()
        row.text = "bins?"
        let nonce = try XCTUnwrap(row.send(via: harness))
        await harness.retry()

        let written = try await log(db).map(\.text)
        XCTAssertEqual(written, ["bins?"])
        XCTAssertTrue(harness.said(nonce), "the words are in the log")
        XCTAssertTrue(harness.waiting.isEmpty, "and nothing is owed, so the row is not in flight")
        XCTAssertFalse(row.sending(in: harness), "the row is still drawing the turn as on its way")
        XCTAssertFalse(row.canWithdraw(in: harness), "what is in the log cannot be taken back")
        XCTAssertTrue(row.clearIfLanded(in: harness), "the row kept the words of a turn that landed")
        XCTAssertEqual(row.text, "", "the words stayed in the row although the turn is in the log")
        XCTAssertNil(row.sent)
        XCTAssertEqual(harness.error, failureShown("Overloaded"))

        await harness.answerPending()
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["bins?", "Tonight."], "one turn, answered once")
        XCTAssertEqual(turns.filter { $0.role == .person }.count, 1)
    }

    // MARK: Not primary

    /// A phone launched while the hub holds a fresh lease has yielded to nothing and has no socket
    /// to ask it by: its lease takes the hub's word from the lease record (`HolderProbe`), so the
    /// words go in the log as a limb's, the guest is not asked, the hub keeps the lease, the bar
    /// says the Mac answers, and the next launch knows where it stands.
    func testAPhoneDefersToAHubsFreshLeaseWithoutClaimingOverIt() async throws {
        let db = InMemoryRecordDatabase()
        let hubID = "mac-" + UUID().uuidString.lowercased()
        let hubLease = try await claim(db, as: hubID)
        let defaults = makeDefaults()
        let phoneTransport = ScriptedTransport((200, reply("from the phone")))
        let phone = harness(db, defaults: defaults, transport: phoneTransport)

        await phone.send("bins?")

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["bins?"], "the words are in the log for the hub to answer")
        XCTAssertEqual(turns.first?.ref.device, self.phone)
        XCTAssertTrue(phoneTransport.sent.isEmpty, "the phone's guest was asked a turn the hub answers")
        XCTAssertNil(phone.error)
        XCTAssertEqual(phone.info, "Saved. Your Mac will answer here.")
        let hubHolds = await hubLease.isPrimary()
        XCTAssertTrue(hubHolds)
        let record = try await db.fetch(Lease.recordID)
        XCTAssertEqual(record.flatMap(Lease.init(record:))?.holder, DeviceID(hubID))
        for _ in 0..<1000 where defaults.string(forKey: "topo.harness.standing") != "elsewhere" { await Task.yield() }
        XCTAssertEqual(defaults.string(forKey: "topo.harness.standing"), "elsewhere")
    }

    /// A hub's fresh lease that names an endpoint, as the hub's own does.
    private func hubClaim(_ db: any RecordDatabase, endpoint: String?) async throws -> (DeviceID, PrimaryLease) {
        let hubID = DeviceID("mac-" + UUID().uuidString.lowercased())
        let lease = PrimaryLease(database: db, device: hubID, endpoint: endpoint, answers: true, probe: NoSocketProbe(), sleep: parked)
        guard case .primary = try await lease.acquire() else { XCTFail("the hub's claim"); throw Unexpected() }
        return (hubID, lease)
    }

    private final class Nudges: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [(Lease, String)] = []
        private var held: CheckedContinuation<Void, Never>?
        private var released = false
        var calls: [(Lease, String)] { lock.withLock { asked } }
        func record(_ lease: Lease, _ mark: String) { lock.withLock { asked.append((lease, mark)) } }
        func hold() async {
            await withCheckedContinuation { c in
                let now = lock.withLock { () -> Bool in if released { return true }; held = c; return false }
                if now { c.resume() }
            }
        }
        func release() {
            let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in released = true; defer { held = nil }; return held }
            c?.resume()
        }
    }

    /// A limb's turn for a hub tells the hub over the LAN, with the hub's lease and the turn's mark
    /// and nothing else; once the hub says its pass has ended the log is read now, so the reply is
    /// on the screen with no loop's pass and no push.
    func testALimbsTurnNudgesTheHubAndReadsTheLogWhenItsPassHasEnded() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        phone.nudge = { lease, mark, _ in
            nudges.record(lease, mark)
            // The hub's pass: it answers the turn at the log's head.
            let log = TurnLog(database: db)
            let transcript = try? await log.read()
            guard let transcript, let writer = try? await log.writer(for: hubID) else { return false }
            _ = try? await writer.append(.assistant, "from the Mac", continuing: transcript)
            return true
        }
        let nonce = phone.willSend("bins?")
        await phone.retry()
        try await eventually("the reply read") { phone.turns.map(\.text) == ["bins?", "from the Mac"] }
        XCTAssertEqual(nudges.calls.count, 1)
        XCTAssertEqual(nudges.calls.first?.0.holder, hubID)
        XCTAssertEqual(nudges.calls.first?.0.endpoint, "192.168.1.20:50123")
        XCTAssertEqual(nudges.calls.first?.1, String(Harness.turnMark(nonce).dropFirst("turn=".count)))
    }

    /// A limb's turn says the person's choice of model before it is saved, so the device that
    /// answers it reads the choice made here; said once, and again when it changes.
    func testALimbsTurnSaysTheModelChosenHereBeforeItIsSaved() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        phone.model = .opus
        await phone.send("bins?")
        let logged = try await log(db).map(\.text)
        XCTAssertEqual(logged, ["bins?"])
        let first = try await ModelChoice.read(from: db)
        XCTAssertEqual(first, .opus)
        let by = await db.current(ModelChoice.recordID)?.string("device")
        XCTAssertEqual(by, self.phone.rawValue)
        phone.model = .fable
        await phone.send("and?")
        let second = try await ModelChoice.read(from: db)
        XCTAssertEqual(second, .fable)
    }

    /// One model for the conversation: chosen on one device, every other draws it from its next
    /// read. Mutant: a device behind the choice sending a turn, and its own older model with it.
    func testTheModelChosenOnOneDeviceIsEveryDevicesAndNoneBehindUndoesIt() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let pad = harness(db, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: ScriptedTransport())
        phone.model = .opus
        try await eventually("the choice said") { try await ModelChoice.read(from: db) == .opus }
        await pad.refresh()
        XCTAssertEqual(pad.model, .opus)
        pad.model = .fable
        try await eventually("the newer choice said") { try await ModelChoice.read(from: db) == .fable }
        XCTAssertEqual(phone.model, .opus, "control: the phone has not read it yet")
        await phone.send("bins?")
        let said = try await ModelChoice.read(from: db)
        XCTAssertEqual(said, .fable)
        // The head and the slider are drawn from `model`, so they are told of the pad's choice.
        let redrawn = expectation(description: "the model's views told")
        withObservationTracking { _ = phone.model } onChange: { redrawn.fulfill() }
        await phone.refresh()
        XCTAssertEqual(phone.model, .fable)
        await fulfillment(of: [redrawn], timeout: 1)
    }

    /// A choice the zone could not be given is given it by a later read of the log.
    func testAModelThatCouldNotBeSaidIsSaidByALaterRead() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let offline = SharedModel(defaults: defaults, database: AttachmentSaves(db, refusing: true, refusesChoice: true))
        offline.choose(.fable)
        await offline.say(by: self.phone)
        XCTAssertTrue(offline.isUnsaid)
        let phone = harness(db, defaults: defaults, transport: ScriptedTransport())
        await phone.refresh()
        try await eventually("the choice said") { try await ModelChoice.read(from: db) == .fable }
        XCTAssertEqual(phone.model, .fable)
    }

    /// A phone or a pad running the mind answers another device's turn with the choice in the
    /// zone. Mutant: the pass given this device's own copy, which has not been read since.
    func testAPassAnswersWithTheModelChosenOnAnotherDevice() async throws {
        let db = InMemoryRecordDatabase()
        let pad = harness(db, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: ScriptedTransport((200, reply("tomorrow"))))
        try await ModelChoice.say(.fable, by: phone, to: db)
        try await limb(db, "bins?")
        XCTAssertEqual(pad.model, .sonnet)
        let marks = Said()
        await Perf.$observer.withValue({ mark in Task { @MainActor in marks.add(mark) } }) { await pad.answerPending() }
        let texts = try await log(db).map(\.text)
        XCTAssertEqual(texts, ["bins?", "tomorrow"])
        try await eventually("the model's mark") { marks.texts.contains("turn.pass.model fable") }
        XCTAssertEqual(pad.model, .fable)
    }

    /// A limb's turn that names a file kept here carries it for the device that answers: saved in
    /// the zone under the turn's nonce before the turn, so the hub finds it as it reads the turn
    /// (#859). One that names none, or one this phone cannot read, saves nothing and the turn goes.
    func testALimbsTurnCarriesTheFileItNamesBeforeItIsSaved() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nonce = "0a1b2c3d-0000-4000-8000-00000000abcd"
        let words = "what is this\n\n[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(nonce)/IMG.jpeg (5 bytes)]"
        let order = LockedBox<[String]>([])
        phone.attachmentData = { line in
            order.with { $0.append("read \(line.nonce)/\(line.name)") }
            return Data("jpeg!".utf8)
        }
        XCTAssertTrue(phone.willSend(words, nonce: nonce, whole: true))
        await phone.retry()
        let logged = try await log(db).map(\.text)
        XCTAssertEqual(logged, [words])
        XCTAssertEqual(order.with { $0 }, ["read \(nonce)/IMG.jpeg"])
        let line = try XCTUnwrap(AttachmentLine.find(in: words))
        let fetched = try await TurnAttachment.fetch(line, from: db)
        XCTAssertEqual(fetched, .file(Data("jpeg!".utf8)))

        // Words that name no file read nothing and save nothing beside the turn.
        await phone.send("and?")
        XCTAssertEqual(order.with { $0.count }, 1)
        // A file this phone cannot read leaves the turn to go without it.
        phone.attachmentData = { _ in nil }
        let other = "[Attached in Topo from this phone: a file, kept at /home/topo/shared/ffff/a.pdf (1 bytes)]"
        XCTAssertTrue(phone.willSend(other, nonce: "ffff", whole: true))
        await phone.retry()
        let all = try await log(db).map(\.text)
        XCTAssertEqual(all, [words, "and?", other])
        let none = try await db.fetch(TurnAttachment.recordID(nonce: "ffff"))
        XCTAssertNil(none)
    }

    static let attachedNonce = "0a1b2c3d-0000-4000-8000-00000000abcd"
    static let attached = "[Attached in Topo from this phone: an image, kept at /home/topo/shared/\(attachedNonce)/IMG.jpeg (5 bytes)]"

    /// The file goes before the turn: while its save is outstanding the turn is not in the log,
    /// and once the save has landed the turn follows.
    func testALimbsTurnWaitsForItsFilesSave() async throws {
        let inner = InMemoryRecordDatabase()
        let db = AttachmentSaves(inner, holding: true)
        _ = try await hubClaim(inner, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        phone.attachmentData = { _ in Data("jpeg!".utf8) }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        let sending = Task { await phone.retry() }
        try await eventually("the file's save under way") { await db.arrived == 1 }
        for _ in 0..<200 { await Task.yield() }
        // Mutant: the save started and not waited for.
        let meanwhile = try await log(inner).map(\.text)
        XCTAssertEqual(meanwhile, [])
        await db.release()
        await sending.value
        let after = try await log(inner).map(\.text)
        XCTAssertEqual(after, [Self.attached])
        let record = try await inner.fetch(TurnAttachment.recordID(nonce: Self.attachedNonce))
        XCTAssertNotNil(record)
    }

    /// A file iCloud refuses (a schema the production environment lacks, iCloud away) leaves the
    /// turn to go without it: the turn lands.
    func testALimbsTurnWhoseFileIsRefusedStillLands() async throws {
        let inner = InMemoryRecordDatabase()
        let db = AttachmentSaves(inner, refusing: true)
        _ = try await hubClaim(inner, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        phone.attachmentData = { _ in Data("jpeg!".utf8) }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        await phone.retry()
        let arrived = await db.arrived
        XCTAssertEqual(arrived, 1)
        let logged = try await log(inner).map(\.text)
        XCTAssertEqual(logged, [Self.attached])
        XCTAssertNil(phone.error)
    }

    /// The turn waits for its file no longer than its bound, the read included: a read that never
    /// answers leaves the turn to go without it, and nothing is saved after.
    func testALimbsTurnGoesWithoutAFileThatTakesPastItsBound() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        phone.attachmentBound = 1
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        phone.attachmentData = { _ in
            for await _ in held {}
            return Data("jpeg!".utf8)
        }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        let began = ContinuousClock.now
        await phone.retry()
        // Mutant: the bound multiplied, or not counted at all.
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(3))
        let logged = try await log(db).map(\.text)
        XCTAssertEqual(logged, [Self.attached])
        release.finish()
        for _ in 0..<200 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
        let record = try await db.fetch(TurnAttachment.recordID(nonce: Self.attachedNonce))
        XCTAssertNil(record)
    }

    /// The bound is counted from the send's own start, not from when the turn comes to wait: a
    /// file read past the bound while the model's choice is still being said is not sent.
    func testTheFilesBoundCountsFromItsSendNotTheTurnsWait() async throws {
        let inner = InMemoryRecordDatabase()
        let db = AttachmentSaves(inner, choiceDelay: .seconds(4))
        _ = try await hubClaim(inner, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        phone.attachmentBound = 0.5
        phone.model = .opus
        phone.attachmentData = { _ in
            try? await Task.sleep(for: .seconds(2))
            return Data("jpeg!".utf8)
        }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        await phone.retry()
        let logged = try await log(inner).map(\.text)
        XCTAssertEqual(logged, [Self.attached])
        try await Task.sleep(for: .seconds(1))
        let arrived = await db.arrived
        XCTAssertEqual(arrived, 0, "a file read past its bound was sent")
        let record = try await inner.fetch(TurnAttachment.recordID(nonce: Self.attachedNonce))
        XCTAssertNil(record)
    }

    /// An attempt that fails after its file's read has begun — the log unreadable for the turn's
    /// save — leaves the file unsent: the read let go after the attempt has ended saves nothing.
    func testAnAttemptThatFailsAfterItsFileBeganLeavesItUnsent() async throws {
        let inner = InMemoryRecordDatabase()
        let db = AttachmentSaves(inner)
        _ = try await hubClaim(inner, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        // A turn first, so the log has been read; then every read of it fails, the runner's
        // beside the lease included, and the turn's own read is the one that throws.
        await phone.send("first")
        let first = try await log(inner).map(\.text)
        XCTAssertEqual(first, ["first"])
        await db.failReads()
        let reads = LockedBox(0)
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        phone.attachmentData = { _ in
            reads.with { $0 += 1 }
            for await _ in held {}
            return Data("jpeg!".utf8)
        }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        await phone.retry()
        try await eventually("the attempt reached the file before it failed") { reads.with { $0 } == 1 }
        let after = try await log(inner).map(\.text)
        XCTAssertEqual(after, ["first"])
        release.finish()
        for _ in 0..<200 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(200))
        // Mutant: the attempt's send not cancelled as the attempt ends.
        let arrived = await db.arrived
        XCTAssertEqual(arrived, 0)
    }

    /// While the file is read the turn is not in the log. A sign-out meanwhile sends neither, and
    /// leaves no word of the attempt's on the screen.
    func testALimbsTurnWaitsForItsFileAndASignOutSendsNeither() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let reading = LockedBox<[String]>([])
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        phone.attachmentData = { _ in
            reading.with { $0.append("read") }
            // Held until the test lets it go, or until the send is cancelled.
            for await _ in held {}
            return Data("jpeg!".utf8)
        }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        let sending = Task { await phone.retry() }
        try await eventually("the file being read") { !reading.with { $0.isEmpty } }
        try await eventually("the turn waiting on its file") { phone.status == "Sending what you attached…" }
        let meanwhile = try await log(db).map(\.text)
        XCTAssertEqual(meanwhile, [])
        await phone.forget()
        release.finish()
        await sending.value
        for _ in 0..<200 { await Task.yield() }
        let after = try await log(db).map(\.text)
        XCTAssertEqual(after, [])
        let record = try await db.fetch(TurnAttachment.recordID(nonce: Self.attachedNonce))
        XCTAssertNil(record)
        XCTAssertNil(phone.status)
    }

    /// A demotion while a limb's turn reads its file cancels the file: the demotion writes the
    /// turn into the log as a limb's, and no file is saved for it, then or after.
    func testADemotionDuringAFilesReadSavesTheTurnAndNoFile() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let reads = LockedBox(0)
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        phone.attachmentData = { _ in
            reads.with { $0 += 1 }
            for await _ in held {}
            return Data("jpeg!".utf8)
        }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        let sending = Task { await phone.retry() }
        try await eventually("the file being read") { reads.with { $0 } == 1 }
        await phone.becomeClient()
        release.finish()
        await sending.value
        for _ in 0..<200 { await Task.yield() }
        let logged = try await log(db).map(\.text)
        XCTAssertEqual(logged, [Self.attached])
        let record = try await db.fetch(TurnAttachment.recordID(nonce: Self.attachedNonce))
        XCTAssertNil(record)
        XCTAssertEqual(reads.with { $0 }, 1, "the demotion's own writing of the line reads no file")
    }

    /// A turn this device answers itself sends no file: its own guest has it.
    func testATurnAnsweredHereSendsNoFile() async throws {
        let db = InMemoryRecordDatabase()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("A dog."))))
        let reads = LockedBox(0)
        phone.attachmentData = { _ in reads.with { $0 += 1 }; return Data("jpeg!".utf8) }
        XCTAssertTrue(phone.willSend(Self.attached, nonce: Self.attachedNonce, whole: true))
        await phone.retry()
        let logged = try await log(db).map(\.text)
        XCTAssertEqual(logged, [Self.attached, "A dog."])
        XCTAssertEqual(reads.with { $0 }, 0)
        let record = try await db.fetch(TurnAttachment.recordID(nonce: Self.attachedNonce))
        XCTAssertNil(record)
    }

    /// A hub's lease that names no endpoint has nowhere to be told: no nudge, and the turn is the
    /// hub's to find by its poll as before.
    func testAHubWithNoEndpointIsNotNudged() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: nil)
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        phone.nudge = { lease, mark, _ in nudges.record(lease, mark); return true }
        await phone.send("bins?")
        let logged = try await log(db).map(\.text)
        XCTAssertEqual(logged, ["bins?"])
        XCTAssertEqual(phone.info, "Saved. Your Mac will answer here.")
        for _ in 0..<200 { await Task.yield() }
        XCTAssertTrue(nudges.calls.isEmpty)
    }

    /// A nudge the hub answers after a sign-out reads nothing into the next login's screen, and the
    /// turn's send never waited on it.
    func testANudgeAnsweredAfterASignOutReadsNothing() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        phone.nudge = { lease, mark, _ in
            nudges.record(lease, mark)
            await nudges.hold()
            return true
        }
        await phone.send("bins?")
        // The send is over while the hub has not answered.
        XCTAssertEqual(phone.info, "Saved. Your Mac will answer here.")
        try await eventually("the nudge sent") { nudges.calls.count == 1 }
        await phone.forget()
        let log = TurnLog(database: db)
        let writer = try await log.writer(for: hubID)
        _ = try await writer.append(.assistant, "from the Mac", continuing: try await log.read())
        nudges.release()
        for _ in 0..<500 { await Task.yield() }
        XCTAssertTrue(phone.turns.isEmpty, "a read for the last login reached the screen")
    }

    /// A heads-up the test's hub was sent, and what its connection carried.
    private final class FakeHeadsUp: HubHeadsUp, @unchecked Sendable {
        let lease: Lease
        let mark: String
        /// What `saved` answers: nil, the hub did not take the heads-up.
        let answers: Bool?
        /// Runs as the saved turn's nudge goes down the connection: the hub's pass.
        let pass: @Sendable () async -> Void
        private let lock = NSLock()
        private var _saved: [TurnRef] = []
        private var _cancelled = false
        var savedRefs: [TurnRef] { lock.withLock { _saved } }
        var cancelled: Bool { lock.withLock { _cancelled } }
        init(lease: Lease, mark: String, answers: Bool?, pass: @escaping @Sendable () async -> Void) {
            self.lease = lease; self.mark = mark; self.answers = answers; self.pass = pass
        }
        func saved(_ ref: TurnRef, frames: @escaping @Sendable (ReplyFrame) async -> Void) async -> Bool? {
            lock.withLock { _saved.append(ref) }
            guard answers != nil else { return nil }
            await pass()
            return answers
        }
        func cancel() { lock.withLock { _cancelled = true } }
    }

    /// A phone that has written one limb's turn for a hub holding a lease with an endpoint, which
    /// the hub answered, and whose app sends heads-ups through `answers`.
    private func phoneAfterOneLimbTurn(answers: Bool?) async throws
        -> (InMemoryRecordDatabase, DeviceID, Harness, Nudges, LockedBox<[FakeHeadsUp]>) {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let defaults = makeDefaults()
        let phone = harness(db, defaults: defaults, transport: ScriptedTransport())
        let nudges = Nudges()
        let hubAnswers: @Sendable () async -> Void = {
            let log = TurnLog(database: db)
            guard let transcript = try? await log.read(), let writer = try? await log.writer(for: hubID) else { return }
            _ = try? await writer.append(.assistant, "from the Mac", continuing: transcript)
        }
        phone.nudge = { lease, mark, _ in
            nudges.record(lease, mark)
            await hubAnswers()
            return true
        }
        let sent = LockedBox<[FakeHeadsUp]>([])
        phone.headsUp = { lease, mark in
            let coming = FakeHeadsUp(lease: lease, mark: mark, answers: answers, pass: hubAnswers)
            sent.with { $0.append(coming) }
            return coming
        }
        await phone.send("bins?")
        try await eventually("the first reply read") { phone.turns.map(\.text) == ["bins?", "from the Mac"] }
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }
        // The first turn found the hub: no heads-up went before it was known.
        XCTAssertTrue(sent.with { $0 }.isEmpty)
        XCTAssertEqual(nudges.calls.count, 1)
        return (db, hubID, phone, nudges, sent)
    }

    /// Words for a hub that answered the last limb's turn: the heads-up goes as they reach the
    /// line, with the hub's lease and the turn's mark, before the save; the saved turn's nudge goes
    /// down its connection naming the turn, and no second nudge is sent.
    func testAHeadsUpGoesAsTheWordsReachTheLineAndCarriesTheNudge() async throws {
        let (_, hubID, phone, nudges, sent) = try await phoneAfterOneLimbTurn(answers: true)
        let nonce = phone.willSend("and the recycling?")
        XCTAssertEqual(sent.with { $0 }.count, 1, "the heads-up waited on something")
        let coming = try XCTUnwrap(sent.with { $0 }.first)
        XCTAssertEqual(coming.lease.holder, hubID)
        XCTAssertEqual(coming.mark, String(Harness.turnMark(nonce).dropFirst("turn=".count)))
        await phone.retry()
        try await eventually("the second reply read") { phone.turns.count == 4 }
        XCTAssertEqual(coming.savedRefs.map(\.device), [self.phone])
        // Mutant: the nudge sent beside the heads-up's.
        XCTAssertEqual(nudges.calls.count, 1, "the nudge went twice")
    }

    /// A turn the hub takes by the heads-up's connection is the hub's to answer as one told by
    /// the nudge is: the watch for the mind's calls on this phone starts at the hand-over
    /// (`onHubTurn`), and stands until the reply is here (`hubAtWork`).
    /// Mutant: the watch started in the nudge's closure alone, which a heads-up's turn never runs.
    func testATurnTakenByTheHeadsUpStartsTheWatchForTheHubsCalls() async throws {
        let (_, _, phone, nudges, _) = try await phoneAfterOneLimbTurn(answers: true)
        try await eventually("the first turn's work over") { !phone.hubAtWork }
        let began = LockedBox<[Bool]>([])
        phone.onHubTurn = { [weak phone] in
            let atWork = phone?.hubAtWork ?? false
            began.with { $0.append(atWork) }
        }
        _ = phone.willSend("and the recycling?")
        await phone.retry()
        try await eventually("the second reply read") { phone.turns.count == 4 }
        XCTAssertEqual(nudges.calls.count, 1, "the second turn went by the nudge, not the heads-up")
        XCTAssertEqual(began.with { $0 }, [true])
        try await eventually("the hub's work over") { !phone.hubAtWork }
    }

    /// A heads-up the hub did not take leaves the nudge to go the usual way, once.
    func testAHeadsUpTheHubDidNotTakeLeavesTheNudgeAsEver() async throws {
        let (_, _, phone, nudges, sent) = try await phoneAfterOneLimbTurn(answers: nil)
        _ = phone.willSend("and the recycling?")
        await phone.retry()
        try await eventually("the second reply read") { phone.turns.count == 4 }
        XCTAssertEqual(sent.with { $0 }.count, 1)
        // Mutant: a heads-up's nil answer taken as the nudge sent.
        XCTAssertEqual(nudges.calls.count, 2)
    }

    /// At most one heads-up for a turn, and none for words put behind others on the line, whose
    /// save does not begin now.
    func testAHeadsUpGoesOnceAndOnlyForWordsSavedNow() async throws {
        let (_, _, phone, _, sent) = try await phoneAfterOneLimbTurn(answers: true)
        let nonce = UUID().uuidString
        XCTAssertTrue(phone.willSend("again", nonce: nonce))
        XCTAssertTrue(phone.willSend("again", nonce: nonce))
        _ = phone.willSend("and behind it")
        // Mutant: a heads-up for every entry the line takes.
        XCTAssertEqual(sent.with { $0 }.count, 1)
        await phone.retry()
        try await eventually("both replies read") { phone.turns.count == 6 }
        XCTAssertEqual(sent.with { $0 }.count, 1)
    }

    /// A sign-out closes the heads-up still out, so the hub's wait ends; a heads-up that was not
    /// taken up by its turn's save is closed as the attempt ends.
    func testASignOutClosesTheHeadsUpStillOut() async throws {
        let (_, _, phone, _, sent) = try await phoneAfterOneLimbTurn(answers: true)
        _ = phone.willSend("and the recycling?")
        let coming = try XCTUnwrap(sent.with { $0 }.first)
        await phone.forget()
        XCTAssertTrue(coming.cancelled)
        XCTAssertTrue(coming.savedRefs.isEmpty)
    }

    /// A phone that answers for itself sends no heads-up.
    func testAPhoneThatAnswersItselfSendsNoHeadsUp() async throws {
        let db = InMemoryRecordDatabase()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("one")), (200, reply("two"))))
        let sent = LockedBox<Int>(0)
        phone.headsUp = { _, _ in sent.with { $0 += 1 }; return nil }
        await phone.send("bins?")
        await phone.send("and?")
        XCTAssertEqual(sent.with { $0 }, 0)
    }

    /// What reached the reader and the reply handler, in order, as the speaker would hear it.
    @MainActor private final class Heard {
        var events: [String] = []
        func wire(_ phone: Harness) {
            phone.onWriting = { [weak self] text, _ in self?.events.append(text.map { "writing \($0)" } ?? "ended") }
            phone.onReply = { [weak self] reply in self?.events.append("reply \(reply.text)"); return true }
        }
    }

    /// A limb's turn whose reply the hub streams: the words are drawn in the reply's row as they
    /// come and read aloud as they come for a spoken turn, the log's reply replaces them in one
    /// step, it is offered to the reader before the reader hears the words have ended (so what was
    /// read as it streamed is not read again), and nothing is drawn twice.
    func testAStreamedReplyIsDrawnAsItComesAndGivesWayToTheLogsOnce() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let heard = Heard()
        heard.wire(phone)
        let nudges = Nudges()
        phone.nudge = { lease, mark, frames in
            nudges.record(lease, mark)
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.message)
            await frames(.text("Hello "))
            await frames(.text("there."))
            await nudges.hold()
            try? await hubReplies(db, as: hubID, "Hello there.")
            return true
        }
        let nonce = phone.willSend("hi?")
        phone.markSpoken(nonce)
        await phone.retry()
        try await eventually("the stream drawn") { phone.writing == "Hello there." }
        XCTAssertEqual(phone.turns.map(\.text), [SpokenMark.marked("hi?")], "the streamed words are no turn")
        XCTAssertNil(phone.guestWriting)
        nudges.release()
        try await eventually("the reply read") { phone.turns.map(\.text) == [SpokenMark.marked("hi?"), "Hello there."] }
        // Mutant: the stream left standing under the landed reply, drawn twice.
        XCTAssertNil(phone.writing)
        // Mutant: the reader told the words ended before the landed reply was offered, which
        // reads it again from the top.
        XCTAssertEqual(heard.events, ["writing Hello ", "writing Hello there.", "reply Hello there.", "ended"])
    }

    /// A hub's calls reach the work row under the nonce of the person's turn the stream is for,
    /// each with how much of the reply was written as it began, and the stream's end with them; a
    /// call with no id reaches nothing.
    func testAHubsCallsReachTheWorkUnderThePersonsNonce() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        var work: [String] = []
        phone.onHubWork = { nonce, w in work.append("\(nonce) \(w)") }
        // With no hub lease found yet there is no Mac to have said no: the line may ask again.
        let unasked = await phone.askHubStep(nonce: "n1", id: "toolu_a")
        XCTAssertEqual(unasked, .unreached)
        let nudges = Nudges()
        phone.nudge = { _, _, frames in
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.using(name: "Read", path: nil))
            await frames(.message)
            await frames(.text("Looking."))
            await frames(.using(name: "Bash", path: nil, id: "toolu_a", summary: "List"))
            await frames(.used(id: "toolu_a", ok: false, size: 7))
            await frames(.message)
            await frames(.text("Done."))
            await nudges.hold()
            try? await hubReplies(db, as: hubID, "Done.")
            return true
        }
        let nonce = phone.willSend("hi?")
        await phone.retry()
        try await eventually("the calls told") { work.count == 3 }
        XCTAssertEqual(work, ["\(nonce) began", "\(nonce) call(id: \"toolu_a\", name: \"Bash\", summary: \"List\", at: 8)",
                              "\(nonce) result(id: \"toolu_a\", ok: false, size: 7)"])
        nudges.release()
        try await eventually("the end told") { work.last == "\(nonce) ended" }
    }

    /// A hub's thought reaches the work row by its id when it is whole, with how much of the reply
    /// was written by then, as a call does; one begun, with no id, is Topo's pose alone.
    func testAHubsThoughtAfterTheFirstParagraphIsFiledAtThatOffset() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        var work: [String] = []
        phone.onHubWork = { nonce, w in work.append("\(nonce) \(w)") }
        let nudges = Nudges()
        phone.nudge = { _, _, frames in
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.thinking())
            await frames(.thinking(id: "thought-1"))
            await frames(.message)
            await frames(.text("Let me check."))
            await frames(.thinking())
            await frames(.thinking(id: "thought-2"))
            await frames(.message)
            await frames(.text("It runs."))
            await nudges.hold()
            try? await hubReplies(db, as: hubID, "Let me check.\n\nIt runs.")
            return true
        }
        let nonce = phone.willSend("does the 5 pm run?")
        await phone.retry()
        try await eventually("the thoughts told") { work.count == 3 }
        // Mutant: the thought filed at 0 whatever was written before it.
        XCTAssertEqual(work, ["\(nonce) began", "\(nonce) thought(id: \"thought-1\", at: 0)",
                              "\(nonce) thought(id: \"thought-2\", at: \("Let me check.".count))"])
        nudges.release()
        try await eventually("the end told") { work.last == "\(nonce) ended" }
    }

    /// A stream that names another turn draws nothing.
    func testAStreamForAnotherTurnDrawsNothing() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        phone.nudge = { _, _, frames in
            await frames(.turn([TurnRef(device: DeviceID("pad-00000000"), sequence: 3)]))
            await frames(.message)
            await frames(.text("not yours"))
            await nudges.hold()
            return false
        }
        await phone.send("hi?")
        for _ in 0..<500 { await Task.yield() }
        // Mutant: frames drawn without the turn's refs checked.
        XCTAssertNil(phone.writing)
        nudges.release()
        _ = hubID
    }

    /// A stream whose connection drops mid-reply keeps what it drew, and the log brings the reply
    /// as it always does: the provisional words give way to the log's, which say otherwise.
    func testAStreamCutOffKeepsItsWordsUntilTheLogsReplyReplacesThem() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let ended = Nudges()
        phone.nudge = { _, _, frames in
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.text("Half a"))
            ended.record(Lease(holder: hubID, endpoint: nil, epoch: 0, expiresAt: Date()), "")
            // The connection dropped: no answer.
            return false
        }
        await phone.send("hi?")
        try await eventually("the nudge ended") { ended.calls.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        // Mutant: the row dropped as the connection ends.
        XCTAssertEqual(phone.writing, "Half a")
        try await hubReplies(db, as: hubID, "A whole other reply.")
        await phone.refresh()
        XCTAssertEqual(phone.turns.map(\.text), ["hi?", "A whole other reply."])
        // Mutant: the stream left standing once the log has gone on from its turn.
        XCTAssertNil(phone.writing, "the provisional words outlived the log's reply")
    }

    /// A hub that says it was cut off on the reply (`ReplyFrame.cut`) takes the row away at once,
    /// tells the reader the words ended, and ends the turn's spoken wait as a failure does: none
    /// is coming from it, which a dropped connection does not say.
    func testAStreamTheHubCutsOffGoesAtOnceWithItsWait() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let heard = Heard()
        heard.wire(phone)
        phone.onTurnFailure = { [weak heard] _ in heard?.events.append("failure") }
        phone.onTurnFailed = { [weak heard] _ in heard?.events.append("failed") }
        let nudges = Nudges()
        phone.nudge = { _, _, frames in
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.message)
            await frames(.text("Half a sentence. "))
            await nudges.hold()
            await frames(.cut)
            return true
        }
        let nonce = phone.willSend("hi?")
        phone.markSpoken(nonce)
        await phone.retry()
        try await eventually("the stream drawn") { phone.writing == "Half a sentence. " }
        nudges.release()
        // Mutant: `cut` passed over, the words left drawn until the log goes on.
        try await eventually("the row gone") { phone.writing == nil }
        XCTAssertEqual(heard.events, ["writing Half a sentence. ", "failure", "ended", "failed"])
        XCTAssertEqual(phone.turns.map(\.text), [SpokenMark.marked("hi?")])
    }

    /// A stream whose connection dropped stays behind its turn, and the person says more: the row
    /// draws the stream of the turn the log has not gone on from, not the one left behind.
    func testTheRowDrawsTheStreamOfTheTurnStillUnanswered() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        let calls = Nudges()
        phone.nudge = { lease, mark, frames in
            calls.record(lease, mark)
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            if calls.calls.count == 1 {
                await frames(.text("Half a"))
                // The connection dropped: no answer, and no word of a cut.
                return false
            }
            await frames(.text("The next reply"))
            await nudges.hold()
            return true
        }
        await phone.send("hi?")
        try await eventually("the first stream drawn") { phone.writing == "Half a" }
        await phone.send("are you there?")
        try await eventually("the second nudge") { calls.calls.count == 2 }
        // Mutant: the row's stream picked as the first with words, whatever its turn.
        try await eventually("the second stream drawn") { phone.writing == "The next reply" }
        nudges.release()
    }

    /// The phone takes the lease over while a hub's stream is being read aloud and the hub has
    /// saved the reply already: the stream leaves the row, and its reader hears it ended only once
    /// the next read has offered the landed reply, so what was read as it streamed is not read
    /// again from the top.
    func testAStreamDroppedForATakeoverIsEndedAfterTheReplyItBecameIsOffered() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let heard = Heard()
        heard.wire(phone)
        let nudges = Nudges()
        phone.nudge = { _, _, frames in
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.message)
            await frames(.text("Hello there."))
            try? await hubReplies(db, as: hubID, "Hello there.")
            await nudges.hold()
            return true
        }
        let nonce = phone.willSend("hi?")
        phone.markSpoken(nonce)
        await phone.retry()
        try await eventually("the stream drawn") { phone.writing == "Hello there." }
        try await eventually("the hub's reply saved") { try await TurnLog(database: db).read().ordered.count == 2 }
        phone.adopt(PrimaryLease(database: db, device: self.phone, endpoint: nil, probe: HolderProbe(), sleep: parked))
        XCTAssertNil(phone.writing)
        await phone.refresh()
        XCTAssertEqual(phone.turns.map(\.text), [SpokenMark.marked("hi?"), "Hello there."])
        // Mutant: the reader told at the drop, before the landed reply was offered.
        XCTAssertEqual(heard.events, ["writing Hello there.", "reply Hello there.", "ended"])
        nudges.release()
    }

    /// A stream that arrives after a sign-out reaches nothing, and the reply's row is gone.
    func testAStreamAfterASignOutReachesNothing() async throws {
        let db = InMemoryRecordDatabase()
        _ = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        phone.nudge = { _, _, frames in
            guard let person = try? await newestPerson(db) ?? nil else { return false }
            await frames(.turn([person.ref]))
            await frames(.text("before"))
            await nudges.hold()
            await frames(.text(" and after"))
            return true
        }
        await phone.send("hi?")
        try await eventually("the stream drawn") { phone.writing == "before" }
        await phone.forget()
        XCTAssertNil(phone.writing)
        nudges.release()
        for _ in 0..<500 { await Task.yield() }
        // Mutant: frames followed under the next login.
        XCTAssertNil(phone.writing)
    }

    /// One reply answering two limb turns at once, streamed down both turns' nudges, is drawn once.
    func testOneReplyStreamedForTwoTurnsIsDrawnOnce() async throws {
        let db = InMemoryRecordDatabase()
        let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let nudges = Nudges()
        let both = Nudges()
        phone.nudge = { lease, mark, frames in
            both.record(lease, mark)
            await nudges.hold()
            let people = (try? await TurnLog(database: db).read().ordered.filter { $0.role == .person }.map(\.ref)) ?? []
            await frames(.turn(people))
            await frames(.text("for both"))
            return false
        }
        // Two turns said as limbs, the second saved before the hub answers the first.
        await phone.send("one")
        let log = TurnLog(database: db)
        _ = try await log.writer(for: DeviceID("watch-00000000")).append(.person, "two", continuing: try await log.read())
        await phone.send("three")
        try await eventually("both nudged") { both.calls.count == 2 }
        nudges.release()
        try await eventually("the stream drawn") { phone.writing == "for both" }
        // Drawn once: a second stream carrying the same reply is no second row.
        XCTAssertEqual(phone.writing, "for both")
        try await hubReplies(db, as: hubID, "for both")
        await phone.refresh()
        XCTAssertNil(phone.writing)
    }

    /// A phone that was the one answering is suspended past its lease's duration, and the hub
    /// wakes and takes the lease meanwhile: nothing yielded, so the harness still stands `.mine`.
    /// The next words go into the log for the hub and the phone's guest is never asked them,
    /// since the runner looks at the lease before it hears ahead of it.
    func testAPhoneSuspendedPastItsLeaseWhileAHubTookItDoesNotAskItsGuest() async throws {
        let db = InMemoryRecordDatabase()
        let clock = TestClock()
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("one back")), (200, reply("never")))
        let phone = harness(db, defaults: defaults, transport: transport)
        phone.adopt(PrimaryLease(database: db, device: self.phone, endpoint: nil, probe: HolderProbe(),
                                 now: { clock.wall }, monotonic: clock.now, sleep: parked))
        await phone.send("first")
        let logged1 = try await log(db).map(\.text)
        XCTAssertEqual(logged1, ["first", "one back"])
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }

        clock.advance(11)
        let hub = PrimaryLease(database: db, device: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, answers: true,
                               probe: NoSocketProbe(), now: { clock.wall }, monotonic: clock.now, sleep: parked)
        guard case .primary = try await hub.takeOver() else { return XCTFail("the hub did not take the lease") }
        // The answering loop's read, as the chat makes every few seconds: the guest is heard only
        // with a read of the log to be told of.
        await phone.refresh()
        XCTAssertTrue(phone.hasRead)

        await phone.send("second")
        let logged2 = try await log(db).map(\.text)
        XCTAssertEqual(logged2, ["first", "one back", "second"])
        XCTAssertEqual(phone.info, "Saved. Your Mac will answer here.")
        for _ in 0..<200 { await Task.yield() }
        XCTAssertEqual(transport.sent.count, 1, "the phone's guest was asked a turn the hub answers")
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }
    }

    /// A heartbeat that finds a hub's claim while nothing is said is kept for the next launch by the
    /// answering loop's pass that has nothing to answer, not only by a turn or a pass that ran.
    func testAnIdlePassKeepsTheHubsClaimAHeartbeatFound() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let phone = harness(db, defaults: defaults, transport: ScriptedTransport((200, reply("one back"))))
        let lease = PrimaryLease(database: db, device: self.phone, endpoint: nil, probe: HolderProbe(), sleep: parked)
        phone.adopt(lease)
        await phone.send("first")
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, answers: true,
                               probe: NoSocketProbe(), sleep: parked)
        guard case .primary = try await hub.takeOver() else { return XCTFail("the hub did not take the lease") }
        let renewed = try await lease.heartbeat()
        XCTAssertFalse(renewed)

        await phone.answering(every: .seconds(5))
        try await eventually("the hub's claim kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }
    }

    /// What a turn keeps is where the runner stands with the lease's own findings folded in: a
    /// heartbeat that yields to a hub while the guest answers, with the answer then failing, leaves
    /// the runner's last answer from the lease saying `.mine`, and the hub's claim is what is kept.
    func testATurnKeepsTheHubsClaimAHeartbeatFoundWhileItRan() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let transport = ScriptedTransport((200, reply("one back")), (500, "{}"))
        let phone = harness(db, defaults: defaults, transport: transport)
        let lease = PrimaryLease(database: db, device: self.phone, endpoint: nil, probe: HolderProbe(), sleep: parked)
        phone.adopt(lease)
        await phone.send("first")
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, answers: true,
                               probe: NoSocketProbe(), sleep: parked)
        transport.duringRequest = {
            _ = try? await hub.takeOver()
            _ = try? await lease.heartbeat()
        }

        await phone.send("second")
        let logged3 = try await log(db).map(\.text)
        XCTAssertEqual(logged3, ["first", "one back", "second"])
        XCTAssertEqual(transport.sent.count, 2)
        try await eventually("the hub's claim kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }
    }

    func testNotPrimaryWritesTheTurnAsALimbAndThePrimaryAnswersIt() async throws {
        let db = InMemoryRecordDatabase()
        let phoneTransport = ScriptedTransport((200, reply("one back")))
        let phone = harness(db, defaults: makeDefaults(), transport: phoneTransport)
        await phone.send("one")

        // A hub takes the lease over the phone; the phone yields to it.
        let hubLease = try await claim(db, as: "hub")

        await phone.send("two")

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["one", "one back", "two"], "the words are in the log, unanswered")
        guard turns.count == 3 else { return XCTFail("expected 3 turns in the log, found \(turns.map(\.text))") }
        XCTAssertEqual(turns[2].ref.device, self.phone)
        XCTAssertEqual(turns[2].role, .person)
        XCTAssertEqual(phoneTransport.sent.count, 1, "a device that is not primary does not call the model")
        XCTAssertTrue(phone.waiting.isEmpty)
        XCTAssertNil(phone.error)
        let info = try XCTUnwrap(phone.info)
        XCTAssertTrue(info.hasPrefix("Saved. hub will answer"), info)
        XCTAssertEqual(ChatNotices.Said(phone).notice, .info(info), "the harness's info is not the bar's notice")

        // The phone's own pass leaves the answer to the primary.
        await phone.answerPending()
        XCTAssertEqual(phoneTransport.sent.count, 1)
        XCTAssertNil(phone.error)

        let hubTransport = ScriptedTransport((200, reply("two back")))
        let hub = harness(db, device: DeviceID("hub"), defaults: makeDefaults(), transport: hubTransport)
        hub.adopt(hubLease)
        await hub.answerPending()

        let answered = try await log(db)
        XCTAssertEqual(answered.map(\.text), ["one", "one back", "two", "two back"])
        guard answered.count == 4 else { return XCTFail("expected 4 turns in the log, found \(answered.map(\.text))") }
        XCTAssertEqual(answered[3].parents, [answered[2].ref])
        XCTAssertEqual(answered[3].ref.device, DeviceID("hub"))
        // The hub's guest has seen none of the log, so it is sent one input: the log so far, oldest
        // first, then the words. Written out rather than rendered, so the order is held here.
        XCTAssertEqual(hubTransport.sent, [[
            "[The conversation so far, from the log on their devices — the last 2 turns, oldest first:]\n\n"
                + "Them: one\n\nYou, answering on another device: one back\n\n[They now say:]\n\ntwo",
        ]])
        XCTAssertEqual(phoneTransport.sent.count, 1)
    }

    // MARK: Displacement

    func testALeaseLostDuringTheModelCallWritesNoReplyAndSaysWhere() async throws {
        let db = InMemoryRecordDatabase()
        let hubLease = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                                    sleep: parked)
        let transport = ScriptedTransport((200, reply("second brain")))
        transport.duringRequest = { _ = try? await hubLease.acquire() }
        let phone = harness(db, defaults: makeDefaults(), transport: transport)

        await phone.send("hello")

        XCTAssertEqual(transport.sent, [["hello"]], "the model was asked")
        let read12 = try await log(db).map(\.text)
        XCTAssertEqual(read12, ["hello"], "a displaced device writes no reply")
        XCTAssertFalse(phone.turns.contains { $0.role == .assistant })
        XCTAssertEqual(phone.error, Harness.describe(TurnRunnerError.displaced))
        XCTAssertTrue(phone.waiting.isEmpty, "the words are in the log, so nothing is owed on this device")
        let hubHolds = await hubLease.isPrimary()
        XCTAssertTrue(hubHolds)

        let hubTransport = ScriptedTransport((200, reply("from the hub")))
        let hub = harness(db, device: DeviceID("hub"), defaults: makeDefaults(), transport: hubTransport)
        hub.adopt(hubLease)
        await hub.answerPending()
        let read13 = try await log(db).map(\.text)
        XCTAssertEqual(read13, ["hello", "from the hub"])
    }

    func testAReplyIsSavedWhenTheLeasesHeartbeatsRanLateAndNoOtherDeviceClaimed() async throws {
        let db = InMemoryRecordDatabase()
        let clock = TestClock()
        let transport = ScriptedTransport((200, reply("a long answer")))
        // The answer outlasts the lease and no heartbeat lands: the only primary, late.
        transport.duringRequest = { clock.advance(34) }
        let phone = harness(db, defaults: makeDefaults(), transport: transport)
        phone.adopt(PrimaryLease(database: db, device: self.phone, endpoint: nil, probe: NoSocketProbe(),
                                 now: { clock.wall }, monotonic: clock.now, sleep: parked))

        await phone.send("hello")

        let read = try await log(db).map(\.text)
        XCTAssertEqual(read, ["hello", "a long answer"], "the reply is saved under a fresh claim")
        XCTAssertNil(phone.error)
        XCTAssertEqual(phone.turns.map(\.text), ["hello", "a long answer"])
        XCTAssertEqual(transport.sent, [["hello"]])
    }

    func testADisplacedReplyIsWrittenByTheNextPassWithoutAskingAgainOnceTheTakerIsGone() async throws {
        let db = InMemoryRecordDatabase()
        let clock = TestClock()
        let hubLease = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                                    now: { clock.wall }, monotonic: clock.now, sleep: parked)
        let transport = ScriptedTransport((200, reply("the guest's answer")))
        transport.duringRequest = { _ = try? await hubLease.acquire() }
        let phone = harness(db, defaults: makeDefaults(), transport: transport)
        phone.adopt(PrimaryLease(database: db, device: self.phone, endpoint: nil, probe: NoSocketProbe(),
                                 now: { clock.wall }, monotonic: clock.now, sleep: parked))

        await phone.send("hello")
        let displaced = try await log(db).map(\.text)
        XCTAssertEqual(displaced, ["hello"])
        XCTAssertEqual(phone.error, Harness.describe(TurnRunnerError.displaced))

        // The taker never answers and its lease lapses: the phone's next pass claims, and writes
        // the reply its guest already finished rather than asking for another.
        clock.advance(11)
        await phone.answerPending()

        let read = try await log(db).map(\.text)
        XCTAssertEqual(read, ["hello", "the guest's answer"])
        XCTAssertEqual(phone.turns.map(\.text), ["hello", "the guest's answer"])
        XCTAssertEqual(transport.sent, [["hello"]], "the guest is not asked a second time")
        XCTAssertNil(phone.error)
    }

    /// #148. Mutant: the lease dropped with its heartbeats running, which every other device then
    /// defers to for as long as the app is open.
    func testEveryEndOfALoginLetsTheLeaseGo() async throws {
        let ends: [(String, @MainActor (Harness) async -> Void)] = [
            ("sign-out", { await $0.forget() }), ("sign-out to a client", { await $0.becomeClient() }), ("login gone", { await $0.letLeaseGo() }),
        ]
        for (name, end) in ends {
            let db = InMemoryRecordDatabase()
            let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
            let lease = PrimaryLease(database: db, device: phone, endpoint: nil, answers: true, probe: HolderProbe(), sleep: parked)
            guard case .primary = try await lease.acquire() else { return XCTFail("claim") }
            harness.adopt(lease)
            await end(harness)
            let holds = await lease.isPrimary()
            XCTAssertFalse(holds, "\(name) left the lease renewing")
        }
    }

    // MARK: A turn left for a Mac to start the mind for

    /// A log a Mac last answered, and the phone with it on the screen.
    private func leftToAMac(_ db: InMemoryRecordDatabase, defaults: UserDefaults? = nil, transport: ScriptedTransport, life: LoginLife = LoginLife(),
                            pause: @escaping @Sendable (Duration) async throws -> Void) async throws -> (Harness, DeviceID) {
        let mac = DeviceID("mac-" + UUID().uuidString.lowercased())
        try await limb(db, "hello")
        let log = TurnLog(database: db)
        _ = try await log.writer(for: mac).append(.assistant, "hi", continuing: try await log.read())
        let harness = harness(db, defaults: defaults ?? makeDefaults(), transport: transport, pause: pause, life: life)
        await harness.refresh()
        return (harness, mac)
    }

    /// Mutant: the wait suspended with the app, so a send and a lock leave the turn unanswered.
    func testATurnWaitingForAMacIsAnsweredHereAsTheAppLeavesTheFront() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats()
        let (harness, _) = try await leftToAMac(db, transport: ScriptedTransport((200, reply("Tonight."))), pause: { try await beats.pause($0) })
        XCTAssertNil(harness.answerBeforeLeaving(), "nothing waits")
        await harness.send("bins?")
        let before = try await log(db).map(\.text)
        XCTAssertEqual(before, ["hello", "hi", "bins?"], "control: the turn was not left to the Mac")
        let leaving = try XCTUnwrap(harness.answerBeforeLeaving())
        await leaving.value
        let after = try await log(db).map(\.text)
        XCTAssertEqual(after, ["hello", "hi", "bins?", "Tonight."])
        XCTAssertNil(harness.answerBeforeLeaving())
    }

    /// Mutant: the wait outliving the login, and claiming for a device that cannot answer.
    func testALoginThatEndsTakesTheTurnsWaitWithIt() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats()
        let transport = ScriptedTransport((200, reply("Tonight.")))
        let (harness, _) = try await leftToAMac(db, transport: transport, pause: { try await beats.pause($0) })
        await harness.send("bins?")
        try await eventually("the wait") { await beats.passes >= 1 }
        await harness.letLeaseGo()
        await beats.tick()
        for _ in 0..<200 { await Task.yield() }
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease, "the lease was claimed after the login ended")
        XCTAssertTrue(transport.sent.isEmpty)
    }

    /// The phone going to the background asks up to three times. Mutant: the login ending between
    /// two of them, and the next claiming the lease again for a device that is signed out.
    func testALoginThatEndsBetweenTheLeavingPassesIsClaimedForNoMore() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats(), life = LoginLife()
        let transport = ScriptedTransport((500, "{}"), (200, reply("Tonight.")))
        let (harness, _) = try await leftToAMac(db, transport: transport, life: life, pause: { try await beats.pause($0) })
        life.onEnd(awaiting: { await harness.letLeaseGo() })
        await harness.send("bins?")
        try await eventually("the wait for the Mac") { await beats.passes == 1 }
        let leaving = try XCTUnwrap(harness.answerBeforeLeaving())
        try await eventually("the pause between two passes") { await beats.passes == 2 }
        XCTAssertEqual(transport.sent.count, 1, "control: the first pass asked and failed")
        let held = await db.current(Lease.recordID)
        await SigningOut.midFlight(life, reached: { transport.sent.count == 1 }) { Task { await beats.tick() } }
        await leaving.value
        XCTAssertEqual(transport.sent.count, 1)
        let after = await db.current(Lease.recordID)
        XCTAssertEqual(after, held, "the lease was claimed after the login ended")
    }

    /// Mutant: the loop outliving the login, and its next pass claiming.
    func testTheLoopEndsWithTheLoginAndNoLaterPassClaims() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats(), life = LoginLife()
        let transport = ScriptedTransport((200, reply("Tonight.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport, pause: { try await beats.pause($0) }, life: life)
        life.onEnd(awaiting: { await harness.letLeaseGo() })
        let loop = Task { await harness.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes == 1 }
        await SigningOut.now(life)
        try await limb(db, "bins?")
        await beats.tick()
        let over = Answers()
        let watching = Task { await loop.value; await over.set(true) }
        defer { loop.cancel(); watching.cancel() }
        try await eventually("the loop's end") { await over.value == true }
        // Nor does a pass asked for with no login standing.
        await harness.answerPending()
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease)
        XCTAssertTrue(transport.sent.isEmpty)
        // The next login's answers it.
        life.began()
        await harness.answerPending()
        XCTAssertEqual(transport.sent.count, 1)
    }

    /// Mutant: a send still reaching iCloud as the login ends, or the message behind it, claiming
    /// under a mark taken after.
    func testASendWhoseLoginEndsBeforeItsClaimKeepsItsWordsAndClaimsNothing() async throws {
        let db = InMemoryRecordDatabase(), life = LoginLife()
        let transport = ScriptedTransport((200, reply("Tonight.")), (200, reply("Noted.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport, ensureZone: { @MainActor in
            guard life.standing else { return }
            life.end()
            await life.tornDown()
        }, life: life)
        life.onEnd(awaiting: { await harness.letLeaseGo() })
        harness.willSend("bins?")
        harness.willSend("and the recycling?")
        await harness.retry()
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease, "the lease was claimed after the login ended")
        XCTAssertTrue(transport.sent.isEmpty)
        XCTAssertEqual(harness.waiting.count, 2, "the words wait for the next login")
        XCTAssertFalse(harness.busy)
    }

    /// The phone ran the mind last, so the lapsed lease is its own and names no Mac. Mutant: the
    /// Mac, awake and standing by, told nothing.
    func testAMacIsToldOfATurnThoughAPhoneRanTheMindSince() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats(), defaults = makeDefaults()
        let mac = DeviceID("mac-" + UUID().uuidString.lowercased())
        LastHub.keep(Lease(holder: mac, endpoint: "192.168.1.20:50123", epoch: 4, expiresAt: Date(), answers: true), defaults)
        let (harness, _) = try await leftToAMac(db, defaults: defaults, transport: ScriptedTransport(), pause: { try await beats.pause($0) })
        // The phone answers a turn after the Mac's, and its lease lapses.
        try await limb(db, "and the recycling?")
        let log = TurnLog(database: db)
        _ = try await log.writer(for: phone).append(.assistant, "Thursday", continuing: try await log.read())
        let own = PrimaryLease(database: db, device: phone, endpoint: nil, answers: true, probe: NoSocketProbe(),
                               now: { Date(timeIntervalSinceNow: -3600) }, sleep: parked)
        guard case .primary = try await own.acquire() else { return XCTFail("the phone's claim") }
        await harness.refresh()
        let nudges = Nudges()
        harness.nudge = { lease, mark, _ in nudges.record(lease, mark); return false }
        await harness.send("bins?")
        try await eventually("the nudge") { nudges.calls.count == 1 }
        XCTAssertEqual(nudges.calls.first?.0.holder, mac)
        XCTAssertEqual(nudges.calls.first?.0.epoch, 4)
        let said = try await self.log(db).map(\.text)
        XCTAssertEqual(said, ["hello", "hi", "and the recycling?", "Thursday", "bins?"], "the turn was left to the Mac")
    }

    // MARK: Handover

    @MainActor private final class Passes { var count = 0 }

    /// Holds whoever comes to it until it is opened.
    private actor Door {
        private var isOpen = false
        private var waiter: CheckedContinuation<Void, Never>?
        var waiting: Bool { waiter != nil }
        func pass() async { if !isOpen { await withCheckedContinuation { waiter = $0 } } }
        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    /// "Run Topo here": the pad takes the mind from the phone that is answering, answers what is
    /// said on it, and the phone's next turn is the pad's to answer. Then back.
    func testRunningTopoHereMovesTheMindAndBack() async throws {
        let db = InMemoryRecordDatabase()
        let phoneTransport = ScriptedTransport((200, reply("one back")), (200, reply("four back")))
        let padTransport = ScriptedTransport((200, reply("two back")), (200, reply("three back")))
        let phoneHarness = harness(db, defaults: makeDefaults(), transport: phoneTransport)
        let padHarness = harness(db, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: padTransport)

        await phoneHarness.send("one")
        let took = await padHarness.runHere()
        XCTAssertTrue(took)
        XCTAssertFalse(padHarness.runsElsewhere)
        await padHarness.send("two")
        await phoneHarness.send("three")
        await padHarness.answerPending()
        XCTAssertEqual(phoneTransport.sent.count, 1, "the displaced phone asked its model")

        let back = await phoneHarness.runHere()
        XCTAssertTrue(back)
        await phoneHarness.send("four")
        await padHarness.answerPending()
        let read = try await log(db).map(\.text)
        XCTAssertEqual(read, ["one", "one back", "two", "two back", "three", "three back", "four", "four back"])
        XCTAssertEqual(padTransport.sent.count, 2)
    }

    /// A device not signed in to Claude sends as any other does: its words go in the log for a
    /// device that is, it claims nothing, and it can take nothing.
    func testADeviceNotSignedInSendsAndNeverAnswers() async throws {
        let db = InMemoryRecordDatabase()
        let padTransport = ScriptedTransport()
        let pad = harness(db, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: padTransport)
        pad.runsMind = { false }
        await pad.send("bins?")
        await pad.answerPending()
        XCTAssertNil(pad.error)
        XCTAssertTrue(pad.waiting.isEmpty)
        let read = try await log(db).map(\.text)
        XCTAssertEqual(read, ["bins?"])
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease, "a device that cannot run the mind claimed it")
        let took = await pad.runHere()
        XCTAssertFalse(took)

        let phoneTransport = ScriptedTransport((200, reply("tomorrow")))
        let phone = harness(db, defaults: makeDefaults(), transport: phoneTransport)
        // The sender goes first, then the phone, which has run nothing yet.
        try await eventually("the phone to answer in its place") {
            await phone.answerPending()
            return try await self.log(db).count == 2
        }
        await pad.refresh()
        XCTAssertEqual(pad.turns.map(\.text), ["bins?", "tomorrow"])
        XCTAssertEqual(padTransport.sent.count, 0)
    }

    /// Signed out, the device is a client: its chat reads the log and sends to it. Mutant: the
    /// ended login's epoch, never current again, ending the loop at once and holding every send.
    func testADeviceSignedOutGoesOnReadingAndSendingAndClaimsNothing() async throws {
        let db = InMemoryRecordDatabase(), beats = Beats(), life = LoginLife()
        let transport = ScriptedTransport((200, reply("never")))
        let pad = harness(db, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: transport, pause: { interval in
            // The loop's own pauses alone: the send's timer (`answerIfNobodyDoes`) waits beside
            // them, and `Beats` holds one waiter.
            guard interval == .seconds(5) else { throw CancellationError() }
            try await beats.pause(interval)
        }, life: life)
        life.onEnd(awaiting: { await pad.letLeaseGo() })
        await SigningOut.now(life)
        pad.runsMind = { false }
        let loop = Task { await pad.answering(every: .seconds(5)) }
        defer { loop.cancel() }
        try await eventually("the first pass") { await beats.passes == 1 }
        await pad.send("bins?")
        XCTAssertTrue(pad.waiting.isEmpty)
        XCTAssertNil(pad.error)
        let log = TurnLog(database: db)
        _ = try await log.writer(for: DeviceID("ios-phone")).append(.assistant, "tomorrow", continuing: try await log.read())
        await beats.tick()
        try await eventually("the loop to read the reply") { pad.turns.map(\.text) == ["bins?", "tomorrow"] }
        try await limb(db, "and the recycling?")
        await beats.tick()
        try await eventually("the pass after it") { pad.turns.count == 3 }
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease)
        XCTAssertTrue(transport.sent.isEmpty)
    }

    /// "Run Topo here" pressed while a sign-out is putting what was said in the log. Mutant: the
    /// lease taken by a device about to have no login, and renewed for as long as the app is open.
    func testRunningTopoHereDuringASignOutTakesNothing() async throws {
        let db = InMemoryRecordDatabase()
        let held = HeldReads(db)
        let harness = harness(held, defaults: makeDefaults(), transport: ScriptedTransport())
        harness.willSend("bins?")
        await held.holdNext()
        let signOut = Task { await harness.becomeClient() }
        try await eventually("the sign-out at the log") { await held.holding }
        let took = await harness.runHere()
        XCTAssertFalse(took)
        await held.release()
        await signOut.value
        XCTAssertEqual(harness.leaving, 0)
        let lease = await db.current(Lease.recordID)
        XCTAssertNil(lease)
        let read = try await log(db).map(\.text)
        XCTAssertEqual(read, ["bins?"])
    }

    /// A sign-out the app died in, finished at the next launch of a device that stays a client, with
    /// words waiting. Mutants: the harness's own forget, which drops them; the guest left as it was.
    func testFinishingASignOutForgetsTheGuestAndKeepsTheWords() async throws {
        let forgotten = LockedBox(0)
        let phone = Harness(database: InMemoryRecordDatabase(), device: DeviceID("ios-me"), ensureZone: {}, defaults: makeDefaults(),
                            brain: ForgetsCounted(forgotten: forgotten), leaseSleep: parked,
                            pause: { _ in throw CancellationError() }, life: LoginLife())
        phone.willSend("bins?")
        await phone.forgetGuest()
        XCTAssertEqual(forgotten.with { $0 }, 1)
        XCTAssertTrue(phone.hasWaiting, "what waits is the device's, and goes to the log")
    }

    /// A sign-out with iCloud stalled. Mutants: the log asked with nothing waiting, and the wait
    /// for it unbounded, either of which leaves the login in place for as long as iCloud is away.
    func testASignOutWaitsForNoStalledLogAndKeepsTheWords() async throws {
        let db = InMemoryRecordDatabase(), held = HeldReads(db)
        let quiet = harness(held, defaults: makeDefaults(), transport: ScriptedTransport())
        quiet.handOverBound = .milliseconds(100)
        await held.holdNext()
        await quiet.becomeClient()
        let asked = await held.holding
        XCTAssertFalse(asked, "the log was asked with nothing waiting")

        // The hold set above is still to be taken: the hand-over's first read stalls.
        let pad = harness(held, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: ScriptedTransport())
        pad.handOverBound = .milliseconds(100)
        pad.willSend("bins?")
        let began = Date()
        await pad.becomeClient()
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        let stalled = await held.holding
        XCTAssertTrue(stalled, "control: the log never stalled")
        XCTAssertEqual(pad.waiting, ["bins?"])
        XCTAssertFalse(pad.busy)
        XCTAssertEqual(pad.leaving, 0)
        await held.release()
        // The chat it goes on with sends them, once.
        pad.runsMind = { false }
        await pad.retry()
        for _ in 0..<200 { await Task.yield() }
        XCTAssertTrue(pad.waiting.isEmpty)
        let read = try await log(db).map(\.text)
        XCTAssertEqual(read, ["bins?"])
    }

    /// "Run Topo here" still at iCloud when its login ends and the next begins. Mutant: the lease
    /// taken from the device that is answering, for a press the new login never made.
    func testRunningTopoHereEndsWithTheLoginItWasPressedUnder() async throws {
        let db = InMemoryRecordDatabase(), life = LoginLife(), door = Door()
        let other = PrimaryLease(database: db, device: DeviceID("ios-other"), endpoint: nil, answers: true, probe: HolderProbe(), sleep: parked)
        guard case .primary = try await other.acquire() else { return XCTFail("claim") }
        let pad = harness(db, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: ScriptedTransport(),
                          ensureZone: { await door.pass() }, life: life)
        life.onEnd(awaiting: { await pad.letLeaseGo() })
        let press = Task { await pad.runHere() }
        try await eventually("the press at iCloud") { await door.waiting }
        await SigningOut.now(life)
        await door.open()
        let took = await press.value
        XCTAssertFalse(took)
        let holder = await db.current(Lease.recordID).flatMap(Lease.init(record:))?.holder
        XCTAssertEqual(holder, DeviceID("ios-other"))
        // Control: pressed under the next login, it is taken.
        life.began()
        let again = await pad.runHere()
        XCTAssertTrue(again)
        await other.abandon()
    }

    /// "Run Topo here" with the lease already asked for when its login ends. Mutant: the ended
    /// login's take told as another device's, or as a failure, over what comes next.
    func testATakeAtTheLeaseWhenItsLoginEndsSaysNothing() async throws {
        let db = InMemoryRecordDatabase(), held = HeldReads(db), life = LoginLife()
        let pad = harness(held, device: DeviceID("ios-pad"), defaults: makeDefaults(), transport: ScriptedTransport(), life: life)
        life.onEnd(awaiting: { await pad.letLeaseGo() })
        for error in [nil, Unexpected()] as [(any Error)?] {
            // The runner is made by this one, so the next press's first read is the lease's.
            let first = await pad.runHere()
            XCTAssertTrue(first)
            await held.holdNext()
            let press = Task { await pad.runHere() }
            try await eventually("the press at the lease") { await held.holding }
            await SigningOut.now(life)
            await held.release(throwing: error)
            let took = await press.value
            XCTAssertFalse(took)
            XCTAssertNil(pad.failure)
            life.began()
        }
    }

    /// The phone runs the mind with a Mac in the log, and its lease lapses with Topo in front.
    /// Mutants: nothing taking it back, so the Mac is first for the next turn; one that lapsed
    /// while the app was away taken back; and the Mac's claim taken from it.
    func testALeaseThatLapsesInFrontIsTakenBackAndOneThatLapsesAwayIsNot() async throws {
        let db = InMemoryRecordDatabase(), clock = LeaseClock(), beats = Beats(), me = DeviceID("ios-me")
        let log = TurnLog(database: db), mac = DeviceID("mac-" + UUID().uuidString.lowercased())
        try await limb(db, "one")
        _ = try await log.writer(for: mac).append(.assistant, "one back", continuing: try await log.read())
        let phone = harness(db, device: me, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("two back"))),
                            pause: { try await beats.pause($0) })
        let lease = PrimaryLease(database: db, device: me, endpoint: nil, answers: true, probe: HolderProbe(for: me),
                                 now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        phone.adopt(lease)
        phone.inFront = true
        let took = await phone.runHere()
        XCTAssertTrue(took)
        let loop = Task { await phone.answering(every: .seconds(5)) }
        defer { loop.cancel() }
        try await eventually("the first pass") { await beats.passes == 1 }

        // In front, by the loop.
        clock.advance(60)
        var holds = await lease.isPrimary()
        XCTAssertFalse(holds, "control: the lease never lapsed")
        await beats.tick()
        try await eventually("the second pass") { await beats.passes == 2 }
        holds = await lease.isPrimary()
        XCTAssertTrue(holds)

        // In front, by a send before the loop's next pass.
        clock.advance(60)
        await phone.send("two")
        XCTAssertEqual(phone.turns.last?.text, "two back")
        XCTAssertEqual(phone.turns.last?.ref.device, me)

        // Away.
        phone.inFront = false
        clock.advance(60)
        phone.inFront = true
        await beats.tick()
        try await eventually("the pass back in front") { await beats.passes == 3 }
        holds = await lease.isPrimary()
        XCTAssertFalse(holds)

        // In front, with the Mac having claimed.
        let again = await phone.runHere()
        XCTAssertTrue(again)
        try await eventually("the pass after the take") { await beats.passes == 4 }
        clock.advance(60)
        let macs = PrimaryLease(database: db, device: mac, endpoint: nil, answers: true, probe: HolderProbe(for: mac),
                                now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        guard case .primary = try await macs.acquire() else { return XCTFail("claim") }
        await beats.tick()
        try await eventually("the pass after the claim") { await beats.passes == 5 }
        let holder = await db.current(Lease.recordID).flatMap(Lease.init(record:))?.holder
        XCTAssertEqual(holder, mac)
    }

    /// The lease lapses while the brain is at a turn, and the loop passes. Mutant: the loop taking
    /// it back beside the turn, whose reply is then refused if that take-back is slow to answer.
    func testALeaseThatLapsesUnderATurnIsLeftToTheTurn() async throws {
        let db = InMemoryRecordDatabase(), clock = LeaseClock(), beats = Beats(), me = DeviceID("ios-me")
        let transport = ScriptedTransport((200, reply("back")))
        let phone = harness(db, device: me, defaults: makeDefaults(), transport: transport, pause: { try await beats.pause($0) })
        let lease = PrimaryLease(database: db, device: me, endpoint: nil, answers: true, probe: HolderProbe(for: me),
                                 now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        phone.adopt(lease)
        phone.inFront = true
        let took = await phone.runHere()
        XCTAssertTrue(took)
        let loop = Task { await phone.answering(every: .seconds(5)) }
        defer { loop.cancel() }
        try await eventually("the first pass") { await beats.passes == 1 }
        let held = LockedBox<Bool?>(nil)
        transport.duringRequest = {
            // The guest hears the words beside the send, which takes a lapsed lease back before its
            // turn: the lease lapses under the turn only once the person's words are saved.
            var saved = false
            for _ in 0..<500 {
                saved = (try? await TurnLog(database: db).read())?.ordered.contains { $0.role == .person && $0.ref.device == me } ?? false
                if saved { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard saved else { return }
            clock.advance(60)
            await beats.tick()
            for _ in 0..<500 {
                if await beats.passes >= 2 { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            let holds = await beats.passes >= 2 ? await lease.isPrimary() : nil
            held.with { $0 = holds }
        }
        await phone.send("one")
        XCTAssertEqual(held.with { $0 }, false, "nil is a turn never saved, or a loop that never passed during it")
        XCTAssertEqual(phone.turns.last?.text, "back")
        let holds = await lease.isPrimary()
        XCTAssertTrue(holds, "the reply's own save takes the lease back")
    }

    /// A harness no scene has put in front, as a Shortcut's in the background: its lapsed lease is
    /// left. Mutant: in front until told otherwise.
    func testALeaseThatLapsesWithNoSceneInFrontIsLeft() async throws {
        let db = InMemoryRecordDatabase(), clock = LeaseClock(), beats = Beats(), me = DeviceID("ios-me")
        let phone = harness(db, device: me, defaults: makeDefaults(), transport: ScriptedTransport(),
                            pause: { try await beats.pause($0) })
        let lease = PrimaryLease(database: db, device: me, endpoint: nil, answers: true, probe: HolderProbe(for: me),
                                 now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        phone.adopt(lease)
        let took = await phone.runHere()
        XCTAssertTrue(took)
        let loop = Task { await phone.answering(every: .seconds(5)) }
        defer { loop.cancel() }
        try await eventually("the first pass") { await beats.passes == 1 }
        clock.advance(60)
        await beats.tick()
        try await eventually("the second pass") { await beats.passes == 2 }
        let holds = await lease.isPrimary()
        XCTAssertFalse(holds)
    }

    // MARK: The answering loop

    /// A login begins over the chat: the next chat's loop starts while the last one's is still in
    /// its pass, and then that one ends. Mutant: the old loop's end taken for the end of the loop,
    /// so a push wakes nothing; the old loop's pause put over the next one's, so a wake cuts short
    /// a pause already over.
    func testALoopThatEndsLateLeavesTheNextOneToWake() async throws {
        let pauses = Passes()
        let phone = harness(InMemoryRecordDatabase(), defaults: makeDefaults(), transport: ScriptedTransport(),
                            pause: { _ in
                                await MainActor.run { pauses.count += 1 }
                                try await Task.sleep(for: .seconds(3600))
                            })
        let door = Door()
        let passes = Passes()
        phone.onPass = {
            passes.count += 1
            if passes.count == 1 { await door.pass() }
        }
        let last = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first loop's pass") { await door.waiting }
        last.cancel()
        let next = Task { await phone.answering(every: .seconds(5)) }
        defer { next.cancel() }
        try await eventually("the next loop's pause") { passes.count == 2 && pauses.count == 1 }
        await door.open()
        await last.value
        let push = Task { await phone.wake() }
        defer { push.cancel() }
        try await eventually("the wake's pass") { passes.count == 3 }
        await push.value
    }

    /// A push's wake is told its pass is over when the login ends during that pass. Mutant: a loop
    /// that returns without resuming the wakes it took.
    func testAWakeIsLetGoWhenTheLoginEndsDuringItsPass() async throws {
        let pauses = Passes(), passes = Passes(), done = Passes()
        let phone = harness(InMemoryRecordDatabase(), defaults: makeDefaults(), transport: ScriptedTransport(),
                            pause: { _ in
                                await MainActor.run { pauses.count += 1 }
                                try await Task.sleep(for: .seconds(3600))
                            })
        let door = Door()
        phone.onPass = {
            passes.count += 1
            if passes.count == 2 { await door.pass() }
        }
        let loop = Task { await phone.answering(every: .seconds(5)) }
        defer { loop.cancel() }
        try await eventually("the loop's pause") { pauses.count == 1 }
        let push = Task { await phone.wake(); done.count = 1 }
        defer { push.cancel() }
        try await eventually("the wake's pass") { await door.waiting }
        await phone.becomeClient()
        await door.open()
        try await eventually("the wake's return") { done.count == 1 }
    }

    func testTheAnsweringLoopAnswersWhileRunningAndNothingOnceStopped() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("first back")), (200, reply("second back")),
                                          (200, reply("third back")))
        let beats = Beats()
        let phone = harness(db, defaults: makeDefaults(), transport: transport, pause: { try await beats.pause($0) })
        try await limb(db, "first")

        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes >= 1 }
        let read18 = try await log(db).map(\.text)
        XCTAssertEqual(read18, ["first", "first back"])
        XCTAssertEqual(phone.turns.map(\.text), ["first", "first back"], "the pass refreshed the screen")
        let intervals = await beats.intervals
        XCTAssertEqual(intervals, [.seconds(5)])

        try await limb(db, "second")
        await beats.tick()
        try await eventually("the second pass") { await beats.passes >= 2 }
        let read19 = try await log(db).map(\.text)
        XCTAssertEqual(read19, ["first", "first back", "second", "second back"])

        // The chat closes: the loop's task is cancelled, and the loop returns.
        open.cancel()
        await open.value
        try await limb(db, "third")
        XCTAssertEqual(transport.sent.count, 2)
        let passesWhileClosed = await beats.passes
        XCTAssertEqual(passesWhileClosed, 2)

        // The chat opens again: a new loop answers what arrived while it was closed.
        let reopened = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the pass after reopening") { await beats.passes >= 3 }
        reopened.cancel()
        await reopened.value
        let read20 = try await log(db).map(\.text)
        XCTAssertEqual(read20,
                       ["first", "first back", "second", "second back", "third", "third back"])
        XCTAssertEqual(transport.sent.count, 3)
    }

    /// The phone idle in the chat on 2026-10-25: every pass read the log twice, once for the
    /// screen and once more in the runner, three hundred milliseconds apart, to find the same
    /// nothing, two round trips and two fetches by ID every five seconds. A pass whose read shows
    /// nothing to answer reads once and asks the runner nothing; one that shows a limb's turn
    /// still answers it.
    func testAnIdlePassReadsTheLogOnceAndALimbsTurnIsStillAnswered() async throws {
        let memory = InMemoryRecordDatabase()
        let db = CountingDatabase(memory)
        let transport = ScriptedTransport((200, reply("first back")), (200, reply("second back")))
        let beats = Beats()
        let phone = harness(db, defaults: makeDefaults(), transport: transport, pause: { try await beats.pause($0) })
        try await limb(memory, "first")

        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes >= 1 }
        let answered = try await log(memory).map(\.text)
        XCTAssertEqual(answered, ["first", "first back"])

        let before = await db.reads(ofType: Turn.recordType)
        await beats.tick()
        try await eventually("an idle pass") { await beats.passes >= 2 }
        let during = await db.reads(ofType: Turn.recordType) - before
        XCTAssertEqual(during, 1, "an idle pass reads the log once, for the screen, and the runner is not asked")
        XCTAssertEqual(transport.sent.count, 1)

        try await limb(memory, "second")
        await beats.tick()
        try await eventually("the pass that answers the limb") { await beats.passes >= 3 }
        let both = try await log(memory).map(\.text)
        XCTAssertEqual(both, ["first", "first back", "second", "second back"])
        XCTAssertEqual(transport.sent.count, 2)

        open.cancel()
        await open.value
    }

    /// What a silent push does: a limb writes, and the paused loop answers with no tick of its
    /// pause, through the loop rather than beside it.
    func testAWakeRunsTheNextPassWithoutWaitingOutThePause() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("first back")), (200, reply("second back")))
        let beats = Beats()
        let phone = harness(db, defaults: makeDefaults(), transport: transport, pause: { try await beats.pause($0) })
        try await limb(db, "first")

        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes >= 1 }

        try await limb(db, "second")
        await phone.wake()
        let woken = try await log(db).map(\.text)
        XCTAssertEqual(woken, ["first", "first back", "second", "second back"], "the wake returns once its pass has run")
        XCTAssertEqual(phone.turns.map(\.text), woken)
        try await eventually("the loop pausing again") { await beats.passes >= 2 }
        XCTAssertEqual(transport.sent.count, 2, "one model call per turn: no pass ran beside the loop's")

        open.cancel()
        await open.value
        // Nothing is answering, so a push that lands now wakes nothing and does not wait.
        await phone.wake()
        XCTAssertEqual(transport.sent.count, 2)
    }

    // MARK: The line that stopped, sent again by the loop

    /// The phone on 2026-09-26: a typed turn stops the line because iCloud is out of reach —
    /// reads refused, so the writer cannot be made and the transcript cannot be read — and the
    /// chat says Topo will try again. For ten passes the log cannot be read, and a pass that
    /// cannot read makes no attempt and counts for nothing. The first pass whose read gets
    /// through sends the line, under the nonce it was first said with, with nobody pressing
    /// anything and no relaunch, and the read failure it was showing goes.
    func testTheLoopSendsAStoppedLineOnTheFirstPassThatCanRead() async throws {
        let memory = InMemoryRecordDatabase()
        let db = FailingDatabase(memory)
        await db.refuseReads(true)
        let beats = Beats()
        let clock = TestClock()
        let attempts = Attempts()
        let seen = Seen()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport((200, reply("Done."))),
                            ensureZone: { await attempts.noteIfSending(seen, pass: await beats.passes + 1) },
                            pause: { try await beats.pause($0) }, now: clock.now)
        seen.harness = phone
        await phone.send("water the plants")
        XCTAssertEqual(phone.waiting, ["water the plants"], "the turn went while iCloud was out of reach")
        XCTAssertTrue(phone.hasWaiting)
        let nonce = try XCTUnwrap(phone.owed.first?.nonce)
        await attempts.reset()

        let open = Task { await phone.answering(every: .seconds(5)) }
        for pass in 1...10 {
            try await eventually("pass \(pass)") { await beats.passes >= pass }
            if pass < 10 {
                clock.advance(5)
                await beats.tick()
            }
        }
        let whileUnread = await attempts.passes
        XCTAssertEqual(whileUnread, [], "a pass that could not read the log tried to send the line")
        XCTAssertEqual(phone.waiting, ["water the plants"])
        XCTAssertNotNil(phone.error, "the chat does not say why the turn is waiting")

        await db.refuseReads(false)
        clock.advance(5)
        await beats.tick()
        try await eventually("pass 11") { await beats.passes >= 11 }
        open.cancel()
        await open.value

        XCTAssertTrue(phone.waiting.isEmpty, "the first pass that could read did not send the line")
        let sent = await attempts.passes
        XCTAssertEqual(sent, [11])
        let turns = try await log(memory)
        XCTAssertEqual(turns.map(\.text), ["water the plants", "Done."], "the loop did not send the stopped line")
        XCTAssertEqual(turns.first?.nonce, nonce, "the retry said the words under a second nonce")
        XCTAssertNil(phone.error, "the chat still says the read failed")
    }

    /// The log can be read, the zone cannot be reached, and the loop keeps trying and backs off
    /// in time as it fails: at five seconds a pass, the first attempt on the first pass, then one,
    /// two, four and eight intervals after each failure, then twelve for good. An attempt is the
    /// line being sent (the harness busy), counted by the pass it ran in; the answering pass's
    /// own reach for the zone is not one.
    func testTheLoopBacksOffWhileTheLineKeepsFailing() async throws {
        let db = InMemoryRecordDatabase()
        let beats = Beats()
        let clock = TestClock()
        let attempts = Attempts()
        let seen = Seen()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                            ensureZone: {
                                await attempts.noteIfSending(seen, pass: await beats.passes + 1)
                                throw RecordDatabaseError.unavailable(underlying: Unexpected())
                            },
                            pause: { try await beats.pause($0) }, now: clock.now)
        seen.harness = phone
        await phone.send("water the plants")
        await attempts.reset()

        let open = Task { await phone.answering(every: .seconds(5)) }
        for pass in 1...41 {
            try await eventually("pass \(pass)") { await beats.passes >= pass }
            clock.advance(5)
            await beats.tick()
        }
        open.cancel()
        await open.value

        let passes = await attempts.passes
        XCTAssertEqual(passes, [1, 2, 4, 8, 16, 28, 40], "the loop's attempts are not backing off as they fail")
        XCTAssertEqual(phone.waiting, ["water the plants"])
    }

    /// A push wakes the loop for a pass now, and pushes can come thick and fast. The backoff is
    /// time from the failed attempt, so twelve wakes with no time passing send the line not once
    /// more; the first wake after the interval has passed sends it.
    func testWakesDoNotBringTheNextAttemptForward() async throws {
        let db = InMemoryRecordDatabase()
        let beats = Beats()
        let clock = TestClock()
        let attempts = Attempts()
        let seen = Seen()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                            ensureZone: {
                                await attempts.noteIfSending(seen, pass: await beats.passes + 1)
                                throw RecordDatabaseError.unavailable(underlying: Unexpected())
                            },
                            pause: { try await beats.pause($0) }, now: clock.now)
        seen.harness = phone
        await phone.send("water the plants")
        await attempts.reset()

        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes >= 1 }
        let first = await attempts.passes.count
        XCTAssertEqual(first, 1, "the first pass did not send the stopped line")

        for _ in 1...12 { await phone.wake() }
        let afterWakes = await attempts.passes.count
        XCTAssertEqual(afterWakes, 1, "twelve wakes in no time sent the line \(afterWakes - 1) more times")

        clock.advance(5)
        await phone.wake()
        let afterInterval = await attempts.passes.count
        XCTAssertEqual(afterInterval, 2, "the wake after the interval did not send the line")
        open.cancel()
        await open.value
    }

    /// The backoff is elapsed time, not what the phone's clock says. After the first failure and
    /// then a second, the line waits ten seconds; the person setting the clock a minute ahead and
    /// a push waking the loop does not send it early, and setting it an hour back does not hold it
    /// past the ten seconds that actually pass.
    func testSettingThePhonesClockDoesNotMoveTheNextAttempt() async throws {
        let db = InMemoryRecordDatabase()
        let beats = Beats()
        let clock = TestClock()
        let attempts = Attempts()
        let seen = Seen()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                            ensureZone: {
                                await attempts.noteIfSending(seen, pass: await beats.passes + 1)
                                throw RecordDatabaseError.unavailable(underlying: Unexpected())
                            },
                            pause: { try await beats.pause($0) }, now: clock.now)
        seen.harness = phone
        await phone.send("water the plants")
        await attempts.reset()

        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass") { await beats.passes >= 1 }
        clock.advance(5)
        await phone.wake()
        let second = await attempts.passes.count
        XCTAssertEqual(second, 2, "the attempt one interval after the first failure did not go")

        // The next attempt is due ten seconds from now.
        let before = clock.wall
        clock.setWall(by: 60)
        XCTAssertEqual(clock.wall.timeIntervalSince(before), 60)
        await phone.wake()
        let afterForward = await attempts.passes.count
        XCTAssertEqual(afterForward, 2, "setting the clock a minute ahead sent the line early")

        clock.setWall(by: -3_600)
        clock.advance(5)
        await phone.wake()
        let halfway = await attempts.passes.count
        XCTAssertEqual(halfway, 2, "the line went five seconds into a ten-second wait")
        clock.advance(5)
        await phone.wake()
        let due = await attempts.passes.count
        XCTAssertEqual(due, 3, "setting the clock an hour back held the line past the ten seconds that passed")
        open.cancel()
        await open.value
    }

    /// Sign-out starts the backoff again: a line that has failed long enough to wait most of a
    /// minute is gone with the login, and a turn said after it is sent on the next pass that can
    /// read, with no time passing, rather than when the last login's backoff said.
    func testSignOutStartsTheBackoffAgain() async throws {
        let db = InMemoryRecordDatabase()
        let beats = Beats()
        let clock = TestClock()
        let attempts = Attempts()
        let seen = Seen()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                            ensureZone: {
                                await attempts.noteIfSending(seen, pass: await beats.passes + 1)
                                throw RecordDatabaseError.unavailable(underlying: Unexpected())
                            },
                            pause: { try await beats.pause($0) }, now: clock.now)
        seen.harness = phone
        await phone.send("water the plants")
        await attempts.reset()

        let first = Task { await phone.answering(every: .seconds(5)) }
        for pass in 1...3 {
            try await eventually("pass \(pass)") { await beats.passes >= pass }
            clock.advance(5)
            await beats.tick()
        }
        try await eventually("pass 4") { await beats.passes >= 4 }
        // Attempts on passes 1, 2 and 4 have failed, the last at 15 s: the next is due at 35 s.
        let before = await attempts.passes
        XCTAssertEqual(before, [1, 2, 4])

        await phone.forget()
        await first.value
        XCTAssertTrue(phone.waiting.isEmpty, "the line outlived the sign-out")

        phone.willSend("and the ferns")
        await attempts.reset()
        let second = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("the first pass after sign-in") { await beats.passes >= 5 }
        let after = await attempts.passes
        XCTAssertEqual(after, [5], "the turn after sign-out waited out the last login's backoff")
        second.cancel()
        await second.value
    }

    /// A success clears the backoff: after a run of failures, a line that went and a new turn
    /// that stops it again is sent on the very next pass, not when the old backoff said.
    func testALineThatWentStartsItsBackoffAgain() async throws {
        let memory = InMemoryRecordDatabase()
        let db = FailingDatabase(memory)
        let zone = Switch()
        await zone.set(false)
        let beats = Beats()
        let clock = TestClock()
        let phone = harness(db, defaults: makeDefaults(),
                            transport: ScriptedTransport((200, reply("Done.")), (200, reply("Also done."))),
                            ensureZone: {
                                guard await zone.isOn else { throw RecordDatabaseError.unavailable(underlying: Unexpected()) }
                            },
                            pause: { try await beats.pause($0) }, now: clock.now)
        await phone.send("water the plants")

        let open = Task { await phone.answering(every: .seconds(5)) }
        for pass in 1...7 {
            try await eventually("pass \(pass)") { await beats.passes >= pass }
            clock.advance(5)
            await beats.tick()
        }
        try await eventually("pass 8") { await beats.passes >= 8 }
        // The loop is paused after pass 8, at 35 s. Its attempts on passes 1, 2, 4 and 8 have
        // failed; its next would be no sooner than 75 s, pass 16.
        await zone.set(true)
        await phone.retry()
        XCTAssertTrue(phone.waiting.isEmpty, "the button's retry did not send the line")

        await db.refuseReads(true)
        await phone.send("and the ferns")
        XCTAssertEqual(phone.waiting, ["and the ferns"])
        await db.refuseReads(false)
        clock.advance(5)
        await beats.tick()
        try await eventually("pass 9") { await beats.passes >= 9 }
        XCTAssertTrue(phone.waiting.isEmpty, "the backoff from before the line went was carried over")
        open.cancel()
        await open.value

        let turns = try await log(memory).filter { $0.role == .person }.map(\.text)
        XCTAssertEqual(turns, ["water the plants", "and the ferns"])
    }

    /// A failed read's notice is about the last read, so the next read that gets through takes it
    /// down, with nothing on the line to send.
    func testAReadThatGetsThroughClearsTheReadFailure() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        await db.refuseReads(true)
        await phone.refresh()
        XCTAssertEqual(phone.error, "iCloud is out of reach. Topo will try again.")
        await db.refuseReads(false)
        await phone.refresh()
        XCTAssertNil(phone.error, "a read got through and the chat still says it did not")
    }

    /// The lines `cloud` wrote since a fence line of its own, read back from the process's store,
    /// waiting for one that `done` accepts. The store stamps lines from a clock of its own, so the
    /// window opens at the fence's own stamp.
    private func cloudLines(after act: () async throws -> Void, until done: @escaping (LogLine) -> Bool) async throws -> [LogLine] {
        let fence = "cloud-fence-\(UUID().uuidString)"
        TopoLog(.cloud).error(fence)
        var since: Date?
        for _ in 0..<50 where since == nil {
            since = try UnifiedLogReader().lines(since: .distantPast).last { $0.message == fence }?.at
            if since == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let opened = try XCTUnwrap(since, "the fence never reached the store")
        try await act()
        var lines: [LogLine] = []
        for _ in 0..<50 {
            lines = try UnifiedLogReader().lines(since: opened).filter { $0.category == "cloud" && $0.message != fence }
            if lines.contains(where: done) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return lines
    }

    /// The red line's life is in the `cloud` category (#604): the read that failed, with its
    /// mapped case, CloudKit's code and its time, the line put up, and taken down by the read that
    /// got through, with no word of the line's own; at debug, the call that got through as well.
    func testTheReadFailuresLifeIsInTheCloudLines() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        LogLevels.shared.set(.cloud, .debug, for: 60)
        defer { LogLevels.shared.set(.cloud, .default) }
        let lines = try await cloudLines(after: {
            await db.refuseReads(true, with: CKError(.networkUnavailable))
            await phone.refresh()
            await db.refuseReads(false)
            await phone.refresh()
        }, until: { $0.message.hasPrefix("failure down: read after ") })
        let messages = lines.map(\.message)
        let failed = try NSRegularExpression(pattern: #"^(query|records|fetch) .+ failed in \d+ ms: unavailable \(CKError networkUnavailable 3\)$"#)
        let failures = lines.filter { failed.firstMatch(in: $0.message, range: NSRange($0.message.startIndex..., in: $0.message)) != nil }
        XCTAssertFalse(failures.isEmpty, "\(messages)")
        XCTAssertTrue(failures.allSatisfy { $0.level == "error" }, "\(lines)")
        XCTAssertTrue(messages.contains("failure up: read"), "\(messages)")
        let down = try NSRegularExpression(pattern: #"^failure down: read after \d+ s$"#)
        XCTAssertTrue(messages.contains { down.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }, "\(messages)")
        XCTAssertTrue(messages.contains { $0.contains(" ok in ") }, "\(messages)")
        XCTAssertFalse(messages.contains { $0.contains("out of reach") }, "the line's words were logged: \(messages)")
    }

    /// At off, `cloud` keeps the failed call, as an error line, and nothing else: not the red
    /// line's going up, and no call that got through.
    func testOffKeepsTheFailedCallAndNothingElse() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        LogLevels.shared.set(.cloud, .off, for: 60)
        defer { LogLevels.shared.set(.cloud, .default) }
        let lines = try await cloudLines(after: {
            await db.refuseReads(true, with: CKError(.networkUnavailable))
            await phone.refresh()
            await db.refuseReads(false)
            await phone.refresh()
        }, until: { $0.message.contains(" failed in ") })
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.allSatisfy { $0.level == "error" && $0.message.hasSuffix("unavailable (CKError networkUnavailable 3)") }, "\(lines)")
    }

    /// A failure replaced by one of another source, and then taken down, is said by source and
    /// time: never its words.
    func testAFailureReplacedByAnotherSourceIsSaidBySource() async throws {
        let read = Harness.Failure(words: "SENTINEL read words", source: .read)
        let other = Harness.Failure(words: "SENTINEL other words", source: .other)
        let lines = try await cloudLines(after: {
            var since: ContinuousClock.Instant?
            Harness.noteFailure(from: nil, to: read, since: &since)
            Harness.noteFailure(from: read, to: read, since: &since)
            Harness.noteFailure(from: read, to: other, since: &since)
            Harness.noteFailure(from: other, to: nil, since: &since)
        }, until: { $0.message.hasPrefix("failure down: other") }).map(\.message)
        XCTAssertEqual(lines, ["failure up: read", "failure now other, was read after 0 s", "failure down: other after 0 s"])
    }

    /// A read that gets through takes down the read's failure and no other, however alike their
    /// words: a turn that could not be written says "iCloud is out of reach" in the same words a
    /// failed read did, and it stands, with the turn still on the line, until the turn goes.
    func testAReadThatGetsThroughLeavesATurnsFailureInTheSameWords() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        await db.refuseReads(true)
        await phone.refresh()
        XCTAssertEqual(phone.failure, Harness.Failure(words: "iCloud is out of reach. Topo will try again.", source: .read))
        await db.refuseReads(false)
        await db.refuseWrites(true)
        await phone.send("water the plants")
        XCTAssertEqual(phone.waiting, ["water the plants"], "the turn was not written, so it is still owed")
        XCTAssertEqual(phone.failure, Harness.Failure(words: "iCloud is out of reach. Topo will try again.", source: .other),
                       "the turn's failure is not the read's")
        let read = await phone.refresh()
        XCTAssertTrue(read)
        XCTAssertEqual(phone.error, "iCloud is out of reach. Topo will try again.",
                       "a read that got through took down the failure of a turn it was not about")
    }

    // MARK: The pass's failure (#615)

    /// The answering loop, driven a pass at a time: `passes` finished so far.
    private struct Looping {
        let phone: Harness
        let beats: Beats
        let open: Task<Void, Never>
        func next(_ pass: Int) async throws {
            await beats.tick()
            try await eventually("pass \(pass)") { await beats.passes >= pass }
        }
        func stop() async {
            open.cancel()
            await open.value
        }
    }

    /// A phone whose loop has run one pass online, so its runner is made and every later pass
    /// that reads the log whole with nothing to answer takes the idle path.
    private func looping(_ db: FailingDatabase) async throws -> Looping {
        let beats = Beats()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(), pause: { try await beats.pause($0) })
        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("pass 1") { await beats.passes >= 1 }
        XCTAssertNil(phone.failure, "the first pass, online, put up a failure")
        return Looping(phone: phone, beats: beats, open: open)
    }

    /// Sam's run of build 444616: iCloud out of reach, a pass of the loop fails and its failure
    /// is the last up; iCloud back, every pass reads the log whole and has nothing to answer, so
    /// no pass reaches the runner. The line comes down on the first of them, and says so.
    func testAPassesFailureComesDownOnTheLoopsFirstIdleReadOnceICloudIsBack() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let loop = try await looping(db)
        let lines = try await cloudLines(after: {
            await db.refuseReads(true, with: CKError(.networkUnavailable))
            try await loop.next(2)
            XCTAssertEqual(loop.phone.failure?.source, .pass, "the pass's failure is not the last one up")
            await db.refuseReads(false)
            try await loop.next(3)
        }, until: { $0.message.hasPrefix("failure down:") }).map(\.message).filter { $0.hasPrefix("failure ") }
        await loop.stop()
        XCTAssertNil(loop.phone.failure, "iCloud is back and the red line stands")
        XCTAssertEqual(lines.first, "failure up: read")
        XCTAssertEqual(lines.last.map { $0.hasPrefix("failure down: pass after ") }, true, "\(lines)")
    }

    /// A pass that completes takes down its own failure and no other: a turn iCloud would not
    /// take is still owed (the guest has it, so its failure is iCloud behind), and that failure
    /// stays up through passes that read the log and complete.
    func testAPassThatCompletesLeavesATurnsFailureStanding() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let loop = try await looping(db)
        await db.refuseWrites(true)
        await loop.phone.send("water the plants")
        XCTAssertEqual(loop.phone.waiting, ["water the plants"])
        let owed = try XCTUnwrap(loop.phone.failure, "the turn iCloud would not take put nothing up")
        XCTAssertNotEqual(owed.source, .pass)
        for pass in 2...4 { try await loop.next(pass) }
        await loop.stop()
        XCTAssertEqual(loop.phone.waiting, ["water the plants"], "the turn went with writes refused")
        XCTAssertEqual(loop.phone.failure, owed, "a pass took down the failure of a turn still owed")
    }

    /// With no runner made yet, the loop asks the pass whatever its read showed, so the pass that
    /// completes is what takes its own failure down: iCloud out of reach from the launch, then
    /// back.
    func testAPassThatCompletesTakesDownItsOwnFailure() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        await db.refuseReads(true)
        let beats = Beats()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(), pause: { try await beats.pause($0) })
        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("pass 1") { await beats.passes >= 1 }
        XCTAssertEqual(phone.failure?.source, .pass, "the pass's failure is not the last one up")
        await db.refuseReads(false)
        await beats.tick()
        try await eventually("pass 2") { await beats.passes >= 2 }
        open.cancel()
        await open.value
        XCTAssertNil(phone.failure, "the pass completed and its failure stands")
    }

    /// A limb's turn: the first pass cannot reach iCloud and puts its line up; the next asks the
    /// brain, and another device takes the lease meanwhile. iCloud answered that pass, and the
    /// other device answers the turn, so the line comes down.
    func testAPassDisplacedByAnotherDeviceTakesDownTheLastPassesFailure() async throws {
        let store = InMemoryRecordDatabase()
        let db = FailingDatabase(store)
        let hubLease = PrimaryLease(database: store, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                                    sleep: parked)
        let transport = ScriptedTransport((200, reply("second brain")))
        transport.duringRequest = { _ = try? await hubLease.acquire() }
        let phone = harness(db, defaults: makeDefaults(), transport: transport)
        _ = try await TurnLog(database: store).writer(for: DeviceID("tv-1")).append(.person, "bins?", parents: [], nonce: "p1")

        await db.refuseReads(true, with: CKError(.networkUnavailable))
        await phone.answerPending()
        XCTAssertEqual(phone.failure?.source, .pass, "control: the first pass put no failure up")
        await db.refuseReads(false)
        await phone.answerPending()

        XCTAssertEqual(transport.sent.count, 1, "control: the second pass did not reach the brain")
        let hubHolds = await hubLease.isPrimary()
        XCTAssertTrue(hubHolds, "control: the pass was not displaced")
        let read = try await log(store).map(\.text)
        XCTAssertEqual(read, ["bins?"], "a displaced pass wrote its reply")
        XCTAssertNil(phone.failure, "another device answers and the red line stands")
    }

    /// A pass that fails while a turn's words are still on the line puts its line up over the
    /// turn's; the next pass completes with nothing to answer, its retry of the line held by the
    /// backoff, and the line stays up: the words are still owed.
    func testAPassesFailureOverATurnStillOwedStaysUp() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let beats = Beats()
        let clock = TestClock()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                            pause: { try await beats.pause($0) }, now: clock.now)
        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("pass 1") { await beats.passes >= 1 }
        await db.refuseWrites(true)
        await phone.send("water the plants")
        XCTAssertEqual(phone.waiting, ["water the plants"])
        // The loop's own attempt fails too, so the next waits out the backoff; the clock stands.
        await beats.tick()
        try await eventually("pass 2") { await beats.passes >= 2 }
        await db.refuseReads(true)
        await beats.tick()
        try await eventually("pass 3") { await beats.passes >= 3 }
        XCTAssertEqual(phone.failure?.source, .pass)
        await db.refuseReads(false)
        await beats.tick()
        try await eventually("pass 4") { await beats.passes >= 4 }
        open.cancel()
        await open.value
        XCTAssertEqual(phone.waiting, ["water the plants"], "the turn went with writes refused")
        XCTAssertNotNil(phone.failure, "the red line came down with the turn's words still owed")
    }

    /// A turn still owed, and a read that fails after it (the chat coming back to the front), so
    /// the line is the read's; iCloud back for reads, the loop's retry of the line held by the
    /// backoff and writes still refused, the read that gets through leaves it up: the words are
    /// still owed.
    func testAReadsFailureOverATurnStillOwedStaysUp() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let beats = Beats()
        let clock = TestClock()
        let phone = harness(db, defaults: makeDefaults(), transport: ScriptedTransport(),
                            pause: { try await beats.pause($0) }, now: clock.now)
        let open = Task { await phone.answering(every: .seconds(5)) }
        try await eventually("pass 1") { await beats.passes >= 1 }
        await db.refuseWrites(true)
        // The loop's own attempt fails too, so the next waits out the backoff; the clock stands.
        await phone.send("water the plants")
        await beats.tick()
        try await eventually("pass 2") { await beats.passes >= 2 }
        await db.refuseReads(true)
        await phone.refresh()
        XCTAssertEqual(phone.failure?.source, .read, "the read did not fail last")
        await db.refuseReads(false)
        await beats.tick()
        try await eventually("pass 3") { await beats.passes >= 3 }
        open.cancel()
        await open.value
        XCTAssertEqual(phone.waiting, ["water the plants"], "the turn went with writes refused")
        XCTAssertNotNil(phone.failure, "the red line came down with the turn's words still owed")
    }

    /// A turn in flight is not a line stopped on a failure: a read that fails while the model has
    /// the turn, and one that gets through after it with the turn still in flight, leave no line,
    /// though the turn's words are still on the line. Asked inside the request, since the turn's
    /// own reply takes any line down.
    func testAReadsFailureDuringATurnInFlightComesDownAtTheNextRead() async throws {
        let db = FailingDatabase(InMemoryRecordDatabase())
        let seen = Seen()
        let inFlight = Answers(), failedAsRead = Answers(), cleared = Answers()
        let transport = ScriptedTransport((200, reply("Tonight.")))
        transport.duringRequest = {
            await inFlight.set(await MainActor.run { seen.harness.map { $0.busy && !$0.waiting.isEmpty } ?? false })
            await db.refuseReads(true)
            await seen.harness?.refresh()
            await failedAsRead.set(await MainActor.run { seen.harness?.failure?.source == .read })
            await db.refuseReads(false)
            await seen.harness?.refresh()
            await cleared.set(await MainActor.run { seen.harness?.failure == nil })
        }
        let phone = harness(db, defaults: makeDefaults(), transport: transport)
        seen.harness = phone
        await phone.send("When are the bins?")

        let (wasInFlight, wasRead, wasCleared) = await (inFlight.value, failedAsRead.value, cleared.value)
        XCTAssertEqual(wasInFlight, true, "the turn was not in flight with its words on the line")
        XCTAssertEqual(wasRead, true, "the read did not fail as a read")
        XCTAssertEqual(wasCleared, true, "a read that got through left a read's line up over a turn in flight")
    }

    /// The race #615 names: offline, a read and a pass both fail, in either order, and the last
    /// one up is whichever failed last. Once iCloud is back, one pass of the loop leaves nothing
    /// standing either way.
    func testAReadAndAPassFailingInEitherOrderLeaveNothingOnceICloudIsBack() async throws {
        for readLast in [false, true] {
            let db = FailingDatabase(InMemoryRecordDatabase())
            let loop = try await looping(db)
            await db.refuseReads(true)
            // The loop's own pass reads first and then runs the pass, so the pass fails last.
            try await loop.next(2)
            XCTAssertEqual(loop.phone.failure?.source, .pass)
            if readLast {
                await loop.phone.refresh()
                XCTAssertEqual(loop.phone.failure?.source, .read)
            }
            await db.refuseReads(false)
            try await loop.next(3)
            await loop.stop()
            XCTAssertNil(loop.phone.failure, readLast ? "the read failed last and its line stands" : "the pass failed last and its line stands")
        }
    }

    // MARK: The reply that is read aloud

    /// A reply written by another primary — the hub, or a phone holding the lease.
    @discardableResult
    private func elsewhere(_ database: any RecordDatabase, _ text: String,
                           device: String = "hub") async throws -> Turn {
        let log = TurnLog(database: database)
        let writer = try await log.writer(for: DeviceID(device))
        return try await writer.append(.assistant, text, continuing: try await log.read())
    }

    /// The decision to read a reply aloud is the harness's own path, not a view's: behind the
    /// lock nothing is drawn. A reply this phone wrote reaches it once.
    func testAReplyThisPhoneWroteReachesTheReplyHandlerOnce() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("Put them out tonight.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let heard = Said()
        harness.onReply = { heard.add($0.text); return true }

        await harness.send("I forgot the bins")
        await harness.refresh()

        XCTAssertEqual(heard.texts, ["Put them out tonight."],
                       "the person's own turn is not a reply, and the reply comes once")
    }

    /// The log's shared path: another primary answered, and a pass brought the reply here. It
    /// reaches the same one decision point, once, though no turn of it was written on this phone.
    func testAReplyAnotherDeviceWroteReachesTheReplyHandlerOnce() async throws {
        let db = InMemoryRecordDatabase()
        let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
        let heard = Said()
        harness.onReply = { heard.add($0.text); return true }

        try await limb(db, "what is the capital of France")
        try await elsewhere(db, "Paris.")
        await harness.refresh()
        await harness.refresh()

        XCTAssertEqual(heard.texts, ["Paris."], "read once, however many passes read the log")
    }

    /// Both paths see a reply this phone wrote: `show` as it lands and `refresh` on the next
    /// pass. It is offered once.
    func testAReplyBothPathsSeeIsOfferedOnce() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("Paris.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let heard = Said()
        harness.onReply = { heard.add($0.text); return true }

        await harness.send("what is the capital of France")
        await harness.refresh()
        await harness.answerPending()

        XCTAssertEqual(heard.texts, ["Paris."])
    }

    /// The gap at the start: the screen reads the log and sends what an earlier launch left owed
    /// before it installs the handler, so a reply can land with nothing listening. It is offered
    /// when the handler arrives, and once.
    func testAReplyThatLandedBeforeTheHandlerWasInstalledIsOfferedOnce() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("Paris.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)

        // No handler yet: the chat is still doing what it does before it installs one.
        await harness.send("what is the capital of France")
        await harness.refresh()

        let heard = Said()
        harness.onReply = { heard.add($0.text); return true }
        XCTAssertEqual(heard.texts, ["Paris."], "the reply that arrived unheard is offered on install")

        await harness.refresh()
        harness.onReply = { heard.add($0.text); return true }
        XCTAssertEqual(heard.texts, ["Paris."], "and not again, by either path")
    }

    /// The words said before the app went away survive the relaunch in the outbox, and what made
    /// them a spoken turn survives with them: a fresh harness over the same store and log sends
    /// them with the spoken mark, and the reply is still one to read aloud though no press
    /// happened on this run.
    func testASpokenTurnPersistedAcrossARelaunchIsStillReadAloud() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()

        // The launch that said it and went away before it could be sent.
        let before = harness(db, defaults: defaults, transport: ScriptedTransport())
        before.markSpoken(before.willSend("what is the capital of France"))

        // The launch that finds it: a new harness over the same defaults and the same log.
        let after = harness(db, defaults: defaults,
                            transport: ScriptedTransport((200, reply("Paris."))))
        await after.retry()
        let landed = try await log(db).map(\.text)
        XCTAssertEqual(landed, [SpokenMark.marked("what is the capital of France"), "Paris."], "the mark did not outlive the relaunch")

        let heard = Said()
        after.onReply = { reply in
            guard let asked = after.spokenTurn(answeredBy: reply) else { return true }
            after.answeredAloud(asked)
            heard.add(reply.text)
            return true
        }
        XCTAssertEqual(heard.texts, ["Paris."], "the reply to what was said before the relaunch")

        await after.refresh()
        XCTAssertEqual(heard.texts, ["Paris."], "and it is owed no second reading")
    }

    /// An outbox written before the mark carries no `spoken`: a turn on it whose nonce was kept
    /// as spoken still goes to the log with the mark, and a typed one beside it without.
    func testAnOutboxWithoutTheMarkTakesItFromTheSpokenNonces() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let before = harness(db, defaults: defaults, transport: ScriptedTransport())
        before.markSpoken(before.willSend("what is the capital of France"))
        before.willSend("and of Spain")
        let key = "topo.harness.outbox"
        let saved = try XCTUnwrap(defaults.data(forKey: key))
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["spoken"] as? Bool }, [true], "the outbox as this build writes it")
        entries = entries.map { $0.filter { $0.key != "spoken" } }
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: key)

        let after = harness(db, defaults: defaults,
                            transport: ScriptedTransport((200, reply("Paris.")), (200, reply("Madrid."))))
        await after.retry()
        let landed = try await log(db).map(\.text)
        XCTAssertEqual(Array(landed.prefix(2)), [SpokenMark.marked("what is the capital of France"), "Paris."])
        XCTAssertTrue(landed.contains("and of Spain"), "the typed turn is sent as typed")
        XCTAssertFalse(landed.contains(SpokenMark.marked("and of Spain")))
    }

    /// A turn that ends in a failure says so as it ends, naming itself: the screen's error line
    /// cannot say whose turn stopped, and a wait that reads it would hold the phone awake to its
    /// ceiling for a reply nothing is bringing. A turn still going is not named.
    func testAFailedTurnNamesItselfAndOneStillGoingDoesNot() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport(
            (500, #"{"type":"error","error":{"type":"api_error","message":"Internal"}}"#),
            (200, reply("Rome.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let failed = Said()
        harness.onTurnFailed = { failed.add($0) }

        let first = harness.willSend("what is the capital of France")
        let second = harness.willSend("and of Italy")
        await harness.retry()

        XCTAssertEqual(failed.texts, [first], "the turn that stopped, as it stopped")
        XCTAssertFalse(failed.texts.contains(second), "the one behind it was answered")
        XCTAssertNotNil(harness.error)
    }

    /// Replies muted at the release: the turn is not one whose reply is read, so nothing
    /// records it as spoken. A launch that turns the setting on afterwards would otherwise speak
    /// a reply from last week.
    func testATurnSentWithRepliesNotReadAloudIsNotSpokenAfterARelaunch() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let before = harness(db, defaults: defaults,
                             transport: ScriptedTransport((200, reply("Paris."))))
        // Nothing marks it: the wait refused, so the chat recorded no mark.
        before.willSend("what is the capital of France")
        await before.retry()

        // A later launch, with the setting turned on: the reply is history, not an answer to
        // anything this phone is waiting to hear.
        let after = harness(db, defaults: defaults, transport: ScriptedTransport())
        await after.refresh()
        let heard = Said()
        after.onReply = { reply in
            guard let asked = after.spokenTurn(answeredBy: reply) else { return true }
            after.answeredAloud(asked)
            heard.add(reply.text)
            return true
        }
        XCTAssertEqual(heard.texts, [], "nothing spoken was owed a reading")
    }

    /// The chat's own handler, as the screen installs it (`SpokenReply.read`): the mark is the
    /// decision, so a reply whose turn is marked is read whatever the setting reads now. `said`
    /// hears each reply the speaker took.
    @MainActor
    private func install(_ harness: Harness, _ speaker: Speaker, _ said: Said) {
        harness.onReply = { reply in
            let before = speaker.report.speaks
            let done = SpokenReply.read(reply, harness: harness, speaker: speaker)
            if speaker.report.speaks > before { said.add(reply.text) }
            return done
        }
    }

    /// Muted between the release and the reply, the reply is read by nobody, and nothing is left
    /// standing for it: the turn's mark is cleared and its wait ended, so a muted phone is not kept
    /// awake for a reply it will not read and the reply is not offered again.
    func testAReplyThatLandsMutedIsNotReadAndLeavesNoMarkAndNoWait() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        defer { speaker.stop() }
        // Wired as the chat wires them, and muted after the release.
        var readsAloud = true
        SpokenReply.wire(harness: harness, speaker: speaker) { readsAloud }

        let nonce = harness.willSend("what is the capital of France")
        XCTAssertTrue(speaker.awaitReply(nonce, readAloud: readsAloud).spoken)
        harness.markSpoken(nonce)
        XCTAssertEqual(speaker.awaiting, [nonce])
        readsAloud = false

        await harness.retry()
        XCTAssertEqual(speaker.report.speaks, 0, "a muted reply was read")
        XCTAssertFalse(speaker.speaking)
        XCTAssertEqual(speaker.awaiting, [], "the wait outlived the reply nobody will hear")
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken"), nil, "the mark outlived it too")
    }

    /// A hub's streamed reply to a spoken limb turn, through the speaker as the chat wires it: each
    /// sentence is read once, as it streams, and the log's reply landing reads nothing again;
    /// muted, nothing of it is read.
    func testAStreamedReplyIsReadOnceAndNotAgainWhenTheLogsLands() async throws {
        for muted in [false, true] {
            let db = InMemoryRecordDatabase()
            let (hubID, _) = try await hubClaim(db, endpoint: "192.168.1.20:50123")
            let harness = harness(db, defaults: makeDefaults(), transport: ScriptedTransport())
            let sentences = SentenceLog()
            let seams = Seams()
            let center = NotificationCenter()
            let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
            let voice = Voice(engine: ScriptedVoice(frames: { sentence in sentences.add(sentence); return [toneFrame(0.5)] }))
            voice.load(folder: URL(fileURLWithPath: "/dev/null"))
            try await eventually("the voice to load") { voice.state == .ready }
            let speaker = Speaker(audio: audio, voice: voice, center: center, makeEngine: { seams.makePlayEngine(rate: Voice.rate) })
            defer { speaker.stop() }
            // Muted, for the second run, after the release: the turn is marked spoken and the
            // mute stops what streams of its reply being read.
            var readsAloud = true
            SpokenReply.wire(harness: harness, speaker: speaker) { readsAloud }
            let nonces = Nudges()
            harness.nudge = { _, _, frames in
                guard let person = try? await newestPerson(db) ?? nil else { return false }
                await frames(.turn([person.ref]))
                await frames(.message)
                await frames(.text("First one. "))
                await frames(.text("Second one."))
                await frames(.tool)
                await frames(.message)
                await frames(.text("Third one."))
                await nonces.hold()
                try? await hubReplies(db, as: hubID, "First one. Second one.\n\nThird one.")
                return true
            }
            let nonce = harness.willSend("tell me")
            XCTAssertTrue(speaker.awaitReply(nonce, readAloud: true).spoken)
            harness.markSpoken(nonce)
            readsAloud = !muted
            await harness.retry()
            try await eventually("the stream drawn") { harness.writing == "First one. Second one.\n\nThird one." }
            if !muted {
                try await eventually("the settled sentences read") { sentences.all.count >= 2 }
            }
            nonces.release()
            try await eventually("the reply landed") { harness.turns.count == 2 }
            try await Task.sleep(for: .milliseconds(800))
            // Mutant: the landed reply read from the top (the reader told the stream ended before it).
            XCTAssertEqual(sentences.all, muted ? [] : ["First one.", "Second one.", "Third one."], "muted \(muted)")
            XCTAssertNil(harness.writing)
        }
    }

    /// A stopped reply lands while another turn's part waits for the microphone: the reply is
    /// taken unread and its turn's mark is cleared, since only that turn's own reply waiting would
    /// keep it (`Speaker.replyWaitsForMicrophone`); a mark left standing is read at the next launch.
    func testAStoppedReplyLandingWhileAnotherTurnsPartWaitsClearsItsMark() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        defer { speaker.stop() }
        SpokenReply.wire(harness: harness, speaker: speaker) { true }

        let nonce = harness.willSend("what is the capital of France")
        XCTAssertTrue(speaker.awaitReply(nonce, readAloud: true).spoken)
        harness.markSpoken(nonce)
        speaker.speak(writing: "Let me check.\n\n", answering: nonce)
        try await eventually("the part read") { speaker.speaking }
        speaker.stop()
        var open = true
        speaker.microphoneOpen = { open }
        speaker.speak(writing: "Okay.\n\n", answering: "another")
        XCTAssertTrue(speaker.waitingForMicrophone, "the other turn's part did not wait")

        await harness.retry()
        try await eventually("the reply in the log") { harness.turns.count == 2 }
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken"), nil, "the stopped turn's mark outlived its reply")
        open = false
    }

    /// What the look calls a model is what the notice says is being asked: the mind renames Opus,
    /// and the turn in flight says the new name.
    func testTheAskingNoticeSaysTheLooksNameForTheModel() async throws {
        let transport = ScriptedTransport((200, reply("Paris.")))
        let harness = harness(InMemoryRecordDatabase(), defaults: makeDefaults(), transport: transport)
        harness.model = .opus
        var mind = Look.Mind()
        mind.opus = "Opus 5.5"
        harness.mind = mind
        let seen = Said()
        transport.duringRequest = { await MainActor.run { seen.add(harness.status ?? "") } }
        await harness.send("what is the capital of France")
        XCTAssertEqual(seen.texts, ["Asking Opus 5.5…"])
        XCTAssertEqual(harness.name(of: .sonnet), "Sonnet", "a name the look did not set changed")
    }

    /// Muted, what the guest writes of a spoken turn's reply is not read as it comes; with the
    /// mute lifted while it is still being written, it is read from its first sentence, since
    /// nothing of it has been.
    func testAMutedReplyIsNotReadAsItIsWrittenAndIsOnceTheMuteIsLifted() async throws {
        let harness = harness(InMemoryRecordDatabase(), defaults: makeDefaults(),
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        defer { speaker.stop() }
        var readsAloud = false
        SpokenReply.wire(harness: harness, speaker: speaker) { readsAloud }
        let nonce = harness.willSend("what is the capital of France")
        harness.markSpoken(nonce)

        harness.onWriting?("Paris is the capital. ", nonce)
        XCTAssertFalse(speaker.speaking, "read as it was written, muted")
        XCTAssertEqual(speaker.report.speaks, 0)
        readsAloud = true
        harness.onWriting?("Paris is the capital. It is on the Seine. ", nonce)
        XCTAssertTrue(speaker.speaking, "the mute was lifted and nothing is read")
        XCTAssertEqual(speaker.report.speaks, 1)
    }

    /// A reply being read as it is written, stopped by the mute, stays stopped: what the guest
    /// writes while muted does not make the speaker forget it stopped that reply, so lifting the
    /// mute does not begin it again from the top, and when it lands it is not read either, with
    /// its mark and its wait both gone.
    func testAReplyStoppedByTheMuteIsNotBegunAgainWhenTheMuteIsLifted() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("One sentence. Two of them. Three."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        defer { speaker.stop() }
        var readsAloud = true
        SpokenReply.wire(harness: harness, speaker: speaker) { readsAloud }
        let nonce = harness.willSend("count sentences")
        XCTAssertTrue(speaker.awaitReply(nonce, readAloud: readsAloud).spoken)
        harness.markSpoken(nonce)

        harness.onWriting?("One sentence. ", nonce)
        XCTAssertTrue(speaker.speaking, "the reply is not read as it is written")
        let begun = speaker.report.speaks

        // The mute, pressed: what is being read stops, and what was waited for is let go.
        readsAloud = false
        SpokenReply.muteChanged(readsAloud: false, speaker: speaker)
        XCTAssertFalse(speaker.speaking, "muting did not stop the reply being read")
        XCTAssertEqual(speaker.awaiting, [], "muting left the wait standing")
        harness.onWriting?("One sentence. Two of them. ", nonce)
        XCTAssertFalse(speaker.speaking)

        // Lifted, with the reply still being written and then landing.
        readsAloud = true
        SpokenReply.muteChanged(readsAloud: true, speaker: speaker)
        harness.onWriting?("One sentence. Two of them. Three. ", nonce)
        XCTAssertFalse(speaker.speaking, "the reply the mute stopped was begun again")
        await harness.retry()
        XCTAssertFalse(speaker.speaking, "the reply the mute stopped was read when it landed")
        XCTAssertEqual(speaker.report.speaks, begun, "it was begun again from the top")
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken"), nil, "its mark outlived it")
        XCTAssertEqual(speaker.awaiting, [])
    }

    /// A question asked aloud, with replies not muted, is that question's answer when it lands,
    /// and leaving it unread would strand its mark and its hold. What ends the hold is `speak`
    /// taking the reply, which is `testTheKeeperDoesNotStopBetweenTheWaitAndTheReply`.
    func testAReplyIsReadWhenItsTurnIsMarkedAndRepliesAreNotMuted() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        let said = Said()
        install(harness, speaker, said)

        // The release, with replies not muted: the wait is held and the turn marked.
        let nonce = harness.willSend("what is the capital of France")
        XCTAssertTrue(speaker.awaitReply(nonce, readAloud: true).spoken)
        harness.markSpoken(nonce)

        await harness.retry()
        XCTAssertEqual(said.texts, ["Paris."], "the turn was marked, so its reply is read")
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken"), nil, "and the mark is cleared")
        XCTAssertEqual(speaker.report.speaks, 1)
    }

    /// Two things asked aloud and left unanswered by an app that went away: what a person coming
    /// back is owed is the answer to the last thing they said, not a backlog read at them — and
    /// each reply spoken cuts off the one before it anyway, so a backlog offered in order is only
    /// the last one heard with the others clipped.
    func testARelaunchOwedTwoRepliesReadsTheNewestAndClearsTheRest() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let before = harness(db, defaults: defaults,
                             transport: ScriptedTransport((200, reply("Paris.")), (200, reply("Rome."))))
        before.markSpoken(before.willSend("what is the capital of France"))
        await before.retry()
        before.markSpoken(before.willSend("and of Italy"))
        await before.retry()
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken")?.count, 2,
                       "both turns went away owed a reading")

        // The relaunch: the log read, then the handler installed.
        let after = harness(db, defaults: defaults, transport: ScriptedTransport())
        await after.refresh()
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        let said = Said()
        install(after, speaker, said)

        XCTAssertEqual(said.texts, ["Rome."], "the newest is read, and the older never reaches the speaker")
        XCTAssertEqual(speaker.report.speaks, 1)
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken"), nil, "both marks are cleared")
        XCTAssertEqual(speaker.report.text, "Rome.", "and it is the one being read, not one cut off")
    }

    /// A spoken reply that lands while the microphone is held waits for it, and its turn stays
    /// owed until it is heard: through a release whose reading the session refuses, and through
    /// the next ordinary press on the microphone, whose own release reads it at last. The chat's
    /// read-aloud (`SpokenReply`) and the speaker's `settled` are wired as the chat wires them,
    /// and the owed mark is the harness's own, on disk.
    func testAReplyRefusedWhenTheMicrophoneClosesIsReadAfterTheNextPress() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults, transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        let ear = Ear(vocabulary: Vocabulary(defaults: makeDefaults()),
                      engine: ScriptedEngine(bare: "and of Italy", boosted: "and of Italy"))
        ear.load(acoustic: URL(fileURLWithPath: "/dev/null"))
        try await eventually("the ear to load") { ear.ready }
        let voice = VoiceInput(audio: audio, ear: ear, center: center, makeEngine: { seams.makeEngine() },
                               formats: { seams.readFormats($0) }, permission: { true },
                               voiceProcessing: { try seams.process($0, $1) })
        defer { speaker.stop(); voice.cancel() }
        speaker.microphoneOpen = { voice.busy }
        harness.onReply = { SpokenReply.read($0, harness: harness, speaker: speaker) }
        speaker.settled = { harness.answeredAloud($0) }
        let press = MicPress()
        let sent = Said()
        let drawn = { Composer.MicState(voice, speaking: speaker.speaking) }
        let owed = { defaults.stringArray(forKey: "topo.harness.spoken") ?? [] }
        func hold() async throws {
            try await Task.sleep(for: .seconds(VoiceInput.tapLimit + 0.1))
            let format = voice.sink.format
            let frames = AVAudioFrameCount(format.sampleRate)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            for frame in 0..<Int(frames) { buffer.floatChannelData![0][frame] = 0.1 * sin(Float(frame) * 0.05) }
            voice.sink.append(buffer)
        }

        // A question said aloud; its turn is marked spoken.
        let asked = harness.willSend("what is the capital of France")
        harness.markSpoken(asked)
        XCTAssertEqual(owed(), [asked])

        // The microphone is held when the reply lands: it waits, and the turn stays owed.
        await press.gesture(true, drawn: drawn(), speaker: speaker, voice: voice) { sent.add($0) }?.value
        XCTAssertTrue(voice.listening)
        await harness.retry()
        XCTAssertTrue(speaker.waitingForMicrophone, "the reply did not wait for the held microphone")
        XCTAssertEqual(speaker.report.speaks, 0)
        XCTAssertEqual(owed(), [asked], "the turn was settled while its reply waited")

        // The release sends what was held; the session refuses the reading.
        seams.playEngineRefusals = 1
        try await hold()
        await press.gesture(false, held: true, drawn: drawn(), speaker: speaker, voice: voice) { sent.add($0) }?.value
        XCTAssertEqual(sent.texts, ["and of Italy"])
        XCTAssertFalse(speaker.speaking)
        XCTAssertTrue(speaker.waitingForMicrophone, "the refused reply was dropped")
        XCTAssertEqual(owed(), [asked], "the turn is no longer owed a reading after the refusal")

        // The next ordinary press and release: the reply is still owed through the press, and the
        // release reads it and settles the turn.
        XCTAssertEqual(drawn().appearance, .idle)
        await press.gesture(true, drawn: drawn(), speaker: speaker, voice: voice) { sent.add($0) }?.value
        XCTAssertTrue(voice.listening)
        XCTAssertTrue(speaker.waitingForMicrophone, "the press on the idle microphone dropped the unheard reply")
        XCTAssertEqual(owed(), [asked], "the press settled the turn with its reply unheard")
        try await hold()
        await press.gesture(false, held: true, drawn: drawn(), speaker: speaker, voice: voice) { sent.add($0) }?.value
        XCTAssertEqual(sent.texts, ["and of Italy", "and of Italy"])
        try await eventually("the reply to be read") { speaker.report.started }
        XCTAssertEqual(speaker.report.text, "Paris.")
        XCTAssertEqual(owed(), [], "the reply was read, so the turn is owed nothing")
        XCTAssertEqual(drawn().appearance, .stop)
    }

    /// The keeper refusing on a fresh queue is the same refusal as a rebuild that will not come
    /// back: nothing renders, so nothing is read, and the reply is still owed.
    func testAReplyWhoseHoldCannotStartIsOfferedAgainAndSpokenOnce() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        let said = Said()
        install(harness, speaker, said)

        // The first engine this reply's hold builds will not start.
        seams.playEngineRefusals = 1
        harness.markSpoken(harness.willSend("what is the capital of France"))
        await harness.retry()
        XCTAssertEqual(said.texts, [], "nothing rendered for it, so nothing was read")
        XCTAssertEqual(speaker.report.speaks, 0)
        XCTAssertFalse(speaker.holding, "and nothing is held for a reply that was not taken")
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken")?.count, 1, "the mark stays")

        // The next pass builds an engine that starts.
        await harness.refresh()
        XCTAssertEqual(said.texts, ["Paris."])
        XCTAssertEqual(speaker.report.speaks, 1)
        await harness.refresh()
        XCTAssertEqual(said.texts, ["Paris."], "spoken once")
    }

    /// A typed turn asks for no hold: the chat never calls `awaitReply` for one, so the phone
    /// suspends behind the lock as it always did while its reply is on its way.
    func testATypedSendHoldsNothing() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Rome."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        let said = Said()
        install(harness, speaker, said)

        // Typed: nothing marks it and nothing waits for it.
        harness.willSend("and of Italy")
        XCTAssertFalse(speaker.holding, "a typed send holds nothing while its reply is pending")
        await harness.retry()
        XCTAssertEqual(said.texts, [], "a typed turn's reply stays quiet")
        XCTAssertFalse(speaker.holding)
    }

    /// The other half of the refusal: the session activates, but the queue the reply would be read
    /// on will not come back. Taking the reply there would clear its mark and end its wait for a
    /// reading that never happens, and the turn would be silent for good.
    func testAReplyWhoseQueueWillNotRebuildIsOfferedAgainAndSpokenOnce() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = Voice(engine: ScriptedVoice())
        voice.load(folder: URL(fileURLWithPath: "/dev/null"))
        try await eventually("the voice to load") { voice.state == .ready }
        let speaker = Speaker(audio: audio, voice: voice, center: center,
                              makeEngine: { seams.makePlayEngine(rate: Voice.rate) })

        let said = Said()
        install(harness, speaker, said)

        // The release: the wait stands and the keeper is rendering for it.
        let nonce = harness.willSend("what is the capital of France")
        XCTAssertTrue(speaker.awaitReply(nonce, readAloud: true).held)
        harness.markSpoken(nonce)

        // An interruption leaves the queue dead, and the engine the reply's rebuild would be read
        // on will not start.
        center.post(name: AVAudioSession.interruptionNotification, object: nil,
                    userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        try await eventually("the engine to be marked dead") { !speaker.keeping }
        seams.playEngineRefusals = 1

        await harness.retry()
        XCTAssertEqual(said.texts, [], "the queue would not come back, so the reply was not taken")
        XCTAssertEqual(speaker.report.speaks, 0)
        XCTAssertTrue(speaker.holding, "the wait for that turn stands")
        XCTAssertEqual(defaults.stringArray(forKey: "topo.harness.spoken"), [nonce],
                       "and its mark stays, so the reply is still owed")

        // The next pass, with an engine that starts: the same reply, read once.
        await harness.refresh()
        XCTAssertEqual(said.texts, ["Paris."])
        XCTAssertEqual(speaker.report.speaks, 1)
        await harness.refresh()
        XCTAssertEqual(said.texts, ["Paris."], "spoken once")
    }

    /// A reply the speaker could not take — a call still holding the session at the moment it
    /// landed — is not done with: the turn stays marked spoken, the reply is offered again on the
    /// next pass, and when the session comes back it is read once and the mark cleared once.
    func testAReplyTheSpeakerRefusedIsOfferedAgainAndSpokenOnce() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let harness = harness(db, defaults: defaults,
                              transport: ScriptedTransport((200, reply("Paris."))))
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate)
        let voice = Voice(engine: ScriptedVoice())
        voice.load(folder: URL(fileURLWithPath: "/dev/null"))
        try await eventually("the voice to load") { voice.state == .ready }
        let speaker = Speaker(audio: audio, voice: voice, center: center,
                              makeEngine: { seams.makePlayEngine(rate: Voice.rate) })

        // What the chat installs: only a reply the speaker took is done with.
        let said = Said()
        install(harness, speaker, said)

        // The session will not activate while the reply lands.
        seams.activationError = Seams.Refused()
        harness.markSpoken(harness.willSend("what is the capital of France"))
        await harness.retry()
        XCTAssertEqual(said.texts, [], "the speaker refused it")
        XCTAssertEqual(speaker.report.speaks, 0)

        // The call ends, and the next pass offers the same reply again.
        seams.activationError = nil
        await harness.refresh()
        XCTAssertEqual(said.texts, ["Paris."], "read when the session came back")
        XCTAssertEqual(speaker.report.speaks, 1)

        // And it is done with now: neither offered nor spoken again.
        await harness.refresh()
        XCTAssertEqual(said.texts, ["Paris."])
        XCTAssertEqual(speaker.report.speaks, 1, "spoken once")
        speaker.stop()
    }

    /// What the chat installs there, end to end: a reply continuing from a turn the microphone
    /// sent is spoken, and one continuing from a typed turn is not.
    func testOnlyTheReplyToASpokenTurnIsSpokenFromTheReplyHandler() async throws {
        let db = InMemoryRecordDatabase()
        let transport = ScriptedTransport((200, reply("Paris.")), (200, reply("Rome.")))
        let harness = harness(db, defaults: makeDefaults(), transport: transport)
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let speaker = try await makeSpeaker(seams, audio, center)
        defer { speaker.stop() }
        let said = Said()
        install(harness, speaker, said)

        // Spoken: the press said so when it put the words on the line.
        harness.markSpoken(harness.willSend("what is the capital of France"))
        await harness.retry()
        XCTAssertEqual(said.texts, ["Paris."])

        // Typed: nothing said so, so nothing is read aloud.
        await harness.send("and of Italy")
        XCTAssertEqual(said.texts, ["Paris."], "a typed turn's reply stays quiet")
    }

}

/// A speaker over the seams, with a voice that is ready.
@MainActor
private func makeSpeaker(_ seams: Seams, _ audio: AudioSession, _ center: NotificationCenter) async throws -> Speaker {
    let voice = Voice(engine: ScriptedVoice())
    voice.load(folder: URL(fileURLWithPath: "/dev/null"))
    try await eventually("the voice to load") { voice.state == .ready }
    return Speaker(audio: audio, voice: voice, center: center,
                   makeEngine: { seams.makePlayEngine(rate: Voice.rate) })
}

// MARK: - Doubles

/// Records the bound it was asked for and fails every bounded save.
private final class BoundAsked: RecordDatabase, @unchecked Sendable {
    private let lock = NSLock()
    private var _bounds: [TimeInterval] = []
    var bounds: [TimeInterval] { lock.withLock { _bounds } }
    struct RanOut: Error {}
    private struct Bounded: RecordDatabase {
        func save(_ records: [Record]) async throws -> [Record] { throw RecordDatabaseError.unavailable(underlying: RanOut()) }
        func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { [:] }
        func query(_ query: RecordQuery) async throws -> [Record] { [] }
        func records(ofType type: String) async throws -> [Record] { [] }
    }
    func answering(within seconds: TimeInterval) -> any RecordDatabase {
        lock.withLock { _bounds.append(seconds) }
        return Bounded()
    }
    func save(_ records: [Record]) async throws -> [Record] { records }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { [:] }
    func query(_ query: RecordQuery) async throws -> [Record] { [] }
    func records(ofType type: String) async throws -> [Record] { [] }
}

final class RecordingDatabaseTests: XCTestCase {
    func testTheLeasesBoundReachesTheBaseAndItsFailuresAreNoted() async throws {
        let base = BoundAsked()
        let recording = RecordingDatabase(base)
        let lease = PrimaryLease(database: recording, device: DeviceID("phone"), endpoint: nil, probe: NoSocketProbe(),
                                 sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        XCTAssertEqual(base.bounds, [LeaseTiming.standard.patience])
        XCTAssertEqual(LeaseTiming.standard.patience, 4)
        do {
            _ = try await lease.acquire()
            XCTFail("the bounded save should have failed")
        } catch {}
        XCTAssertNotNil(recording.lastError, "a bounded request's failure is not on the diagnostics screen")
    }
}

/// The in-memory database whose reads throw while told to, as CloudKit's do with no connection.
private actor ReadFailingDatabase: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var failing = false

    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }

    func setFailing(_ on: Bool) { failing = on }

    private func check() throws {
        if failing { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        try check()
        return try await base.fetch(ids)
    }

    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        try check()
        return try await base.query(query)
    }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try check()
        return try await base.records(ofType: type)
    }
}

/// A database whose next read waits until `release()`, which can answer it with an error. Held
/// `afterReading`, a listing of records reads the store first and waits with what it read, so
/// what it answers is the store as it stood when it was asked.
private actor HeldReads: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var holdingNext = false
    private var afterReading = false
    private var failure: (any Error)?
    private var waiter: CheckedContinuation<Void, Never>?

    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }

    func holdNext(afterReading: Bool = false) {
        holdingNext = true
        self.afterReading = afterReading
    }
    var holding: Bool { waiter != nil }
    func release(throwing error: (any Error)? = nil) {
        failure = error
        waiter?.resume()
        waiter = nil
    }

    private func gate() async throws {
        guard holdingNext else { return }
        holdingNext = false
        await withCheckedContinuation { waiter = $0 }
        if let failure {
            self.failure = nil
            throw failure
        }
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        try await gate()
        return try await base.fetch(ids)
    }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        try await gate()
        return try await base.query(query)
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        guard holdingNext, afterReading else {
            try await gate()
            return try await base.records(ofType: type)
        }
        let read = try await base.records(ofType: type)
        try await gate()
        return read
    }
}

/// A database whose saves are refused once `refuse()` is called, its reads still answered.
private actor RefusingSaves: ForwardingDatabase {
    struct Down: Error {}
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var refusing = false
    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }
    func refuse() { refusing = true }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if refusing { throw RecordDatabaseError.unavailable(underlying: Down()) }
        return try await base.save(records)
    }
}

/// What the reply handler was given, in order.
@MainActor
private final class Said {
    private(set) var texts: [String] = []
    func add(_ text: String) { texts.append(text) }
}

/// The far end of the scripted guest's model: answers from a queue and records what each request carried.
private final class ScriptedTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [(Int, String)]
    private var _sent: [[String]] = []
    /// Runs while a request is in flight, before its answer.
    var duringRequest: (@Sendable () async -> Void)?

    init(_ replies: (Int, String)...) { self.replies = replies }

    /// The contents of each request's messages, in order.
    var sent: [[String]] { lock.withLock { _sent } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let contents = (body?["messages"] as? [[String: Any]])?.compactMap { $0["content"] as? String } ?? []
        lock.withLock { _sent.append(contents) }
        await duringRequest?()
        return lock.withLock {
            let (status, text) = replies.isEmpty ? (500, "{}") : replies.removeFirst()
            return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private func reply(_ text: String) -> String {
    #"{"id":"msg","type":"message","model":"claude-haiku-4-5","content":[{"type":"text","text":"\#(text)"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}"#
}


private struct Unexpected: Error {}

/// A lease's two clocks, moved together by the test.
private final class LeaseClock: @unchecked Sendable {
    private let lock = NSLock()
    private var passed: TimeInterval = 1_000
    var elapsed: TimeInterval { lock.withLock { passed } }
    var wall: Date { Date(timeIntervalSince1970: 1_800_000_000 + elapsed) }
    func advance(_ seconds: TimeInterval) { lock.withLock { passed += seconds } }
}

/// A heartbeat loop that never beats inside a test: the lease is renewed by the turns themselves.
private let parked: @Sendable (TimeInterval) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

/// The in-memory log, able to commit the next person's turn and then throw, which is what a lost
/// acknowledgement looks like from the writer's side; and able to refuse every read, which is
/// what a device that cannot reach CloudKit sees when it asks whether a turn is there.
private actor FailingDatabase: ForwardingDatabase {
    let wrapped: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { wrapped }
    private var loseNextTurnAcknowledgement = false
    private var refusingReads = false
    private var refusingWrites = false
    private var darkAfterLostAcknowledgement = false
    /// What a refused read is under `unavailable`.
    private var readRefusal: any Error = Unexpected()

    /// The next read is made and then held, its answer the log as it stood when it was made,
    /// until `releaseRead`: a read that predates whatever happens while it is held.
    private var holdingNextRead = false
    private var held: CheckedContinuation<Void, Never>?
    var readHeld: Bool { held != nil }

    init(_ wrapped: InMemoryRecordDatabase) { self.wrapped = wrapped }

    func holdNextRead() { holdingNextRead = true }
    func releaseRead() {
        held?.resume()
        held = nil
    }
    private func holdIfAsked() async {
        guard holdingNextRead else { return }
        holdingNextRead = false
        await withCheckedContinuation { held = $0 }
    }

    func loseAcknowledgementOfNextTurn() { loseNextTurnAcknowledgement = true }
    func refuseReads(_ on: Bool, with underlying: any Error = Unexpected()) {
        refusingReads = on
        readRefusal = underlying
    }
    func refuseWrites(_ on: Bool) { refusingWrites = on }
    /// The device that went off the network in the middle of the write: the turn is committed,
    /// the acknowledgement is lost, and nothing after it can read the log to find out.
    func goDarkAfterTheNextTurn() {
        loseNextTurnAcknowledgement = true
        darkAfterLostAcknowledgement = true
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if refusingWrites { throw RecordDatabaseError.unavailable(underlying: Unexpected()) }
        let saved = try await base.save(records)
        if loseNextTurnAcknowledgement, records.contains(where: { $0.type == Turn.recordType }) {
            loseNextTurnAcknowledgement = false
            refusingReads = darkAfterLostAcknowledgement
            throw RecordDatabaseError.unavailable(underlying: Unexpected())
        }
        return saved
    }

    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] {
        try refuse()
        return try await base.fetch(ids)
    }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        try refuse()
        let found = try await base.query(query)
        await holdIfAsked()
        return found
    }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        try refuse()
        let found = try await base.records(ofType: type)
        await holdIfAsked()
        return found
    }

    private func refuse() throws {
        guard refusingReads else { return }
        throw RecordDatabaseError.unavailable(underlying: readRefusal)
    }
}

/// What the test asks the harness in the middle of a turn, from wherever that turn is.
@MainActor private final class Probe {
    private var question: (() -> Bool)?
    func set(_ question: @escaping () -> Bool) { self.question = question }
    /// True where no question was asked, so a probe that never ran fails the test rather than
    /// passing it.
    func ask() -> Bool { question?() ?? true }
}

/// One answer, written where the test can read it after.
private actor Answers {
    private(set) var value: Bool?
    func set(_ answer: Bool) { value = answer }
}

/// What the margin held while an attempt ran, and whether the withdrawal made then was taken.
private actor Margins {
    struct Seen { var head: TurnMargin; var queued: TurnMargin; var headWithdrawable: Bool }
    private(set) var value: Seen?
    private(set) var taken: Bool?
    private var asked = false
    /// True the first time it is asked, and never again.
    func first() -> Bool {
        defer { asked = true }
        return !asked
    }
    func note(head: TurnMargin, queued: TurnMargin, headWithdrawable: Bool) {
        value = Seen(head: head, queued: queued, headWithdrawable: headWithdrawable)
    }
    func took(_ answer: Bool) { taken = answer }
}

private actor Switch {
    private(set) var isOn = true
    func set(_ on: Bool) { isOn = on }
}

/// The passes of the answering loop in which the line was sent.
private actor Attempts {
    private(set) var passes: [Int] = []
    func note(_ pass: Int) { passes.append(pass) }
    func reset() { passes = [] }
    /// Notes the pass if the harness is sending its line, which is when it is busy: the
    /// answering pass reaches for the zone too, and is not an attempt.
    func noteIfSending(_ seen: Seen, pass: Int) async {
        guard await MainActor.run(body: { seen.harness?.busy ?? false }) else { return }
        note(pass)
    }
}

/// The phone's two clocks, moved by the test: `now` is the elapsed time the harness's backoff
/// reads, and `wall` is what the phone's clock says, which the person can set anywhere. Time
/// passing moves both; setting the clock moves the wall alone.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var elapsed: TimeInterval = 1_000
    private var shown = Date(timeIntervalSince1970: 1_800_000_000)
    var now: @Sendable () -> TimeInterval { { [self] in lock.withLock { elapsed } } }
    var wall: Date { lock.withLock { shown } }
    func advance(_ seconds: TimeInterval) { lock.withLock { elapsed += seconds; shown += seconds } }
    func setWall(by seconds: TimeInterval) { lock.withLock { shown += seconds } }
}

/// The harness a closure made before it needs to ask about it.
@MainActor private final class Seen {
    weak var harness: Harness?
}

/// The answering loop's pause, driven by the test: each pause counts a finished pass and waits
/// for `tick()`, and a cancelled loop is released at once.
private actor Beats {
    private(set) var passes = 0
    private(set) var intervals: [Duration] = []
    private var permits = 0
    private var waiter: CheckedContinuation<Void, any Error>?

    func pause(_ interval: Duration) async throws {
        passes += 1
        intervals.append(interval)
        try Task.checkCancellation()
        if permits > 0 {
            permits -= 1
            return
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter = $0 }
        } onCancel: {
            Task { await self.release() }
        }
    }

    func tick() {
        if let waiter {
            self.waiter = nil
            waiter.resume()
        } else {
            permits += 1
        }
    }

    private func release() {
        waiter?.resume(throwing: CancellationError())
        waiter = nil
    }
}

/// Waits for something the test can observe, failing rather than hanging when it never comes.
@MainActor
private func eventually(_ what: String, within seconds: TimeInterval = 10,
                        _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !(try await condition()) {
        guard Date() < deadline else {
            XCTFail("timed out waiting for \(what)")
            throw Unexpected()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// The person's turn a hub would be answering: the newest person turn in the log.
private func newestPerson(_ db: any RecordDatabase) async throws -> Turn? {
    try await TurnLog(database: db).read().ordered.last { $0.role == .person }
}

/// A hub's mind writes the reply into the log, as its pass would.
private func hubReplies(_ db: any RecordDatabase, as hubID: DeviceID, _ text: String) async throws {
    let log = TurnLog(database: db)
    _ = try await log.writer(for: hubID).append(.assistant, text, continuing: try await log.read())
}

/// The sentences a scripted voice was asked to say, in order.
private final class SentenceLog: @unchecked Sendable {
    private let lock = NSLock()
    private var said: [String] = []
    var all: [String] { lock.withLock { said } }
    func add(_ sentence: String) { lock.withLock { said.append(sentence) } }
}

/// What the row does when the brain hears of a withdrawal.
@MainActor
private final class RowTaker {
    var act: () -> Void = {}
}

/// A brain that counts being told to forget.
private struct ForgetsCounted: Brain {
    let forgotten: LockedBox<Int>
    func forget() async { forgotten.with { $0 += 1 } }
    func answer(_ request: BrainRequest) async throws -> Reply { throw CancellationError() }
    func describe() async -> String { "counts" }
}

/// A brain under which the person signs out as it is asked for words it said unasked.
private struct SignsOutWhenAsked: Brain {
    let asked: LockedBox<Int>
    let signOut: @Sendable () async -> Void
    func unasked() async -> UnaskedWords? {
        await signOut()
        return nil
    }
    func answer(_ request: BrainRequest) async throws -> Reply {
        asked.with { $0 += 1 }
        throw CancellationError()
    }
    func describe() async -> String { "signs out" }
}

/// A brain that answers nothing and says what it is given to say, until that has landed.
private struct SaysUnasked: Brain {
    let says = LockedBox<UnaskedWords?>(nil)
    func unasked() async -> UnaskedWords? { says.with { $0 } }
    func landed(_ reply: Turn, nonce: String) async { says.with { if $0?.nonce == nonce { $0 = nil } } }
    func answer(_ request: BrainRequest) async throws -> Reply { throw CancellationError() }
    func describe() async -> String { "says unasked" }
}

/// A brain whose every answer fails with `error`.
private struct AnswerFails: Brain {
    let error: any Error & Sendable
    func answer(_ request: BrainRequest) async throws -> Reply { throw error }
    func describe() async -> String { "answer fails" }
}

/// A brain whose answer waits until its task is cancelled, then fails with an error that is not
/// a cancellation, as a request torn down mid-flight does.
private final class FailsOnceStopped: Brain, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked = false
    private var _threw = false
    var asked: Bool { lock.withLock { _asked } }
    var threw: Bool { lock.withLock { _threw } }
    func answer(_ request: BrainRequest) async throws -> Reply {
        lock.withLock { _asked = true }
        while !Task.isCancelled { await Task.yield() }
        lock.withLock { _threw = true }
        throw URLError(.cancelled)
    }
    func describe() async -> String { "fails once stopped" }
}

/// A brain whose hearing of a withdrawal has the row take other words, as a spoken release can
/// while it is told.
private struct TakesTheRowOnWithdrawal: Brain, @unchecked Sendable {
    let taker: RowTaker
    func answer(_ request: BrainRequest) async throws -> Reply { throw CancellationError() }
    func withdrawn(nonce: String) async { await MainActor.run { taker.act() } }
    func describe() async -> String { "takes the row on withdrawal" }
}

/// Holds or refuses the saves of `Attachment` records (`TurnAttachment`), slows the saves of the
/// model's choice, and fails the log's reads once asked; every other call passes.
private actor AttachmentSaves: ForwardingDatabase {
    private struct Refused: Error {}
    private let inner: InMemoryRecordDatabase
    nonisolated var base: any RecordDatabase { inner }
    private var holding: Bool
    private let refusing: Bool
    private let choiceDelay: Duration?
    private let refusesChoice: Bool
    private var failing = false
    private var parked: [CheckedContinuation<Void, Never>] = []
    /// The saves of `Attachment` records that have arrived.
    private(set) var arrived = 0

    init(_ inner: InMemoryRecordDatabase, holding: Bool = false, refusing: Bool = false, choiceDelay: Duration? = nil, refusesChoice: Bool = false) {
        self.refusesChoice = refusesChoice
        self.inner = inner
        self.holding = holding
        self.refusing = refusing
        self.choiceDelay = choiceDelay
    }

    /// Every read of the log from now on fails as an unreachable store's does.
    func failReads() { failing = true }

    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] {
        if failing { throw RecordDatabaseError.unavailable(underlying: Refused()) }
        return try await base.query(query)
    }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        if failing { throw RecordDatabaseError.unavailable(underlying: Refused()) }
        return try await base.records(ofType: type)
    }

    func release() {
        holding = false
        parked.forEach { $0.resume() }
        parked = []
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if let choiceDelay, records.contains(where: { $0.id == ModelChoice.recordID }) {
            try? await Task.sleep(for: choiceDelay)
        }
        if refusesChoice, records.contains(where: { $0.id == ModelChoice.recordID }) {
            throw RecordDatabaseError.unavailable(underlying: Refused())
        }
        if records.contains(where: { $0.type == TurnAttachment.recordType }) {
            arrived += 1
            if holding { await withCheckedContinuation { parked.append($0) } }
            if refusing { throw RecordDatabaseError.unavailable(underlying: Refused()) }
        }
        return try await base.save(records)
    }
}

/// A store whose zone feed answers nothing until `open`: iCloud's to a phone with no copy of a
/// long log. Everything else is answered.
private final class UnansweredFeed: ForwardingDatabase, @unchecked Sendable {
    let base: any RecordDatabase
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ base: any RecordDatabase) { self.base = base }

    func open() {
        let resumed = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiters = [] }
            return waiters
        }
        resumed.forEach { $0.resume() }
    }

    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if !opened { waiters.append(continuation) }
                return opened
            }
            if now { continuation.resume() }
        }
        return try await base.records(ofType: type)
    }
}
