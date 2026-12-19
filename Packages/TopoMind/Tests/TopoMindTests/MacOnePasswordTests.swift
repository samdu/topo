import CryptoKit
import Foundation
import Testing
import TopoAuth
import TopoTools
@testable import TopoMind

/// A stand-in for 1Password's `op`, run as `op` is: what it does is its first argument. `env`
/// prints its arguments and environment as JSON; `daemon` leaves a process in a session of its
/// own and writes its pid where `op` writes its daemon's, holding the streams as `op daemon` may;
/// `hang` never returns; `fail` says the token on stderr and exits 3; `bare` prints with no line
/// break at the end.
private let fakeOp = #"""
#!/usr/bin/python3
import json, os, sys, time
def _alive(n):
    try:
        os.fstat(n)
        return True
    except OSError:
        return False
what = sys.argv[1] if len(sys.argv) > 1 else ""
if what == "env":
    fds = sorted(int(n) for n in os.listdir("/dev/fd") if int(n) > 2)
    open_fds = [n for n in fds if _alive(n)]
    print(json.dumps({"argv": sys.argv[1:], "env": dict(os.environ), "cwd": os.getcwd(),
                      "stdin": os.read(0, 16).decode(), "mode": os.stat(os.environ["HOME"]).st_mode & 0o777,
                      "fds": open_fds}))
elif what == "daemon":
    if os.fork() == 0:
        os.setsid()
        if os.fork() == 0:
            folder = os.path.join(os.environ["TMPDIR"], "com.agilebits.op.%d" % os.getuid())
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, "op-daemon.pid"), "w") as f:
                f.write(str(os.getpid()))
            time.sleep(120)
        os._exit(0)
    time.sleep(0.2)
    print("started")
elif what == "hang":
    time.sleep(600)
elif what == "hangkid":
    if os.fork() == 0:
        time.sleep(600)
        os._exit(0)
    time.sleep(600)
elif what == "flood":
    chunk = b"x" * 1048576
    for _ in range(40):
        sys.stdout.buffer.write(chunk)
    sys.stdout.flush()
elif what == "fail":
    sys.stderr.write("[ERROR] bad token " + os.environ.get("OP_SERVICE_ACCOUNT_TOKEN", "") + "\n")
    sys.exit(3)
elif what == "bare":
    sys.stdout.write("no line break")
