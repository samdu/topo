import CryptoKit
import Foundation
import TopoCore

/// What the mind has asked the hub to watch for it: `inbox.json` in the mind's root.
///
///     {"sources": [{"name": "mail", "command": "…", "every": "15m", "urgent": false}],
///      "flush": "2h", "quiet": {"from": "23:00", "to": "07:00"}}
///
/// The mind writes it; the hub reads it at every tick, so a change needs no restart. A source is
/// a shell command that prints what there is, one item a line. Each value is checked where it is
/// read, and a source that is refused costs itself and no other: a document that is missing or
/// is not this shape has no sources.
public struct InboxDocument: Sendable, Equatable {
    public struct Source: Sendable, Equatable {
        public var name: String
        public var command: String
        /// How often the command is run.
        public var every: TimeInterval
        /// Whether a new item is told at once, at any hour, or waits for the flush.
        public var urgent: Bool
    }

    public static let fileName = "inbox.json"
    public static let everyRange: ClosedRange<TimeInterval> = 60...86_400
    public static let flushRange: ClosedRange<TimeInterval> = 300...86_400
    public static let standardFlush: TimeInterval = 7_200
    public static let sourceLimit = 24

    public var sources: [Source] = []
    /// How long new items that are not urgent wait together before the mind is told.
    public var flush = InboxDocument.standardFlush
    /// Minutes of the day between which nothing but an urgent item is told; nil for none.
    public var quiet: (from: Int, to: Int)?

    public static func == (a: InboxDocument, b: InboxDocument) -> Bool {
        a.sources == b.sources && a.flush == b.flush && a.quiet?.from == b.quiet?.from && a.quiet?.to == b.quiet?.to
    }

    public init() {}

    public init(data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        var names: Set<String> = []
        for case let entry as [String: Any] in object["sources"] as? [Any] ?? [] where sources.count < Self.sourceLimit {
            guard let name = entry["name"] as? String, Self.isName(name), !names.contains(name),
                  let command = entry["command"] as? String, !command.allSatisfy(\.isWhitespace), command.count <= 4_000,
                  let every = (entry["every"] as? String).flatMap(Self.seconds), Self.everyRange.contains(every) else { continue }
            names.insert(name)
            sources.append(Source(name: name, command: command, every: every, urgent: entry["urgent"] as? Bool ?? false))
        }
        if let said = (object["flush"] as? String).flatMap(Self.seconds), Self.flushRange.contains(said) { flush = said }
        if let hours = object["quiet"] as? [String: Any], let from = (hours["from"] as? String).flatMap(Self.minute),
           let to = (hours["to"] as? String).flatMap(Self.minute), from != to {
            quiet = (from, to)
        }
    }

    public static func read(at file: URL) -> InboxDocument {
        (try? Data(contentsOf: file)).map(InboxDocument.init(data:)) ?? InboxDocument()
    }

