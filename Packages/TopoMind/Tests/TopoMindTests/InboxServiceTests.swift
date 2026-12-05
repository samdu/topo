import Foundation
import Testing
@testable import TopoMind

/// What the sources print, what was delivered, and the time, for one service.
private final class InboxRig: @unchecked Sendable {
    let lock = NSLock()
    var prints: [String: String] = [:]
    var statuses: [String: Int32] = [:]
    var delivered: [String] = []
    /// The nonce each batch was handed over under, beside `delivered`.
    var nonces: [String] = []
    /// Run as a batch is handed over, before the hand-over answers.
    var onDeliver: (@Sendable () -> Void)?
    var accepts = true
    var answering = true
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var minute = 12 * 60
    var runs = 0
    let root = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)", directoryHint: .isDirectory)

    init(_ document: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write(document)
    }

    func write(_ document: String) throws {
        try Data(document.utf8).write(to: root.appending(path: InboxDocument.fileName))
    }

    func service() -> InboxService {
        InboxService(root: root, directory: root, environment: [:],
                     ready: { [self] in lock.withLock { answering } },
                     deliver: { [self] text, nonce in
                         let (taken, hook) = lock.withLock { () -> (Bool, (@Sendable () -> Void)?) in
                             if accepts { delivered.append(text); nonces.append(nonce) }
                             return (accepts, onDeliver)
                         }
                         hook?()
                         return taken
                     },
                     run: { [self] source in
                         lock.withLock {
                             runs += 1
                             return .init(status: statuses[source.name] ?? 0, output: prints[source.name] ?? "")
                         }
                     },
                     now: { [self] in lock.withLock { clock } },
                     minuteOfDay: { [self] _ in lock.withLock { minute } })
    }

    func set(_ name: String, _ output: String) { lock.withLock { prints[name] = output } }
    func advance(_ seconds: TimeInterval) { lock.withLock { clock += seconds } }
    var told: [String] { lock.withLock { delivered } }
}

/// A wait that does not hear its task's cancellation, as a request the store has not answered.
private final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if opened { return true }
                waiter = c
                return false
            }
            if now { c.resume() }
        }
    }
    func open() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in opened = true; defer { waiter = nil }; return waiter }
        w?.resume()
    }
}

@Suite struct InboxServiceTests {
    static let two = #"{"sources":[{"name":"mail","command":"m","every":"1m"},{"name":"door","command":"d","every":"1m","urgent":true}],"flush":"10m","quiet":{"from":"23:00","to":"07:00"}}"#

    @Test func aSourcesFirstRunTellsNothingAndALaterNewLineWaitsForTheFlush() async throws {
        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        rig.set("mail", "old one\nold two")
        await inbox.tick()
        #expect(rig.told.isEmpty)
        rig.advance(61)
        rig.set("mail", "old one\nold two\nnew three")
        await inbox.tick()
        // Nothing has been flushed yet, so the first new item is told at once: the interval is since the last.
        #expect(rig.told == ["mail:\n- new three"])
        rig.advance(61)
        rig.set("mail", "old two\nnew three\nnew four")
        await inbox.tick()
        // Mutant: a line told again, or a flush before its interval.
        #expect(rig.told.count == 1)
        rig.advance(600)
        await inbox.tick()
        #expect(rig.told == ["mail:\n- new three", "mail:\n- new four"])
    }

    @Test func anUrgentItemIsToldAtOnceInQuietHoursAndAnOrdinaryOneIsNot() async throws {
        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        await inbox.tick()
        rig.lock.withLock { rig.minute = 2 * 60 }
        rig.advance(4_000)
        rig.set("mail", "a letter")
        await inbox.tick()
        #expect(rig.told.isEmpty)
        rig.advance(61)
        rig.set("door", "the doorbell")
        await inbox.tick()
        // The urgent item brings what was held with it, in the document's order.
        #expect(rig.told == ["mail:\n- a letter\n\ndoor:\n- the doorbell"])
    }

