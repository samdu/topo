#if os(iOS)
import Foundation
import OSLog
import TopoCore
import TopoTurn
import TopoUserland

/// What the bridge needs of the guest: the resident Claude Code (`ResidentConversation` in the app,
/// a scripted one in the suites) and where its home is on this side, since the session
/// transcripts Claude Code writes are under it.
protocol GuestConversation: Sendable {
    /// The guest's home, which Claude Code's transcripts are under (`GuestTranscript`).
    var home: URL { get }
    /// Returns once the resident process is up; throws `GuestBridgeError.notReady` with the
    /// reason while it cannot be: the userland still downloading, the guest failing to start, or
    /// the app in the background.
    func ready() async throws
    /// Starts the resident process if it can be started, and says nothing if it cannot.
    func warm() async
    /// The model the resident process asks; a change replaces it once idle.
    func use(model: String?) async
    /// The share of its window the resident process compacts at, nil for Claude Code's own; a
    /// change replaces it once idle.
    func use(compactAt: Int?) async
    /// The variable the resident process is started with to send its turns on a message thread,
    /// nil for none; a change replaces it once idle.
    func use(threads: String?) async
    /// The session id the resident process resumes, nil for a fresh one.
    func sessionID() async -> String?
    func residentPID() async -> Int32?
    /// Sends one input under `id`. Throws, having written nothing, when it is refused.
    func send(_ text: String, id: String) async throws -> AsyncStream<GuestSession.TurnUpdate>
    /// Returns once nothing the guest is doing can still write about an input — no turn in flight,
    /// one nobody listens to any more included, and no process being ended — and answers whether
    /// the last process ended was confirmed gone, so that its transcript is final.
    func settle() async -> Bool
    /// What the guest has said in turns of its own since this was last asked (`GuestSession.takeOwnWords`).
    func takeOwnWords() async -> [GuestSession.OwnWords]
    /// Goes on with the conversation `id` from here, nil for a fresh one (`GuestSession.resume`).
    func resume(_ id: String?, sparingAgents: Bool) async -> Bool
    /// Forgets the conversation: the next process starts a fresh session.
    func forget() async
    /// Where the guest stands, for the diagnostics screen.
    func status() async -> String
}

enum GuestBridgeError: Error, Equatable, CustomStringConvertible {
    /// The guest cannot take a turn yet: the userland's own status line says why.
    case notReady(String)
    /// The guest received this turn and was cut off before answering it. It is not sent again by
    /// itself, since it may have run tools; the person asks again.
    case unresolved
    /// The turn never reached the guest, or the guest failed before receiving it; the next pass
    /// asks again.
    case failed(String)

    var description: String {
        switch self {
        case .notReady(let why): "Topo is not ready to answer yet: \(why)"
        case .unresolved: "Topo was cut off before answering. Ask again when you want the answer."
        case .failed(let why): "The reply failed: \(why)"
        }
    }
}

/// What the guest is doing, for Topo on the glass: a turn sent (to which process), each of its
/// updates, and the turn gone.
enum GuestActivity: Sendable {
    /// `answering` is the person's turns the input answers, so each line of a turn names it.
    /// Words given ahead of their save (`GuestBridge.hear`) answer a turn no ref names yet:
    /// `answering` is empty and `heard` is the person's nonce, which their turn is saved under.
    case began(pid: Int32?, answering: [TurnRef], heard: String? = nil)
    case update(GuestSession.TurnUpdate)
    case gone(answering: [TurnRef], heard: String? = nil)
}

/// What became of words the guest was given ahead of their turn (`GuestBridge.hear`), by the
/// person's nonce, since no turn of the log names them yet: the guest's turn on them beginning,
/// and ending with its reply, or with none.
enum GuestHeard: Sendable, Equatable {
    case began(String)
    case ended(String, reply: String?)
}

/// Which turns of the log the guest has seen, as graph coverage rather than a position: a set of
/// refs, kept per device as runs of sequence numbers. A turn is covered only when it was in what
/// the guest was given, so a branch that arrives late, with an earlier timestamp than turns
/// already covered, is still found unseen.
struct Coverage: Codable, Equatable, Sendable {
    /// Per device, sorted, disjoint runs of sequence numbers.
    private(set) var runs: [String: [ClosedRange<Int64>]] = [:]

    init() {}

    init(runs: [String: [ClosedRange<Int64>]]) { self.runs = runs }

    init(_ refs: some Sequence<TurnRef>) {
        insert(refs)
    }

    func contains(_ ref: TurnRef) -> Bool {
        runs[ref.device.rawValue]?.contains { $0.contains(ref.sequence) } ?? false
    }

    var count: Int { runs.values.reduce(0) { $0 + $1.reduce(0) { $0 + Int($1.count) } } }

    mutating func insert(_ refs: some Sequence<TurnRef>) {
        var added: [String: [Int64]] = [:]
        for ref in refs { added[ref.device.rawValue, default: []].append(ref.sequence) }
        for (device, sequences) in added {
            let all = (runs[device] ?? []).flatMap { Array($0) } + sequences
            runs[device] = Self.runs(of: Set(all).sorted())
        }
    }

    /// The first of a device's turns, up to `newest`, that is not here; nil when all are.
    func firstMissing(of device: DeviceID, upTo newest: Int64) -> Int64? {
        let first = runs[device.rawValue]?.first { $0.contains(1) }.map { $0.upperBound + 1 } ?? 1
        return first <= newest ? first : nil
    }

    /// Every turn of each device up to a sequence number (`Transcript.before`).
    mutating func insert(upTo before: [DeviceID: Int64]) {
        insert(before.flatMap { device, last in
            last < 1 ? [] : (1...last).map { TurnRef(device: device, sequence: $0) }
        })
    }

    mutating func formUnion(_ other: Coverage) {
        for (device, ranges) in other.runs {
            insert(ranges.flatMap { $0.map { TurnRef(device: DeviceID(device), sequence: $0) } })
        }
    }

    private static func runs(of sorted: [Int64]) -> [ClosedRange<Int64>] {
        var out: [ClosedRange<Int64>] = []
        for value in sorted {
            if let last = out.last, last.upperBound + 1 == value {
                out[out.count - 1] = last.lowerBound...value
            } else {
                out.append(value...value)
            }
        }
        return out
    }
}

/// The bridge's bookkeeping, one file on disk beside the session id: which session the guest's
/// conversation is, what of the log it has seen, and the one input outstanding, recorded before
/// it is sent.
struct GuestLedger: Codable, Equatable, Sendable {
    /// The session `seen` belongs to: a different one has seen none of it.
    var session: String?
    var seen = Coverage()
    var pending: Pending?
    /// The inputs given to the guest on the person's words before their turn was in the log,
    /// oldest first: each waits here, under the person's nonce, until the turn is saved and the
    /// input bound to it (`GuestBridge.bind`). Nil in a file written before there were any.
    var early: [Early]?

    /// An input given to the guest ahead of its turn. The reply's nonce and parents are the
    /// turn's ref's, which only the save assigns, so until then the person's nonce names it.
    struct Early: Codable, Equatable, Sendable {
        /// The nonce the person's words were said under, which their turn will carry.
        var person: String
        /// The input's uuid, which the guest's transcript keeps.
        var input: String
        /// What the input told the guest, fixed when it was sent.
        var covers: Coverage
        var session: String?
        var sentAt: Date
        var state: Pending.State
        /// The guest's answer, once it has answered.
        var text: String?
        /// The record this becomes, once its turn is saved, while another holds `pending`.
        var bound: Pending?
    }

    /// The nonces of the person's turns whose replies were last known in the log, newest last:
    /// words said under one are not given ahead of a read that would show their turn there.
    var settled: [String]?
    static let settledLimit = 32

    /// The conversation left for one another device sent (`GuestBridge.takeUp`), kept until that one
    /// has answered: gone back to when its first turn here ends any other way.
    var previous: Previous?
    /// The id another device's conversation was placed here under, while it is one of these.
    var placed: String?

    struct Previous: Codable, Equatable, Sendable {
        var session: String?
        var seen: Coverage
        /// It was another device's too: nothing but this names its file.
        var placed: String?
    }

    /// The conversation another device sent has answered, so it is the guest's. Returns the id of
    /// one no record names any more.
    mutating func settle() -> String? {
        guard let left = previous, pending?.state == .answered else { return nil }
        previous = nil
        return left.placed
    }

    /// What the guest said with nobody waiting for it that the log does not hold yet, oldest first.
    var unasked: [Unasked]?

    struct Unasked: Codable, Equatable, Sendable {
        var nonce: String
        var text: String
        /// The session that said them.
        var session: String?
    }

