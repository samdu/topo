import TopoCore
import TopoCoreTesting
import TopoTurn
import TopoUserland
import XCTest

@testable import Topo

/// The work row's steps as the guest's events make them: under the nonce of the turn they
/// answer, a result landing on its own call, and nothing kept past a login.
@MainActor
final class TurnWorkTests: XCTestCase {
    private func run(_ work: TurnWork, heard nonce: String, _ events: [StreamEvent]) {
        work.follow(.began(pid: 1, answering: [], heard: nonce))
        for event in events { work.follow(.update(.event(event))) }
    }

    func testAGuestTurnsStepsLandUnderTheTurnTheyAnswer() {
        let work = TurnWork()
        run(work, heard: "n1", [
            .thinking, .thought("weigh it"),
            .toolUse(name: "Bash", id: "t1"),
            .toolInput(id: "t1", name: "Bash", summary: "Fetch it", input: "command: curl x"),
        ])
        XCTAssertEqual(work.live, "n1")
        XCTAssertEqual(work.steps["n1"]?.map(\.kind), [
            .thought(text: "weigh it"), .call(name: "Bash", summary: "Fetch it", input: "command: curl x"),
        ])
        XCTAssertNil(work.steps["n1"]?.last?.outcome, "a call still running has no outcome")

        // a sub-agent's result names a call the row does not have, and changes nothing
        work.follow(.update(.event(.toolResult(isError: false, text: "sub", id: "t9"))))
        work.follow(.update(.event(.toolResult(isError: true, text: "boom", id: "t1"))))
        XCTAssertEqual(work.steps["n1"]?.last?.outcome, .init(ok: false, bytes: 4, text: "boom"))

        work.follow(.gone(answering: [], heard: "n1"))
        XCTAssertNil(work.live)
        XCTAssertEqual(work.steps["n1"]?.count, 2, "the steps stay once the turn is over")
    }

    func testAnEventBetweenTurnsBelongsToNoTurn() {
        let work = TurnWork()
        work.follow(.update(.event(.toolInput(id: "t1", name: "Read", summary: "a", input: "file_path: /a"))))
        XCTAssertTrue(work.steps.isEmpty)
    }

    func testATurnAnsweredAgainStartsItsStepsAgainAndOnlyTheLastFewAreKept() {
        let work = TurnWork()
        run(work, heard: "n1", [.thought(nil)])
        run(work, heard: "n1", [.thought("again")])
        XCTAssertEqual(work.steps["n1"]?.map(\.kind), [.thought(text: "again")])
        for i in 0..<TurnWork.keep { run(work, heard: "m\(i)", [.thought(nil)]) }
        XCTAssertNil(work.steps["n1"], "the oldest turn's steps go past the bound")
        XCTAssertEqual(work.steps.count, TurnWork.keep)
    }

    func testATurnAnsweredAgainOrLetGoIsNoLongerHeldOpen() throws {
        let work = TurnWork()
        run(work, heard: "n1", [.thought("x")])
        let id = try XCTUnwrap(work.steps["n1"]?.first?.id)
        work.opened.rows.insert(id)
        work.opened.steps.insert(id)
        run(work, heard: "n1", [.thought("again")])
        XCTAssertTrue(work.opened.rows.isEmpty && work.opened.steps.isEmpty, "a turn begun again starts closed")
        let again = try XCTUnwrap(work.steps["n1"]?.first?.id)
        work.opened.rows.insert(again)
        for i in 0..<TurnWork.keep { run(work, heard: "m\(i)", [.thought(nil)]) }
        XCTAssertFalse(work.opened.rows.contains(again), "a turn let go past the bound is held open no longer")
    }

    func testForgettingTakesEverything() {
        let work = TurnWork()
        run(work, heard: "n1", [.thought("x")])
        work.forget()
        XCTAssertTrue(work.steps.isEmpty)
        XCTAssertNil(work.live)
    }

