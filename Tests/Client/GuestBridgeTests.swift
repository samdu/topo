import TopoAuth
import TopoCore
import TopoCoreTesting
import TopoTurn
import TopoUserland
import XCTest

@testable import Topo

/// The bridge between the log and the guest, over the in-memory log and a guest whose session
/// transcript is a real file. Every test that plays a crash makes a new bridge from the ledger on
/// disk and a new runner, as a relaunch would, and never carries the old bridge's memory over:
/// what the new one knows is what was written down, and what the guest's own transcript says.
@MainActor
final class GuestBridgeTests: XCTestCase {
    private var directory: URL!
    private let phone = DeviceID("phone")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var home: URL { directory.appendingPathComponent("home") }
    private var ledgerFile: URL { directory.appendingPathComponent("ledger.json") }

    /// One launch of the phone: a bridge read from the ledger on disk, over a guest with this
    /// script, and a runner of its own.
    private func launch(_ database: any RecordDatabase, _ script: ScriptedGuest.Answer...,
                        device: DeviceID? = nil) async throws -> (TurnRunner, GuestBridge, ScriptedGuest) {
        let guest = ScriptedGuest(home: home, script: script)
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        let device = device ?? phone
        let log = TurnLog(database: database)
        let lease = steadyLease(database, device)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: device), lease: lease, brain: bridge)
        return (runner, bridge, guest)
    }

    private func log(_ database: any RecordDatabase) async throws -> [Turn] {
        try await TurnLog(database: database).read().ordered
    }

    /// A turn another device writes, continuing the log as it stands.
    @discardableResult
    private func write(_ database: any RecordDatabase, _ role: TurnRole, _ text: String, device: String) async throws -> Turn {
        let log = TurnLog(database: database)
        return try await log.writer(for: DeviceID(device)).append(role, text, continuing: try await log.read())
    }

    // MARK: - Spoken turns

    /// A spoken turn's text carries the mark (`SpokenMark`), and the guest is given its words with
    /// `SpokenTurn.line` after them in the mark's place; the log keeps the text as it was sent.
    func testASpokenTurnIsGivenTheSpokenLineInTheMarksPlace() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("In the drawer."))
        let said = SpokenMark.marked("where are my keys?")
        _ = try await runner.run(said, model: .sonnet, nonce: "said-aloud")
        XCTAssertEqual(guest.inputs, ["where are my keys?\n\n" + SpokenTurn.line])
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), [said, "In the drawer."])
    }

    /// Spoken words given ahead of their turn (`hear`) carry the line, and the turn they become is
    /// answered by that input.
    func testSpokenWordsGivenAheadCarryTheSpokenLine() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Paris."))
        let said = SpokenMark.marked("capital of France?")
        let heard = await bridge.hear(said, nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        XCTAssertEqual(guest.inputs, ["capital of France?\n\n" + SpokenTurn.line])
        let result = try await runner.run(said, model: .sonnet, nonce: "n1", known: [])
        XCTAssertEqual(result.assistant.text, "Paris.")
        XCTAssertEqual(guest.inputs.count, 1, "the guest was asked again")
    }

    /// A typed turn is given its words alone, though they say what the mark says further in.
    func testATypedTurnIsNotGivenTheSpokenLine() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("Noted."))
        _ = try await runner.run("note: " + SpokenMark.marker, model: .sonnet, nonce: "typed")
        XCTAssertEqual(guest.inputs, ["note: " + SpokenMark.marker])
    }

    /// A spoken turn another device wrote, asked by `answer` from the log, carries the line too.
    func testASpokenTurnAnsweredFromTheLogIsGivenTheSpokenLine() async throws {
        let db = InMemoryRecordDatabase()
        try await write(db, .person, SpokenMark.marked("turn the lights off"), device: "watch-1")
        let (runner, _, guest) = try await launch(db, .reply("Done."))
        _ = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(guest.inputs.last, "turn the lights off\n\n" + SpokenTurn.line)
    }

    /// Only the turns being answered carry the line: a spoken turn told as context is told as its
    /// words, with neither the mark nor the line, and a typed turn beside a spoken one keeps its
    /// words alone.
    func testOnlyTheSpokenTurnsAnsweredCarryTheLine() {
        func turn(_ sequence: Int64, _ text: String, _ nonce: String) -> Turn {
            Turn(ref: TurnRef(device: phone, sequence: sequence), parents: [], role: .person, text: text, at: Date(), nonce: nonce)
        }
        let input = GuestBridge.render(unseen: [turn(1, SpokenMark.marked("earlier"), "old")],
                                       answering: [turn(2, "typed", "typed"), turn(3, SpokenMark.marked("said"), "said")],
                                       fresh: false)
        XCTAssertTrue(input.contains("Them: earlier\n"))
        XCTAssertFalse(input.contains(SpokenMark.marker), "the mark reached the guest")
        XCTAssertTrue(input.hasSuffix("typed\n\nsaid\n\n" + SpokenTurn.line))
        XCTAssertEqual(input.components(separatedBy: SpokenTurn.line).count, 2, "the line was given more than once")
    }

    /// Through the harness: a turn `markSpoken` marked is logged with the mark and reaches the guest
    /// with the line, a typed one after it without either, and the row holds the words alone. A
    /// typed turn whose words are the mark's form is logged escaped and given as typed.
    func testTheHarnessMarkReachesTheLogAndTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("In the drawer."), .reply("You're welcome."), .reply("Noted.")])
        let harness = harness(db, guest)
        let said = harness.willSend("where are my keys?")
        harness.markSpoken(said)
        XCTAssertEqual(harness.waiting, ["where are my keys?"], "the row shows the mark")
        await harness.retry()
        harness.willSend("thanks")
        await harness.retry()
        XCTAssertEqual(guest.inputs.first, "where are my keys?\n\n" + SpokenTurn.line)
        XCTAssertFalse(guest.inputs.last?.contains(SpokenTurn.line) ?? true, "a typed turn was given the line")
        let literal = SpokenMark.marked("not said")
        harness.willSend(literal)
        await harness.retry()
        XCTAssertEqual(guest.inputs.last, literal, "a typed turn in the mark's form was not given as typed")
        let logged = try await log(db)
        XCTAssertEqual(logged.filter { $0.role == .person }.map(\.text),
                       [SpokenMark.marked("where are my keys?"), "thanks", SpokenMark.typed(literal)])
    }

    /// What the guest says unasked is in the log once, the launch after a crash included, and the
    /// guest is not told its own words back.
    func testWhatTheGuestSaysUnaskedReachesTheLogOnce() async throws {
        let db = InMemoryRecordDatabase()
        let (first, bridge, guest) = try await launch(db, .reply("It's under way."))
        _ = try await first.run("make me a tracker", model: .sonnet)
        guest.says("Your tracker is ready.", id: "m2")
        let kept = await bridge.unasked()
        XCTAssertEqual(kept?.text, "Your tracker is ready.")
        // The app dies before the words are written: the ledger has them.
        let (second, _, next) = try await launch(db, .reply("You're welcome."))
        _ = try await second.answerPending(model: .sonnet)
        let none = try await second.answerPending(model: .sonnet)
        XCTAssertNil(none)
        _ = try await second.run("thanks", model: .sonnet)
        let logged = try await log(db)
        XCTAssertEqual(logged.map(\.text), ["make me a tracker", "It's under way.", "Your tracker is ready.", "thanks", "You're welcome."])
        XCTAssertEqual(next.inputs, ["thanks"], "the guest was told its own words")
        // What it says later is not behind what is in the log already.
        next.says("And the chart.", id: "m3")
        let later = try await second.answerPending(model: .sonnet)
        XCTAssertEqual(later?.text, "And the chart.")
    }

    /// Words in the log whose landing the ledger never heard of are not told to the session that
    /// said them, and words of a session since left are told to the one that answers now.
    func testUnaskedWordsAreToldOnlyToASessionThatDidNotSayThem() async throws {
        for (session, told) in [("S1", false), ("S0", true)] {
            try? FileManager.default.removeItem(at: ledgerFile)
            let db = InMemoryRecordDatabase()
            let (runner, bridge, guest) = try await launch(db, .reply("It's under way."), .reply("You're welcome."))
            let reply = try await runner.run("make me a tracker", model: .sonnet)
            guest.says("Your tracker is ready.", id: "m1", session: session)
            let unasked = await bridge.unasked()
            let words = try XCTUnwrap(unasked)
            // The save landed and its acknowledgement was lost.
            _ = try await TurnLog(database: db).writer(for: DeviceID("other"))
                .append(.assistant, words.text, parents: [reply.assistant.ref], nonce: words.nonce)
            _ = try await runner.run("thanks", model: .sonnet)
            XCTAssertEqual(guest.inputs.last?.contains("Your tracker is ready."), told, "said by \(session)")
        }
    }

    /// Words of the person's given to the guest before the log has them go into it first, and the
    /// unasked words are on disk meanwhile.
    func testUnaskedWordsWaitForWordsTheLogDoesNotHaveYet() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .reply("It's under way."))
        let heard = await bridge.hear("make me a tracker", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        guest.says("Your tracker is ready.", id: "m1")
        let early = await bridge.unasked()
        XCTAssertNil(early, "they would be in the log ahead of what they answer")
        let onDisk = try JSONDecoder().decode(GuestLedger.self, from: Data(contentsOf: ledgerFile))
        XCTAssertEqual(onDisk.unasked?.map(\.text), ["Your tracker is ready."])
    }

    /// The session gives its words once, so a disk that will not take them is asked again on the
    /// next pass, with nothing new said.
    func testUnaskedWordsTheDiskWouldNotTakeAreSavedOnALaterPass() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .reply("It's under way."))
        // Words the log does not have yet hold these back from it.
        let heard = await bridge.hear("make me a tracker", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        func onDisk() throws -> [String]? {
            try JSONDecoder().decode(GuestLedger.self, from: Data(contentsOf: ledgerFile)).unasked?.map(\.text)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        guest.says("Your tracker is ready.", id: "m1")
        _ = await bridge.unasked()
        XCTAssertNil(try onDisk(), "the disk took them")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        _ = await bridge.unasked()
        XCTAssertEqual(try onDisk(), ["Your tracker is ready."])
    }

    // MARK: - Compaction

    /// `/compact` is not a turn: the ledger on disk is the same bytes after it, nothing reaches
    /// the log, and the guest's coverage of the log is what it was.
    func testCompactingIsNotATurn() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Noted."), .compacts(pre: 31_502, post: 1_471), .reply("Marmalade."))
        _ = try await runner.run("the word is marmalade", model: .sonnet)
        let ledger = try Data(contentsOf: ledgerFile)
        let seen = await bridge.current.seen
        let turns = try await log(db)

        let outcome = await bridge.compact()
        XCTAssertEqual(outcome, .done(pre: 31_502, post: 1_471))
        XCTAssertEqual(guest.inputs.last, GuestBridge.compactCommand)
        XCTAssertEqual(try Data(contentsOf: ledgerFile), ledger, "the compaction wrote the ledger")
        let after = await bridge.current
        XCTAssertEqual(after.seen, seen)
        XCTAssertNil(after.pending)
        let logged = try await log(db)
        XCTAssertEqual(logged, turns, "the compaction reached the log")

        // The conversation goes on in the same session, told nothing over again.
        _ = try await runner.run("what was the word?", model: .sonnet)
        XCTAssertEqual(guest.inputs.last, "what was the word?")
        let texts = try await log(db).map(\.text)
        XCTAssertEqual(texts, ["the word is marmalade", "Noted.", "what was the word?", "Marmalade."])
    }

    /// A turn asked while a compaction runs waits for it, and is answered by its own input.
    func testATurnAskedDuringACompactionWaitsAndIsAnsweredByItsOwnInput() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hang, .reply("Hello."))
        let compacting = Task { await bridge.compact() }
        try await eventually("the guest to take the compaction") { guest.inputs == [GuestBridge.compactCommand] }
        let asking = Task { try await runner.run("hello", model: .sonnet) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guest.inputs.count, 1, "a turn went to the guest beside the compaction")
        guest.finishHanging(with: "")
        let outcome = await compacting.value
        XCTAssertEqual(outcome, .failed("Claude Code answered without compacting"), "a result with no boundary was taken as done")
        _ = try await asking.value
        XCTAssertEqual(guest.inputs, [GuestBridge.compactCommand, "hello"])
        let texts = try await log(db).map(\.text)
        XCTAssertEqual(texts, ["hello", "Hello."])
    }

    /// A compaction asked for during a turn runs after it, never beside it.
    func testACompactionAskedDuringATurnRunsAfterIt() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hang, .compacts(pre: 900, post: 90))
        let asking = Task { try await runner.run("a long one", model: .sonnet) }
        try await eventually("the guest to take the turn") { guest.inputs.count == 1 }
        let compacting = Task { await bridge.compact() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guest.inputs, ["a long one"], "the compaction went to the guest under a turn")
        guest.finishHanging(with: "Done.")
        _ = try await asking.value
        let outcome = await compacting.value
        XCTAssertEqual(outcome, .done(pre: 900, post: 90))
        XCTAssertEqual(guest.inputs, ["a long one", GuestBridge.compactCommand])
    }

    /// A compaction that did not happen says so, with Claude Code's reason where it gave one.
    func testAFailedCompactionSaysSo() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .compactFails("too_few_groups"), .notReceived("the process exited"),
                                                  .errorResult("compaction is disabled"))
        let refusedByClaude = await bridge.compact()
        XCTAssertEqual(refusedByClaude, .failed("too_few_groups"))
        let exited = await bridge.compact()
        guard case .failed = exited else { return XCTFail("a process that exited was \(exited)") }
        let errored = await bridge.compact()
        guard case .failed = errored else { return XCTFail("an error result was \(errored)") }
        guest.refuse("the userland is still downloading")
        let notUp = await bridge.compact()
        guard case .unavailable(let why) = notUp else { return XCTFail("a guest not up was \(notUp)") }
        XCTAssertTrue(why.contains("still downloading"), why)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a compaction wrote a ledger")
    }

    /// A turn Claude Code compacted under before answering is answered with its own words.
    func testATurnThatCompactedMidwayIsAnsweredWithItsOwnWords() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, _) = try await launch(db, .compactsThenReplies("Still here.", pre: 36_237, post: 4_386))
        let result = try await runner.run("are you there?", model: .sonnet)
        XCTAssertEqual(result.reply.text, "Still here.")
        XCTAssertEqual(result.reply.context, 4_486)
        let texts = try await log(db).map(\.text)
        XCTAssertEqual(texts, ["are you there?", "Still here."])
        let pending = await bridge.current.pending
        XCTAssertNil(pending)
    }

    /// The setting reaches the guest as the percent, and Automatic as none.
    func testTheCompactionSettingReachesTheGuest() async throws {
        let (_, bridge, guest) = try await launch(InMemoryRecordDatabase())
        await bridge.use(compaction: .percent(60))
        await bridge.use(compaction: .auto)
        XCTAssertEqual(guest.thresholds, [60, nil])
    }

    /// Message threads reach the guest as the name the launch sets, and off as none; the harness
    /// reads them on on a device that was never told otherwise, and keeps what it is told.
    func testTheThreadsSettingReachesTheGuestAsTheNameOrNone() async throws {
        let guest = ScriptedGuest(home: home, script: [])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = UserDefaults(suiteName: name)!
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: InMemoryRecordDatabase(), device: phone, ensureZone: {},
                              defaults: defaults, brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        XCTAssertEqual(harness.threads, .standard)
        harness.threads = .off
        try await eventually("off told") { guest.threads == [nil] }
        harness.threads = MessageThreads.Setting(on: true, variable: "CLAUDE_CODE_THREADS")
        try await eventually("the rename told") { guest.threads == [nil, "CLAUDE_CODE_THREADS"] }
        XCTAssertEqual(MessageThreads.Setting(defaults: defaults), MessageThreads.Setting(on: true, variable: "CLAUDE_CODE_THREADS"))
    }

    /// The harness's hand on it: the setting is kept and told to the guest, a compaction's end is
    /// kept for Settings and `topo context` and sets the context, a second asked meanwhile asks
    /// nothing, the window is the last result's, and a sign-out leaves none of it.
    func testTheHarnessKeepsTheSettingAndWhatACompactionCameTo() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.hang, .compactFails("too_few_groups")])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = UserDefaults(suiteName: name)!
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: defaults, brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        XCTAssertEqual(harness.compaction, .auto)
        XCTAssertNil(harness.threshold, "a threshold was said with no window known")
        harness.compaction = .percent(60)
        XCTAssertEqual(defaults.integer(forKey: Compaction.key), 60)
        try await eventually("the guest to be told") { guest.thresholds == [60] }

        XCTAssertTrue(harness.compact())
        XCTAssertTrue(harness.compacting)
        XCTAssertFalse(harness.compact(), "a second compaction was asked for beside the first")
        try await eventually("the guest to take the compaction") { guest.inputs == [GuestBridge.compactCommand] }
        relay.tell(.update(.event(.compacted(.init(trigger: "manual", pre: 31_502, post: 1_471)))))
        relay.tell(.update(.ended(.answered(.init(isError: false, subtype: "success", text: "", session: "S1",
                                                  duration: .milliseconds(10), window: 200_000)))))
        XCTAssertEqual(harness.window, 200_000)
        XCTAssertEqual(harness.threshold, 108_000)
        guest.finishHanging(with: "")
        try await eventually("the compaction to end") { !harness.compacting }
        XCTAssertEqual(harness.lastCompaction, "failed: Claude Code answered without compacting")

        XCTAssertTrue(harness.compact())
        try await eventually("the second to end") { !harness.compacting }
        XCTAssertEqual(harness.lastCompaction, "failed: too_few_groups")

        // A compaction still running at a sign-out says nothing to the login after it.
        guest.then(.hang)
        XCTAssertTrue(harness.compact())
        try await eventually("the guest to take the third") { guest.inputs.count == 3 }
        await harness.forget()
        guest.finishHanging(with: "")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(harness.compacting)
        XCTAssertNil(harness.lastCompaction)
        XCTAssertNil(harness.window)
        XCTAssertEqual(harness.compaction, .percent(60), "the setting went with the login; the model's does not")
    }

    /// A compaction asked for while a sign-out is ending the guest asks the guest nothing and
    /// says nothing to the login after it; nor does one asked for during a demotion, which
    /// leaves nothing of the last compaction or the window standing.
    func testACompactionAskedWhileTheGuestIsBeingForgottenAsksNothing() async throws {
        let scripted = ScriptedGuest(home: home, script: [.compacts(pre: 900, post: 90), .resultOnly("")])
        let guest = SlowForgetGuest(scripted)
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: InMemoryRecordDatabase(), device: phone,
                              ensureZone: {}, defaults: UserDefaults(suiteName: name)!, brain: bridge, relay: relay,
                              leaseSleep: parked, pause: { _ in throw CancellationError() })
        XCTAssertTrue(harness.compact())
        try await eventually("the first compaction to end") { !harness.compacting }
        XCTAssertEqual(harness.lastCompaction, "900 → 90 tokens")
        XCTAssertNil(harness.context, "the boundary's count was taken for the next reply's context")
        relay.tell(.update(.ended(.answered(.init(isError: false, subtype: "success", text: "", session: "S1",
                                                  duration: .milliseconds(10), window: 200_000)))))

        for leave in [{ await harness.becomeClient() }, { await harness.forget() }] as [@MainActor () async -> Void] {
            let leaving = Task { await leave() }
            try await eventually("the guest to be told to forget") { guest.forgetting }
            XCTAssertNil(harness.lastCompaction)
            XCTAssertNil(harness.window)
            XCTAssertFalse(harness.compact(), "a compaction was asked for under a login on its way out")
            try await Task.sleep(for: .milliseconds(50))
            guest.release()
            await leaving.value
            XCTAssertEqual(scripted.inputs, [GuestBridge.compactCommand])
            XCTAssertNil(harness.lastCompaction)
            XCTAssertFalse(harness.compacting)
            guest.hold()
        }
        guest.release()
        XCTAssertEqual(harness.leaving, 0)
    }

    // MARK: - Reconciliation, the function

    func testReconciliationOfEachVerdict() {
        let pending = GuestLedger.Pending(input: "in", nonce: "answer/a", parents: [], answering: [], covers: Coverage(),
                                          session: "S1", sentAt: Date(), state: .sent)
        var askedAgain = pending
        askedAgain.askAgain = true
        XCTAssertEqual(Reconciliation.of(pending, verdict: .notReceived, request: "answer/a"), .clear)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .notReceived, request: nil), .clear)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .unreadable, request: "answer/a"), .unknown)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .unreadable, request: "answer/b"), .unknown)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .unreadable, request: nil), .unknown)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .answered("hi"), request: "answer/a"), .answered("hi"))
        XCTAssertEqual(Reconciliation.of(pending, verdict: .answered("hi"), request: "answer/b"),
                       .owed(OwedReply(parents: [], nonce: "answer/a", text: "hi")))
        XCTAssertEqual(Reconciliation.of(pending, verdict: .answered("hi"), request: nil),
                       .owed(OwedReply(parents: [], nonce: "answer/a", text: "hi")))
        XCTAssertEqual(Reconciliation.of(pending, verdict: .unresolved, request: "answer/a"), .unresolved)
        XCTAssertEqual(Reconciliation.of(askedAgain, verdict: .unresolved, request: "answer/a"), .askAgain)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .unresolved, request: "answer/b"), .superseded)
        XCTAssertEqual(Reconciliation.of(pending, verdict: .unresolved, request: nil), .hold)

        // Known received — answered, or read and cut off — is never cleared by a read that does
        // not find the input.
        for state in [GuestLedger.Pending.State.unresolved, .answered] {
            var known = pending
            known.state = state
            XCTAssertEqual(Reconciliation.of(known, verdict: .notReceived, request: "answer/a"), .unresolved, "\(state)")
            XCTAssertEqual(Reconciliation.of(known, verdict: .notReceived, request: "answer/b"), .superseded, "\(state)")
            XCTAssertEqual(Reconciliation.of(known, verdict: .notReceived, request: nil), .hold, "\(state)")
            known.askAgain = true
            XCTAssertEqual(Reconciliation.of(known, verdict: .notReceived, request: "answer/a"), .askAgain, "\(state)")
        }
    }

    func testCoverageIsASetOfRefsKeptAsRuns() throws {
        var seen = Coverage([TurnRef(device: phone, sequence: 1), TurnRef(device: phone, sequence: 2),
                             TurnRef(device: phone, sequence: 4)])
        seen.insert([TurnRef(device: DeviceID("watch-1"), sequence: 1), TurnRef(device: phone, sequence: 3)])
        XCTAssertEqual(seen.runs[phone.rawValue], [1...4])
        XCTAssertTrue(seen.contains(TurnRef(device: DeviceID("watch-1"), sequence: 1)))
        XCTAssertFalse(seen.contains(TurnRef(device: DeviceID("watch-1"), sequence: 2)))
        XCTAssertEqual(seen.count, 5)
        let decoded = try JSONDecoder().decode(Coverage.self, from: JSONEncoder().encode(seen))
        XCTAssertEqual(decoded, seen)
    }

    // MARK: - The pass's failure (#615)

    /// A turn whose guest was cut off is in the log with nothing owed for it: no words on the
    /// line, no reply held. Its line is the turn's own, not a pass's, so a pass that completes
    /// leaves it up; the clear #615 added takes down a pass's failure and no other.
    func testAPassThatCompletesLeavesACutOffTurnsFailureUp() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.cutOff])
        let (harness, _) = harness(db, guest)
        await harness.send("delete my old drafts")
        let cut = try XCTUnwrap(harness.failure, "the cut-off turn put nothing up")
        XCTAssertNotEqual(cut.source, .pass)
        XCTAssertTrue(harness.waiting.isEmpty, "words are still on the line: \(harness.waiting)")
        XCTAssertTrue(harness.unsaved.isEmpty, "a reply is held: \(harness.unsaved)")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["delete my old drafts"])
        await harness.refresh()
        await harness.answerPending()
        XCTAssertEqual(guest.inputs, ["delete my old drafts"], "the pass asked the guest again")
        XCTAssertEqual(harness.failure, cut, "a pass that completed took down the cut-off turn's line")
    }

    /// The person's turn is in the log and the guest's reply is whole, held for a save iCloud
    /// refused: nothing is on the line, but the reply is owed. A pass that fails puts its line up
    /// over iCloud's, and a pass that then completes, its read not whole, leaves it up: the
    /// reply is still owed.
    func testAPassThatCompletesLeavesItsFailureUpWhileAReplyIsUnsaved() async throws {
        let db = RefusingReplies()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.refuse(true)
        let nonce = harness.willSend("What is the capital of France?")
        await harness.retry()
        XCTAssertTrue(harness.waiting.isEmpty, "words are still on the line: \(harness.waiting)")
        XCTAssertEqual(harness.unsaved, [nonce: "Paris."])
        XCTAssertEqual(harness.failure?.source, .sync)
        // The pass writes the owed reply first, and its save is refused.
        await harness.answerPending()
        XCTAssertEqual(harness.failure?.source, .pass, "the pass's failure is not the last one up")
        // A record the log cannot read: the runner's read is not whole, so the pass completes
        // having done nothing.
        _ = try await db.wrapped.save([Record(type: Turn.recordType, id: RecordID("junk"))])
        await harness.answerPending()
        XCTAssertTrue(harness.waiting.isEmpty)
        XCTAssertEqual(harness.unsaved, [nonce: "Paris."], "the reply was saved")
        XCTAssertEqual(harness.failure?.source, .pass, "the red line came down with a reply still owed")
    }

    // MARK: - A turn lost or doubled

    /// The guest answered and the reply never reached the log; the app is killed. The next launch
    /// finds the reply in the guest's transcript and writes it without asking again.
    func testACrashAfterTheGuestAnsweredRecoversTheReplyWithoutAskingAgain() async throws {
        let db = RefusingReplies()
        let (first, _, firstGuest) = try await launch(db, .reply("Paris."))
        await db.refuse(true)
        do {
            _ = try await first.run("What is the capital of France?", model: .sonnet)
            XCTFail("the reply was written")
        } catch TurnRunnerError.replyFailed {}
        XCTAssertEqual(firstGuest.inputs, ["What is the capital of France?"])
        await db.refuse(false)

        let (second, bridge, guest) = try await launch(db)
        // The reply is owed the log: the pass writes it first, and then nothing waits.
        _ = try await second.answerPending(model: .sonnet)
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was asked again")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["What is the capital of France?", "Paris."])
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertTrue(turns.allSatisfy { ledger.seen.contains($0.ref) }, "the bookkeeping did not catch up")
        let again = try await second.answerPending(model: .sonnet)
        XCTAssertNil(again)
    }

    /// The same, found by the typed turn's own retry under its nonce: one reply, one nonce.
    func testARetryAfterAFailedAppendWritesOneReplyUnderOneNonce() async throws {
        let db = RefusingReplies()
        let (first, _, _) = try await launch(db, .reply("Calling."))
        await db.refuse(true)
        do {
            _ = try await first.run("call Helen", model: .sonnet, nonce: "said-once")
            XCTFail("the reply was written")
        } catch TurnRunnerError.replyFailed {}
        await db.refuse(false)

        let (second, _, guest) = try await launch(db)
        let result = try await second.run("call Helen", model: .sonnet, nonce: "said-once")
        XCTAssertEqual(result.assistant.text, "Calling.")
        XCTAssertTrue(guest.inputs.isEmpty)
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["call Helen", "Calling."])
        XCTAssertEqual(turns.last?.nonce, TurnRunner.replyNonce(for: [turns[0].ref]))
    }

    /// The input was read and the app was killed with no reply: the next launch leaves the turn
    /// unresolved and sends nothing; asking again, which the person chooses, sends it once.
    func testACrashAfterTheInputWasReadLeavesItUnresolvedAndSendsNothing() async throws {
        let db = InMemoryRecordDatabase()
        let (first, _, firstGuest) = try await launch(db, .hang)
        let killed = Task { try await first.run("delete my old drafts", model: .sonnet) }
        try await eventually("the guest to read the input") { firstGuest.inputs.count == 1 }
        _ = killed  // the app is killed here: nothing of it runs again

        let (second, bridge, guest) = try await launch(db)
        let answered = try await second.answerPending(model: .sonnet)
        XCTAssertNil(answered, "a turn the guest was cut off answering was answered by itself")
        XCTAssertTrue(guest.inputs.isEmpty, "an input the guest received was sent again")
        let logged1 = try await log(db)
        let person = try XCTUnwrap(logged1.first)
        let unresolved = await bridge.unresolved()
        XCTAssertEqual(unresolved, [person.ref])
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
        let still = try await second.answerPending(model: .sonnet)
        XCTAssertNil(still)
        XCTAssertTrue(guest.inputs.isEmpty)

        await bridge.askAgain()
        guest.then(.reply("Deleted three."))
        let reply = try await second.answerPending(model: .sonnet)
        XCTAssertEqual(reply?.text, "Deleted three.")
        XCTAssertEqual(guest.inputs, ["delete my old drafts"], "asked again once, because the person asked")
        let noneLeft = await bridge.unresolved()
        XCTAssertTrue(noneLeft.isEmpty)
    }

    /// The input was sent and the app was killed; on the next launch the guest's transcript cannot
    /// be read. A read that failed is not an answer: the record stays, nothing is sent, and once
    /// the transcript reads again the turn is what it is — here, received and cut off.
    func testATranscriptThatCannotBeReadSendsNothingAndKeepsTheRecord() async throws {
        let db = InMemoryRecordDatabase()
        let (first, _, firstGuest) = try await launch(db, .hang)
        let killed = Task { try await first.run("delete my old drafts", model: .sonnet) }
        try await eventually("the guest to read the input") { firstGuest.inputs.count == 1 }
        _ = killed

        let transcript = home.appendingPathComponent(".claude/projects/-home-topo/S1.jsonl")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: transcript.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: transcript.path) }
        try XCTSkipIf((try? Data(contentsOf: transcript)) != nil, "missing coverage: this host reads a file with no permissions")

        let (second, bridge, guest) = try await launch(db, .reply("Deleted."))
        let before = await bridge.current.pending
        do {
            _ = try await second.answerPending(model: .sonnet)
            XCTFail("a turn was answered over a transcript that could not be read")
        } catch TurnRunnerError.answerFailed(_, let error as GuestBridgeError) {
            XCTAssertEqual(error, .failed(GuestBridge.unknown))
        }
        XCTAssertTrue(guest.inputs.isEmpty, "the input was sent again over an unreadable transcript")
        let kept = await bridge.current.pending
        XCTAssertNotNil(kept)
        XCTAssertEqual(kept, before, "the record changed on a read that failed")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: transcript.path)
        let answered = try await second.answerPending(model: .sonnet)
        XCTAssertNil(answered)
        XCTAssertTrue(guest.inputs.isEmpty)
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
    }

    /// The same with the folder of transcripts unlistable rather than the file unreadable: a
    /// listing that failed is no answer, so the record stays and nothing is sent until it lists.
    func testATranscriptFolderThatCannotBeListedSendsNothingAndKeepsTheRecord() async throws {
        let db = InMemoryRecordDatabase()
        let (first, _, firstGuest) = try await launch(db, .hang)
        let killed = Task { try await first.run("delete my old drafts", model: .sonnet) }
        try await eventually("the guest to read the input") { firstGuest.inputs.count == 1 }
        _ = killed

        let folder = home.appendingPathComponent(".claude/projects/-home-topo")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try XCTSkipIf((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil,
                      "missing coverage: this host lists a folder with no permissions")

        let (second, bridge, guest) = try await launch(db, .reply("Deleted."))
        let before = await bridge.current.pending
        do {
            _ = try await second.answerPending(model: .sonnet)
            XCTFail("a turn was answered over a folder of transcripts that could not be listed")
        } catch TurnRunnerError.answerFailed(_, let error as GuestBridgeError) {
            XCTAssertEqual(error, .failed(GuestBridge.unknown))
        }
        XCTAssertTrue(guest.inputs.isEmpty, "the input was sent again over an unlisted folder")
        let kept = await bridge.current.pending
        XCTAssertEqual(kept, before, "the record changed on a listing that failed")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let answered = try await second.answerPending(model: .sonnet)
        XCTAssertNil(answered)
        XCTAssertTrue(guest.inputs.isEmpty)
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
    }

    /// The input was sent and the app was killed; on the next launch the bridge's own ledger is
    /// not a ledger (torn in half). A ledger that cannot be read is not an empty one: nothing is
    /// sent, nothing is written over the file, and once it reads again — in the same launch — the
    /// turn is what it is: received and cut off.
    func testALedgerThatCannotBeDecodedSendsNothingAndIsNotWrittenOver() async throws {
        let db = InMemoryRecordDatabase()
        let (first, _, firstGuest) = try await launch(db, .hang)
        let killed = Task { try await first.run("delete my old drafts", model: .sonnet) }
        try await eventually("the guest to read the input") { firstGuest.inputs.count == 1 }
        _ = killed
        let recorded = try Data(contentsOf: ledgerFile)
        let torn = Data(recorded.prefix(recorded.count / 2))
        try torn.write(to: ledgerFile)

        let (second, bridge, guest) = try await launch(db, .reply("Deleted."))
        try await assertRefusedOverAnUnreadLedger(second, bridge)
        XCTAssertTrue(guest.inputs.isEmpty, "the input was sent again over a ledger that could not be read")
        XCTAssertEqual(try Data(contentsOf: ledgerFile), torn, "the ledger was written over")

        try recorded.write(to: ledgerFile)
        let answered = try await second.answerPending(model: .sonnet)
        XCTAssertNil(answered)
        XCTAssertTrue(guest.inputs.isEmpty, "an input the guest received was sent again")
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
    }

    /// The same with a ledger the process cannot open: refused, not written over, and read again
    /// by the next request once it can be.
    func testALedgerThatCannotBeOpenedSendsNothingAndIsReadAgain() async throws {
        let db = InMemoryRecordDatabase()
        let (first, _, firstGuest) = try await launch(db, .hang)
        let killed = Task { try await first.run("delete my old drafts", model: .sonnet) }
        try await eventually("the guest to read the input") { firstGuest.inputs.count == 1 }
        _ = killed
        let recorded = try Data(contentsOf: ledgerFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ledgerFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledgerFile.path) }
        try XCTSkipIf((try? Data(contentsOf: ledgerFile)) != nil, "missing coverage: this host reads a file with no permissions")

        let (second, bridge, guest) = try await launch(db, .reply("Deleted."))
        try await assertRefusedOverAnUnreadLedger(second, bridge)
        XCTAssertTrue(guest.inputs.isEmpty, "the input was sent again over a ledger that could not be read")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledgerFile.path)
        XCTAssertEqual(try Data(contentsOf: ledgerFile), recorded, "the ledger was written over")
        let answered = try await second.answerPending(model: .sonnet)
        XCTAssertNil(answered)
        XCTAssertTrue(guest.inputs.isEmpty, "an input the guest received was sent again")
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
    }

    /// Two passes over a ledger that cannot be read: each refused with the reason, nothing owed,
    /// nothing held as unresolved, and the diagnostics row saying why.
    private func assertRefusedOverAnUnreadLedger(_ runner: TurnRunner, _ bridge: GuestBridge) async throws {
        for _ in 0..<2 {
            do {
                _ = try await runner.answerPending(model: .sonnet)
                XCTFail("a turn was answered over a ledger that could not be read")
            } catch TurnRunnerError.answerFailed(_, let error as GuestBridgeError) {
                XCTAssertEqual(error, .failed(GuestBridge.ledgerUnreadable))
            }
        }
        let owed = await bridge.owed()
        XCTAssertNil(owed)
        await bridge.askAgain()
        let described = await bridge.describe()
        XCTAssertTrue(described.contains("ledger could not be read"), described)
    }

    /// CloudKit took the reply and the app died before the bookkeeping moved. The next launch finds
    /// the reply in the log by its nonce and catches up; nothing is sent for it, and the next turn
    /// is told nothing it has already seen.
    func testACrashAfterCloudKitAcceptedTheReplyCatchesUpWithNothingSent() async throws {
        let db = RefusingReplies()
        let (first, _, _) = try await launch(db, .reply("Paris."))
        await db.loseNextReplyAcknowledgement()
        do {
            _ = try await first.run("capital of France?", model: .sonnet)
            XCTFail("the acknowledgement arrived")
        } catch TurnRunnerError.replyFailed(_, let underlying) {
            // The lost acknowledgement, and not the reply refused for any other reason.
            guard case RecordDatabaseError.unavailable = underlying else {
                return XCTFail("the reply failed before its save: \(underlying)")
            }
        }
        let armed = await db.acknowledgementStillToLose
        XCTAssertFalse(armed, "the reply's save never reached the log")
        let logged2 = try await log(db)
        XCTAssertEqual(logged2.map(\.text), ["capital of France?", "Paris."], "the reply is in the log")

        let (second, bridge, guest) = try await launch(db, .reply("Berlin."))
        let result = try await second.run("and Germany?", model: .sonnet)
        XCTAssertEqual(result.assistant.text, "Berlin.")
        XCTAssertEqual(guest.inputs, ["and Germany?"], "the guest was told what it had already seen")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["capital of France?", "Paris.", "and Germany?", "Berlin."])
        XCTAssertEqual(Set(turns.map(\.nonce)).count, 4, "a reply was written twice")
        let ledger = await bridge.current
        XCTAssertTrue(turns.allSatisfy { ledger.seen.contains($0.ref) })
    }

    /// A reply the guest finished for a turn the log has moved on from (the person said more before
    /// the reply was written) is written first, under its own nonce, and never asked for again.
    func testAnOwedReplyIsWrittenBeforeTheNextTurnUnderItsOwnNonce() async throws {
        let db = RefusingReplies()
        let (first, _, _) = try await launch(db, .reply("Paris."))
        await db.refuse(true)
        let firstTurn = try? await first.run("capital of France?", model: .sonnet)
        XCTAssertNil(firstTurn)
        await db.refuse(false)

        let (second, _, guest) = try await launch(db, .reply("Berlin."))
        _ = try await second.run("and Germany?", model: .sonnet)
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["capital of France?", "Paris.", "and Germany?", "Berlin."])
        XCTAssertEqual(turns[1].nonce, TurnRunner.replyNonce(for: [turns[0].ref]))
        XCTAssertEqual(turns[2].parents, [turns[1].ref], "the next turn continues the owed reply")
        XCTAssertEqual(guest.inputs, ["and Germany?"])
    }

    /// The guest finished a reply whose write failed, and another device then said something and
    /// had it answered, so the log's head is a reply and no person's turn waits. The next pass
    /// still writes the owed reply, under its own nonce, without asking the guest.
    func testAnOwedReplyIsWrittenByTheAnsweringPassWhenTheHeadIsAReply() async throws {
        let db = RefusingReplies()
        let (first, _, _) = try await launch(db, .reply("Paris."))
        await db.refuse(true)
        let refused = try? await first.run("capital of France?", model: .sonnet)
        XCTAssertNil(refused)
        await db.refuse(false)
        try await write(db, .person, "and Spain?", device: "watch-1")
        try await write(db, .assistant, "Madrid.", device: "hub")

        let (second, bridge, guest) = try await launch(db)
        _ = try await second.answerPending(model: .sonnet)
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was asked again")
        let turns = try await log(db)
        XCTAssertEqual(turns.filter { $0.text == "Paris." }.count, 1)
        let paris = try XCTUnwrap(turns.first { $0.text == "Paris." })
        let question = try XCTUnwrap(turns.first { $0.text == "capital of France?" })
        XCTAssertEqual(paris.parents, [question.ref])
        XCTAssertEqual(paris.nonce, TurnRunner.replyNonce(for: [question.ref]))
        let pending = await bridge.current.pending
        XCTAssertNil(pending)
        let again = try await second.answerPending(model: .sonnet)
        XCTAssertNil(again)
        let after = try await log(db)
        XCTAssertEqual(after.count, turns.count, "a second pass wrote something")
    }

    /// The chat's harness over a scripted guest, with a pause that ends the answering loop after
    /// one pass, so `answering(every:)` is one pass of the loop.
    private func harnessOverGuest(_ db: any RecordDatabase, _ script: [ScriptedGuest.Answer]) -> (Harness, GuestBridge, ScriptedGuest) {
        let guest = ScriptedGuest(home: home, script: script)
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let defaults = UserDefaults(suiteName: name)!
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: defaults, brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        return (harness, bridge, guest)
    }

    /// The same through the chat's answering loop (`Harness.passHasWork`): the pass reads a log
    /// whose head is another device's reply with nothing the person's unanswered, and still asks
    /// the runner, since the brain owes the log a reply. The owed reply lands under its own nonce
    /// and the guest is not asked again.
    func testTheLoopWritesAnOwedReplyWhenTheHeadIsAnotherDevicesReply() async throws {
        let db = RefusingReplies()
        let (harness, bridge, guest) = harnessOverGuest(db, [.reply("Paris.")])
        await db.refuse(true)
        await harness.send("capital of France?")
        XCTAssertEqual(guest.inputs, ["capital of France?"])
        let owed = await bridge.current.pending
        XCTAssertNotNil(owed, "the refused reply is not held for the log")
        await db.refuse(false)
        try await write(db, .person, "and Spain?", device: "watch-1")
        try await write(db, .assistant, "Madrid.", device: "hub")

        await harness.answering(every: .seconds(5))

        XCTAssertEqual(guest.inputs, ["capital of France?"], "the guest was asked again")
        let turns = try await log(db)
        XCTAssertEqual(turns.filter { $0.text == "Paris." }.count, 1, "\(turns.map(\.text))")
        let paris = try XCTUnwrap(turns.first { $0.text == "Paris." })
        let question = try XCTUnwrap(turns.first { $0.text == "capital of France?" })
        XCTAssertEqual(paris.parents, [question.ref])
        XCTAssertEqual(paris.nonce, TurnRunner.replyNonce(for: [question.ref]))
        let settled = await bridge.current.pending
        XCTAssertNil(settled, "the owed reply landed and is still held")
    }

    /// A turn the guest was cut off answering stands at the log's head, held unresolved: a pass
    /// of the loop reads the log once, asks the runner nothing, and the guest is not told the
    /// turn again (`Harness.passHasWork` skips what the brain holds as cut off).
    func testTheLoopReadsOnceOverACutOffHeadAndTellsTheGuestNothing() async throws {
        let memory = InMemoryRecordDatabase()
        let db = CountingDatabase(memory)
        let (harness, _, guest) = harnessOverGuest(db, [.cutOff, .reply("Fine.")])
        await harness.send("run the report")
        XCTAssertEqual(guest.inputs, ["run the report"])
        let logged = try await log(memory)
        XCTAssertEqual(logged.map(\.text), ["run the report"], "the cut-off turn was answered")

        let before = await db.reads(ofType: Turn.recordType)
        await harness.answering(every: .seconds(5))
        let during = await db.reads(ofType: Turn.recordType) - before

        XCTAssertEqual(during, 1, "a pass over a cut-off head read the log more than once")
        XCTAssertEqual(guest.inputs, ["run the report"], "the guest was told the cut-off turn again")
        let after = try await log(memory)
        XCTAssertEqual(after.map(\.text), ["run the report"])
    }

    /// Two limbs spoke at once: one reply joins both, and the guest hears both.
    func testAnsweringAForkWritesOneReply() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("Both done."))
        let root = try await write(db, .person, "start", device: "pad")
        let watch = TurnLog(database: db)
        let fromWatch = try await watch.writer(for: DeviceID("watch-1")).append(.person, "buy milk", parents: [root.ref])
        let fromPad = try await watch.writer(for: DeviceID("tv-1")).append(.person, "buy eggs", parents: [root.ref])

        let reply = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(Set(try XCTUnwrap(reply).parents), [fromWatch.ref, fromPad.ref])
        let again = try await runner.answerPending(model: .sonnet)
        XCTAssertNil(again)
        let logged3 = try await log(db)
        XCTAssertEqual(logged3.filter { $0.role == .assistant }.count, 1)
        XCTAssertEqual(guest.inputs.count, 1)
        let input = try XCTUnwrap(guest.inputs.first)
        XCTAssertTrue(input.contains("buy milk") && input.contains("buy eggs"), input)
        XCTAssertTrue(input.contains("start"), input)
    }

    /// A turn cut off at the teardown (no crash) is unresolved; the person saying something new
    /// moves past it, and the guest is not told again what it already read.
    func testAnAbandonedTurnIsUnresolvedAndANewTurnMovesPastIt() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .cutOff, .reply("Fine."))
        do {
            _ = try await runner.run("run the report", model: .sonnet)
            XCTFail("an abandoned turn was answered")
        } catch TurnRunnerError.replyFailed(_, let underlying) {
            XCTAssertEqual(underlying as? GuestBridgeError, .unresolved)
        }
        let answered = try await runner.answerPending(model: .sonnet)
        XCTAssertNil(answered)
        XCTAssertEqual(guest.inputs, ["run the report"])

        _ = try await runner.run("never mind", model: .sonnet)
        XCTAssertEqual(guest.inputs, ["run the report", "never mind"])
        let unresolved = await bridge.unresolved()
        XCTAssertTrue(unresolved.isEmpty)
    }

    /// A turn cut off and then moved past: the guest is not told it again, but nothing it carried
    /// counts as seen until the reply to the turn that moved past it is in the log. With that
    /// reply's append refused, the coverage has not moved; once it is written, it has.
    func testMovingPastACutOffTurnAdvancesTheCoverageOnlyWhenTheReplyLands() async throws {
        let db = RefusingReplies()
        let (runner, bridge, guest) = try await launch(db, .cutOff, .reply("Fine."))
        let cut = try? await runner.run("run the report", model: .sonnet)
        XCTAssertNil(cut)
        let seenBefore = await bridge.current.seen
        let logged = try await log(db)
        let report = try XCTUnwrap(logged.first)

        await db.refuse(true)
        let refused = try? await runner.run("never mind", model: .sonnet)
        XCTAssertNil(refused)
        XCTAssertEqual(guest.inputs, ["run the report", "never mind"], "the guest was told the cut-off turn again")
        let afterRefusal = await bridge.current
        XCTAssertEqual(afterRefusal.seen, seenBefore, "the coverage moved before the reply landed")
        XCTAssertFalse(afterRefusal.seen.contains(report.ref))
        XCTAssertNotNil(afterRefusal.pending)

        await db.refuse(false)
        _ = try await runner.answerPending(model: .sonnet)
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["run the report", "never mind", "Fine."])
        let landed = await bridge.current
        XCTAssertTrue(turns.allSatisfy { landed.seen.contains($0.ref) }, "the coverage did not catch up once it landed")
        XCTAssertEqual(guest.inputs.count, 2)
    }

    /// Claude Code ended the turn with an error result and lives on, its transcript not yet
    /// written: the bridge does not read it, the turn is unresolved, and nothing is sent again.
    func testAnErrorResultIsUnresolvedAndNothingIsSentAgain() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .errorResult("API Error: 529 Overloaded"), .reply("Too late."))
        do {
            _ = try await runner.run("run the report", model: .sonnet)
            XCTFail("a turn that ended in an error result was answered")
        } catch TurnRunnerError.replyFailed(_, let underlying) {
            XCTAssertEqual(underlying as? GuestBridgeError, .unresolved)
        }
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
        let answered = try await runner.answerPending(model: .sonnet)
        XCTAssertNil(answered)
        XCTAssertEqual(guest.inputs, ["run the report"], "a turn the guest received was sent again")
    }

    /// The error result said Claude Code received the turn, and its transcript never shows the
    /// input: a record known received is not cleared by a read that does not find it, so no
    /// later pass sends the turn again.
    func testAnErrorResultStaysUnresolvedWhateverTheTranscriptLaterSays() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .errorResult("API Error: 529 Overloaded"), .reply("Too late."))
        let failed = try? await runner.run("run the report", model: .sonnet)
        XCTAssertNil(failed)
        for _ in 0..<3 {
            let answered = try await runner.answerPending(model: .sonnet)
            XCTAssertNil(answered)
        }
        XCTAssertEqual(guest.inputs, ["run the report"], "a turn the guest received was sent again")
        let state = await bridge.current.pending?.state
        XCTAssertEqual(state, .unresolved)
        let unresolved = await bridge.unresolved()
        XCTAssertEqual(unresolved.count, 1)
    }

    /// The answer stopped listening — its task cancelled — while the guest still had the turn,
    /// before Claude Code wrote the input to its transcript. Nothing is concluded: the record
    /// stays as sent, the next pass waits for the guest's turn to end, and then writes its reply
    /// without asking again.
    func testAnAnswerCancelledMidTurnConcludesNothingAndTheNextPassWaitsForTheTurn() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hangUnwritten)
        let asking = Task { try await runner.run("delete my old drafts", model: .sonnet) }
        try await eventually("the guest to take the input") { guest.inputs.count == 1 }
        asking.cancel()
        if case .success = await asking.result { XCTFail("a cancelled answer was answered") }
        let kept = await bridge.current.pending
        XCTAssertEqual(kept?.state, .sent, "a turn still with the guest was concluded")

        let pass = Task { try await runner.answerPending(model: .sonnet) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guest.inputs.count, 1, "the input was sent again while the guest still had it")
        guest.finishHanging(with: "Deleted three.")
        _ = try await pass.value
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["delete my old drafts", "Deleted three."])
        XCTAssertEqual(guest.inputs.count, 1)
        let pending = await bridge.current.pending
        XCTAssertNil(pending)
    }

    /// The process a turn went to exited, and its end was not confirmed: what it wrote may still
    /// be being written, so a transcript without the input says nothing yet. The record stays and
    /// nothing is sent until an end is confirmed; then the turn, never received, goes.
    func testAnEndNotConfirmedConcludesNothingUntilOneIs() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .notReceived("exited"), .reply("Here."))
        guest.confirmEnds(false)
        let first = try? await runner.run("where?", model: .sonnet)
        XCTAssertNil(first)
        let kept = await bridge.current.pending
        XCTAssertEqual(kept?.state, .sent, "a record was concluded from a process not confirmed gone")
        do {
            _ = try await runner.answerPending(model: .sonnet)
            XCTFail("a turn was answered while its process was not confirmed gone")
        } catch TurnRunnerError.answerFailed(_, let error as GuestBridgeError) {
            XCTAssertEqual(error, .failed(GuestBridge.unknown))
        }
        XCTAssertEqual(guest.inputs, ["where?"])

        guest.confirmEnds(true)
        let reply = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(reply?.text, "Here.")
        XCTAssertEqual(guest.inputs, ["where?", "where?"])
    }

    /// Another device answered a turn this phone sent while what became of it here is not known
    /// (the transcripts unlisted). The reply found under its nonce settles the request, and counts
    /// nothing seen the guest may never have been told: the next input tells it both.
    func testAReplyFoundForAnInputNotKnownReceivedCountsNothingSeen() async throws {
        let db = InMemoryRecordDatabase()
        let (first, _, firstGuest) = try await launch(db, .reply("Noted."), .hangUnwritten)
        _ = try await first.run("hello", model: .sonnet)
        let killed = Task { try await first.run("call Helen", model: .sonnet, nonce: "said-once") }
        try await eventually("the input to go") { firstGuest.inputs.count == 2 }
        _ = killed
        let logged = try await log(db)
        let call = try XCTUnwrap(logged.first { $0.text == "call Helen" })
        _ = try await TurnLog(database: db).writer(for: DeviceID("hub"))
            .append(.assistant, "Calling.", parents: [call.ref], nonce: TurnRunner.replyNonce(for: [call.ref]))

        let folder = home.appendingPathComponent(".claude/projects/-home-topo")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try XCTSkipIf((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil,
                      "missing coverage: this host lists a folder with no permissions")
        let (second, bridge, guest) = try await launch(db, .reply("You asked me to call Helen."))
        let retried = try await second.run("call Helen", model: .sonnet, nonce: "said-once")
        XCTAssertEqual(retried.assistant.text, "Calling.")
        XCTAssertTrue(guest.inputs.isEmpty)
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertFalse(ledger.seen.contains(call.ref), "a turn the guest may never have had was counted seen")
        XCTAssertFalse(ledger.seen.contains(retried.assistant.ref), "another device's reply was counted the guest's")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        _ = try await second.run("what did I ask?", model: .sonnet)
        let input = try XCTUnwrap(guest.inputs.last)
        XCTAssertTrue(input.contains("Them: call Helen"), input)
        XCTAssertTrue(input.contains("You, answering on another device: Calling."), input)
        XCTAssertTrue(input.hasSuffix("what did I ask?"), input)
    }

    /// The process ended after writing its reply and before its result line: the transcript has
    /// the answer, so it is written, not asked for again.
    func testAReplyTheProcessWroteBeforeItExitedIsWritten() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .answeredThenExited("Tuesday."))
        let result = try await runner.run("when is it?", model: .sonnet)
        XCTAssertEqual(result.assistant.text, "Tuesday.")
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// A failure before the guest received the input is retried by the next pass, as any failed
    /// reply is, and the bookkeeping holds nothing for it.
    func testAFailureBeforeReceiptIsRetriedByTheNextPass() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .notReceived("exited"), .reply("Here."))
        let first = try? await runner.run("where?", model: .sonnet)
        XCTAssertNil(first)
        let pending = await bridge.current.pending
        XCTAssertNil(pending)
        let reply = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(reply?.text, "Here.")
        XCTAssertEqual(guest.inputs, ["where?", "where?"])
    }

    // MARK: - The guest misses a turn

    /// A limb's turn between two of the phone's reaches the guest before the next.
    func testALimbsTurnBetweenTwoPhoneTurnsReachesTheGuestAsContext() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("Noted."), .reply("Both."))
        _ = try await runner.run("remember the bins", model: .sonnet)
        try await write(db, .person, "and the recycling", device: "watch-1")
        _ = try await runner.run("what did I say?", model: .sonnet)
        XCTAssertEqual(guest.inputs.first, "remember the bins")
        let second = try XCTUnwrap(guest.inputs.last)
        XCTAssertTrue(second.contains("Them: and the recycling"), second)
        XCTAssertTrue(second.hasSuffix("what did I say?"), second)
        XCTAssertFalse(second.contains("remember the bins"), "the guest was told what it had seen")
    }

    /// A reply another primary wrote reaches the guest too.
    func testAnotherPrimarysReplyReachesTheGuestAsContext() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("One."), .reply("Three."))
        _ = try await runner.run("one", model: .sonnet)
        try await write(db, .person, "two", device: "watch-1")
        try await write(db, .assistant, "Two, from the hub.", device: "hub")
        _ = try await runner.run("three", model: .sonnet)
        let input = try XCTUnwrap(guest.inputs.last)
        XCTAssertTrue(input.contains("Them: two"), input)
        XCTAssertTrue(input.contains("You, answering on another device: Two, from the hub."), input)
    }

    /// A branch that arrives late, with a timestamp earlier than anything the guest has seen, is
    /// still delivered: what was seen is a set of turns, not a point in time.
    func testALateBranchWithAnEarlierTimestampIsStillDelivered() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("A."), .reply("B."))
        let first = try await runner.run("first", model: .sonnet)
        let late = TurnLog(database: db)
        _ = try await late.writer(for: DeviceID("pad")).append(.person, "said offline, long ago",
                                                               parents: [first.person.ref], at: .distantPast)
        _ = try await runner.run("second", model: .sonnet)
        let input = try XCTUnwrap(guest.inputs.last)
        XCTAssertTrue(input.contains("said offline, long ago"), input)
        XCTAssertFalse(input.contains("Them: first"), input)
    }

    /// Nothing is counted seen until the reply to it is in the log.
    func testTheBookkeepingAdvancesOnlyOnAWrittenReply() async throws {
        let db = RefusingReplies()
        let (runner, bridge, _) = try await launch(db, .reply("Refused."))
        await db.refuse(true)
        let refused = try? await runner.run("hello", model: .sonnet)
        XCTAssertNil(refused)
        let logged4 = try await log(db)
        let person = try XCTUnwrap(logged4.first)
        let ledger = await bridge.current
        XCTAssertFalse(ledger.seen.contains(person.ref), "seen before its reply was written")
        XCTAssertNotNil(ledger.pending)
    }

    /// A session that has seen nothing — a fresh one after a resume failed — is given the last
    /// turns of the log, and told that is what they are.
    func testAFreshSessionIsGivenTheLogSoFar() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .reply("Noted."), .reply("Marmalade."))
        _ = try await runner.run("the word is marmalade", model: .sonnet)
        guest.startFresh()
        _ = try await runner.run("what was the word?", model: .sonnet)
        let input = try XCTUnwrap(guest.inputs.last)
        XCTAssertTrue(input.hasPrefix("[The conversation so far, from the log on their devices — the last 2 turns"), input)
        XCTAssertTrue(input.contains("Them: the word is marmalade"), input)
        XCTAssertTrue(input.contains("You, answering on another device: Noted."), input)
    }

    /// At most `contextLimit` unseen turns go in one input, cut at the bridge: 60 turns the guest
    /// has not seen, and the input carries the newest 40.
    func testAFreshSessionIsGivenAtMostTheLimitOfUnseenTurns() async throws {
        let db = InMemoryRecordDatabase()
        for n in 1...60 {
            try await write(db, n.isMultiple(of: 2) ? .assistant : .person, "t\(n)", device: "pad")
        }
        let (runner, _, guest) = try await launch(db, .reply("Caught up."))
        _ = try await runner.run("now", model: .sonnet)
        let input = try XCTUnwrap(guest.inputs.first)
        let lines = input.components(separatedBy: "\n\n")
        let turns = lines.filter { $0.hasPrefix("Them: ") || $0.hasPrefix("You, answering on another device: ") }
        XCTAssertEqual(turns.count, GuestBridge.contextLimit)
        XCTAssertEqual(GuestBridge.contextLimit, 40)
        XCTAssertTrue(input.contains("the last 40 turns"), input)
        XCTAssertEqual(turns.first, "Them: t21")
        XCTAssertEqual(turns.last, "You, answering on another device: t60")
        XCTAssertFalse(lines.contains("You, answering on another device: t20"))
        XCTAssertEqual(lines.last, "now")
    }

    /// A session that has seen the log is told every turn it has not seen, however many: 41 turns
    /// from another device between two of the phone's all reach the guest, oldest first, and the
    /// next input carries none of them again.
    func testAnExistingSessionIsToldEveryTurnItHasNotSeenBeyondTheLimit() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Noted."), .reply("Caught up."), .reply("Fine."))
        _ = try await runner.run("first", model: .sonnet)
        let missed = GuestBridge.contextLimit + 1
        for n in 1...missed {
            try await write(db, n.isMultiple(of: 2) ? .assistant : .person, "m\(n)", device: "pad")
        }
        _ = try await runner.run("now", model: .sonnet)
        XCTAssertEqual(guest.inputs.count, 2)
        let input = guest.inputs[1]
        XCTAssertTrue(input.hasPrefix("[Meanwhile"), input)
        let lines = input.components(separatedBy: "\n\n")
        let told = lines.filter { $0.hasPrefix("Them: ") || $0.hasPrefix("You, answering on another device: ") }
        XCTAssertEqual(told.count, missed, "an unseen turn was left out of the input")
        XCTAssertEqual(told.first, "Them: m1")
        XCTAssertEqual(told.last, "Them: m\(missed)")
        XCTAssertFalse(input.contains("Them: first"), "the guest was told what it had seen")

        _ = try await runner.run("again", model: .sonnet)
        XCTAssertEqual(guest.inputs.last, "again", "the next input told the guest something again")
        let ledger = await bridge.current
        let turns = try await log(db)
        XCTAssertTrue(turns.allSatisfy { ledger.seen.contains($0.ref) })
    }

    // MARK: - The model

    func testTheModelSettingReachesTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("ok"))
        _ = try await runner.run("hi", model: .opus)
        await bridge.use(model: .fable)
        XCTAssertEqual(guest.models, [ClaudeModel.effective(.opus).rawValue, ClaudeModel.effective(.fable).rawValue])
    }

    // MARK: - No fallback

    /// The app composes the guest and nothing else.
    func testTheAppComposesTheGuestAsItsOnlyBrain() {
        let harness = Harness.standard(database: InMemoryRecordDatabase())
        XCTAssertNotNil(harness.guest, "the brain is the guest")
    }

    /// A guest that is not ready leaves the person's turn in the log unanswered, with the reason
    /// shown; the answering pass answers it once the guest is ready.
    func testAGuestNotReadyLeavesTheTurnUnansweredWithTheReason() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home)
        guest.refuse("rootfs downloading 1.2 MB of 4.1 MB; claude code waiting for a network")
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })

        await harness.send("hello")
        let logged5 = try await log(db)
        XCTAssertEqual(logged5.map(\.text), ["hello"])
        let error = try XCTUnwrap(harness.error)
        XCTAssertTrue(error.contains("rootfs downloading 1.2 MB of 4.1 MB"), error)
        XCTAssertTrue(guest.inputs.isEmpty)
        await harness.answerPending()
        let logged6 = try await log(db)
        XCTAssertEqual(logged6.map(\.text), ["hello"])

        guest.refuse(nil)
        guest.then(.reply("Hello."))
        await harness.answerPending()
        let logged7 = try await log(db)
        XCTAssertEqual(logged7.map(\.text), ["hello", "Hello."])
        XCTAssertNil(harness.error)
    }

    /// Sign-out forgets the bridge's ledger — the input outstanding and what the guest has seen —
    /// together with the guest's session, so the next login's first turn goes to a fresh session
    /// that is given the log as the conversation so far, and nothing of the last one is reconciled.
    func testSignOutForgetsTheLedgerAndTheGuestSession() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Noted."), .cutOff])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!,
                              brain: GuestBridge(conversation: guest, ledger: ledgerFile), leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        await harness.send("the word is marmalade")
        await harness.send("run the report")
        XCTAssertNotNil(harness.unfinished)
        let before = try GuestLedger.load(ledgerFile)
        XCTAssertNotNil(before.pending, "no input outstanding to forget")
        XCTAssertGreaterThan(before.seen.count, 0)
        let resident = await guest.sessionID()
        XCTAssertEqual(resident, "S1")

        await harness.forget()
        try await eventually("the ledger to go") { !FileManager.default.fileExists(atPath: ledgerFile.path) }
        let forgotten = await guest.sessionID()
        XCTAssertNil(forgotten, "the guest's session outlived the sign-out")
        XCTAssertNil(harness.unfinished)

        // The next launch: the session id the guest kept (none), the ledger on disk (none).
        let relaunched = ScriptedGuest(home: home, script: [.reply("Hello.")], session: forgotten)
        let bridge = GuestBridge(conversation: relaunched, ledger: ledgerFile)
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertNil(ledger.session)
        XCTAssertEqual(ledger.seen.count, 0)
        let unresolved = await bridge.unresolved()
        XCTAssertTrue(unresolved.isEmpty)
        let owed = await bridge.owed()
        XCTAssertNil(owed)
        let log = TurnLog(database: db)
        let lease = steadyLease(db, phone)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: lease, brain: bridge)
        _ = try await runner.run("hello", model: .sonnet)
        let input = try XCTUnwrap(relaunched.inputs.first)
        XCTAssertTrue(input.hasPrefix("[The conversation so far"), input)
        XCTAssertTrue(input.contains("Them: run the report"), input)
    }

    /// Topo on the glass follows the chat's guest through the real wiring — the bridge's
    /// activity, the relay, `onGuest` as `Mascot.follow(_:)` installs it — in order: the turn
    /// begins, each update moves him, and the turn going leaves him idle.
    func testTheMascotFollowsTheGuestsTurnInOrder() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi.", context: 1234), .cutOff])
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, relay: relay,
                              leaseSleep: parked, pause: { _ in throw CancellationError() })
        let mascot = Mascot(model: "claude-sonnet-5")
        mascot.follow(harness)
        let installed = try XCTUnwrap(harness.onGuest, "following the harness installed nothing")
        var seen: [String] = []
        harness.onGuest = { activity in
            installed(activity)
            let state = mascot.state
            seen.append("\(Self.label(activity)) -> \(state.activity.rawValue) \(state.tokens)")
        }

        await harness.send("hello")
        XCTAssertEqual(seen, [
            "began 7 for phone/1 -> thinking 0",
            "started -> thinking 0",
            "text -> thinking 0",
            "usage -> thinking 1234",
            "ended answered -> idle 1234",
            "gone for phone/1 -> idle 1234",
        ])
        XCTAssertEqual(mascot.state.model, "claude-haiku-4-5-20251001")

        seen = []
        await harness.send("run the report")
        XCTAssertEqual(seen, [
            "began 7 for phone/3 -> thinking 1234",
            "started -> thinking 1234",
            "tool Bash -> building 1234",
            "ended abandoned -> idle 1234",
            "gone for phone/3 -> idle 1234",
        ])
    }

    /// Words given ahead of their save, as `DebugRun.send` gives them (`willSend`, then `retry`):
    /// the guest's turn on them begins and goes before any ref names their turn, so its lines
    /// name the turn by the nonce the words were sent under.
    func testTheMascotsLinesNameWordsGivenAheadByTheirNonce() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("Shared.")])
        let (harness, _) = harness(db, guest)
        await harness.send("hello")
        await harness.refresh()
        var seen: [String] = []
        harness.onGuest = { activity in
            switch activity {
            case .began, .gone: seen.append(Self.label(activity))
            case .update: break
            }
        }
        await db.stall(true)
        let nonce = harness.willSend("share this link")
        let sending = Task { await harness.retry() }
        try await eventually("the guest's reply, with iCloud still out") { harness.replies[nonce] == "Shared." }
        XCTAssertEqual(seen, ["began 7 for heard:\(nonce)", "gone for heard:\(nonce)"])
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.map(\.text), ["hello", "Hi.", "share this link", "Shared."])
    }

    private static func label(_ activity: GuestActivity) -> String {
        switch activity {
        case .began(let pid, let answering, let heard):
            "began \(pid.map(String.init) ?? "none") for \(DebugRun.refs(answering, heard: heard))"
        case .gone(let answering, let heard): "gone for \(DebugRun.refs(answering, heard: heard))"
        case .update(.event(.started)): "started"
        case .update(.event(.text)): "text"
        case .update(.event(.usage)): "usage"
        case .update(.event(.toolUse(let name, _, _))): "tool \(name)"
        case .update(.event(let other)): "\(other)"
        case .update(.ended(.answered)): "ended answered"
        case .update(.ended(.abandoned)): "ended abandoned"
        case .update(.ended(.failed)): "ended failed"
        }
    }

    /// Sign-out while an answer waits for the guest to be ready: when the wait ends, the answer
    /// belongs to a login that has gone, so it records nothing and sends nothing.
    func testSignOutWhileAnAnswerWaitsForTheGuestRecordsAndSendsNothing() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Noted."), .reply("Too late.")])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        await harness.send("the word is marmalade")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ledgerFile.path), "no ledger to forget")

        guest.holdReady()
        // Asked through the runner directly, as the answering pass asks, so no cancellation of
        // the chat's own task is what stops it: only the sign-out.
        let log = TurnLog(database: db)
        try await log.writer(for: DeviceID("watch-1")).append(.person, "and now?", continuing: try await log.read())
        let lease = steadyLease(db, phone)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: lease, brain: bridge)
        let waiting = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the answer to wait at ready") { guest.readyHeld }

        await harness.forget()
        try await eventually("the ledger to go") { !FileManager.default.fileExists(atPath: ledgerFile.path) }
        guest.releaseReady()
        let result = await waiting.result
        if case .success = result { XCTFail("an answer begun before the sign-out finished after it") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a record was written after the sign-out")
        XCTAssertEqual(guest.inputs, ["the word is marmalade"], "an input was sent after the sign-out")
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
    }

    /// Sign-out while an answering pass is mid-turn: the guest has the input and holds its result
    /// until after the sign-out. Asked through the runner directly, so nothing cancels the pass —
    /// only the login it began under going. The guest's answer comes back to a bridge whose login
    /// has gone: no reply is handed to the runner, nothing is appended, and no ledger is written.
    func testSignOutWhileAPassIsMidTurnAppendsNothingAndWritesNoLedger() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Noted."), .hang])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        await harness.send("the word is marmalade")

        let log = TurnLog(database: db)
        try await log.writer(for: DeviceID("watch-1")).append(.person, "and now?", continuing: try await log.read())
        let lease = steadyLease(db, phone)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: lease, brain: bridge)
        let answering = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the guest to take the watch's turn") { guest.inputs.count == 2 }

        await harness.forget()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "the sign-out left the ledger")
        guest.finishHanging(with: "Too late.")
        let result = await answering.result
        if case .success(let reply) = result { XCTFail("a pass begun before the sign-out wrote \(reply?.text ?? "nil") after it") }

        let turns = try await self.log(db)
        XCTAssertEqual(turns.map(\.text), ["the word is marmalade", "Noted.", "and now?"], "a reply was appended after the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertEqual(ledger.seen.count, 0)
    }

    /// The same through the harness's own pass, as the answering loop runs it: the sign-out
    /// cancels the pass in flight, the guest's late answer reaches nobody, and nothing is appended
    /// or recorded.
    func testSignOutCancelsTheHarnessPassInFlightAndNothingLands() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Noted."), .hang])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        await harness.send("the word is marmalade")
        try await write(db, .person, "and now?", device: "watch-1")

        let pass = Task { await harness.answerPending() }
        try await eventually("the guest to take the watch's turn") { guest.inputs.count == 2 }
        await harness.forget()
        guest.finishHanging(with: "Too late.")
        await pass.value

        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["the word is marmalade", "Noted.", "and now?"], "a reply was appended after the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
        XCTAssertTrue(harness.turns.isEmpty, "the pass drew on a screen the sign-out cleared")
        XCTAssertNil(harness.error)
    }

    /// The far end of a takeover signs this device out: what was waiting goes into the log as a
    /// limb's, and the brain forgets the conversation as a sign-out does — a viewer holds no login,
    /// so it keeps no ledger and no session of the guest's.
    func testADemotionForgetsTheLedgerAndTheGuestSession() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Noted.")])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!,
                              brain: GuestBridge(conversation: guest, ledger: ledgerFile), leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        await harness.send("the word is marmalade")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ledgerFile.path), "no ledger to forget")
        harness.willSend("and then")

        await harness.becomeClient()
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["the word is marmalade", "Noted.", "and then"], "what was waiting was lost")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a viewer kept the ledger")
        let session = await guest.sessionID()
        XCTAssertNil(session, "a viewer kept the guest's session")
        XCTAssertEqual(guest.inputs, ["the word is marmalade"])
    }

    /// A takeover while the guest is part-way through a reply: the row that drew what it had
    /// written goes with the turn, since nothing the guest says of its ending is followed after.
    func testADemotionWhileAReplyIsBeingWrittenDropsItsRow() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.hangWriting("Marmalade is")])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!,
                              brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        let sending = Task { await harness.send("the word is marmalade") }
        for _ in 0..<500 where harness.writing != "Marmalade is" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(harness.writing, "Marmalade is", "the reply was never drawn as written")

        await harness.becomeClient()
        XCTAssertNil(harness.writing, "a viewer kept the row of a reply nobody is writing")
        guest.finishHanging(with: "Marmalade is a preserve.")
        await sending.value
        XCTAssertNil(harness.writing)
    }

    // MARK: - The words before a tool call

    /// A turn the guest answers by saying something, running a tool, running another with
    /// nothing said, and saying more: what it said before, and what after.
    private static let told: [ScriptedGuest.Message] = [
        .words("Let me look. ", tool: true), .toolOnly, .words("It is on the shelf."),
    ]
    private static let toldReply = "Let me look. \n\nIt is on the shelf."

    /// The words said before a tool call land in the log with the words said after it, in
    /// order, one blank line between: the reply is every message's words, not the result line's,
    /// which carries the last message's alone. A message that said nothing adds no break.
    func testTheWordsBeforeAToolCallLandWithTheWordsAfterIt() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .said(Self.told))
        let result = try await runner.run("where is it?", model: .sonnet)
        XCTAssertEqual(result.assistant.text, Self.toldReply)
        XCTAssertEqual(guest.inputs.count, 1)
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["where is it?", Self.toldReply])
        XCTAssertEqual(turns.last?.nonce, TurnRunner.replyNonce(for: [turns[0].ref]), "one reply, under the turn's own nonce")
    }

    /// The same of words given to the guest ahead of their turn: the reply held while iCloud is
    /// away, and written when it is back, is every message's words.
    func testTheWordsBeforeAToolCallAreInAReplyMadeInAnOutage() async throws {
        let db = Outage()
        let (runner, bridge, guest) = try await launch(db, .said(Self.told))
        await db.away(true)
        do {
            _ = try await runner.run("where is it?", model: .sonnet, nonce: "n1", known: [])
            XCTFail("a turn was saved with iCloud away")
        } catch TurnRunnerError.unsaved {}
        try await eventually("the answer") { await bridge.unsaved() == ["n1": Self.toldReply] }
        await db.away(false)
        let result = try await runner.run("where is it?", model: .sonnet, nonce: "n1", known: [])
        XCTAssertEqual(result.assistant.text, Self.toldReply)
        XCTAssertEqual(guest.inputs.count, 1)
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["where is it?", Self.toldReply])
    }

    /// Two text blocks of one message run on from one another, and only a new message is a new
    /// paragraph: the same on the live path and from the transcript.
    func testTwoTextBlocksOfOneMessageRunOn() async throws {
        let said: [ScriptedGuest.Message] = [.init(texts: ["One, ", "two. "], tool: true), .init(texts: ["Three."])]
        let live = try await launch(InMemoryRecordDatabase(), .said(said)).0.run("count", model: .sonnet)
        XCTAssertEqual(live.assistant.text, "One, two. \n\nThree.")
        try? FileManager.default.removeItem(at: directory)
        let recovered = try await launch(InMemoryRecordDatabase(), .said(said, ending: .exit)).0.run("count", model: .sonnet)
        XCTAssertEqual(recovered.assistant.text, live.assistant.text)
    }

    /// A turn whose stream carried no text event still writes its result's text.
    func testATurnWithNoTextEventWritesItsResult() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, _, _) = try await launch(db, .resultOnly("Done."))
        let result = try await runner.run("do it", model: .sonnet)
        XCTAssertEqual(result.assistant.text, "Done.")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["do it", "Done."])
    }

    /// The process ended after writing both messages and before its result line: the reply read
    /// back from the transcript is the bytes the live path writes for the same turn.
    func testAReplyReadFromTheTranscriptIsTheBytesTheLivePathWrites() async throws {
        let live = try await launch(InMemoryRecordDatabase(), .said(Self.told)).0.run("where is it?", model: .sonnet)
        try? FileManager.default.removeItem(at: directory)
        let db = InMemoryRecordDatabase()
        let (runner, _, guest) = try await launch(db, .said(Self.told, ending: .exit))
        let recovered = try await runner.run("where is it?", model: .sonnet)
        XCTAssertEqual(recovered.assistant.text, live.assistant.text)
        XCTAssertEqual(recovered.assistant.text, Self.toldReply)
        XCTAssertEqual(guest.inputs.count, 1, "the guest was asked again")
    }

    /// The guest answered in two messages round a tool call and the reply never reached the log;
    /// the app is killed. The next launch reads the reply from the guest's transcript and writes
    /// it once, under the turn's own nonce, as the bytes the first launch held — both messages'
    /// words — without asking again.
    func testACrashBeforeTheAppendRecoversBothMessagesUnderTheOriginalNonce() async throws {
        let db = RefusingReplies()
        let (first, _, _) = try await launch(db, .said(Self.told))
        await db.refuse(true)
        do {
            _ = try await first.run("where is it?", model: .sonnet, nonce: "asked-once")
            XCTFail("the reply was written")
        } catch TurnRunnerError.replyFailed {}
        await db.refuse(false)

        let (second, _, guest) = try await launch(db)
        let result = try await second.run("where is it?", model: .sonnet, nonce: "asked-once")
        XCTAssertEqual(result.assistant.text, Self.toldReply)
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was asked again")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["where is it?", Self.toldReply])
        XCTAssertEqual(turns.last?.nonce, TurnRunner.replyNonce(for: [turns[0].ref]))
    }

    private func harness(_ db: any RecordDatabase, _ guest: ScriptedGuest) -> Harness {
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        return Harness(database: db, device: phone, ensureZone: {},
                       defaults: UserDefaults(suiteName: name)!,
                       brain: bridge, relay: relay, leaseSleep: parked,
                       pause: { _ in throw CancellationError() })
    }

    /// The row drawn while the guest writes keeps what it said before a tool call, and what it
    /// shows when the stream ends is the reply that lands, byte for byte: the two are built by
    /// one function (`ReplyWords`) from the deltas and from the whole blocks. A message begun
    /// that says nothing — the second tool call — changes nothing the row shows.
    func testTheRowKeepsTheWordsBeforeAToolCallAndTheReplyLandsAsTheRowShowedIt() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.said(Self.told, ending: .held)])
        let harness = harness(db, guest)
        let sending = Task { await harness.send("where is it?") }
        var shown: [String] = []
        for _ in 0..<1000 where harness.writing != Self.toldReply {
            if let writing = harness.writing, shown.last != writing { shown.append(writing) }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(harness.writing, Self.toldReply, "the row did not come to both messages' words: \(shown)")
        for (earlier, later) in zip(shown, shown.dropFirst()) {
            XCTAssertTrue(later.hasPrefix(earlier), "the row went from \(earlier.debugDescription) to \(later.debugDescription)")
        }
        let row = harness.writing
        guest.finishHanging(with: "unused")
        await sending.value
        XCTAssertNil(harness.writing)
        XCTAssertEqual(harness.turns.last?.role, .assistant)
        XCTAssertEqual(harness.turns.last?.text, row, "the reply landed as something other than the row showed")
        let logged = try await log(db)
        XCTAssertEqual(logged.map(\.text), ["where is it?", Self.toldReply])
    }

    /// A spoken turn the guest answers in messages round tool calls: whoever reads it aloud is
    /// handed one string that only grows, each beginning with the last, a line break after a
    /// message's words at its tool call, the paragraph break arriving with the first words of the
    /// message after it and none for a message that says nothing. Then nil, once the reply has
    /// landed.
    func testTheReaderIsHandedOneGrowingReplyAcrossMessages() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.said(Self.told, ending: .held)])
        let harness = harness(db, guest)
        var heard: [String?] = []
        let nonce = harness.willSend("where is it?")
        harness.markSpoken(nonce)
        harness.onWriting = { text, answering in
            XCTAssertEqual(answering, nonce)
            heard.append(text)
        }
        let sending = Task { await harness.retry() }
        for _ in 0..<500 where heard.last != .some(Self.toldReply) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard, ["Let me", "Let me look. ", "Let me look. \n", "Let me look. \n\nIt is on ", Self.toldReply])
        for (earlier, later) in zip(heard, heard.dropFirst()) {
            XCTAssertTrue(later?.hasPrefix(earlier ?? "") == true, "\(String(describing: later)) does not extend \(String(describing: earlier))")
        }
        guest.finishHanging(with: "unused")
        await sending.value
        XCTAssertEqual(heard.last, .some(nil), "the reader was not told the reply had landed")
        XCTAssertEqual(harness.turns.last?.text, Self.toldReply)
    }

    /// A message of one sentence and a tool call: the reader is handed that sentence settled
    /// (`Speaker.settled`) at the call, so it is read while the tool runs rather than once the
    /// next message begins or the reply lands. Its two text blocks run on, as the reply does:
    /// nothing is settled between them.
    func testAMessagesLastSentenceIsSettledForTheReaderAtItsToolCall() async throws {
        let db = InMemoryRecordDatabase()
        let said: [ScriptedGuest.Message] = [.init(texts: ["One ", "moment."], tool: true)]
        let guest = ScriptedGuest(home: home, script: [.said(said, ending: .held)])
        let harness = harness(db, guest)
        var heard: [String] = []
        let nonce = harness.willSend("where is it?")
        harness.markSpoken(nonce)
        harness.onWriting = { text, _ in if let text { heard.append(text) } }
        let sending = Task { await harness.retry() }
        for _ in 0..<500 where heard.last.map(Speaker.settled) != "One moment.\n" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard.last.map(Speaker.settled), "One moment.\n", "the sentence before the tool was left unsettled: \(heard)")
        for (earlier, later) in zip(heard, heard.dropFirst()) {
            XCTAssertTrue(later.hasPrefix(earlier), "\(later.debugDescription) does not extend \(earlier.debugDescription)")
        }
        XCTAssertNil(harness.turns.last { $0.role == .assistant }, "settled only once the reply landed")
        guest.finishHanging(with: "One moment.")
        await sending.value
    }

    /// A message that is only whitespace, or opens with it, takes nothing back from the reader:
    /// what it is handed still only grows, and the reply lands as the last of it.
    func testAMessageOfWhitespaceTakesNothingBackFromTheReader() async throws {
        let db = InMemoryRecordDatabase()
        let said: [ScriptedGuest.Message] = [.words("Let me look. It is here. ", tool: true), .init(texts: ["\n\n"], tool: true),
                                             .init(texts: ["\n\n", "Found it."])]
        let guest = ScriptedGuest(home: home, script: [.said(said, ending: .held)])
        let harness = harness(db, guest)
        var heard: [String] = []
        let nonce = harness.willSend("where is it?")
        harness.markSpoken(nonce)
        harness.onWriting = { text, _ in if let text { heard.append(text) } }
        let sending = Task { await harness.retry() }
        let whole = "Let me look. It is here. \n\n\n\nFound it."
        for _ in 0..<500 where heard.last != whole { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard.last, whole)
        for (earlier, later) in zip(heard, heard.dropFirst()) {
            XCTAssertTrue(later.hasPrefix(earlier), "\(later.debugDescription) does not extend \(earlier.debugDescription)")
        }
        XCTAssertEqual(harness.writing, whole)
        guest.finishHanging(with: "unused")
        await sending.value
        XCTAssertEqual(harness.turns.last?.text, whole)
    }

    /// Sign-out while a send has not yet written the person's turn — iCloud still being reached:
    /// the outbox went with the login, and so do the words. Nothing reaches the log, and the guest
    /// is asked nothing.
    func testSignOutBeforeTheTurnIsInTheLogWritesNothing() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Too late.")])
        let zone = Gate()
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let harness = Harness(database: db, device: phone,
                              ensureZone: { await zone.pass() }, defaults: UserDefaults(suiteName: name)!,
                              brain: GuestBridge(conversation: guest, ledger: ledgerFile), leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        let sending = Task { await harness.send("hello") }
        try await eventually("the send to reach iCloud") { await zone.waiting }

        await harness.forget()
        await zone.open()
        await sending.value
        let turns = try await log(db)
        XCTAssertTrue(turns.isEmpty, "words from before the sign-out were written after it: \(turns.map(\.text))")
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was asked after the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
    }

    /// The person's control for a cut-off turn: shown, and asking again sends it once.
    func testAnUnfinishedTurnIsShownAndAskedAgainOnlyWhenThePersonAsks() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.cutOff])
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })

        await harness.send("run the report")
        XCTAssertEqual(harness.unfinished?.text, "run the report")
        XCTAssertEqual(harness.error, GuestBridgeError.unresolved.description)
        await harness.answerPending()
        XCTAssertEqual(guest.inputs.count, 1, "the loop asked again by itself")

        guest.then(.reply("Report sent."))
        await harness.askAgain()
        XCTAssertEqual(guest.inputs, ["run the report", "run the report"])
        let logged8 = try await log(db)
        XCTAssertEqual(logged8.map(\.text), ["run the report", "Report sent."])
        XCTAssertNil(harness.unfinished)
    }

    /// A spoken turn cut off is shown by its words, without the mark (`unfinishedWords`, which the
    /// chat's button and the diagnostics row read), and asking again gives the guest the line again.
    func testAnUnfinishedSpokenTurnIsShownByItsWordsAndAskedAgainWithTheLine() async throws {
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.cutOff])
        let harness = harness(db, guest)
        harness.markSpoken(harness.willSend("run the report"))
        await harness.retry()
        XCTAssertEqual(harness.unfinished?.text, SpokenMark.marked("run the report"))
        XCTAssertEqual(harness.unfinishedWords, "run the report")
        let row = await harness.diagnostics().rows.first { $0.0 == "Unfinished turn" }?.1
        XCTAssertEqual(row.map { $0.hasSuffix(": run the report") }, true, "the diagnostics row: \(row ?? "none")")

        guest.then(.reply("Report sent."))
        await harness.askAgain()
        XCTAssertEqual(guest.inputs, Array(repeating: "run the report\n\n" + SpokenTurn.line, count: 2))
        XCTAssertNil(harness.unfinishedWords)
    }
}