    @Test func aBatchTheMindCouldNotBeHandedIsKeptAndToldOnceAndNothingRunsWhileItIsOff() async throws {
        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        await inbox.tick()
        rig.advance(61)
        rig.set("door", "knock")
        rig.lock.withLock { rig.accepts = false }
        await inbox.tick()
        #expect(rig.told.isEmpty)
        rig.lock.withLock { rig.accepts = true; rig.answering = false }
        let runs = rig.lock.withLock { rig.runs }
        rig.advance(61)
        await inbox.tick()
        #expect(rig.lock.withLock { rig.runs } == runs)
        rig.lock.withLock { rig.answering = true }
        await inbox.tick()
        await inbox.tick()
        #expect(rig.told == ["door:\n- knock"])
        // The state on disk survives a relaunch: a new service tells nothing again.
        let again = rig.service()
        rig.advance(61)
        await again.tick()
        #expect(rig.told.count == 1)
    }

    @Test func aRefusedSourceCostsItselfAndAFailedRunTellsNothing() async throws {
        let document = InboxDocument(data: Data(#"""
        {"sources":[{"name":"ok","command":"x","every":"5m"},{"name":"bad name","command":"x","every":"5m"},
                    {"name":"fast","command":"x","every":"1s"},{"name":"ok","command":"y","every":"5m"},{"name":"none","every":"5m"}],
         "flush":"1s","quiet":{"from":"25:00","to":"07:00"}}
        """#.utf8))
        #expect(document.sources.map(\.name) == ["ok"])
        #expect(document.flush == InboxDocument.standardFlush && document.quiet == nil)
        #expect(InboxDocument(data: Data("[]".utf8)).sources.isEmpty)

        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        await inbox.tick()
        rig.advance(61)
        rig.set("door", "printed by a command that failed")
        rig.lock.withLock { rig.statuses["door"] = 1 }
        await inbox.tick()
        #expect(rig.told.isEmpty)
    }

    /// A source refused at its first runs (macOS's permission not yet given) has no baseline: its
    /// first run that succeeds is its first run, and tells nothing of what was there already.
    /// Mutant: a failed first run counted as the source's seeding, so every item is told as news
    /// once the person allows it.
    @Test func aSourceRefusedAtFirstIsSeededByItsFirstRunThatSucceeds() async throws {
        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        rig.set("door", "topo: Topo Hub is not allowed to use Reminders on this Mac.")
        rig.lock.withLock { rig.statuses["door"] = 5 }
        await inbox.tick()
        rig.advance(61)
        await inbox.tick()
        rig.lock.withLock { rig.statuses["door"] = 0 }
        rig.set("door", "r1 | Milk\nr2 | Post")
        rig.advance(61)
        await inbox.tick()
        #expect(rig.told.isEmpty)
        rig.set("door", "r1 | Milk\nr2 | Post\nr3 | Call Helen")
        rig.advance(61)
        await inbox.tick()
        #expect(rig.told == ["door:\n- r3 | Call Helen"])
    }

    /// The hub dies after the mind took a batch and before the state says so: the relaunch hands
    /// the same batch over under the same nonce, which the log has already (`HubMind.hear`).
    /// Mutant: the batch built again from the held lines and handed over under a new nonce.
    @Test func aBatchHandedOverBeforeACrashIsHandedOverAgainUnderItsOwnNonce() async throws {
        let rig = try InboxRig(Self.two)
        let state = rig.root.appending(path: "inbox-state.json")
        let atHandOver = rig.root.appending(path: "at-hand-over.json")
        let inbox = rig.service()
        await inbox.tick()
        rig.advance(61)
        rig.set("door", "knock")
        // What is on disk as the mind is handed the batch is what a crash then would leave.
        rig.lock.withLock { rig.onDeliver = { try? FileManager.default.copyItem(at: state, to: atHandOver) } }
        await inbox.tick()
        #expect(rig.told == ["door:\n- knock"])
        rig.lock.withLock { rig.onDeliver = nil }
        try FileManager.default.removeItem(at: state)
        try FileManager.default.copyItem(at: atHandOver, to: state)
        let relaunched = rig.service()
        await relaunched.tick()
        #expect(rig.told == ["door:\n- knock", "door:\n- knock"])
        let nonces = rig.lock.withLock { rig.nonces }
        #expect(nonces.count == 2 && nonces[0] == nonces[1] && !nonces[0].isEmpty)
        // And once more only: the hand-over that answered is kept.
        rig.advance(61)
        await relaunched.tick()
        #expect(rig.told.count == 2)
    }

    /// Mutant: every new line counted seen though only the last 200 were held, so the rest are
    /// never told.
    @Test func linesPastWhatABatchHoldsAreToldInALaterOne() async throws {
        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        await inbox.tick()
        rig.advance(61)
        let lines = (1...(InboxService.heldLimit + 1)).map { "item \($0)" }
        rig.set("door", lines.joined(separator: "\n"))
        await inbox.tick()
        #expect(rig.told.count == 1)
        #expect(rig.told[0].split(separator: "\n").count == InboxService.heldLimit + 1)
        #expect(rig.told[0].contains("- item 1\n") && !rig.told[0].contains("- item \(InboxService.heldLimit + 1)"))
        rig.advance(61)
        await inbox.tick()
        #expect(rig.told.count == 2 && rig.told[1] == "door:\n- item \(InboxService.heldLimit + 1)")
        rig.advance(61)
        await inbox.tick()
        #expect(rig.told.count == 2)
    }

    /// Mutant: the seen hashes cut to the newest 2,000, so a source that prints more than that
    /// has its oldest lines told as new at every run.
    @Test func aSnapshotLongerThanTheSeenLimitToldAgainTellsNothing() async throws {
        let rig = try InboxRig(Self.two)
        let inbox = rig.service()
        let snapshot = (1...(InboxService.seenLimit + 1)).map { "line \($0)" }.joined(separator: "\n")
        #expect(snapshot.utf8.count < InboxService.outputLimit)
        rig.set("door", snapshot)
        await inbox.tick()
        for _ in 0..<3 {
            rig.advance(61)
            await inbox.tick()
        }
        #expect(rig.told.isEmpty)
        rig.advance(61)
        rig.set("door", snapshot + "\nknock")
        await inbox.tick()
        #expect(rig.told == ["door:\n- knock"])
    }

    /// Mutant: a stop that cancels the loop and leaves the command it started running.
    @Test func aStoppedServiceEndsTheCommandItIsRunning() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // A second source is due behind the slow one, and prints a line.
        try Data(#"{"sources":[{"name":"slow","command":"sleep 37.9","every":"1m"},{"name":"next","command":"echo ran > next-ran; echo line","every":"1m","urgent":true}]}"#.utf8)
            .write(to: root.appending(path: InboxDocument.fileName))
        // And a batch from before is still to be handed over.
        var kept = InboxService.State()
        kept.pending = .init(id: "batch-1", text: "door:\n- knock")
        try JSONEncoder().encode(kept).write(to: root.appending(path: "inbox-state.json"))
        let told = Ended()
        let inbox = InboxService(root: root, directory: root, environment: ["PATH": "/usr/bin:/bin"],
                                 ready: { true }, deliver: { _, _ in told.set(); return true })
        await inbox.start(every: .seconds(3600))
        #expect(await eventually { await Self.running("sleep 37.9") })
        let began = Date()
        await inbox.stop()
        #expect(Date().timeIntervalSince(began) < 5)
        #expect(await !Self.running("sleep 37.9"))
        // Mutant: a tick that carries on after its stop, running the sources behind the one that
        // was ended and handing the mind a batch as the hub quits.
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "next-ran").path))
        #expect(!told.isSet)
    }

    /// The hub quits while a hand-over of the inbox's is out and does not hear its cancellation
    /// (a read of the log the store has not answered): the mind is off and the lease let go
    /// while it is still out.
    /// Mutant: a quit that waits for the inbox before it stops the mind.
    @Test func aQuitStopsTheMindWhileTheInboxsHandOverIsStillOut() async throws {
        let h = try HubRig()
        let hub = h.hub()
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().holds })
        #expect(await eventually { await hub.snapshot().phase == .answering })
        let root = FileManager.default.temporaryDirectory.appending(path: "inbox-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"{"sources":[]}"#.utf8).write(to: root.appending(path: InboxDocument.fileName))
        var kept = InboxService.State()
        kept.pending = .init(id: "batch-1", text: "door:\n- knock")
        try JSONEncoder().encode(kept).write(to: root.appending(path: "inbox-state.json"))
        let out = Ended()
        let latch = Latch()
        let inbox = InboxService(root: root, directory: root, environment: ["PATH": "/usr/bin:/bin"],
                                 ready: { true }, deliver: { _, _ in out.set(); await latch.wait(); return false })
        await inbox.start(every: .seconds(3600))
        #expect(await eventually { out.isSet })
        let quitting = Task { await hub.shutdown(stopping: inbox) }
        #expect(await eventually { await hub.snapshot().holds == false }, "the hub holds the lease while its quit waits for the inbox")
        #expect(await eventually { await hub.pid == nil }, "the mind's process outlives the quit's wait for the inbox")
        latch.open()
        await quitting.value
    }

    /// Mutant: a command with nothing watching it, which outlives a hub that crashes or is killed.
    @Test func aCommandsGroupIsEndedWhenItsWatchersLifelineCloses() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["36.7"]
        try sleeper.run()
        let watcher = try #require(MindProcess.watch(sleeper.processIdentifier))
        // What the hub's death does to the lifeline: its write end closes.
        close(watcher.lifeline)
        #expect(await eventually(5) { !sleeper.isRunning })
        #expect(await eventually(5) { gone(watcher.pid) })
    }

    static func running(_ args: String) async -> Bool {
        let found = await InboxService.shell("ps -axo args= | grep -x '\(args)' || true", in: FileManager.default.temporaryDirectory,
                                             environment: ["PATH": "/usr/bin:/bin"])
        return !found.output.isEmpty
    }

    @Test func theShellRunsACommandAndSaysItsStatus() async {
        let ran = await InboxService.shell("printf 'a\\nb\\n'; exit 3", in: FileManager.default.temporaryDirectory, environment: ["PATH": "/usr/bin:/bin"])
        #expect(ran.status == 3 && ran.output == "a\nb\n")
    }

    /// Mutant: the shell alone signalled and the pipe's end waited for, which a pipeline's last
    /// command holds open until it ends by itself.
    @Test func aPipelineThatDoesNotEndIsEndedWholeAtTheBound() async {
        let began = Date()
        let ran = await InboxService.shell("echo first; sleep 31.7 | cat", in: FileManager.default.temporaryDirectory,
                                           environment: ["PATH": "/usr/bin:/bin"], bound: 0.5)
        #expect(Date().timeIntervalSince(began) < 5)
        #expect(ran.status != 0)
        let left = await InboxService.shell("ps -axo args= | grep -x 'sleep 31.7' || true", in: FileManager.default.temporaryDirectory,
                                            environment: ["PATH": "/usr/bin:/bin"])
        #expect(left.output.isEmpty)
    }

    @Test func aCommandThatPrintsWithoutEndIsEndedPastTheLimit() async {
        let began = Date()
        let ran = await InboxService.shell("yes", in: FileManager.default.temporaryDirectory, environment: ["PATH": "/usr/bin:/bin"])
        #expect(Date().timeIntervalSince(began) < 5)
        #expect(ran.status != 0 && ran.output.utf8.count <= InboxService.outputLimit)
    }
}