    /// The recorded tool turn, line by line through the parser into the work: every call of the
    /// turn's own, each with the outcome its result gave it.
    func testTheRecordedToolTurnBecomesItsCallsWithTheirOutcomes() throws {
        // the parser's own recording, read where it is checked in: a simulator reads the Mac's disk
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Packages/TopoUserland/Tests/StreamJSON/tool-turn.jsonl").standardized
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        let work = TurnWork()
        run(work, heard: "n1", lines.flatMap(StreamJSON.events(in:)))
        let calls = (work.steps["n1"] ?? []).filter(\.isCall)
        XCTAssertEqual(calls.count, 6)
        XCTAssertTrue(calls.allSatisfy { $0.outcome != nil }, "a call with no outcome: \(calls.filter { $0.outcome == nil }.map(\.id))")
    }

    func testTheOldestTurnsGoPastTheBudgetButNeverTheLiveOne() {
        let work = TurnWork()
        let big = String(repeating: "x", count: TurnWork.budget / 2 + 1)
        run(work, heard: "old", [.thought(big)])
        run(work, heard: "live", [.thought(big)])
        XCTAssertNil(work.steps["old"])
        XCTAssertNotNil(work.steps["live"])
        run(work, heard: "live", [.thought(big), .thought(big)])
        XCTAssertEqual(work.steps["live"]?.count, 2, "the live turn is not dropped from under itself")
    }

    /// A turn the guest answers from the log names it by ref, which the harness's own turns
    /// resolve to the person's nonce; and the login's end takes every step with it.
    func testALoggedTurnsStepsLandUnderItsNonceAndTheLoginsEndTakesThem() async throws {
        let harness = Harness(database: InMemoryRecordDatabase(), device: DeviceID("phone"), ensureZone: {},
                              defaults: makeDefaults(), brain: NoBrain(),
                              leaseSleep: { _ in try await Task.sleep(for: .seconds(3600)) },
                              pause: { _ in throw CancellationError() })
        let login = LoginLife()
        let work = TurnWork()
        work.follow(harness, login: login)
        let nonce = harness.willSend("what changed")
        await harness.retry()
        let person = try XCTUnwrap(harness.turns.first { $0.nonce == nonce }, "the person's turn is in the log")

        harness.onGuest?(.began(pid: 1, answering: [person.ref]))
        harness.onGuest?(.update(.event(.toolInput(id: "t1", name: "Read", summary: "a", input: "file_path: /a"))))
        XCTAssertEqual(work.steps[nonce]?.count, 1)

        await SigningOut.now(login)
        XCTAssertTrue(work.steps.isEmpty, "a step outlived the login")
    }

    /// Each guest step carries how much of the reply had been written as it began, as the reply
    /// will be written (`ReplyWords`): the first call before any word at 0, the next after the
    /// first message's words, the third after the second's with the paragraph break between.
    func testAGuestStepSaysHowMuchOfTheReplyWasWrittenAsItBegan() async throws {
        let relay = GuestRelay()
        let harness = Harness(database: InMemoryRecordDatabase(), device: DeviceID("phone"), ensureZone: {},
                              defaults: makeDefaults(), brain: NoBrain(), relay: relay,
                              leaseSleep: { _ in try await Task.sleep(for: .seconds(3600)) },
                              pause: { _ in throw CancellationError() })
        let work = TurnWork()
        work.follow(harness, login: LoginLife())
        let nonce = harness.willSend("what changed")
        await harness.retry()
        let person = try XCTUnwrap(harness.turns.first { $0.nonce == nonce }, "the person's turn is in the log")

        relay.tell(.began(pid: 1, answering: [person.ref]))
        relay.tell(.update(.event(.toolInput(id: "t1", name: "Read", summary: "a", input: "file_path: /a"))))
        relay.tell(.update(.event(.writingBegan)))
        relay.tell(.update(.event(.writing("Let me look."))))
        relay.tell(.update(.event(.toolInput(id: "t2", name: "Bash", summary: "b", input: "command: ls"))))
        relay.tell(.update(.event(.writingBegan)))
        relay.tell(.update(.event(.writing("Found it."))))
        relay.tell(.update(.event(.thought("check once more"))))
        XCTAssertEqual(work.steps[nonce]?.map(\.at), [0, "Let me look.".count, "Let me look.\n\nFound it.".count])
    }