/// The guest's start: a failure is not kept, so the start that follows it tries again.
// MARK: - Words given to the guest ahead of their turn (#278)

extension GuestBridgeTests {
    /// One launch of the app over `defaults`, which a relaunch shares with the launch before it.
    private func harness(_ db: any RecordDatabase, _ guest: ScriptedGuest, defaults: UserDefaults? = nil,
                         patience: Duration = .seconds(3600)) -> (Harness, GuestBridge) {
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: {},
                              defaults: defaults ?? makeDefaults(),
                              brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() }, patience: patience)
        return (harness, bridge)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    /// A phone that has taken a turn as the one answering, and been closed: what its next launch
    /// finds on disk. Returns the defaults that launch shares.
    private func aPhoneThatAnswered(_ db: Outage) async throws -> UserDefaults {
        let defaults = makeDefaults()
        let (harness, _) = harness(db, ScriptedGuest(home: home, script: [.reply("Hi.")]), defaults: defaults)
        await harness.send("hello")
        XCTAssertEqual(harness.turns.map(\.text), ["hello", "Hi."])
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        return defaults
    }

    // MARK: A turn ready the moment the app is launched

    /// A cold launch with a turn already on the line, on a phone that was the one answering, and
    /// iCloud slow to answer anything but the lease: the look at the lease names nobody else
    /// answering, so the guest has the words while nothing has been saved or even read, and the
    /// turn lands when iCloud answers, asked once.
    func testAColdLaunchWithATurnReadyGivesItToTheGuestBeforeICloudAnswers() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let guest = ScriptedGuest(home: home, script: [.reply("Shared.")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        await db.stall(true, sparingTheLease: true)
        let nonce = harness.willSend("share this link")
        let sending = Task { await harness.retry() }
        try await eventually("the guest's reply, with iCloud still out") { harness.replies[nonce] == "Shared." }
        XCTAssertEqual(guest.inputs, ["share this link"])
        XCTAssertFalse(harness.hasRead)
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["share this link", "Shared."])
        XCTAssertEqual(guest.inputs.count, 1)
        XCTAssertTrue(harness.replies.isEmpty)
    }

    /// The same launch with iCloud slow to answer anything, the lease included: what the launch
    /// kept from before is not acted on unseen, so the guest has nothing while iCloud has its
    /// patience and the words once it has run out.
    func testAColdLaunchThatWasTheOneAnsweringGivesTheGuestTheWordsOnceTheLookHasHadItsPatience() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let guest = ScriptedGuest(home: home, script: [.reply("Shared.")])
        let (harness, _) = harness(db, guest, defaults: defaults, patience: .milliseconds(300))
        await db.stall(true)
        let nonce = harness.willSend("share this link")
        let sending = Task { await harness.retry() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was given the words before the lease was looked at")
        try await eventually("the guest's reply, once the patience ran out") { harness.replies[nonce] == "Shared." }
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["share this link", "Shared."])
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// A phone that was the one answering, killed, and launched again while a hub holds a fresh
    /// lease it took meanwhile: the launch still says `.mine`, the look finds the hub, and the
    /// words go into the log for the hub with this phone's guest never asked.
    func testAColdLaunchThatKeptMineAndFindsAHubSendsTheTurnToTheHub() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        XCTAssertEqual(defaults.string(forKey: "topo.harness.standing"), "mine")
        let hub = PrimaryLease(database: db, device: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil, answers: true,
                               probe: NoSocketProbe(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let guest = ScriptedGuest(home: home, script: [.reply("never")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        // Read as the chat reads on appearing, so both the launch's look and the runner's would
        // give the guest the words if either let them through.
        await harness.refresh()
        XCTAssertTrue(harness.hasRead)
        await harness.send("share this link")
        XCTAssertTrue(guest.inputs.isEmpty, "a turn the hub answers ran this phone's guest")
        XCTAssertEqual(harness.turns.last?.text, "share this link")
        XCTAssertEqual(harness.turns.last?.ref.device, phone)
        XCTAssertEqual(harness.info, "Saved. Your Mac will answer here.")
        XCTAssertTrue(harness.replies.isEmpty)
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }
    }

    /// The same launch with iCloud failing every call: the guest answers, the notice says iCloud
    /// is behind, and the retry that gets through saves both.
    func testAColdLaunchWithATurnReadyAndICloudAwayIsAnsweredAndSavedLater() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let guest = ScriptedGuest(home: home, script: [.reply("Shared.")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        await db.away(true)
        let nonce = harness.willSend("share this link")
        await harness.retry()
        try await eventually("the guest's reply") { harness.replies[nonce] == "Shared." }
        XCTAssertEqual(harness.failure?.source, .sync)
        XCTAssertEqual(harness.unlanded.map(\.nonce), [nonce])
        await db.away(false)
        await harness.retry()
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["share this link", "Shared."])
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// A launch that does not know it was the one answering gives iCloud the lease's patience
    /// first: the guest has nothing while that runs, and the words once it has run out.
    func testALaunchThatDoesNotKnowWhereItStandsGivesICloudItsPatienceThenTheGuestTheWords() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        defaults.set("elsewhere", forKey: "topo.harness.standing")
        let guest = ScriptedGuest(home: home, script: [.reply("Shared.")])
        let (harness, _) = harness(db, guest, defaults: defaults, patience: .milliseconds(300))
        await db.stall(true)
        let nonce = harness.willSend("share this link")
        let sending = Task { await harness.retry() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was given the words before iCloud had its patience")
        try await eventually("the guest's reply, once the patience ran out") { harness.replies[nonce] == "Shared." }
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["share this link", "Shared."])
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// A launch on a phone that was a limb to a hub, with iCloud answering: the lease says the
    /// hub holds it, so the words go into the log for the hub and this phone's guest is not asked.
    func testALaunchThatFindsTheHubHoldingTheLeaseSendsTheTurnToTheHub() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        defaults.set("elsewhere", forKey: "topo.harness.standing")
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let guest = ScriptedGuest(home: home, script: [.reply("never")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await harness.send("share this link")
        XCTAssertTrue(guest.inputs.isEmpty, "a turn the hub answers ran this phone's guest")
        XCTAssertEqual(harness.turns.last?.text, "share this link")
        XCTAssertTrue(harness.unlanded.isEmpty)
        XCTAssertTrue(harness.replies.isEmpty)
    }

    /// The same phone with the lease's call failing: it cannot be asked who holds it, so the
    /// guest answers; when iCloud is back and the hub still holds the lease, the phone hands
    /// back: the words go to the log for the hub, and what its own guest wrote is not drawn.
    func testAPhoneThatWasALimbAnswersWhileTheLeaseCannotBeAskedAndHandsBackAfter() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        defaults.set("elsewhere", forKey: "topo.harness.standing")
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let guest = ScriptedGuest(home: home, script: [.reply("From the phone.")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await db.away(true)
        let nonce = harness.willSend("share this link")
        await harness.retry()
        try await eventually("the guest's reply") { harness.replies[nonce] == "From the phone." }
        XCTAssertEqual(harness.failure?.source, .sync)

        await db.away(false)
        await harness.retry()
        XCTAssertEqual(harness.turns.last?.text, "share this link", "the words did not reach the log for the hub")
        XCTAssertEqual(harness.turns.last?.role, .person)
        XCTAssertTrue(harness.replies.isEmpty, "this phone's reply is drawn for a turn the hub answers")
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// The phone's guest answered words it then handed to the hub, and its reply stays in the
    /// guest's ledger until this phone's next input, though the log is owed nothing of it. A pass
    /// that fails puts its line up; once iCloud is back and the hub has answered, the pass that
    /// completes takes it down.
    func testAPassesFailureComesDownOverAReplyTheHubAnswersInstead() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        defaults.set("elsewhere", forKey: "topo.harness.standing")
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let guest = ScriptedGuest(home: home, script: [.reply("From the phone.")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await db.away(true)
        let nonce = harness.willSend("share this link")
        await harness.retry()
        try await eventually("the guest's reply") { harness.replies[nonce] == "From the phone." }
        await db.away(false)
        await harness.retry()
        XCTAssertEqual(harness.turns.last?.text, "share this link", "the words did not reach the log for the hub")
        XCTAssertNotNil(harness.unsaved[nonce], "the guest's ledger no longer holds the reply the hub answers instead")

        await db.away(true)
        await harness.answerPending()
        XCTAssertEqual(harness.failure?.source, .pass, "the pass's failure is not the last one up")
        await db.away(false)
        try await write(db, .assistant, "From the hub.", device: "hub")
        await harness.refresh()
        await harness.answerPending()
        XCTAssertTrue(harness.waiting.isEmpty)
        XCTAssertNil(harness.failure, "iCloud is back, nothing is owed, and the red line stands")

        // A relaunch over the same ledger knows nothing of the hand-back, only the log.
        let (relaunched, _) = self.harness(db, ScriptedGuest(home: home, script: []), defaults: defaults)
        await relaunched.refresh()
        XCTAssertNotNil(relaunched.unsaved[nonce], "the relaunch's ledger no longer holds the reply the hub answered instead")
        await db.away(true)
        await relaunched.answerPending()
        XCTAssertEqual(relaunched.failure?.source, .pass, "the relaunch's pass did not fail")
        await db.away(false)
        await relaunched.answerPending()
        XCTAssertNil(relaunched.failure, "after a relaunch the red line stands with nothing owed")
    }

    /// A turn's reply is held for a save iCloud refused; iCloud then goes, and the next turn
    /// stops the line. Back, a pass writes the first turn's reply, and the line stays up: the
    /// second turn's words are still owed, and their last attempt failed.
    func testAPassThatWritesAnOwedReplyLeavesAStoppedLinesFailureUp() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris."), .reply("Berlin.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await db.refuseReplies(true)
        await harness.send("capital of France?")
        XCTAssertTrue(harness.waiting.isEmpty, "the first turn's words did not land")
        await db.refuseReplies(false)
        await db.away(true)
        await harness.send("and Germany?")
        XCTAssertEqual(harness.waiting, ["and Germany?"])
        let stopped = try XCTUnwrap(harness.failure, "the stopped line put nothing up")
        await db.away(false)
        await harness.answerPending()
        XCTAssertEqual(harness.turns.last?.text, "Paris.", "the pass did not write the owed reply")
        XCTAssertEqual(harness.waiting, ["and Germany?"])
        XCTAssertEqual(harness.failure, stopped, "the pass took down the line with a turn's words still owed")
    }

    /// The phone hands a turn to the hub with its guest's reply made, then answers it after all
    /// once the hub's lease lapses, and that reply's save is refused: the phone owes the log it,
    /// whatever the hand-back said. A pass that fails puts its line up, and a pass that completes
    /// without writing the reply leaves it up.
    func testAPassesFailureStaysUpOverAReplyOwedAfterAHandBack() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the phone's answer")])
        let (harness, _) = harness(db, guest)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let nonce = harness.willSend("what time is it?")
        await harness.retry()
        try await eventually("the guest done with the words") { guest.inputs.count == 2 }
        XCTAssertEqual(harness.turns.last?.role, .person, "the words did not reach the log for the hub")

        clock.advance(11)
        await db.refuseReplies(true)
        await harness.answerPending()
        XCTAssertEqual(harness.failure?.source, .pass, "the refused reply put up no pass's failure")
        await db.refuseReplies(false)
        await harness.refresh()
        XCTAssertNotNil(harness.unsaved[nonce], "the reply the phone owes is not held")
        // A record the log cannot read: the runner's read is not whole, so the pass completes
        // having written nothing.
        _ = try await db.wrapped.save([Record(type: Turn.recordType, id: RecordID("junk"))])
        await harness.answerPending()
        XCTAssertEqual(harness.failure?.source, .pass, "the red line came down with a reply still owed")
    }

    /// The phone's reply is held for a save iCloud refused, so the line says iCloud is behind;
    /// the hub then takes the lease and answers the turn under the reply's own nonce. The log has
    /// the reply, the guest's ledger still holds it, and the next read takes the line down.
    func testICloudBehindComesDownWhenTheHubWritesTheReplyOwed() async throws {
        let db = RefusingReplies()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.refuse(true)
        let nonce = harness.willSend("What is the capital of France?")
        await harness.retry()
        XCTAssertEqual(harness.failure?.source, .sync)
        XCTAssertEqual(harness.unsaved, [nonce: "Paris."])
        await db.refuse(false)
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let log = TurnLog(database: db)
        let transcript = try await log.read()
        let person = try XCTUnwrap(transcript.ordered.last { $0.nonce == nonce })
        _ = try await log.writer(for: DeviceID("hub")).append(.assistant, "Paris, says the hub.", continuing: transcript,
                                                          nonce: TurnRunner.replyNonce(for: [person.ref]))
        await harness.refresh()
        XCTAssertEqual(harness.turns.last?.text, "Paris, says the hub.")
        XCTAssertEqual(harness.unsaved, [nonce: "Paris."], "the guest's ledger no longer holds the reply")
        XCTAssertNil(harness.failure, "the log has the reply and the line still says iCloud is behind")
    }

    /// The hub holds the lease and a limb's turn waits for it at the log's head. A pass that fails
    /// puts its line up; once iCloud is back the pass is told the hub answers, which is iCloud
    /// answering, and the line comes down.
    func testAPassesFailureComesDownWhenThePassFindsTheHubAnswers() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        let guest = ScriptedGuest(home: home, script: [.reply("never")])
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        try await write(db, .person, "what's the weather?", device: "watch-1")
        await harness.refresh()
        await db.away(true)
        await harness.answerPending()
        XCTAssertEqual(harness.failure?.source, .pass, "the pass's failure is not the last one up")
        await db.away(false)
        await harness.answerPending()
        XCTAssertTrue(guest.inputs.isEmpty, "a turn the hub answers ran this phone's guest")
        XCTAssertNil(harness.failure, "iCloud answered the pass and the red line stands")
    }

    /// Warm, the app back from the background with its runner standing: a turn said while iCloud
    /// is slow is with the guest before the lease or the save has answered.
    func testAWarmPhoneGivesTheGuestTheWordsWhileTheLeaseAndTheSaveAreStillOut() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("Shared.")])
        let (harness, _) = harness(db, guest)
        await harness.send("hello")
        // The chat's loop has read the log, as it does every few seconds while it is open.
        await harness.refresh()
        await db.stall(true)
        let saved = await db.wrapped.writes.count
        let nonce = harness.willSend("share this link")
        let sending = Task { await harness.retry() }
        try await eventually("the guest's reply, with iCloud still out") { harness.replies[nonce] == "Shared." }
        let since = await db.wrapped.writes.count
        XCTAssertEqual(since, saved, "something was saved before the guest answered")
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.map(\.text), ["hello", "Hi.", "share this link", "Shared."])
        XCTAssertEqual(guest.inputs.count, 2)
    }

    /// A reply made of words given ahead of their turn names their session and the resident
    /// process read as they were sent, as a reply asked after the save does: not whichever is
    /// resident when the reply is handed out.
    func testAReplyToWordsGivenAheadNamesTheProcessResidentWhenTheyWereSent() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Paris."))
        let heard = await bridge.hear("capital of France?", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        guest.resident(8)
        let result = try await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        XCTAssertEqual(guest.inputs, ["capital of France?"])
        XCTAssertEqual(result.assistant.text, "Paris.")
        let by = await bridge.provenance(of: result.assistant.nonce)
        XCTAssertEqual(by?.session, "S1")
        XCTAssertEqual(by?.pid, 7)
    }

    /// Words given ahead whose flight ended with its end not confirmed: the reply is read off the
    /// transcript once one is, and still names the process read as the words were sent, whether
    /// it is owed and the pending pass writes it, owed at the turn's next run, or asked for again
    /// by a request.
    func testAReplyToWordsGivenAheadOwedAfterTheirFlightNamesTheirProcess() async throws {
        try await settleAfterTheFlight { runner, _, _ in
            try await runner.answerPending(model: .sonnet).map { ($0.text, $0.nonce) }
        }
    }

    func testAReplyToWordsGivenAheadOwedAtTheirTurnsNextRunNamesTheirProcess() async throws {
        try await settleAfterTheFlight { runner, _, _ in
            let turn = try await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: []).assistant
            return (turn.text, turn.nonce)
        }
    }

    func testAReplyToWordsGivenAheadReconciledAtARequestNamesTheirProcess() async throws {
        try await settleAfterTheFlight { _, bridge, db in
            let turns = try await self.log(db)
            let person = try XCTUnwrap(turns.first { $0.nonce == "n1" })
            let nonce = TurnRunner.replyNonce(for: [person.ref])
            let reply = try await bridge.answer(BrainRequest(context: [], answering: [person], parents: [person.ref],
                                                             nonce: nonce, model: .sonnet))
            return (reply.text, nonce)
        }
    }

    private func settleAfterTheFlight(
        _ settle: (TurnRunner, GuestBridge, InMemoryRecordDatabase) async throws -> (text: String, nonce: String)?
    ) async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .answeredThenExited("Paris."))
        guest.confirmEnds(false)
        let heard = await bridge.hear("capital of France?", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        _ = try? await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        let kept = await bridge.current.pending
        XCTAssertEqual(kept?.state, .sent, "the flight concluded a record its end was not confirmed for")
        guest.confirmEnds(true)
        let settled = try await settle(runner, bridge, db)
        let reply = try XCTUnwrap(settled)
        XCTAssertEqual(reply.text, "Paris.")
        XCTAssertEqual(guest.inputs, ["capital of France?"])
        let by = await bridge.provenance(of: reply.nonce)
        XCTAssertEqual(by?.session, "S1")
        XCTAssertEqual(by?.pid, 7)
    }

    /// iCloud is away and the guest is not: two messages are each answered, once, with nothing
    /// saved, and when iCloud is back each reply lands after its person's turn under that turn's
    /// nonce, with no second input.
    func testWordsSaidInAnOutageAreAnsweredOnceAndLandInOrderWhenICloudIsBack() async throws {
        let db = Outage()
        let (runner, bridge, guest) = try await launch(db, .reply("Paris."), .reply("Berlin."))
        await db.away(true)
        do {
            _ = try await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
            XCTFail("a turn was saved with iCloud away")
        } catch TurnRunnerError.unsaved {}
        let second = await runner.hear("and Germany?", model: .sonnet, nonce: "n2", known: [])
        XCTAssertTrue(second)
        try await eventually("both answers") { await bridge.unsaved() == ["n1": "Paris.", "n2": "Berlin."] }
        XCTAssertEqual(guest.inputs, ["capital of France?", "and Germany?"])
        let waiting = await bridge.current
        XCTAssertEqual(waiting.seen.count, 0, "turns the log does not hold were counted seen")
        XCTAssertNil(waiting.pending)
        let nothing = await db.wrapped.writes.filter { $0.type == Turn.recordType }
        XCTAssertTrue(nothing.isEmpty)

        await db.away(false)
        let first = try await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        let next = try await runner.run("and Germany?", model: .sonnet, nonce: "n2", known: [])
        XCTAssertEqual(guest.inputs.count, 2, "a turn the guest had answered was asked again")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["capital of France?", "Paris.", "and Germany?", "Berlin."])
        XCTAssertEqual(first.assistant.nonce, TurnRunner.replyNonce(for: [first.person.ref]))
        XCTAssertEqual(next.assistant.parents, [next.person.ref])
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertEqual(ledger.early, [])
        XCTAssertTrue(turns.allSatisfy { ledger.seen.contains($0.ref) })
        let left = await bridge.unsaved()
        XCTAssertTrue(left.isEmpty)
    }

    /// The usual turn: the save lands while the guest is still writing. The input given ahead is
    /// bound to the turn and its answer is the reply; nothing is sent a second time.
    func testATurnSavedWhileTheGuestIsStillWritingIsAnsweredByTheInputItWasGiven() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hangUnwritten)
        let asking = Task { try await runner.run("where are my keys?", model: .sonnet, nonce: "n1", known: []) }
        try await eventually("the turn bound to the input") { await bridge.current.pending?.person == "n1" }
        let pending = await bridge.current.pending
        let bound = try XCTUnwrap(pending)
        XCTAssertEqual(bound.state, .sent)
        let saved = try await log(db)
        let person = try XCTUnwrap(saved.first)
        XCTAssertEqual(bound.nonce, TurnRunner.replyNonce(for: [person.ref]))
        XCTAssertEqual(bound.parents, [person.ref])
        guest.finishHanging(with: "On the hook.")
        let result = try await asking.value
        XCTAssertEqual(result.assistant.text, "On the hook.")
        XCTAssertEqual(guest.inputs, ["where are my keys?"])
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertTrue(ledger.seen.contains(result.person.ref) && ledger.seen.contains(result.assistant.ref))
    }

    /// The app was killed with the guest on words given ahead, and the guest finished them: the
    /// next launch saves the turn and writes that reply, asking nothing.
    func testACrashBetweenHearingAndSavingWritesTheGuestsReplyWithoutAskingAgain() async throws {
        let db = Outage()
        let (first, firstBridge, _) = try await launch(db, .reply("Paris."))
        await db.away(true)
        _ = try? await first.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the answer") { await firstBridge.unsaved()["n1"] != nil }
        // The record as a launch killed mid-turn leaves it: sent, and nothing known of its end.
        var killed = try GuestLedger.load(ledgerFile)
        killed.early?[0].state = .sent
        killed.early?[0].text = nil
        try killed.save(ledgerFile)
        await db.away(false)

        let (second, bridge, guest) = try await launch(db)
        let result = try await second.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        XCTAssertEqual(result.assistant.text, "Paris.")
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was asked again")
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertEqual(ledger.early, [])
    }

    /// The same crash, found by the next words given ahead rather than by the turn's own retry:
    /// the record is read off the guest's transcript before anything is sent.
    func testAnInputLeftSentByACrashIsReadOffTheTranscriptBeforeTheNextIsGiven() async throws {
        let db = Outage()
        let (first, firstBridge, _) = try await launch(db, .reply("Paris."))
        await db.away(true)
        _ = try? await first.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the answer") { await firstBridge.unsaved()["n1"] != nil }
        var killed = try GuestLedger.load(ledgerFile)
        killed.early?[0].state = .sent
        killed.early?[0].text = nil
        try killed.save(ledgerFile)

        await db.away(false)
        let (_, bridge, guest) = try await launch(db, .reply("Berlin."))
        let heard = await bridge.hear("and Germany?", nonce: "n2", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        try await eventually("both answers") { await bridge.unsaved() == ["n1": "Paris.", "n2": "Berlin."] }
        XCTAssertEqual(guest.inputs, ["and Germany?"])
    }

    /// Words given ahead that the guest never received are given again by the retry; ones it
    /// received and was cut off on are unresolved once their turn is saved, and never sent again.
    func testWordsNeverReceivedAreGivenAgainAndWordsCutOffAreNot() async throws {
        let db = Outage()
        let (runner, bridge, guest) = try await launch(db, .notReceived("exited"), .cutOff)
        await db.away(true)
        _ = try? await runner.run("first", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the first input gone") { await bridge.current.early == [] }
        _ = try? await runner.run("first", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the second input cut off") { await bridge.current.early?.first?.state == .unresolved }
        XCTAssertEqual(guest.inputs, ["first", "first"])

        await db.away(false)
        do {
            _ = try await runner.run("first", model: .sonnet, nonce: "n1", known: [])
            XCTFail("a turn cut off was answered")
        } catch TurnRunnerError.replyFailed(let person, let underlying) {
            XCTAssertEqual(underlying as? GuestBridgeError, .unresolved)
            let unresolved = await bridge.unresolved()
            XCTAssertEqual(unresolved, [person.ref])
        }
        XCTAssertEqual(guest.inputs.count, 2, "a turn the guest received was sent again")
    }

    /// A reply the guest finished and iCloud refused is owed, and is written before the next
    /// turn even while the guest is on words given after it; an input whose end is not known, or
    /// that was cut off, keeps anything from being given ahead.
    func testAnOwedReplyIsWrittenFirstWhileALaterInputIsWithTheGuest() async throws {
        let db = RefusingReplies()
        let (runner, bridge, guest) = try await launch(db, .reply("Paris."), .hangUnwritten)
        await db.refuse(true)
        _ = try? await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        let stuck = await bridge.current.pending
        XCTAssertEqual(stuck?.state, .answered)
        await db.refuse(false)

        let asking = Task { try await runner.run("and Germany?", model: .sonnet, nonce: "n2", known: []) }
        try await eventually("the owed reply and the next turn") { try await self.log(db).count == 3 }
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["capital of France?", "Paris.", "and Germany?"])
        XCTAssertEqual(turns[2].parents, [turns[1].ref], "the next turn does not continue the owed reply")
        guest.finishHanging(with: "Berlin.")
        _ = try await asking.value
        XCTAssertEqual(guest.inputs, ["capital of France?", "and Germany?"])
    }

    /// Every reply whose turn is saved is one this device owes: the one in `pending`, and one
    /// bound and waiting behind it. The screen keeps both until the log has them.
    func testAReplyBoundAndWaitingBehindAnotherIsOwedToo() async throws {
        let first = TurnRef(device: phone, sequence: 1), second = TurnRef(device: phone, sequence: 2)
        func owed(_ input: String, _ ref: TurnRef, _ person: String, _ text: String) -> GuestLedger.Pending {
            GuestLedger.Pending(input: input, nonce: TurnRunner.replyNonce(for: [ref]), parents: [ref], answering: [ref],
                                covers: Coverage(), session: "S1", sentAt: Date(), state: .answered, text: text,
                                person: person, said: [person])
        }
        var ledger = GuestLedger()
        ledger.session = "S1"
        ledger.pending = owed("in-1", first, "n1", "Paris.")
        ledger.early = [GuestLedger.Early(person: "n2", input: "in-2", covers: Coverage(), session: "S1", sentAt: Date(),
                                          state: .answered, text: "Berlin.", bound: owed("in-2", second, "n2", "Berlin.")),
                        GuestLedger.Early(person: "n3", input: "in-3", covers: Coverage(), session: "S1", sentAt: Date(),
                                          state: .answered, text: "Rome.")]
        try FileManager.default.createDirectory(at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ledger).write(to: ledgerFile)
        let (_, bridge, _) = try await launch(InMemoryRecordDatabase())
        let owedAhead = await bridge.owedAhead()
        XCTAssertEqual(owedAhead, ["n1", "n2"])
        let unsaved = await bridge.unsaved()
        XCTAssertEqual(unsaved, ["n1": "Paris.", "n2": "Berlin.", "n3": "Rome."])
    }

    func testNothingIsGivenAheadOverAnInputCutOff() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .cutOff)
        _ = try? await runner.run("delete the drafts", model: .sonnet)
        let cutOff = await bridge.current.pending
        XCTAssertEqual(cutOff?.state, .unresolved)
        let heard = await bridge.hear("and the bins", nonce: "n2", context: [], model: .sonnet)
        XCTAssertFalse(heard)
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// What an input given ahead told the guest is fixed when it is sent: a limb's turn that
    /// reached the log before the save is not counted seen with it, and goes with the next input.
    func testATurnThatLandedBetweenTheWordsAndTheirSaveIsToldWithTheNextInput() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Noted."), .reply("And noted."), .reply("No."))
        _ = try await runner.run("hello", model: .sonnet)
        let known = try await log(db)
        let heard = await runner.hear("buy milk", model: .sonnet, nonce: "n2", known: known)
        XCTAssertTrue(heard)
        let limb = try await write(db, .person, "from the watch", device: "watch-1")
        _ = try await runner.run("buy milk", model: .sonnet, nonce: "n2", known: known)
        let seen = await bridge.current.seen
        XCTAssertFalse(seen.contains(limb.ref), "a turn the guest was never told was counted seen")
        _ = try await runner.run("anything else?", model: .sonnet)
        XCTAssertTrue(guest.inputs.last?.contains("from the watch") == true, guest.inputs.last ?? "")
    }

    /// Words given ahead whose turn another device answered: the guest received them, so they
    /// are not told again, and what it made of them is never written.
    func testWordsGivenAheadAndAnsweredElsewhereAreCountedSeenAndTheirReplyIsNotWritten() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("mine"), .reply("ok"))
        let heard = await bridge.hear("what time is it?", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        try await eventually("the answer") { await bridge.unsaved()["n1"] == "mine" }
        // The words went into the log as a limb's, and the hub answered them.
        let log = TurnLog(database: db)
        let person = try await log.writer(for: phone).append(.person, "what time is it?", parents: [], nonce: "n1")
        try await write(db, .assistant, "the hub's", device: "hub")

        _ = try await runner.run("thanks", model: .sonnet)
        let turns = try await self.log(db)
        XCTAssertEqual(turns.map(\.text), ["what time is it?", "the hub's", "thanks", "ok"])
        let told = try XCTUnwrap(guest.inputs.last)
        XCTAssertTrue(told.contains("the hub's"), told)
        XCTAssertFalse(told.contains("Them: what time is it?"), told)
        let ledger = await bridge.current
        XCTAssertEqual(ledger.early, [])
        XCTAssertTrue(ledger.seen.contains(person.ref))
    }

    /// Sign-out with the guest on words given ahead: nothing of them is recorded or kept after.
    func testSignOutWhileTheGuestIsOnWordsGivenAheadKeepsNothing() async throws {
        let db = Outage()
        let (runner, bridge, guest) = try await launch(db, .hangUnwritten)
        await db.away(true)
        _ = try? await runner.run("remember this", model: .sonnet, nonce: "n1", known: [])
        let sent = await bridge.current.early?.first?.state
        XCTAssertEqual(sent, .sent)
        await bridge.forget()
        guest.finishHanging(with: "Remembered.")
        try await Task.sleep(for: .milliseconds(100))
        let ledger = await bridge.current
        XCTAssertNil(ledger.early)
        XCTAssertNil(ledger.pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
        let left = await bridge.unsaved()
        XCTAssertTrue(left.isEmpty)
    }

    func testWordsTakenBackAreForgotten() async throws {
        let db = Outage()
        let (runner, bridge, _) = try await launch(db, .reply("Paris."))
        await db.away(true)
        _ = try? await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the answer") { await bridge.unsaved()["n1"] != nil }
        await bridge.withdrawn(nonce: "n1")
        let ledger = await bridge.current
        XCTAssertEqual(ledger.early, [])
    }

    // MARK: - Words the guest has begun on, and a hub's lease

    /// `began` is the ledger's word: true from the moment an input is recorded for the words,
    /// to a launch after this one too, and false once their reply is in the log.
    func testTheLedgerSaysWhichWordsTheGuestHasBegunOn() async throws {
        let db = Outage()
        let (runner, bridge, _) = try await launch(db, .reply("Paris."))
        let before = await bridge.began(nonce: "n1")
        XCTAssertFalse(before, "words never given were said begun")
        await db.away(true)
        _ = try? await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the answer") { await bridge.unsaved()["n1"] != nil }
        let given = await bridge.began(nonce: "n1"), other = await bridge.began(nonce: "n2")
        XCTAssertTrue(given)
        XCTAssertFalse(other)

        let relaunched = GuestBridge(conversation: ScriptedGuest(home: home, script: []), ledger: ledgerFile)
        let found = await relaunched.began(nonce: "n1")
        XCTAssertTrue(found, "a relaunch does not find the words the guest was given")

        await db.away(false)
        _ = try await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        let landed = await bridge.began(nonce: "n1")
        XCTAssertFalse(landed, "words whose reply is in the log are still said begun")
    }

    /// A ledger that cannot be read says nothing of what the guest has.
    func testAnUnreadableLedgerSaysNothingOfWhatTheGuestBeganOn() async throws {
        try FileManager.default.createDirectory(at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a ledger".utf8).write(to: ledgerFile)
        let bridge = GuestBridge(conversation: ScriptedGuest(home: home, script: []), ledger: ledgerFile)
        let began = await bridge.began(nonce: "n1")
        XCTAssertFalse(began)
    }

    /// The guest answered words with iCloud away, the app was relaunched, and a hub holds the
    /// lease when the words are sent again: the phone takes the lease for the turn and writes the
    /// reply its guest made. Mutant: the turn saved as a limb's, for the hub to run a second time.
    func testWordsTheGuestAnsweredBeforeARelaunchAreNotHandedToAHub() async throws {
        let db = Outage()
        let (runner, bridge, _) = try await launch(db, .reply("Paris."))
        await db.away(true)
        _ = try? await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        try await eventually("the answer") { await bridge.unsaved()["n1"] != nil }
        await db.away(false)

        let hub = PrimaryLease(database: db, device: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil,
                               answers: true, probe: NoSocketProbe(), sleep: parked)
        guard case .primary = try await hub.takeOver() else { return XCTFail("the hub's claim") }
        let guest = ScriptedGuest(home: home, script: [])
        let relaunched = GuestBridge(conversation: guest, ledger: ledgerFile)
        let log = TurnLog(database: db)
        let lease = PrimaryLease(database: db, device: phone, endpoint: nil, probe: HolderProbe(), sleep: parked)
        let again = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: lease, brain: relaunched)
        let result = try await again.run("capital of France?", model: .sonnet, nonce: "n1", known: nil)
        XCTAssertEqual(result.assistant.text, "Paris.")
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was given the words a second time")
        let hubHolds = try await hub.heartbeat()
        XCTAssertFalse(hubHolds, "the hub still holds the lease, and would answer the turn too")
    }

    /// The first turn after a launch, with iCloud failing before there is a runner: the guest
    /// hears the words from the harness itself. Sent again with a hub holding the lease, the
    /// phone answers them. Mutant: only words a runner's own attempt heard are kept from the hub.
    func testWordsTheGuestHeardBeforeThereWasARunnerAreNotHandedToAHub() async throws {
        let db = InMemoryRecordDatabase()
        let gate = ZoneGate()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let name = "topo.tests.bridge.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone, ensureZone: { try await gate.pass() },
                              defaults: UserDefaults(suiteName: name)!, brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() })
        let hub = PrimaryLease(database: db, device: DeviceID("mac-" + UUID().uuidString.lowercased()), endpoint: nil,
                               answers: true, probe: NoSocketProbe(), sleep: parked)
        guard case .primary = try await hub.takeOver() else { return XCTFail("the hub's claim") }

        // The chat has read the log: a guest with a new session is given no words without a read.
        await harness.refresh()
        await gate.set(open: false)
        let nonce = harness.willSend("capital of France?")
        await harness.retry()
        do {
            try await eventually("the guest's reply, with no zone") { await bridge.unsaved()[nonce] != nil }
        } catch {
            let ledger = await bridge.current
            XCTFail("inputs \(guest.inputs); error \(harness.error ?? "none"); waiting \(harness.waiting); early \(String(describing: ledger.early)); pending \(String(describing: ledger.pending))")
            throw error
        }
        let none = try await log(db)
        XCTAssertTrue(none.isEmpty, "control: something was saved with the zone failing")

        await gate.set(open: true)
        await harness.retry()
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["capital of France?", "Paris."])
        XCTAssertEqual(guest.inputs, ["capital of France?"], "the guest was given the words a second time")
        let hubHolds = try await hub.heartbeat()
        XCTAssertFalse(hubHolds, "the hub still holds the lease, and would answer the turn too")
    }

    func testALedgerWrittenBeforeWordsWereGivenAheadStillReads() throws {
        let old = #"{"seen":{"runs":{}},"pending":{"input":"i","nonce":"n","parents":[],"answering":[],"covers":{"runs":{}},"sentAt":0,"state":"sent","askAgain":false}}"#
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: ledgerFile)
        let ledger = try GuestLedger.load(ledgerFile)
        XCTAssertEqual(ledger.pending?.state, .sent)
        XCTAssertNil(ledger.pending?.text)
        XCTAssertNil(ledger.early)
    }

    // MARK: The row

    /// The marks `topo perf` pairs a turn by (#773): an attempt iCloud is behind for ends
    /// `unsaved`, which keeps the turn in flight, and the attempt that lands it marks its reply
    /// drawn and then its end `answered`, each tagged with the turn.
    func testATurnsMarksCarryItsTagAndAnUnsavedAttemptEndsUnsaved() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.away(true)
        let marks = TurnMarks()
        let first = await Perf.$observer.withValue(marks.add) { () -> String in
            let nonce = harness.willSend("capital of France?")
            await harness.retry()
            return nonce
        }
        try await eventually("the reply") { harness.replies[first] == "Paris." }
        let tag = Harness.turnMark(first)
        XCTAssertEqual(tag.count, "turn=".count + 8)
        XCTAssertFalse(tag.contains("France"))
        XCTAssertEqual(marks.tagged(tag), ["turn.line \(tag)", "turn.attempt \(tag)", "turn.attempt.end \(tag) unsaved"])
        await db.away(false)
        await Perf.$observer.withValue(marks.add) { await harness.retry() }
        XCTAssertEqual(harness.turns.map(\.text), ["capital of France?", "Paris."])
        XCTAssertEqual(Array(marks.tagged(tag).dropFirst(3)),
                       ["turn.attempt \(tag)", "turn.reply.shown \(tag)", "turn.attempt.end \(tag) answered"])
    }

    /// A reply kept on screen while only its save failed is a turn answered: its marks say so.
    func testAReplyKeptWhileItsSaveFailedEndsItsAttemptAnswered() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.refuseReplies(true)
        let marks = TurnMarks()
        let nonce = await Perf.$observer.withValue(marks.add) { () -> String in
            let nonce = harness.willSend("capital of France?")
            await harness.retry()
            return nonce
        }
        let tag = Harness.turnMark(nonce)
        XCTAssertEqual(marks.tagged(tag), ["turn.line \(tag)", "turn.attempt \(tag)", "turn.reply.shown \(tag)", "turn.attempt.end \(tag) answered"])
        XCTAssertNotNil(harness.failure, "the reply's save is said to be behind")
    }

    private final class TurnMarks: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        func tagged(_ tag: String) -> [String] { lock.withLock { kept.filter { $0.contains(tag) } } }
        var add: @Sendable (String) -> Void { { [self] name in lock.withLock { kept.append(name) } } }
    }

    /// iCloud is away: the words stay on the line, the reply is drawn under them as it is written
    /// and stays once whole, across the next message's start; the notice says iCloud is behind and
    /// nothing is told failed. When iCloud is back the log's turns replace all of it.
    func testAnUnsavedTurnsWordsAndReplyStayDrawnUntilTheyLand() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris."), .hangWriting("Ber")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        var failed: [String] = []
        harness.onTurnFailed = { failed.append($0) }
        await db.away(true)

        let first = harness.willSend("capital of France?")
        await harness.retry()
        try await eventually("the first reply") { harness.replies[first] == "Paris." }
        XCTAssertEqual(harness.failure?.source, .sync)
        XCTAssertEqual(harness.unlanded.map(\.nonce), [first])
        XCTAssertTrue(harness.turns.isEmpty)

        let second = harness.willSend("and Germany?")
        await harness.retry()
        try await eventually("the second being written") { harness.replies[second] == "Ber" }
        XCTAssertEqual(harness.replies[first], "Paris.", "a finished reply went when the next began")
        XCTAssertTrue(harness.writingAhead)
        XCTAssertEqual(NextTurn().queued(in: harness).before.map(\.reply?.text), ["Paris.", "Ber"])
        // The row that holds the first draws its reply under itself, and the second's below.
        let row = NextTurn()
        XCTAssertTrue(row.resume(from: harness))
        XCTAssertEqual(row.answer(in: harness)?.text, "Paris.")
        XCTAssertEqual(row.queued(in: harness).after.map(\.reply?.text), ["Ber"])
        XCTAssertTrue(row.behind(in: harness).isEmpty)

        guest.finishHanging(with: "Berlin.")
        try await eventually("the second reply") { harness.replies[second] == "Berlin." }
        await db.away(false)
        await harness.retry()
        XCTAssertEqual(harness.turns.map(\.text), ["capital of France?", "Paris.", "and Germany?", "Berlin."])
        XCTAssertTrue(harness.replies.isEmpty, "a landed reply is still drawn as unsaved")
        XCTAssertTrue(harness.unlanded.isEmpty)
        XCTAssertNil(harness.failure)
        XCTAssertEqual(guest.inputs.count, 2)
        XCTAssertEqual(failed, [first, second], "each wait for a reply to land ends once, when the guest is done")
    }

    /// The person's turn landed and the reply's save did not: the reply stays drawn, and the
    /// next pass writes it.
    func testAReplyWhoseSaveFailedStaysDrawnAndIsWrittenByTheNextPass() async throws {
        let db = RefusingReplies()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.refuse(true)
        let nonce = harness.willSend("capital of France?")
        await harness.retry()
        XCTAssertEqual(harness.turns.map(\.text), ["capital of France?"])
        XCTAssertEqual(harness.replies[nonce], "Paris.", "a reply iCloud refused was dropped from the screen")
        XCTAssertEqual(NextTurn().behind(in: harness).map(\.text), ["Paris."])
        XCTAssertEqual(harness.failure?.source, .sync)
        await db.refuse(false)
        await harness.answerPending()
        XCTAssertEqual(harness.turns.map(\.text), ["capital of France?", "Paris."])
        XCTAssertTrue(harness.replies.isEmpty)
        XCTAssertEqual(guest.inputs.count, 1)
    }

    /// Sign-out with words given ahead and unsaved: the screen keeps none of it.
    /// A launch whose runner is made while the guest is still coming up, with no read of the log
    /// yet: the turn is saved before the guest has the words it was already being given, and is
    /// answered by that one input.
    func testATurnSavedWhileTheGuestIsStillComingUpIsGivenToItOnce() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let guest = ScriptedGuest(home: home, script: [.reply("Shared."), .reply("Shared again.")])
        guest.holdReady()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.willSend("share this link")
        let sending = Task { await harness.retry() }
        try await eventually("the person's turn in the log") { try await self.log(db).last?.text == "share this link" }
        try await eventually("the guest asked for") { guest.readyHeld }
        guest.releaseReady()
        await sending.value
        XCTAssertEqual(guest.inputs, ["share this link"])
        let turns = try await log(db)
        XCTAssertEqual(turns.suffix(2).map(\.text), ["share this link", "Shared."])
    }

    /// Where the phone stood with the lease goes with a sign-out, and a turn in flight across
    /// it does not write it back.
    func testASignOutWithATurnInFlightKeepsNoStanding() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let (harness, _) = harness(db, ScriptedGuest(home: home, script: [.reply("late")]), defaults: defaults)
        await harness.refresh()
        await harness.answerPending()
        await db.stall(true)
        harness.willSend("from before the sign-out")
        let sending = Task { await harness.retry() }
        try await Task.sleep(for: .milliseconds(100))
        await harness.forget()
        await db.stall(false)
        await sending.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(defaults.string(forKey: "topo.harness.standing"))
    }

    /// The same at a demotion, with the turn saved and the guest still on it.
    func testADemotionWithATurnInFlightKeepsNoStanding() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let guest = ScriptedGuest(home: home, script: [.hangUnwritten])
        let (harness, _) = harness(db, guest, defaults: defaults)
        await harness.refresh()
        let sending = Task { await harness.send("still being answered") }
        try await eventually("the turn saved and with the guest") {
            try await self.log(db).last?.text == "still being answered" && guest.inputs.count == 1
        }
        await harness.becomeClient()
        guest.finishHanging(with: "late")
        await sending.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(defaults.string(forKey: "topo.harness.standing"))
    }

    /// A sign-out while the lease is still being asked: the brain is given nothing when the
    /// lease answers, and nothing is recorded for the login that follows.
    func testASignOutWhileTheLeaseIsAskedGivesTheGuestNothing() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("late")])
        let (harness, bridge) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.stall(true)
        harness.willSend("from before the sign-out")
        let sending = Task { await harness.retry() }
        try await Task.sleep(for: .milliseconds(100))
        await harness.forget()
        await db.stall(false)
        await sending.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(guest.inputs.isEmpty, "words from before the sign-out reached the guest: \(guest.inputs)")
        let ledger = await bridge.current
        XCTAssertNil(ledger.early)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
        XCTAssertTrue(harness.replies.isEmpty)
    }

    /// A turn the guest was given as words, in the log by the time the next words are given: it
    /// is not told back to the guest as another device's turn.
    func testWordsGivenAheadAreNotToldBackAsAnotherDevicesTurn() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .reply("Paris."), .reply("Berlin."))
        let heard = await bridge.hear("capital of France?", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        try await eventually("the answer") { await bridge.unsaved()["n1"] == "Paris." }
        let person = try await TurnLog(database: db).writer(for: phone).append(.person, "capital of France?", parents: [], nonce: "n1")
        let next = await bridge.hear("and Germany?", nonce: "n2", context: [person], model: .sonnet)
        XCTAssertTrue(next)
        XCTAssertEqual(guest.inputs.last, "and Germany?")
    }

    /// The harness's half: a hub takes the lease while two messages wait behind slow iCloud. The
    /// first was given to the guest as the phone that answered; the second never is.
    func testALineBehindATurnTheHubAnswersIsNotGivenToThisPhonesGuest() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("never")])
        let (harness, bridge) = harness(db, guest)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        await db.stall(true)
        harness.willSend("first")
        harness.willSend("second")
        let sending = Task { await harness.retry() }
        try await eventually("the first with the guest") { guest.inputs.count == 2 }
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["first", "second"])
        guest.finishHanging(with: "the phone's")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(guest.inputs, ["hello", "first"])
        XCTAssertTrue(harness.replies.isEmpty)
        _ = bridge
    }

    /// A phone that answered finds a hub's lease it cannot confirm, so its words go to the log
    /// as a limb's with its guest already on them. The hub never answers and its lease lapses:
    /// the phone answers the turn with the reply its guest made, asked once.
    func testAPhoneThatComesToAnswerATurnItHandedBackWritesTheReplyItsGuestMade() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("the phone's answer"), .reply("a second answer"))
        let heard = await bridge.hear("what time is it?", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        try await eventually("the answer") { await bridge.unsaved()["n1"] == "the phone's answer" }
        _ = try await TurnLog(database: db).writer(for: phone).append(.person, "what time is it?", parents: [], nonce: "n1")
        _ = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(guest.inputs, ["what time is it?"])
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["what time is it?", "the phone's answer"])
    }

    /// The same through the harness: a hub takes the lease and goes, the phone that answered
    /// cannot confirm it, so its words go to the log as a limb's with its guest already on
    /// them. When the hub's lease lapses the phone's pass writes the reply its guest made, asked
    /// once, and the line is given ahead again from there.
    func testAPhoneThatHandsATurnBackAndThenAnswersItAsksItsGuestOnce() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the phone's answer"),
                                                       .reply("third"), .reply("fourth")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }

        harness.willSend("what time is it?")
        await harness.retry()
        try await eventually("the guest done with the words") { guest.inputs.count == 2 }
        XCTAssertEqual(harness.turns.last?.text, "what time is it?")
        XCTAssertEqual(harness.turns.last?.role, .person)
        XCTAssertTrue(harness.replies.isEmpty, "this phone's reply is drawn for a turn another device holds")

        clock.advance(11)
        await harness.answerPending()
        XCTAssertEqual(guest.inputs.count, 2, "the guest was asked the same words again")
        XCTAssertEqual(harness.turns.last?.text, "the phone's answer")

        // The lease is the phone's again: two more messages are both with the guest ahead of iCloud.
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.stall(true)
        let third = harness.willSend("and now?")
        let fourth = harness.willSend("and then?")
        let sending = Task { await harness.retry() }
        try await eventually("both answered with iCloud out") {
            harness.replies[third] == "third" && harness.replies[fourth] == "fourth"
        }
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.suffix(4).map(\.text), ["and now?", "third", "and then?", "fourth"])
        XCTAssertEqual(guest.inputs.count, 4)
    }

    /// An input asked once its turn was saved, its reply still owed the log: a launch with no
    /// read is not given the same words ahead.
    func testWordsAnOwedReplyAnswersAreNotGivenAheadByTheNextLaunch() async throws {
        let db = Outage()
        let (runner, _, guest) = try await launch(db, .reply("Paris."))
        _ = try await runner.run("warm up", model: .sonnet, nonce: "n0")
        guest.then(.reply("Berlin."), .reply("again"))
        await db.refuseReplies(true)
        _ = try? await runner.run("and Germany?", model: .sonnet, nonce: "n1")
        let (_, relaunched, again) = try await launch(db, .reply("again"))
        let pending = await relaunched.current.pending
        XCTAssertEqual(pending?.state, .answered)
        let heard = await relaunched.hear("and Germany?", nonce: "n1", context: nil, model: .sonnet)
        XCTAssertTrue(heard, "words the guest has answered were not held as heard")
        XCTAssertTrue(again.inputs.isEmpty)
    }

    /// A launch with no read of the log does not give the guest words whose reply the ledger
    /// last knew in the log: the outbox kept them only because the app was killed first.
    func testWordsWhoseReplyLandedAreNotGivenAgainByALaunchWithNoRead() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Paris."), .reply("again"))
        _ = try await runner.run("capital of France?", model: .sonnet, nonce: "n1", known: [])
        let heard = await bridge.hear("capital of France?", nonce: "n1", context: nil, model: .sonnet)
        XCTAssertFalse(heard)
        XCTAssertEqual(guest.inputs.count, 1)
        // And the same for a turn that was asked only once it was saved.
        guest.then(.reply("Berlin."))
        _ = try await runner.run("and Germany?", model: .sonnet, nonce: "n2")
        let second = await bridge.hear("and Germany?", nonce: "n2", context: nil, model: .sonnet)
        XCTAssertFalse(second)
    }

    /// The guest's session is lost between two messages of an outage: what the first input told
    /// the old session is not counted seen by the new one when its reply lands.
    func testAnInputFromASessionTheGuestLeftCountsNothingSeenWhenItLands() async throws {
        let db = Outage()
        let (runner, bridge, guest) = try await launch(db, .reply("Hi."), .reply("one"), .reply("two"), .reply("three"))
        _ = try await runner.run("hello", model: .sonnet)
        let known = try await log(db)
        await db.away(true)
        _ = try? await runner.run("first", model: .sonnet, nonce: "n1", known: known)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "one" }
        guest.startFresh()
        let heard = await runner.hear("second", model: .sonnet, nonce: "n2", known: known)
        XCTAssertTrue(heard)
        try await eventually("the second answer") { await bridge.unsaved()["n2"] == "two" }
        await db.away(false)
        let first = try await runner.run("first", model: .sonnet, nonce: "n1", known: known)
        _ = try await runner.run("second", model: .sonnet, nonce: "n2", known: known)
        let ledger = await bridge.current
        XCTAssertEqual(ledger.session, "S-fresh-1")
        XCTAssertFalse(ledger.seen.contains(first.assistant.ref), "a reply the new session never saw was counted seen")
        _ = try await runner.run("third", model: .sonnet)
        XCTAssertTrue(guest.inputs.last?.contains("one") == true, guest.inputs.last ?? "")
    }

    /// A session begun by words given ahead is the one the next words are given to: they are
    /// not told the conversation so far a second time.
    func testASecondInputToASessionTheFirstBeganIsNotToldTheConversationAgain() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("Hi."), .reply("one"), .reply("two"))
        _ = try await runner.run("hello", model: .sonnet)
        let known = try await log(db)
        guest.startFresh()
        _ = await bridge.hear("first", nonce: "n1", context: known, model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "one" }
        _ = await bridge.hear("second", nonce: "n2", context: known, model: .sonnet)
        XCTAssertEqual(guest.inputs.last, "second")
    }

    /// An input a killed launch recorded and never sent is not held as heard: the next launch
    /// reads the transcript, finds the guest never had it, and gives the words.
    func testWordsRecordedAndNeverSentAreGivenByTheNextLaunch() async throws {
        let db = InMemoryRecordDatabase()
        var ledger = GuestLedger()
        ledger.session = "S1"
        ledger.early = [GuestLedger.Early(person: "n1", input: UUID().uuidString.lowercased(), covers: Coverage(), session: "S1",
                                          sentAt: Date(), state: .sent)]
        try FileManager.default.createDirectory(at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ledger).write(to: ledgerFile)
        let (_, bridge, guest) = try await launch(db, .reply("Paris."))
        let heard = await bridge.hear("capital of France?", nonce: "n1", context: nil, model: .sonnet)
        XCTAssertTrue(heard)
        XCTAssertEqual(guest.inputs, ["capital of France?"])
    }

    func testSignOutForgetsWhatWasGivenAhead() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, bridge) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.away(true)
        let nonce = harness.willSend("capital of France?")
        await harness.retry()
        try await eventually("the reply") { harness.replies[nonce] == "Paris." }
        await harness.forget()
        XCTAssertTrue(harness.replies.isEmpty)
        let left = await bridge.unsaved()
        XCTAssertTrue(left.isEmpty)
        await db.away(false)
        await harness.refresh()
        XCTAssertTrue(harness.turns.isEmpty, "words from before a sign-out reached the log")
    }
}

