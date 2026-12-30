#if DEBUG
import Foundation
import TopoAuth
import TopoCore
#if os(iOS)
import TopoCoreTesting
import UIKit
#endif

/// What a debug build takes from its launch environment, so a simulator can be signed in and made
/// to say something without anybody touching the screen. None of it exists in a release build: the
/// whole file is behind `#if DEBUG`, and the model every turn goes to is pinned to Haiku by
/// `ClaudeModel.pinned`, which is behind the same flag.
///
/// The token arrives in the launch environment or served once over the host's loopback — not a
/// scheme, not a file the app reads, not a build setting — and the app keeps it in memory alone.
/// `scripts/simulator-run.sh` reads it from the vault and serves it once on the loopback, handing
/// the app only the port and the nonce (`servedToken`), because the simulator's own log records
/// a launch's environment, and a UI test's result bundle records the environment its test
/// launches the app with.
enum DebugRun {
    static let tokenVariable = "TOPO_CLAUDE_SETUP_TOKEN"
    static let tokenPortVariable = "TOPO_DEBUG_TOKEN_PORT"
    static let tokenNonceVariable = "TOPO_DEBUG_TOKEN_NONCE"
    static let sendVariable = "TOPO_DEBUG_SEND"
    static let earVariable = "TOPO_DEBUG_EAR"
    static let voiceVariable = "TOPO_DEBUG_VOICE"
    static let keepSpokenVariable = "TOPO_DEBUG_KEEP_SPOKEN"
    static let replyDelayVariable = "TOPO_DEBUG_REPLY_DELAY"
    static let pressStallVariable = "TOPO_DEBUG_PRESS_STALL"
    static let loopVariable = "TOPO_DEBUG_LOOP_SECONDS"
    static let outboxVariable = "TOPO_DEBUG_OUTBOX"
    static let lookVariable = "TOPO_DEBUG_LOOK"
    static let softwareKeyboardVariable = "TOPO_DEBUG_SOFTWARE_KEYBOARD"
    static let transcriptVariable = "TOPO_DEBUG_TRANSCRIPT"
    static let workVariable = "TOPO_DEBUG_WORK"
    static let tuningVariable = "TOPO_DEBUG_TUNING"
    static let noticesVariable = "TOPO_DEBUG_NOTICES"
    static let setupVariable = "TOPO_DEBUG_SETUP"
    static let logVariable = "TOPO_DEBUG_LOG"
    #if os(iOS)
    /// `TOPO_DEBUG_LOG=<empty|unread|slow>`: the log the chat's harness reads and writes, in place
    /// of iCloud's, so a run reaches the chat's two screens before there is a conversation.
    /// `empty` answers every read with nothing, which is a log with no turns, and `unread`
    /// fails every read, so the chat stays as it is before its first one. Neither takes a
    /// save: what is said stays on the line, drawn as a turn on its way. `slow` is a new phone's:
    /// a long conversation (`SlowLog`) whose zone feed answers nothing for its first 45 seconds, and
    /// a save is taken. Nil when the variable is absent or names none.
    static func log(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> (any RecordDatabase)? {
        switch environment[logVariable] {
        case "empty": StandInLog(reads: true)
        case "unread": StandInLog(reads: false)
        case "slow": SlowLog()
        default: nil
        }
    }

    /// Two thousand turns in memory, and a zone feed that takes 45 seconds from its first asking, as
    /// iCloud's does on a phone with no copy of the log (`ZoneMirror`).
    actor SlowLog: RecordDatabase {
        static let exchanges = 1000
        static let wait: Duration = .seconds(45)
        private let base = InMemoryRecordDatabase()
        private var seeding: Task<Void, Never>?
        private var ready: Task<Void, Never>?

        private func seeded() async {
            let task = seeding ?? Task { [base] in
                let log = TurnLog(database: base)
                let start = Date().addingTimeInterval(-Double(Self.exchanges) * 600)
                var last: [TurnRef] = []
                guard let phone = try? await log.writer(for: DeviceID("ios-earlier")),
                      let mac = try? await log.writer(for: DeviceID("mac-earlier")) else { return }
                for n in 1...Self.exchanges {
                    let at = start.addingTimeInterval(Double(n) * 600)
                    guard let person = try? await phone.append(.person, "Question \(n)", parents: last, at: at),
                          let reply = try? await mac.append(.assistant, "Answer \(n)", parents: [person.ref], at: at.addingTimeInterval(5))
                    else { return }
                    last = [reply.ref]
                }
            }
            seeding = task
            await task.value
        }

        func save(_ records: [Record]) async throws -> [Record] { await seeded(); return try await base.save(records) }
        func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { await seeded(); return try await base.fetch(ids) }
        func query(_ query: RecordQuery) async throws -> [Record] { await seeded(); return try await base.query(query) }
        func records(ofType type: String) async throws -> [Record] {
            await seeded()
            let task = ready ?? Task { try? await Task.sleep(for: Self.wait) }
            ready = task
            await task.value
            return try await base.records(ofType: type)
        }
    }

    /// A database holding nothing, out of reach for every save, and for every read too unless
    /// `reads`.
    private struct StandInLog: RecordDatabase {
        struct OutOfReach: Error {}
        var reads: Bool
        private func read<Found>(_ nothing: Found) throws -> Found {
            guard reads else { throw RecordDatabaseError.unavailable(underlying: OutOfReach()) }
            return nothing
        }
        func save(_ records: [Record]) async throws -> [Record] { throw RecordDatabaseError.unavailable(underlying: OutOfReach()) }
        func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { try read([:]) }
        func query(_ query: RecordQuery) async throws -> [Record] { try read([]) }
        func records(ofType type: String) async throws -> [Record] { try read([]) }
    }

    /// `TOPO_DEBUG_SOFTWARE_KEYBOARD=1`: the keyboard on the screen even in a simulator with the
    /// Mac's keyboard connected, which is how a simulator starts. With the Mac's keyboard nothing
    /// rises and the screen's safe area never changes, and the glass goes short on the keyboard's
    /// own safe area (`KeyboardInset`), so a suite pressing the short well needs the keyboard a
    /// phone has. It clears the input modes' hardware layout, the simulator's own switch, through
    /// UIKit's private `setHardwareLayout:`, which is why it is here and nowhere else.
    static func softwareKeyboard(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment[softwareKeyboardVariable] == "1" else { return }
        let clear = NSSelectorFromString("setHardwareLayout:")
        for mode in UITextInputMode.activeInputModes where mode.responds(to: clear) {
            mode.perform(clear, with: nil)
        }
    }
    #endif

    /// `TOPO_DEBUG_LOOK=<look.json>`: a look worn in place of the vault's, read by the same
    /// `LookDocument` field by field, so a UI suite can put the screen at the ends of the ranges
    /// the document accepts with no vault behind it. Nil when the variable is absent, which is
    /// every ordinary run.
    static let lookReading: LookDocument.Reading? = ProcessInfo.processInfo.environment[lookVariable].map { LookDocument.read($0) }
    static let look: Look? = lookReading?.look

    #if os(iOS)
    /// `TOPO_DEBUG_NOTICES=<none|busy|busy-long|busy-alone|error|info|busy-info|error-busy>`: the chat's notices
    /// (`ChatNotices`) say one of their three things whatever the harness is doing, so a UI suite
    /// can hold each in the bar on any host: a turn in flight with two behind it, the longest
    /// status the harness sets with eleven behind it and with none, iCloud refusing the read, a turn left in the
    /// log for another device's primary, and two of them at once, which the bar says one of;
    /// `none` is nothing to say, which leaves the bar's middle to the setup's bars. The
    /// words are the harness's own. Nil when the variable is absent or names none of them.
    @MainActor static var notices: ChatNotices.Said? { notices(ProcessInfo.processInfo.environment) }

    @MainActor static func notices(_ environment: [String: String]) -> ChatNotices.Said? {
        let refused = Harness.describe(RecordDatabaseError.rejected(underlying: CocoaError(.fileReadNoPermission)))
        return switch environment[noticesVariable] {
        case "none": ChatNotices.Said()
        case "busy": ChatNotices.Said(busy: true, status: "Reaching iCloud…", waiting: 3)
        case "busy-long": ChatNotices.Said(busy: true, status: "Checking this device is primary…", waiting: 12)
        case "busy-alone": ChatNotices.Said(busy: true, status: "Checking this device is primary…", waiting: 1)
        case "error": ChatNotices.Said(error: refused)
        case "info": ChatNotices.Said(info: Harness.limbInfo(.contended))
        case "busy-info":
            ChatNotices.Said(busy: true, status: "Reaching iCloud…", waiting: 2, info: Harness.limbInfo(.contended))
        case "error-busy": ChatNotices.Said(busy: true, status: "Reaching iCloud…", waiting: 2, error: refused)
        default: nil
        }
    }

    /// `TOPO_DEBUG_TUNING=<look.json>`: this device's override (`Tuning`) set to that document at
    /// launch, before anything reads it, and kept, as a drag or the settings sheet keeps it, with
    /// any fields the mind had set taken away; empty removes it. So a UI suite starts from a known override and a relaunch without the variable
    /// is a relaunch that finds what the last one kept. Absent, which is every ordinary run, the
    /// override is left as it is.
    static func tuning(_ environment: [String: String] = ProcessInfo.processInfo.environment,
                       defaults: UserDefaults = .standard) {
        guard let document = environment[tuningVariable] else { return }
        // The mind's fields go too, so the launch starts from exactly the override it names.
        defaults.removeObject(forKey: Tuning.mindKey)
        if document.isEmpty { defaults.removeObject(forKey: Tuning.key) } else { defaults.set(document, forKey: Tuning.key) }
    }
    #endif

    /// `TOPO_DEBUG_WORK=landing`: `between`'s steps, over a fixture whose last reply is drawn as
    /// the reply being written until a row of the transcript is opened, and a moment after that as
    /// the log's reply in its place, with a last paragraph more (`landed`): a row opened while the
    /// reply was written is seen still open once it lands.
    static func lands(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[workVariable] == "landing"
    }

    /// The paragraph the landed reply of `TOPO_DEBUG_WORK=landing` ends with.
    static let landedEnd = "That's all for now."

    /// `turns` as `TOPO_DEBUG_WORK=landing` draws them: the last reply as the one being written
    /// (`TranscriptView.writingNonce`), or once `landed` as the log's with `landedEnd` after it.
    static func landing(_ turns: [Turn], landed: Bool, writing: TurnRef) -> [Turn] {
        guard let last = turns.last, last.role == .assistant else { return turns }
        if landed {
            return turns.dropLast() + [Turn(ref: last.ref, parents: last.parents, role: .assistant,
                                            text: last.text + "\n\n" + landedEnd, at: last.at, nonce: last.nonce)]
        }
        return turns.dropLast() + [Turn(ref: writing, parents: [], role: .assistant, text: last.text, at: Date(),
                                        nonce: TranscriptView.writingNonce)]
    }

    /// `TOPO_DEBUG_WORK=steps`: the transcript's work row under the last turn of the person's
    /// draws these steps (`ChatView.shownWork`), so the row's three depths can be opened with no
    /// guest behind them: a thought with its text, calls that worked and one that failed, and a
    /// result long enough to open on its sheet. `between`: two calls before the reply's first word
    /// and one after its first paragraph, which `TOPO_DEBUG_TRANSCRIPT=between`'s last reply is
    /// cut at (`ReplyLayout`). Nil when the variable is absent or names none.
    static func work(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [WorkStep]? {
        if environment[workVariable] == "between" || lands(environment) {
            return [
                WorkStep(id: "b1", kind: .call(name: "Grep", summary: "WARN", input: "pattern: WARN"),
                         outcome: .init(ok: true, bytes: 2, text: "38")),
                WorkStep(id: "b2", kind: .call(name: "Read", summary: "today.log", input: "file_path: /root/work/today.log"),
                         outcome: .init(ok: true, bytes: 4, text: "rows")),
                WorkStep(id: "b3", kind: .call(name: "WebSearch", summary: "certificate rotation warning", input: "query: certificate rotation warning"),
                         outcome: .init(ok: true, bytes: 5, text: "found"), at: PreviewTurns.betweenFirst.count),
            ]
        }
        guard environment[workVariable] == "steps" else { return nil }
        let log = (1...60).map { "2026-11-27T09:\(String(format: "%02d", $0)):04Z warn rotating serving certificate (\($0) of 60)" }
            .joined(separator: "\n")
        func call(_ id: String, _ name: String, _ summary: String, _ input: String, ok: Bool, _ result: String) -> WorkStep {
            WorkStep(id: id, kind: .call(name: name, summary: summary, input: input),
                     outcome: .init(ok: ok, bytes: result.utf8.count, text: result))
        }
        return [
            WorkStep(id: "w0", kind: .thought(text: "The person wants to know why the log doubled. Count the warnings first, then compare with last week before calling it noise.")),
            call("w1", "Grep", "WARN|ERROR", "path: /root/work/today.log\npattern: WARN|ERROR\noutput_mode: count", ok: true, "/root/work/today.log:38"),
            call("w2", "Bash", "Compare with last week's log",
                 "command: diff <(grep -c WARN last-week.log) <(grep -c WARN today.log)\ndescription: Compare with last week's log",
                 ok: false, "grep: last-week.log: No such file or directory"),
            WorkStep(id: "w3", kind: .thought(text: nil)),
            call("w4", "WebSearch", "certificate rotation warning", "query: certificate rotation warning", ok: true, log),
            call("w5", "Write", "notes.md", "file_path: /root/memory/notes.md\ncontent:\nThe warnings are the scheduled certificate rotation.", ok: true,
                 "File created successfully at: /root/memory/notes.md"),
        ]
    }

    /// `TOPO_DEBUG_TRANSCRIPT=<empty|long|full|continuity|continuity-short|ragged|left|links|blocks|between>`: the chat draws these fixture turns
    /// (`PreviewTurns`) in place of the log's, so a UI suite can put Topo over a transcript of a
    /// known shape — nothing, turns with gaps beside them, and turns that leave no gap at all —
    /// whatever the account's log holds. Only what is drawn changes: the harness, the log and the
    /// microphone are the ordinary ones — and where a link's tap goes, which over a fixture is
    /// the chat's report (`ChatReport.opened`) and not a browser, so a suite can tap one and
    /// stay in the app. Nil when the variable is absent or names none of them.
    static func transcript(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [Turn]? {
        switch environment[transcriptVariable] {
        case "empty": []
        case "long": PreviewTurns.long
        case "full": PreviewTurns.full
        case "continuity": PreviewTurns.continuity
        case "continuity-short": PreviewTurns.continuityShort
        case "ragged": PreviewTurns.ragged
        case "left": PreviewTurns.left
        case "links": PreviewTurns.links
        case "blocks": blocks
        case "between": PreviewTurns.between
        default: nil
        }
    }

    /// The `blocks` fixture, its picture written before the first row that names it is drawn.
    private static let blocks: [Turn] = {
        #if os(iOS)
        fixtureImages()
        #endif
        return PreviewTurns.blocks
    }()

    #if os(iOS)
    /// The picture the `blocks` fixture's reply names, written into the guest's home where the
    /// reply says it is (`/home/topo/charts/sizes.png`), so a launch over that fixture whose
    /// guest comes up draws it through the reader every reply's image is read by, the guest's
    /// own. Nothing is written for any other launch.
    static func fixtureImages(_ environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: URL = GuestResident.homeDirectory) {
        guard environment[transcriptVariable] == "blocks" else { return }
        let size = CGSize(width: 320, height: 180)
        let bars: [(CGFloat, UIColor)] = [(0.2, .systemTeal), (0.9, .systemIndigo), (0.45, .systemOrange)]
        let picture = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.secondarySystemBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (index, (share, colour)) in bars.enumerated() {
                colour.setFill()
                context.fill(CGRect(x: 40 + CGFloat(index) * 90, y: size.height * (1 - share) - 10,
                                    width: 60, height: size.height * share))
            }
        }
        let folder = home.appendingPathComponent("charts", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? picture.pngData()?.write(to: folder.appendingPathComponent("sizes.png"))
    }
    #endif

    #if os(iOS)
    /// `TOPO_DEBUG_SETUP=<fetching|failed>`: the setup's meter draws these lines in place of the
    /// app's own parts, so a run draws the meter without a download: one part downloading at a
    /// known share, one being prepared and one ready, or one of them failed.
    @MainActor
    static func setup(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [Setup.Line]? {
        let fetch = Setup.Fetch(fraction: 0.25, words: "downloading 57 MB of 228 MB")
        switch environment[setupVariable] {
        case "fetching":
            return Setup.lines(phase: .fetching, claude: .fetching, workspace: fetch,
                               ear: .loading, earFetch: fetch, earLoading: Ear.preparing,
                               voice: .ready, voiceFetch: fetch, voiceLoading: Voice.preparing)
        case "failed":
            return Setup.lines(phase: .failed("the download was refused"), claude: .fetching, workspace: fetch,
                               ear: .ready, earFetch: fetch, earLoading: Ear.preparing,
                               voice: .ready, voiceFetch: fetch, voiceLoading: Voice.preparing)
        default:
            return nil
        }
    }

    /// The launch gave the ear or the voice a stand-in (`TOPO_DEBUG_EAR`, `TOPO_DEBUG_VOICE`), so
    /// there is no setup of the app's own to show.
    static func standsIn(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        [earVariable, voiceVariable].contains { !(environment[$0] ?? "").isEmpty }
    }
    #endif

    /// `TOPO_DEBUG_LOOP_SECONDS=<seconds>`: how long the answering loop waits between passes,
    /// in place of the five seconds it ordinarily waits. A minute makes the loop too slow to be
    /// what carried a revision to the folder, so what arrives in the meantime arrived by push.
    /// Nil when the variable is absent, which is every ordinary run.
    static func loopSeconds(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Double? {
        guard let seconds = environment[loopVariable].flatMap(Double.init), seconds > 0 else { return nil }
        return seconds
    }

    /// `TOPO_DEBUG_OUTBOX=<words>`: what is on the harness's line before it is made, in place of
    /// whatever the last launch left there. Words put one turn on it, as if the app had been
    /// killed with them said and not yet in the log — which is the state a relaunch finds, the
    /// one the row has to come back into, and the one no suite can reach by sending a turn and
    /// killing the app mid-write. Empty clears the line, which is how a suite asks for a launch
    /// with nothing owed: the line is on disk, so a turn a test sent and never settled is still
    /// there for the next launch, and a test that did not say what it wanted would be testing
    /// what the test before it left.
    ///
    /// The nonce is this launch's own, so the words go under one nonce however many times they
    /// are sent, exactly as a turn said on the screen does. Does nothing at all when the variable
    /// is absent, which is every ordinary run.
    static func seedOutbox(defaults: UserDefaults = .standard,
                           environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let value = environment[outboxVariable] else { return }
        let words = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            defaults.removeObject(forKey: outboxKey)
            say("cleared the line")
            return
        }
        let entry = ["text": words, "nonce": UUID().uuidString]
        guard let data = try? JSONSerialization.data(withJSONObject: [entry]) else { return }
        defaults.set(data, forKey: outboxKey)
        say("put \"\(words)\" on the line, as a launch that found a turn owed")
    }

    /// Where the harness keeps its line. Named here as well because the seeding above runs before
    /// the harness exists.
    private static let outboxKey = "topo.harness.outbox"

    /// `TOPO_DEBUG_PRESS_STALL=<seconds>`: how long the chat's press blocks the main thread at
    /// its thumb-down, in its task after the gesture's callback has returned, as a cold launch's
    /// session work can: the release and the long press's verdict queue behind it. Nil when the
    /// variable is absent, which is every ordinary run.
    static func pressStall(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Double? {
        guard let seconds = environment[pressStallVariable].flatMap(Double.init), seconds > 0 else { return nil }
        return seconds
    }

    /// Blocks the calling thread for `TOPO_DEBUG_PRESS_STALL`'s seconds; nothing when it is absent.
    static func stallPress(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let seconds = pressStall(environment) else { return }
        say("stalling the press's thread \(seconds)s")
        Thread.sleep(forTimeInterval: seconds)
    }

    /// `TOPO_DEBUG_REPLY_DELAY=<seconds>`: how long the harness waits before it asks the model,
    /// so the reply lands well past iOS's ordinary background grace and only a working hold
    /// carries it. Nil when the variable is absent, which is every ordinary run.
    static func replyDelay(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Double? {
        guard let seconds = environment[replyDelayVariable].flatMap(Double.init), seconds > 0 else { return nil }
        return seconds
    }

    /// Waits it out, and says so. Nothing at all when the variable is absent.
    static func delayReply(_ environment: [String: String] = ProcessInfo.processInfo.environment) async {
        guard let seconds = replyDelay(environment) else { return }
        say("holding the reply \(seconds)s before the model call")
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// A developer's Claude Code token, or nil: `TOPO_CLAUDE_SETUP_TOKEN` when the launch carries
    /// it, and otherwise the token `served`. Every `claude` the app starts in the guest gets it as
    /// `CLAUDE_CODE_OAUTH_TOKEN` in place of a login (`GuestResident.developerEnvironment`), so a
    /// simulator and CI run with no browser and no paste. It reaches no connector: those need
    /// Claude Code's own login.
    static func developerToken(_ environment: [String: String] = ProcessInfo.processInfo.environment,
                               served: String? = DebugRun.servedToken) -> String? {
        let token = (environment[tokenVariable] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? served : token
    }

    /// The token served to this launch over the host's loopback, read once, at the first ask for
    /// the developer's token (`signIn`, at launch), and kept in memory for the life of the process:
    /// the listener answers one request and exits.
    static let servedToken: String? = served(ProcessInfo.processInfo.environment)

    /// The token a listener on the host's loopback (which a simulator shares) serves to the
    /// request carrying `TOPO_DEBUG_TOKEN_NONCE` on `TOPO_DEBUG_TOKEN_PORT`, as
    /// `scripts/simulator-run.sh` stands one up, or nil when the launch names no port. A read that
    /// fails is said and is nil. Bounded: one deadline of `seconds` covers the connection, the ask
    /// and the answer, each waited for with `poll` on a non-blocking socket, and an answer longer
    /// than `limit` bytes is refused. It is synchronous because `signIn` is, before the first frame;
    /// an `NWConnection` would want a wait on the main thread for its queue to say the same thing.
    static func served(_ environment: [String: String], seconds: Int = 10, limit: Int = 4096) -> String? {
        guard let text = environment[tokenPortVariable] else { return nil }
        guard let port = UInt16(text) else { say("no token served: \(tokenPortVariable) is not a port"); return nil }
        let nonce = environment[tokenNonceVariable] ?? ""
        let deadline = ContinuousClock.now + .seconds(seconds)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { say("no token served: socket: \(errno)"); return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { say("no token served: fcntl: \(errno)"); return nil }
        /// Waits for `events` on the socket until the deadline; false once it has passed.
        func ready(_ events: Int16) -> Bool {
            while true {
                let left = deadline - ContinuousClock.now
                guard left > .zero else { return false }
                let ms = Int32(min(left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000 + 1, 60_000))
                var entry = pollfd(fd: fd, events: events, revents: 0)
                let n = poll(&entry, 1, ms)
                if n > 0 { return true }
                if n < 0, errno != EINTR { return true }  // the call after it says what went wrong
            }
        }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else { say("no token served: the listener refused the connection: \(errno)"); return nil }
            guard ready(Int16(POLLOUT)) else { say("no token served: no connection within \(seconds) s"); return nil }
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size)
            guard failure == 0 else { say("no token served: the listener refused the connection: \(failure)"); return nil }
        }
        var ask = Array((nonce + "\n").utf8)[...]
        while !ask.isEmpty {
            guard ready(Int16(POLLOUT)) else { say("no token served: could not ask within \(seconds) s"); return nil }
            let n = ask.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n < 0, errno == EAGAIN || errno == EINTR { continue }
            guard n > 0 else { say("no token served: could not ask: \(errno)"); return nil }
            ask = ask.dropFirst(n)
        }
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 256)
        while true {
            guard ready(Int16(POLLIN)) else { say("no token served: no answer within \(seconds) s"); return nil }
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EAGAIN || errno == EINTR { continue }
            if n < 0 { say("no token served: could not read: \(errno)"); return nil }
            if n == 0 { break }
            bytes += chunk[0..<n]
            guard bytes.count <= limit else { say("no token served: the answer is longer than \(limit) bytes"); return nil }
        }
        let token = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { say("no token served: the listener gave nothing"); return nil }
        return token
    }

    /// Marks the launch signed in when it carries a developer's token, so the app comes up past
    /// the sign-in screen; a status read later counts that token as signed in (`accepts`). Does
    /// nothing when the launch carries neither the variable nor a served token's port, which is
    /// every ordinary debug build: an engineer's own sign-in is left exactly as it was.
    @discardableResult
    /// A launch that names a served token's port and got none is signed out, whatever an earlier
    /// launch left in the cache, so it runs on no other login's word.
    static func signIn(cache: LoginCache = .standard,
                       environment: [String: String] = ProcessInfo.processInfo.environment,
                       served: String? = DebugRun.servedToken) -> Bool {
        guard developerToken(environment, served: served) != nil else {
            if environment[tokenPortVariable] != nil { cache.clear() }
            return false
        }
        cache.save(ClaudeLoginStatus(loggedIn: true, authMethod: "oauth_token"))
        say("signed in from a developer's token")
        return true
    }

    /// What counts as signed in: Claude Code's own login, or, in a launch carrying a developer's
    /// token, that token. A launch that names a served token's port and got none counts nothing,
    /// so a guest's own login does not sign it in again at boot (`SignIn.refresh`, which then only
    /// clears the cache).
    static func accepts(_ environment: [String: String] = ProcessInfo.processInfo.environment,
                        served: String? = DebugRun.servedToken) -> @Sendable (ClaudeLoginStatus) -> Bool {
        if developerToken(environment, served: served) == nil, environment[tokenPortVariable] != nil {
            return { _ in false }
        }
        if developerToken(environment, served: served) == nil {
            return { status in status.isClaudeAI }
        }
        return { status in status.loggedIn }
    }

    /// What `TOPO_DEBUG_SEND` asks to be said: turns separated by `" || "`, sent one after
    /// another in this launch, blank ones dropped; none when it is absent or blank.
    static func turns(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        (environment[sendVariable] ?? "").components(separatedBy: " || ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Every line this prints is prefixed, so a script watching `simctl launch --console` can find
    /// them among the system's own noise.
    static func say(_ line: String) { print("[topo-debug] \(line)") }
}

#if os(iOS)
@preconcurrency import CloudKit
import os
import TopoCore
import TopoTurn

extension DebugRun {
    /// One turn, driven from the launch environment rather than the keyboard: the words go through
    /// the same harness the chat screen uses — the lease, the log, the guest's resident Claude
    /// Code — and what came back is printed. A script asserts on those lines; there is no other
    /// way to send a message to a simulator from a shell without an XCUITest target and a
    /// screenful of taps.
    ///
    /// It waits first for the guest to be able to take a turn (the userland fetched, the resident
    /// process up), printing the userland's line while it waits, so the turn is the guest's
    /// answer rather than a refusal. Topo on the glass follows the turn as the chat's does, and
    /// every change of his pose is printed as `mascot:`, between `mascot: turn began for <refs>`
    /// and `mascot: turn gone for <refs>`, the refs being the turns that guest turn answers, or
    /// `heard:<nonce>` for words given ahead of their save, whose turn no ref names yet. The
    /// words are sent under the nonce `sending under <nonce> in run <run>:` names, so a script
    /// ties a heard turn's lines to this run.
    ///
    /// The reply printed is the one to the turn this run sent, found by that turn's nonce and the
    /// reply's parents, never merely the newest reply in the log; it carries `TOPO_DEBUG_RUN`,
    /// the id the script launched this run under, so a line from any other launch matches nothing;
    /// and it names the guest session and the resident process that wrote it.
    @MainActor
    static func send(with harness: Harness, mascot: Mascot, role: RoleSelector,
                     environment: [String: String] = ProcessInfo.processInfo.environment) async {
        let texts = turns(environment)
        guard !texts.isEmpty else { return }
        let run = environment[runVariable] ?? ""
        let icloud = await iCloud()
        say("icloud: \(icloud)")
        // An account that does not answer is the run's answer: no turn is sent over it.
        guard icloud == "answered" else {
            say("done")
            return
        }
        say("model: \(ClaudeModel.effective(harness.model).rawValue) (setting: \(harness.model.rawValue))")
        // Nothing reaches the guest or the harness before this device is primary: the harness's
        // first pass claims the lease with an instance of its own, which a takeover still waiting
        // on the holder would then take for this device's and claim over again.
        guard await primary(role) else {
            say("done")
            return
        }
        if let guest = harness.guest {
            var said = ""
            while true {
                do {
                    try await guest.ready()
                    break
                } catch {
                    let line = "\(error)"
                    if line != said { say("guest: waiting: \(line)") }
                    said = line
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            say("guest: ready")
        }
        let chat = harness.onGuest
        var pose = mascot.state.activity
        harness.onGuest = { activity in
            chat?(activity)
            switch activity {
            case .began(let pid, let answering, let heard):
                pose = mascot.state.activity
                say("mascot: turn began for \(refs(answering, heard: heard)), process \(pid.map(String.init) ?? "none"), \(pose.rawValue)")
            case .update:
                if mascot.state.activity != pose {
                    pose = mascot.state.activity
                    say("mascot: \(pose.rawValue)")
                }
            case .gone(let answering, let heard):
                pose = mascot.state.activity
                say("mascot: turn gone for \(refs(answering, heard: heard)), \(pose.rawValue)")
            }
        }
        defer { harness.onGuest = chat }
        for text in texts {
            let nonce = harness.willSend(text)
            say("sending under \(nonce) in run \(run): \(text)")
            await harness.retry()
            await harness.refresh()
            if let error = harness.error {
                say("error: \(error)")
            }
            let answered = answer(to: nonce, in: harness.turns)
            var by: (session: String?, pid: Int32?)?
            if case .answered(_, let reply) = answered { by = await harness.guest?.provenance(of: reply.nonce) }
            say(line(for: answered, nonce: nonce, run: run, by: by))
        }
        say("turns in the log: \(harness.turns.count)")
        say("records: \(await AppRecords.recordsWhere())")
        say("done")
    }

    /// How long `iCloud()` waits for CloudKit to answer.
    static let iCloudBound: Duration = .seconds(30)

    /// Whether this device's iCloud account answers CloudKit, asked before the turn and apart
    /// from the harness's own reads, so a run on a simulator with no account, or one whose
    /// sign-in has lapsed, says so in one line rather than waiting at "Reaching iCloud…".
    /// `answered` is the account available and the private database answering a read of the
    /// zone (a zone not made yet is an answer); `no account`; `account <status>` for any other
    /// status; `refused (CKError <code>)`; or `no answer within <n> s`, which is a lapsed sign-in:
    /// its CloudKit requests wait on a password prompt in Settings nobody answers (#83).
    static func iCloud() async -> String {
        let container = CKContainer(identifier: TopoCloudKit.containerIdentifier)
        let seconds = iCloudBound.components.seconds
        // A race the bound wins without waiting for the probe: a lapsed account's request may
        // never return, and a task group would wait for it before giving its answer.
        return await withCheckedContinuation { continuation in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<String, Never>?>(initialState: continuation)
            let answer: @Sendable (String) -> Void = { line in
                pending.withLock { waiting in
                    waiting?.resume(returning: line)
                    waiting = nil
                }
            }
            Task {
                try? await Task.sleep(for: iCloudBound)
                answer("no answer within \(seconds) s")
            }
            Task {
                do {
                    switch try await container.accountStatus() {
                    case .available: break
                    case .noAccount: return answer("no account")
                    case .restricted: return answer("account restricted")
                    case .temporarilyUnavailable: return answer("account temporarily unavailable")
                    case .couldNotDetermine: return answer("account could not be determined")
                    @unknown default: return answer("account unknown")
                    }
                    _ = try await container.privateCloudDatabase.recordZone(for: TopoCloudKit.zoneID)
                    answer("answered")
                } catch let error as CKError where error.code == .zoneNotFound {
                    answer("answered")
                } catch let error as CKError {
                    answer("refused (CKError \(error.code.rawValue))")
                } catch {
                    let ns = error as NSError
                    answer("refused (\(ns.domain) \(ns.code))")
                }
            }
        }
    }

    /// Set when a sending launch found itself a viewer and the takeover was refused (`takePrimary`).
    @MainActor static var takeRefused = false
    /// Set once a sending launch has asked for primary, so a viewer's screen shown again later in
    /// the process (a demotion) does not take it a second time.
    @MainActor static var takeTried = false

    /// Waits until the role is primary, whether it was or `takePrimary` took it: true then, and
    /// false once the takeover was refused or the wait is cancelled. A device still deciding, or a
    /// viewer whose takeover is under way, is waited on; a device still deciding says so once, so
    /// a run that times out there names where it stood.
    @MainActor
    static func primary(_ role: RoleSelector, poll: Duration = .milliseconds(200)) async -> Bool {
        var said = false
        while true {
            if role.role == .primary { return true }
            if takeRefused || Task.isCancelled { return false }
            if role.role == nil, !said {
                said = true
                say("role: waiting for the role to be decided\(role.trouble.map { ": \($0)" } ?? "")")
            }
            try? await Task.sleep(for: poll)
        }
    }

    /// A launch that sends (`TOPO_DEBUG_SEND`) on a device that is a viewer takes primary first,
    /// through the viewer's own control (`RoleSelector.takePrimary`), and the harness keeps the
    /// lease that made the claim, as the control's does. A simulator signed into a shared Apple ID
    /// finds the lease of whichever device ran last, so without it every send would be a viewer's,
    /// whose arrival signs it out. True when primary was taken, and then the viewer's arrival does
    /// not run; false, with nothing written, for any launch that does not send or a device that
    /// is not a viewer. A takeover refused, a live holder kept primary, is an `error:` line and
    /// ends the send (`takeRefused`).
    @MainActor
    static func takePrimary(_ selector: RoleSelector, adopt: (PrimaryLease) -> Void,
                            environment: [String: String] = ProcessInfo.processInfo.environment) async -> Bool {
        guard !turns(environment).isEmpty, selector.role == .viewer, !takeTried else { return false }
        takeTried = true
        say("role: viewer; taking primary as the viewer's control does")
        guard let lease = await selector.takePrimary() else {
            takeRefused = true
            say("error: role: still a viewer: \(selector.trouble ?? "the takeover did not land")")
            return false
        }
        adopt(lease)
        say("role: primary, taken over")
        return true
    }

    /// The turns a guest turn answers as the mascot's lines name them, joined by `+`: the refs
    /// the reply line names its turn by, so the script ties the two. Words given ahead of their
    /// save answer no ref yet and are named `heard:<nonce>`, the nonce the sending line names.
    static func refs(_ answering: [TurnRef], heard: String? = nil) -> String {
        if !answering.isEmpty { return answering.map(\.description).joined(separator: "+") }
        return heard.map { "heard:\($0)" } ?? "none"
    }

    static let runVariable = "TOPO_DEBUG_RUN"

    /// Where the turn sent under a nonce stands in the log.
    enum Answer: Equatable {
        /// No person's turn carries the nonce: the words never reached the log.
        case notInLog
        /// The person's turn is in the log and nothing answers it.
        case unanswered(Turn)
        /// The person's turn and the first reply that names it as a parent.
        case answered(Turn, reply: Turn)
    }

    /// The reply to the person's turn appended under `nonce`: an assistant turn continuing from
    /// that turn, whether it is its only parent (`TurnRunner.run`) or one of the heads a reply
    /// joins (`answerPending`). A reply to any other turn, older or newer, is not an answer to it.
    static func answer(to nonce: String, in turns: [Turn]) -> Answer {
        guard !nonce.isEmpty,
              let person = turns.first(where: { $0.role == .person && $0.nonce == nonce }) else { return .notInLog }
        guard let reply = turns.first(where: { $0.role == .assistant && $0.parents.contains(person.ref) }) else {
            return .unanswered(person)
        }
        return .answered(person, reply: reply)
    }

    /// The line `scripts/simulator-run.sh` asserts on. Only `reply to <ref> in run <run> from
    /// session <id>, process <pid>: ` passes: `by` is the guest session and resident process that
    /// wrote the reply, `none` for each this launch did not see write it.
    static func line(for answer: Answer, nonce: String, run: String,
                     by: (session: String?, pid: Int32?)? = nil) -> String {
        switch answer {
        case .notInLog:
            return "not in the log: no turn under \(nonce) in run \(run)"
        case .unanswered(let person):
            return "no reply to \(person.ref) in run \(run)"
        case .answered(let person, let reply):
            let session = by?.session ?? "none", process = by?.pid.map(String.init) ?? "none"
            return "reply to \(person.ref) in run \(run) from session \(session), process \(process): "
                + reply.text.replacingOccurrences(of: "\n", with: " ")
        }
    }

    /// The ear a debug build starts with. `TOPO_DEBUG_EAR=stub` is one resident without a model:
    /// a press runs the whole of `VoiceInput` (the tap, the sample sink, the caption loop, the
    /// decode at the release) over an engine that hears nothing, and `TOPO_DEBUG_EAR=stub:` followed by
    /// words is the same over an engine that hears those words in any audio it is given, which is
    /// how a test has something heard without a recogniser. `TOPO_DEBUG_EAR=loading` is one
    /// whose load never finishes, so every press is refused with the ear's reason, however fast
    /// the real models would have downloaded. `TOPO_DEBUG_EAR=` an
    /// absolute directory holding `parakeet-ultra` (scripts/ear-bundle.sh's) and
    /// `parakeet-ctc-110m-coreml` is the real ear, Ultra and its spotter loaded from there in place
    /// of the store and the app's own download, which is how the UI test gets Parakeet resident in
    /// a simulator with no asset pack and without the background download. Any other launch
    /// gets the real ear, prepared as usual.
    @MainActor
    static func ear(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Ear {
        guard let choice = environment[earVariable], !choice.isEmpty else { return Ear() }
        if choice == "loading" {
            let ear = Ear(engine: StubEngine(loads: false))
            let nowhere = URL(fileURLWithPath: "/dev/null")
            ear.load(acoustic: nowhere)
            say("ear: loading, and never resident, so every press is refused")
            return ear
        }
        if choice == "stub" || choice.hasPrefix("stub:") {
            let ear = Ear(engine: StubEngine(hears: String(choice.dropFirst("stub:".count))))
            let nowhere = URL(fileURLWithPath: "/dev/null")
            ear.load(acoustic: nowhere)
            say("ear: a stub, resident without a model")
            return ear
        }
        let root = URL(fileURLWithPath: choice, isDirectory: true)
        let ear = Ear()
        ear.load(acoustic: root.appendingPathComponent(BundleStore.earName, isDirectory: true), model: .ultra,
                 spotter: root.appendingPathComponent(ModelManifest.ctc, isDirectory: true))
        say("ear: Parakeet Ultra from \(root.path)")
        return ear
    }

    /// The voice a debug build starts with. `TOPO_DEBUG_VOICE=loading` is one that never becomes
    /// resident, so no reply is read aloud however much of the voice is on the phone.
    /// `TOPO_DEBUG_VOICE=` an absolute directory holding the bundle (`phonon-40m-en`, as
    /// scripts/phonon-bundles.sh fetches it) is the real voice, copied into the store from there
    /// as from any source, which is how a lane gets the voice resident in a simulator with no
    /// asset pack. Any other launch gets the real voice, prepared as usual.
    @MainActor
    static func voice(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Voice {
        guard let choice = environment[voiceVariable], !choice.isEmpty else { return Voice() }
        if choice == "loading" {
            say("voice: loading, and never resident")
            return Voice.stalledVoice()
        }
        let folder = URL(fileURLWithPath: choice, isDirectory: true)
        let voice = Voice(source: FolderSource(folder: folder))
        voice.prepare()
        say("voice: Phonon from \(folder.path)")
        return voice
    }

    /// The chat screen's report for the spoken-turn UI test, on the title's accessibility value.
    struct ChatReport: Codable, Equatable {
        /// The nonce of the last turn the chat sent from the microphone; nil before one.
        var spoken: String?
        /// That turn in the log, and the first reply naming it among its parents.
        var person: TurnReport?
        var reply: TurnReport?
        /// The error line on the chat screen, if any.
        var error: String?
        var speaker: Speaker.Report
        /// The voice's state, so a lane waits for the voice to be resident rather than sending a
        /// question the speaker would have nothing to read it with.
        var voice: String
        /// Where Topo stands over the chat, and whether he is hidden; nil before he has been placed.
        var mascot: MascotRoam.Report?
        /// The side of the screen his roost says he stands on, as `Mascot` hands it to the engine
        /// (which takes it once he is at rest at home): `left` until a roost has decided otherwise.
        var facing: String
        /// Topo's clearance in the look the chat is drawn with, which a debug build's Tuning is
        /// worn over (`Tuning`).
        var clearance: Double?
        /// Where the look the chat is drawn with places him, and its pin.
        var placement: String?
        var pin: [Double]?
        /// What this device's override (`Tuning`) holds of the placement and the pin, which only a
        /// drag or the settings sheet writes: nil where it holds none.
        var overridePlacement: String?
        var overridePin: [Double]?
        /// How much of a pane the composer's pane is drawn as (`PanePresence`).
        var presence: Double?
        /// Where the transcript's content ends, measured down from its own top edge, which a
        /// scroll moves (nil before it is measured).
        var contentBottom: Double?
        /// How many times the transcript's scroll geometry has crossed the line the way back to the
        /// newest turn is offered at (`JumpToLatest`): once each way, however many frames a scroll
        /// took.
        var jumpCrossings = 0
        /// How many times the chat, and any turn's row (`TurnRow`), has been run since the launch:
        /// what a scroll must not add to for each of its frames.
        var runs: [Int] = []
        /// The addresses a tap on a reply's link asked to be opened, in order, over a fixture
        /// transcript (`TOPO_DEBUG_TRANSCRIPT`), where they are recorded and not opened.
        var opened: [String] = []
        /// Whether the guest's home is mounted: whether there is a guest for a reply's image
        /// to be read from in this launch.
        var guestHome = false
        /// The model the bar's slider last set (`Harness.model`), by its alias: the setting, which
        /// no pin changes.
        var model: String?
        /// The model a request carries for that setting (`ClaudeModel.effective`), which in a
        /// debug build is the pin whatever the setting.
        var effectiveModel: String?
    }

    struct TurnReport: Codable, Equatable {
        var ref: String
        var parents: [String]
        var text: String

        init(_ turn: Turn) {
            ref = turn.ref.description
            parents = turn.parents.map(\.description)
            text = turn.text
        }
    }

    static let chatReportIdentifier = "topo-debug-chat"

    static func chatReport(spoken: String?, turns: [Turn], error: String?, speaker: Speaker.Report,
                           voice: Voice.State,
                           facing: MascotFacing = .left, clearance: CGFloat? = nil,
                           placed: Look.Mascot? = nil, overridePlacement: Look.Mascot.Placement? = nil,
                           overridePin: CGPoint? = nil, jumpCrossings: Int = 0, opened: [URL] = [],
                           guestHome: Bool = false, model: ClaudeModel? = nil) -> HeldReport {
        var report = ChatReport(spoken: spoken, error: error, speaker: speaker, voice: "\(voice)", mascot: nil,
                                facing: facing.rawValue, clearance: clearance.map(Double.init))
        func point(_ point: CGPoint) -> [Double] { [Double(point.x), Double(point.y)] }
        report.placement = placed?.placement.rawValue
        report.pin = placed.map { point($0.pin) }
        report.overridePlacement = overridePlacement?.rawValue
        report.overridePin = overridePin.map(point)
        report.jumpCrossings = jumpCrossings
        report.opened = opened.map(\.absoluteString)
        report.guestHome = guestHome
        report.model = model?.rawValue
        report.effectiveModel = model.map { ClaudeModel.effective($0).rawValue }
        switch spoken.map({ answer(to: $0, in: turns) }) {
        case .unanswered(let person):
            report.person = TurnReport(person)
        case .answered(let person, let reply):
            report.person = TurnReport(person)
            report.reply = TurnReport(reply)
        case .notInLog, nil:
            break
        }
        return HeldReport(report)
    }

    /// A report behind a pointer, since a view that holds one keeps it whole on the stack.
    final class HeldReport {
        let report: ChatReport
        init(_ report: ChatReport) { self.report = report }
    }

    /// Where Topo stands, as his canvas last said.
    @MainActor @Observable
    final class MascotReported {
        var report: MascotRoam.Report?
    }

    /// How many times the chat and the transcript's rows have been run (`ChatReport.runs`).
    @MainActor
    enum Runs {
        private(set) static var chat = 0
        private(set) static var rows = 0
        static func chatRan() { chat += 1 }
        static func rowRan() { rows += 1 }
        /// How many rows the transcript has been asked for (`TranscriptView.drawn`), run or not.
        private(set) static var asked = 0
        static func rowAsked() { asked += 1 }
        /// How many times the log's rows have been listed (`LogRows`).
        private(set) static var listed = 0
        static func logListed() { listed += 1 }
    }

    /// `held` as the badge carries it, with what moves at every frame.
    @MainActor
    static func encoded(_ held: HeldReport, mascot: MascotRoam.Report? = nil, presence: Double? = nil,
                        contentBottom: CGFloat? = nil) -> String {
        var report = held.report
        report.mascot = mascot
        report.presence = presence
        report.contentBottom = contentBottom.map(Double.init)
        report.runs = [Runs.chat, Runs.rows]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? "unencodable"
    }

    /// `TOPO_DEBUG_KEEP_SPOKEN=1`: what a press hears is printed and not sent, so a UI test
    /// that speaks into the microphone takes no turn.
    static func keepsSpoken(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[keepSpokenVariable] == "1"
    }

    /// Loads nothing, builds no session, and hears `hears` in any audio it is given. One that
    /// `loads: false` never returns from its load, which holds the ear at `loading`.
    struct StubEngine: SpeechEngine {
        var loads = true
        /// What it hears in any audio at all; nothing by default.
        var hears = ""
        func load(acoustic: URL, model: EarModel, onProgress: @escaping @Sendable (String) -> Void) async throws {
            guard !loads else { return }
            while true { try await Task.sleep(for: .seconds(3600)) }
        }
        func rebuild(terms: [String], match: NameMatch, version: Int) async throws {}
        func transcribe(_ samples: [Float], boosted: Bool) async throws -> String { samples.isEmpty ? "" : hears }
    }
}
#endif
#endif