    /// A real tool turn of the pinned Claude Code (`tool-turn-partial.jsonl`: a sentence, a Bash
    /// call, a sentence, recorded with the guest's own arguments, partial messages included):
    /// through the harness the call is stamped at the break between the two messages' words of the
    /// reply the bridge writes, and the reply is cut there.
    func testARecordedTurnsCallIsStampedAtTheBreakBetweenItsMessages() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Packages/TopoUserland/Tests/StreamJSON/tool-turn-partial.jsonl").standardized
        let events = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
            .flatMap(StreamJSON.events(in:))
        let relay = GuestRelay()
        let harness = Harness(database: InMemoryRecordDatabase(), device: DeviceID("phone"), ensureZone: {},
                              defaults: makeDefaults(), brain: NoBrain(), relay: relay,
                              leaseSleep: { _ in try await Task.sleep(for: .seconds(3600)) },
                              pause: { _ in throw CancellationError() })
        let work = TurnWork()
        work.follow(harness, login: LoginLife())
        let nonce = harness.willSend("check")
        await harness.retry()
        let person = try XCTUnwrap(harness.turns.first { $0.nonce == nonce }, "the person's turn is in the log")
        relay.tell(.began(pid: 1, answering: [person.ref]))
        // The reply as the bridge writes it, from the whole text blocks.
        var words = ReplyWords()
        for event in events {
            relay.tell(.update(.event(event)))
            if case .text(let text, let message) = event { words.append(text, of: message) }
        }
        let reply = words.text
        let call = try XCTUnwrap(work.steps[nonce]?.first(where: \.isCall), "the recorded call")
        let chars = Array(reply)
        XCTAssertGreaterThan(call.at, 0, "the call came after the first sentence")
        XCTAssertTrue(call.at + 1 < chars.count && chars[call.at] == "\n" && chars[call.at + 1] == "\n",
                      "the call's offset \(call.at) is not the break in \(reply.debugDescription)")
        let layout = ReplyLayout.of(reply, steps: work.steps[nonce] ?? [])
        XCTAssertEqual(layout.parts.count, 2)
        XCTAssertEqual(layout.parts.first?.steps.map(\.id), [call.id])
    }

    /// A hub's call keeps where in the reply its stream said it began.
    func testAHubsCallKeepsWhereInTheReplyItBegan() {
        let work = TurnWork()
        work.follow(hub: .began, for: "n1")
        work.follow(hub: .call(id: "toolu_a", name: "Bash", summary: "List"), for: "n1")
        work.follow(hub: .call(id: "toolu_b", name: "Read", summary: "a.txt", at: 14), for: "n1")
        XCTAssertEqual(work.steps["n1"]?.map(\.at), [0, 14])
    }

    func testATurnOverTheBudgetStaysUntilTheNextTurnsFirstStep() {
        let work = TurnWork()
        let big = String(repeating: "x", count: TurnWork.budget / 2 + 1)
        run(work, heard: "small", [.thought("x")])
        run(work, heard: "big", [.thought(big), .thought(big)])
        XCTAssertNil(work.steps["small"], "the older turn goes first")
        work.follow(.gone(answering: [], heard: "big"))
        XCTAssertEqual(work.steps["big"]?.count, 2, "its row does not vanish as its reply lands")
        run(work, heard: "plain", [])
        work.follow(.gone(answering: [], heard: "plain"))
        XCTAssertEqual(work.steps["big"]?.count, 2, "a turn that ended with no step does not displace it")
        run(work, heard: "next", [.thought("y")])
        XCTAssertNil(work.steps["big"], "the next turn's first step lets it go")
        XCTAssertNotNil(work.steps["next"])
    }
}

private struct NoBrain: Brain {
    struct NotHere: Error {}
    func answer(_ request: BrainRequest) async throws -> Reply { throw NotHere() }
    func describe() async -> String { "no brain" }
}

extension TurnWorkTests {
    fileprivate func makeDefaults() -> UserDefaults {
        let name = "topo.tests.work.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }
}

/// A hub's calls on a turn this phone handed it: a line per call with its outcome and size and no
/// words, the words asked of the hub as the line opens and kept once they come, the Mac's "no"
/// said, and an answer that lands after the login has ended kept nowhere.
@MainActor
final class TurnWorkHubTests: XCTestCase {
    @MainActor private final class Gate {
        var pending: [(String, String)] = []
        var answer: Harness.HubStepAnswer = .gone
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func fetch(_ nonce: String, _ id: String) async -> Harness.HubStepAnswer {
            pending.append((nonce, id))
            await withCheckedContinuation { waiting.append($0) }
            return answer
        }
        func release() { waiting.forEach { $0.resume() }; waiting = [] }
    }