    /// A name is letters, digits, `-` and `_`: it heads the source's items in a batch.
    static func isName(_ name: String) -> Bool {
        (1...40).contains(name.count) && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// `90s`, `15m`, `2h`.
    static func seconds(_ text: String) -> TimeInterval? {
        guard let unit = text.last, let count = Double(text.dropLast()), count.isFinite, count > 0 else { return nil }
        switch unit {
        case "s": return count
        case "m": return count * 60
        case "h": return count * 3_600
        default: return nil
        }
    }

    /// `23:00` as minutes of the day.
    static func minute(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    /// Whether `minuteOfDay` is in the quiet hours, which may run over midnight.
    func isQuiet(_ minuteOfDay: Int) -> Bool {
        guard let quiet else { return false }
        return quiet.from < quiet.to ? (quiet.from..<quiet.to).contains(minuteOfDay)
            : minuteOfDay >= quiet.from || minuteOfDay < quiet.to
    }
}

/// The hub's inbox: runs the document's sources on their schedules, keeps what each has printed
/// before from being told again, holds new items together, and hands the mind a batch
/// (`HubMind.hear`) at once for an urgent source's item and otherwise when the flush interval has
/// passed outside the quiet hours.
///
/// A source's first run tells nothing: what it prints then is what was already there. An item is
/// a line, known again by its hash, so the state on disk holds no line that has been told. A
/// batch the mind could not be handed is kept and offered again at the next tick, and nothing is
/// run while the mind is not answering, so nothing piles up for a mind that is off.
public actor InboxService {
    public struct Ran: Sendable {
        public var status: Int32
        public var output: String
        public init(status: Int32, output: String) {
            self.status = status
            self.output = output
        }
    }

    struct State: Codable, Equatable {
        /// Hashes of the lines each source has printed, newest last.
        var seen: [String: [String]] = [:]
        /// The sources that have run once.
        var seeded: Set<String> = []
        var lastRun: [String: Date] = [:]
        /// New lines not yet told, by source, in the order they came.
        var held: [String: [String]] = [:]
        /// Whether something held came from an urgent source.
        var urgent = false
        var lastFlush: Date?
        /// The batch being handed to the mind: kept, with the nonce its turn is written under,
        /// from before the hand-over until after it, so a hub that dies between the mind's taking
        /// it and this file saying so hands over the same batch under the same nonce, which the
        /// log has already.
        var pending: Pending?

        struct Pending: Codable, Equatable {
            var id: String
            var text: String
        }
    }

    public static let seenLimit = 2_000
    public static let heldLimit = 200
    public static let lineLimit = 600
    public static let outputLimit = 64_000
    public static let runBound: TimeInterval = 60

    private let document: URL
    private let stateFile: URL
    private let ready: @Sendable () async -> Bool
    private let deliver: @Sendable (_ text: String, _ nonce: String) async -> Bool
    private let run: @Sendable (InboxDocument.Source) async -> Ran
    private let now: @Sendable () -> Date
    private let minuteOfDay: @Sendable (Date) -> Int
    private var state: State
    private var loop: Task<Void, Never>?

    /// - Parameters:
    ///   - root: the mind's root, where the document and the state are.
    ///   - ready: whether the mind answers now; nothing runs while it does not.
    ///   - deliver: hands the mind a batch under the nonce its turn is written under; false keeps
    ///     it, and its nonce, for the next tick.
    ///   - run: runs a source's command; the default is `/bin/sh -c` in `directory` with `environment`.
    public init(root: URL, directory: URL, environment: [String: String],
                ready: @escaping @Sendable () async -> Bool,
                deliver: @escaping @Sendable (_ text: String, _ nonce: String) async -> Bool,
                run: (@Sendable (InboxDocument.Source) async -> Ran)? = nil,
                now: @escaping @Sendable () -> Date = { Date() },
                minuteOfDay: @escaping @Sendable (Date) -> Int = { date in
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                    return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                }) {
        document = root.appending(path: InboxDocument.fileName)
        stateFile = root.appending(path: "inbox-state.json")
        self.ready = ready
        self.deliver = deliver
        self.run = run ?? { await InboxService.shell($0.command, in: directory, environment: environment) }
        self.now = now
        self.minuteOfDay = minuteOfDay
        state = (try? Data(contentsOf: stateFile)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    /// Ticks every `interval` until `stop`.
    public func start(every interval: Duration = .seconds(30)) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// Stops the loop and returns once it has: a source's command still running is ended, its
    /// whole group, within a second of the cancellation (`shell`).
    public func stop() async {
        let running = loop
        loop = nil
        running?.cancel()
        await running?.value
    }

    /// One pass: the sources that are due are run, and what is held is told if it is time.
    public func tick() async {
        guard await ready() else { return }
        let document = InboxDocument.read(at: self.document)
        let before = state
        let names = Set(document.sources.map(\.name))
        // A source taken out of the document takes what it knew with it, so one put back starts again.
        for gone in Set(state.seen.keys).union(state.seeded).union(state.held.keys) where !names.contains(gone) {
            state.seen[gone] = nil
            state.seeded.remove(gone)
            state.lastRun[gone] = nil
            state.held[gone] = nil
        }
        for source in document.sources {
            if let last = state.lastRun[source.name], now().timeIntervalSince(last) < source.every { continue }
            // Asked before each source: a mind that stopped mid-tick, or a service stopped, runs
            // no more of them.
            guard !Task.isCancelled, await ready() else { break }
            let began = now()
            let ran = await run(source)
            // A stop that came while the command ran ended it: what it printed is not believed,
            // it is run again in its turn, no more are run and nothing is handed over.
            guard !Task.isCancelled else { break }
            state.lastRun[source.name] = began
            take(ran, from: source)
        }
        if !Task.isCancelled { await flush(document) }
        if state != before { save() }
    }

    private func take(_ ran: Ran, from source: InboxDocument.Source) {
        guard ran.status == 0 else {
            // A command that failed printed nothing to be believed; the mind hears of it once it is seeded.
            Perf.mark("hub.inbox.ran \(source.name) status=\(ran.status)")
            return
        }
        let old = state.seen[source.name] ?? []
        let known = Set(old)
        let first = !state.seeded.contains(source.name)
        // A line is counted seen only once it is held to be told (or was there at the first run):
        // one there is no room to hold is left unseen, so a later run finds it new again.
        var room = Self.heldLimit - (state.held[source.name]?.count ?? 0)
        var printed: [String] = []
        var inOutput: Set<String> = []
        var fresh: [String] = []
        var over = 0
        for line in ran.output.prefix(Self.outputLimit).split(separator: "\n") {
            let line = String(line.trimmingCharacters(in: .whitespaces).prefix(Self.lineLimit))
            guard !line.isEmpty else { continue }
            let hash = Self.hash(line)
            guard inOutput.insert(hash).inserted else { continue }
            if known.contains(hash) || first {
                printed.append(hash)
            } else if room > 0 {
                room -= 1
                printed.append(hash)
                fresh.append(line)
            } else {
                over += 1
            }
        }
        // Every line of this run that is seen stays seen, however many they are, so a source that
        // prints the same again tells nothing; lines it no longer prints are remembered up to the
        // limit, newest last.
        let now = Set(printed)
        let older = old.filter { !now.contains($0) }
        state.seen[source.name] = Array(older.suffix(max(0, Self.seenLimit - printed.count))) + printed
        state.seeded.insert(source.name)
        Perf.mark("hub.inbox.ran \(source.name) status=0 new=\(fresh.count)\(over > 0 ? " over=\(over)" : "")\(first ? " first" : "")")
        guard !fresh.isEmpty else { return }
        state.held[source.name] = (state.held[source.name] ?? []) + fresh
        if source.urgent { state.urgent = true }
    }

    private func flush(_ document: InboxDocument) async {
        if state.pending == nil {
            let held = document.sources.compactMap { source in state.held[source.name].map { (source.name, $0) } }.filter { !$0.1.isEmpty }
            guard !held.isEmpty else { return }
            let since = state.lastFlush.map { now().timeIntervalSince($0) } ?? .infinity
            let why: String
            if state.urgent {
                why = "urgent"
            } else if since >= document.flush, !document.isQuiet(minuteOfDay(now())) {
                why = "timer"
            } else {
                return
            }
            let text = held.map { name, lines in "\(name):\n" + lines.map { "- \($0)" }.joined(separator: "\n") }.joined(separator: "\n\n")
            // The batch and its nonce are on disk before the mind is handed them, and what was
            // held is the batch's from here: a line that comes meanwhile is the next batch's.
            let unbatched = state
            state.pending = .init(id: UUID().uuidString.lowercased(), text: text)
            state.held = [:]
            state.urgent = false
            guard save() else {
                // Not kept, so not handed over: a hand-over this file does not know of is one a
                // relaunch would make again under another nonce. The lines stay held.
                state = unbatched
                Perf.mark("hub.inbox.flush.unkept")
                return
            }
            Perf.mark("hub.inbox.batch why=\(why) sources=\(held.count) lines=\(held.reduce(0) { $0 + $1.1.count })")
        }
        guard let pending = state.pending, !Task.isCancelled else { return }
        guard await deliver(pending.text, pending.id) else {
            Perf.mark("hub.inbox.flush.refused")
            return
        }
        Perf.mark("hub.inbox.flushed")
        state.pending = nil
        state.lastFlush = now()
    }

    @discardableResult
    private func save() -> Bool {
        guard let data = try? JSONEncoder().encode(state), (try? data.write(to: stateFile, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateFile.path)
        return true
    }

    static func hash(_ line: String) -> String {
        SHA256.hash(data: Data(line.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Runs `command` with `/bin/sh -c` in a process group of its own, and ends the whole group at
    /// `bound` or once it has printed more than `outputLimit`: its status and what it printed. A
    /// command ended either way has a status that is not zero, so it tells nothing. The wait is on
    /// the clock and not on the pipe's end, which a child the shell started can hold open after it.
    ///
    /// The group does not outlive the hub or the service: a cancelled call ends it within a second
    /// (`InboxService.stop`, the hub's quit), and a watcher process of its own (`MindProcess.watch`,
    /// the mind's) ends it when this process goes any other way, a crash or a kill included.
    public static func shell(_ command: String, in directory: URL, environment: [String: String],
                             bound: TimeInterval = runBound) async -> Ran {
        let stopped = Flag()
        // A call already cancelled starts nothing.
        guard !Task.isCancelled else { return Ran(status: 124, output: "") }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: spawn(command, in: directory, environment: environment, bound: bound,
                                                         stopped: stopped))
                }
            }
        } onCancel: {
            stopped.set()
        }
    }

    private static func spawn(_ command: String, in directory: URL, environment: [String: String], bound: TimeInterval,
                              stopped: Flag) -> Ran {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return Ran(status: 127, output: "") }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group, so the bound reaches what the shell starts; every other descriptor of
        // this process closed in it; signals at their defaults and none blocked.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        let argv = ["/bin/sh", "-c", command].map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, envp)
        close(fds[1])
        guard code == 0 else {
            close(fds[0])
            return Ran(status: 127, output: "")
        }
        let watcher = MindProcess.watch(pid)
        let deadline = Date().addingTimeInterval(bound)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var cut = false
        reading: while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 || data.count > outputLimit || stopped.isSet {
                cut = true
                break
            }
            var waiting = pollfd(fd: fds[0], events: Int16(POLLIN), revents: 0)
            let ready = poll(&waiting, 1, Int32(min(left, 1) * 1000) + 1)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            if ready < 0 { break }
            let got = read(fds[0], &buffer, buffer.count)
            if got > 0 { data.append(buffer, count: got) } else if got == 0 || errno != EINTR { break reading }
        }
        close(fds[0])
        // The shell may outlive its output's end: it is waited for until the bound and no longer.
        // It is looked at and not reaped (`WNOWAIT`), so its pid still names its group when the
        // group is signalled: a reaped pid could be another process's by then.
        while !cut {
            var info = siginfo_t()
            let answer = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if answer == 0 && info.si_pid == pid { break }
            if answer < 0 && errno != EINTR { break }
            if deadline.timeIntervalSinceNow <= 0 || stopped.isSet { cut = true; break }
            usleep(10_000)
        }
        // Whatever of the group is left goes, a child the shell left behind included; then the
        // shell is reaped.
        kill(-pid, SIGKILL)
        // The watcher goes without acting: killed before its lifeline is closed.
        if let watcher {
            kill(watcher.pid, SIGKILL)
            close(watcher.lifeline)
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let exited = status & 0x7f == 0
        let said = exited ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return Ran(status: cut && said == 0 ? 124 : said, output: String(decoding: data.prefix(outputLimit), as: UTF8.self))
    }
}