/// The in-memory log behind a link that can go: while away, every call fails `unavailable` and
/// nothing reaches the store.
private actor Outage: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var gone = false
    private var stalled = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func away(_ on: Bool) { gone = on }

    /// Refuses every save that carries an assistant's turn: the reply's batch fails, the rest lands.
    private var noReplies = false
    func refuseReplies(_ on: Bool) { noReplies = on }

    /// While stalled every call waits, answered by nothing: iCloud slow rather than failing.
    /// `sparingTheLease`, a fetch of the lease record alone is answered all the same.
    func stall(_ on: Bool, sparingTheLease: Bool = false) {
        stalled = on
        spared = on && sparingTheLease
        guard !on else { return }
        held.forEach { $0.resume() }
        held = []
    }
    private var spared = false

    private func reach(_ ids: [RecordID] = []) async throws {
        if stalled, !(spared && ids == [Lease.recordID]) { await withCheckedContinuation { held.append($0) } }
        if gone { throw RecordDatabaseError.unavailable(underlying: Refused()) }
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        try await reach()
        if noReplies, records.contains(where: { $0.type == Turn.recordType && $0.fields["role"] == .string(TurnRole.assistant.rawValue) }) {
            throw RecordDatabaseError.unavailable(underlying: Refused())
        }
        return try await base.save(records)
    }
    func fetch(_ ids: [RecordID], through base: any RecordDatabase) async throws -> [RecordID: Record] { try await reach(ids); return try await base.fetch(ids) }
    func query(_ query: RecordQuery, through base: any RecordDatabase) async throws -> [Record] { try await reach(); return try await base.query(query) }
    func records(ofType type: String, through base: any RecordDatabase) async throws -> [Record] { try await reach(); return try await base.records(ofType: type) }
}