    private func handed(_ work: TurnWork) {
        work.follow(hub: .began, for: "n1")
        work.follow(hub: .call(id: "toolu_a", name: "Bash", summary: "List files"), for: "n1")
        work.follow(hub: .call(id: "toolu_a", name: "Bash", summary: "again"), for: "n1")
        work.follow(hub: .result(id: "toolu_a", ok: false, size: 1_234), for: "n1")
        work.follow(hub: .result(id: "toolu_x", ok: true, size: 1), for: "n1")
    }

    func testAHubsCallIsALineWithItsOutcomeAndNoWordsUntilAsked() async {
        let work = TurnWork(), gate = Gate()
        work.fetch = { await gate.fetch($0, $1) }
        handed(work)
        XCTAssertEqual(work.live, "n1")
        let step = work.steps["n1"]?.first
        XCTAssertEqual(work.steps["n1"]?.count, 1, "a call told twice is one line; a result of no call is none")
        XCTAssertEqual(step?.kind, .call(name: "Bash", summary: "List files", input: ""))
        XCTAssertEqual(step?.outcome, .init(ok: false, bytes: 1_234, text: ""))
        XCTAssertEqual(step?.remote, .waiting)

        // A call opened while it runs is not asked yet: the hub's mind is still at it.
        work.follow(hub: .call(id: "toolu_b", name: "Read", summary: "a.txt"), for: "n1")
        work.ask("toolu_b", of: "n1")
        await SigningOut.settle()
        XCTAssertTrue(gate.pending.isEmpty)
        work.follow(hub: .ended, for: "n1")
        XCTAssertNil(work.live)

        gate.answer = .step(StepContent(input: "command: ls", output: "nope", ok: false))
        work.ask("toolu_a", of: "n1")
        work.ask("toolu_a", of: "n1")
        await SigningOut.settle()
        XCTAssertEqual(gate.pending.map(\.1), ["toolu_a"], "asked once however often it is opened")
        XCTAssertEqual(work.steps["n1"]?.first?.remote, .asking)
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(work.steps["n1"]?.first?.kind, .call(name: "Bash", summary: "List files", input: "command: ls"))
        XCTAssertEqual(work.steps["n1"]?.first?.outcome, .init(ok: false, bytes: 1_234, text: "nope"))
        XCTAssertNil(work.steps["n1"]?.first?.remote)
    }

    /// A hub's thought is a thought's line with no text, asked of the hub as it opens, while the
    /// turn still runs, and its text kept once it comes.
    func testAHubsThoughtIsALineWithNoWordsUntilAskedAndOpensWhileTheTurnRuns() async {
        let work = TurnWork(), gate = Gate()
        work.fetch = { await gate.fetch($0, $1) }
        work.follow(hub: .began, for: "n1")
        work.follow(hub: .thought(id: "thought-1"), for: "n1")
        work.follow(hub: .thought(id: "thought-1"), for: "n1")
        work.follow(hub: .thought(id: "thought-2"), for: "n9")
        XCTAssertEqual(work.steps["n1"]?.map(\.kind), [.thought(text: nil)], "a thought told twice is one line")
        XCTAssertEqual(work.steps["n1"]?.first?.remote, .waiting)
        XCTAssertNil(work.steps["n9"], "nothing for a turn not begun")
        XCTAssertEqual(work.live, "n1")

        gate.answer = .step(StepContent(input: "Checking the 5 pm train.", ok: true))
        work.ask("thought-1", of: "n1")
        await SigningOut.settle()
        XCTAssertEqual(gate.pending.map(\.1), ["thought-1"], "a whole thought is asked for while the turn runs")
        XCTAssertEqual(work.steps["n1"]?.first?.remote, .asking)
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(work.steps["n1"]?.first?.kind, .thought(text: "Checking the 5 pm train."))
        XCTAssertNil(work.steps["n1"]?.first?.remote)
        XCTAssertNil(work.steps["n1"]?.first?.outcome)
        XCTAssertEqual(work.sizes["n1"], "Checking the 5 pm train.".count)

        // One that carried no words is the guest's own that kept none.
        work.follow(hub: .thought(id: "thought-3"), for: "n1")
        gate.answer = .step(StepContent(input: "", ok: true))
        work.ask("thought-3", of: "n1")
        await SigningOut.settle()
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(work.steps["n1"]?.last?.kind, .thought(text: nil))
        XCTAssertNil(work.steps["n1"]?.last?.remote)
    }

