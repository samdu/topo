import Foundation
import Testing
import TopoCore
import TopoTurn
@testable import TopoMind

/// Counts the asks of a closure, from any task.
private final class Asks: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

@Suite(.serialized) struct MindProcessWriteTests {
    /// A process that never reads its stdin, and a line past the pipe's capacity.
    private func deaf() throws -> (MindProcess, String) {
        let process = try MindProcess(executable: "/bin/sleep", arguments: ["47.3"], environment: ["PATH": "/usr/bin:/bin"],
                                      directory: FileManager.default.temporaryDirectory.path)
        return (process, String(repeating: "x", count: 1_000_000))
    }

    /// Mutant: a blocking write, which a process that has stopped reading holds for good, and
    /// with it the pass and every stop that waits for the pass.
    @Test func aWriteToAProcessThatDoesNotReadGivesUpAtItsBound() async throws {
        let (process, line) = try deaf()
        let began = ContinuousClock.now
        await #expect(throws: MindProcessError.self) { try await process.write(line, within: .milliseconds(300)) }
        #expect(ContinuousClock.now - began < .seconds(3))
        // The line was left part written, so the input is closed: nothing more is written to it.
        await #expect(throws: MindProcessError.self) { try await process.write("more", within: .milliseconds(300)) }
        _ = await process.terminate()
        #expect(gone(process.pid))
    }