@MainActor
final class StartOnceTests: XCTestCase {
    func testAFailedStartIsTriedAgainAndASuccessIsKept() async throws {
        let once = StartOnce<Int>()
        var attempts = 0
        let start: @MainActor () async throws -> Int = {
            attempts += 1
            if attempts == 1 { throw Refused() }
            return 42
        }
        do {
            _ = try await once.value(start)
            XCTFail("the first start succeeded")
        } catch is Refused {}
        let second = try await once.value(start)
        XCTAssertEqual(second, 42, "a start after a failure was not tried again")
        let third = try await once.value(start)
        XCTAssertEqual(third, 42)
        XCTAssertEqual(attempts, 2, "a start that worked was run again")
    }

    /// Every caller waiting on a start that fails hears the failure; the next call starts afresh.
    func testCallersWaitingOnAFailingStartShareItsFailure() async throws {
        let once = StartOnce<Int>()
        var attempts = 0
        var gate: CheckedContinuation<Void, Never>?
        let failing: @MainActor () async throws -> Int = {
            attempts += 1
            await withCheckedContinuation { gate = $0 }
            throw Refused()
        }
        let first = Task { @MainActor in try await once.value(failing) }
        let second = Task { @MainActor in try await once.value(failing) }
        while gate == nil { await Task.yield() }
        for _ in 0..<10 { await Task.yield() }
        gate?.resume()
        let answers = [await first.result, await second.result]
        XCTAssertTrue(answers.allSatisfy { if case .failure = $0 { true } else { false } })
        XCTAssertEqual(attempts, 1, "two callers started twice")
        let recovered = try await once.value { 7 }
        XCTAssertEqual(recovered, 7)
    }
}

