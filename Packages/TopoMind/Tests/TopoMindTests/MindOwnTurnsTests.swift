import Foundation
import os
import Testing
import TopoCore
import TopoCoreTesting
import TopoTurn
@testable import TopoMind

/// What the hub's mind says between the person's turns.
@Suite(.serialized, .timeLimit(.minutes(1))) struct MindOwnTurnsTests {
    private let start = ContinuousClock.now

    private func result(_ text: String = "", error: Bool = false) -> MindEvent {
        .result(.init(isError: error, subtype: "success", text: text, session: "S", input: nil, errors: []))
    }

    private func hear(_ events: [MindEvent], in own: inout MindOwnTurns) {
        for event in events { own.hear(event, answering: false, at: start) }
    }

    @Test func itsWordsAreKeptAndAnErrorsOrNothingToReportAreNot() {
        var own = MindOwnTurns()
        hear([.started(session: "S", model: "m"), .text("API Error", message: "m0"), result(error: true),
              .started(session: "S", model: "m"), .text("Let me check.", message: "m1"),
              .text("Nothing to report.", message: "m2"), result(),
              .started(session: "S", model: "m"), .text("Ready.", message: "m3"), result()], in: &own)
        #expect(own.take() == [.init(nonce: "unasked/m3", text: "Ready.", session: "S")])
        #expect(own.take().isEmpty)
    }

    /// An input taken up in the middle of such a turn: what came before its echo is unasked, and
    /// the rest is the reply.
    @Test func anInputTakenUpInTheMiddlePartsTheWords() {
        var own = MindOwnTurns()
        hear([.started(session: "S", model: "m"), .text("The command has finished.", message: "m1"), .received(id: "i")], in: &own)
        own.hear(.text("42", message: "m2"), answering: true, at: start)
        own.hear(result(), answering: true, at: start)
        #expect(own.take().map(\.text) == ["The command has finished."])
        #expect(!own.isWorking(at: start))
    }

    /// It is at work until each agent has ended and been reported on, and the grace after has passed.
    @Test func anAgentIsWaitedForAndItsReportToo() {
        var own = MindOwnTurns()
        own.hear(.background(agents: ["a", "b"]), answering: true, at: start)
        own.hear(result(), answering: true, at: start)
        #expect(own.isWorking(at: start + .seconds(3600)))
        hear([.background(agents: ["b"]), .started(session: "S", model: "m"), .background(agents: []), .text("One.", message: "m1"), result()], in: &own)
        #expect(own.isWorking(at: start), "the second has its own report coming")
        #expect(!own.isWorking(at: start + MindOwnTurns.reportGrace))
        hear([.started(session: "S", model: "m")], in: &own)
        #expect(own.isWorking(at: start + .seconds(60)))
        hear([.text("Two.", message: "m2"), result()], in: &own)
        #expect(own.isWorking(at: start))
        #expect(!own.isWorking(at: start + MindOwnTurns.reportGrace))
        #expect(own.take().map(\.text) == ["One.", "Two."])
    }

    /// A report due as the person's turn begins comes after it, however long that turn takes; one
    /// whose wait had run out does not.
    @Test func aReportDueAsAnInputIsTakenUpIsWaitedForAfterIt() {
        for (taken, due) in [(Duration.seconds(1), true), (.seconds(3), false)] {
            var own = MindOwnTurns()
            hear([.background(agents: ["a"]), .background(agents: [])], in: &own)
            own.hear(.received(id: "i"), answering: false, at: start + taken)
            own.hear(.text("42", message: "m"), answering: true, at: start + .seconds(30))
            own.hear(result(), answering: true, at: start + .seconds(60))
            #expect(own.isWorking(at: start + .seconds(61)) == due)
            #expect(!own.isWorking(at: start + .seconds(62)))
        }
    }

    /// Two notices waiting together, as Claude Code 2.1.358 wrote it: the turn that says nothing is
    /// not the report, which the next one makes.
    @Test func aTurnThatSaysNothingIsNotTheReportAwaited() throws {
        let packages = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardizedFileURL
        let recording = packages.appending(path: "TopoUserland/Tests/StreamJSON/two-notices.jsonl")
        var own = MindOwnTurns(), answering = false, silent = 0
        for line in try String(contentsOf: recording, encoding: .utf8).split(separator: "\n") {
            for event in MindStream.events(in: String(line)) {
                own.hear(event, answering: answering, at: start)
                switch event {
                case .received: answering = true
                case .result:
                    if !answering, own.said.isEmpty {
                        silent += 1
                        #expect(own.isWorking(at: start))
                    }
                    answering = false
                default: break
                }
            }
        }
        #expect(silent == 1)
        let said = own.take()
        #expect(said.count == 1 && said.first?.text.contains("PEAR") == true)
        #expect(!own.isWorking(at: start + MindOwnTurns.reportGrace))
    }

    @Test func onlyAgentsAndWorkflowsAreCountedAndNothingOfWhatTheyDoIsRead() {
        let line = #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"c","task_type":"local_bash","parent_task_id":"o"},{"task_id":"a","task_type":"local_agent","description":"x"},{"task_id":"w","task_type":"local_workflow"}]}"#
        #expect(MindStream.events(in: line) == [.background(agents: ["a", "w"], owners: ["o"])])
    }

    /// What `isWorking` says `after` each line of a recording but the last of each turn of its own,
    /// and the words kept, echoes taken as `NativeBrain.hearOwn` takes them.
    private func replay(_ recording: String, after: Duration = .seconds(3600)) throws -> (working: [Bool], said: [String]) {
        let file = try #require(Bundle.module.url(forResource: "Fixtures/\(recording)", withExtension: "jsonl"))
        var own = MindOwnTurns(), answering = false, working: [Bool] = []
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
            for event in MindStream.events(in: String(line)) {
                if case .received(let id) = event {
                    guard id == "echo-1" else { continue }
                    own.hear(event, answering: false, at: start)
                    answering = true
                    continue
                }
                own.hear(event, answering: answering, at: start)
                if case .result = event { answering = false }
            }
            working.append(own.isWorking(at: start + after))
        }
        return (working, own.take().map(\.text))
    }

    /// An agent that waits on a command of its own is off Claude Code's list until the command ends
    /// (recorded from 2.1.332, `--permission-mode auto`). It is at work all the while: ended there,
    /// it never reports.
    @Test func anAgentWaitingOnItsOwnCommandIsAtWork() throws {
        let (working, said) = try replay("agent-waits-on-its-command")
        // From the line that lists it (the third) to the one before its command's last, whose end
        // takes both off the list for a moment that `reportGrace` covers.
        #expect(working[2...11].allSatisfy { $0 }, "\(working)")
        #expect(working.last == false)
        #expect(said.count == 2 && said.last?.hasPrefix("The joke") == true)
    }

    /// One that has reported and left a command running is waited for a while, since it may have said
    /// only that it is not done, and not for ever, since it may be a server (2.1.358).
    @Test func anAgentThatLeftAServerRunningIsNotAtWork() throws {
        let (working, said) = try replay("agent-leaves-a-server")
        #expect(working[2...6].allSatisfy { $0 }, "\(working)")
        #expect(working[7] == false && working.last == false, "\(working)")
        #expect(said.count == 1)
        let soon = try replay("agent-leaves-a-server", after: MindOwnTurns.ownerGrace - .seconds(1)).working
        #expect(soon[2...15].allSatisfy { $0 } && soon.last == false, "\(soon)")
    }

    /// Its words are given once, so a save the disk refused is made again when it can be.
    @Test func wordsTheDiskRefusedAreSavedAtALaterPass() async throws {
        let rig = try Rig()
        let person = turn("mac", 1, .person, "AGENT")
        let brain = rig.brain()
        _ = try await brain.answer(request(person))
        await brain.landed(turn("mac", 2, .assistant, "echo: AGENT", parents: [person.ref]), nonce: request(person).nonce)
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.config.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.config.path) }
        try Data().write(to: rig.log.appending(path: "agent-done"))
        #expect(await eventually { await brain.unasked() != nil })
        let ledger = rig.config.appending(path: "mind.json")
        #expect(try MindLedger.load(ledger).unasked?.isEmpty != false, "the disk took it, so this shows nothing")
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.config.path)
        #expect(await brain.unasked() != nil)
        #expect(try MindLedger.load(ledger).unasked?.map(\.text) == ["Your tracker is ready."])
        await brain.shutdown()
    }

    /// Through the runner, as the hub's passes run it: the report is in the log once, with nobody
    /// having written, and the session that said it is not told it.
    @Test func aReportReachesTheLogOnceAndIsNotToldBack() async throws {
        let rig = try Rig()
        let brain = rig.brain()
        let db = InMemoryRecordDatabase(), device = DeviceID("mac"), log = TurnLog(database: db)
        let lease = PrimaryLease(database: db, device: device, endpoint: nil, probe: NoSocketProbe(),
                                 sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        _ = try await lease.acquire()
        let runner = TurnRunner(log: log, writer: try await log.writer(for: device), lease: lease, brain: brain)
        _ = try await runner.run("AGENT", model: .sonnet)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        try Data().write(to: rig.log.appending(path: "agent-done"))
        var said: Turn?
        #expect(try await eventually { said = try await runner.answerPending(model: .sonnet); return said != nil })
        #expect(said?.text == "Your tracker is ready.")
        #expect(said?.role == .assistant)
        #expect(try await runner.answerPending(model: .sonnet) == nil)
        _ = try await runner.run("thanks", model: .sonnet)
        #expect(rig.inputs.last == "thanks")
        await brain.shutdown()
    }

    /// Words nobody had read when the process was shut down, or the hub went, are the next one's to say.
    @Test func wordsLeftAtAShutdownAreKept() async throws {
        let rig = try Rig()
        let person = turn("mac", 1, .person, "AGENT")
        let brain = rig.brain()
        _ = try await brain.answer(request(person))
        await brain.landed(turn("mac", 2, .assistant, "echo: AGENT", parents: [person.ref]), nonce: request(person).nonce)
        try Data().write(to: rig.log.appending(path: "agent-done"))
        try await Task.sleep(for: .milliseconds(500))
        await brain.shutdown()
        let next = rig.brain()
        #expect(await next.unasked() == UnaskedWords(nonce: "unasked/msg_report", text: "Your tracker is ready."))
        await next.forget()
        #expect(await next.unasked() == nil)
    }

    /// What asks for another process waits for an agent at work, and is done at the turn after. The
    /// launch's arguments stand for the model, which a debug build pins.
    @Test func aChangeWaitsForAnAgentAtWork() async throws {
        let rig = try Rig()
        let changed = OSAllocatedUnfairLock(initialState: false)
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config,
                                                      claude: rig.claude, environment: rig.environment)
        configuration.extraArguments = { changed.withLock { $0 } ? ["--append-system-prompt", "B"] : [] }
        let brain = NativeBrain(configuration)
        var sequence: Int64 = 0
        func ask(_ text: String) async throws {
            sequence += 2
            let person = turn("mac", sequence, .person, text)
            let reply = try await brain.answer(request(person))
            await brain.landed(turn("mac", sequence + 1, .assistant, reply.text, parents: [person.ref]), nonce: request(person).nonce)
        }
        try await ask("AGENT")
        changed.withLock { $0 = true }
        try await ask("two")
        #expect(rig.launches.count == 1, "the agent was ended with its process")
        #expect(await brain.isWorking)
        try Data().write(to: rig.log.appending(path: "agent-done"))
        #expect(await eventually { await brain.unasked() != nil })
        #expect(await eventually { !(await brain.isWorking) })
        try await ask("three")
        #expect(rig.launches.count == 2)
        #expect(await brain.unasked()?.text == "Your tracker is ready.")
        #expect(!(await brain.isWorking))
        await brain.shutdown()
    }

    /// An update asks with no pass to read for it: a report being said, and an agent of a Mac that
    /// sleeps, are waited for, and the end of either is heard, its words kept.
    @Test func anUpdateHearsWhatNoPassHasRead() async throws {
        let h = try HubRig()
        let hub = h.hub(still: StillClock())
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().phase == .answering })
        #expect(await eventually { await hub.rests })
        try await h.phoneSays("AGENT LONG")
        await hub.trigger(.push)
        #expect(try await eventually { try await h.replies().count == 1 })
        #expect(await eventually { await hub.snapshot().lastPass?.trigger == .push })
        #expect(!(await hub.rests), "an agent is at work")
        await hub.willSleep()
        #expect(await hub.snapshot().phase == .asleep)
        #expect(!(await hub.rests), "the agent outlives the sleep")
        try Data().write(to: h.rig.log.appending(path: "agent-done"))
        // Longer than the wait for a report to begin: only its first lines, read, say it is being said.
        try await Task.sleep(for: MindOwnTurns.reportGrace + .milliseconds(500))
        #expect(!(await hub.rests), "the report is being said")
        try Data().write(to: h.rig.log.appending(path: "report-done"))
        #expect(await eventually(10) { await hub.rests }, "the report's end was not heard")
        #expect(await h.brain.unasked()?.text == "Your tracker is ready.")
        await hub.turnOff()
    }

    /// A command the person put in the note's own group stays, with whatever else the group says.
    @Test func aPersonsCommandInTheNotesGroupStays() throws {
        let made = try #require(MindHome.hooks(nil))
        var group = try #require((made["SessionStart"] as? [[String: Any]])?.first)
        let own = try #require(group["hooks"] as? [[String: Any]]), theirs = ["type": "command", "command": "echo hi"]
        group["matcher"] = "startup"
        group["hooks"] = own + [theirs]
        let starts = try #require(MindHome.hooks(["SessionStart": [group]])?["SessionStart"] as? [[String: Any]])
        #expect((starts as NSArray).isEqual(to: [["matcher": "startup", "hooks": [theirs]], ["hooks": own]] as [[String: Any]]))
    }

    /// The person's own hooks stand, an older hub's note goes, and hooks of another shape are left.
    @Test func theNoteIsOneHookBesideThePersons() throws {
        let theirs: [String: Any] = ["matcher": "startup", "hooks": [["type": "command", "command": "echo hi"]]]
        let first = try #require(MindHome.hooks(["SessionStart": [theirs], "Stop": [theirs]]))
        let again = try #require(MindHome.hooks(first))
        #expect((again as NSDictionary).isEqual(to: first))
        let starts = try #require(again["SessionStart"] as? [[String: Any]])
        #expect(starts.count == 2 && again["Stop"] != nil)
        let command = try #require((starts.last?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        let shell = Process(), pipe = Pipe()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", command]
        shell.standardOutput = pipe
        try shell.run()
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(said == MindHome.unaskedNote + "\n")
        #expect(MindHome.hooks("odd") == nil)
    }
}
