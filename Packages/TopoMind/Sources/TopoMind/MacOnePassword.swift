import Darwin
import Foundation
import TopoTools

/// `op` on this Mac, as the phone runs it in its guest (`docs/hub.md`, *1Password on the hub*):
/// installed at its pin first (`OnePasswordInstall`), then run by `OnePasswordProcess` with the
/// token in the environment of that one process alone, never an argument and never the mind's,
/// and taken out of what `op` said on stderr.
public struct MacOnePassword: OnePasswordRunning {
    public var install: @Sendable () async throws -> URL
    public var runner: @Sendable (URL, [String], String) async throws -> OnePasswordExit

    public init(install: @escaping @Sendable () async throws -> URL = { try await OnePasswordInstall.shared.ensure() },
                runner: @escaping @Sendable (URL, [String], String) async throws -> OnePasswordExit = {
                    try await OnePasswordProcess.run($0, $1, token: $2)
                }) {
        self.install = install
        self.runner = runner
    }

    /// A run cancelled while `op` is being fetched — the first run downloads it — runs nothing.
    public func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
        let op = try await install()
        try Task.checkCancellation()
        var exit = try await runner(op, arguments, token)
        exit.errors = exit.errors.replacingOccurrences(of: token, with: "[token]")
        return exit
    }
}

/// One run of `op`, one at a time: spawned with exactly the environment below in a process group
/// of its own, stdin `/dev/null`, its two streams read whole; ended with its group at `bound` or
/// when the caller is cancelled; and the daemon `op` starts whether or not caching is off — `op
/// daemon`, under a launcher in a group of its own and reparented to launchd, carrying the token —
/// ended after it.
///
/// The environment: `OP_SERVICE_ACCOUNT_TOKEN`, `OP_CACHE=false`, `OP_BIOMETRIC_UNLOCK_ENABLED=false`
/// (no reach for 1Password's app), and `OP_CONFIG_DIR`, `TMPDIR` and `HOME` a directory made for
/// the call and removed after it, with the system's path. Nothing of the hub's own environment
/// is passed on.
public enum OnePasswordProcess {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case spawn(String)
        case unfinished(Duration)
        case tooLong(Int)