// MARK: - Doubles

/// The in-memory log, able to refuse every reply's save (nothing written) and to commit the next
/// reply and throw (a lost acknowledgement).
private actor RefusingReplies: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var refusing = false
    private var loseNext = false

    func refuse(_ on: Bool) { refusing = on }
    func loseNextReplyAcknowledgement() { loseNext = true }
    var acknowledgementStillToLose: Bool { loseNext }

    private func isReply(_ records: [Record]) -> Bool {
        records.contains { Turn(record: $0)?.role == .assistant }
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if refusing, isReply(records) { throw RecordDatabaseError.unavailable(underlying: Refused()) }
        let saved = try await base.save(records)
        if loseNext, isReply(records) {
            loseNext = false
            throw RecordDatabaseError.unavailable(underlying: Refused())
        }
        return saved
    }

}

private struct Refused: Error {}

/// A wait the test opens: whoever passes it waits until `open`.
private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var waiting: Bool { !waiters.isEmpty }

    func pass() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private let parked: @Sendable (TimeInterval) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

/// A lease whose clocks stand still, so it never lapses under a runner however long a step takes:
/// these suites are about the bridge, and a lease lapsing on a slow host would fail a reply's
/// append as displaced — nothing written — and read as the bridge's fault.
private func steadyLease(_ database: any RecordDatabase, _ device: DeviceID) -> PrimaryLease {
    let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    return PrimaryLease(database: database, device: device, endpoint: nil, probe: NoSocketProbe(),
                        now: { epoch }, monotonic: { 0 }, sleep: parked)
}

@MainActor
private func eventually(_ what: String, within seconds: TimeInterval = 10, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !(try await condition()) {
        guard Date() < deadline else {
            XCTFail("timed out waiting for \(what)")
            throw Refused()
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// The lease's two clocks, moved together by the test.
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var passed: TimeInterval = 1_000
    var elapsed: TimeInterval { lock.withLock { passed } }
    var wall: Date { Date(timeIntervalSince1970: 1_800_000_000 + elapsed) }
    func advance(_ seconds: TimeInterval) { lock.withLock { passed += seconds } }
}

private struct Confirms: LeaseProbe {
    func confirms(_ lease: Lease) async -> Bool { true }
}
// MARK: - Words given ahead: hand-backs, withdrawals and relaunches

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var value: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}

/// Reads get through and every save is refused: a lease call or a save that fails with the log readable.
private actor SavesRefused: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var refusing = false
    func refuse(_ on: Bool) { refusing = on }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if refusing { throw RecordDatabaseError.unavailable(underlying: Refused()) }
        return try await base.save(records)
    }
}

extension GuestBridgeTests {