    /// An input given to the guest whose reply is not in the log yet.
    struct Pending: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            /// Sent, and what became of it not known yet.
            case sent
            /// Answered by the guest: the reply is its own, still to be in the log.
            case answered
            /// Received and cut off with no answer: not sent again unless the person asks.
            case unresolved
        }
        /// The input's uuid, which the guest's transcript keeps.
        var input: String
        /// The reply's nonce, and the parents it is written with.
        var nonce: String
        var parents: [TurnRef]
        /// The person's turns it answers.
        var answering: [TurnRef]
        /// Every turn the input was built from: what the guest has seen once it is answered.
        var covers: Coverage
        /// The session it went to, once known.
        var session: String?
        var sentAt: Date
        var state: State
        /// The person asked again: the next request for it is sent afresh.
        var askAgain = false
        /// The guest's answer, once it is known: what is owed the log without reading the
        /// guest's transcript again.
        var text: String?
        /// The person's nonce, for an input given ahead of its turn (`Early`).
        var person: String?
        /// The nonces the person's turns it answers were said under.
        var said: [String]?
        /// Inputs given ahead whose turns the log moved past, counted in `covers`: they leave
        /// `early` when this input's reply lands.
        var passed: [String]?
    }

    /// The ledger on disk. No file is an empty ledger: nothing was ever sent, or sign-out took it
    /// away. A file that cannot be read or decoded throws, and is never taken for an empty one,
    /// since what it cannot say is whether an input it records was received.
    static func load(_ url: URL) throws -> GuestLedger {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return GuestLedger()
        }
        return try JSONDecoder().decode(GuestLedger.self, from: data)
    }

    func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// Reconciliation: what to do about the outstanding input, from what the guest's own transcript
/// says became of it and the request being answered now. One pure function, so every case is a
/// value a test can make.
enum Reconciliation: Equatable {
    /// Never received: nothing the guest could do was done. The record goes, nothing it carried
    /// is counted seen, and whatever it carried is still unseen for the next input.
    case clear
    /// This request, already answered in the guest: the reply is written without asking again.
    case answered(String)
    /// An earlier request the log has moved on from, answered in the guest: its reply is owed the
    /// log, under its own nonce.
    case owed(OwedReply)
    /// This request, received and cut off: refused, never re-sent by itself.
    case unresolved
    /// This request, cut off, and the person asked again: sent afresh.
    case askAgain
    /// An earlier request, received and cut off, that the log has moved past: the guest saw it,
    /// so what it carried counts as seen, and the record goes.
    case superseded
    /// Nothing is being asked, and the outstanding input was cut off: it stays unresolved.
    case hold
    /// The transcript could not be read, or may still be being written: nothing is known, so the
    /// record stays as it is, nothing is sent, and the next attempt reads again.
    case unknown

    /// `request` is the nonce of the reply being asked for now, nil when only asked what is owed.
    static func of(_ pending: GuestLedger.Pending, verdict: GuestTranscript.Verdict,
                   request: String?) -> Reconciliation {
        // A record already known received — the guest answered it, or read it and was cut off —
        // stays received whatever a later read finds: a transcript not written yet, or since
        // cleared away, is no evidence that it never arrived.
        let verdict = verdict == .notReceived && pending.state != .sent ? .unresolved : verdict
        switch verdict {
        case .unreadable:
            return .unknown
        case .notReceived:
            return .clear
        case .answered(let text):
            guard request == pending.nonce else {
                return .owed(OwedReply(parents: pending.parents, nonce: pending.nonce, text: text))
            }
            return .answered(text)
        case .unresolved:
            guard let request else { return .hold }
            guard request == pending.nonce else { return .superseded }
            return pending.askAgain ? .askAgain : .unresolved
        }
    }
}

/// What the bridge moves the conversation's own file by (`SessionMove`, `docs/hub.md`): the app's
/// hubs over their channel (`PhoneSessions`), and a test's.
struct SessionCarrier: Sendable {
    /// Where Claude Code keeps the guest's conversations, and where one that came waits.
    var folder: SessionFolder
    var shelf: SessionShelf
    /// Every key and token the app holds; nil when one cannot be read, and then nothing is sent.
    var secrets: @Sendable () async -> [String]?
    /// The conversation of the device that runs the mind, within a time limit of its own.
    var fetch: @Sendable () async -> SessionMove?
    var give: @Sendable (SessionMove) async -> Void
}

