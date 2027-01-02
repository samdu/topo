import XCTest
import TopoCore
@testable import TopoUserland

/// The resident session against a scripted process and a clock moved by hand: turns one at a time,
/// the way out (a turn finished inside the grace, one abandoned at the teardown point), the way
/// back (resumed by the kept session id), and the ways a turn can end without its result.
final class GuestSessionTests: XCTestCase {
    private var directory: URL!
    private var launcher: ScriptedLauncher!
    private var clock: ManualClock!
    private let bound: Duration = .seconds(180)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("session-\(UUID().uuidString)")
        launcher = ScriptedLauncher()
        clock = ManualClock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var store: SessionFile { SessionFile(url: directory.appendingPathComponent(".guest-session")) }
    private var cutURL: URL { directory.appendingPathComponent(".guest-cut.json") }

    private func session() -> GuestSession {
        GuestSession(launcher: launcher, store: store, turnBound: bound, sleep: clock.sleep)
    }

    /// A session with its process resident, in the foreground.
    private func resident() async throws -> (GuestSession, ScriptedProcess) {
        let session = session()
        await session.foreground()
        try await session.ready()
        return (session, try XCTUnwrap(launcher.last))
    }

    /// Collects a turn's updates until it ends.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [GuestSession.TurnUpdate] = []
        var updates: [GuestSession.TurnUpdate] { lock.withLock { all } }
        func add(_ update: GuestSession.TurnUpdate) { lock.withLock { all.append(update) } }
        var ends: [GuestSession.TurnEnd] {
            updates.compactMap { if case .ended(let end) = $0 { return end } else { return nil } }
        }
        var events: [StreamEvent] {
            updates.compactMap { if case .event(let event) = $0 { return event } else { return nil } }
        }
    }

    private final class Settled: @unchecked Sendable {
        private let lock = NSLock()
        private var marked = false
        var done: Bool { lock.withLock { marked } }
        func mark() { lock.withLock { marked = true } }
    }

    private func collect(_ stream: AsyncStream<GuestSession.TurnUpdate>) -> (Collected, Task<Void, Never>) {
        let collected = Collected()
        let task = Task { for await update in stream { collected.add(update) } }
        return (collected, task)
    }

    private func answer(_ process: ScriptedProcess, _ text: String, session id: String = "S1") {
        process.emit(Lines.`init`(id))
        process.emit(Lines.text(text))
        process.emit(Lines.result(text, session: id))
    }

    // MARK: - Turns

    /// A launch writes `initialize` before anything else, so its answer says when the process is
    /// ready; that answer is the app's own and never one of a turn's events.
    func testALaunchAsksForInitializeFirstAndItsAnswerIsNoTurns() async throws {
        let (session, process) = try await resident()
        let first = try XCTUnwrap(process.written.first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "control_request")
        XCTAssertEqual(object["request_id"] as? String, GuestSession.readyRequest)
        XCTAssertEqual((object["request"] as? [String: Any])?["subtype"] as? String, "initialize")

        let (turn, done) = collect(try await session.send("hello"))
        await eventually("written") { process.turns.count == 1 }
        XCTAssertEqual(process.written.count, 2, "the turn went before the initialize, or twice")
        process.emit(Lines.`init`("S1"))
        process.emit(#"{"type":"control_response","response":{"subtype":"success","request_id":"topo-ready","response":{}}}"#)
        process.emit(Lines.text("hi"))
        process.emit(Lines.result("hi", session: "S1"))
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        XCTAssertFalse(turn.events.contains { if case .controlResponse = $0 { return true } else { return false } },
                       "a control response reached the turn")
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"control_response","response":{"request_id":"r1"}}"#), [.controlResponse(id: "r1")])
        XCTAssertEqual(StreamJSON.events(in: #"{"type":"control_response"}"#), [.other("control_response")])
    }

    /// On a cold start the turn waits while Claude Code starts, and the answer to `initialize` is
    /// the first line it writes: that answer takes neither the turn's first-line mark nor its count
    /// of lines, so the turn's own first line is still marked.
    func testTheInitializeAnswerIsNotTheFirstLineOfATurnWaitingForIt() async throws {
        let marks = Marks()
        try await Perf.$observer.withValue({ marks.add($0) }) {
            let (session, process) = try await resident()
            process.echoes = false
            let (_, done) = collect(try await session.send("hello", id: "t1"))
            await eventually("written") { process.turns.count == 1 }
            process.emit(#"{"type":"control_response","response":{"subtype":"success","request_id":"topo-ready","response":{}}}"#)
            await eventually("ready marked") { marks.all.contains { $0.hasPrefix("resident.ready") } }
            XCTAssertFalse(marks.all.contains("turn.guest.firstLine"), "the initialize answer took the turn's first line")
            process.emit(Lines.`init`("S1"))
            process.emit(Lines.echo("t1"))
            process.emit(Lines.text("hi"))
            process.emit(Lines.result("hi", session: "S1"))
            await done.value
        }
        XCTAssertEqual(marks.all.filter { $0 == "turn.guest.firstLine" }.count, 1, "\(marks.all)")
    }

    private final class Marks: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var all: [String] { lock.withLock { names } }
        func add(_ name: String) { lock.withLock { names.append(name) } }
    }

    func testTwoTurnsGoToOneResidentProcessAndTheSessionIdIsKept() async throws {
        let (session, process) = try await resident()
        XCTAssertEqual(launcher.resumed, [nil], "a first start resumes nothing")

        let (first, firstDone) = collect(try await session.send("remember marmalade"))
        await eventually("the first turn written") { process.turns.count == 1 }
        answer(process, "ok")
        await firstDone.value
        XCTAssertEqual(first.ends, [.answered(.init(isError: false, subtype: "success", text: "ok", session: "S1",
                                                   duration: .milliseconds(1200)))])
        XCTAssertTrue(first.events.contains(.started(session: "S1", model: "claude-haiku-4-5-20251001")))
        XCTAssertTrue(first.events.contains(.usage(.init(model: "claude-haiku-4-5-20251001", context: 113, output: 5))))

        let (second, secondDone) = collect(try await session.send("which word?"))
        await eventually("the second turn written") { process.turns.count == 2 }
        answer(process, "marmalade")
        await secondDone.value
        XCTAssertEqual(second.ends.count, 1)
        XCTAssertEqual(launcher.processes.count, 1, "the second turn started a second process")
        XCTAssertEqual(process.turns, ["remember marmalade", "which word?"])
        XCTAssertEqual(store.load(), "S1")
    }

    func testASecondSendWhileATurnIsInFlightIsRefused() async throws {
        let (session, process) = try await resident()
        let (first, done) = collect(try await session.send("one"))
        do {
            _ = try await session.send("two")
            XCTFail("a second turn was taken while the first was in flight")
        } catch GuestSession.Refusal.turnInFlight {
        }
        XCTAssertEqual(process.turns, ["one"], "the refused turn reached the process")
        answer(process, "done")
        await done.value
        XCTAssertEqual(first.ends.count, 1)
        _ = try await session.send("two")
        await eventually("the next turn after the first ended") { process.turns == ["one", "two"] }
    }

    func testNothingIsSentWithNothingResident() async throws {
        let session = session()
        do {
            _ = try await session.send("hello")
            XCTFail("a turn was taken with nothing resident")
        } catch GuestSession.Refusal.notResident {
        }
        do {
            try await session.ready()
            XCTFail("ready in the background")
        } catch GuestSession.Refusal.notResident {
        }
        XCTAssertTrue(launcher.processes.isEmpty)
    }

    // MARK: - The stream

    func testAMalformedLineOrAnUnknownEventIsReportedAndTheTurnGoesOn() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        process.emit("not json at all")
        process.emit(#"{"type":"future_event","subtype":"shiny"}"#)
        process.emit(#"{"type":"result","is_error":false,"subtype":"success","result":"hi","session_id":"S1"}"#.replacingOccurrences(of: "\"type\":\"result\",", with: ""))
        answer(process, "hi")
        await done.value
        XCTAssertTrue(turn.events.contains(.malformed("not json at all")))
        XCTAssertTrue(turn.events.contains(.other("future_event/shiny")))
        XCTAssertEqual(turn.ends.count, 1)
        guard case .answered = turn.ends.first else { return XCTFail("\(turn.ends)") }
    }

    func testAnErrorResultFailsTheTurnAndKeepsTheProcess() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.result("API Error: 529 overloaded", session: "S1", error: true))
        await done.value
        guard case .failed(.result(let result)) = turn.ends.first else { return XCTFail("\(turn.ends)") }
        XCTAssertEqual(result.text, "API Error: 529 overloaded")
        XCTAssertFalse(process.terminated, "an error Claude Code reported itself restarted a healthy process")
        _ = try await session.send("again")
    }

    /// `settle` waits out a turn nobody listens to any more — its caller stopped listening, and
    /// the guest still has it — and answers once that turn has ended.
    func testSettleWaitsForATurnInFlightWhoseCallerStoppedListening() async throws {
        let (session, process) = try await resident()
        _ = try await session.send("hi")
        await eventually("written") { process.turns.count == 1 }
        let settled = Settled()
        let settling = Task {
            let final = await session.settle()
            settled.mark()
            return final
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(settled.done, "settle answered while the guest still had a turn")
        answer(process, "done")
        let final = await settling.value
        XCTAssertTrue(final)
    }

    /// An end the bound ran out on is not final: `settle` says so until an end is confirmed.
    func testSettleSaysWhetherTheLastEndWasConfirmed() async throws {
        let (session, process) = try await resident()
        let before = await session.settle()
        XCTAssertTrue(before, "nothing ended yet is final")
        process.answerNextEnd(with: .init(status: nil, signalled: 1, running: 1, pipesClosed: false,
                                          stragglers: ["claude: running"]))
        let (_, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        process.close()
        await done.value
        let unconfirmed = await session.settle()
        XCTAssertFalse(unconfirmed, "an end that was not confirmed was reported final")

        await eventually("a replacement") { launcher.processes.count == 2 }
        try await session.ready()
        await session.use(model: "claude-opus-5")
        try await session.ready()
        XCTAssertEqual(launcher.processes.count, 3)
        let confirmed = await session.settle()
        XCTAssertTrue(confirmed, "a confirmed end after it did not make it final")
    }

    func testTheProcessEndingMidTurnFailsItWithItsStderrAndNothingOfItReachesTheNext() async throws {
        let (session, process) = try await resident()
        process.errors = "panic: something\n"
        let (turn, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        process.close()
        await done.value
        XCTAssertEqual(turn.ends, [.failed(.exited("panic: something\n"))])
        // A process that died mid-turn is replaced, resuming the session it had begun.
        await eventually("a replacement") { launcher.processes.count == 2 }
        try await session.ready()
        XCTAssertEqual(launcher.resumed, [nil, "S1"])
        let next = try XCTUnwrap(launcher.last)
        let (second, secondDone) = collect(try await session.send("next"))
        process.emit(Lines.result("stale", session: "S1"))
        await eventually("written") { next.turns.count == 1 }
        answer(next, "fresh")
        await secondDone.value
        XCTAssertEqual(second.ends.count, 1)
        guard case .answered(let result) = second.ends.first else { return XCTFail("\(second.ends)") }
        XCTAssertEqual(result.text, "fresh")
        XCTAssertEqual(process.turns, ["hi"], "a turn was sent again")
    }

    func testATurnSilentPastTheBoundFailsTheProcessRestartsAndItsLateEventsGoNowhere() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        await eventually("the watchdog asleep") { await clock.pending == 1 }
        // A line inside the bound resets it.
        await clock.advance(by: .seconds(170))
        process.emit(Lines.text("thinking"))
        await eventually("the line counted") { turn.events.count >= 2 }
        await clock.advance(by: .seconds(20))
        await eventually("the watchdog asleep again") { await clock.pending == 1 }
        XCTAssertTrue(turn.ends.isEmpty, "a turn that was still talking was ended")
        await clock.advance(by: bound)
        await done.value
        XCTAssertEqual(turn.ends, [.failed(.silent(bound))])
        await eventually("the silent process ended") { process.terminated }
        await eventually("a replacement") { launcher.processes.count == 2 }
        try await session.ready()
        let next = try XCTUnwrap(launcher.last)
        let (second, secondDone) = collect(try await session.send("next"))
        process.emit(Lines.result("late answer", session: "S1"))
        await eventually("written") { next.turns.count == 1 }
        answer(next, "on time")
        await secondDone.value
        guard case .answered(let result) = second.ends.first else { return XCTFail("\(second.ends)") }
        XCTAssertEqual(result.text, "on time")
        XCTAssertFalse(second.events.contains(.text("late answer")))
    }

    /// #447, as Claude Code 2.1.285 wrote it: a background task finished, Claude Code began a turn
    /// of its own to answer the notice, and the person's turn was written while that ran. The
    /// notice's result came first. It is not the person's reply, and their reply is not lost.
    func testATurnClaudeCodeRunsOfItsOwnIsNotTheTurnSentWhileItRan() async throws {
        let lines = Logged()
        let session = GuestSession(launcher: launcher, store: store, turnBound: bound, sleep: clock.sleep,
                                   log: { lines.add($0) })
        await session.foreground()
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        process.echoes = false
        let (turn, done) = collect(try await session.send("Reply only with the word PONG.",
                                                          id: "22222222-2222-4222-8222-222222222222"))
        await eventually("written") { process.turns.count == 1 }
        let recorded = try Recording.lines("notice-before-turn")
        recorded.forEach(process.emit)
        await done.value
        guard case .answered(let result) = turn.ends.first, turn.ends.count == 1 else { return XCTFail("\(turn.ends)") }
        XCTAssertEqual(result.text, "PONG")
        let words = turn.events.compactMap { if case .text(let text, _) = $0 { return text } else { return nil } }
        XCTAssertEqual(words, ["PONG"], "the notice's words reached the person's turn")
        // Exactly the lines from the turn's own init on, its echo aside: none of the notice's.
        let own = try XCTUnwrap(recorded.lastIndex { $0.contains(#""subtype":"init""#) })
        var expected = recorded[own...].flatMap(StreamJSON.events(in:)).filter {
            if case .received = $0 { false } else { true }
        }
        // What comes after the turn's result is no turn's.
        let end = try XCTUnwrap(expected.firstIndex { if case .result = $0 { true } else { false } })
        expected = Array(expected[...end])
        XCTAssertEqual(turn.events, expected, "the turn's events are not its own lines alone")
        XCTAssertEqual(turn.events.filter { if case .started = $0 { true } else { false } }.count, 1)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("a turn of Claude Code's own ended before") })
        // What it said of the notice is kept as its own, once, and the person's reply is not.
        let unasked = await session.takeOwnWords()
        XCTAssertEqual(unasked, [.init(id: "msg_011CgHaREmPfDpvmfasCPrww", text: "Background task completed successfully.",
                                       session: "1713f60b-c4fb-4ae3-a471-85232fd37b3f")])
        let again = await session.takeOwnWords()
        XCTAssertEqual(again, [])
    }

    /// An input Claude Code takes up in the middle of a turn of its own, as 2.1.358 wrote it: echoed
    /// after a tool's result with no init, and answered in the rest of that turn. What was said
    /// before the echo is unasked, whether the input was sent before those words or after them,
    /// and the reply is what followed.
    func testAnInputTakenUpInATurnOfItsOwnPartsTheUnaskedWordsFromTheReply() async throws {
        let recorded = try Recording.lines("echo-in-own-turn")
        for before in [0, 2] {
            let (session, process) = try await resident()
            process.echoes = false
            recorded[..<before].forEach(process.emit)
            let (turn, done) = collect(try await session.send("What is 17+25? Answer with the number only.",
                                                              id: "22222222-2222-4222-8222-222222222222"))
            await eventually("written") { process.turns.count == 1 }
            recorded[before...].forEach(process.emit)
            await done.value
            let words = turn.events.compactMap { if case .text(let text, _) = $0 { return text } else { return nil } }
            XCTAssertEqual(words, ["42\n\nALL FINISHED."], "sent after \(before) lines")
            let own = await session.takeOwnWords()
            XCTAssertEqual(own.map(\.text), ["The background command has finished."], "sent after \(before) lines")
        }
    }

    /// With no turn of the person's at all, the same words are kept. An error's are not, nor those
    /// of a turn that ends by saying there is nothing to report, and a sign-out takes what is left.
    func testWhatItSaysUnaskedIsKeptUntilASignOut() async throws {
        let (session, process) = try await resident()
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.text("API Error"))
        process.emit(Lines.result("API Error", session: "S1", error: true))
        process.emit(Lines.`init`("S1"))
        process.emit(#"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Let me check."}]}}"#)
        process.emit(#"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"Nothing to report."}]}}"#)
        process.emit(Lines.result("Nothing to report.", session: "S1"))
        answer(process, "Your tracker is ready.")
        var kept: [String] = []
        await eventually("kept") {
            kept += await session.takeOwnWords().map(\.text)
            return !kept.isEmpty
        }
        XCTAssertEqual(kept, ["Your tracker is ready."])
        answer(process, "Said to the last login.")
        try await Task.sleep(for: .milliseconds(50))
        _ = await session.forgetSession()
        let left = await session.takeOwnWords()
        XCTAssertEqual(left, [])
    }

    /// Which agents are at work is told as it changes, with no turn open too, and a process that dies
    /// with one at work leaves none.
    func testTheAgentsAtWorkAreToldUntilTheirProcessEnds() async throws {
        let told = Told()
        let session = GuestSession(launcher: launcher, store: store, turnBound: bound, sleep: clock.sleep, atWork: told.add)
        await session.foreground()
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        try await leaveRunning("local_bash", "local_agent", "local_workflow", in: session, process)
        await eventually("told") { told.all == [["t1"]] }
        process.emit(tasks("local_bash"))
        await eventually("one that ended between turns") { told.all == [["t1"], []] }
        process.emit(tasks("local_agent"))
        await eventually("another") { told.all == [["t1"], [], ["t0"]] }
        process.close()
        await eventually("gone with its process") { told.all == [["t1"], [], ["t0"], []] }
    }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [Set<String>] = []
        var all: [Set<String>] { lock.withLock { ids } }
        @Sendable func add(_ now: Set<String>) { lock.withLock { ids.append(now) } }
    }

    private func tasks(_ types: String...) -> String { tasks(types) }

    private func tasks(_ types: [String]) -> String {
        let tasks = types.enumerated().map { #"{"task_id":"t\#($0.offset)","task_type":"\#($0.element)"}"# }
        return #"{"type":"system","subtype":"background_tasks_changed","tasks":[\#(tasks.joined(separator: ","))]}"#
    }

    /// A turn that leaves `types` running in the background.
    private func leaveRunning(_ types: String..., in session: GuestSession, _ process: ScriptedProcess) async throws {
        let (_, done) = collect(try await session.send("make me a tracker"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        process.emit(tasks(types))
        process.emit(Lines.result("under way", session: "S1"))
        await done.value
    }

    private func replacedOnceTheGraceIsOver() async {
        await eventually("replaced") {
            await self.clock.advance(by: GuestSession.reportGrace)
            return self.launcher.processes.count == 2
        }
    }

    /// Two notices that waited together, as 2.1.358 answered them, cut to the lines a session reads: an agent and a command end while
    /// the person is answered, the first notice's turn says nothing, and the next tells of both. The
    /// change waits for the words.
    func testAChangeOfModelWaitsThroughAReportThatSaysNothing() async throws {
        let recorded = try Recording.lines("two-notices")
        let results = recorded.indices.filter { recorded[$0].contains(#""type":"result""#) }
        XCTAssertEqual(results.count, 4)
        let (session, process) = try await resident()
        process.echoes = false
        let ids = ["11111111-1111-4111-8111-111111111111", "22222222-2222-4222-8222-222222222222"]
        let (_, started) = collect(try await session.send("start both", id: ids[0]))
        recorded[...results[0]].forEach(process.emit)
        await started.value
        let (_, answered) = collect(try await session.send("and octopuses?", id: ids[1]))
        await session.use(model: "claude-opus-5")
        recorded[(results[0] + 1)...results[2]].forEach(process.emit)
        await answered.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(launcher.processes.count, 1, "it was ended between the two")
        recorded[(results[2] + 1)...].forEach(process.emit)
        var own: [String] = []
        await eventually("said") {
            own += await session.takeOwnWords().map(\.text)
            return !own.isEmpty
        }
        XCTAssertEqual(own.count, 1)
        XCTAssertTrue(own[0].contains("PEAR"), own[0])
        await replacedOnceTheGraceIsOver()
    }

    /// While Claude Code is in a turn of its own no wait runs out, however long it takes, one that
    /// tells of a command included.
    func testAChangeOfModelWaitsForATurnOfItsOwnToEnd() async throws {
        for type in ["local_agent", "local_bash"] {
            let before = launcher.processes.count
            let (session, process) = try await resident()
            try await leaveRunning(type, in: session, process)
            process.emit(tasks())
            process.emit(Lines.`init`("S1"))
            try await Task.sleep(for: .milliseconds(100))
            await session.use(model: "claude-opus-5")
            for _ in 0..<5 {
                await clock.advance(by: GuestSession.reportGrace)
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(launcher.processes.count, before + 1, "ended in the middle of what it said of a \(type)")
            process.emit(Lines.text("It is done."))
            process.emit(Lines.result("It is done.", session: "S1"))
            await eventually("replaced") {
                await self.clock.advance(by: GuestSession.reportGrace)
                return self.launcher.processes.count == before + 2
            }
            let own = await session.takeOwnWords()
            XCTAssertEqual(own.map(\.text), ["It is done."])
        }
    }

    /// A message sent while an agent works is answered by the process the agent is in, on the model
    /// it was on, and does not wait for the change.
    func testAMessageSentWhileAnAgentWorksGoesToItsProcess() async throws {
        let (session, process) = try await resident()
        try await leaveRunning("local_workflow", in: session, process)
        await session.use(model: "claude-opus-5")
        let sent = Task { try await session.send("and the time?") }
        await eventually("sent") { process.turns.count == 2 }
        XCTAssertEqual(launcher.processes.count, 1, "the agent was ended with its process")
        guard process.turns.count == 2 else { return sent.cancel() }
        let (_, done) = collect(try await sent.value)
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.result("noon", session: "S1"))
        await done.value
    }

    /// A conversation put in place of the one kept is resumed by the next process; with an agent at
    /// work in this one it is refused, and nothing is placed or ended.
    func testAConversationPutInPlaceIsResumedButNotOverAnAgent() async throws {
        let (session, process) = try await resident()
        try await leaveRunning("local_agent", in: session, process)
        let over = await session.resume("S2", sparingAgents: true)
        XCTAssertFalse(over)
        XCTAssertEqual(launcher.processes.count, 1, "the agent was ended with its process")
        XCTAssertEqual(store.load(), "S1")
        let placed = await session.resume("S2")
        XCTAssertTrue(placed)
        XCTAssertEqual(store.load(), "S2")
        XCTAssertTrue(process.terminated, "the process on the one before goes on")
        try await session.ready()
        let id = await session.sessionID
        XCTAssertEqual(id, "S2")
    }

    /// A change of model with an agent at work waits for it and for what is said of it, which
    /// Claude Code begins to say just after the agent is gone from its list.
    func testAChangeOfModelWaitsForAnAgentAndItsReport() async throws {
        let (session, process) = try await resident()
        try await leaveRunning("local_agent", in: session, process)
        await session.use(model: "claude-opus-5")
        try await session.ready()
        XCTAssertEqual(launcher.processes.count, 1, "the agent was ended with its process")
        process.emit(tasks())
        await eventually("the report awaited") { await self.clock.pending > 0 }
        XCTAssertEqual(launcher.processes.count, 1, "it was ended before it could report")
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.text("Your tracker is ready."))
        process.emit(Lines.result("Your tracker is ready.", session: "S1"))
        await replacedOnceTheGraceIsOver()
        let own = await session.takeOwnWords()
        XCTAssertEqual(own.map(\.text), ["Your tracker is ready."])
    }

    /// Two agents, the second gone while the first is reported on: the change waits for both reports.
    func testAChangeOfModelWaitsForTheReportOfEveryAgent() async throws {
        let (session, process) = try await resident()
        try await leaveRunning("local_agent", "local_agent", in: session, process)
        await session.use(model: "claude-opus-5")
        process.emit(tasks("local_agent"))
        process.emit(Lines.`init`("S1"))
        process.emit(tasks())
        process.emit(Lines.text("The first is ready."))
        process.emit(Lines.result("The first is ready.", session: "S1"))
        await eventually("the second report awaited") { await self.clock.pending > 0 }
        XCTAssertEqual(launcher.processes.count, 1, "it was ended before it could report on the second")
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.text("The second is ready."))
        process.emit(Lines.result("The second is ready.", session: "S1"))
        await replacedOnceTheGraceIsOver()
        let own = await session.takeOwnWords()
        XCTAssertEqual(own.map(\.text), ["The first is ready.", "The second is ready."])
    }

    /// An agent that ended in the middle of the person's turn has no report of its own: the change
    /// is made once the grace is over.
    func testAChangeOfModelDoesNotWaitForAReportThatNeverComes() async throws {
        let (session, process) = try await resident()
        try await leaveRunning("local_agent", in: session, process)
        await session.use(model: "claude-opus-5")
        process.emit(tasks())
        await eventually("the report awaited") { await self.clock.pending > 0 }
        await clock.advance(by: GuestSession.reportGrace)
        await eventually("replaced") { self.launcher.processes.count == 2 }
    }

    /// A command can run for ever, a server say: a change of model does not wait for one.
    func testAChangeOfModelDoesNotWaitForACommand() async throws {
        let (session, process) = try await resident()
        try await leaveRunning("local_bash", in: session, process)
        await session.use(model: "claude-opus-5")
        await eventually("replaced") { self.launcher.processes.count == 2 }
    }

    /// The same order in miniature, and a result before any echo: the turn is not ended by it, and
    /// one whose echo never comes is ended at the bound, as any turn that hears nothing is.
    /// A turn's request moments reach the app as they happen: the words written, each model
    /// request's answer starting and ending, the turn's own numbered and a sub-agent's told apart,
    /// with their context, and the turn's end.
    func testATurnsRequestMomentsAreToldAsTheyHappen() async throws {
        final class Moments: @unchecked Sendable {
            private let lock = NSLock()
            private var kept: [GuestSession.RequestMoment] = []
            var all: [GuestSession.RequestMoment] { lock.withLock { kept } }
            func add(_ moment: GuestSession.RequestMoment) { lock.withLock { kept.append(moment) } }
        }
        let moments = Moments()
        let session = GuestSession(launcher: launcher, store: store, turnBound: bound, sleep: clock.sleep,
                                   requests: { moments.add($0) })
        await session.foreground()
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        let (_, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        XCTAssertEqual(moments.all, [.written(turn: 1)])
        process.emit(Lines.`init`("S1"))
        process.emit(#"{"type":"stream_event","event":{"type":"message_start","message":{"usage":{"input_tokens":3,"cache_creation_input_tokens":400,"cache_read_input_tokens":12000}}},"parent_tool_use_id":null}"#)
        process.emit(#"{"type":"stream_event","event":{"type":"message_start","message":{"usage":{"input_tokens":50,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}},"parent_tool_use_id":"toolu_1"}"#)
        process.emit(#"{"type":"stream_event","event":{"type":"message_stop"},"parent_tool_use_id":"toolu_1"}"#)
        process.emit(#"{"type":"stream_event","event":{"type":"message_stop"},"parent_tool_use_id":null}"#)
        process.emit(#"{"type":"stream_event","event":{"type":"message_start","message":{"usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":12500}}},"parent_tool_use_id":null}"#)
        process.emit(Lines.text("ok"))
        process.emit(Lines.result("ok", session: "S1"))
        await done.value
        XCTAssertEqual(moments.all, [.written(turn: 1), .answered(own: 1, tokens: 12_403), .answered(own: nil, tokens: 50),
                                     .finished(own: false), .finished(own: true), .answered(own: 2, tokens: 12_501), .ended])
        // The next turn is the session's second, and its requests are counted from 1 again.
        let (_, again) = collect(try await session.send("again"))
        await eventually("written again") { process.turns.count == 2 }
        process.emit(Lines.`init`("S1"))
        process.emit(#"{"type":"stream_event","event":{"type":"message_start","message":{"usage":{"input_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":12600}}},"parent_tool_use_id":null}"#)
        process.emit(Lines.result("ok", session: "S1"))
        await again.value
        XCTAssertEqual(Array(moments.all.suffix(3)), [.written(turn: 2), .answered(own: 1, tokens: 12_601), .ended])
    }

    func testAResultBeforeTheTurnsEchoDoesNotEndIt() async throws {
        let lines = Logged()
        let session = GuestSession(launcher: launcher, store: store, turnBound: bound, sleep: clock.sleep,
                                   log: { lines.add($0) })
        await session.foreground()
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        process.echoes = false
        let stray = "a turn of Claude Code's own ended before"
        let (turn, done) = collect(try await session.send("hi", id: "input-1"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.text("the job is done"))
        process.emit(Lines.result("the job is done", session: "S1"))
        process.emit(Lines.echo("another-input"))
        // The log line says the other turn's result has been read, and ended nothing.
        await eventually("the other turn's result read") { lines.all.filter { $0.hasPrefix(stray) }.count == 1 }
        XCTAssertTrue(turn.ends.isEmpty, "another turn's result ended this one")
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.echo("input-1"))
        process.emit(Lines.text("hello"))
        process.emit(Lines.result("hello", session: "S1"))
        await done.value
        guard case .answered(let result) = turn.ends.first else { return XCTFail("\(turn.ends)") }
        XCTAssertEqual(result.text, "hello")
        XCTAssertFalse(turn.events.contains(.text("the job is done")))
        XCTAssertEqual(turn.events.first, .started(session: "S1", model: "claude-haiku-4-5-20251001"))

        // An input never echoed: the other turn's result ends nothing, and the bound ends the turn.
        let (silent, silentDone) = collect(try await session.send("again", id: "input-2"))
        await eventually("written") { process.turns.count == 2 }
        // The wait for a report that may follow the other turn's can be a sleep beside it.
        await eventually("the watchdog asleep") { await clock.asleep(for: bound) == 1 }
        process.emit(Lines.`init`("S1"))
        process.emit(Lines.result("not yours", session: "S1"))
        await eventually("the other turn's result read") { lines.all.filter { $0.hasPrefix(stray) }.count == 2 }
        XCTAssertTrue(silent.ends.isEmpty, "another turn's result ended this one")
        // The lines it heard reset the watchdog once; a whole bound of nothing after that ends it.
        await clock.advance(by: bound)
        await eventually("the watchdog asleep again") { await clock.pending == 1 }
        XCTAssertTrue(silent.ends.isEmpty)
        await clock.advance(by: bound)
        await silentDone.value
        XCTAssertEqual(silent.ends, [.failed(.silent(bound))])
    }

    /// `/compact` as Claude Code 2.1.285 writes it: its init, the boundary, the summary and the
    /// command's own output come before the input's echo, and the boundary is the turn's; the
    /// output's own echo is not.
    func testACompactionsBoundaryBeforeItsEchoIsTheTurns() async throws {
        let (session, process) = try await resident()
        process.echoes = false
        let (turn, done) = collect(try await session.send("/compact", id: "compact-1"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(#"{"type":"system","subtype":"status","session_id":"S1"}"#)
        process.emit(Lines.`init`("S1"))
        process.emit(#"{"type":"system","subtype":"compact_boundary","session_id":"S1","compact_metadata":{"trigger":"manual","pre_tokens":31502,"post_tokens":1471}}"#)
        process.emit(#"{"type":"user","message":{"role":"user","content":"This session is being continued"},"uuid":"summary","session_id":"S1"}"#)
        process.emit(Lines.echo("local-output"))
        process.emit(Lines.echo("compact-1"))
        process.emit(Lines.result("", session: "S1"))
        await done.value
        guard case .answered = turn.ends.first else { return XCTFail("\(turn.ends)") }
        XCTAssertEqual(turn.events.first, .started(session: "S1", model: "claude-haiku-4-5-20251001"))
        XCTAssertTrue(turn.events.contains(.compacted(.init(trigger: "manual", pre: 31502, post: 1471))),
                      "the boundary before the echo was dropped")
        XCTAssertFalse(turn.events.contains(.received(id: "local-output")), "another input's echo reached the turn")
    }

    /// A turn sent with no id is given one, and its echo is what begins it.
    func testATurnSentWithNoIdIsGivenOne() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("hi"))
        await eventually("written") { process.turns.count == 1 }
        XCTAssertNotNil(process.ids.first ?? nil)
        answer(process, "ok")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
    }

    // MARK: - The way out and back

    func testATurnFinishingInsideTheGraceIsDeliveredOnceAndTheNextForegroundResumes() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("long one"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))

        let background = Task { await session.background(budget: .seconds(15)) }
        await eventually("the teardown waiting on the turn") { await clock.pending == 2 }
        XCTAssertFalse(process.terminated, "the process was ended with its turn still inside the grace")
        answer(process, "finished", session: "S1")
        let outcome = await background.value
        await done.value

        XCTAssertEqual(turn.ends.count, 1)
        guard case .answered = turn.ends.first else { return XCTFail("\(turn.ends)") }
        guard case .ended(.finished, let termination) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(termination.confirmed)
        XCTAssertTrue(process.terminated)
        let phase = await session.currentPhase
        XCTAssertEqual(phase, .idle, "something is resident in the background")
        XCTAssertEqual(process.turns, ["long one"], "a turn was sent again")

        await session.foreground()
        try await session.ready()
        XCTAssertEqual(launcher.resumed, [nil, "S1"], "the next foreground did not resume the same session")
    }

    func testATurnStillRunningAtTheTeardownPointIsAbandonedOnceAndNeverSentAgain() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("very long one"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))

        let background = Task { await session.background(budget: .seconds(15)) }
        await eventually("the teardown waiting on the turn") { await clock.pending == 2 }
        await clock.advance(by: .seconds(15))
        let outcome = await background.value
        await done.value
        guard case .ended(.abandoned, let termination) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(termination.confirmed)
        XCTAssertEqual(turn.ends, [.abandoned])
        XCTAssertTrue(process.terminated)
        // What the ended process might still have said goes nowhere.
        process.emit(Lines.result("too late", session: "S1"))

        await session.foreground()
        try await session.ready()
        XCTAssertEqual(launcher.resumed, [nil, "S1"])
        XCTAssertEqual(process.turns, ["very long one"])
        XCTAssertEqual(launcher.last?.turns, [], "the abandoned turn was sent again")
        XCTAssertEqual(turn.ends, [.abandoned], "the abandoned turn ended twice")
    }

    /// #452: a turn cut at the teardown point is told to the next process, once, in its system
    /// prompt, and the note is gone once that process has begun.
    func testATurnTheWayOutCutShortIsToldToTheNextProcessOnce() async throws {
        let times = Times([Date(timeIntervalSince1970: 1_792_684_800), Date(timeIntervalSince1970: 1_792_684_815)])
        let session = GuestSession(launcher: launcher, store: store, now: times.next, turnBound: bound, sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        let (_, done) = collect(try await session.send("very long one"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        let background = Task { await session.background(budget: .seconds(15)) }
        await eventually("the teardown waiting on the turn") { await clock.pending == 2 }
        await clock.advance(by: .seconds(15))
        _ = await background.value
        await done.value

        await session.foreground()
        try await session.ready()
        let note = try XCTUnwrap(launcher.notesTold.last ?? nil)
        XCTAssertTrue(note.contains("2026-10-22T16:00:00 UTC"), note)
        XCTAssertTrue(note.contains("15 seconds later the time Topo had behind another app ended (iOS's allowance ran out, or the person stopped it)"), note)
        XCTAssertTrue(note.contains("the turn you were answering"), note)
        XCTAssertFalse(note.contains("background task"), note)
        XCTAssertEqual(launcher.notesTold.first ?? "none", nil, "the first launch was told of a cut")

        // Told once: once the process has begun, the next launch is told nothing.
        let second = try XCTUnwrap(launcher.last)
        second.emit(Lines.`init`("S1"))
        await eventually("the note cleared") { !FileManager.default.fileExists(atPath: self.cutURL.path) }
        _ = await session.background(budget: .seconds(15))
        await session.foreground()
        try await session.ready()
        XCTAssertEqual(launcher.notesTold.count, 3)
        XCTAssertEqual(launcher.notesTold.last ?? "none", nil)
    }

    /// The more common cut: the reply landed, the app left, and a background task the turn
    /// started went with the process. A process that never began keeps the note for the next.
    func testABackgroundTaskEndedWithTheProcessIsToldToTheNextUntilOneBegins() async throws {
        let lines = Logged()
        let session = GuestSession(launcher: launcher, store: store, turnBound: bound, sleep: clock.sleep,
                                   log: { lines.add($0) })
        await session.foreground()
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        // The task is started inside a turn, as `run_in_background` starts one; the turn's end
        // comes after the line, so the line has been read once the turn has ended.
        let (_, done) = collect(try await session.send("log for ten minutes"))
        await eventually("written") { process.turns.count == 1 }
        process.emit(Lines.`init`("S1"))
        process.emit(#"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a"},{"task_id":"b"}]}"#)
        process.emit(#"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a"}]}"#)
        process.emit(Lines.result("started", session: "S1"))
        await done.value
        guard case .ended(nil, _) = await session.background(budget: .seconds(15)) else { return XCTFail("not ended") }
        // The line the app keeps on disk for a device check (`GuestResident.log`) begins with the prefix it routes by.
        XCTAssertTrue(lines.all.contains { $0.hasPrefix(GuestSession.cutLine) && $0.contains("no turn and 1 background task") },
                      "\(lines.all)")
        await session.foreground()
        try await session.ready()
        let note = try XCTUnwrap(launcher.notesTold.last ?? nil)
        XCTAssertTrue(note.contains("a background task you had started"), note)
        XCTAssertFalse(note.contains("the turn you were answering"), note)
        XCTAssertTrue(note.contains("once its reply is done and Topo is not on the screen"), note)
        // This one is ended before it begins: the next is told again.
        _ = await session.background(budget: .seconds(15))
        await session.foreground()
        try await session.ready()
        XCTAssertEqual(launcher.notesTold.last ?? nil, note)
    }

    /// An idle process with nothing running leaves no note, and a sign-out takes one away.
    func testNothingCutIsNoNoteAndASignOutTakesOneAway() async throws {
        let (session, process) = try await resident()
        _ = await session.background(budget: .seconds(15))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cutURL.path), "an idle process left a note")
        await session.foreground()
        try await session.ready()
        let next = try XCTUnwrap(launcher.last)
        XCTAssertNotIdentical(next, process)
        let (_, done) = collect(try await session.send("start a job"))
        await eventually("written") { next.turns.count == 1 }
        next.emit(Lines.`init`("S1"))
        next.emit(#"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"a"}]}"#)
        next.emit(Lines.result("started", session: "S1"))
        await done.value
        _ = await session.background(budget: .seconds(15))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cutURL.path))
        await session.forgetSession()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cutURL.path), "a sign-out left the note")
    }

    func testAnIdleProcessIsEndedAtOnceOnTheWayOut() async throws {
        let (session, process) = try await resident()
        let outcome = await session.background(budget: .seconds(15))
        guard case .ended(nil, let termination) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(termination.confirmed)
        XCTAssertTrue(process.terminated)
        let pending = await clock.pending
        XCTAssertEqual(pending, 0, "the budget was waited out with no turn in flight")
    }

    func testTheExpirationHandlerEndsATeardownThatIsStillWaiting() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("long"))
        await eventually("written") { process.turns.count == 1 }
        let background = Task { await session.background(budget: .seconds(15)) }
        await eventually("waiting") { await clock.pending == 2 }
        await session.expire()
        let outcome = await background.value
        await done.value
        guard case .ended(.abandoned, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(turn.ends, [.abandoned])
    }

    func testComingBackBeforeTheTeardownKeepsTheProcessAndItsTurn() async throws {
        let (session, process) = try await resident()
        let (turn, done) = collect(try await session.send("long"))
        await eventually("written") { process.turns.count == 1 }
        let background = Task { await session.background(budget: .seconds(15)) }
        await eventually("waiting") { await clock.pending == 2 }
        await session.foreground()
        let outcome = await background.value
        XCTAssertEqual(outcome, .kept)
        XCTAssertFalse(process.terminated)
        answer(process, "done")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        XCTAssertEqual(launcher.processes.count, 1)
    }

    func testABackgroundOlderThanTheForegroundAfterItChangesNothing() async throws {
        let session = session()
        await session.foreground(generation: 1)
        try await session.ready()
        let process = try XCTUnwrap(launcher.last)
        await session.foreground(generation: 3)
        let outcome = await session.background(budget: .seconds(15), generation: 2)
        XCTAssertEqual(outcome, .kept)
        XCTAssertFalse(process.terminated, "a stale background ended the process the foreground wanted")
    }

    // MARK: - Races

    func testBackgroundWhileTheStartIsPendingLeavesNothingResident() async throws {
        let session = session()
        launcher.holdNextLaunch()
        await session.foreground()
        await eventually("the start pending") { launcher.launchHeld }
        let background = Task { await session.background(budget: .seconds(15)) }
        // Give the background call the actor before the start lands.
        await eventually("the background waiting on the start") { await session.currentPhase == .starting }
        try? await Task.sleep(for: .milliseconds(50))
        launcher.release()
        _ = await background.value
        let process = try XCTUnwrap(launcher.last)
        XCTAssertTrue(process.terminated, "a start that landed in the background was left running")
        let phase = await session.currentPhase
        XCTAssertEqual(phase, .idle)
    }

    func testForegroundWhileTheTeardownIsPendingKeepsTheReplacementAlive() async throws {
        let (session, process) = try await resident()
        process.holdNextTermination()
        let background = Task { await session.background(budget: .seconds(15)) }
        await eventually("the teardown pending") { process.terminationHeld }
        await session.foreground()
        process.release()
        let outcome = await background.value
        guard case .ended = outcome else { return XCTFail("\(outcome)") }
        await eventually("a replacement") { launcher.processes.count == 2 }
        try await session.ready()
        let replacement = try XCTUnwrap(launcher.last)
        XCTAssertFalse(replacement.terminated, "the pending teardown ended the replacement")
        let phase = await session.currentPhase
        XCTAssertEqual(phase, .resident)
        _ = try await session.send("after")
        await eventually("the replacement took the turn") { replacement.turns == ["after"] }
    }

    // MARK: - Resume

    func testAResumeThatFailsStartsFreshAndSaysSo() async throws {
        store.save("GONE")
        let session = session()
        await session.foreground()
        try await session.ready()
        let first = try XCTUnwrap(launcher.last)
        XCTAssertEqual(launcher.resumed, ["GONE"])
        // What a resume of a session that is not on disk writes, then its exit.
        first.errors = "No conversation found with session ID: GONE\n"
        first.emit(Lines.result("", session: "GONE", error: true))
        first.close()
        await eventually("a fresh start") { launcher.processes.count == 2 }
        XCTAssertEqual(launcher.resumed, ["GONE", nil])
        XCTAssertNil(store.load(), "the session that failed to resume is still kept")
        try await session.ready()
        let fresh = try XCTUnwrap(launcher.last)
        let (turn, done) = collect(try await session.send("hello"))
        await eventually("written") { fresh.turns.count == 1 }
        answer(fresh, "hi", session: "S2")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        XCTAssertEqual(store.load(), "S2")
    }

    // MARK: - The model and the conversation

    /// A change of model during a turn is made once the turn has ended: the process answering it is
    /// not ended under it, and the next process is started with the new model.
    func testAModelChangeDuringATurnRestartsTheProcessOnlyAfterTheTurnEnds() async throws {
        let session = GuestSession(launcher: launcher, store: store, model: "claude-sonnet-5", turnBound: bound,
                                   sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        let first = try XCTUnwrap(launcher.last)
        let (turn, done) = collect(try await session.send("a long one", id: "input-1"))
        await eventually("written") { first.turns.count == 1 }
        XCTAssertEqual(first.ids, ["input-1"], "the input's id went out with it")

        await session.use(model: "claude-opus-5")
        // Give the actor every chance to act on the change while the turn is in flight.
        await settle()
        XCTAssertFalse(first.terminated, "the model change ended the process mid-turn")
        XCTAssertEqual(launcher.processes.count, 1)

        answer(first, "done")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        await eventually("the process replaced after the turn") { launcher.processes.count == 2 }
        XCTAssertTrue(first.terminated)
        XCTAssertEqual(launcher.models, ["claude-sonnet-5", "claude-opus-5"])
        XCTAssertEqual(launcher.resumed, [nil, "S1"], "the replacement resumes the conversation")
        try await session.ready()
        _ = try await session.send("next")
        await eventually("the replacement took the next turn") { launcher.last?.turns == ["next"] }
    }

    /// The next turn sent the moment the first ends, without waiting for the replacement the
    /// model change asked for, goes to the replacement on the new model and never to the old one.
    func testATurnSentAsTheTurnBeforeItEndsGoesToTheNewModel() async throws {
        let session = GuestSession(launcher: launcher, store: store, model: "claude-sonnet-5", turnBound: bound,
                                   sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        let first = try XCTUnwrap(launcher.last)
        let (turn, _) = collect(try await session.send("a long one"))
        await eventually("written") { first.turns.count == 1 }
        await session.use(model: "claude-opus-5")

        // The replacement's launch is held, so the turn is sent before it can be up.
        launcher.holdNextLaunch()
        answer(first, "done")
        await eventually("the first turn ended") { turn.ends.count == 1 }
        let next = Task { _ = try await session.send("next") }
        await eventually("the replacement launching") { launcher.launchHeld }
        XCTAssertEqual(first.turns, ["a long one"], "the next turn rode the old process")
        launcher.release()
        try await next.value
        XCTAssertEqual(launcher.processes.count, 2)
        let second = try XCTUnwrap(launcher.last)
        await eventually("the replacement took the next turn") { second.turns == ["next"] }
        XCTAssertEqual(launcher.models, ["claude-sonnet-5", "claude-opus-5"])
    }

    /// An idle process is replaced at once, and the same model again changes nothing.
    func testAModelChangeWhileIdleRestartsAtOnceAndTheSameModelDoesNot() async throws {
        let session = GuestSession(launcher: launcher, store: store, model: "claude-sonnet-5", turnBound: bound,
                                   sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        await session.use(model: "claude-sonnet-5")
        await settle()
        XCTAssertEqual(launcher.processes.count, 1, "the same model restarted the process")
        await session.use(model: "claude-fable-5-1")
        await eventually("replaced") { launcher.processes.count == 2 }
        XCTAssertEqual(launcher.models, ["claude-sonnet-5", "claude-fable-5-1"])
        let model = await session.currentModel
        XCTAssertEqual(model, "claude-fable-5-1")
    }

    /// A threshold changed during a turn replaces the process once the turn has ended, never
    /// under it; the replacement is launched with the new one, and the same value again
    /// replaces nothing.
    func testAChangedThresholdReplacesTheResidentOnceIdle() async throws {
        let session = GuestSession(launcher: launcher, store: store, model: "claude-sonnet-5", turnBound: bound,
                                   sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        let first = try XCTUnwrap(launcher.last)
        let (turn, done) = collect(try await session.send("a long one", id: "input-1"))
        await eventually("written") { first.turns.count == 1 }

        await session.use(compactAt: 60)
        await settle()
        XCTAssertFalse(first.terminated, "the threshold change ended the process mid-turn")
        XCTAssertEqual(launcher.processes.count, 1)

        answer(first, "done")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        await eventually("the process replaced after the turn") { launcher.processes.count == 2 }
        XCTAssertTrue(first.terminated)
        XCTAssertEqual(launcher.compactions, [nil, 60])
        XCTAssertEqual(launcher.resumed, [nil, "S1"], "the replacement resumes the conversation")

        try await session.ready()
        await session.use(compactAt: 60)
        await settle()
        XCTAssertEqual(launcher.processes.count, 2, "the same threshold restarted the process")
        await session.use(compactAt: nil)
        await eventually("replaced for Claude Code's own") { launcher.processes.count == 3 }
        XCTAssertEqual(launcher.compactions, [nil, 60, nil])
    }

    /// The threads variable is the threshold's kind of setting: changed during a turn it replaces
    /// the process once the turn has ended, never under it, the replacement is launched with it,
    /// and the same name again, or turning it off and on to the same name, replaces nothing more.
    func testAChangedThreadsVariableReplacesTheResidentOnceIdle() async throws {
        let session = GuestSession(launcher: launcher, store: store, model: "claude-sonnet-5", threads: "CLAUDE_CODE_TETHER_LIVE",
                                   turnBound: bound, sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        let first = try XCTUnwrap(launcher.last)
        let (turn, done) = collect(try await session.send("a long one", id: "input-1"))
        await eventually("written") { first.turns.count == 1 }

        await session.use(threads: "CLAUDE_CODE_THREADS")
        await settle()
        XCTAssertFalse(first.terminated, "the rename ended the process mid-turn")
        XCTAssertEqual(launcher.processes.count, 1)

        answer(first, "done")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        await eventually("the process replaced after the turn") { launcher.processes.count == 2 }
        XCTAssertTrue(first.terminated)
        XCTAssertEqual(launcher.threads, ["CLAUDE_CODE_TETHER_LIVE", "CLAUDE_CODE_THREADS"])
        XCTAssertEqual(launcher.resumed, [nil, "S1"], "the replacement resumes the conversation")

        try await session.ready()
        await session.use(threads: "CLAUDE_CODE_THREADS")
        await settle()
        XCTAssertEqual(launcher.processes.count, 2, "the same name restarted the process")
        await session.use(threads: nil)
        await eventually("replaced with threads off") { launcher.processes.count == 3 }
        XCTAssertEqual(launcher.threads, ["CLAUDE_CODE_TETHER_LIVE", "CLAUDE_CODE_THREADS", nil])
    }

    /// Forgetting the conversation clears the kept id, and the next process starts fresh.
    func testForgettingTheConversationStartsAFreshSession() async throws {
        store.save("OLD")
        let session = session()
        await session.foreground()
        try await session.ready()
        await session.forgetSession()
        XCTAssertNil(store.load())
        try await session.ready()
        XCTAssertEqual(launcher.resumed, ["OLD", nil])
    }

    /// A sign-out in the foreground starts no replacement until what it takes away has gone: the
    /// old process is ended with none started after it, a `ready()` arriving while it is being
    /// ended waits, and only once `takeAway` has returned does a process start — for that waiter.
    /// A replacement started as the old one's end answered could open a file in the vault before
    /// the mount is taken away, and the unmount would be refused as busy.
    func testASignOutStartsNoReplacementUntilWhatItHeldIsTakenAway() async throws {
        let (session, old) = try await resident()
        let launcher = launcher!
        old.holdNextTermination()
        let launchesAtTakeAway = Launches()
        let forgetting = Task {
            await session.forgetSession {
                await settle()
                launchesAtTakeAway.set(launcher.processes.count)
            }
        }
        await eventually("the old process is being ended") { old.terminationHeld }
        let waiting = Task { try await session.ready() }
        await settle()
        old.release()
        let termination = await forgetting.value
        XCTAssertEqual(termination?.status, 137)
        XCTAssertEqual(launchesAtTakeAway.value, 1, "a replacement was launched before the sign-out took the vault away")
        try await waiting.value
        XCTAssertEqual(launcher.processes.count, 2, "the ready() that waited through the sign-out got no process")
        XCTAssertEqual(launcher.resumed.last, .some(nil))
    }

    /// With nobody waiting, a sign-out in the foreground leaves nothing resident: the next
    /// `ready()` starts the process.
    func testASignOutWithNobodyWaitingStartsNothing() async throws {
        let (session, _) = try await resident()
        await session.forgetSession()
        await settle()
        XCTAssertEqual(launcher.processes.count, 1, "a sign-out started a process nobody asked for")
        try await session.ready()
        XCTAssertEqual(launcher.processes.count, 2)
    }

    /// A login runs with no resident: the process there is ended before the body runs, a
    /// `ready()` arriving meanwhile waits, nothing starts until the body has returned, and the
    /// process started then resumes the conversation rather than forgetting it.
    func testALoginRunsWithNoResidentAndKeepsTheConversation() async throws {
        store.save("KEPT")
        let (session, old) = try await resident()
        let launcher = launcher!
        let endedBeforeBody = Launches()
        let launchesInBody = Launches()
        let release = Launches()
        let login = Task {
            await session.withoutResident {
                endedBeforeBody.set(old.terminated ? 1 : 0)
                // Held here until the test has asked for a process, so that ask lands under the hold.
                while release.value == nil { await Task.yield() }
                await settle()
                launchesInBody.set(launcher.processes.count)
                return 7
            }
        }
        await eventually("the body ran") { endedBeforeBody.value != nil }
        let waiting = Task { try await session.ready() }
        await settle()
        release.set(1)
        let answer = await login.value
        XCTAssertEqual(answer, 7)
        XCTAssertEqual(endedBeforeBody.value, 1, "the login ran beside a resident")
        XCTAssertEqual(launchesInBody.value, 1, "a process started while the login ran")
        try await waiting.value
        XCTAssertEqual(launcher.processes.count, 2, "the ready() that waited through the login got no process")
        XCTAssertEqual(launcher.resumed, ["KEPT", "KEPT"], "the login forgot the conversation")
    }

    /// With nobody waiting, a login leaves nothing resident: the next `ready()` starts one.
    func testALoginWithNobodyWaitingStartsNothing() async throws {
        let (session, _) = try await resident()
        await session.withoutResident {}
        await settle()
        XCTAssertEqual(launcher.processes.count, 1, "a login started a process nobody asked for")
        try await session.ready()
        XCTAssertEqual(launcher.processes.count, 2)
    }

    private final class Launches: @unchecked Sendable {
        private let lock = NSLock()
        private var count: Int?
        var value: Int? { lock.withLock { count } }
        func set(_ value: Int) { lock.withLock { count = value } }
    }

    /// A sign-out waits for the old process's end, so what it held is let go before anything
    /// after it — the memory's mount — is taken away: with the end held, `forgetSession` has not
    /// returned, and it returns the end once it answers.
    func testForgettingReturnsOnlyOnceTheOldProcessHasEnded() async throws {
        let (session, old) = try await resident()
        old.holdNextTermination()
        let forgetting = Task { await session.forgetSession() }
        await eventually("the old process is being ended") { old.terminationHeld }
        await settle()
        let returned = Settled()
        Task { _ = await forgetting.value; returned.mark() }
        await settle()
        XCTAssertFalse(returned.done, "the sign-out answered before the process it ended had gone")
        old.release()
        let termination = await forgetting.value
        XCTAssertEqual(termination?.status, 137)
    }

    /// A sign-out while the process is still starting waits for that start, and for the end of
    /// what it started, which holds the conversation that went.
    func testForgettingWhileStartingWaitsForTheStartAndItsEnd() async throws {
        let session = session()
        launcher.holdNextLaunch()
        await session.foreground()
        await eventually("the launch is pending") { launcher.launchHeld }
        let returned = Settled()
        let forgetting = Task { let end = await session.forgetSession(); returned.mark(); return end }
        await settle()
        XCTAssertFalse(returned.done, "the sign-out answered with a start still pending")
        launcher.release()
        let termination = await forgetting.value
        XCTAssertNotNil(termination, "what the pending start made was not ended")
        XCTAssertTrue(try XCTUnwrap(launcher.processes.first).terminated)
    }

    /// What the process is told of its memory is fixed at its launch, so a flip — the vault mounted
    /// after a launch that could not reach it, or lost after one that could — replaces an idle
    /// process, told the new state, and a turn never goes to the one told the old.
    func testAChangeOfMemoryReplacesTheProcessEitherWay() async throws {
        let session = GuestSession(launcher: launcher, store: store, memory: false, turnBound: bound, sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        await session.use(memory: false)
        await settle()
        XCTAssertEqual(launcher.memories, [false], "the same memory restarted the process")

        await session.use(memory: true)
        await eventually("replaced once the vault is mounted") { launcher.processes.count == 2 }
        try await session.ready()
        let mounted = try XCTUnwrap(launcher.last)
        let (_, first) = collect(try await session.send("remember this"))
        await eventually("written") { mounted.turns.count == 1 }
        answer(mounted, "kept", session: "S")
        await first.value

        await session.use(memory: false)
        await eventually("replaced once the vault is lost") { launcher.processes.count == 3 }
        try await session.ready()
        let lost = try XCTUnwrap(launcher.last)
        let (_, second) = collect(try await session.send("what do you remember"))
        await eventually("written") { lost.turns.count == 1 }
        answer(lost, "I cannot reach it", session: "S")
        await second.value
        XCTAssertEqual(launcher.memories, [false, true, false])
        XCTAssertEqual(mounted.turns.count, 1, "a turn went to the process told the vault was mounted after it was lost")
    }

    /// A flip during a turn waits for the turn, as a change of model does, and the next turn goes
    /// to the replacement.
    func testAChangeOfMemoryDuringATurnWaitsForIt() async throws {
        let session = GuestSession(launcher: launcher, store: store, memory: true, turnBound: bound, sleep: clock.sleep)
        await session.foreground()
        try await session.ready()
        let first = try XCTUnwrap(launcher.last)
        let (turn, done) = collect(try await session.send("a long one"))
        await eventually("written") { first.turns.count == 1 }
        await session.use(memory: false)
        await settle()
        XCTAssertEqual(launcher.processes.count, 1, "the process was replaced mid-turn")
        answer(first, "done", session: "S")
        await done.value
        XCTAssertEqual(turn.ends.count, 1)
        await eventually("replaced once the turn ended") { launcher.processes.count == 2 }
        XCTAssertEqual(launcher.memories, [true, false])
    }

    /// Forgotten during a turn (sign-out): the turn is abandoned and the process ended at once,
    /// never waiting for the turn, since what it holds is the login that went. The old process
    /// names its session — in its `system/init` and its result — while it is being ended, and
    /// neither is kept: with its end held, so the replacement has not started (the app exiting
    /// there), the kept id is still none, and the next process starts fresh. The replacement's own
    /// session is kept.
    func testAForgottenConversationsProcessIsEndedMidTurnAndNeverWritesItsSessionBack() async throws {
        store.save("OLD")
        let (session, old) = try await resident()
        XCTAssertEqual(launcher.resumed, ["OLD"])
        let (turn, _) = collect(try await session.send("a long one"))
        await eventually("written") { old.turns.count == 1 }

        old.holdNextTermination()
        let forgetting = Task { await session.forgetSession() }
        await eventually("the turn ended by the sign-out") { !turn.ends.isEmpty }
        XCTAssertNil(store.load())
        XCTAssertEqual(turn.ends, [.abandoned], "the turn outlived the sign-out")
        await eventually("the old process ended at once") { old.terminationHeld }
        answer(old, "done", session: "OLD")
        await settle()
        XCTAssertNil(store.load(), "a forgotten conversation's process wrote its session back")

        old.release()
        _ = await forgetting.value
        try await session.ready()
        XCTAssertEqual(launcher.resumed, ["OLD", nil], "the replacement resumed the forgotten session")
        let fresh = try XCTUnwrap(launcher.last)
        let (_, freshDone) = collect(try await session.send("hello"))
        await eventually("written") { fresh.turns.count == 1 }
        answer(fresh, "hi", session: "NEW")
        await freshDone.value
        XCTAssertEqual(store.load(), "NEW", "the replacement's own session was not kept")
    }
}

/// Hands out the dates given, in order, then the last one again.
private final class Times: @unchecked Sendable {
    private let lock = NSLock()
    private var dates: [Date]
    init(_ dates: [Date]) { self.dates = dates }
    var next: @Sendable () -> Date {
        { [self] in lock.withLock { dates.count > 1 ? dates.removeFirst() : dates[0] } }
    }
}

/// Gives a wrong answer its chance to appear before a negative is read: real time, since a
/// count of yields is not a promise that an actor hop or a task the session started has run on a
/// loaded pool. It asserts nothing.
private func settle() async {
    try? await Task.sleep(for: .milliseconds(200))
}

/// What a session logged, in order.
private final class Logged: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func add(_ line: String) { lock.withLock { lines.append(line) } }
}