"""#

private let token = "ops_mac_test_token"

/// A folder of the test's own, with the fake `op` in it.
private struct Scratch {
    let root = FileManager.default.temporaryDirectory.appending(path: "topo-op-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    var op: URL { root.appending(path: "op") }
    var runs: URL { root.appending(path: "runs", directoryHint: .isDirectory) }

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(fakeOp.utf8).write(to: op)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: op.path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite(.serialized) struct OnePasswordProcessTests {
    @Test func theTokenIsInOpsEnvironmentAloneAndItsFolderGoesAfter() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        setenv("TOPO_OP_TEST_SENTINEL", "hub", 1)
        defer { unsetenv("TOPO_OP_TEST_SENTINEL") }
        let exit = try await OnePasswordProcess.run(scratch.op, ["env", "vault", "list"], token: token, runs: scratch.runs)
        #expect(exit.status == 0)
        struct Seen: Decodable { var argv: [String]; var env: [String: String]; var cwd: String }
        let seen = try JSONDecoder().decode(Seen.self, from: Data(exit.output.utf8))
        #expect(seen.argv == ["env", "vault", "list"])
        #expect(!seen.argv.joined().contains(token), "the token is never an argument")
        #expect(seen.env["OP_SERVICE_ACCOUNT_TOKEN"] == token)
        #expect(seen.env["OP_CACHE"] == "false")
        #expect(seen.env["OP_BIOMETRIC_UNLOCK_ENABLED"] == "false")
        let folder = try #require(seen.env["HOME"])
        #expect(seen.env["OP_CONFIG_DIR"] == folder + "/config")
        #expect(seen.env["TMPDIR"] == folder + "/")
        #expect(folder.hasPrefix(scratch.runs.path))
        // Nothing of this process's own environment is handed on.
        #expect(seen.env["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(seen.env["TOPO_OP_TEST_SENTINEL"] == nil, "the hub's environment reached op")
        #expect(!FileManager.default.fileExists(atPath: folder), "the call's folder outlived it")
        struct Held: Decodable { var stdin: String; var mode: Int; var fds: [Int] }
        let held = try JSONDecoder().decode(Held.self, from: Data(exit.output.utf8))
        #expect(held.stdin == "", "op's stdin was not /dev/null")
        #expect(held.mode == 0o700, "the call's folder was not 0700")
        #expect(held.fds.isEmpty, "op inherited descriptors: \(held.fds)")
    }

    @Test func whatOpPrintsComesBackAsItPrintedIt() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let exit = try await OnePasswordProcess.run(scratch.op, ["bare"], token: token, runs: scratch.runs)
        #expect(exit.output == "no line break")
    }

    @Test func theDaemonOpLeavesIsEndedAfterIt() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        // The daemon's pid, read from where it writes it, before the call removes its folder.
        let exit = try await OnePasswordProcess.run(scratch.op, ["daemon"], token: token, runs: scratch.runs)
        #expect(exit.status == 0)
        #expect(exit.output == "started\n")
        // Every process running the fake (python) with the call's folder is gone: none is left
        // holding the streams, or the call would not have answered.
        let left = try Self.processes(mentioning: scratch.root.path)
        #expect(left.isEmpty, "left running: \(left)")
    }

    @Test func aHungOpIsEndedAtTheBound() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let started = ContinuousClock.now
        await #expect(throws: OnePasswordProcess.Failure.unfinished(.seconds(1))) {
            try await OnePasswordProcess.run(scratch.op, ["hang"], token: token, bound: .seconds(1), runs: scratch.runs)
        }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(try Self.processes(mentioning: scratch.op.path).isEmpty)
    }

    @Test func aCancelEndsOp() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let run = Task { try await OnePasswordProcess.run(scratch.op, ["hang"], token: token, runs: scratch.runs) }
        try await Self.waitForProcesses(mentioning: scratch.op.path)
        let started = ContinuousClock.now
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(try Self.processes(mentioning: scratch.op.path).isEmpty)
    }

    @Test func theTokenIsTakenOutOfWhatOpSaid() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let op = MacOnePassword(install: { scratch.op }, runner: { try await OnePasswordProcess.run($0, $1, token: $2, runs: scratch.runs) })
        let exit = try await op.run(["fail"], token: token)
        #expect(exit.status == 3)
        #expect(exit.errors == "[ERROR] bad token [token]\n")
    }

    @Test func aRunCancelledWhileOpIsFetchedRunsNothing() async throws {
        let ran = Flag()
        let fetching = AsyncStream<Void>.makeStream()
        let op = MacOnePassword(install: {
            fetching.continuation.yield()
            try? await Task.sleep(for: .seconds(1))
            return URL(filePath: "/nonexistent/op")
        }, runner: { _, _, _ in
            ran.set()
            return OnePasswordExit(status: 0, output: "", errors: "")
        })
        let run = Task { try await op.run(["vault", "list"], token: token) }
        for await _ in fetching.stream { break }
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(!ran.isSet)
    }

    /// The sweep, on a real executable at the stand-in's path: a process running it that does not
    /// lead its group is ended alone, and the group's leader, which is not `op`, is left.
    @Test func theSweepEndsOpAndNotTheGroupItSharesWithAnotherProcess() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        // A real binary, so the system names it by this path (the python stand-in is named python):
        // a copy of `sleep`, signed ad hoc, since a platform binary copied elsewhere is killed at launch.
        try FileManager.default.removeItem(at: scratch.op)
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: scratch.op)
        let sign = Process()
        sign.executableURL = URL(filePath: "/usr/bin/codesign")
        sign.arguments = ["-f", "-s", "-", scratch.op.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        #expect(sign.terminationStatus == 0)
        let binary = try #require(realpath(scratch.op.path, nil).map { defer { free($0) }; return String(cString: $0) })
        let leader = Process()
        leader.executableURL = URL(filePath: "/usr/bin/python3")
        leader.arguments = ["-c", "import os, subprocess, time; os.setpgrp(); subprocess.Popen([\"\(scratch.op.path)\", \"60\"]); time.sleep(60)"]
        try leader.run()
        defer { kill(leader.processIdentifier, SIGKILL) }
        var found: [pid_t] = []
        for _ in 0..<300 where found.isEmpty {
            found = OnePasswordProcess.running(binary)
            if found.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }
        let op = try #require(found.first)
        #expect(getpgid(op) == leader.processIdentifier, "the stand-in is not in the leader's group")
        await OnePasswordProcess.sweep(binary)
        #expect(OnePasswordProcess.running(binary).isEmpty, "the stand-in outlived the sweep")
        #expect(kill(leader.processIdentifier, 0) == 0, "the sweep ended a process that is not op")
    }

    /// A call whose caller is cancelled by the time its turn comes goes no further: no folder is
    /// made for it, so no `op` is handed the token.
    @Test func aCallCancelledAsItsTurnComesSpawnsNothing() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let run = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await OnePasswordProcess.run(scratch.op, ["env"], token: token, runs: scratch.runs)
        }
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(!FileManager.default.fileExists(atPath: scratch.runs.path), "the cancelled call made its folder")
    }

    /// One run on this Mac: a run waits while another process holds the lock beside its folder,
    /// makes nothing while it waits, stops waiting when cancelled, and goes on once it is let go.
    @Test func aRunWaitsForAnotherProcesssRunAndACancelWhileItWaitsSpawnsNothing() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let other = open(OnePasswordProcess.lockFile(for: scratch.runs), O_RDWR | O_CREAT, 0o600)
        #expect(other >= 0)
        #expect(flock(other, LOCK_EX) == 0)
        let cancelled = Task { try await OnePasswordProcess.run(scratch.op, ["env"], token: token, runs: scratch.runs) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: scratch.runs.path), "a run went ahead under another's lock")
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(!FileManager.default.fileExists(atPath: scratch.runs.path), "the cancelled run made its folder")
        let waiting = Task { try await OnePasswordProcess.run(scratch.op, ["bare"], token: token, runs: scratch.runs) }
        try await Task.sleep(for: .milliseconds(300))
        close(other)
        #expect(try await waiting.value.output == "no line break")
    }

    /// A caller cancelled while another call holds the turn stops waiting at once, however the
    /// cancel and its queueing interleave.
    @Test func aCallerCancelledBehindABusyTurnStopsWaiting() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let busy = Task { try await OnePasswordProcess.run(scratch.op, ["hang"], token: token, bound: .seconds(20), runs: scratch.runs) }
        defer { busy.cancel() }
        try await Self.waitForProcesses(mentioning: scratch.op.path)
        for _ in 0..<20 {
            let started = ContinuousClock.now
            let queued = Task { try await OnePasswordProcess.run(scratch.op, ["env"], token: token, runs: scratch.runs) }
            queued.cancel()
            await #expect(throws: CancellationError.self) { try await queued.value }
            #expect(ContinuousClock.now - started < .seconds(2), "a cancelled caller waited for the turn")
        }
    }

    /// A wait whose condition holds looks no more: one look past the last that failed, not one
    /// for every pass left.
    @Test func aWaitThatIsMetLooksNoMore() async throws {
        var looks = 0
        try await Self.waitUntil {
            looks += 1
            return looks >= 3
        }
        // Mutant: `for _ in 0..<200 where !met() { … }`, which looks 200 times.
        #expect(looks == 3)
    }

    /// What `op` started in its group goes with it, at the bound and at a cancel.
    @Test func whatOpStartedInItsGroupIsEndedWithIt() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        await #expect(throws: OnePasswordProcess.Failure.unfinished(.seconds(1))) {
            try await OnePasswordProcess.run(scratch.op, ["hangkid"], token: token, bound: .seconds(1), runs: scratch.runs)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try Self.processes(mentioning: scratch.op.path).isEmpty, "a child of op outlived the bound")
        let run = Task { try await OnePasswordProcess.run(scratch.op, ["hangkid"], token: token, runs: scratch.runs) }
        try await Self.waitForProcesses(mentioning: scratch.op.path, count: 2)
        run.cancel()
        _ = try? await run.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(try Self.processes(mentioning: scratch.op.path).isEmpty, "a child of op outlived the cancel")
    }

    /// An answer past the bound is refused, not kept.
    @Test func anAnswerPastTheBoundIsRefused() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        await #expect(throws: OnePasswordProcess.Failure.tooLong(OnePasswordProcess.largest)) {
            try await OnePasswordProcess.run(scratch.op, ["flood"], token: token, runs: scratch.runs)
        }
    }

    /// A cancel that lands as the lock is let go — past the lock's own wait — still spawns
    /// nothing: the check before the spawn, not the wait, is what stops it.
    @Test func aCancelPastTheLockSpawnsNothing() async throws {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let missing = scratch.root.appending(path: "no-such-op")
        for _ in 0..<10 {
            let other = open(OnePasswordProcess.lockFile(for: scratch.runs), O_RDWR | O_CREAT, 0o600)
            #expect(flock(other, LOCK_EX) == 0)
            let run = Task { try await OnePasswordProcess.run(missing, ["env"], token: token, runs: scratch.runs) }
            try await Task.sleep(for: .milliseconds(120))
            close(other)
            run.cancel()
            await #expect(throws: CancellationError.self) { try await run.value }
        }
    }

    /// Waits until `ps` lists at least `count` processes whose command line names `text`.
    static func waitForProcesses(mentioning text: String, count: Int = 1) async throws {
        try await waitUntil { try processes(mentioning: text).count >= count }
    }

    /// Looks at `met` until it holds, and returns as soon as it does, or without failing after 200
    /// looks 10 ms apart. A look runs on the task's thread (`ps`, for `waitForProcesses`), and
    /// `swift test` runs on a one-thread pool in validation (`mac-suite.sh`), where every other
    /// task in the process waits while it runs: a `for … where` loop goes on looking, with no
    /// suspension, for every pass left once its condition fails, about ten seconds of `ps` on a
    /// Mac with a thousand processes, every other task held back.
    static func waitUntil(_ met: () throws -> Bool) async throws {
        for _ in 0..<200 {
            if try met() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The processes whose command line names `text`, by `ps`.
    static func processes(mentioning text: String) throws -> [String] {
        let ps = Process()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-axww", "-o", "pid=,command="]
        let out = Pipe()
        ps.standardOutput = out
        try ps.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.contains(text) }
    }
}

/// The fetch, against zips of the suite's own: no test here reaches 1Password.
@Suite struct OnePasswordInstallTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "topo-op-install-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// A zip holding an `op` saying `words`, and the pin that names it.
    private func release(_ words: String, version: String = "9.9.9") throws -> (Data, OnePasswordPin) {
        let folder = root.appending(path: "release-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let op = Data("#!/bin/sh\necho \(words)\n".utf8)
        try op.write(to: folder.appending(path: "op"))
        try Data("signature".utf8).write(to: folder.appending(path: "op.sig"))
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/zip")
        zip.arguments = ["-q", "release.zip", "op", "op.sig"]
        zip.currentDirectoryURL = folder
        try zip.run()
        zip.waitUntilExit()
        let data = try Data(contentsOf: folder.appending(path: "release.zip"))
        let pin = OnePasswordPin(version: version, url: URL(string: "https://cache.agilebits.com/dist/1P/op2/pkg/v\(version)/op.zip")!,
                                 size: data.count, sha256: SHA256.hash(data: data).hex,
                                 binarySize: op.count, binarySHA256: SHA256.hash(data: op).hex)
        return (data, pin)
    }

    private final class Downloads: @unchecked Sendable {
        let lock = NSLock()
        var count = 0
        func add() { lock.withLock { count += 1 } }
        var made: Int { lock.withLock { count } }
    }

    @Test func opIsFetchedOnceAndRunsFromItsPin() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (zip, pin) = try release("one")
        let downloads = Downloads()
        let install = OnePasswordInstall(directory: root.appending(path: "op-cli"), pin: pin) { url in
            #expect(url == pin.url)
            downloads.add()
            return zip
        }
        let op = try await install.ensure()
        #expect(op == root.appending(path: "op-cli/9.9.9/op"))
        #expect(FileManager.default.isExecutableFile(atPath: op.path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "op-cli/9.9.9/op.sig").path), "only op is taken")
        _ = try await install.ensure()
        #expect(downloads.made == 1)
        // One at its pin whose mode was changed is made executable again, not fetched or refused.
        #expect(chmod(op.path, 0o644) == 0)
        #expect(try await install.ensure() == op)
        #expect(FileManager.default.isExecutableFile(atPath: op.path))
        #expect(downloads.made == 1)
        // A binary changed where it stands is not run: it is fetched again.
        try Data("#!/bin/sh\necho changed\n".utf8).write(to: op)
        _ = try await install.ensure()
        #expect(downloads.made == 2)
        #expect(try String(contentsOf: op, encoding: .utf8).contains("echo one"))
    }

    @Test func aZipThatIsNotThePinnedOneIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, pin) = try release("one")
        let (other, _) = try release("two")
        let install = OnePasswordInstall(directory: root.appending(path: "op-cli"), pin: pin) { _ in other }
        await #expect(throws: OnePasswordInstall.Failure.self) { try await install.ensure() }
        #expect(!FileManager.default.fileExists(atPath: install.binary.path))
    }

    @Test func anOpThatIsNotThePinnedOneIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (zip, pinned) = try release("one")
        var pin = pinned
        pin.binarySHA256 = String(repeating: "0", count: 64)
        let install = OnePasswordInstall(directory: root.appending(path: "op-cli"), pin: pin) { _ in zip }
        await #expect(throws: OnePasswordInstall.Failure.pin("the op in the zip is not the one pinned")) { try await install.ensure() }
        #expect(!FileManager.default.fileExists(atPath: install.binary.path))
    }

    @Test func anotherVersionIsRemovedOnceThisOneIsIn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "op-cli/1.0.0", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let (zip, pin) = try release("one")
        _ = try await OnePasswordInstall(directory: root.appending(path: "op-cli"), pin: pin) { _ in zip }.ensure()
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test func aCallerCancelledStopsWaitingAndTheFetchGoesOn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (zip, pin) = try release("one")
        let gate = AsyncStream<Void>.makeStream()
        let downloads = Downloads()
        let install = OnePasswordInstall(directory: root.appending(path: "op-cli"), pin: pin) { _ in
            downloads.add()
            for await _ in gate.stream { break }
            return zip
        }
        let waiting = Task { try await install.ensure() }
        for _ in 0..<200 where downloads.made == 0 { try await Task.sleep(for: .milliseconds(5)) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        gate.continuation.yield()
        _ = try await install.ensure()
        #expect(downloads.made == 1, "the second caller joined the fetch the first left")
    }

    @Test func onlyOnePasswordsHostOverHTTPSIsAsked() {
        #expect(OnePasswordInstall.allows(OnePasswordPin.arm64.url))
        #expect(OnePasswordInstall.allows(OnePasswordPin.x86_64.url))
        #expect(!OnePasswordInstall.allows(URL(string: "http://cache.agilebits.com/x.zip")))
        #expect(!OnePasswordInstall.allows(URL(string: "https://cache.agilebits.com.example/x.zip")))
        #expect(!OnePasswordInstall.allows(URL(string: "https://example.com/x.zip")))
    }

    /// The hub's `op` is the release the phone's guest runs: the pin's version is the phone's
    /// `op-cli` entry's.
    @Test func thePinIsThePhonesRelease() throws {
        let models = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../Apps/Topo/Resources/models.json")
        struct Manifest: Decodable { struct Entry: Decodable { var id: String; var version: String? }; var models: [Entry] }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: models))
        let phone = try #require(manifest.models.first { $0.id == "op-cli" }?.version)
        #expect(OnePasswordPin.arm64.version == phone)
        #expect(OnePasswordPin.x86_64.version == phone)
        #expect(OnePasswordPin.arm64.url.lastPathComponent == "op_darwin_arm64_v\(phone).zip")
        #expect(OnePasswordPin.x86_64.url.lastPathComponent == "op_darwin_amd64_v\(phone).zip")
    }
}