        public var description: String {
            switch self {
            case .spawn(let why): "op could not be started: \(why)"
            case .unfinished(let bound): "op had not answered within \(bound), and was ended"
            case .tooLong(let bytes): "op answered more than \(bytes) bytes, and was ended"
            }
        }
    }

    public static let bound: Duration = .seconds(60)
    /// How long after `op` returns its daemon's pid file is waited for: the daemon is up some
    /// 20 ms after `op` has returned.
    public static let daemonPatience: Duration = .seconds(2)
    /// What one answer may be.
    public static let largest = 32 << 20

    /// Where each call's directory is made: the system's temporary folder for this user.
    public static var runs: URL {
        FileManager.default.temporaryDirectory.appending(path: "topo-op", directoryHint: .isDirectory)
    }

    private static let turn = Turn()

    public static func run(_ executable: URL, _ arguments: [String], token: String, bound: Duration = OnePasswordProcess.bound,
                           runs: URL = OnePasswordProcess.runs) async throws -> OnePasswordExit {
        try await turn.take()
        defer { turn.give() }
        // A caller cancelled as its turn came spawns nothing: the token goes into no process.
        try Task.checkCancellation()
        // One run on this Mac, not only in this process: another hub (one on the in-memory store
        // beside the real one) sweeps the same binary and removes the same folder.
        let held = try await hold(lockFile(for: runs))
        defer { close(held) }
        let binary = realpath(executable.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? executable.path
        // What an earlier call or an earlier hub left — a daemon, a directory — goes first: with
        // one call at a time, every process running this `op` is a leftover.
        await sweep(binary)
        let files = FileManager.default
        try? files.removeItem(at: runs)
        try files.createDirectory(at: runs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let scratch = runs.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let config = scratch.appending(path: "config", directoryHint: .isDirectory)
        try files.createDirectory(at: config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        // A cancel that landed during the sweep or the lock's wait spawns nothing either.
        try Task.checkCancellation()
        let environment = [
            "OP_SERVICE_ACCOUNT_TOKEN": token,
            "OP_CACHE": "false",
            "OP_BIOMETRIC_UNLOCK_ENABLED": "false",
            "OP_CONFIG_DIR": config.path,
            "TMPDIR": scratch.path + "/",
            "HOME": scratch.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        let child = try Child(executable: executable.path, arguments: arguments, environment: environment, directory: scratch.path)
        let ended = Flag()
        let outcome: Int32? = await withTaskCancellationHandler {
            await withTaskGroup(of: Int32?.self) { group in
                group.addTask { await child.exited() }
                group.addTask {
                    if (try? await Task.sleep(for: bound)) != nil { ended.set() }
                    child.end()
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
        } onCancel: {
            child.end()
        }
        child.end()
        // The daemon writes its pid as it starts; one not yet running at the sweep after this wait
        // is ended at the next call's.
        let pidFile = scratch.appending(path: "com.agilebits.op.\(getuid())/op-daemon.pid")
        let deadline = ContinuousClock.now + daemonPatience
        var daemon: pid_t?
        while daemon == nil, ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 {
                daemon = pid
            } else {
                await pause(.milliseconds(10))
            }
        }
        if let daemon { end(daemon) }
        await sweep(binary)
        let (output, errors, overflowed) = await child.streams(within: .seconds(2))
        try Task.checkCancellation()
        if overflowed { throw Failure.tooLong(largest) }
        guard !ended.isSet, let raw = outcome else { throw Failure.unfinished(bound) }
        let status = raw & 0x7f == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f)
        return OnePasswordExit(status: status, output: String(decoding: output, as: UTF8.self),
                               errors: String(decoding: errors, as: UTF8.self))
    }

    /// Ends a process and its group, unless the group is this hub's own.
    static func end(_ pid: pid_t) {
        let group = getpgid(pid)
        if group > 1, group != getpgrp() { kill(-group, SIGKILL) }
        kill(pid, SIGKILL)
    }

    /// The file whose lock lets one run in at a time on this Mac: beside `runs`, which each run
    /// removes and makes again.
    static func lockFile(for runs: URL) -> String {
        runs.deletingLastPathComponent().appending(path: runs.lastPathComponent + ".lock").path
    }

    /// Takes the lock on `path`, waiting while another process holds it, until the caller is
    /// cancelled. The descriptor is closed on exec, so no `op` holds it.
    static func hold(_ path: String) async throws -> Int32 {
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.spawn("its lock could not be opened: \(String(cString: strerror(errno)))") }
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                close(fd)
                throw Failure.spawn("its lock could not be taken: \(String(cString: strerror(code)))")
            }
            if Task.isCancelled {
                close(fd)
                throw CancellationError()
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return fd
    }

    /// A process found by its executable: its group is ended only where it leads one, since a
    /// process that does not lead its group shares it with something that is not this `op`.
    static func endFound(_ pid: pid_t) {
        if getpgid(pid) == pid, pid != getpgrp() { kill(-pid, SIGKILL) }
        kill(pid, SIGKILL)
    }

    /// Every running process whose executable is `binary`, ended, with a bounded wait for them to go.
    static func sweep(_ binary: String) async {
        let left = running(binary)
        guard !left.isEmpty else { return }
        left.forEach(endFound)
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, left.contains(where: MindProcess.alive) {
            await pause(.milliseconds(20))
        }
    }

    /// A wait a cancel does not cut short: the daemon is waited for and ended after a cancel too.
    static func pause(_ duration: Duration) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + duration.seconds) { continuation.resume() }
        }
    }

    /// The pids of the processes running `binary`, a resolved path.
    static func running(_ binary: String) -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(filled)).filter { pid in
            guard pid > 1, pid != getpid() else { return false }
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            guard length > 0 else { return false }
            return String(decoding: path.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) == binary
        }
    }

    /// One call at a time, in the order they came; a caller cancelled while it waits stops waiting.
    final class Turn: @unchecked Sendable {
        private let lock = NSLock()
        private var busy = false
        private var waiting: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

        func take() async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    // Asked under the lock the cancel handler takes: a cancel before this finds the
                    // task cancelled here, and one after finds the entry.
                    let now = lock.withLock { () -> Bool? in
                        if Task.isCancelled { return nil }
                        if !busy {
                            busy = true
                            return true
                        }
                        waiting.append((id, continuation))
                        return false
                    }
                    switch now {
                    case nil: continuation.resume(throwing: CancellationError())
                    case true?: continuation.resume()
                    case false?: break
                    }
                }
            } onCancel: {
                let left = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
                    return waiting.remove(at: index).continuation
                }
                left?.resume(throwing: CancellationError())
            }
        }

        func give() {
            let next = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                if waiting.isEmpty {
                    busy = false
                    return nil
                }
                return waiting.removeFirst().continuation
            }
            next?.resume()
        }
    }

    /// `op`'s process: spawned in a group of its own, its streams read whole on threads of their
    /// own, waited on by a thread of its own.
    final class Child: @unchecked Sendable {
        let pid: pid_t
        private let lock = NSLock()
        private var status: Int32?
        private var waiters: [CheckedContinuation<Int32, Never>] = []
        private var output = Data()
        private var errors = Data()
        private var overflowed = false
        private var open = 2
        private var drained: [() -> Void] = []

        init(executable: String, arguments: [String], environment: [String: String], directory: String) throws {
            var outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
            guard pipe(&outPipe) == 0 else { throw Failure.spawn(String(cString: strerror(errno))) }
            guard pipe(&errPipe) == 0 else {
                let why = String(cString: strerror(errno))
                close(outPipe[0]); close(outPipe[1])
                throw Failure.spawn(why)
            }
            for fd in [outPipe[0], errPipe[0]] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
            posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
            posix_spawn_file_actions_addchdir_np(&actions, directory)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                        | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
            posix_spawnattr_setpgroup(&attributes, 0)
            var all = sigset_t(), none = sigset_t()
            sigfillset(&all)
            sigemptyset(&none)
            posix_spawnattr_setsigdefault(&attributes, &all)
            posix_spawnattr_setsigmask(&attributes, &none)
            let argv = ([executable] + arguments).map { strdup($0) } + [nil]
            let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer {
                argv.forEach { free($0) }
                envp.forEach { free($0) }
            }
            var pid: pid_t = 0
            let code = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
            close(outPipe[1]); close(errPipe[1])
            guard code == 0 else {
                close(outPipe[0]); close(errPipe[0])
                throw Failure.spawn(String(cString: strerror(code)))
            }
            self.pid = pid
            read(outPipe[0], name: "topo.op.stdout") { $0.output.append($1) }
            read(errPipe[0], name: "topo.op.stderr") { $0.errors.append($1) }
            let child = pid
            let thread = Thread { [self] in
                var raw: Int32 = 0
                while waitpid(child, &raw, 0) == -1 && errno == EINTR {}
                let waiting = lock.withLock { () -> [CheckedContinuation<Int32, Never>] in
                    status = raw
                    defer { waiters = [] }
                    return waiters
                }
                waiting.forEach { $0.resume(returning: raw) }
            }
            thread.name = "topo.op.wait"
            thread.start()
        }

        private func read(_ fd: Int32, name: String, keep: @escaping @Sendable (Child, Data) -> Void) {
            let thread = Thread { [self] in
                var buffer = [UInt8](repeating: 0, count: 65_536)
                while true {
                    let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { break }
                    let over = lock.withLock { () -> Bool in
                        guard !overflowed else { return false }
                        keep(self, Data(buffer[0..<count]))
                        if output.count + errors.count > OnePasswordProcess.largest { overflowed = true; return true }
                        return false
                    }
                    if over { end() }
                }
                close(fd)
                let waiting = lock.withLock { () -> [() -> Void] in
                    open -= 1
                    guard open == 0 else { return [] }
                    defer { drained = [] }
                    return drained
                }
                waiting.forEach { $0() }
            }
            thread.name = name
            thread.start()
        }

        func exited() async -> Int32 {
            await withCheckedContinuation { continuation in
                let now = lock.withLock { () -> Int32? in
                    if let status { return status }
                    waiters.append(continuation)
                    return nil
                }
                if let now { continuation.resume(returning: now) }
            }
        }

        /// Ends the process and its group, once it has not been reaped: a reaped pid's group may be
        /// another's by now.
        func end() {
            lock.withLock {
                guard status == nil else { return }
                kill(-pid, SIGKILL)
                kill(pid, SIGKILL)
            }
        }

        /// Both streams, once both are closed — when `op` and whatever held them have gone — or
        /// what they had said at `bound`, for a stream something `op` started still holds.
        func streams(within bound: Duration) async -> (Data, Data, Bool) {
            let once = Once<Void>()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                once.set { continuation.resume() }
                let now = lock.withLock { () -> Bool in
                    if open == 0 { return true }
                    drained.append { once.resume(()) }
                    return false
                }
                if now { once.resume(()) }
                DispatchQueue.global().asyncAfter(deadline: .now() + bound.seconds) { once.resume(()) }
            }
            return lock.withLock { (output, errors, overflowed) }
        }
    }
}