    // Recipe 1, `.contended`: the lease is abandoned while acquire is stalled. The lease has
    // lapsed here, so the turn takes it first and does not renew it with its save.
    func testContendedHandBackThenThePassAsksOnce() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the phone's answer"), .reply("SECOND INPUT")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        let lease = PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                 now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        harness.adopt(lease)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        clock.advance(11)
        await db.stall(true)
        let nonce = harness.willSend("what time is it?")
        let marks = TurnMarks()
        let sending = Perf.$observer.withValue(marks.add) { Task { await harness.retry() } }
        try await eventually("answered ahead") { harness.replies[nonce] == "the phone's answer" }
        // The guest answers once the turn's look at the lease has failed, and the turn calls
        // `acquire()` only after that. Abandoned before the call, the lease is claimed by it as
        // new and nothing is contended.
        try await eventually("the turn asking for the lease") { !marks.tagged("lease.acquire.called").isEmpty }
        await lease.abandon()
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.last?.text, "what time is it?")
        XCTAssertEqual(harness.turns.last?.role, .person)
        await harness.answerPending()
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs.count, 2, "the guest was asked the same words again")
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi.", "what time is it?", "the phone's answer"])
        XCTAssertEqual(turns.last?.nonce, TurnRunner.replyNonce(for: [turns[2].ref]))
    }

    // Recipe 1 with the guest still on the words at the hand-back and when the pass asks.
    func testHandBackWhileTheGuestIsStillWritingThenThePassAsksOnce() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("SECOND INPUT")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        _ = try await hub.takeOver()
        harness.willSend("what time is it?")
        await harness.retry()
        try await eventually("the guest on the words") { guest.inputs.count == 2 }
        XCTAssertEqual(harness.turns.last?.role, .person)
        clock.advance(11)
        let done = Flag()
        let pass = Task { await harness.answerPending(); done.set() }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(done.value, "the pass returned while the guest was still writing")
        XCTAssertEqual(guest.inputs.count, 2)
        guest.finishHanging(with: "the phone's answer")
        try await eventually("the pass returned") { done.value }
        await pass.value
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs.count, 2)
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi.", "what time is it?", "the phone's answer"])
    }

    // Recipe 1 across a relaunch between the hand-back and the pass.
    func testHandBackThenRelaunchThenThePassAsksNothing() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the phone's answer")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        _ = try await hub.takeOver()
        let nonce = harness.willSend("what time is it?")
        await harness.retry()
        try await eventually("the guest done") { await harness.guest?.unsaved()[nonce] == "the phone's answer" }
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }

        let again = ScriptedGuest(home: home, script: [.reply("SECOND INPUT")])
        let (relaunched, _) = self.harness(db, again, defaults: defaults)
        relaunched.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                      now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await relaunched.refresh()
        clock.advance(11)
        await relaunched.answerPending()
        let turns = try await log(db)
        XCTAssertTrue(again.inputs.isEmpty, "the relaunch asked the guest again: \(again.inputs)")
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi.", "what time is it?", "the phone's answer"])
    }

    // Two messages, both answered ahead, both handed back; the hub never answers, the phone does.
    func testTwoMessagesHandedBackThenAnsweredHere() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("answer one"), .reply("answer two"), .reply("EXTRA")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        _ = try await hub.takeOver()
        await db.stall(true)
        let n1 = harness.willSend("first question")
        let n2 = harness.willSend("second question")
        let sending = Task { await harness.retry() }
        try await eventually("both answered ahead") { harness.replies[n1] == "answer one" && harness.replies[n2] == "answer two" }
        await db.stall(false)
        await sending.value
        clock.advance(11)
        await harness.answerPending()
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs.count, 3)
        // The log moved past the first message before this phone answered: its reply is not written.
        XCTAssertEqual(turns.suffix(3).map(\.text), ["first question", "second question", "answer two"])

        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let again = ScriptedGuest(home: home, script: [.reply("answer three"), .reply("EXTRA")])
        let (relaunched, bridge2) = self.harness(db, again, defaults: defaults)
        relaunched.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                      now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await relaunched.refresh()
        XCTAssertTrue(relaunched.replies.isEmpty, "a relaunch draws a reply the log moved past: \(relaunched.replies)")
        await relaunched.send("third question")
        await relaunched.refresh()
        let ledger = await bridge2.current
        XCTAssertEqual(ledger.early ?? [], [], "an input the log moved past is still kept")
        XCTAssertTrue(relaunched.replies.isEmpty, "still drawn after another whole turn: \(relaunched.replies)")
    }

    // Words taken back while on their way stop.
    func testWordsTakenBackWhileOnTheirWayStop() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .hangUnwritten, .reply("never"))
        let first = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(first)
        let second = Task { await bridge.hear("second", nonce: "n2", context: [], model: .sonnet) }
        try await Task.sleep(for: .milliseconds(50))
        await bridge.withdrawn(nonce: "n2")
        guest.finishHanging(with: "done")
        let heard = await second.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(heard)
        XCTAssertEqual(guest.inputs, ["first"])
    }

    // The same through the person's own withdrawal: the line stopped with the log readable,
    // the second message still waiting for the guest to finish the first.
    func testAPersonsWithdrawalWhileTheWordsWaitForTheGuest() async throws {
        let db = SavesRefused()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("to the withdrawn words"), .reply("EXTRA")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.refuse(true)
        harness.willSend("first")
        let n2 = harness.willSend("second")
        await harness.retry()
        XCTAssertEqual(guest.inputs, ["hello", "first"])
        let took = await harness.withdraw(n2)
        XCTAssertTrue(took, "the withdrawal was refused")
        XCTAssertEqual(harness.owed.map(\.text), ["first"])
        guest.finishHanging(with: "first's answer")
        try await Task.sleep(for: .milliseconds(300))
        let ledger = await bridge.current
        await harness.refresh()
        XCTAssertEqual(guest.inputs, ["hello", "first"], "words the person took back were given to the guest after")
        XCTAssertFalse((ledger.early ?? []).contains { $0.person == n2 }, "the ledger keeps an input for words no turn will carry")
    }

    /// The guest has begun on the first of two words on the line, ahead of its turn, and is
    /// writing; iCloud refuses the save.
    private func givenAheadWhileWriting() async throws -> (Harness, GuestBridge, ScriptedGuest, first: String, second: String) {
        let db = SavesRefused()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangWriting("Half of"), .reply("EXTRA")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.refuse(true)
        let first = harness.willSend("first")
        let second = harness.willSend("second")
        await harness.retry()
        try await eventually("the guest writing the first") { harness.writing == "Half of" }
        return (harness, bridge, guest, first, second)
    }

    // A cancel is a promise that the words are never sent: words the guest has begun on are
    // not cancelled, and the words behind them, which it has not, are.
    func testWordsTheGuestHasAreNotCancelledAndWordsItHasNotAre() async throws {
        let (harness, bridge, guest, first, second) = try await givenAheadWhileWriting()
        XCTAssertTrue(harness.canWithdraw(first), "the words cannot be edited either")
        XCTAssertFalse(harness.canCancel(first), "a cancel is offered for words the guest has")
        XCTAssertNotEqual(harness.margin(first), .cancel)
        let cancelled = await harness.withdraw(first, unsent: true)
        XCTAssertFalse(cancelled, "words the guest has were cancelled")
        XCTAssertEqual(harness.owed.map(\.text), ["first", "second"])
        let recorded = await bridge.claim(nonce: first)
        XCTAssertFalse(recorded, "the bridge gave up words it has an input recorded for")

        XCTAssertTrue(harness.canCancel(second))
        let took = await harness.withdraw(second, unsent: true)
        XCTAssertTrue(took, "words the guest never had were not cancelled")
        guest.finishHanging(with: "first's answer")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(guest.inputs, ["hello", "first"], "cancelled words were given to the guest")
    }

    // A claim stands between the words and the guest: once the bridge has said they are taken
    // back, a hear of them sends nothing, and a claim handed back lets them go again.
    func testAClaimedInputIsNeverGivenAndAnUnclaimedOneIs() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .reply("one"), .reply("two"))
        let claimed = await bridge.claim(nonce: "n1")
        XCTAssertTrue(claimed)
        let twice = await bridge.claim(nonce: "n1")
        XCTAssertFalse(twice, "words already claimed were claimed again, so the second's hand-back would free them")
        let heard = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        XCTAssertFalse(heard, "claimed words were given to the guest")
        let again = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        XCTAssertFalse(again, "claimed words were given at the hear after a refused one")
        let other = await bridge.claim(nonce: "n2")
        XCTAssertTrue(other)
        await bridge.unclaim(nonce: "n2")
        let given = await bridge.hear("second", nonce: "n2", context: [], model: .sonnet)
        XCTAssertTrue(given, "words whose claim was handed back were not given")
        XCTAssertEqual(guest.inputs, ["second"])
        let late = await bridge.claim(nonce: "n2")
        XCTAssertFalse(late, "words the guest was given were claimed")
    }

    // A claim's hand-back frees only its own claim: words a withdrawal took stay taken, whatever
    // a cancel that claimed them alongside it and came to nothing hands back.
    func testAHandBackLeavesWordsAWithdrawalTookTaken() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .reply("one"))
        let claimed = await bridge.claim(nonce: "n1")
        XCTAssertTrue(claimed)
        await bridge.withdrawn(nonce: "n1")
        await bridge.unclaim(nonce: "n1")
        let heard = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        XCTAssertFalse(heard, "words a withdrawal took were given after a claim's hand-back")
        XCTAssertTrue(guest.inputs.isEmpty)
    }

    // What the guest goes on writing for words taken back while it writes is not drawn.
    func testWhatTheGuestWritesForWordsTakenBackIsNotDrawn() async throws {
        let (harness, _, guest, first, _) = try await givenAheadWhileWriting()
        let took = await harness.withdraw(first)
        XCTAssertTrue(took, "the edit was refused")
        XCTAssertNil(harness.writing, "the words taken back are still drawn being answered")
        guest.writeMore(" a reply")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(harness.writing, "what the guest wrote after the words were taken back is drawn")
        guest.finishHanging(with: "first's answer")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(harness.replies[first], "the reply to words taken back is drawn")
        XCTAssertNil(harness.writing, "the end of the guest's turn on words taken back is drawn")
    }

    // Coverage: the phone's guest answered ahead, the hub answered the turn under the same nonce.
    private func hubReplyCoverage(heardAhead: Bool) async throws -> (told: String, counted: Bool) {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply(heardAhead ? "the phone's answer" : "ok"), .reply("ok"))
        if heardAhead {
            let heard = await bridge.hear("what time is it?", nonce: "n1", context: [], model: .sonnet)
            XCTAssertTrue(heard)
            try await eventually("the answer") { await bridge.unsaved()["n1"] == "the phone's answer" }
        }
        let person = try await TurnLog(database: db).writer(for: phone).append(.person, "what time is it?", parents: [], nonce: "n1")
        let hubs = try await TurnLog(database: db).writer(for: DeviceID("hub"))
            .append(.assistant, "the hub's answer", parents: [person.ref], nonce: TurnRunner.replyNonce(for: [person.ref]))
        // The limb write's acknowledgement was lost, so the words are still on the line: sent again.
        let result = try await runner.run("what time is it?", model: .sonnet, nonce: "n1", known: try await log(db))
        XCTAssertEqual(result.assistant.text, "the hub's answer")
        let counted = await bridge.current.seen.contains(hubs.ref)
        _ = try await runner.run("thanks", model: .sonnet)
        return (guest.inputs.last ?? "", counted)
    }

    func testControl_NoWordsAheadTheHubsReplyIsTold() async throws {
        let (told, counted) = try await hubReplyCoverage(heardAhead: false)
        XCTAssertFalse(counted)
        XCTAssertTrue(told.contains("the hub's answer"), told)
    }

    func testWordsAheadTheHubsReplyIsTold() async throws {
        let (told, counted) = try await hubReplyCoverage(heardAhead: true)
        XCTAssertFalse(counted, "the hub's reply is counted seen though the guest was never told it")
        XCTAssertTrue(told.contains("the hub's answer"), told)
    }

    // A hear that was not cancelled, following one that was.
    func testAHearFollowingACancelledOne() async throws {
        let db = InMemoryRecordDatabase()
        let (_, bridge, guest) = try await launch(db, .hangUnwritten, .reply("later"))
        _ = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        let owner = Task { await bridge.hear("second", nonce: "n2", context: [], model: .sonnet) }
        try await Task.sleep(for: .milliseconds(50))
        owner.cancel()
        let follower = Task { await bridge.hear("second", nonce: "n2", context: [], model: .sonnet) }
        try await Task.sleep(for: .milliseconds(50))
        guest.finishHanging(with: "done")
        _ = await owner.value
        let b = await follower.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(b, "a hear nobody cancelled was told the words were not begun")
    }

    // The answer-side bind: an Early mid-flight, a hear waiting on the slot, a cancelled hear.
    func testAnAnswerForAnEarlyStillInFlightReal() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hangUnwritten, .reply("SECOND"))
        let heard = await bridge.hear("q", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(heard)
        _ = try await TurnLog(database: db).writer(for: phone).append(.person, "q", parents: [], nonce: "n1")
        let done = Flag()
        let pass = Task { let turn = try await runner.answerPending(model: .sonnet); done.set(); return turn }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(guest.inputs, ["q"])
        guest.finishHanging(with: "A")
        try await eventually("the pass returned") { done.value }
        _ = try await pass.value
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs, ["q"])
        XCTAssertEqual(turns.map(\.text), ["q", "A"])
    }

    func testAnAnswerWhileItsHearWaitsForTheSlot() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hangUnwritten, .reply("B"), .reply("EXTRA"))
        _ = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        let waiting = Task { await bridge.hear("second", nonce: "n2", context: [], model: .sonnet) }
        try await Task.sleep(for: .milliseconds(50))
        _ = try await TurnLog(database: db).writer(for: phone).append(.person, "second", parents: [], nonce: "n2")
        let done = Flag()
        let pass = Task { let turn = try await runner.answerPending(model: .sonnet); done.set(); return turn }
        try await Task.sleep(for: .milliseconds(150))
        guest.finishHanging(with: "A")
        try await eventually("the pass returned") { done.value }
        _ = try await pass.value
        _ = await waiting.value
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs, ["first", "second"])
        XCTAssertEqual(turns.map(\.text), ["second", "B"])
    }

    func testAnAnswerWhileItsHearWaitsForTheSlotAndIsCancelled() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .hangUnwritten, .reply("B"), .reply("EXTRA"))
        _ = await bridge.hear("first", nonce: "n1", context: [], model: .sonnet)
        let waiting = Task { await bridge.hear("second", nonce: "n2", context: [], model: .sonnet) }
        try await Task.sleep(for: .milliseconds(50))
        _ = try await TurnLog(database: db).writer(for: phone).append(.person, "second", parents: [], nonce: "n2")
        let done = Flag()
        let pass = Task { let turn = try await runner.answerPending(model: .sonnet); done.set(); return turn }
        try await Task.sleep(for: .milliseconds(150))
        waiting.cancel()
        guest.finishHanging(with: "A")
        try await eventually("the pass returned") { done.value }
        _ = try await pass.value
        _ = await waiting.value
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs, ["first", "second"])
        XCTAssertEqual(turns.map(\.text), ["second", "B"])
        // And the slot is free: another turn goes through.
        let more = await bridge.hear("third", nonce: "n3", context: turns, model: .sonnet)
        XCTAssertTrue(more)
    }

    // Recipe 4 through the harness: a plain answer whose reply save was refused, a relaunch
    // with the words still on the line and iCloud away, then iCloud back.
    func testAnOwedPlainReplyAcrossARelaunchInAnOutage() async throws {
        let db = Outage()
        let defaults = makeDefaults()
        let guest = ScriptedGuest(home: home, script: [.reply("Berlin."), .reply("EXTRA")])
        let (first, _) = harness(db, guest, defaults: defaults)
        await db.refuseReplies(true)
        let n1 = first.willSend("and Germany?")
        await first.retry()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        XCTAssertEqual(guest.inputs, ["and Germany?"])

        let again = ScriptedGuest(home: home, script: [.reply("AGAIN")])
        let (second, bridge) = harness(db, again, defaults: defaults)
        let pending = await bridge.current.pending
        XCTAssertEqual(pending?.state, .answered)
        XCTAssertNil(pending?.person)
        XCTAssertTrue(second.willSend("and Germany?", nonce: n1))
        await db.away(true)
        await second.retry()
        XCTAssertTrue(again.inputs.isEmpty)
        await db.away(false)
        await db.refuseReplies(false)
        await second.retry()
        let turns = try await log(db)
        XCTAssertTrue(again.inputs.isEmpty)
        XCTAssertEqual(turns.map(\.text), ["and Germany?", "Berlin."])
        XCTAssertTrue(second.owed.isEmpty)
    }

    // A cold launch on a phone that answered, the guest still coming up, the hub holding the lease.
    func testAColdLaunchWithTheGuestComingUpAndTheHubHolding() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        _ = try await hub.takeOver()
        let guest = ScriptedGuest(home: home, script: [.reply("never")])
        guest.holdReady()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await harness.refresh()
        await harness.send("share this link")
        XCTAssertEqual(harness.turns.last?.text, "share this link")
        guest.releaseReady()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(guest.inputs.isEmpty, "the guest was given a turn the hub answers, after the lease said so: \(guest.inputs)")
    }

    // The same warm: the runner standing, the hub taking the lease between two turns.
    func testAWarmPhoneWithTheGuestComingUpAndTheHubHolding() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("never")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        _ = try await hub.takeOver()
        guest.holdReady()
        await harness.send("share this link")
        XCTAssertEqual(harness.turns.last?.text, "share this link")
        guest.releaseReady()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(guest.inputs, ["hello"], "the guest was given a turn the hub answers, after the lease said so")
    }

    // The ordinary hand-back: two messages in a row, the first answered ahead, the hub answers once.
    func testTwoMessagesHandedBackTheHubAnswersARelaunchDrawsNothingOfItsOwn() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("answer one"), .reply("answer two")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: Confirms(), sleep: parked)
        _ = try await hub.takeOver()
        await db.stall(true)
        let n1 = harness.willSend("first question")
        harness.willSend("second question")
        let sending = Task { await harness.retry() }
        try await eventually("the first answered ahead") { harness.replies[n1] == "answer one" }
        await db.stall(false)
        await sending.value
        XCTAssertEqual(harness.turns.suffix(2).map(\.text), ["first question", "second question"])
        try await write(db, .assistant, "the hub's one answer to both", device: "hub")
        await harness.refresh()
        XCTAssertTrue(harness.replies.isEmpty)
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }

        let again = ScriptedGuest(home: home, script: [.reply("EXTRA")])
        let (relaunched, _) = self.harness(db, again, defaults: defaults)
        relaunched.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: Confirms(), sleep: parked))
        await relaunched.refresh()
        await relaunched.answerPending()
        await relaunched.refresh()
        XCTAssertTrue(relaunched.replies.isEmpty, "the phone draws its own guest's reply beside the hub's, for good: \(relaunched.replies)")
    }
}

extension GuestBridgeTests {

    // A sign-out with a second message still waiting for the guest to finish the first.
    func testASignOutWithWordsWaitingForTheGuest() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("AFTER SIGN-OUT")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.stall(true)
        harness.willSend("first")
        harness.willSend("second")
        let sending = Task { await harness.retry() }
        try await eventually("the first with the guest") { guest.inputs.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        await harness.forget()
        guest.finishHanging(with: "late")
        await db.stall(false)
        await sending.value
        try await Task.sleep(for: .milliseconds(300))
        let ledger = await bridge.current
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs, ["hello", "first"])
        XCTAssertNil(ledger.early)
        XCTAssertNil(ledger.pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
        XCTAssertNil(defaults.string(forKey: "topo.harness.standing"))
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi."])
        XCTAssertTrue(harness.replies.isEmpty)
    }

    // A demotion in the same place.
    func testADemotionWithWordsWaitingForTheGuest() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("AFTER DEMOTION")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.stall(true)
        harness.willSend("first")
        harness.willSend("second")
        let sending = Task { await harness.retry() }
        try await eventually("the first with the guest") { guest.inputs.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        let demoting = Task { await harness.becomeClient() }
        try await Task.sleep(for: .milliseconds(100))
        await db.stall(false)
        await demoting.value
        await sending.value
        guest.finishHanging(with: "late")
        try await Task.sleep(for: .milliseconds(300))
        let ledger = await bridge.current
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs, ["hello", "first"])
        XCTAssertNil(ledger.early)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the demotion")
        XCTAssertNil(defaults.string(forKey: "topo.harness.standing"))
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi.", "first", "second"])
        XCTAssertTrue(harness.replies.isEmpty)
    }
}

/// Commits the next save that carries a person's turn and then fails it: a lost acknowledgement.
private actor LostAck: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var loseNextPerson = false
    func loseNextPersonAcknowledgement() { loseNextPerson = true }
    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        let saved = try await base.save(records)
        if loseNextPerson, records.contains(where: { Turn(record: $0)?.role == .person }) {
            loseNextPerson = false
            throw RecordDatabaseError.unavailable(underlying: Refused())
        }
        return saved
    }
}

extension GuestBridgeTests {

    // Coverage through the harness: the limb write's acknowledgement is lost, the hub answers
    // the turn and goes, the stopped line is sent again.
    func testALostAcknowledgementOnTheLimbWriteThenTheHubAnswers() async throws {
        let db = LostAck()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the phone's answer"), .reply("ok"), .reply("EXTRA")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        _ = try await hub.takeOver()
        await db.loseNextPersonAcknowledgement()
        let nonce = harness.willSend("what time is it?")
        await harness.retry()
        try await eventually("the guest done") { await harness.guest?.unsaved()[nonce] == "the phone's answer" }
        let before = try await log(db)
        XCTAssertEqual(harness.owed.map(\.nonce), [nonce], "the line did not stop on the lost acknowledgement")
        let person = try XCTUnwrap(before.last { $0.role == .person && $0.nonce == nonce })
        let hubs = try await TurnLog(database: db).writer(for: DeviceID("hub"))
            .append(.assistant, "the hub's answer", parents: [person.ref], nonce: TurnRunner.replyNonce(for: [person.ref]))
        clock.advance(11)
        await harness.refresh()
        await harness.retry()
        let ledger = await bridge.current
        let counted = ledger.seen.contains(hubs.ref)
        XCTAssertEqual(harness.turns.last?.text, "the hub's answer")
        await harness.send("thanks")
        let told = guest.inputs.last ?? ""
        XCTAssertFalse(counted, "the hub's reply is counted seen though the guest was never told it")
        XCTAssertTrue(told.contains("the hub's answer"), "the guest is never told the reply the log holds: \(told)")
    }

    // `.contended` with three on the line: what order the guest is given them in.
    func testContendedWithThreeOnTheLine() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("r-a"), .reply("r-b"), .reply("r-c"), .reply("r-d")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        let lease = PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(), sleep: parked)
        harness.adopt(lease)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.stall(true)
        harness.willSend("X")
        harness.willSend("E")
        harness.willSend("F")
        let sending = Task { await harness.retry() }
        try await eventually("X with the guest") { guest.inputs.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        await lease.abandon()
        await db.stall(false)
        try await Task.sleep(for: .milliseconds(300))
        guest.finishHanging(with: "rX")
        let done = Flag()
        Task { await sending.value; done.set() }
        try await eventually("the line drained") { done.value }
        try await Task.sleep(for: .milliseconds(300))
        await harness.answerPending()
        await harness.refresh()
        let order = guest.inputs.dropFirst().map { String($0.split(separator: "\n").last ?? "") }
        XCTAssertEqual(order, ["X", "E", "F"], "the guest was given the line out of order")
    }
}

extension GuestBridgeTests {
    // A ledger written by hand: `pending` empty with a
    // bound input still in `early` (what a `record(nil)` with no `promote` after it leaves), then a bind.
    func testABindAfterPromoteHasMovedTheList() async throws {
        let db = InMemoryRecordDatabase()
        let ref1 = TurnRef(device: phone, sequence: 1)
        var ledger = GuestLedger()
        ledger.session = "S1"
        let boundX = GuestLedger.Pending(input: "input-x", nonce: "reply-x", parents: [ref1], answering: [ref1],
                                         covers: Coverage([ref1]), session: "S1", sentAt: Date(), state: .answered,
                                         text: "x's answer", person: "nx", said: ["nx"])
        ledger.early = [
            GuestLedger.Early(person: "nx", input: "input-x", covers: Coverage(), session: "S1", sentAt: Date(),
                              state: .answered, text: "x's answer", bound: boundX),
            GuestLedger.Early(person: "nz", input: "input-z", covers: Coverage(), session: "S1", sentAt: Date(),
                              state: .answered, text: "z's answer", bound: nil),
        ]
        try ledger.save(ledgerFile)
        let (_, bridge, _) = try await launch(db)
        let personX = Turn(ref: ref1, parents: [], role: .person, text: "x", at: Date(), nonce: "nx")
        await bridge.bind(nonce: "nx", person: personX, reply: "reply-x")
        let after = await bridge.current
        XCTAssertNil(after.early?.first { $0.person == "nz" }?.bound, "the other input was bound to this turn's record")
    }
}

// MARK: - Words given ahead: demotion, kept replies and coverage of the log moved past

extension GuestBridgeTests {

    // (d) A demotion with a second message parked behind the first's guest turn. `becomeClient()` moves the
    // harness's login and then reads and writes the log before it reaches `brain.forget()`; the
    // guest finishes the first inside that window.
    func testADemotionStillSavingGivesTheGuestTheWordsThatWereWaiting() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("AFTER DEMOTION")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.stall(true)
        harness.willSend("first")
        harness.willSend("second")
        let sending = Task { await harness.retry() }
        try await eventually("the first with the guest") { guest.inputs.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        let demoting = Task { await harness.becomeClient() }
        try await Task.sleep(for: .milliseconds(100))
        // The demotion is under way, its writes of the line still out. The guest finishes the first.
        guest.finishHanging(with: "late")
        try await Task.sleep(for: .milliseconds(300))
        let during = guest.inputs
        let written = FileManager.default.fileExists(atPath: ledgerFile.path)
            ? (try? GuestLedger.load(ledgerFile))?.early?.map(\.person).count ?? 0 : 0
        await db.stall(false)
        await demoting.value
        await sending.value
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(during, ["hello", "first"], "words from before the demotion were given to the guest after it began")
        XCTAssertLessThanOrEqual(written, 1, "an input for words from before the demotion was recorded on disk after it began")
        XCTAssertTrue(harness.replies.isEmpty, "the demoted screen draws a reply its guest made after the demotion: \(harness.replies.values.sorted())")
    }

    // (d) The same with no runner yet: the launch's own giving (`reach`), the guest still coming up.
    func testADemotionStillSavingGivesTheGuestTheWordsALaunchWasGiving() async throws {
        let db = Outage()
        let defaults = try await aPhoneThatAnswered(db)
        let guest = ScriptedGuest(home: home, script: [.reply("AFTER DEMOTION")])
        guest.holdReady()
        let (harness, _) = harness(db, guest, defaults: defaults)
        await harness.refresh()
        await db.stall(true)
        harness.willSend("from before the demotion")
        let sending = Task { await harness.retry() }
        try await eventually("the guest asked for") { guest.readyHeld }
        let demoting = Task { await harness.becomeClient() }
        try await Task.sleep(for: .milliseconds(100))
        guest.releaseReady()
        try await Task.sleep(for: .milliseconds(300))
        let during = guest.inputs
        await db.stall(false)
        await demoting.value
        await sending.value
        XCTAssertEqual(during, [], "words from before the demotion were given to the guest after it began")
    }

    // (a) A reply kept after its batch failed (`replyFailed`, kept), then a limb's turn continuing
    // the person's turn: the bridge still owes the reply and the next pass writes it.
    func testAKeptReplyStaysDrawnWhenALimbsTurnContinuesItsTurn() async throws {
        let db = RefusingReplies()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris."), .reply("Noted.")])
        let (harness, bridge) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.refuse(true)
        let nonce = harness.willSend("capital of France?")
        await harness.retry()
        XCTAssertEqual(harness.replies[nonce], "Paris.", "control: the kept reply is drawn")
        try await write(db, .person, "and from the watch", device: "watch-1")
        await harness.refresh()
        let owed = await bridge.owed()
        XCTAssertEqual(owed?.text, "Paris.", "control: the bridge still owes the reply")
        XCTAssertEqual(harness.replies[nonce], "Paris.", "a reply this phone still owes the log left the screen")
        await db.refuse(false)
        await harness.answerPending()
        let turns = try await log(db)
        XCTAssertTrue(turns.map(\.text).contains("Paris."), "control: this phone wrote the reply: \(turns.map(\.text))")
    }

    // (a) The same reply, and the only child of its turn is this phone's own next message, written
    // as a limb's because a hub took the lease meanwhile.
    func testAKeptReplyStaysDrawnWhenThisPhonesNextTurnGoesToTheHub() async throws {
        let db = RefusingReplies()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris."), .reply("the phone's second"), .reply("EXTRA")])
        let defaults = makeDefaults()
        let (harness, bridge) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.refresh()
        await harness.answerPending()
        await db.refuse(true)
        let first = harness.willSend("capital of France?")
        await harness.retry()
        XCTAssertEqual(harness.replies[first], "Paris.", "control: the kept reply is drawn")
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        await harness.send("and Germany?")
        XCTAssertEqual(harness.turns.map(\.text), ["capital of France?", "and Germany?"])
        let owed = await bridge.owed()
        XCTAssertEqual(owed?.text, "Paris.", "control: the bridge still owes the first reply")
        XCTAssertEqual(harness.replies[first], "Paris.", "a reply this phone still owes the log left the screen")
        await db.refuse(false)
        clock.advance(11)
        await harness.answerPending()
        let turns = try await log(db)
        XCTAssertTrue(turns.map(\.text).contains("Paris."), "control: this phone wrote the reply: \(turns.map(\.text))")
    }

    // (b) `movePast` on the heard fast path: the input the log moved past went to a session the
    // guest has since left, so the session that answers was never given its words.
    func testWordsGivenToASessionTheGuestLeftAreNotCountedSeenWhenTheLogMovesPastThem() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .reply("answer two"), .reply("ok"))
        let one = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(one)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        // The resume fails: the next process is a fresh session, which knows none of the first.
        guest.startFresh()
        let two = await bridge.hear("second question", nonce: "n2", context: [], model: .sonnet)
        XCTAssertTrue(two)
        try await eventually("the second answer") { await bridge.unsaved()["n2"] == "answer two" }
        XCTAssertEqual(guest.inputs, ["first question", "second question"])
        // Both reach the log as a limb's turns, and then this phone answers the head.
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await writer.append(.person, "second question", parents: [p1.ref], nonce: "n2")
        _ = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(guest.inputs.count, 2)
        let ledger = await bridge.current
        XCTAssertFalse(ledger.seen.contains(p1.ref), "a turn only a session the guest left was given is counted seen (after the heard path)")
        _ = try await runner.run("thanks", model: .sonnet)
        let told = guest.inputs.last ?? ""
        XCTAssertTrue(told.contains("first question"), "the session that answers is never told a turn of the log: \(told)")
    }

    // (b) What an input the log moved past told the guest, when the request that found it so is
    // then refused by a guest not ready: the next attempt.
    func testAnInputTheLogMovedPastIsNotToldAgainAfterAGuestNotReady() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .reply("answer two"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        guest.refuse("the userland is still downloading")
        do {
            _ = try await runner.answerPending(model: .sonnet)
            XCTFail("answered by a guest that was not ready")
        } catch {}
        guest.refuse(nil)
        _ = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(guest.inputs.last, "second question", "words the guest was given as an input are told to it again")
    }
}

// MARK: - Words given ahead: a demotion under way, and inputs never received

private actor SlowSaves: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    func hold(_ on: Bool) {
        holding = on
        guard !on else { return }
        held.forEach { $0.resume() }
        held = []
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if holding { await withCheckedContinuation { held.append($0) } }
        return try await base.save(records)
    }
}

extension GuestBridgeTests {

    private enum Meanwhile { case nothing, theLoopMidPass, aSend }

    /// A phone that is the one answering, its guest still writing the reply to a first message
    /// whose turn is saved, and a second message parked behind that turn in the bridge. Another
    /// device takes over; this phone has asked the lease nothing since, so its runner still
    /// stands `mine`. iCloud turns slow to take a write, the demotion begins and waits on its
    /// write of the line, and the guest finishes the first inside that wait (`becomeClient()` has
    /// told the bridge to stop the second, and it does). Then `meanwhile` happens on the main
    /// actor, with the demotion still waiting.
    private func aDemotionWaitingOnItsWrites(_ meanwhile: Meanwhile) async throws
        -> (during: [String], standing: String?, ledgerOnDisk: Bool, replies: [String: String]) {
        let db = SlowSaves()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("AFTER DEMOTION"), .reply("AFTER DEMOTION 2")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let first = harness.willSend("first")
        let sending = Task { await harness.retry() }
        try await eventually("the first saved, and with the guest") { guest.inputs.count == 2 && harness.said(first) }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { XCTFail("the hub did not take the lease"); throw Refused() }
        harness.willSend("second")
        let sendingSecond = Task { await harness.retry() }
        try await Task.sleep(for: .milliseconds(100))
        await db.hold(true)
        // The chat's answering loop is in a pass begun before the demotion: the memory's sync
        // (`onPass`, `memory.sync()` in the app) is out.
        let gate = Gate()
        var looping: Task<Void, Never>?
        if meanwhile == .theLoopMidPass {
            harness.onPass = { await gate.pass() }
            looping = Task { await harness.answering(every: .seconds(5)) }
            try await eventually("the loop mid-pass") { await gate.waiting }
        }
        let demoting = Task { await harness.becomeClient() }
        try await Task.sleep(for: .milliseconds(100))
        guest.finishHanging(with: "late")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(guest.inputs, ["hello", "first"], "control: the bridge stopped the second when the demotion began")
        var typing: Task<Void, Never>?
        switch meanwhile {
        case .nothing: break
        case .theLoopMidPass: await gate.open()
        case .aSend: typing = Task { await harness.send("typed while the demotion waits") }
        }
        try await Task.sleep(for: .milliseconds(500))
        let during = guest.inputs
        await db.hold(false)
        await demoting.value
        await sending.value
        await sendingSecond.value
        await looping?.value
        await typing?.value
        try await Task.sleep(for: .milliseconds(300))
        return (during, defaults.string(forKey: "topo.harness.standing"),
                FileManager.default.fileExists(atPath: ledgerFile.path), harness.replies)
    }

    /// Control: with nothing else on the main actor the fourth pass's fix holds.
    func testADemotionWaitingOnItsWritesGivesTheGuestNothing() async throws {
        let after = try await aDemotionWaitingOnItsWrites(.nothing)
        XCTAssertEqual(after.during, ["hello", "first"])
        XCTAssertNil(after.standing)
        XCTAssertFalse(after.ledgerOnDisk)
        XCTAssertTrue(after.replies.isEmpty)
    }

    /// A. `becomeClient()` moves `login` first and keeps `runner` and `pending` live across its awaits,
    /// and sets `busy = false` before its writes. The answering loop checks `login` only after
    /// `retryStoppedLine` (Harness.swift:1053-1054), so a pass begun before the demotion drains
    /// the line under the new login: `hearLine()` gives the guest what `stopHearing` stopped.
    func testADemotionWithTheLoopMidPassGivesTheGuestNoneOfTheLine() async throws {
        let after = try await aDemotionWaitingOnItsWrites(.theLoopMidPass)
        XCTAssertEqual(after.during, ["hello", "first"], "words from before the demotion were given to the guest after it began")
        XCTAssertNil(after.standing, "a standing was kept after the demotion")
        XCTAssertFalse(after.ledgerOnDisk, "a ledger was written after the demotion")
        XCTAssertTrue(after.replies.isEmpty, "the demoted screen draws a reply: \(after.replies)")
    }

    /// A, by the other door: anything that calls `drain()` while the demotion waits — the
    /// composer, a widget cue's `retry()`.
    func testASendWhileTheDemotionWaitsGivesTheGuestNoneOfTheLine() async throws {
        let after = try await aDemotionWaitingOnItsWrites(.aSend)
        XCTAssertFalse(after.during.contains { $0.hasSuffix("second") }, "words from before the demotion were given to the guest after it began: \(after.during)")
        XCTAssertEqual(after.during, ["hello", "first"], "the guest was given words while the demotion waited: \(after.during)")
        XCTAssertNil(after.standing, "a standing was kept after the demotion")
        XCTAssertFalse(after.ledgerOnDisk, "a ledger was written after the demotion")
    }

    /// B. `passed(in:)` on the asked path: the Earlies leave the ledger with `record(Pending…)`
    /// (GuestBridge.swift:465-466), and what they told rides on that record's `covers`. An input
    /// then never received is cleared with everything it carried (`record(nil)`, :544, :478,
    /// :399), so the turn the guest was given as its own input is told to it again.
    func testAnInputTheLogMovedPastIsNotToldAgainWhenTheNextInputIsNeverReceived() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"),
                                                       .notReceived("the process went before it read the input"),
                                                       .reply("answer two"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        do {
            _ = try await runner.answerPending(model: .sonnet)
            XCTFail("answered by a guest that never received the input")
        } catch {}
        XCTAssertEqual(guest.inputs.last, "second question", "control: the input that was not received did not tell the words again")
        let kept = await bridge.current
        XCTAssertEqual(kept.early?.map(\.person) ?? [], ["n1"], "the input the log moved past left the ledger with an input the guest never received")
        _ = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(guest.inputs.last, "second question", "words the guest was given as an input are told to it again")
    }

    /// The same with the guest's session unchanged and the turn that follows said on this phone.
    func testWordsAHubAnsweredAreNotToldAgainWhenTheNextInputIsNeverReceived() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"),
                                                       .notReceived("the process went before it read the input"),
                                                       .reply("answer two"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        // The turn reaches the log as a limb's and a hub answers it.
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("hub"))
            .append(.assistant, "the hub's answer", parents: [p1.ref], nonce: TurnRunner.replyNonce(for: [p1.ref]))
        _ = try? await runner.run("second question", model: .sonnet, nonce: "n2")
        _ = try await runner.answerPending(model: .sonnet)
        XCTAssertEqual(guest.inputs.count, 3, "the second question was not asked again after it was never received")
        let told = guest.inputs.last ?? ""
        XCTAssertTrue(told.contains("second question"), told)
        XCTAssertFalse(told.contains("Them: first question"), "words the guest was given as an input are told to it again as another device's: \(told)")
    }

    /// A phone that was the one answering is told, mid-reply, that another device took the
    /// lease: its guest is given nothing of the next message ahead.
    func testAPhoneDisplacedMidReplyGivesItsGuestNothingOfTheNextMessageAhead() async throws {
        let db = InMemoryRecordDatabase()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("THE PHONE'S SECOND")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let first = harness.willSend("first")
        let sending = Task { await harness.retry() }
        try await eventually("the first saved, and with the guest") { guest.inputs.count == 2 && harness.said(first) }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        guest.finishHanging(with: "the phone's first")
        await sending.value
        XCTAssertEqual(harness.error, "Another device took over mid-reply. Your words are in the log.", "control: the reply was displaced")
        await harness.send("second")
        XCTAssertEqual(harness.turns.last?.text, "second", "control: the second went to the log as a limb's")
        XCTAssertEqual(guest.inputs, ["hello", "first"], "a phone told it was displaced gave its guest the next message")
    }
}