    func testTheMacsNoIsSaidOnTheLine() async {
        let work = TurnWork(), gate = Gate()
        work.fetch = { await gate.fetch($0, $1) }
        handed(work)
        work.follow(hub: .ended, for: "n1")
        work.ask("toolu_a", of: "n1")
        await SigningOut.settle()
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(work.steps["n1"]?.first?.remote, .gone("The Mac no longer has this step."))
        XCTAssertEqual(work.steps["n1"]?.first?.kind, .call(name: "Bash", summary: "List files", input: ""))
    }

    func testAMacNotReachedIsAskedAgainWhenTheLineOpensAgain() async {
        let work = TurnWork(), gate = Gate()
        work.fetch = { await gate.fetch($0, $1) }
        handed(work)
        work.follow(hub: .ended, for: "n1")
        gate.answer = .unreached
        work.ask("toolu_a", of: "n1")
        await SigningOut.settle()
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(work.steps["n1"]?.first?.remote, .unreached)
        gate.answer = .step(StepContent(input: "command: ls", output: "x", ok: true))
        work.ask("toolu_a", of: "n1")
        await SigningOut.settle()
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(gate.pending.count, 2)
        XCTAssertNil(work.steps["n1"]?.first?.remote)
    }

    func testACallWithNoResultYetShowsItsInputAndIsAskedAgain() async {
        let work = TurnWork(), gate = Gate()
        work.fetch = { await gate.fetch($0, $1) }
        work.follow(hub: .began, for: "n1")
        work.follow(hub: .call(id: "toolu_c", name: "Bash", summary: "Wait"), for: "n1")
        work.follow(hub: .ended, for: "n1")
        gate.answer = .step(StepContent(input: "command: sleep 9", ok: nil))
        work.ask("toolu_c", of: "n1")
        await SigningOut.settle()
        gate.release()
        await SigningOut.settle()
        let step = work.steps["n1"]?.first
        XCTAssertEqual(step?.kind, .call(name: "Bash", summary: "Wait", input: "command: sleep 9"))
        XCTAssertNil(step?.outcome, "no result yet is no success with nothing printed")
        XCTAssertEqual(step?.remote, .pending)
        work.ask("toolu_c", of: "n1")
        await SigningOut.settle()
        XCTAssertEqual(gate.pending.count, 2, "opened again, it is asked again")
        gate.release()
        await SigningOut.settle()
        let once = work.sizes["n1"]
        work.ask("toolu_c", of: "n1")
        await SigningOut.settle()
        gate.release()
        await SigningOut.settle()
        XCTAssertEqual(gate.pending.count, 3)
        XCTAssertEqual(work.steps["n1"]?.first?.remote, .pending)
        XCTAssertEqual(work.sizes["n1"], once, "a step asked again three times is counted once")
        XCTAssertEqual(once, "Wait".count + "command: sleep 9".count)
    }

    func testAStepThatLandsAfterTheSignOutIsKeptNowhere() async {
        let login = LoginLife()
        let work = TurnWork(), gate = Gate()
        work.login = login
        work.fetch = { await gate.fetch($0, $1) }
        gate.answer = .step(StepContent(input: "command: cat token", output: "SECRET", ok: true))
        handed(work)
        work.follow(hub: .ended, for: "n1")
        work.ask("toolu_a", of: "n1")
        await SigningOut.midFlight(login, reached: { gate.pending.count == 1 }) { gate.release() }
        XCTAssertEqual(work.steps["n1"]?.first?.kind, .call(name: "Bash", summary: "List files", input: ""))
        XCTAssertEqual(work.steps["n1"]?.first?.outcome?.text, "")
    }
}