/// The guest as the phone's brain: the resident Claude Code answers each turn, and the reply is
/// written to the log by the runner under the nonce contract the log already keeps, so the log
/// cannot tell it from any other reply.
///
/// The guest keeps its own conversation, so it is sent only what it has not seen: the person's
/// words, after any turns of the log it has not been given (a limb's turn, another primary's
/// reply) as a "meanwhile" block — or, for a session with nothing seen, the last `contextLimit`
/// turns of the log. What it has seen is `GuestLedger.seen`, advanced only once the reply to an
/// input, or what it said unasked, is in the log.
///
/// Before an input goes, the ledger records it (`pending`), with the uuid it carries. After any
/// crash, exit or teardown the bridge reads the guest's own transcript for that uuid
/// (`GuestTranscript`) and reconciles (`Reconciliation`): never received, it is sent; answered,
/// the reply is written without asking again; received and unanswered, it is unresolved — shown,
/// and asked again only when the person asks, since it may have run tools.
actor GuestBridge: Brain {
    /// How many turns of the log a session that has seen nothing is given; the older ones are its
    /// history, counted seen without being told. A session that has seen the log is told every
    /// turn it has not seen, however many: what it was told is all it knows of the conversation.
    static let contextLimit = 40

    private let conversation: any GuestConversation
    private let file: URL
    private let observe: @Sendable (GuestActivity) async -> Void
    private var ledger = GuestLedger()
    /// Whether `ledger` is the one on disk. Until it is, nothing is sent, nothing is written over
    /// the file, and every request reads it again; `ledgerUnread` says why the last read failed.
    private var loaded = false
    private var ledgerUnread: String?
    /// Whether a request is with the guest; the next waits its turn in `queue`, since the guest
    /// takes one turn at a time.
    private var asking = false
    /// Nonces whose words, still on their way to the guest, are to stop there (`stopHearing`).
    private var stopping: Set<String> = []
    /// Words withdrawn (`withdrawn`): never given, by any hear after. Not cleared by a hear's
    /// end, as `stopping` is, nor by a claim's hand-back.
    private var takenBack: Set<String> = []

    /// Whether words under `nonce` are not to be given now: stopped for this hear, withdrawn, or
    /// claimed by a cancel.
    /// Words a cancel has claimed and not yet withdrawn or handed back (`claim`, `unclaim`).
    /// Kept apart from `takenBack`, so a hand-back never frees words a withdrawal took.
    private var claimed: Set<String> = []
    private func halted(_ nonce: String) -> Bool {
        stopping.contains(nonce) || takenBack.contains(nonce) || claimed.contains(nonce)
    }
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var warming = false
    private let carrier: SessionCarrier?
    private let packer = SessionPacker()
    /// The conversation on its way from the device the mind is being taken from, and whether one
    /// that came waits to be taken up: no words go to the guest ahead of their turn until it is settled.
    private var arriving: Task<Void, Never>?
    private var waiting = false
    /// This phone's copy on its way to a hub.
    private var giving: Task<Void, Never>?
    /// Which session and process wrote each reply this bridge returned, by its nonce.
    private var provenance: [String: (session: String?, pid: Int32?)] = [:]
    /// The replies this bridge returned in this launch, by nonce, newest last: a request for one
    /// of them that was waiting behind the request that got it is handed the same words rather
    /// than asking the guest a second time.
    private var recent: [(nonce: String, text: String)] = []
    /// Counts sign-outs. An answer started under an earlier count was for a login that has gone:
    /// it records nothing, sends nothing and hands no reply back, wherever it was waiting when the
    /// count moved — the guest's own turn included — and neither does `owed`.
    private var login = 0
    /// Whether the last save of the ledger failed, so that the one on disk is behind.
    private var ledgerBehind = false
    /// Whether a sign-out is under way (`forget`).
    private var forgetting = false
    /// The guest's turns on inputs given ahead of their turn, by input: each is listened to by a
    /// task of the bridge's own, so the caller that gave the words can fail or go without the
    /// turn being lost, and holds the requests' one slot until it ends.
    private var flights: [String: Task<Void, Never>] = [:]
    /// What such a turn reported of its model and usage, and the resident process read as its
    /// input was sent, for the reply made of it.
    private var flown: [String: (model: String?, usage: StreamEvent.Usage?, pid: Int32?)] = [:]
    /// The nonces `hear` is at work on, each with the calls for the same nonce waiting on it.
    private var hearing: [String: [CheckedContinuation<Bool, Never>]] = [:]
    private let heardObserver: @Sendable (GuestHeard) async -> Void
    /// Where a request's failure is told (`failing`): the unified log at `notice` outside a test.
    private let note: @Sendable (String) -> Void

    /// `file` is the ledger; everything the bridge knows across launches is read from it here, or,
    /// when it cannot be read, at each request until it can.
    init(conversation: any GuestConversation, ledger file: URL, carrier: SessionCarrier? = nil,
         observe: @escaping @Sendable (GuestActivity) async -> Void = { _ in },
         heard: @escaping @Sendable (GuestHeard) async -> Void = { _ in },
         note: @escaping @Sendable (String) -> Void = GuestBridge.notice) {
        self.conversation = conversation
        self.file = file
        self.carrier = carrier
        waiting = carrier?.shelf.head() != nil
        self.observe = observe
        heardObserver = heard
        self.note = note
        do {
            ledger = try GuestLedger.load(file)
            loaded = true
        } catch {
            ledgerUnread = String(describing: error)
        }
    }

    // MARK: - Brain

    /// Answers `request` through the guest. Whatever it fails with is told at notice: by
    /// `failing` where the place is known, and here for anything that reached the caller untold
    /// (the guest not ready, a ledger that could not be written), by its kind alone.
    func answer(_ request: BrainRequest) async throws -> Reply {
        let told = Told()
        do {
            return try await Told.$current.withValue(told) {
                // One the conversation another device sent never took up is the guest's own to answer.
                do { return try await answering(request) } catch is WentBack { return try await answering(request) }
            }
        } catch {
            if !told.said {
                let kind = (error as? GuestBridgeError).map(Self.kind(of:)) ?? "failed (\(type(of: error)))"
                note("bridge: \(kind) at the request")
            }
            throw error
        }
    }

    /// Whether this request's failure has been told yet, carried down the request's own task.
    final class Told: @unchecked Sendable {
        @TaskLocal static var current: Told?
        var said = false
    }

    /// The guest went back to its own conversation with this request received by neither.
    private struct WentBack: Error {}

    private func answering(_ request: BrainRequest) async throws -> Reply {
        let login = self.login
        // A request bound to words the guest was given ahead of their turn is answered by that
        // input: waited for while the guest is still on it, and handed over without the slot,
        // which a later input given ahead may be holding.
        // Words given ahead that nothing bound to their turn, which is the one turn asked here:
        // this is their request, and their input is its answer.
        if request.answering.count == 1, let person = request.answering.first, request.parents == [person.ref] {
            await bind(nonce: person.nonce, person: person, reply: request.nonce)
            try stillCurrent(login)
        }
        if readLedger() {
            promote()
            if let heard = ledger.pending, heard.nonce == request.nonce, heard.person != nil {
                // Words given ahead that the log has moved past go here as on the path below,
                // counted with this input once its reply lands.
                let passed = passed(in: request.context)
                let named = Array(Set(heard.passed ?? []).union(passed.inputs))
                ledger.pending?.passed = named
                ledger.pending?.covers.formUnion(passed.received)
                ledger.pending?.parents = request.parents
                ledger.pending?.answering = request.answering.map(\.ref)
                try? save()
                if let flight = flights[heard.input] {
                    await flight.value
                    try stillCurrent(login)
                }
                if let now = ledger.pending, now.input == heard.input, now.nonce == request.nonce,
                   now.state == .answered, let text = now.text {
                    noteProvenance(of: now)
                    return reply(text, to: request, usage: flown[now.input]?.usage, model: flown[now.input]?.model)
                }
                // Anything else — cut off, never received, not known yet — is the record's to
                // say, read below as any outstanding input's is.
            }
        }
        if asking { await withCheckedContinuation { queue.append($0) } }
        asking = true
        defer { release() }
        // The wait for the slot can span a sign-out: a request from before it asks nothing now.
        try stillCurrent(login)

        // A ledger that cannot be read may hold an input the guest received: nothing is sent
        // until it can be read and that input reconciled.
        guard readLedger() else { throw failing(.failed(Self.ledgerUnreadable), at: "ledger unreadable") }
        // What an input the log moved past carried: the guest received it, so it is not told
        // again, but it is counted seen only when this request's reply lands, which covers it.
        var received = Coverage()
        var named: (inputs: Set<String>, received: Coverage) = ([], Coverage())
        if let known = recent.last(where: { $0.nonce == request.nonce }) {
            return reply(known.text, to: request, usage: nil, model: nil)
        }
        // The wait for the guest below is long, and a turn can be bound to words given ahead
        // while it lasts: what is found in `pending` after it is reconciled like any other
        // record before this request writes its own there.
        var session: String?
        composing: while true {
            // An input given ahead of its turn and left with no end known, by a launch that was
            // killed: read off the guest's transcript before anything else is sent.
            guard await settleEarly() else {
                try stillCurrent(login)
                throw failing(.failed(Self.unknown), at: "an early input's end not known")
            }
            try stillCurrent(login)
            repeat { reconciling: while let pending = ledger.pending {
                let verdict = await verdict(on: pending)
                // The read waited on the guest: a sign-out meanwhile makes it about a login that has
                // gone, and a record that moved meanwhile is read again.
                try stillCurrent(login)
                guard ledger.pending == pending else { continue reconciling }
                let outcome = Reconciliation.of(pending, verdict: verdict, request: request.nonce)
                if ledger.previous != nil, [.unresolved, .superseded].contains(outcome) {
                    // The conversation another device sent was given it and no answer came: the
                    // guest's own is gone back to, which was told none of it.
                    ledger.pending?.state = .unresolved
                    let back = await goBack()
                    try stillCurrent(login)
                    guard back else { throw failing(.failed(Self.stays), at: "reconciling: not gone back") }
                    received = Coverage()
                    // One this request did not read stays unresolved, as `.superseded` below says.
                    let read = Set((request.context + request.answering).map(\.ref))
                    guard outcome == .superseded, pending.answering.allSatisfy({ read.contains($0) }) else {
                        throw failing(.unresolved, at: "reconciling: the conversation that came did not answer")
                    }
                    try record(nil)
                    break reconciling
                }
                switch outcome {
                case .clear:
                    try record(nil)
                case .answered(let text):
                    // The ledger keeps the input until the reply is in the log (`landed`).
                    noteProvenance(of: pending)
                    ledger.pending?.state = .answered
                    ledger.pending?.text = text
                    // What a record moved past earlier in this request carried goes with it.
                    ledger.pending?.covers.formUnion(received)
                    try? save()
                    return reply(text, to: request, usage: nil, model: nil)
                case .owed:
                    // The runner writes an owed reply before it asks; one still here is a write that
                    // did not happen, and the next attempt makes it. What a record moved past
                    // earlier in this request carried goes with the record kept.
                    if received != Coverage() {
                        ledger.pending?.covers.formUnion(received)
                        try? save()
                    }
                    throw failing(.failed(Self.owedFirst), at: "reconciling: a reply owed")
                case .unresolved:
                    ledger.pending?.state = .unresolved
                    try save()
                    throw failing(.unresolved, at: "reconciling: the pending input unresolved")
                case .askAgain:
                    break
                case .superseded:
                    // Only a turn this request read can have been moved past by it: one bound
                    // since the log was read is read with the next request.
                    let read = Set((request.context + request.answering).map(\.ref))
                    guard pending.answering.allSatisfy({ read.contains($0) }) else {
                        throw failing(.failed("a turn the guest was cut off on was saved since the log was read"), at: "reconciling: superseded since the read")
                    }
                    received.formUnion(pending.covers)
                    try record(nil)
                case .hold:
                    break
                case .unknown:
                    throw failing(.failed(Self.unknown), at: "reconciling: the pending input's end not known")
                }
                break reconciling
            } } while promote()

            // Words given ahead whose turn this request shows in the log some other way — answered
            // by another device, moved past, or one head of a fork: the guest received them, so they
            // are not told again, and the reply it made of them is not written.
            // They leave the ledger when the reply to the input that counts them lands: an input
            // that is never received, or never answered, leaves them to be found again.
            named = passed(in: request.context + request.answering)

            // The record this request's own goes over: none, or one it is asking again.
            let standing = ledger.pending
            await conversation.use(model: ClaudeModel.effective(request.model).rawValue)
            Perf.mark("turn.bridge.begin")
            try await conversation.ready()
            Perf.mark("turn.bridge.guestReady")
            session = await conversation.sessionID()
            // `ready` can wait a long time, and a sign-out can come while it does.
            try stillCurrent(login)
            // Claude Code would not go on with the conversation another device sent.
            if ledger.previous != nil, session != ledger.session {
                let back = await goBack()
                try stillCurrent(login)
                guard back else { throw failing(.failed(Self.stays), at: "composing: not gone back") }
                received = Coverage()
                continue composing
            }
            if ledger.pending == standing { break composing }
        }
        received.formUnion(named.received)
        let fresh = session == nil || session != ledger.session
        if fresh {
            // A fresh session, or another one than the ledger's, has seen none of the log.
            ledger.session = session
            ledger.seen = Coverage()
            received = Coverage()
        }
        // What inputs still waiting on their turns told this session is not told again.
        let waiting = fresh ? Coverage() : outstanding()
        let unseen = request.context.filter {
            !ledger.seen.contains($0.ref) && !received.contains($0.ref) && !waiting.contains($0.ref) && !isOwn($0)
        }
        let told = fresh ? Array(unseen.suffix(Self.contextLimit)) : unseen
        let input = Self.render(unseen: told, answering: request.answering, fresh: fresh && !told.isEmpty)
        // What the guest has seen once this is answered: what the input tells it, what it received
        // of an input the log moved past, and, for a fresh session alone, the history before the
        // last `contextLimit` turns, which it is never told.
        var covers = Coverage(told.map(\.ref) + request.answering.map(\.ref))
        covers.formUnion(received)
        if fresh {
            covers.insert(request.context.map(\.ref))
            // The history a short read left out is history all the same: uncounted, the whole log
            // would be told to this session as news once it had been read.
            covers.insert(upTo: request.before)
        }
        let id = UUID().uuidString.lowercased()
        // Written before the input goes: after a crash this is how the transcript is asked.
        try record(GuestLedger.Pending(input: id, nonce: request.nonce, parents: request.parents,
                                       answering: request.answering.map(\.ref),
                                       covers: covers,
                                       session: session, sentAt: Date(), state: .sent,
                                       said: request.answering.map(\.nonce), passed: Array(named.inputs)))
        let pid = await conversation.residentPID()
        try stillCurrent(login)
        let updates: AsyncStream<GuestSession.TurnUpdate>
        do {
            updates = try await conversation.send(input, id: id)
        } catch {
            // Refused before anything was written: not received. The record may have landed
            // and another taken its place while the guest was asked for its process.
            if self.login == login, ledger.pending?.input == id { try? record(nil) }
            throw failing(.failed(String(describing: error)), at: "send refused (\(type(of: error)))")
        }

        let answering = request.answering.map(\.ref)
        await observe(.began(pid: pid, answering: answering))
        var model: String?, usage: StreamEvent.Usage?, end: GuestSession.TurnEnd?
        // Every message's words, the ones said before a tool call included: the result line
        // carries the last message's alone.
        var words = ReplyWords()
        for await update in updates {
            await observe(.update(update))
            switch update {
            case .event(.started(let started, let startedModel)):
                model = startedModel
                // After a sign-out the ledger is the next login's, and the session is not.
                guard self.login == login else { break }
                if ledger.pending?.input == id {
                    ledger.pending?.session = started
                    try? save()
                }
                provenance[request.nonce] = (started, pid)
            case .event(.usage(let reported)):
                usage = reported
            case .event(.text(let text, let message)):
                words.append(text, of: message)
            case .ended(let ended):
                end = ended
            case .event:
                break
            }
        }
        await observe(.gone(answering: answering))

        // The turn ran while nothing held the actor: a sign-out meanwhile makes whatever it came
        // to a login's that has gone. Nothing is recorded — the ledger went with the login — and
        // no reply is handed to the runner to write.
        guard self.login == login else { throw CancellationError() }
        guard let end else {
            // This task stopped listening — cancelled — with the turn still the guest's. Nothing
            // is known of it: the record stays as it was sent, and the next request reads the
            // transcript once the guest's turn is over (`settle`).
            throw CancellationError()
        }
        if case .answered(let result) = end {
            // The result's own text only for a turn whose stream carried no words at all.
            let said = words.text.isEmpty ? result.text ?? "" : words.text
            if ledger.pending?.input == id {
                ledger.pending?.state = .answered
                ledger.pending?.text = said
                try? save()
            }
            return reply(said, to: request, usage: usage, model: model)
        }
        if case .failed(.result) = end {
            // An error result is Claude Code's own word that it received the turn and ended it
            // without an answer. The process lives on and may still be writing its transcript,
            // so the transcript is not read: the turn is unresolved, never sent again by itself.
            if ledger.pending?.input == id {
                ledger.pending?.state = .unresolved
                try? save()
            }
            // One another device sent that fails its first turn may be one that cannot be gone on with.
            if ledger.previous != nil {
                await goBack()
                try stillCurrent(login)
            }
            throw failing(.unresolved, at: "the turn ended", end: end)
        }
        // Anything else is read off the transcript once nothing can still be writing it.
        let final = await conversation.settle()
        guard self.login == login else { throw CancellationError() }
        guard let pending = ledger.pending, pending.input == id else {
            throw failing(.failed(Self.describe(end)), at: "the record moved while the turn ran", end: end)
        }
        // A process not confirmed gone may still be writing: the record stays, and the next
        // request reads again.
        guard final else { throw failing(.failed(Self.unknown), at: "the process not confirmed gone", end: end) }
        let verdict = GuestTranscript.verdict(for: id, home: conversation.home, session: pending.session, since: pending.sentAt)
        if ledger.previous != nil {
            // Any end but an answer may be the doing of the conversation another device sent, which
            // can end Claude Code or silence it. The guest's own is gone back to. One that cannot be
            // read may have answered, and is kept until it can be.
            switch verdict {
            case .answered, .unreadable: break
            case .notReceived:
                try? record(nil)
                let back = await goBack()
                try stillCurrent(login)
                if back { throw WentBack() }
            case .unresolved:
                ledger.pending?.state = .unresolved
                await goBack()
                try stillCurrent(login)
            }
        }
        switch verdict {
        case .notReceived:
            try? record(nil)
            throw failing(.failed(Self.describe(end)), at: "the transcript: not received", end: end)
        case .answered(let text):
            ledger.pending?.state = .answered
            ledger.pending?.text = text
            try? save()
            return reply(text, to: request, usage: usage, model: model)
        case .unresolved:
            ledger.pending?.state = .unresolved
            try? save()
            throw failing(.unresolved, at: "the transcript: unresolved", end: end)
        case .unreadable:
            // The record stays: the next request reads again before it sends anything.
            throw failing(.failed(Self.unknown), at: "the transcript: unreadable", end: end)
        }
    }

    /// Why a turn waits when the guest's transcript could not be read, or the process the turn
    /// went to is not confirmed gone, so its transcript may still be being written.
    static let unknown = "whether the guest received the turn is not known yet (its transcript could not be read, or may still be being written); nothing is sent until it is"

    /// Why a turn waits when the bridge's own ledger could not be read.
    /// A pass refused because a reply the guest finished is owed the log first: the next pass
    /// writes it and then answers, so no reply has stopped.
    static let owedFirst = "a reply the guest finished is still to be written"
    /// Why a turn waits when the guest's own conversation could not be put back.
    static let stays = "the guest could not be put back on its own conversation; nothing is sent until it is"
    static let ledgerUnreadable = "the record of what the guest was sent could not be read, so whether it received the turn is not known; nothing is sent until it can be"

    func landed(_ reply: Turn, nonce: String) async {
        // Unread, the ledger stays as it is on disk; the reply is in the log under its nonce, and
        // the record is reconciled against it once the ledger can be read.
        guard readLedger() else { return }
        if let index = ledger.unasked?.firstIndex(where: { $0.nonce == nonce }) {
            // The session that said them has them; one begun since is told them.
            if ledger.unasked?[index].session == ledger.session { ledger.seen.insert([reply.ref]) }
            ledger.unasked?.remove(at: index)
            try? save()
            return
        }
        let waiting = ledger.early?.firstIndex { $0.bound?.nonce == nonce }
        let held = ledger.pending?.nonce == nonce ? ledger.pending : nil
        guard let pending = held ?? waiting.flatMap({ ledger.early?[$0].bound }) else { return }
        // What the input covered is seen only once the guest is known to have received it: it
        // answered, or read it and was cut off. A reply another device wrote under the nonce, for
        // an input whose fate here is not known, settles the request and counts nothing, so
        // those turns go with the next input rather than never. The reply is seen only when it is
        // the guest's own.
        // An input that went to a session the guest has since left told this one nothing.
        let current = pending.session == nil || ledger.session == nil || pending.session == ledger.session
        if pending.state != .sent, current {
            ledger.seen.formUnion(pending.covers)
            if let session = pending.session { ledger.session = session }
        }
        // Another device's reply under the same nonce is not what the guest wrote, and is told;
        // so is one that cannot be compared, the record holding no words.
        if pending.state == .answered, current, pending.text == reply.text { ledger.seen.insert([reply.ref]) }
        settle(pending.said ?? [])
        if pending.state != .sent, let passed = pending.passed { ledger.early?.removeAll { passed.contains($0.input) && $0.bound == nil } }
        flown[pending.input] = nil
        if held != nil { ledger.pending = nil } else if let waiting { ledger.early?.remove(at: waiting) }
        // The next input bound and waiting for the slot takes it.
        promote()
        try? save()
        give()
    }

    // MARK: - The conversation's own file, to and from a hub

    /// The mind is about to be taken from the device that runs it: that device's conversation is
    /// asked for, and the first turn here waits for it (`prepare`), as long as the carrier allows.
    func expectMove() {
        guard let carrier, arriving == nil, !forgetting else { return }
        let login = self.login
        arriving = Task {
            let move = await carrier.fetch()
            // A sign-out meanwhile has put the next login's state here.
            guard self.login == login else { return }
            if let move { try? carrier.shelf.keep(move) }
            waiting = carrier.shelf.head() != nil
            arriving = nil
            Perf.mark("session.arrived \(move == nil ? "none" : "yes")")
        }
    }

    func prepare(_ answering: [Turn], context: [Turn]) async {
        await arriving?.value
        await takeUp(context)
    }

    /// Whether words have to wait for their turn, since which conversation they go to is not settled:
    /// one is on its way, waits to be taken up, or has not answered here yet.
    private var unsettled: Bool {
        arriving != nil || ledger.previous != nil || (waiting && ledger.pending == nil && ledger.early?.isEmpty != false)
    }

    /// Goes on with the conversation that came, in place of the guest's own, when it has been told
    /// more of `context`, the log as it stands (`NativeBrain.takeUp` is the hub's side of this). Not
    /// while an input is outstanding, which is this conversation's. One that is no better is let go.
    private func takeUp(_ context: [Turn]) async {
        let isFree = { self.ledger.pending == nil && self.ledger.early?.isEmpty != false }
        guard let carrier, waiting, !forgetting, readLedger(), isFree() else { return }
        let login = self.login
        if asking { await withCheckedContinuation { queue.append($0) } }
        asking = true
        defer { release() }
        let standing = await conversation.sessionID()
        guard self.login == login, !forgetting, isFree() else { return }
        defer { if self.login == login { waiting = carrier.shelf.head() != nil } }
        let refs = context.map(\.ref)
        let fresh = standing == nil || standing != ledger.session
        let own = fresh ? refs.count + 1 : refs.reduce(0) { $0 + (ledger.seen.contains($1) ? 0 : 1) }
        guard let head = carrier.shelf.head(), head.unseen(refs) < own, let move = carrier.shelf.load(), move.head == head else {
            Perf.mark("session.takeUp own")
            return carrier.shelf.clear()
        }
        guard let session = try? carrier.folder.place(move) else {
            Perf.mark("session.takeUp failed")
            return carrier.shelf.clear()
        }
        // The ledger first, then the guest: a launch that finds the guest on another conversation than
        // the ledger's while there is one to go back to goes back (`answering`).
        let before = ledger
        // One that came before and never answered is not what to go back to.
        ledger.previous = before.previous ?? .init(session: fresh ? standing : before.session, seen: fresh ? Coverage() : before.seen, placed: fresh ? nil : before.placed)
        (ledger.session, ledger.placed, ledger.seen) = (session, session, Coverage(runs: head.seen))
        let saved = (try? save()) != nil
        var taken = saved
        if taken {
            taken = await resume(session, sparingAgents: true, login: login)
            guard self.login == login else { return carrier.folder.remove(session) }
        }
        if taken {
            if before.previous != nil, let unanswered = before.placed { carrier.folder.remove(unanswered) }
            Perf.mark("session.takeUp moved bytes=\(move.transcript.count)")
        } else {
            // These alone: what the guest said unasked can have been recorded meanwhile (`unasked`).
            (ledger.session, ledger.seen, ledger.placed, ledger.previous) = (before.session, before.seen, before.placed, before.previous)
            // Unsaved, a ledger on disk that names it still does, and the next launch goes back.
            if (try? save()) != nil || !saved { carrier.folder.remove(session) }
            Perf.mark("session.takeUp failed")
        }
        carrier.shelf.clear()
    }

    /// Has the guest go on with `session`. A sign-out that ran meanwhile may have cleared the guest's
    /// conversation before this put one there: that one is the last login's, and goes too.
    private func resume(_ session: String?, sparingAgents: Bool, login: Int) async -> Bool {
        let done = await conversation.resume(session, sparingAgents: sparingAgents)
        guard self.login != login else { return done }
        if let session, await conversation.sessionID() == session { await conversation.forget() }
        return false
    }

    /// Back to the guest's own conversation, whose file nothing has touched: what an input told the
    /// one that came is counted told to nobody, and that one goes once the ledger no longer names it.
    /// False, with the record as it was, when the guest could not be put on it: it is tried again.
    @discardableResult private func goBack() async -> Bool {
        guard let previous = ledger.previous else { return true }
        let login = self.login, left = ledger.placed
        // The guest first, as `takeUp` says.
        _ = await resume(previous.session, sparingAgents: false, login: login)
        guard self.login == login else {
            if let left { carrier?.folder.remove(left) }
            return false
        }
        guard await conversation.sessionID() == previous.session, self.login == login else { return false }
        // One that had been told nothing of the log is a fresh one to it still.
        ledger.session = previous.seen == Coverage() ? nil : previous.session
        ledger.seen = previous.seen
        ledger.placed = previous.placed
        ledger.previous = nil
        ledger.pending?.session = nil
        ledger.pending?.covers = Coverage()
        if (try? save()) != nil, let left { carrier?.folder.remove(left) }
        Perf.mark("session.wentBack")
        return true
    }

    /// Sends this phone's conversation ahead to a hub, for it to go on with when it takes the mind:
    /// after each reply that lands with nothing outstanding, with no key or token in it. The newest
    /// one replaces one still on its way.
    private func give() {
        guard let carrier, !forgetting, !asking, ledger.pending == nil, ledger.early?.isEmpty != false, let session = ledger.session,
              let transcript = carrier.folder.transcript(of: session) else { return }
        let login = self.login, seen = ledger.seen.runs, results = carrier.folder.results(of: session), before = giving
        before?.cancel()
        giving = Task {
            // One at a time, so the packer and the hub see them in order.
            await before?.value
            guard !Task.isCancelled else { return }
            // Read after the transcript, so a value answered meanwhile is not in it and unknown.
            guard let secrets = await carrier.secrets() else { return Perf.mark("session.give refused keysUnread") }
            guard let move = await packer.pack(session: session, at: carrier.folder.at(session), seen: seen, transcript: transcript,
                                               results: results, secrets: secrets),
                  self.login == login, !Task.isCancelled else { return }
            await carrier.give(move)
        }
    }

    func unresolved() async -> Set<TurnRef> {
        guard readLedger(), let pending = ledger.pending, pending.state == .unresolved, !pending.askAgain else { return [] }
        return Set(pending.answering)
    }

    func firstUntold(upTo newest: [DeviceID: Int64]) async -> [DeviceID: Int64] {
        guard readLedger(), ledger.session != nil else { return [:] }
        return newest.reduce(into: [:]) { $0[$1.key] = ledger.seen.firstMissing(of: $1.key, upTo: $1.value) }
    }

    func owed() async -> OwedReply? {
        guard readLedger() else { return nil }
        promote()
        guard let pending = ledger.pending else { return nil }
        // An answer already known is owed as it stands, with no read of the guest's transcript
        // and so no wait for the slot: a later input given ahead may be holding it, and the
        // reply owed is written before that one's turn all the same.
        if pending.state == .answered, let text = pending.text {
            noteProvenance(of: pending)
            return OwedReply(parents: pending.parents, nonce: pending.nonce, text: text)
        }
        guard !asking else { return nil }
        let login = self.login
        // The read waits on the guest; holding the requests' one slot while it does keeps any
        // request from reconciling or replacing the record meanwhile.
        asking = true
        defer { release() }
        let verdict = await verdict(on: pending)
        // A sign-out while the transcript was waited for leaves nothing owed: the reply was the
        // last login's, and it is never written after it.
        guard self.login == login, ledger.pending == pending else { return nil }
        switch Reconciliation.of(pending, verdict: verdict, request: nil) {
        case .clear:
            try? record(nil)
        case .owed(let owed):
            ledger.pending?.state = .answered
            ledger.pending?.text = owed.text
            try? save()
            noteProvenance(of: pending)
            return owed
        case .hold where pending.state != .unresolved:
            ledger.pending?.state = .unresolved
            try? save()
        default:
            break
        }
        return nil
    }

    /// Whether `turn` is words this session said unasked, in the log before the ledger heard so.
    private func isOwn(_ turn: Turn) -> Bool {
        ledger.unasked?.contains { $0.nonce == turn.nonce && $0.session == ledger.session } ?? false
    }

    /// The words are the guest's from a turn of its own, kept in the ledger from here, since the
    /// session gives them once. While the guest holds words of the person's that the log does not
    /// have yet they wait, so that the log has both in the order they were said. A save that fails
    /// is tried again each time this is asked, on every pass of the chat's loop.
    func unasked() async -> UnaskedWords? {
        guard !forgetting, readLedger() else { return nil }
        let login = self.login
        let said = await conversation.takeOwnWords()
        // Said to the last login, they are not this one's.
        guard self.login == login else { return nil }
        if !said.isEmpty {
            ledger.unasked = (ledger.unasked ?? []) + said.map { .init(nonce: "unasked/\($0.id)", text: $0.text, session: $0.session) }
        }
        if !said.isEmpty || (ledgerBehind && ledger.unasked?.isEmpty == false) { try? save() }
        guard ledger.early?.contains(where: { $0.bound == nil }) != true else { return nil }
        return ledger.unasked?.first.map { UnaskedWords(nonce: $0.nonce, text: $0.text) }
    }

    func use(model: ClaudeModel) async {
        await conversation.use(model: ClaudeModel.effective(model).rawValue)
    }

    func use(compaction: Compaction.Setting) async {
        await conversation.use(compactAt: compaction.percent)
    }

    func use(threads: MessageThreads.Setting) async {
        await conversation.use(threads: threads.launched)
    }

    // MARK: - Compaction

    /// Asks Claude Code to compact its conversation now. It is not a turn of the log: it has no
    /// nonce, no record in the ledger, no reply and no coverage, so a crash under it owes
    /// nothing and the next request reconciles exactly what it would have. It takes the
    /// requests' one slot, so it never runs beside a turn and one asked for during a turn runs
    /// when that turn has ended. Done only on Claude Code's own boundary followed by a result
    /// that is not an error.
    func compact() async -> Compaction.Outcome {
        let login = self.login
        if asking { await withCheckedContinuation { queue.append($0) } }
        asking = true
        defer { release() }
        guard self.login == login else { return .unavailable(Self.signedOut) }
        do {
            try await conversation.ready()
        } catch {
            return .unavailable(String(describing: error))
        }
        // A turn whose asker stopped listening gave the slot back while the guest is still on it:
        // the compaction waits for the guest itself to be free, as a read of its transcript does.
        _ = await conversation.settle()
        guard self.login == login else { return .unavailable(Self.signedOut) }
        let updates: AsyncStream<GuestSession.TurnUpdate>
        do {
            updates = try await conversation.send(Self.compactCommand, id: UUID().uuidString.lowercased())
        } catch {
            return .unavailable(String(describing: error))
        }
        var boundary: StreamEvent.Compacted?, reason: String?, end: GuestSession.TurnEnd?
        for await update in updates {
            switch update {
            case .event(.compacted(let compacted)): boundary = compacted
            case .event(.compactFailed(let why)): reason = why
            case .ended(let ended): end = ended
            case .event: break
            }
        }
        guard self.login == login else { return .unavailable(Self.signedOut) }
        if case .answered = end, let boundary { return .done(pre: boundary.pre, post: boundary.post) }
        if let reason { return .failed(reason) }
        if case .answered = end { return .failed("Claude Code answered without compacting") }
        return .failed(end.map(Self.describe) ?? "the guest's turn ended with nothing said")
    }

    static let compactCommand = "/compact"
    static let signedOut = "signed out"

    // MARK: - Words given ahead of their turn

    func hear(_ words: String, nonce: String, context: [Turn]?, model: ClaudeModel) async -> Bool {
        // A second call for a nonce being heard waits for the first's answer and sends nothing.
        if hearing[nonce] != nil {
            return await withCheckedContinuation { hearing[nonce]?.append($0) }
        }
        hearing[nonce] = []
        // The words are as the log will hold them (`Harness`'s `logged`), the spoken mark
        // included, and are given as `answer` would give their turn.
        let login = self.login
        let heard = await begin(SpokenTurn.input(words), nonce: nonce, context: context, model: model, login: login)
        stopping.remove(nonce)
        (hearing.removeValue(forKey: nonce) ?? []).forEach { $0.resume(returning: heard) }
        return heard
    }

    /// Gives the guest the words, recorded first, and leaves its turn on them to `fly`. False,
    /// with nothing sent, whenever the ledger cannot say the guest is free to be given them: a
    /// read that failed, an input outstanding whose end is not known or that was cut off. The
    /// turn is then asked by `answer` once it is saved, which reconciles as it always has.
    private func begin(_ words: String, nonce: String, context known: [Turn]?, model: ClaudeModel, login: Int) async -> Bool {
        guard self.login == login, !unsettled else { return false }
        let context = known ?? []
        guard readLedger() else { return false }
        if holds(nonce), !adrift(nonce) { return true }
        // Words whose turn the log already holds are asked as any turn in the log is: an input
        // for them may have gone and landed before, and is not sent a second time from here.
        // Without a read to show it, the ledger's own memory of the replies that landed says so.
        guard !context.contains(where: { $0.role == .person && $0.nonce == nonce }),
              ledger.settled?.contains(nonce) != true else { return false }
        if asking { await withCheckedContinuation { queue.append($0) } }
        asking = true
        var flying = false
        defer { if !flying { release() } }
        guard self.login == login, !halted(nonce), readLedger() else { return false }
        // An input a killed launch left with its end unknown is read off the transcript first:
        // one the guest never received is sent now, and not held as heard.
        guard await settleEarly(), self.login == login, !halted(nonce) else { return false }
        if holds(nonce) { return true }
        guard ledger.settled?.contains(nonce) != true else { return false }
        promote()
        // Words cut off ahead of their turn wait for the person, as a cut-off turn does.
        guard ledger.early?.contains(where: { $0.state == .unresolved }) != true else { return false }
        if let pending = ledger.pending, pending.state != .answered {
            guard pending.state == .sent else { return false }
            let verdict = await verdict(on: pending)
            guard self.login == login, ledger.pending == pending else { return false }
            switch Reconciliation.of(pending, verdict: verdict, request: nil) {
            case .clear:
                guard (try? record(nil)) != nil else { return false }
            case .owed(let owed):
                ledger.pending?.state = .answered
                ledger.pending?.text = owed.text
                try? save()
            default:
                return false
            }
        }

        await conversation.use(model: ClaudeModel.effective(model).rawValue)
        Perf.mark("turn.bridge.begin")
        guard (try? await conversation.ready()) != nil else { return false }
        Perf.mark("turn.bridge.guestReady")
        let session = await conversation.sessionID()
        guard self.login == login, !halted(nonce) else { return false }
        let fresh = session == nil || session != ledger.session
        // A session with nothing of the conversation in it, and no read of the log to tell it:
        // the words wait for the read rather than be answered by a guest that knows none of it.
        // One that has its own conversation to go on is told what it has missed with a later input.
        guard !(fresh && known == nil) else { return false }
        if fresh {
            ledger.session = session
            ledger.seen = Coverage()
        }
        let waiting = fresh ? Coverage() : outstanding()
        // A turn the guest was given ahead as words is not told back to it as another device's.
        let given = fresh ? [] : Set((ledger.early ?? []).filter { $0.state != .sent || flights[$0.input] != nil }.map(\.person))
        let unseen = context.filter {
            !ledger.seen.contains($0.ref) && !waiting.contains($0.ref) && !isOwn($0)
                && !($0.role == .person && given.contains($0.nonce))
        }
        let told = fresh ? Array(unseen.suffix(Self.contextLimit)) : unseen
        let input = Self.render(unseen: told, words: words, fresh: fresh && !told.isEmpty)
        // What the guest was told, and nothing the log came to hold after `context` was read:
        // that goes with a later input.
        var covers = Coverage(told.map(\.ref))
        if fresh { covers.insert(context.map(\.ref)) }
        let id = UUID().uuidString.lowercased()
        // Written before the input goes: after a crash this is how the transcript is asked.
        ledger.early = (ledger.early ?? []) + [GuestLedger.Early(person: nonce, input: id, covers: covers, session: session,
                                                                 sentAt: Date(), state: .sent)]
        guard (try? save()) != nil else {
            ledger.early?.removeAll { $0.input == id }
            return false
        }
        let pid = await conversation.residentPID()
        guard self.login == login, !halted(nonce) else {
            if self.login == login { drop(id) }
            return false
        }
        let updates: AsyncStream<GuestSession.TurnUpdate>
        do {
            updates = try await conversation.send(input, id: id)
        } catch {
            // Refused before anything was written: not received.
            if self.login == login { drop(id) }
            return false
        }
        flying = true
        flights[id] = Task { await self.fly(id, person: nonce, updates: updates, pid: pid, login: login) }
        return true
    }

    /// The guest's turn on an input given ahead, followed to its end whoever is or is not
    /// waiting for it, and concluded onto whichever record holds the input by then: the one made
    /// when it was heard, or the bound one. The rules are `answer`'s own.
    private func fly(_ id: String, person nonce: String, updates: AsyncStream<GuestSession.TurnUpdate>,
                     pid: Int32?, login: Int) async {
        await heardObserver(.began(nonce))
        await observe(.began(pid: pid, answering: [], heard: nonce))
        var model: String?, usage: StreamEvent.Usage?, end: GuestSession.TurnEnd?
        // Every message's words, as `answer` gathers them.
        var words = ReplyWords()
        for await update in updates {
            await observe(.update(update))
            switch update {
            case .event(.started(let started, let startedModel)):
                model = startedModel
                // After a sign-out the ledger is the next login's, and the session is not.
                guard self.login == login else { break }
                if ledger.pending?.input == id { ledger.pending?.session = started }
                if let index = ledger.early?.firstIndex(where: { $0.input == id }) {
                    ledger.early?[index].session = started
                    ledger.early?[index].bound?.session = started
                }
                // A session begun by this input is the one the next is given to.
                if ledger.session == nil, whereabouts(of: id) != nil { ledger.session = started }
                try? save()
            case .event(.usage(let reported)):
                usage = reported
            case .event(.text(let text, let message)):
                words.append(text, of: message)
            case .ended(let ended):
                end = ended
            case .event:
                break
            }
        }
        await observe(.gone(answering: [], heard: nonce))
        var reply: String?
        // A sign-out meanwhile makes whatever the turn came to a login's that has gone.
        if self.login == login {
            flown[id] = (model, usage, pid)
            switch end {
            case .answered(let result):
                reply = words.text.isEmpty ? result.text ?? "" : words.text
                conclude(id, .answered, text: reply)
            case .failed(.result):
                // Claude Code's own word that it received the turn and ended it unanswered.
                conclude(id, .unresolved)
            case nil:
                // The stream ended with no end said: nothing is known, and the record stays.
                break
            default:
                // Anything else is read off the transcript once nothing can still be writing it.
                let final = await conversation.settle()
                if self.login == login, final, let (session, sentAt) = whereabouts(of: id) {
                    switch GuestTranscript.verdict(for: id, home: conversation.home, session: session, since: sentAt) {
                    case .notReceived: drop(id)
                    case .answered(let text):
                        reply = text
                        conclude(id, .answered, text: text)
                    case .unresolved: conclude(id, .unresolved)
                    case .unreadable: break
                    }
                }
            }
        }
        let kept = self.login == login && whereabouts(of: id) != nil
        flights[id] = nil
        release()
        // Words taken back while the guest was on them have no record, and no reply to draw.
        if self.login == login { await heardObserver(.ended(nonce, reply: kept ? reply : nil)) }
    }

    func bind(nonce: String, person: Turn, reply: String) async {
        // Words on their way to the guest are recorded, or refused, before their turn is bound:
        // a bind that ran ahead of the record would leave `answer` to send them a second time.
        if hearing[nonce] != nil { _ = await withCheckedContinuation { hearing[nonce]?.append($0) } }
        guard readLedger(), let index = ledger.early?.firstIndex(where: { $0.person == nonce }),
              let early = ledger.early?[index] else { return }
        // What the input told, and the turn it answers: nothing the log holds besides, since the
        // guest was told none of it.
        var covers = early.covers
        covers.insert([person.ref])
        let bound = GuestLedger.Pending(input: early.input, nonce: reply, parents: [person.ref], answering: [person.ref],
                                        covers: covers, session: early.session, sentAt: early.sentAt, state: early.state,
                                        text: early.text, person: nonce, said: [nonce])
        promote()
        // The list may have moved: the input is found again by its uuid.
        guard let index = ledger.early?.firstIndex(where: { $0.input == early.input }) else { return }
        if ledger.pending == nil {
            ledger.early?.remove(at: index)
            ledger.pending = bound
        } else {
            // Another reply is still owed the log: this one takes the slot when that lands.
            ledger.early?[index].bound = bound
        }
        try? save()
    }

    func stopHearing(nonce: String) async {
        if hearing[nonce] != nil { stopping.insert(nonce) }
    }

    func withdrawn(nonce: String) async {
        // Whether or not a hear is under way: one that reaches the bridge after this, from a
        // giving of the line that read the line before the words came off it, sends nothing.
        takenBack.insert(nonce)
        // A bound input's turn is in the log, and what is in the log is said.
        guard readLedger(), ledger.early?.contains(where: { $0.person == nonce && $0.bound == nil }) == true else { return }
        ledger.early?.removeAll { $0.person == nonce && $0.bound == nil }
        try? save()
    }

    /// Takes the words said under `nonce` back before the guest is given them, or refuses: an
    /// input recorded for them — written before it goes, and kept until its turn is bound or
    /// taken back — may already be with the guest. Nothing awaits between the look and the mark,
    /// and `begin` asks the mark after every wait up to the record, so no input for the words is
    /// recorded once this has said true. Words already taken back, by a withdrawal or a claim
    /// still outstanding, are refused too: a second claim's hand-back would take the first's
    /// mark away.
    func claim(nonce: String) async -> Bool {
        guard !takenBack.contains(nonce), !claimed.contains(nonce), readLedger(), !holdsAhead(nonce) else { return false }
        claimed.insert(nonce)
        return true
    }

    /// The ledger records an input for the words, given ahead or being asked: what a relaunch
    /// finds as much as this launch. A ledger that cannot be read says nothing.
    func began(nonce: String) async -> Bool {
        readLedger() && holdsAhead(nonce)
    }

    func unclaim(nonce: String) async {
        claimed.remove(nonce)
    }

    /// The words the guest has been given, or may have, and whose turn the log does not hold:
    /// an input recorded for them ahead of their turn, or the one being asked. What a cancel is
    /// not offered for, a relaunch included.
    /// Nil when the ledger cannot be read: nothing is known of what the guest has.
    func givenAhead() -> Set<String>? {
        guard readLedger() else { return nil }
        var given = Set((ledger.early ?? []).map(\.person))
        if let person = ledger.pending?.person { given.insert(person) }
        return given
    }

    /// Whether the ledger, as read, records an input for the words under `nonce`: what `claim`
    /// refuses and `givenAhead` names.
    private func holdsAhead(_ nonce: String) -> Bool {
        ledger.early?.contains(where: { $0.person == nonce }) == true || ledger.pending?.person == nonce
    }

    /// The words given ahead, and not bound, whose guest turn was cut off with no answer: the
    /// guest holds them and is not given them again unless the person asks, so nothing is coming
    /// for them. What the chat draws as failed.
    func cutOffAhead() -> Set<String> {
        guard readLedger() else { return [] }
        return Set((ledger.early ?? []).filter { $0.state == .unresolved && $0.bound == nil }.map(\.person))
    }

    /// The nonces among `unsaved()` whose turns are saved and whose replies this device owes
    /// the log: written by the next pass whatever the log has gone on to hold.
    func owedAhead() -> Set<String> {
        guard readLedger() else { return [] }
        // The one in `pending`, and those bound and waiting behind it.
        var owed = Set((ledger.early ?? []).filter { $0.bound != nil && $0.state == .answered }.map(\.person))
        if let pending = ledger.pending, pending.state == .answered, let person = pending.person { owed.insert(person) }
        return owed
    }

    /// The guest's replies to words given ahead that the log does not hold yet, by the person's
    /// nonce: what the screen draws under those words until their turns land.
    func unsaved() -> [String: String] {
        guard readLedger() else { return [:] }
        var replies: [String: String] = [:]
        for early in ledger.early ?? [] where early.state == .answered { replies[early.person] = early.text }
        if let pending = ledger.pending, pending.state == .answered, let person = pending.person { replies[person] = pending.text }
        return replies
    }

    /// Whether the guest was given the words said under `nonce` and their reply is not in the log.
    private func holds(_ nonce: String) -> Bool {
        // An input asked once its turn was saved is the guest's as much as one given ahead.
        ledger.pending?.said?.contains(nonce) == true || ledger.pending?.person == nonce || ledger.early?.contains { $0.person == nonce } == true
    }

    /// The inputs given ahead, and not bound, whose turns are among `turns`: the log holds them
    /// some other way, and they leave `early` when the reply to the input that counts them lands. With them, what the guest's session
    /// received of them, to be counted seen with the input that follows; an input that went to
    /// a session the guest has since left told this one nothing.
    private func passed(in turns: [Turn]) -> (inputs: Set<String>, received: Coverage) {
        var received = Coverage(), inputs: Set<String> = []
        for early in ledger.early ?? [] where early.bound == nil {
            guard let turn = turns.first(where: { $0.role == .person && $0.nonce == early.person }) else { continue }
            if early.state != .sent, early.session == nil || early.session == ledger.session {
                received.formUnion(early.covers)
                received.insert([turn.ref])
            }
            inputs.insert(early.input)
            settle([early.person])
        }
        return (inputs, received)
    }

    /// Whether the input for `nonce` is one a killed launch left unbound with its end unknown.
    private func adrift(_ nonce: String) -> Bool {
        ledger.early?.contains { $0.person == nonce && $0.state == .sent && flights[$0.input] == nil } == true
    }

    /// Remembers that the replies to the turns said under `nonces` are settled in the log.
    private func settle(_ nonces: [String]) {
        guard !nonces.isEmpty else { return }
        ledger.settled = Array(((ledger.settled ?? []).filter { !nonces.contains($0) } + nonces).suffix(GuestLedger.settledLimit))
    }

    /// What the inputs whose replies are not in the log yet told the guest: seen by this session
    /// already, though counted seen only when each lands.
    private func outstanding() -> Coverage {
        var told = Coverage()
        let here = { (session: String?) in session == nil || session == self.ledger.session }
        for early in ledger.early ?? [] where here(early.session) { told.formUnion(early.bound?.covers ?? early.covers) }
        if let pending = ledger.pending, pending.state == .answered, here(pending.session) { told.formUnion(pending.covers) }
        return told
    }

    /// The first input bound and waiting takes `pending` when nothing holds it.
    @discardableResult
    private func promote() -> Bool {
        guard ledger.pending == nil, let index = ledger.early?.firstIndex(where: { $0.bound != nil }) else { return false }
        ledger.pending = ledger.early?[index].bound
        ledger.early?.remove(at: index)
        try? save()
        return true
    }

    /// Reads what became of each input given ahead whose end no task of this launch is following
    /// (the app was killed with the guest on it), off the guest's transcript. False when one
    /// cannot be known yet: nothing is sent until it can.
    private func settleEarly() async -> Bool {
        while let early = ledger.early?.first(where: { $0.state == .sent && flights[$0.input] == nil }) {
            let login = self.login
            guard await conversation.settle(), self.login == login else { return false }
            switch GuestTranscript.verdict(for: early.input, home: conversation.home, session: early.session, since: early.sentAt) {
            case .unreadable: return false
            case .notReceived: drop(early.input)
            case .answered(let text): conclude(early.input, .answered, text: text)
            case .unresolved: conclude(early.input, .unresolved)
            }
            // A record that would not change is one the disk refused: nothing more is known.
            if ledger.early?.contains(early) == true { return false }
        }
        return true
    }

    /// Writes what became of the input `id` onto whichever record holds it.
    private func conclude(_ id: String, _ state: GuestLedger.Pending.State, text: String? = nil) {
        if ledger.pending?.input == id {
            ledger.pending?.state = state
            ledger.pending?.text = text
        }
        if let index = ledger.early?.firstIndex(where: { $0.input == id }) {
            ledger.early?[index].state = state
            ledger.early?[index].text = text
            ledger.early?[index].bound?.state = state
            ledger.early?[index].bound?.text = text
        }
        try? save()
    }

    /// The input `id` was never received: its record goes, and nothing it carried is counted.
    private func drop(_ id: String) {
        if ledger.pending?.input == id { ledger.pending = nil }
        ledger.early?.removeAll { $0.input == id }
        try? save()
    }

    private func whereabouts(of id: String) -> (session: String?, sentAt: Date)? {
        if let pending = ledger.pending, pending.input == id { return (pending.session, pending.sentAt) }
        return ledger.early?.first { $0.input == id }.map { ($0.session, $0.sentAt) }
    }

    func forget() async {
        // Until the session has forgotten, what it gives is the last login's.
        forgetting = true
        defer { forgetting = false }
        login += 1
        takenBack = []
        claimed = []
        flown = [:]
        let placed = readLedger() ? [ledger.placed, ledger.previous?.placed].compactMap { $0 } : []
        ledger = GuestLedger()
        loaded = true
        ledgerUnread = nil
        try? FileManager.default.removeItem(at: file)
        provenance = [:]
        recent = []
        arriving?.cancel()
        giving?.cancel()
        (arriving, giving, waiting) = (nil, nil, false)
        carrier?.shelf.clear()
        await packer.forget()
        await conversation.forget()
        // Once nothing writes them: no record names them any more.
        for session in placed { carrier?.folder.remove(session) }
    }

    func describe() async -> String {
        var parts = ["Claude Code in the guest: \(await conversation.status())"]
        if let why = ledgerUnread {
            parts.append("the bridge's ledger could not be read (\(why)); nothing is sent until it can be")
            return parts.joined(separator: "; ")
        }
        parts.append("seen \(ledger.seen.count) turns" + (ledger.session.map { " of session \($0)" } ?? ""))
        if let pending = ledger.pending {
            switch pending.state {
            case .sent: parts.append("a turn with the guest")
            case .answered: parts.append("a reply from the guest still to be written")
            case .unresolved: parts.append("a turn cut off, waiting to be asked again")
            }
        }
        if let early = ledger.early, !early.isEmpty {
            parts.append("\(early.count) said ahead of iCloud, waiting to be saved")
        }
        return parts.joined(separator: "; ")
    }

    // MARK: - What the app asks besides

    /// The person chose to ask again the turn that was cut off: the next request for it is sent.
    func askAgain() {
        guard readLedger(), ledger.pending?.state == .unresolved else { return }
        ledger.pending?.askAgain = true
        try? save()
    }

    /// Starts the resident process when it can be, without waiting on it: what warms the guest as
    /// the chat comes forward, so the first turn is ready by the time the words are.
    func warm() async {
        guard !warming else { return }
        warming = true
        defer { warming = false }
        await conversation.warm()
    }

    /// Returns once the guest can take a turn: the userland fetched and the resident process up.
    func ready() async throws {
        try await conversation.ready()
    }

    /// The session and the resident process that wrote the reply under `nonce`, if this bridge
    /// asked for it in this launch.
    /// Records who made the reply a record hands out, unless its nonce already names them: the
    /// record's session, and the resident process read as its input was sent when this launch
    /// gave the guest those words ahead of their turn. A record an earlier launch left names no
    /// process; a request's own input named its process as its turn started.
    private func noteProvenance(of pending: GuestLedger.Pending) {
        provenance[pending.nonce] = provenance[pending.nonce] ?? (pending.session, flown[pending.input]?.pid)
    }

    func provenance(of nonce: String) -> (session: String?, pid: Int32?)? {
        provenance[nonce]
    }

    /// The ledger as it stands, for the suites.
    var current: GuestLedger { ledger }

    // MARK: - Inside

    /// Throws when the answer was begun under a login that has since signed out, or its task was
    /// cancelled: what it would record or send belongs to nobody now.
    private func stillCurrent(_ login: Int) throws {
        guard login == self.login else { throw CancellationError() }
        try Task.checkCancellation()
    }

    /// Reads the ledger from disk while the last read of it failed, and answers whether the
    /// ledger in memory is the one on disk. Only then may anything be sent or recorded.
    @discardableResult
    private func readLedger() -> Bool {
        guard !loaded else { return true }
        do {
            ledger = try GuestLedger.load(file)
            ledgerUnread = nil
            loaded = true
            return true
        } catch {
            ledgerUnread = String(describing: error)
            return false
        }
    }

    /// Hands the requests' one slot to the next waiting, if there is one, so nothing slips in
    /// between.
    private func release() {
        if queue.isEmpty { asking = false } else { queue.removeFirst().resume() }
    }

    /// What the guest's transcript says became of `pending`, read only once nothing the guest is
    /// doing can still write it (`settle`): `unreadable`, nothing known, while the last process
    /// ended is not confirmed gone.
    private func verdict(on pending: GuestLedger.Pending) async -> GuestTranscript.Verdict {
        guard await conversation.settle() else { return .unreadable }
        return GuestTranscript.verdict(for: pending.input, home: conversation.home, session: pending.session,
                                       since: pending.sentAt)
    }

    private func reply(_ text: String, to request: BrainRequest, usage: StreamEvent.Usage?, model: String?) -> Reply {
        recent.removeAll { $0.nonce == request.nonce }
        recent.append((request.nonce, text))
        if recent.count > 16 { recent.removeFirst(recent.count - 16) }
        return Reply(text: text, model: model ?? ClaudeModel.effective(request.model).rawValue,
                     context: usage?.context ?? 0, outputTokens: usage?.output ?? 0)
    }

    private func record(_ pending: GuestLedger.Pending?) throws {
        ledger.pending = pending
        try save()
    }

    private func save() throws {
        ledgerBehind = true
        // In the save that says it answered, so a launch that finds that reply owed has settled too.
        let left = ledger.settle()
        try ledger.save(file)
        ledgerBehind = false
        if let left { carrier?.folder.remove(left) }
    }

    /// Where the bridge's failures are told: at `notice`, which the phone keeps, so a run read
    /// afterwards says why a reply failed. A line names the place the request stopped and the
    /// kind of end the turn came to, never what was said: an error result's text and a process's
    /// last words can hold the person's words or the reply's.
    static let notice: @Sendable (String) -> Void = { line in
        TopoLog(.bridge).notice(line)
    }

    static func kind(of error: GuestBridgeError) -> String {
        switch error {
        case .notReady: "not ready"
        case .unresolved: "unresolved"
        case .failed: "failed"
        }
    }

    private func failing(_ error: GuestBridgeError, at place: String, end: GuestSession.TurnEnd? = nil) -> GuestBridgeError {
        note("bridge: \(Self.kind(of: error)) at \(place)" + (end.map { "; the turn \(Self.kind(of: $0))" } ?? ""))
        Told.current?.said = true
        return error
    }

    /// An error result's subtype as a line may carry it: Claude Code's own are lowercase words
    /// joined by underscores, and anything else is said as `other`, since the field is whatever the
    /// process wrote.
    static func subtype(_ subtype: String) -> String {
        let plain = !subtype.isEmpty && subtype.count <= 48
            && subtype.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || $0 == "_" }
        return plain ? subtype : "other"
    }

    /// The kind of end a turn came to, with nothing it carried but an error result's subtype.
    static func kind(of end: GuestSession.TurnEnd) -> String {
        switch end {
        case .answered: "answered"
        case .abandoned: "was abandoned"
        case .failed(.result(let result)): "ended with an error result (\(Self.subtype(result.subtype)))"
        case .failed(.exited): "lost its process mid-turn"
        case .failed(.silent(let bound)): "heard nothing for \(bound)"
        case .failed(.input): "could not be written"
        }
    }

    private static func describe(_ end: GuestSession.TurnEnd?) -> String {
        switch end {
        case .failed(let failure): "\(failure)"
        case .abandoned: "the turn was abandoned before the guest received it"
        case .answered, nil: "the turn ended without an answer"
        }
    }

    /// The input for the guest: the turns of the log it has not seen, oldest first, then the
    /// person's words. A session that has seen nothing is told the turns are the conversation so
    /// far; one that has seen the log is told they happened meanwhile, elsewhere. A turn answered
    /// that carries the spoken mark is given as its words then `SpokenTurn.line`; a turn told as
    /// context is given its words alone, the mark taken off (`SpokenMark.words(in:)`).
    static func render(unseen: [Turn], answering: [Turn], fresh: Bool) -> String {
        let words = answering.map { SpokenTurn.input($0.text) }
        return render(unseen: unseen, words: words.joined(separator: "\n\n"), fresh: fresh)
    }

    static func render(unseen: [Turn], words: String, fresh: Bool) -> String {
        guard !unseen.isEmpty else { return words }
        let header = fresh
            ? "[The conversation so far, from the log on their devices — the last \(unseen.count) turns, oldest first:]"
            : "[Meanwhile, on their other devices — turns of this conversation you have not seen, oldest first:]"
        let lines = unseen.map { turn in
            turn.role == .person ? "Them: " + SpokenMark.words(in: turn.text) : "You, answering on another device: " + turn.text
        }
        return ([header] + lines + ["[They now say:]", words]).joined(separator: "\n\n")
    }
}
#endif