extension GuestBridgeTests {
    /// A, with natural timing and no gate: the fourth pass's recipe (d) — every call to iCloud
    /// stalled, two messages, the guest finishing the first inside the demotion — with the chat's
    /// answering loop simply running and the other device's takeover in the log. The phone's own
    /// stalled lease call answers first here, so the guest is given nothing more; the loop's pass
    /// still drains the line under the new login, and its run keeps a standing after the demotion.
    func testADemotionInAStallWithTheLoopRunning() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("AFTER DEMOTION"), .reply("AFTER DEMOTION 2")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        _ = try await hub.takeOver()
        await db.stall(true)
        harness.willSend("first")
        harness.willSend("second")
        let sending = Task { await harness.retry() }
        try await eventually("the first with the guest") { guest.inputs.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        let looping = Task { await harness.answering(every: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        let demoting = Task { await harness.becomeClient() }
        try await Task.sleep(for: .milliseconds(100))
        guest.finishHanging(with: "late")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(guest.inputs, ["hello", "first"], "control: nothing more while everything is stalled")
        await db.stall(false)
        try await Task.sleep(for: .milliseconds(500))
        let during = guest.inputs
        await demoting.value
        await sending.value
        await looping.value
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(during, ["hello", "first"], "words from before the demotion were given to the guest after it began")
        XCTAssertNil(defaults.string(forKey: "topo.harness.standing"), "a standing was kept after the demotion")
    }

    /// The person's turn is saved and its acknowledgement lost, so the line stops with the
    /// guest's reply drawn; a limb's turn then continues that turn and this phone's pass answers
    /// it. The stopped line sent again finds its turn moved past: the guest is not asked again,
    /// no second answer is written, and the line is settled.
    func testAStoppedLineSentAgainAfterTheLogMovedPastItsTurnAsksNothing() async throws {
        let db = LostAck()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the phone's answer"), .reply("to the watch"), .reply("ASKED AGAIN")])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.loseNextPersonAcknowledgement()
        let nonce = harness.willSend("what time is it?")
        await harness.retry()
        try await eventually("the guest done") { await harness.guest?.unsaved()[nonce] == "the phone's answer" }
        XCTAssertEqual(harness.owed.map(\.nonce), [nonce], "control: the line stopped on the lost acknowledgement")
        XCTAssertEqual(harness.replies[nonce], "the phone's answer", "control: the reply is drawn")
        try await write(db, .person, "and tomorrow?", device: "watch-1")
        await harness.refresh()
        await harness.answerPending()
        XCTAssertEqual(guest.inputs.last, "and tomorrow?", "control: the pass answered the limb's turn, telling nothing again")
        await harness.retry()
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs.filter { $0.contains("what time is it?") }.count, 1, "the guest was given the same words twice: \(guest.inputs)")
        XCTAssertFalse(turns.map(\.text).contains("ASKED AGAIN"), "a second answer to the words was written: \(turns.map(\.text))")
        XCTAssertEqual(turns.suffix(3).map(\.text), ["what time is it?", "and tomorrow?", "to the watch"])
        XCTAssertFalse(harness.hasWaiting, "the line still holds a turn the log has")
        XCTAssertTrue(harness.replies.isEmpty)
        XCTAssertNil(harness.failure)
    }
}

// MARK: - Words given ahead: a retry racing its own earlier save, and a demotion racing a launch

private actor TurnSavesHeld: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    var waiting: Bool { !held.isEmpty }

    func hold(_ on: Bool) {
        holding = on
        guard !on else { return }
        held.forEach { $0.resume() }
        held = []
    }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if holding, records.contains(where: { $0.type == Turn.recordType }) {
            await withCheckedContinuation { held.append($0) }
        }
        return try await base.save(records)
    }
}

extension GuestBridgeTests {

    /// A harness whose relay the test keeps, and whose first reach of iCloud waits at `zone`.
    private func r6Harness(_ db: any RecordDatabase, _ guest: ScriptedGuest, defaults: UserDefaults,
                           zone: Gate? = nil) -> (Harness, GuestBridge, GuestRelay) {
        let (bridge, relay) = Harness.guestBrain(guest, ledger: ledgerFile)
        let harness = Harness(database: db, device: phone,
                              ensureZone: { await zone?.pass() }, defaults: defaults,
                              brain: bridge, relay: relay, leaseSleep: parked,
                              pause: { _ in throw CancellationError() }, patience: .seconds(3600))
        return (harness, bridge, relay)
    }

    private func r6Defaults() -> UserDefaults {
        let name = "topo.tests.bridge.r6.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    /// A launch whose first send is still reaching iCloud when a demotion begins: the runner
    /// that attempt makes is not kept, so nothing claims the lease back from the device that
    /// took over, and a send during the demotion's wait gives the guest none of the line.
    func testADemotionWhileTheLaunchIsStillReachingICloudGivesTheGuestNoneOfTheLine() async throws {
        let db = TurnSavesHeld()
        let zone = Gate()
        let guest = ScriptedGuest(home: home, script: [.reply("GIVEN DURING THE DEMOTION"), .reply("GIVEN DURING THE DEMOTION 2")])
        let defaults = r6Defaults()
        let (harness, _, _) = r6Harness(db, guest, defaults: defaults, zone: zone)
        // The device that took over holds the lease, live.
        let other = PrimaryLease(database: db, device: DeviceID("other-phone"), endpoint: nil, probe: NoSocketProbe(), sleep: parked)
        let took = try await other.takeOver()
        guard case .primary = took else { return XCTFail("the other device did not take the lease") }
        await harness.refresh()
        // This launch's first message: its attempt is making the runner, iCloud slow to answer.
        harness.willSend("said before the demotion")
        let sending = Task { await harness.retry() }
        try await eventually("the send reaching iCloud") { await zone.waiting }
        // The far end of the takeover: the demotion begins, and waits on its write of the line.
        await db.hold(true)
        let demoting = Task { await harness.becomeClient() }
        try await eventually("the demotion waiting on its write") { await db.waiting }
        XCTAssertTrue(harness.busy, "control: the demotion holds the line")
        XCTAssertTrue(guest.inputs.isEmpty, "control: nothing given before the demotion")
        // iCloud answers the attempt begun before the demotion.
        await zone.open()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(guest.inputs.isEmpty, "control: the attempt itself gives nothing")
        let leaseDuring = try await db.fetch([Lease.recordID])[Lease.recordID]
        let holderDuring = leaseDuring.flatMap { Lease(record: $0) }?.holder
        // The person types while the demotion waits (or a widget cue's `retry()` runs).
        let typing = Task { await harness.send("typed while the demotion waits") }
        try await Task.sleep(for: .milliseconds(500))
        let during = guest.inputs
        XCTAssertTrue(harness.busy, "control: the demotion is still waiting")
        await db.hold(false)
        await demoting.value
        await sending.value
        await typing.value
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(during, [], "the guest was given the line while the demotion waited on its writes: \(during)")
        XCTAssertEqual(holderDuring, DeviceID("other-phone"), "the demoted phone took the lease back from the device that took over")
        XCTAssertFalse(harness.busy)
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["said before the demotion", "typed while the demotion waits"], "control: the line reached the log as a limb's")
        XCTAssertNil(defaults.string(forKey: "topo.harness.standing"))
    }

    /// Control for the above, and the bar's "a send during demotion lost or left on the line":
    /// with the runner already made when the demotion begins, a send during its wait gives the
    /// guest nothing, goes to the log as a limb's behind the line, and `busy` is released.
    func testASendWhileADemotionWaitsReachesTheLogAndNotTheGuest() async throws {
        let db = TurnSavesHeld()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("GIVEN DURING THE DEMOTION"), .reply("GIVEN DURING THE DEMOTION 2")])
        let defaults = r6Defaults()
        let (harness, _, _) = r6Harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.hold(true)
        harness.willSend("said before the demotion")
        let demoting = Task { await harness.becomeClient() }
        try await eventually("the demotion waiting on its write") { await db.waiting }
        let typing = Task { await harness.send("typed while the demotion waits") }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(guest.inputs, ["hello"], "the guest was given the line while the demotion waited")
        XCTAssertTrue(harness.busy)
        await db.hold(false)
        await demoting.value
        await typing.value
        XCTAssertFalse(harness.busy, "busy left held after the demotion")
        XCTAssertTrue(harness.owed.isEmpty, "the line still holds: \(harness.owed.map(\.text))")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi.", "said before the demotion", "typed while the demotion waits"])
        XCTAssertEqual(guest.inputs, ["hello"])
    }

    /// The harness's `movedPast` catch drops what was drawn of
    /// the reply but leaves `hearing` on the turn and does not mark it answered elsewhere, as
    /// the hand-back does (:857). The guest is still on those words, and what it writes next is
    /// drawn as the reply being written at the end of the transcript — under the other
    /// device's turn — until its turn ends; and `onTurnFailed` is told of the turn twice.
    /// The relay is told the guest's next words directly: `ScriptedGuest` cannot write more to a
    /// hanging turn, and `GuestBridge.fly` does exactly this with each update (`observe`).
    func testTheLogMovedPastATurnTheGuestIsStillWritingDrawsNoneOfTheRest() async throws {
        let db = LostAck()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangWriting("It is"), .reply("to the watch")])
        let defaults = r6Defaults()
        let (harness, _, relay) = r6Harness(db, guest, defaults: defaults)
        var failed: [String] = []
        harness.onTurnFailed = { failed.append($0) }
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.loseNextPersonAcknowledgement()
        let nonce = harness.willSend("what time is it?")
        await harness.retry()
        XCTAssertEqual(harness.owed.map(\.nonce), [nonce], "control: the line stopped on the lost acknowledgement")
        try await eventually("the guest writing") { harness.replies[nonce] == "It is" }
        try await write(db, .person, "and tomorrow?", device: "watch-1")
        await harness.refresh()
        failed = []
        await harness.retry()
        XCTAssertFalse(harness.hasWaiting, "control: the retry found the turn moved past and settled the line")
        XCTAssertEqual(guest.inputs.count, 2, "control: nothing asked")
        XCTAssertNil(harness.writing, "control: what was drawn of the reply went")
        // The guest, still on the words, writes on.
        relay.tell(GuestActivity.update(.event(.writing(" half past nine."))))
        let drawn = harness.writing
        let ahead = harness.writingAhead
        guest.finishHanging(with: "It is half past nine.")
        try await eventually("the guest's turn over") { await harness.guest?.unsaved()[nonce] != nil }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(drawn, "the guest's words for a turn the log moved past are drawn as the reply being written (writingAhead \(ahead)): \(drawn ?? "")")
        XCTAssertEqual(failed, [nonce], "the turn was told failed \(failed.count) times")
        XCTAssertTrue(harness.replies.isEmpty, "a reply that will not be written is drawn: \(harness.replies)")
        XCTAssertNil(harness.writing)
    }

    /// Missed. Words the guest was cut off on ahead of their turn, which the log then moved
    /// past: the `Early` is unresolved and unbound, and `begin` refuses every `hear` while one
    /// stands. It is counted and removed by the next reply to land, the
    /// words are not told again, nothing of it is drawn, and words are given ahead again.
    func testWordsCutOffAheadThatTheLogMovedPastStopBlockingOnceTheNextReplyLands() async throws {
        let db = LostAck()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .errorResult("boom"), .reply("to both"), .reply("to the third")])
        let defaults = r6Defaults()
        let (harness, bridge, _) = r6Harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.loseNextPersonAcknowledgement()
        let nonce = harness.willSend("run the report")
        await harness.retry()
        XCTAssertEqual(harness.owed.map(\.nonce), [nonce], "control: the line stopped on the lost acknowledgement")
        try await eventually("the guest cut off") { await bridge.current.early?.first?.state == .unresolved }
        try await write(db, .person, "and tomorrow?", device: "watch-1")
        await harness.refresh()
        await harness.retry()
        XCTAssertFalse(harness.hasWaiting, "control: moved past, the line settled")
        XCTAssertEqual(guest.inputs.count, 2, "control: nothing asked")
        let lingering = await bridge.current
        XCTAssertEqual(lingering.early?.map(\.person) ?? [], [nonce], "control: the input stays until it is counted")
        XCTAssertNil(lingering.pending)
        XCTAssertTrue(harness.replies.isEmpty)
        XCTAssertNil(harness.unfinished)
        // The next thing said here is asked once saved, telling the watch's turn and not the report.
        await harness.send("next")
        let told = guest.inputs.last ?? ""
        XCTAssertEqual(guest.inputs.count, 3)
        XCTAssertTrue(told.contains("Them: and tomorrow?"), "the watch's turn was not told: \(told)")
        XCTAssertFalse(told.contains("run the report"), "words the guest was given are told to it again: \(told)")
        let after = await bridge.current
        XCTAssertEqual(after.early ?? [], [], "the input the log moved past is still in the ledger")
        XCTAssertNil(after.pending)
        let turns = try await log(db)
        XCTAssertEqual(turns.suffix(4).map(\.text), ["run the report", "and tomorrow?", "next", "to both"])
        XCTAssertTrue(after.seen.contains(turns[turns.count - 4].ref), "the turn the guest received is not counted seen")
        // And words are given ahead again.
        let heard = await bridge.hear("third", nonce: "n3", context: harness.turns, model: .sonnet)
        XCTAssertTrue(heard, "nothing is given ahead after an input the log moved past")
    }

    /// Missed. A phone displaced mid-reply stands `elsewhere` and holds the line off its guest
    /// (`handedBack`); once the lease is its own again it hears ahead again: with every call to
    /// iCloud stalled, the guest has the next message.
    func testAPhoneDisplacedMidReplyHearsAheadAgainOnceTheLeaseIsItsOwn() async throws {
        let db = Outage()
        let clock = Ticks()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .hangUnwritten, .reply("to the third"), .reply("to the fourth")])
        let defaults = r6Defaults()
        let (harness, _, _) = r6Harness(db, guest, defaults: defaults)
        harness.adopt(PrimaryLease(database: db, device: phone, endpoint: nil, probe: NoSocketProbe(),
                                   now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked))
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        let first = harness.willSend("first")
        let sending = Task { await harness.retry() }
        try await eventually("the first saved, and with the guest") { guest.inputs.count == 2 && harness.said(first) }
        let hub = PrimaryLease(database: db, device: DeviceID("hub"), endpoint: nil, probe: NoSocketProbe(),
                               now: { clock.wall }, monotonic: { clock.elapsed }, sleep: parked)
        let took = try await hub.takeOver()
        guard case .primary = took else { return XCTFail("the hub did not take the lease") }
        guest.finishHanging(with: "the phone's first")
        await sending.value
        XCTAssertEqual(harness.error, "Another device took over mid-reply. Your words are in the log.", "control: displaced")
        try await eventually("the standing kept as elsewhere") { defaults.string(forKey: "topo.harness.standing") == "elsewhere" }
        await harness.send("second")
        XCTAssertEqual(guest.inputs.count, 2, "control: the second went to the log as a limb's")
        // The hub goes; its lease lapses; the phone answers the next turn as primary.
        clock.advance(11)
        await harness.send("third")
        XCTAssertEqual(guest.inputs.last?.hasSuffix("third"), true, "control: the phone answered as primary: \(guest.inputs)")
        try await eventually("the standing kept as mine") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        XCTAssertNil(harness.failure, "control: \(harness.error ?? "")")
        let asked = guest.inputs.count
        // Every call to iCloud stalls: only words given ahead of the lease reach the guest.
        await db.stall(true)
        let fourth = Task { await harness.send("fourth") }
        var ahead = false
        for _ in 0..<100 where !ahead {
            ahead = guest.inputs.count > asked
            if !ahead { try await Task.sleep(for: .milliseconds(20)) }
        }
        await db.stall(false)
        await fourth.value
        XCTAssertTrue(ahead, "a phone that regained the lease did not give its guest the next message ahead: \(guest.inputs)")
        let turns = try await log(db)
        XCTAssertEqual(Array(turns.filter { $0.role == .assistant }.map(\.text).suffix(2)), ["to the third", "to the fourth"])
        XCTAssertEqual(turns.filter { $0.text == "the phone's first" }.count, 1, "the owed reply was written \(turns.filter { $0.text == "the phone's first" }.count) times")
    }
}

// MARK: - Sixth pass: a save that ran out and lands late (found by the concurrency lens, reproduced here)

/// The next save that carries a person's turn fails `unavailable` and is still on its way: it
/// lands just ahead of the next save that carries a turn. A request that ran out, applied late.
private actor PersonSaveLandsLate: ForwardingDatabase {
    let wrapped = InMemoryRecordDatabase()
    nonisolated var base: any RecordDatabase { wrapped }
    private var armed = false
    private var late: [Record]?

    func loseNextPersonSaveUntilTheNextTurnSave() { armed = true }

    func save(_ records: [Record], through base: any RecordDatabase) async throws -> [Record] {
        if armed, records.contains(where: { Turn(record: $0)?.role == .person }) {
            armed = false
            late = records
            throw RecordDatabaseError.unavailable(underlying: Refused())
        }
        if records.contains(where: { $0.type == Turn.recordType }), let landing = late {
            late = nil
            _ = try await base.save(landing)
        }
        return try await base.save(records)
    }
}

extension GuestBridgeTests {
    /// `TurnRunner.run` takes `before` from a read made before
    /// its append and throws `movedPast` when `before.heads` lacks
    /// the person's ref (:180). A retry whose earlier save failed `unavailable` and lands after
    /// the retry's read finds its turn by the marker (`person.at != at`) in a `before` that does
    /// not hold the turn at all: nothing went on from it, and it is told moved past. The harness
    /// settles the line entry and sends the next, whose turn continues the first: the first is
    /// then no head, no pass answers it, and the reply the guest made of it is discarded.
    func testARetryWhoseEarlierSaveLandsAfterItsReadIsAnswered() async throws {
        let db = PersonSaveLandsLate()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), .reply("the answer to the first"), .reply("the answer to the second")])
        let defaults = r6Defaults()
        let (harness, bridge, _) = r6Harness(db, guest, defaults: defaults)
        var failed: [String] = []
        harness.onTurnFailed = { failed.append($0) }
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.loseNextPersonSaveUntilTheNextTurnSave()
        let first = harness.willSend("first question")
        let second = harness.willSend("second question")
        await harness.retry()
        XCTAssertEqual(harness.owed.map(\.nonce), [first, second], "control: the line stopped on the save that ran out")
        try await eventually("the guest answered both, given ahead") { await bridge.unsaved()[second] == "the answer to the second" }
        let before = try await log(db)
        XCTAssertEqual(before.map(\.text), ["hello", "Hi."], "control: the first attempt's save has not landed")
        failed = []
        // The stopped line goes again: the button, the loop's retry, the next send.
        await harness.retry()
        await harness.answerPending()
        await harness.answerPending()
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs.count, 3, "control: the guest was asked nothing twice")
        XCTAssertFalse(harness.hasWaiting, "control: the line is settled")
        XCTAssertEqual(turns.map(\.text), ["hello", "Hi.", "first question", "the answer to the first", "second question", "the answer to the second"],
                       "a turn of this device's own, with nothing after it when its retry ran, has no reply and is no head")
        XCTAssertFalse(failed.contains(first), "the turn was told failed")
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending)
        XCTAssertEqual(ledger.early ?? [], [])
        XCTAssertTrue(harness.replies.isEmpty)
    }

    // An input given ahead that the log moved past, bound while the pass that counted it waits
    // for the guest: the bind is kept, and the words are not given a second time.
    func testAnEarlyBoundWhileTheRequestThatPassedItWaitsForTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .reply("answer two"), .reply("ASKED AGAIN"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the pass waiting for the guest") { guest.readyHeld }
        let reply = TurnRunner.replyNonce(for: [p1.ref])
        await bridge.bind(nonce: "n1", person: p1, reply: reply)
        guest.releaseReady()
        let first = await passing.result
        let kept = await bridge.current.pending
        XCTAssertEqual(kept?.person, "n1", "the request recorded its own input over the bound one: \(first)")
        let answer = try await bridge.answer(BrainRequest(context: [], answering: [p1], parents: [p1.ref], nonce: reply, model: .sonnet))
        XCTAssertEqual(answer.text, "answer one", "the reply is not the one the guest made of the words it heard")
        // The bound reply is owed like one bound before the pass began: written first, then the
        // pass answers what the watch said.
        _ = try await runner.answerPending(model: .sonnet)
        _ = try await runner.answerPending(model: .sonnet)
        let log = try await TurnLog(database: db).read()
        XCTAssertEqual(log.ordered.map(\.text), ["first question", "second question", "answer one", "answer two"])
        XCTAssertEqual(log.heads.count, 1)
        XCTAssertEqual(guest.inputs.filter { $0.contains("first question") }.count, 1, "the guest was given the words twice: \(guest.inputs)")
    }
}

// MARK: - A guest slow to forget

/// A scripted guest whose `forget` is held, as the resident's is while its process is ended.
private final class SlowForgetGuest: GuestConversation, @unchecked Sendable {
    let inner: ScriptedGuest
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var begun = false
    private var released = false

    init(_ inner: ScriptedGuest) { self.inner = inner }

    var home: URL { inner.home }
    var forgetting: Bool { lock.withLock { begun && !released } }
    /// Holds the next `forget` again.
    func hold() { lock.withLock { begun = false; released = false } }
    func release() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { gate = nil }
            return gate
        }
        waiting?.resume()
    }

    func ready() async throws { try await inner.ready() }
    func warm() async {}
    func use(model: String?) async { await inner.use(model: model) }
    func use(compactAt: Int?) async { await inner.use(compactAt: compactAt) }
    func use(threads: String?) async { await inner.use(threads: threads) }
    func sessionID() async -> String? { await inner.sessionID() }
    func residentPID() async -> Int32? { await inner.residentPID() }
    func send(_ text: String, id: String) async throws -> AsyncStream<GuestSession.TurnUpdate> {
        try await inner.send(text, id: id)
    }
    func settle() async -> Bool { await inner.settle() }
    func takeOwnWords() async -> [GuestSession.OwnWords] { await inner.takeOwnWords() }
    func resume(_ id: String?, sparingAgents: Bool, placing place: @Sendable () async -> Bool) async -> Bool { await place() }
    func forget() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open = lock.withLock { () -> Bool in
                begun = true
                if released { return true }
                gate = continuation
                return false
            }
            if open { continuation.resume() }
        }
        await inner.forget()
    }
    func status() async -> String { await inner.status() }
}

// MARK: - A bind while a request waits for the guest

/// A scripted guest whose `residentPID` can be held, which is the one suspension `answer` has left
/// between writing its record and sending.
private final class PIDGatedGuest: GuestConversation, @unchecked Sendable {
    let inner: ScriptedGuest
    private let lock = NSLock()
    private var holding = false
    private var gate: CheckedContinuation<Void, Never>?

    init(_ inner: ScriptedGuest) { self.inner = inner }

    var home: URL { inner.home }
    func holdPID() { lock.withLock { holding = true } }
    var pidHeld: Bool { lock.withLock { gate != nil } }
    func releasePID() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            holding = false
            defer { gate = nil }
            return gate
        }
        waiting?.resume()
    }

    func ready() async throws { try await inner.ready() }
    func warm() async {}
    func use(model: String?) async { await inner.use(model: model) }
    func use(compactAt: Int?) async { await inner.use(compactAt: compactAt) }
    func use(threads: String?) async { await inner.use(threads: threads) }
    func sessionID() async -> String? { await inner.sessionID() }
    func residentPID() async -> Int32? {
        if lock.withLock({ holding }) {
            await withCheckedContinuation { continuation in
                let open = lock.withLock { () -> Bool in
                    guard holding else { return true }
                    gate = continuation
                    return false
                }
                if open { continuation.resume() }
            }
        }
        return await inner.residentPID()
    }
    func send(_ text: String, id: String) async throws -> AsyncStream<GuestSession.TurnUpdate> {
        try await inner.send(text, id: id)
    }
    func settle() async -> Bool { await inner.settle() }
    func takeOwnWords() async -> [GuestSession.OwnWords] { await inner.takeOwnWords() }
    func resume(_ id: String?, sparingAgents: Bool, placing place: @Sendable () async -> Bool) async -> Bool { await place() }
    func forget() async { await inner.forget() }
    func status() async -> String { "gated" }
}

private enum BindMoment { case never, beforeThePass, duringTheWait }

extension GuestBridgeTests {
    private static let owedFirst = GuestBridgeError.failed(GuestBridge.owedFirst)

    // MARK: the loop ends; bar 1 — nothing given twice, nothing lost

