import Foundation

/// One hub on a store. The lease names a device and not a process, so two hubs running as one
/// person are two minds on one lease: a hub settles which of them runs before it starts anything.
///
/// Each hub holds a lock for its whole life (`HubLock`, an exclusive `flock` on a file in the
/// mind's root, which the system lets go when the process ends, however it ends), so which hub
/// runs is the system's word and no list of running applications is asked. The kept hub is the
/// one launchd runs as the bundle's launch agent (`docs/hub.md`, *Kept running*), the only one a
/// crash or a login brings back, so it is the one that stays: it asks the holder to quit and
/// waits for the lock, and any other hub that finds the lock held goes.
public enum HubInstance {
    /// The launch agent's label, and its property list's name in `Contents/Library/LaunchAgents`.
    public static let agentLabel = "zone.hexagon.topo.hub.agent"
    public static let agentPlist = "zone.hexagon.topo.hub.agent.plist"

    /// How long a kept hub waits for the holder to quit: past a quit's own 10 s bound.
    public static let patience: Duration = .seconds(15)

    /// The lock's file under a store's root (`MindHome.root(memory:)`).
    public static func lock(in root: URL) -> URL { root.appending(path: "hub.lock", directoryHint: .notDirectory) }

    /// Whether launchd started this process as the bundle's launch agent: launchd names the job
    /// in `XPC_SERVICE_NAME`, and gives an app opened any other way a name of its own.
    public static func isKept(environment: [String: String]) -> Bool {
        environment["XPC_SERVICE_NAME"] == agentLabel
    }

    /// Whether a hub on this store may register the agent. launchd starts the agent with none of
    /// the environment a hub on the in-memory store was opened with, so the hub it keeps is not
    /// that one: a signed build's is on the real store, and registered from a run against nothing
    /// real it would take the real store's lock, and the lease with the mind's switch on.
    public static func registers(memory: Bool) -> Bool { !memory }

    /// The defaults key a kept hub leaves as an update is about to replace and relaunch it
    /// (`docs/hub.md`, *Updates*): the updater's relaunch is no launch of launchd's, so the hub it
    /// opens hands back to the kept one.
    public static let handBackKey = "hub.update.handBack"

    /// Whether a hub at its launch starts the kept hub and exits in its place: an update left the
    /// mark, launchd did not start this one, and the agent is still registered. Any other launch
    /// is a hub's own.
    public static func handsBack(marked: Bool, kept: Bool, registered: Bool) -> Bool {
        marked && !kept && registered
    }

    /// What the hub's own executable is asked from a shell, in place of running as a hub:
    /// `TopoHub --keep on`, `off` or `status` (`docs/hub.md`, *Kept running*). A Mac with nobody
    /// at its screen has no menu to turn the switch in.
    public enum Ask: Sendable, Equatable {
        case keep(Bool)
        case status
        /// `--keep` with anything else after it.
        case unknown(String)

        /// Nil when the arguments ask nothing, which is a hub's ordinary launch.
        public static func read(arguments: [String]) -> Ask? {
            guard let flag = arguments.firstIndex(of: "--keep") else { return nil }
            let word = arguments.indices.contains(flag + 1) ? arguments[flag + 1] : ""
            switch word {
            case "on": return .keep(true)
            case "off": return .keep(false)
            case "status": return .status
            default: return .unknown(word)
            }
        }
    }

    public enum Settled: Sendable {
        /// This process is the one hub, for as long as it keeps the lock.
        case run(HubLock)
        /// Another hub holds the lock and this one is not the kept one: exit, having started nothing.
        case yield(holder: pid_t?)
        /// The kept hub asked the holder to quit and it still holds the lock: exit to be started again.
        case blocked(holder: pid_t?)
    }

    /// Takes the lock at `url`, or says what this hub does without it. The kept hub asks the
    /// holder to `quit` once and tries again every `pause` until `patience` has passed on the
    /// clock, however long the pauses and the asks themselves took.
    public static func settle(at url: URL, kept: Bool, quit: (pid_t) -> Void,
                              patience: Duration = HubInstance.patience, pause: Duration = .milliseconds(100),
                              now: () -> ContinuousClock.Instant = { .now },
                              sleep: (Duration) -> Void = HubInstance.block) throws -> Settled {
        switch try HubLock.take(at: url) {
        case .held(let lock):
            return .run(lock)
        case .taken(let holder):
            guard kept else { return .yield(holder: holder) }
            if let holder { quit(holder) }
            let deadline = now() + patience
            while now() < deadline {
                sleep(pause)
                if case .held(let lock) = try HubLock.take(at: url) { return .run(lock) }
            }
            return .blocked(holder: holder)
        }
    }

    /// The wait's own sleep: it runs before the app does, on the thread that will start it.
    public static func block(for pause: Duration) { Thread.sleep(forTimeInterval: pause.seconds) }
}

/// An exclusive lock on a file, held from `take` until `release` or the process's end. The file
/// carries the holder's pid, which is who a kept hub asks to quit; the lock itself is the truth,
/// and a pid left in a file nobody locks names nobody.
public final class HubLock: @unchecked Sendable {
    public enum Taking: Sendable {
        case held(HubLock)
        /// Another open of the file holds it; the pid it wrote, when it reads as one.
        case taken(holder: pid_t?)
    }

    public struct Failure: Error, CustomStringConvertible {
        public let call: String
        public let code: Int32
        public var description: String { "\(call): \(String(cString: strerror(code)))" }
    }

    private let descriptor: Int32
    private init(descriptor: Int32) { self.descriptor = descriptor }

    /// Opens the file, making it and its directory, and asks for the lock without waiting. The
    /// descriptor closes on exec, so no process the hub starts carries the lock past the hub.
    public static func take(at url: URL, pid: pid_t = getpid()) throws -> Taking {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure(call: "open", code: errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            defer { close(descriptor) }
            guard code == EWOULDBLOCK else { throw Failure(call: "flock", code: code) }
            var bytes = [UInt8](repeating: 0, count: 32)
            let count = pread(descriptor, &bytes, bytes.count, 0)
            let text = count > 0 ? String(decoding: bytes[..<count], as: UTF8.self) : ""
            return .taken(holder: pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil })
        }
        let text = Array("\(pid)\n".utf8)
        guard ftruncate(descriptor, 0) == 0, pwrite(descriptor, text, text.count, 0) == text.count else {
            let code = errno
            close(descriptor)
            throw Failure(call: "write", code: code)
        }
        return .held(HubLock(descriptor: descriptor))
    }

    /// Lets the lock go. The suites call it; a hub keeps its lock until it exits. Unlocked and
    /// not only closed: a child between its fork and its exec holds a copy of the descriptor, and
    /// a close alone would leave the lock standing until that exec.
    public func release() {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