    /// Mutant: a write that does not hear its task's cancellation, so a stop waits out the bound.
    @Test func aCancelledWriteEndsWithoutWaitingForItsBound() async throws {
        let (process, line) = try deaf()
        let writing = Task { try await process.write(line, within: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(200))
        let began = ContinuousClock.now
        writing.cancel()
        await #expect(throws: MindProcessError.self) { try await writing.value }
        #expect(ContinuousClock.now - began < .seconds(3))
        _ = await process.terminate()
        #expect(gone(process.pid))
    }

    /// Mutant: cancellation asked only once the pipe is full, so a line whose task was cancelled
    /// while it waited for the queue is written whole to a process with room for it.
    @Test func aWriteCancelledBeforeItsTurnOnTheQueueWritesNothing() async throws {
        let (process, _) = try deaf()
        let held = DispatchSemaphore(value: 0)
        process.writes.async { held.wait() }
        let writing = Task { try await process.write("a turn", within: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(200))
        writing.cancel()
        held.signal()
        await #expect(throws: MindProcessError.self) { try await writing.value }
        _ = await process.terminate()
        #expect(gone(process.pid))
    }

    /// Mutant: the bound asked only once the pipe is full.
    @Test func aWriteWhoseBoundIsUpIsNotBegun() async throws {
        let (process, _) = try deaf()
        await #expect(throws: MindProcessError.self) { try await process.write("a turn", within: .zero) }
        _ = await process.terminate()
        #expect(gone(process.pid))
    }

    /// A teardown does not wait behind a write that is waiting on a full pipe.
    @Test func aTeardownEndsAProcessWithAWriteWaiting() async throws {
        let (process, line) = try deaf()
        let writing = Task { try? await process.write(line, within: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(200))
        let began = ContinuousClock.now
        _ = await process.terminate()
        _ = await writing.value
        #expect(ContinuousClock.now - began < .seconds(8))
        #expect(gone(process.pid))
    }

    /// Claude Code stops reading its stdin with a turn too long for the pipe on its way in.
    /// Mutant: a write that blocks, so the pass never ends, the switch's stop waits for it for
    /// good, and the mind keeps renewing a lease it answers nothing under.
    @Test func theSwitchGoesOffWhileATurnsWriteWaitsOnAMindThatDoesNotRead() async throws {
        let h = try HubRig(["FAKE_DEAF": "1"])
        let hub = h.hub()
        await hub.turnOn()
        #expect(await eventually { await hub.snapshot().holds })
        try await h.phoneSays(String(repeating: "long words ", count: 100_000))
        // The pass is in the write: the process is up and has taken no input.
        #expect(await eventually { await hub.pid != nil })
        let pid = try #require(await hub.pid)
        try await Task.sleep(for: .milliseconds(500))
        #expect(h.rig.inputs.isEmpty)
        let began = ContinuousClock.now
        await hub.turnOff()
        #expect(ContinuousClock.now - began < .seconds(8), "the stop waited on the write")
        #expect(gone(pid))
        #expect(await hub.lease.held == nil)
    }

    /// Mutant: the resident labelled with the launch arguments read again once it had started,
    /// so a document changed while it started is taken as installed and never is.
    @Test func aResidentStandsForTheArgumentsItWasStartedWith() async throws {
        let rig = try Rig()
        let asks = Asks()
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config, claude: rig.claude,
                                                      environment: rig.environment)
        // The document says A when the start reads it, and B from then on.
        configuration.extraArguments = { asks.next() == 1 ? ["--append-system-prompt", "A"] : ["--append-system-prompt", "B"] }
        let brain = NativeBrain(configuration)
        let first = turn("phone", 1, .person, "hello")
        let reply = try await brain.answer(request(first))
        await brain.landed(turn("mac", 1, .assistant, reply.text, parents: [first.ref]), nonce: request(first).nonce)
        #expect(rig.launches.count == 1 && rig.launches[0].suffix(2) == ["--append-system-prompt", "A"])
        let second = turn("phone", 2, .person, "again", parents: [first.ref])
        _ = try await brain.answer(request(second))
        #expect(rig.launches.count == 2, "the changed document started no process")
        #expect(rig.launches.last?.suffix(2) == ["--append-system-prompt", "B"])
        await brain.shutdown()
    }

    /// The vault's folder is among the directories Claude Code is started with, and a vault that
    /// moved is, from the next turn, in a process of its own.
    @Test func aFolderThatMovesIsTheNextTurnsProcess() async throws {
        let rig = try Rig()
        let asks = Asks()
        var configuration = NativeBrain.Configuration(workingDirectory: rig.work, configDirectory: rig.config, claude: rig.claude,
                                                      environment: rig.environment)
        configuration.folders = { asks.next() < 3 ? ["/tmp/old vault"] : ["/tmp/new vault"] }
        let brain = NativeBrain(configuration)
        var before: TurnRef?
        for (n, folder, launches) in [(Int64(1), "/tmp/old vault", 1), (2, "/tmp/old vault", 1), (3, "/tmp/new vault", 2)] {
            let asked = turn("phone", n, .person, "hello", parents: before.map { [$0] } ?? [])
            let reply = try await brain.answer(request(asked))
            await brain.landed(turn("mac", n, .assistant, reply.text, parents: [asked.ref]), nonce: request(asked).nonce)
            #expect(rig.launches.count == launches)
            #expect(rig.launches.last?.suffix(2) == ["--settings", #"{"permissions":{"additionalDirectories":["\#(folder)"]}}"#])
            before = asked.ref
        }
        await brain.shutdown()
    }

    /// Claude Code takes the last `--settings` alone, so the document's and the folders' are one.
    @Test func theDocumentsSettingsAndTheFoldersAreOne() throws {
        let rig = try Rig()
        let theirs = #"{"model":"x","permissions":{"additionalDirectories":["/a"],"deny":["WebFetch"]}}"#
        try Data(theirs.utf8).write(to: rig.work.appending(path: "mine.json"))
        let both = #"{"model":"x","permissions":{"additionalDirectories":["/a","/v"],"deny":["WebFetch"]}}"#
        for given in [theirs, "mine.json"] {
            let made = NativeBrain.letting(into: ["/v"], ["--mcp-config", "m", "--settings", given, "--channels", "c"], from: rig.work)
            #expect(made == ["--settings", both, "--mcp-config", "m", "--channels", "c"])
        }
        #expect(NativeBrain.letting(into: [], ["--settings", theirs], from: rig.work) == ["--settings", theirs])
        #expect(NativeBrain.letting(into: ["/v"], ["--settings", "gone.json"], from: rig.work) == ["--settings", "gone.json"])
    }
}