    /// Two inputs given ahead, both bound while one request waits for the guest: the first takes
    /// `pending`, the second waits bound behind it. The request goes round once and no more.
    func testTwoBindsWhileTheRequestWaitsForTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .reply("answer two"), .reply("answer three"),
                                                       .reply("ASKED AGAIN"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        _ = await bridge.hear("second question", nonce: "n2", context: [], model: .sonnet)
        try await eventually("the second answer") { await bridge.unsaved()["n2"] == "answer two" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        let p2 = try await writer.append(.person, "second question", parents: [p1.ref], nonce: "n2")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "third question", parents: [p2.ref])
        let uses = guest.models.count
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the pass waiting for the guest") { guest.readyHeld }
        await bridge.bind(nonce: "n1", person: p1, reply: TurnRunner.replyNonce(for: [p1.ref]))
        await bridge.bind(nonce: "n2", person: p2, reply: TurnRunner.replyNonce(for: [p2.ref]))
        let during = await bridge.current
        XCTAssertEqual(during.pending?.person, "n1", "control: the first bind took pending")
        XCTAssertEqual(during.early?.compactMap { $0.bound?.person } ?? [], ["n2"], "control: the second waits bound")
        guest.releaseReady()
        let first = await passing.result
        if case .failure(TurnRunnerError.answerFailed(_, let error)) = first, error as? GuestBridgeError == Self.owedFirst {} else { XCTFail("the pass: \(first)") }
        XCTAssertEqual(guest.models.count - uses, 1, "the request went round the guest's wait again")
        let kept = await bridge.current
        XCTAssertEqual(kept.pending?.person, "n1", "the first bound record was lost: \(kept)")
        XCTAssertEqual(kept.early?.compactMap { $0.bound?.person } ?? [], ["n2"], "the second bound record was lost: \(kept)")
        for _ in 0..<4 { _ = try? await runner.answerPending(model: .sonnet) }
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text).sorted(), ["answer one", "answer three", "answer two", "first question",
                                                     "second question", "third question"])
        XCTAssertEqual(guest.inputs.count, 3, "\(guest.inputs)")
        for words in ["first question", "second question", "third question"] {
            XCTAssertEqual(guest.inputs.filter { $0.contains(words) }.count, 1, "the guest was given \(words) twice: \(guest.inputs)")
        }
        let after = await bridge.current
        XCTAssertNil(after.pending)
        XCTAssertEqual(after.early ?? [], [])
    }

    /// Bound, answered without the slot, written and landed, all while the request waits: `pending`
    /// is nil again when it looks, as it was when it began to wait.
    func testABindAnsweredAndLandedWhileTheRequestWaitsForTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .reply("answer two"), .reply("ASKED AGAIN"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        let uses = guest.models.count
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the pass waiting for the guest") { guest.readyHeld }
        let reply = TurnRunner.replyNonce(for: [p1.ref])
        await bridge.bind(nonce: "n1", person: p1, reply: reply)
        // The turn's own `run` goes on while the pass waits: handed the heard reply without the
        // slot, it writes it and says so.
        let heard = try await bridge.answer(BrainRequest(context: [], answering: [p1], parents: [p1.ref], nonce: reply, model: .sonnet))
        XCTAssertEqual(heard.text, "answer one", "control")
        // Written from another writer than the runner's own so the two do not race for a sequence
        // number, which one device's single writer never does.
        let written = try await TurnLog(database: db).writer(for: DeviceID("hub"))
            .append(.assistant, heard.text, parents: [p1.ref], nonce: reply)
        await bridge.landed(written, nonce: reply)
        let between = await bridge.current
        XCTAssertNil(between.pending, "control: pending is as the waiting request left it")
        XCTAssertEqual(guest.models.count - uses, 1, "control: the request is still in its first wait")
        guest.releaseReady()
        let second = try await passing.value
        XCTAssertEqual(second?.text, "answer two")
        XCTAssertEqual(guest.inputs, ["first question", "second question"], "the guest was given something twice, or told what it had")
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text).sorted(), ["answer one", "answer two", "first question", "second question"])
        let after = await bridge.current
        XCTAssertNil(after.pending)
        XCTAssertEqual(after.early ?? [], [])
        XCTAssertTrue(turns.allSatisfy { after.seen.contains($0.ref) }, "coverage: \(after.seen)")
    }

    // MARK: `standing` non-nil

    /// The request's own record, cut off and asked again, is what it goes over; a bind while it
    /// waits lands behind that record, on an Early the request has already named as passed.
    func testABindWhileARequestAskingAgainWaitsForTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .cutOff, .reply("answer two"), .reply("ASKED AGAIN"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        _ = try? await runner.answerPending(model: .sonnet)
        let cut = await bridge.current
        XCTAssertEqual(cut.pending?.state, .unresolved, "control: the second question was cut off")
        XCTAssertEqual(cut.early?.map(\.person) ?? [], ["n1"], "control: the words given ahead are still unbound")
        await bridge.askAgain()
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the pass waiting for the guest") { guest.readyHeld }
        let reply = TurnRunner.replyNonce(for: [p1.ref])
        await bridge.bind(nonce: "n1", person: p1, reply: reply)
        let during = await bridge.current
        XCTAssertEqual(during.pending?.askAgain, true, "control: the record asked again still holds pending")
        XCTAssertEqual(during.early?.first?.bound?.nonce, reply, "control: the bind waits behind it")
        XCTAssertEqual(during.settled ?? [], ["n1"], "control: the request named the Early as passed before it was bound")
        guest.releaseReady()
        let second = try await passing.value
        XCTAssertEqual(second?.text, "answer two")
        let kept = await bridge.current
        XCTAssertEqual(kept.pending?.person, "n1", "the bound reply was lost: \(kept)")
        XCTAssertEqual(kept.pending?.text, "answer one")
        // A second hear of the words, their nonce in `settled`: nothing more is given.
        let again = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        XCTAssertTrue(again, "words the guest holds were refused")
        for _ in 0..<3 { _ = try? await runner.answerPending(model: .sonnet) }
        let turns = try await log(db)
        XCTAssertEqual(turns.map(\.text).sorted(), ["answer one", "answer two", "first question", "second question"])
        XCTAssertEqual(guest.inputs, ["first question", "second question", "second question"],
                       "the guest was given the words twice, or told what it had")
        let after = await bridge.current
        XCTAssertNil(after.pending)
        XCTAssertEqual(after.early ?? [], [])
    }

    // MARK: what a `.superseded` record carried, across iterations

    /// The guest is cut off on the watch's second question (X, in `pending`), having been given
    /// the first ahead (an Early, answered or cut off). The log then holds first → third, and
    /// the pass for the third moves past X. Answers what the guest was sent, in order.
    private func movingPast(earlyCutOff: Bool, bind: BindMoment) async throws -> [String] {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, earlyCutOff ? .cutOff : .reply("answer one"), .cutOff,
                                                       .reply("answer three"), .reply("EXTRA"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        let wanted: GuestLedger.Pending.State = earlyCutOff ? .unresolved : .answered
        try await eventually("the end of the words given ahead") { await bridge.current.early?.first?.state == wanted }
        let p2 = try await write(db, .person, "second question", device: "watch-1")
        _ = try? await runner.answerPending(model: .sonnet)
        let cut = await bridge.current
        XCTAssertEqual(cut.pending?.state, .unresolved, "control: the second question was cut off")
        XCTAssertEqual(guest.inputs, ["first question", "second question"], "control")
        let p1 = try await TurnLog(database: db).writer(for: phone).append(.person, "first question", parents: [p2.ref], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "third question", parents: [p1.ref])
        let reply = TurnRunner.replyNonce(for: [p1.ref])
        switch bind {
        case .beforeThePass:
            await bridge.bind(nonce: "n1", person: p1, reply: reply)
            _ = try? await runner.answerPending(model: .sonnet)
        case .never, .duringTheWait:
            guest.holdReady()
            let passing = Task { try? await runner.answerPending(model: .sonnet) }
            try await eventually("the pass waiting for the guest") { guest.readyHeld }
            let moved = await bridge.current
            XCTAssertNil(moved.pending, "control: the cut-off record was moved past before the wait")
            if bind == .duringTheWait { await bridge.bind(nonce: "n1", person: p1, reply: reply) }
            guest.releaseReady()
            _ = await passing.value
        }
        for _ in 0..<3 { _ = try? await runner.answerPending(model: .sonnet) }
        let turns = try await log(db)
        XCTAssertTrue(turns.map(\.text).contains("answer three"), "control: the third question was answered: \(turns.map(\.text))")
        return guest.inputs
    }

    /// Control: with no bind, what the cut-off record carried rides on the request's own.
    func testMovingPastWithNoBindTellsTheCutOffTurnOnce() async throws {
        let inputs = try await movingPast(earlyCutOff: true, bind: .never)
        XCTAssertEqual(inputs.filter { $0.contains("second question") }.count, 1, "\(inputs)")
        XCTAssertEqual(inputs.last, "third question")
    }

    /// The new path: X is moved past in the first iteration; the bind made during the wait (a
    /// cut-off Early) is moved past in the second, and `received = pending.covers` forgets X's.
    func testMovingPastTwiceAcrossTheWaitTellsTheCutOffTurnOnce() async throws {
        let inputs = try await movingPast(earlyCutOff: true, bind: .duringTheWait)
        XCTAssertEqual(inputs.filter { $0.contains("second question") }.count, 1, "the guest was told the cut-off turn again: \(inputs)")
    }

    /// The same two records met in one iteration (bound before the pass): the code the diff did
    /// not touch.
    func testMovingPastTwiceInOnePassTellsTheCutOffTurnOnce() async throws {
        let inputs = try await movingPast(earlyCutOff: true, bind: .beforeThePass)
        XCTAssertEqual(inputs.filter { $0.contains("second question") }.count, 1, "the guest was told the cut-off turn again: \(inputs)")
    }

    /// The accepted throw ("still to be written") after X was moved past in the first iteration.
    func testAnOwedBindAfterMovingPastTellsTheCutOffTurnOnce() async throws {
        let inputs = try await movingPast(earlyCutOff: false, bind: .duringTheWait)
        XCTAssertEqual(inputs.filter { $0.contains("first question") }.count, 1, "the words given ahead went twice: \(inputs)")
        XCTAssertEqual(inputs.filter { $0.contains("second question") }.count, 1, "the guest was told the cut-off turn again: \(inputs)")
    }

    // MARK: three iterations

    /// Two Earlies, one answered and one cut off, bound one in each of two waits: the request
    /// goes round twice and stops on the reply that is owed.
    func testABindInEachOfTwoWaits() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .cutOff, .reply("answer three"), .reply("EXTRA"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        _ = await bridge.hear("second question", nonce: "n2", context: [], model: .sonnet)
        try await eventually("the second cut off") { await bridge.current.early?.last?.state == .unresolved }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        let p2 = try await writer.append(.person, "second question", parents: [p1.ref], nonce: "n2")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "third question", parents: [p2.ref])
        let uses = guest.models.count
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the first wait") { guest.readyHeld }
        await bridge.bind(nonce: "n2", person: p2, reply: TurnRunner.replyNonce(for: [p2.ref]))
        guest.releaseReady()
        guest.holdReady()
        try await eventually("the second wait") { guest.readyHeld && guest.models.count - uses == 2 }
        let between = await bridge.current
        XCTAssertNil(between.pending, "control: the cut-off bind was moved past")
        await bridge.bind(nonce: "n1", person: p1, reply: TurnRunner.replyNonce(for: [p1.ref]))
        guest.releaseReady()
        let first = await passing.result
        if case .failure(TurnRunnerError.answerFailed(_, let error)) = first, error as? GuestBridgeError == Self.owedFirst {} else { XCTFail("the pass: \(first)") }
        XCTAssertEqual(guest.models.count - uses, 2, "the request went round more often than there were binds")
        let kept = await bridge.current
        XCTAssertEqual(kept.pending?.person, "n1", "the bound reply was lost: \(kept)")
        XCTAssertEqual(guest.inputs, ["first question", "second question"], "something was sent: \(guest.inputs)")
    }

    // MARK: a sign-out during the wait

    func testASignOutWhileTheRequestWaitsOverAKeptBindWritesNothing() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .reply("SENT AFTER THE SIGN-OUT"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the pass waiting for the guest") { guest.readyHeld }
        let reply = TurnRunner.replyNonce(for: [p1.ref])
        await bridge.bind(nonce: "n1", person: p1, reply: reply)
        await bridge.forget()
        // A bind that arrives after the sign-out has nothing to bind.
        await bridge.bind(nonce: "n1", person: p1, reply: reply)
        guest.releaseReady()
        let result = await passing.result
        if case .failure(let error) = result, error is CancellationError {} else { XCTFail("the pass: \(result)") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guest.inputs, ["first question"], "something reached the guest after the sign-out")
        let ledger = await bridge.current
        XCTAssertEqual(ledger, GuestLedger(), "the ledger holds something from before the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
    }

    /// The same in the second wait, the request having written (a moved-past record cleared) on
    /// its way round.
    func testASignOutInTheSecondWaitWritesNothing() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .cutOff, .reply("SENT AFTER THE SIGN-OUT"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the words cut off") { await bridge.current.early?.first?.state == .unresolved }
        let writer = try await TurnLog(database: db).writer(for: phone)
        let p1 = try await writer.append(.person, "first question", parents: [], nonce: "n1")
        _ = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        let uses = guest.models.count
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the first wait") { guest.readyHeld }
        await bridge.bind(nonce: "n1", person: p1, reply: TurnRunner.replyNonce(for: [p1.ref]))
        guest.releaseReady()
        guest.holdReady()
        try await eventually("the second wait") { guest.readyHeld && guest.models.count - uses == 2 }
        await bridge.forget()
        guest.releaseReady()
        let result = await passing.result
        if case .failure(let error) = result, error is CancellationError {} else { XCTFail("the pass: \(result)") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(guest.inputs, ["first question"], "something reached the guest after the sign-out")
        let ledger = await bridge.current
        XCTAssertEqual(ledger, GuestLedger(), "the ledger holds something from before the sign-out")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerFile.path), "a ledger was written after the sign-out")
    }

    // MARK: a cut-off bind for a turn the waiting request never read

    /// The PR's own test with the words cut off rather than answered, and their turn saved beside
    /// the watch's while the request waits: a head the request's read does not hold, and so one
    /// its reply does not go on from. The bound record is the only thing that says the guest
    /// received the words and was cut off.
    func testACutOffBindWhileARequestThatNeverReadItsTurnWaitsForTheGuest() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .cutOff, .reply("answer two"), .reply("ASKED AGAIN"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the words cut off") { await bridge.current.early?.first?.state == .unresolved }
        try await write(db, .person, "second question", device: "watch-1")
        guest.holdReady()
        let passing = Task { try await runner.answerPending(model: .sonnet) }
        try await eventually("the pass waiting for the guest") { guest.readyHeld }
        // The words' own turn reaches the log now, beside the watch's, and is bound. (Written by
        // another device than the runner's so the test's two writers do not race for a sequence.)
        let p1 = try await TurnLog(database: db).writer(for: DeviceID("tv-1")).append(.person, "first question", parents: [], nonce: "n1")
        await bridge.bind(nonce: "n1", person: p1, reply: TurnRunner.replyNonce(for: [p1.ref]))
        let bound = await bridge.unresolved()
        XCTAssertEqual(bound, [p1.ref], "control: the bound record says the turn was cut off")
        guest.releaseReady()
        let second = await passing.result
        let kept = await bridge.current
        XCTAssertTrue(kept.pending?.person == "n1" || (kept.early ?? []).contains { $0.bound?.person == "n1" },
                      "the cut-off bound record was lost (the pass: \(second)): \(kept)")
        let stillCutOff = await bridge.unresolved()
        XCTAssertEqual(stillCutOff, [p1.ref], "nothing says the turn was cut off any more")
        for _ in 0..<3 { _ = try? await runner.answerPending(model: .sonnet) }
        let turns = try await log(db)
        XCTAssertEqual(guest.inputs.filter { $0.contains("first question") }.count, 1,
                       "words the guest was cut off on were given to it again, unasked: \(guest.inputs); log \(turns.map(\.text))")
    }

    /// Control: the same turns, read by the request before it began. Its reply goes on from both
    /// heads, so the cut-off turn is moved past, and is never asked again.
    func testACutOffBindBeforeTheRequestReadsItsTurnIsMovedPast() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .cutOff, .reply("answer two"), .reply("ASKED AGAIN"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the words cut off") { await bridge.current.early?.first?.state == .unresolved }
        try await write(db, .person, "second question", device: "watch-1")
        let p1 = try await TurnLog(database: db).writer(for: DeviceID("tv-1")).append(.person, "first question", parents: [], nonce: "n1")
        await bridge.bind(nonce: "n1", person: p1, reply: TurnRunner.replyNonce(for: [p1.ref]))
        for _ in 0..<4 { _ = try? await runner.answerPending(model: .sonnet) }
        let turns = try await log(db)
        XCTAssertTrue(turns.map(\.text).contains("answer two"), "control: the watch's turn was answered: \(turns.map(\.text))")
        XCTAssertEqual(guest.inputs.filter { $0.contains("first question") }.count, 1,
                       "words the guest was cut off on were given to it again, unasked: \(guest.inputs)")
    }

    // MARK: after the record: `residentPID`, then `send`

    /// The request has written its record and waits on `residentPID`. A bind lands behind it;
    /// another device's reply under the request's nonce is found in the log (`landed`), which
    /// promotes the bound record; then the guest refuses the send, and the refusal's
    /// `record(nil)` (GuestBridge.swift:491) is not asked whose record it clears.
    func testARefusedSendAfterItsRecordWasLandedClearsOnlyItsOwn() async throws {
        let db = InMemoryRecordDatabase()
        let scripted = ScriptedGuest(home: home, script: [.reply("answer one"), .reply("ASKED AGAIN")])
        let guest = PIDGatedGuest(scripted)
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile)
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let p1 = try await TurnLog(database: db).writer(for: phone).append(.person, "first question", parents: [], nonce: "n1")
        let p2 = try await TurnLog(database: db).writer(for: DeviceID("watch-1")).append(.person, "second question", parents: [p1.ref])
        let first = TurnRunner.replyNonce(for: [p1.ref]), second = TurnRunner.replyNonce(for: [p2.ref])
        guest.holdPID()
        let asking = Task {
            try await bridge.answer(BrainRequest(context: [p1], answering: [p2], parents: [p2.ref], nonce: second, model: .sonnet))
        }
        try await eventually("the request recorded and about to send") { guest.pidHeld }
        let recorded = await bridge.current.pending?.nonce
        XCTAssertEqual(recorded, second, "control: the request's own record is written")
        await bridge.bind(nonce: "n1", person: p1, reply: first)
        let theirs = try await TurnLog(database: db).writer(for: DeviceID("hub"))
            .append(.assistant, "the hub's answer", parents: [p2.ref], nonce: second)
        await bridge.landed(theirs, nonce: second)
        let promoted = await bridge.current.pending?.person
        XCTAssertEqual(promoted, "n1", "control: the bound record took pending when the request's landed")
        scripted.refuse("the resident process went away")
        guest.releasePID()
        let result = await asking.result
        if case .failure = result {} else { XCTFail("control: the send was refused: \(result)") }
        scripted.refuse(nil)
        let kept = await bridge.current
        XCTAssertEqual(kept.pending?.person, "n1", "the refused send cleared a record that was not its own: \(kept)")
        let answer = try await bridge.answer(BrainRequest(context: [], answering: [p1], parents: [p1.ref], nonce: first, model: .sonnet))
        XCTAssertEqual(answer.text, "answer one", "the reply is not the one the guest made of the words it heard")
        XCTAssertEqual(scripted.inputs.filter { $0.contains("first question") }.count, 1, "the guest was given the words twice: \(scripted.inputs)")
    }
}


extension GuestBridgeTests {
    /// The reply's save failed, and a hub then answers a fork the turn is one head of, under the
    /// fork's nonce: this phone still owes its reply under the turn's own, and draws it until
    /// that one lands.
    func testAnOwedReplyStaysDrawnWhenAnotherDeviceAnswersAForkOfItsTurn() async throws {
        let db = RefusingReplies()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        await db.refuse(true)
        let nonce = harness.willSend("capital of France?")
        await harness.retry()
        let person = try XCTUnwrap(harness.turns.first { $0.nonce == nonce })
        let log = TurnLog(database: db.wrapped)
        let other = try await log.writer(for: DeviceID("watch-1")).append(.person, "and the weather?", parents: [])
        _ = try await log.writer(for: DeviceID("hub")).append(.assistant, "The hub's, to both.", parents: [person.ref, other.ref],
                                                              nonce: TurnRunner.replyNonce(for: [person.ref, other.ref]))
        await harness.refresh()
        XCTAssertTrue(harness.answered(nonce), "control: the log holds a reply naming the turn")
        XCTAssertEqual(harness.replies[nonce], "Paris.", "a reply this phone still owes went from the screen")
        XCTAssertEqual(NextTurn().behind(in: harness).map(\.text), ["Paris."])
        await db.refuse(false)
        await harness.answerPending()
        XCTAssertTrue(harness.turns.contains { $0.text == "Paris." && $0.parents == [person.ref] }, "the owed reply was not written")
        XCTAssertTrue(harness.replies.isEmpty, "a landed reply is still drawn as unsaved")
        XCTAssertEqual(guest.inputs.filter { $0.contains("capital of France?") }.count, 1)
    }

    /// A ledger from before answered records kept their words, one answered and not yet landed:
    /// a reply found under its nonce cannot be told from another device's, so the guest is told it.
    func testAnAnsweredRecordWithNoWordsDoesNotCountAReplyFoundUnderItsNonceSeen() async throws {
        let old = #"{"seen":{"runs":{}},"pending":{"input":"i","nonce":"reply","parents":[],"answering":[],"covers":{"runs":{}},"sentAt":0,"state":"answered","askAgain":false}}"#
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: ledgerFile)
        let db = InMemoryRecordDatabase()
        let (_, bridge, _) = try await launch(db)
        let theirs = try await TurnLog(database: db).writer(for: DeviceID("hub")).append(.assistant, "the hub's", parents: [], nonce: "reply")
        await bridge.landed(theirs, nonce: "reply")
        let ledger = await bridge.current
        XCTAssertNil(ledger.pending, "the record is settled by the reply in the log")
        XCTAssertFalse(ledger.seen.contains(theirs.ref), "a reply the guest may never have seen was counted seen")
    }

    /// The guest was cut off on the watch's question, and the request for a turn it heard ahead
    /// moves past that record on its way to the heard reply: what the cut-off input told the
    /// guest goes with the reply's record, so it is not told again.
    func testAHeardReplyReachedPastACutOffRecordCarriesWhatThatRecordTold() async throws {
        let db = InMemoryRecordDatabase()
        let (runner, bridge, guest) = try await launch(db, .reply("answer one"), .cutOff, .reply("EXTRA"))
        _ = await bridge.hear("first question", nonce: "n1", context: [], model: .sonnet)
        try await eventually("the first answer") { await bridge.unsaved()["n1"] == "answer one" }
        let p2 = try await write(db, .person, "second question", device: "watch-1")
        _ = try? await runner.answerPending(model: .sonnet)
        let cut = await bridge.current.pending?.state
        XCTAssertEqual(cut, .unresolved, "control: the second question was cut off")
        let p1 = try await TurnLog(database: db).writer(for: phone).append(.person, "first question", parents: [p2.ref], nonce: "n1")
        let nonce = TurnRunner.replyNonce(for: [p1.ref])
        let answer = try await bridge.answer(BrainRequest(context: [p2], answering: [p1], parents: [p1.ref], nonce: nonce, model: .sonnet))
        XCTAssertEqual(answer.text, "answer one")
        XCTAssertEqual(guest.inputs, ["first question", "second question"], "control: nothing more was sent")
        let kept = await bridge.current.pending
        XCTAssertEqual(kept?.nonce, nonce)
        XCTAssertEqual(kept?.covers.contains(p2.ref), true, "what the cut-off input told the guest is in no record")
    }

    /// A spoken turn answered with iCloud away: the speaker's wait for that turn's reply ends
    /// when the guest is done, read as it was written, and nothing keeps the process awake for
    /// a landing that is not read.
    func testASpokenTurnAnsweredInAnOutageEndsTheSpeakersWait() async throws {
        let db = Outage()
        let guest = ScriptedGuest(home: home, script: [.reply("Paris.")])
        let (harness, _) = harness(db, guest)
        await harness.refresh()
        await harness.answerPending()
        let seams = Seams()
        let center = NotificationCenter()
        let audio = AudioSession(center: center, configure: seams.configure, deactivate: seams.deactivate, isActive: { true })
        let voice = Voice(engine: ScriptedVoice())
        voice.load(folder: URL(fileURLWithPath: "/dev/null"))
        try await eventually("the voice to load") { voice.state == .ready }
        let speaker = Speaker(audio: audio, voice: voice, center: center, makeEngine: { seams.makePlayEngine(rate: Voice.rate) })
        SpokenReply.follow(harness, speaker: speaker) { true }
        await db.away(true)

        let nonce = harness.willSend("capital of France?")
        XCTAssertTrue(speaker.awaitReply(nonce, readAloud: true).held)
        harness.markSpoken(nonce)
        XCTAssertEqual(speaker.awaiting, [nonce], "control: the wait stands")
        await harness.retry()
        try await eventually("the reply") { harness.replies[nonce] == "Paris." }
        try await eventually("the wait to end") { speaker.awaiting.isEmpty }
        XCTAssertEqual(speaker.report.speaks, 1, "the reply was not read as it was written")
        XCTAssertTrue(harness.turns.isEmpty, "control: nothing landed")
    }

    /// A turn that ends in an error result is told at notice by where it stopped and its kind of
    /// end, and the line carries nothing of the result's words or errors.
    func testAnErrorResultIsToldWithoutItsWords() async throws {
        let secret = "the person's words \(UUID().uuidString)"
        let lines = Lines()
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.errorResult(secret)])
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile, note: { lines.add($0) })
        let log = TurnLog(database: db)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: steadyLease(db, phone), brain: bridge)
        _ = try? await runner.run("hello", model: .sonnet)
        XCTAssertEqual(lines.all, ["bridge: unresolved at the turn ended; the turn ended with an error result (error_during_execution)"])
        for line in lines.all { XCTAssertFalse(line.contains(secret), line) }
    }

    /// A failure no place told — the guest not ready — is told at the request, by kind alone.
    func testAFailureNoPlaceToldIsToldAtTheRequest() async throws {
        let lines = Lines()
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi.")])
        guest.refuse("the userland is still downloading")
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile, note: { lines.add($0) })
        let log = TurnLog(database: db)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: steadyLease(db, phone), brain: bridge)
        _ = try? await runner.run("hello", model: .sonnet)
        XCTAssertEqual(lines.all, ["bridge: not ready at the request"], "a refused request is told once")
    }

    /// A process that exits before reading the input is told by kind; its last words, which can
    /// hold the person's, are not in the line.
    func testAProcessThatExitedIsToldWithoutItsLastWords() async throws {
        let secret = "the person's words \(UUID().uuidString)"
        let lines = Lines()
        let db = InMemoryRecordDatabase()
        let guest = ScriptedGuest(home: home, script: [.notReceived(secret)])
        let bridge = GuestBridge(conversation: guest, ledger: ledgerFile, note: { lines.add($0) })
        let log = TurnLog(database: db)
        let runner = TurnRunner(log: log, writer: try await log.writer(for: phone), lease: steadyLease(db, phone), brain: bridge)
        _ = try? await runner.run("hello", model: .sonnet)
        XCTAssertTrue(lines.all.contains { $0.hasSuffix("; the turn lost its process mid-turn") }, "\(lines.all)")
        for line in lines.all { XCTAssertFalse(line.contains(secret), line) }
    }

    /// A subtype that is not a plain identifier is said as `other`: the field is the process's.
    func testASubtypeThatIsNotAnIdentifierIsNotSaid() {
        let secret = "the person's words"
        let odd = StreamEvent.TurnResult(isError: true, subtype: secret, text: nil, session: nil, duration: nil)
        XCTAssertEqual(GuestBridge.kind(of: .failed(.result(odd))), "ended with an error result (other)")
    }

    /// The line a failure is logged with names the kind of end and never what the turn carried:
    /// an error result's text, its errors and a process's last words can hold the person's words.
    func testAFailedTurnsEndIsToldByKindAlone() {
        let secret = "the person's words"
        let result = StreamEvent.TurnResult(isError: true, subtype: "error_during_execution", text: secret,
                                            session: nil, duration: nil, errors: [secret])
        let ends: [(GuestSession.TurnEnd, String)] = [
            (.answered(StreamEvent.TurnResult(isError: false, subtype: "success", text: secret, session: nil, duration: nil)), "answered"),
            (.abandoned, "was abandoned"),
            (.failed(.result(result)), "ended with an error result (error_during_execution)"),
            (.failed(.exited(secret)), "lost its process mid-turn"),
            (.failed(.silent(.seconds(90))), "heard nothing for 90.0 seconds"),
            (.failed(.input(secret)), "could not be written"),
        ]
        for (end, said) in ends {
            let told = GuestBridge.kind(of: end)
            XCTAssertEqual(told, said)
            XCTAssertFalse(told.contains(secret), "\(end) told what it carried")
        }
    }
}

/// Lines a bridge told, in order.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

// MARK: - The margin beside a turn iCloud is behind on

extension GuestBridgeTests {
    /// The phone was the one answering, iCloud is away and the guest takes the words: the line
    /// stops as iCloud behind. What the margin holds follows the guest's turn on them.
    private func behindTurn(_ answer: ScriptedGuest.Answer) async throws -> (Harness, String, ScriptedGuest) {
        let (harness, nonce, guest, _, _) = try await behindTurnKept(answer)
        return (harness, nonce, guest)
    }

    private func behindTurnKept(_ answer: ScriptedGuest.Answer) async throws
        -> (Harness, String, ScriptedGuest, SavesRefused, UserDefaults) {
        let db = SavesRefused()
        let guest = ScriptedGuest(home: home, script: [.reply("Hi."), answer])
        let defaults = makeDefaults()
        let (harness, _) = harness(db, guest, defaults: defaults)
        await harness.send("hello")
        await harness.refresh()
        try await eventually("the standing kept") { defaults.string(forKey: "topo.harness.standing") == "mine" }
        await db.refuse(true)
        let nonce = harness.willSend("bins?")
        await harness.retry()
        try await eventually("the guest has the words") { guest.inputs == ["hello", "bins?"] }
        return (harness, nonce, guest, db, defaults)
    }

    /// The guest's turn on the words ends with no reply — the model out of reach, as in Airplane
    /// Mode — with iCloud behind: nothing is coming for them until the line goes again, which is
    /// a failure the person sees, red with a resend.
    func testATurnICloudIsBehindOnWhoseGuestTurnFailedIsDrawnFailed() async throws {
        let (harness, nonce, _) = try await behindTurn(.errorResult("the model is out of reach"))
        try await eventually("the turn drawn failed") { await MainActor.run { harness.margin(nonce) == .resend } }
        XCTAssertEqual(harness.waiting, ["bins?"], "the words left the line")
    }

    /// The guest holds the words as cut off, so the attempts after send it nothing and no end of
    /// its turn comes again: the turn stays drawn failed through them, and a relaunch reads it off
    /// the ledger.
    func testATurnTheGuestHoldsCutOffStaysFailedThroughARetryAndARelaunch() async throws {
        let (harness, nonce, guest, db, defaults) = try await behindTurnKept(.errorResult("the model is out of reach"))
        try await eventually("the turn drawn failed") { await MainActor.run { harness.margin(nonce) == .resend } }
        await harness.retry()
        XCTAssertEqual(harness.margin(nonce), .resend, "the next attempt left the turn drawn as waiting")
        XCTAssertEqual(guest.inputs, ["hello", "bins?"], "the guest was given cut-off words again")

        let relaunched = self.harness(db, ScriptedGuest(home: home, script: []), defaults: defaults).0
        await relaunched.refresh()
        XCTAssertEqual(relaunched.margin(nonce), .resend, "a relaunch drew the cut-off turn as waiting")
    }

    /// Words the guest answered ahead of their turn are offered no cancel after a relaunch either:
    /// the ledger says the guest has them, though no `.began` is heard this launch.
    func testWordsTheGuestAnsweredAreOfferedNoCancelAfterARelaunch() async throws {
        let (harness, nonce, _, db, defaults) = try await behindTurnKept(.reply("Tonight."))
        try await eventually("the reply drawn") { await MainActor.run { harness.replies[nonce] == "Tonight." } }
        XCTAssertNotEqual(harness.margin(nonce), .cancel, "answered words were offered a cancel")

        let relaunched = self.harness(db, ScriptedGuest(home: home, script: []), defaults: defaults).0
        await relaunched.refresh()
        XCTAssertEqual(relaunched.waiting, ["bins?"], "the relaunch lost the words on the line")
        XCTAssertEqual(relaunched.replies[nonce], "Tonight.", "the relaunch lost the guest's reply")
        XCTAssertEqual(relaunched.margin(nonce), .sending, "a relaunch offered a cancel for words the guest has")
    }

    /// Over a ledger that cannot be read nothing says what the guest has, so words on the line
    /// are offered no cancel after a relaunch; over one that reads, words it never had are.
    func testWordsOnTheLineAreOfferedNoCancelOverALedgerThatCannotBeRead() async throws {
        let db = InMemoryRecordDatabase()
        let defaults = makeDefaults()
        let nonce = harness(db, ScriptedGuest(home: home, script: []), defaults: defaults).0.willSend("bins?")

        let readable = harness(db, ScriptedGuest(home: home, script: []), defaults: defaults).0
        await readable.refresh()
        XCTAssertEqual(readable.waiting, ["bins?"], "control: the relaunch lost the words on the line")
        XCTAssertEqual(readable.margin(nonce), .cancel, "control: words the guest never had were offered no cancel")

        try FileManager.default.createDirectory(at: ledgerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a ledger".utf8).write(to: ledgerFile)
        let unread = harness(db, ScriptedGuest(home: home, script: []), defaults: defaults).0
        await unread.refresh()
        XCTAssertEqual(unread.waiting, ["bins?"], "the relaunch lost the words on the line")
        XCTAssertFalse(unread.canCancel(nonce), "words were offered a cancel over a ledger that could not be read")
        XCTAssertEqual(unread.margin(nonce), .sending)
    }

    /// iCloud behind a turn the guest is still answering is no failure: it is drawn as on its
    /// way, never red. The guest has the words, so it offers no cancel.
    func testATurnICloudIsBehindOnWhileTheGuestAnswersIsNotDrawnFailed() async throws {
        let (harness, nonce, guest) = try await behindTurn(.hangUnwritten)
        XCTAssertFalse(harness.stoppedOnFailure(nonce), "a turn the guest is answering is drawn failed")
        XCTAssertEqual(harness.margin(nonce), .sending, "words the guest has were offered a cancel")
        guest.finishHanging(with: "Tonight.")
        try await eventually("the reply drawn") { await MainActor.run { harness.replies[nonce] == "Tonight." } }
        XCTAssertFalse(harness.stoppedOnFailure(nonce), "a turn the guest answered is drawn failed because iCloud is behind")
    }
}

/// The zone's check, failing while shut as iCloud does when it is away.
private actor ZoneGate {
    private var open = true
    func set(open: Bool) { self.open = open }
    func pass() throws {
        if !open { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
    }
}
