import Foundation
import TopoCore
import TopoTurn

public enum NativeBrainError: Error, Equatable, CustomStringConvertible {
    /// Claude Code says it is not signed in (its login failed). Nothing of the turn is counted;
    /// once it is signed in, asking again sends it again.
    case notSignedIn(String)
    /// The process could not be started or did not come up within its bound; the reason is
    /// Claude Code's own where it gave one.
    case notStarted(String)
    /// The turn never reached the conversation, or it is not known that it did; the next
    /// request asks again.
    case failed(String)
    /// The conversation took the turn up and it ended with no answer: an error result, or the
    /// process gone mid-turn. It may have run tools, so it is not asked again by itself; the
    /// person asks again.
    case unresolved(String)
    /// The mind's record could not be read, so whether an input it records was received is not
    /// known; nothing is sent until it can be.
    case ledgerUnreadable(String)
    /// The turn was given up on: Claude Code wrote nothing for the silence bound, or the turn ran
    /// past the turn bound. A turn it had taken up is unresolved and is not asked again; one it
    /// had not is asked again by the next request. The process is not used again.
    case stalled(Stall)

    public enum Stall: Sendable, Equatable {
        /// No line on stdout for this long, the turn asked.
        case silent(Duration)
        /// The turn ran this long without ending.
        case tooLong(Duration)
    }

    public var description: String {
        switch self {
        case .notSignedIn(let why): "Claude Code on this Mac is not signed in: \(why)"
        case .notStarted(let why): "Claude Code on this Mac could not be started: \(why)"
        case .failed(let why): "The reply failed: \(why)"
        case .unresolved(let why): "Topo was cut off before answering (\(why)). Ask again when you want the answer."
        case .ledgerUnreadable(let why): "The mind's record could not be read (\(why)); nothing is sent until it can be."
        case .stalled(.silent(let bound)): "Claude Code on this Mac wrote nothing for \(bound) of a turn, so the turn was given up on."
        case .stalled(.tooLong(let bound)): "A turn on this Mac ran past \(bound), so it was given up on."
        }
    }
}

/// The Mac's mind: a `Brain` that answers through one resident native Claude Code process,
/// `claude -p` reading turns as stream-json on stdin and writing its events as stream-json on
/// stdout, in a config directory and working directory of the caller's.
///
/// The process keeps its own conversation, so it is told only what it has not seen: the person's
/// words, after any turns of the log it was never given (answered on the phone while the Mac
/// slept) as a "meanwhile" block, or, for a conversation with nothing seen, the last
/// `contextLimit` turns. What it has seen is the ledger's (`MindLedger`, `mind.json` in the state
/// directory), advanced only once the reply to an input is in the log (`landed`). The session id
/// is kept there too and resumed (`--resume`) by every later process.
///
/// Before an input is written the ledger records it under a uuid the input carries; the echo of
/// that uuid (`--replay-user-messages`) marks it received, and its result answers it. Everything
/// the process writes before the echo, and any result naming another input, is no part of the
/// turn: it is what Claude Code says in turns of its own (`MindOwnTurns`), read then and at each
/// `unasked()`, and kept in the ledger until it is in the log. One turn at a time is asked.
public actor NativeBrain: Brain {
    public struct Configuration: Sendable {
        /// The process's working directory. Claude Code reads a CLAUDE.md and `.claude/` from
        /// here and from every directory above it, so it is one with none of Sam's above it, and
        /// it stays the same across launches.
        public var workingDirectory: URL
        /// Claude Code's home (`CLAUDE_CONFIG_DIR`): its settings, login, sessions. Nil leaves the
        /// variable unset, which is the user's own `~/.claude` and its login: for a manual live
        /// check only.
        public var configDirectory: URL?
        /// Where the mind's ledger is kept: the config directory unless given.
        public var stateDirectory: URL
        /// The `claude` executable.
        public var claude: URL
        /// `--permission-mode`. Not bypass by default: this process is not sandboxed and runs
        /// in a person's real account.
        public var permissionMode: String
        /// Variables added to the process's environment, over the few it takes from this one.
        public var environment: [String: String]
        /// How long a process is given to start and answer its `initialize`.
        public var startBound: Duration
        /// How long a turn may go with no line at all on stdout before it is given up on
        /// (`NativeBrainError.stalled`). Every line counts, whatever it is.
        public var silenceBound: Duration
        /// How long one turn may run, however much it writes, before it is given up on.
        public var turnBound: Duration
        /// More arguments for Claude Code, asked for as a turn is about to be handed over
        /// (`MindLaunch`): a process started with others is replaced then.
        public var extraArguments: @Sendable () -> [String] = { [] }
        /// Fetches the file a turn names from the record the phone saved beside it
        /// (`TurnAttachment.fetch`), bounded; the hub sets it over its database. Nil: a file a turn
        /// names is left where the turn says it is.
        public var attachments: (@Sendable (AttachmentLine) async throws -> TurnAttachment.Fetched)?
        /// Removes the records of files now in the mind's home (`TurnAttachment`, by the turns'
        /// nonces), once a reply over them is in the log; the hub sets it over its database. Each
        /// device's feed downloads a record's file while it stands, so it stands no longer than
        /// the turn needs it.
        /// Answers whether they went; one that did not is asked again at the next reply.
        public var attachmentsDone: (@Sendable ([String]) async -> Bool)?
        /// Sends the pictures a reply names beside it (`ReplyPictures`): read before the reply is
        /// handed back to be appended, saved once it has landed. The hub sets it over its database;
        /// nil sends none.
        public var pictures: ReplyPictures?

        /// Where the conversation another device sent waits for this mind to take it up, and every key
        /// and token this Mac holds, nil when one cannot be read. The hub sets both; without them no
        /// conversation is taken up, and none is handed over.
        public var shelf: SessionShelf?
        public var secrets: (@Sendable () async -> [String]?)?

        public static let defaultClaude = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".local/bin/claude")

        public init(workingDirectory: URL, configDirectory: URL?, stateDirectory: URL? = nil,
                    claude: URL = Configuration.defaultClaude, permissionMode: String = "auto",
                    environment: [String: String] = [:], startBound: Duration = .seconds(60),
                    silenceBound: Duration = NativeBrain.standardSilence, turnBound: Duration = NativeBrain.standardTurn) {
            precondition(configDirectory != nil || stateDirectory != nil, "the ledger needs a directory")
            self.workingDirectory = workingDirectory
            self.configDirectory = configDirectory
            self.stateDirectory = (stateDirectory ?? configDirectory)!
            self.claude = claude
            self.permissionMode = permissionMode
            self.environment = environment
            self.startBound = startBound
            self.silenceBound = silenceBound
            self.turnBound = turnBound
        }
    }

    /// How many turns of the log a conversation that has seen nothing is told; the older ones are
    /// counted seen without being told.
    public static let contextLimit = 40

    /// Three minutes. With `--include-partial-messages` Claude Code writes a line for every piece
    /// of a reply or a tool call's input as the model makes it, `system/thinking_tokens` while it
    /// thinks, `system/status` and `system/api_retry` while it waits on the API, and a
    /// `tool_progress` heartbeat every 30 s while a tool runs (2.1.325). Its longest quiet in
    /// a working turn is the wait for a request's first token. Three minutes of nothing is a
    /// process that has stopped: wedged, or its event loop stuck.
    public static let standardSilence: Duration = .seconds(180)

    /// Thirty minutes: many times a working turn, and past any single Bash call, which Claude Code
    /// ends at its timeout. A tool that never returns heartbeats all the while, so this is what
    /// bounds it.
    public static let standardTurn: Duration = .seconds(1800)

    /// The variables of this process the resident inherits; nothing else of this environment is
    /// passed, so a hub (or a test run) started by Claude Code leaks none of its variables.
    static let inherited = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SHELL", "PATH"]

    private struct Resident {
        let process: MindProcess
        let model: String
        /// The extra arguments it was started with.
        var extra: [String] = []
        /// The inputs written to this process.
        var sent: Set<String> = []
        /// A turn on it was given up on: it is torn down and never asked again.
        var stalled = false
        /// What it says in turns of its own.
        var own = MindOwnTurns()
    }

    private let configuration: Configuration
    private let file: URL
    /// Where Claude Code keeps this mind's conversations.
    private let sessions: SessionFolder?
    private let packer = SessionPacker()
    private var ledger = MindLedger()
    /// Whether the last save of the ledger failed, so that the one on disk is behind.
    private var ledgerBehind = false
    private var loaded = false
    private var unread: String?
    private var resident: Resident?
    private var lastFailure: String?
    /// Why Claude Code would not start with the launch document's arguments, when it would not.
    public private(set) var launchRefused: String?
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    /// Moves at every `forget`: an answer begun before it records nothing and returns nothing.
    private var epoch = 0
    private var wanted = ClaudeModel.default
    /// What became of the file each turn the mind may be given names, by the turn's ref
    /// (`prepare`): what the words handed to the mind say of it. A file placed is the ledger's
    /// (`MindLedger.files`); this keeps each outcome for the conversation, so a turn it has seen
    /// is not asked of iCloud again at every pass.
    private var brought: [TurnRef: (line: AttachmentLine, outcome: MindAttachments.Outcome)] = [:]
    /// The nonces whose records this brain is asking to remove (`letAttachmentsGo`).
    private var letGo: Set<String> = []
    /// Told each piece of a turn's reply as Claude Code writes it, once the turn is its own: a
    /// message begun, its words, a tool call begun, that it is thinking, a tool call's name, the
    /// file it writes, its id and one-line summary, and each result's outcome and size
    /// (`ReplyCast`), and each thought's id once it is whole. Never a call's input or output, or
    /// what it thought (those go to `keeps` alone).
    private var writes: (@Sendable (ReplyFrame) -> Void)?
    /// Told each tool call of a turn's own in full as it is made and as its result comes back,
    /// and each thought's text once it is whole, for a phone that asks for one (`ReplyCast.keep`). Nowhere else: not a mark, the log or the
    /// ledger.
    private var keeps: (@Sendable (ReplyCast.Kept) -> Void)?
    /// Told where a turn asked of this brain stands with Claude Code: its input written to stdin,
    /// and its input's echo. For the hub's pass marks; nothing of the turn.
    private var stages: (@Sendable (Stage) -> Void)?

    /// For the suites: run on the asking task once a turn's result is read, before it is recorded.
    private var resultRead: (@Sendable () -> Void)?
    func onResultRead(_ run: (@Sendable () -> Void)?) { resultRead = run }

    /// Where a turn asked of the brain stands with the process (`stages(to:)`).
    public enum Stage: Sendable, Equatable {
        /// The input is written to Claude Code's stdin.
        case written
        /// Claude Code echoed the input, which 2.1.326 does as the API's first event for the turn
        /// arrives, a few milliseconds before the reply's first message begins: well after it sent
        /// the request.
        case received
    }

    public init(_ configuration: Configuration) {
        self.configuration = configuration
        file = configuration.stateDirectory.appending(path: "mind.json")
        sessions = configuration.configDirectory.map {
            SessionFolder(root: $0, workingDirectory: configuration.workingDirectory.resolvingSymlinksInPath().path(percentEncoded: false))
        }
        do {
            ledger = try MindLedger.load(file)
            loaded = true
        } catch {
            unread = String(describing: error)
        }
    }

    // MARK: - Brain

    public func answer(_ request: BrainRequest) async throws -> Reply {
        let epoch = self.epoch
        await take()
        defer { release() }
        try current(epoch)
        guard readLedger() else { throw NativeBrainError.ledgerUnreadable(unread ?? "unknown") }
        let model = ClaudeModel.effective(request.model).rawValue

        // The input outstanding is reconciled first. One the conversation another device sent was
        // given and never answered, by a process that is gone, is an end as any other (`goingBack`).
        if ledger.previous != nil, let pending = ledger.pending, pending.state != .answered,
           resident.map({ $0.stalled || $0.process.hasExited || !$0.sent.contains(pending.input) }) ?? true {
            goBack()
        }
        if let pending = ledger.pending {
            if pending.nonce == request.nonce {
                switch pending.state {
                case .answered:
                    // Answered and not yet in the log: the same words, not asked again.
                    await configuration.pictures?.take(pending.text ?? "", nonce: request.nonce)
                    return Reply(text: pending.text ?? "", model: model, context: 0, outputTokens: 0)
                case .unresolved:
                    throw NativeBrainError.unresolved("this turn was cut off earlier")
                case .sent, .received:
                    if let resident, !resident.stalled, !resident.process.hasExited, resident.sent.contains(pending.input) {
                        // Still with the process that has it: listened to again, not sent again.
                        let reply = try await goingBack(epoch: epoch) {
                            try await listen(pending.input, begun: pending.state == .received, to: resident.process, epoch: epoch, model: model)
                        }
                        await configuration.pictures?.take(reply.text, nonce: request.nonce)
                        return reply
                    }
                    if pending.state == .received {
                        ledger.pending?.state = .unresolved
                        try? save()
                        throw NativeBrainError.unresolved("the process that had this turn is gone")
                    }
                    // Never echoed by a process that is gone: not taken up, asked again below.
                    ledger.pending = nil
                    try save()
                }
            } else {
                switch pending.state {
                case .answered:
                    // The runner writes an owed reply before it asks (`owed`); one still here is a
                    // write that did not happen, and the next attempt makes it.
                    throw NativeBrainError.failed("a reply this mind finished is still to be written to the log")
                case .received, .unresolved:
                    // The log has moved past an input the conversation took up: what it told is seen.
                    count(pending)
                    ledger.pending = nil
                    try save()
                case .sent:
                    // Not known to be taken up: what it carried is told again rather than never.
                    ledger.pending = nil
                    try save()
                }
            }
        }

        let process = try await running(model: model, epoch: epoch)
        let fresh = ledger.session == nil
        // Words this session said unasked can be in the log before the ledger hears so (`landed`).
        let own = Set((ledger.unasked ?? []).filter { $0.session == ledger.session }.map(\.nonce))
        let told = Self.told(request.context.filter { !own.contains($0.nonce) }, seen: ledger.seen, fresh: fresh)
        let input = Self.render(unseen: told.map(given), answering: request.answering.map(given), fresh: fresh)
        let named = (told + request.answering).compactMap { turn -> String? in
            guard let kept = brought[turn.ref], case .placed = kept.outcome,
                  AttachmentLine.find(in: turn.text) == kept.line else { return nil }
            return kept.line.nonce
        }
        var covers = MindCoverage(told.map(\.ref) + request.answering.map(\.ref))
        if fresh {
            covers.insert(request.context.map(\.ref))
            // The history a short read left out is history all the same: uncounted, the whole log
            // would be told to this conversation as news once it had been read.
            covers.insert(upTo: request.before)
        }
        let id = UUID().uuidString.lowercased()
        // Recorded before it is written: after a crash this is what says the input may have gone.
        ledger.pending = .init(input: id, nonce: request.nonce, parents: request.parents,
                               answering: request.answering.map(\.ref), covers: covers,
                               session: ledger.session, sentAt: Date(), state: .sent,
                               files: named.isEmpty ? nil : named)
        try save()
        do {
            try await process.write(MindStream.userTurn(input, id: id))
        } catch {
            if self.epoch == epoch, ledger.pending?.input == id { ledger.pending = nil; try? save() }
            // A write that failed has closed the input or found it closed, and may have left part
            // of a line in it: the next turn starts another process rather than write to this one.
            if resident?.process === process { resident?.stalled = true }
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // One that ends Claude Code before it reads is an end of its turn too.
            return try await goingBack(epoch: epoch) { throw NativeBrainError.failed(String(describing: error)) }
        }
        // The process has the input from here, whatever stops this turn: recorded before the
        // cancel is looked at, so a retry listens for it rather than send it again.
        if resident?.process === process { resident?.sent.insert(id) }
        stages?(.written)
        try current(epoch)
        let reply = try await goingBack(epoch: epoch) { try await listen(id, begun: false, to: process, epoch: epoch, model: model) }
        // The pictures the reply names are read before it is handed back to be appended.
        await configuration.pictures?.take(reply.text, nonce: request.nonce)
        return reply
    }

    public func landed(_ reply: Turn, nonce: String) async {
        defer { letAttachmentsGo() }
        await configuration.pictures?.landed(reply, nonce: nonce)
        if readLedger(), let index = ledger.unasked?.firstIndex(where: { $0.nonce == nonce }) {
            // The session that said them has them; one begun since is told them.
            if ledger.unasked?[index].session == ledger.session { ledger.seen.insert([reply.ref]) }
            ledger.unasked?.remove(at: index)
            try? save()
            return
        }
        guard readLedger(), let pending = ledger.pending, pending.nonce == nonce else { return }
        // Another device's reply under the nonce, for an input never known taken up, counts nothing.
        if pending.state != .sent { count(pending) }
        if pending.state == .answered, pending.text == reply.text { ledger.seen.insert([reply.ref]) }
        ledger.pending = nil
        try? save()
    }

    public func unresolved() async -> Set<TurnRef> {
        guard readLedger(), let pending = ledger.pending, pending.state == .unresolved else { return [] }
        return Set(pending.answering)
    }

    public func owed() async -> OwedReply? {
        guard readLedger(), let pending = ledger.pending, pending.state == .answered, let text = pending.text else { return nil }
        return OwedReply(parents: pending.parents, nonce: pending.nonce, text: text)
    }

    /// Asked by a pass that has read the log whole and found nobody waiting (`TurnRunner.sayUnasked`),
    /// which is what has the process's lines between turns read. With a turn under way they are that turn's to read. A save of its words
    /// that failed is tried again here.
    public func unasked() async -> UnaskedWords? {
        guard readLedger() else { return nil }
        let epoch = self.epoch
        if !busy {
            await take()
            await hearBetweenTurns()
            release()
        }
        guard self.epoch == epoch, let said = ledger.unasked?.first else { return nil }
        if ledgerBehind { try? save() }
        await configuration.pictures?.take(said.text, nonce: said.nonce)
        guard self.epoch == epoch else { return nil }
        return UnaskedWords(nonce: said.nonce, text: said.text)
    }

    /// Where the pieces of each reply go as they are written (`writes`); nil for nowhere.
    public func writes(to hand: (@Sendable (ReplyFrame) -> Void)?) {
        writes = hand
    }

    /// Where each tool call in full goes (`keeps`); nil for nowhere.
    public func keeps(to hand: (@Sendable (ReplyCast.Kept) -> Void)?) {
        keeps = hand
    }

    /// Where each turn's stages go (`Stage`); nil for nowhere.
    public func stages(to hand: (@Sendable (Stage) -> Void)?) {
        stages = hand
    }

    /// Recorded for `start()`; every request carries its own model, and a process asked with a
    /// model other than its own is replaced before the turn is written, unless an agent is at
    /// work in it (`running`).
    public func use(model: ClaudeModel) async {
        wanted = model
    }

    /// The turns of `context` an input tells the mind: every one its conversation has not seen,
    /// or for a fresh conversation the last `contextLimit` of those.
    static func told(_ context: [Turn], seen: MindCoverage, fresh: Bool) -> [Turn] {
        let unseen = context.filter { !seen.contains($0.ref) }
        return fresh ? Array(unseen.suffix(contextLimit)) : unseen
    }

    /// The first turn of each device this conversation has not been told, for a read of the log's
    /// end to reach back to (`TurnTail`). None for a fresh conversation, which is told the last
    /// `contextLimit` turns, or a ledger that cannot be read, which answers nothing.
    public func firstUntold(upTo newest: [DeviceID: Int64]) async -> [DeviceID: Int64] {
        guard readLedger(), ledger.session != nil else { return [:] }
        return newest.reduce(into: [:]) { $0[$1.key] = ledger.seen.firstMissing(of: $1.key, upTo: $1.value) }
    }

    /// Brings the file each turn the mind may be about to be given names into the mind's home
    /// (`MindAttachments`), before the runner judges the lease for the ask: the turns being
    /// answered, and every context turn `answer` could tell, as this conversation stands or as a
    /// fresh one should Claude Code no longer have it (`told`). A copy placed earlier and still
    /// standing as it was is the file, with nothing fetched; one whose record was let go and that
    /// is gone or changed is said gone. A turn the conversation has seen keeps what it was found
    /// to be this run; one it has not is asked of iCloud again until its file is placed.
    ///
    /// Before that the conversation another device sent is taken up, when it is the better one to
    /// go on with (`takeUp`).
    public func prepare(_ answering: [Turn], context: [Turn]) async {
        await takeUp(context)
        guard let fetch = configuration.attachments, readLedger() else { return }
        let epoch = self.epoch
        // `answer` first counts an input the conversation took up and never answered, which can
        // move the session and what is seen: what it tells is judged on the ledger as it will
        // be then, as well as now.
        var counted = ledger
        if let pending = counted.pending, pending.state == .received || pending.state == .unresolved {
            counted.count(pending)
        }
        var seenRefs = Set<TurnRef>()
        let candidates = (Self.told(context, seen: ledger.seen, fresh: ledger.session == nil)
                          + Self.told(context, seen: counted.seen, fresh: counted.session == nil)
                          + Self.told(context, seen: MindCoverage(), fresh: true) + answering)
            .filter { $0.role == .person && seenRefs.insert($0.ref).inserted }
        for turn in candidates {
            guard let line = AttachmentLine.find(in: turn.text) else { continue }
            if let file = ledger.files?[line.nonce], file.name == line.name {
                if let path = MindAttachments.kept(line, as: file.copy, under: configuration.workingDirectory) {
                    brought[turn.ref] = (line, .placed(path, file.copy))
                    continue
                }
                if file.released {
                    if brought[turn.ref]?.outcome != .gone { Perf.mark("hub.attachment.gone") }
                    brought[turn.ref] = (line, .gone)
                    continue
                }
            } else if ledger.seen.contains(turn.ref), let kept = brought[turn.ref], kept.line == line {
                continue
            }
            let outcome = await MindAttachments.bring(line, under: configuration.workingDirectory, fetch: fetch)
            // A forget while the file came: what it brought is not this conversation's. A pass
            // stopped meanwhile asks nothing more.
            guard self.epoch == epoch, !Task.isCancelled else { return }
            switch outcome {
            case .placed(_, let copy):
                Perf.mark("hub.attachment.placed")
                // Placed again (the mind moved its copy away): what was owed for it is still owed.
                // A removal answered while the file came stays answered.
                let was = ledger.files?[line.nonce]
                ledger.files = (ledger.files ?? [:]).merging([line.nonce: .init(ref: turn.ref, name: line.name, copy: copy,
                                                                                released: was?.released ?? false, told: was?.told)]) { $1 }
                try? save()
            case .notSent: Perf.mark("hub.attachment.notSent")
            case .unreachable: Perf.mark("hub.attachment.unreachable")
            case .unwritable: Perf.mark("hub.attachment.unwritable")
            case .gone: break
            }
            brought[turn.ref] = (line, outcome)
        }
    }

    /// The records of the files placed in the mind's home whose paths an input named that a
    /// conversation took up under a session the ledger knew (`MindLedger.File.told`), removed: a turn told again
    /// finds its copy in the home (`prepare`). A turn only counted seen, as a fresh conversation
    /// counts the history it was not told, keeps its record. What is owed is the ledger's, so a
    /// removal that failed, or that a relaunch cut short, is asked again at the next reply. Each
    /// is asked in a task of its own: nothing of the pass waits on the delete.
    private func letAttachmentsGo() {
        guard let done = configuration.attachmentsDone, let files = ledger.files else { return }
        let nonces = files.filter { !$0.value.released && $0.value.told == true && !letGo.contains($0.key) }
            .map(\.key).sorted()
        guard !nonces.isEmpty else { return }
        letGo.formUnion(nonces)
        let epoch = self.epoch
        // A delete of its own for each record, so one the store will not let go, or does not
        // answer for, holds no other back.
        for nonce in nonces {
            Task {
                guard self.epoch == epoch else { return }
                let gone = await done([nonce])
                self.settle([nonce], gone: gone, epoch: epoch)
            }
        }
    }

    /// The answer to a removal: records that went are released in the ledger; ones that did not
    /// are asked again at the next reply, under the same conversation.
    private func settle(_ nonces: [String], gone: Bool, epoch: Int) {
        guard self.epoch == epoch else { return }
        letGo.subtract(nonces)
        guard gone else { return }
        for nonce in nonces { ledger.files?[nonce]?.released = true }
        try? save()
    }

    /// `turn` as the mind is given it: the words of a turn whose file `prepare` brought made to say
    /// what became of it here, the path in this Mac's home or why it is not here.
    private func given(_ turn: Turn) -> Turn {
        guard let kept = brought[turn.ref], let line = AttachmentLine.find(in: turn.text), line == kept.line else { return turn }
        return Turn(ref: turn.ref, parents: turn.parents, role: turn.role,
                    text: MindAttachments.words(turn.text, line: line, outcome: kept.outcome), at: turn.at, nonce: turn.nonce)
    }

    public func forget() async {
        epoch += 1
        configuration.shelf?.clear()
        await packer.forget()
        brought = [:]
        letGo = []
        let gone = resident
        resident = nil
        let placed = readLedger() ? [ledger.placed, ledger.previous?.placed].compactMap { $0 } : []
        ledger = MindLedger()
        ledgerBehind = false
        loaded = true
        unread = nil
        lastFailure = nil
        try? FileManager.default.removeItem(at: file)
        if let gone { _ = await gone.process.terminate() }
        // Once nothing writes them: no record names them any more.
        for session in placed { sessions?.remove(session) }
    }

    public func describe() async -> String { describe(reasons: true) }

    /// The line `describe()` gives, or without `reasons` the same with no reason a start or a read
    /// of the ledger failed for: those are Claude Code's stderr and the file system's words.
    public func describe(reasons: Bool) -> String {
        var parts: [String] = []
        if let resident, resident.stalled {
            parts.append("Claude Code on this Mac, pid \(resident.process.pid), stalled on a turn")
        } else if let resident, !resident.process.hasExited {
            parts.append("Claude Code on this Mac, pid \(resident.process.pid), model \(resident.model)")
        } else {
            let failure = reasons ? lastFailure.map { " (last start: \($0))" } : lastFailure.map { _ in " (the last start failed)" }
            parts.append("Claude Code on this Mac, not running" + (failure ?? ""))
        }
        if let unread {
            parts.append("the ledger could not be read" + (reasons ? " (\(unread))" : "") + "; nothing is sent until it can be")
            return parts.joined(separator: "; ")
        }
        parts.append("told \(ledger.seen.count) turns" + (ledger.session.map { " of session \($0)" } ?? ", no session yet"))
        switch ledger.pending?.state {
        case .sent?, .received?: parts.append("a turn with the process")
        case .answered?: parts.append("a reply still to be written to the log")
        case .unresolved?: parts.append("a turn cut off, waiting for the person to ask again")
        case nil: break
        }
        return parts.joined(separator: "; ")
    }

    // MARK: - Beyond Brain

    /// Starts the process now, if it is not running, with the model last given to `use(model:)`,
    /// so the first turn does not wait for it.
    public func start() async throws {
        let epoch = self.epoch
        await take()
        defer { release() }
        try current(epoch)
        guard readLedger() else { throw NativeBrainError.ledgerUnreadable(unread ?? "unknown") }
        _ = try await running(model: ClaudeModel.effective(wanted).rawValue, epoch: epoch)
    }

    /// Ends the process and everything it started, and returns once it is reaped: true when
    /// nothing of it is left. A turn in flight ends as cut off. The conversation is kept, and the
    /// next request resumes it.
    @discardableResult
    public func shutdown() async -> Bool {
        if !busy {
            await take()
            await hearBetweenTurns()
            release()
        }
        guard let gone = resident else { return true }
        resident = nil
        let confirmed = await gone.process.terminate().confirmed
        if confirmed { forgetResident(gone.process.pid) }
        return confirmed
    }

    /// Ends the process if a turn is in flight in it, as the Mac goes to sleep: left running, it
    /// would carry the turn on at the wake, tools and all, after the phone has answered it. A turn
    /// Claude Code had taken up is `unresolved`, as one cut off by the process's exit is, so it is
    /// not asked again by itself; one not yet echoed is left as sent. True when a process was ended.
    @discardableResult
    public func cutTurnInFlight() async -> Bool {
        guard let state = ledger.pending?.state, state == .sent || state == .received, resident != nil else { return false }
        if state == .received {
            ledger.pending?.state = .unresolved
            try? save()
        }
        await shutdown()
        return true
    }

    /// Whether an agent is at work in the resident, or what it says of one is still to come, by the
    /// lines read so far.
    var isWorking: Bool {
        resident.map { !$0.stalled && !$0.process.hasExited && $0.own.isWorking(at: .now) } ?? false
    }

    /// Whether ending the process now would end a turn or an agent, or lose a report: `isWorking`
    /// once the lines waiting have been read, since a report can begin, or an agent end, with no
    /// pass to read of it.
    func isAtWork() async -> Bool {
        guard !busy else { return true }
        await take()
        await hearBetweenTurns()
        release()
        return isWorking
    }

    /// This mind's conversation for another device to go on with (`SessionMove`), with no key or token
    /// this Mac holds in it. Nil while a turn is with Claude Code or its reply is still to be written,
    /// when there is no conversation, and when the keys to leave out cannot be read.
    public func handOver() async -> SessionMove? {
        guard let secrets = configuration.secrets, let sessions, !busy, readLedger(), ledger.pending == nil,
              let session = ledger.session else { return nil }
        let epoch = self.epoch
        await take()
        defer { release() }
        // What it said unasked is in the ledger before the conversation that has it is read.
        await hearBetweenTurns()
        let seen = ledger.seen.runs
        guard self.epoch == epoch, let transcript = sessions.transcript(of: session) else { return nil }
        let results = sessions.results(of: session)
        // The transcript first, so a value answered meanwhile is not in it and unknown.
        guard let held = await secrets() else {
            Perf.mark("hub.session.handOver refused keysUnread")
            return nil
        }
        let move = await packer.pack(session: session, at: sessions.at(session), seen: seen, transcript: transcript, results: results, secrets: held)
        return self.epoch == epoch ? move : nil
    }

    /// Goes on with the conversation another device sent, in place of this Mac's own, when it has
    /// been told more of `context`, the log as it stands: this Mac's then has less to be told. Not
    /// while an input is outstanding, which is this conversation's. One that is no better is let go.
    /// It is placed under an id of its own, so the ledger's save is the one change; what was here
    /// stands in `MindLedger.previous` until the new one has answered.
    private func takeUp(_ context: [Turn]) async {
        guard let shelf = configuration.shelf, let sessions, shelf.head() != nil, readLedger(), ledger.pending == nil else { return }
        let epoch = self.epoch
        await take()
        defer { release() }
        await hearBetweenTurns()
        guard self.epoch == epoch, !Task.isCancelled, ledger.pending == nil, let head = shelf.head() else { return }
        // An agent at work would end with the process: this Mac's own is gone on with, as for a
        // change of model (`running`).
        guard !isWorking else {
            Perf.mark("hub.session.takeUp own agentAtWork")
            return shelf.clear()
        }
        let refs = context.map(\.ref)
        let own = ledger.session == nil ? refs.count + 1 : refs.reduce(0) { $0 + (ledger.seen.contains($1) ? 0 : 1) }
        guard head.unseen(refs) < own, let move = shelf.load(), move.head == head else {
            Perf.mark("hub.session.takeUp own")
            return shelf.clear()
        }
        // The process on this Mac's own conversation writes no more of it.
        guard await shutdown(), self.epoch == epoch else { return }
        let before = ledger
        do {
            let session = try sessions.place(move)
            // One sent that never answered is not what to go back to.
            ledger.previous = before.previous ?? .init(session: before.session, seen: before.seen, placed: before.placed)
            ledger.session = session
            ledger.placed = session
            ledger.seen = MindCoverage(runs: head.seen)
            do { try save() } catch {
                sessions.remove(session)
                throw error
            }
            if before.previous != nil, let unanswered = before.placed { sessions.remove(unanswered) }
            Perf.mark("hub.session.takeUp moved bytes=\(move.transcript.count)")
        } catch {
            ledger = before
            Perf.mark("hub.session.takeUp failed")
        }
        shelf.clear()
    }

    /// A turn of the conversation another device sent that has never answered here: any end but an
    /// answer may be the conversation's own doing (one that cannot be read, or that ends Claude Code
    /// or silences it), so it is left for this Mac's own. A cancel, a forgetting and a login that
    /// failed say nothing of it.
    private func goingBack(epoch: Int, _ turn: () async throws -> Reply) async throws -> Reply {
        do { return try await turn() } catch {
            var counts = ledger.previous != nil && !(error is CancellationError) && !Task.isCancelled
            if case NativeBrainError.notSignedIn = error { counts = false }
            guard counts else { throw error }
            await shutdown()
            try current(epoch)
            goBack()
            throw error
        }
    }

    /// Back to this Mac's own conversation, whose file nothing has touched: what an input told the
    /// one sent is counted told to nobody, and that one goes once the ledger no longer names it.
    private func goBack() {
        guard let previous = ledger.previous else { return }
        let left = ledger.placed
        ledger.session = previous.session
        ledger.placed = previous.placed
        ledger.seen = previous.seen
        ledger.previous = nil
        ledger.pending?.session = nil
        ledger.pending?.covers = MindCoverage()
        if (try? save()) != nil, let left { sessions?.remove(left) }
        Perf.mark("hub.session.wentBack")
    }

    /// The resident process's pid, for the hub's diagnostics and the suites.
    public var pid: Int32? { resident.flatMap { $0.process.hasExited ? nil : $0.process.pid } }

    /// The resident's watcher's pid, for the suites.
    var watcherPID: Int32? { resident?.process.watcherPID }

    // MARK: - Inside

    /// Claude Code's arguments: stream-json both ways (`--verbose` is what stream-json output
    /// requires), each input echoed as its turn begins (`--replay-user-messages`), the
    /// permission mode, nothing that would prompt left to wait on a host (`--permission-prompts
    /// none` denies it), the reply's pieces as they are made (`--include-partial-messages`, so a
    /// working turn is never quiet for long: `standardSilence`), each thinking block with the
    /// summary of what the model thought (`--thinking-display summarized`: current models leave it
    /// empty unless asked, and the phone's work row draws it), the model, and the session to
    /// resume when there is one.
    static func arguments(model: String, resume: String?, permissionMode: String) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--replay-user-messages", "--permission-mode", permissionMode, "--permission-prompts", "none",
                         "--include-partial-messages", "--thinking-display", "summarized", "--model", model]
        if let resume { arguments += ["--resume", resume] }
        return arguments
    }

    /// The process's whole environment: the few variables of this one in `inherited`, the
    /// configuration's own, and `CLAUDE_CONFIG_DIR` last.
    public static func environment(for configuration: Configuration,
                            parent: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = parent.filter { inherited.contains($0.key) }
        environment["HOME"] = environment["HOME"] ?? NSHomeDirectory()
        environment["PATH"] = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment.merge(configuration.environment) { _, new in new }
        environment["CLAUDE_CONFIG_DIR"] = configuration.configDirectory?.path
        return environment
    }

    /// The input: the turns the conversation has not seen, oldest first, then the person's words.
    /// The phone's form (`GuestBridge.render`), so a conversation moved between the two reads alike:
    /// a turn answered that carries the spoken mark is given as its words then `SpokenTurn.line`,
    /// and a turn told as context its words alone.
    static func render(unseen: [Turn], answering: [Turn], fresh: Bool) -> String {
        let words = answering.map { SpokenTurn.input($0.text) }.joined(separator: "\n\n")
        guard !unseen.isEmpty else { return words }
        let header = fresh
            ? "[The conversation so far, from the log on their devices — the last \(unseen.count) turns, oldest first:]"
            : "[Meanwhile, on their other devices — turns of this conversation you have not seen, oldest first:]"
        let lines = unseen.map { turn in
            turn.role == .person ? "Them: " + SpokenMark.words(in: turn.text) : "You, answering on another device: " + turn.text
        }
        return ([header] + lines + ["[They now say:]", words]).joined(separator: "\n\n")
    }

    /// What an input the conversation took up told it, counted seen. A conversation other than the
    /// ledger's has seen only that.
    private func count(_ pending: MindLedger.Pending) {
        ledger.count(pending)
    }

    /// Reads what the resident has written since its last turn, waiting for nothing. The caller has
    /// the turn's place (`take`). An input it still holds is listened for by that input's retry, so
    /// its lines are left.
    private func hearBetweenTurns() async {
        guard let process = resident?.process, resident?.stalled == false else { return }
        if let pending = ledger.pending, pending.state == .sent || pending.state == .received,
           resident?.sent.contains(pending.input) == true { return }
        while case .line(let line) = await process.stdout.next(within: .zero) {
            // Forgotten or ended meanwhile: they are not this conversation's.
            guard resident?.process === process else { return }
            for event in MindStream.events(in: line) { hearOwn(event, answering: false) }
        }
    }

    private func hearOwn(_ event: MindEvent, answering: Bool) {
        // Claude Code echoes an agent's message to it as it does an input (2.1.332 and 2.1.358, with
        // `--permission-mode auto`), in the turn that says what came of it: no input of this mind's,
        // which would end those words as the person's turn beginning.
        if case .received(let id) = event, resident?.sent.contains(id) != true { return }
        resident?.own.hear(event, answering: answering, at: .now)
        guard loaded, let said = resident?.own.take(), !said.isEmpty else { return }
        ledger.unasked = (ledger.unasked ?? []) + said
        try? save()
    }

    /// The resident process asking `model`, started (resuming the ledger's session) when there is
    /// none, it has exited, or it asks another model. One with an agent at work is kept for this
    /// turn whatever it asks, since the agent would end with it.
    private func running(model: String, epoch: Int) async throws -> MindProcess {
        // What the document asks for now, read once: the process started below stands for these,
        // whether it runs with them or without them after they failed, and a document changed
        // while it started is the next turn's to find.
        let asked = configuration.extraArguments()
        var extra = asked
        await hearBetweenTurns()
        try current(epoch)
        if let resident, isWorking { return resident.process }
        if let resident, !resident.stalled, !resident.process.hasExited, resident.model == model,
           resident.extra == extra { return resident.process }
        // What a start costs, a model's change among them: the old process ended, and a new one
        // resuming the session until it answers `initialize`.
        let began = ContinuousClock.now
        let replacing = resident.map { $0.model != model ? "model" : $0.extra != extra ? "launch" : "exited" } ?? "none"
        defer {
            if resident?.model == model {
                Perf.mark("hub.mind.started \(model) replaced=\(replacing) ms=\(Int((ContinuousClock.now - began) / .milliseconds(1)))")
            }
        }
        if let gone = resident {
            resident = nil
            if await gone.process.terminate().confirmed { forgetResident(gone.process.pid) }
            try current(epoch)
        }
        await reapLeftover()
        try current(epoch)
        for _ in 0..<4 {
            let session = ledger.session
            let process: MindProcess
            do {
                process = try MindProcess(executable: configuration.claude.path,
                                          arguments: Self.arguments(model: model, resume: session,
                                                                    permissionMode: configuration.permissionMode) + extra,
                                          environment: Self.environment(for: configuration),
                                          directory: configuration.workingDirectory.path, lifeline: true)
            } catch {
                lastFailure = String(describing: error)
                throw NativeBrainError.notStarted(String(describing: error))
            }
            recordResident(process.pid)
            let outcome = await Self.ready(process, within: configuration.startBound)
            // A turn cancelled while the process starts ends the start's write or its wait before
            // the bound: that is the cancel, said as one, and not a process that ended or gave no
            // answer (which would also take the launch's arguments for refused).
            if Task.isCancelled, outcome != .ready {
                _ = await process.terminate()
                throw CancellationError()
            }
            guard self.epoch == epoch else {
                _ = await process.terminate()
                throw CancellationError()
            }
            switch outcome {
            case .ready:
                // Started without them after they failed: they stand as tried, so the process is
                // kept until the document changes.
                resident = Resident(process: process, model: model, extra: asked)
                lastFailure = nil
                if !extra.isEmpty { launchRefused = nil }
                return process
            case .noConversation where ledger.previous != nil, .ended where ledger.previous != nil, .timedOut where ledger.previous != nil:
                // Claude Code does not go on with the conversation another device sent.
                _ = await process.terminate()
                try current(epoch)
                goBack()
                continue
            case .noConversation where session != nil:
                // The session is not in this config directory any more: a fresh one has seen nothing.
                _ = await process.terminate()
                ledger.session = nil
                ledger.seen = MindCoverage()
                try save()
                continue
            case .noConversation, .ended, .timedOut:
                _ = await process.terminate()
                if !extra.isEmpty {
                    // The document's arguments may be what stopped it: the mind is started without
                    // them, so it is there to be told and to put the document right.
                    Perf.mark("hub.mind.launch.refused arguments=\(extra.count / 2)")
                    launchRefused = String(process.stderrTail.suffix(300)).trimmingCharacters(in: .whitespacesAndNewlines)
                    extra = []
                    continue
                }
                let why: String
                switch outcome {
                case .timedOut: why = "no answer to initialize within \(configuration.startBound)"
                default: why = "it exited: " + String(process.stderrTail.suffix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                lastFailure = why
                throw NativeBrainError.notStarted(why)
            }
        }
        throw NativeBrainError.notStarted("the session could not be resumed or begun")
    }

    private enum Readiness: Sendable, Equatable { case ready, noConversation, ended, timedOut }

    /// Writes `initialize` and waits for its answer, which Claude Code gives once it reads stdin.
    private static func ready(_ process: MindProcess, within bound: Duration) async -> Readiness {
        let id = "init-" + UUID().uuidString.lowercased()
        do { try await process.write(MindStream.initialize(id: id)) } catch { return .ended }
        return await withTaskGroup(of: Readiness?.self) { group in
            group.addTask {
                while true {
                    switch await process.stdout.next() {
                    case .cancelled, .timedOut: return nil
                    case .end: return .ended
                    case .line(let line):
                        for event in MindStream.events(in: line) {
                            switch event {
                            case .controlResponse(id): return .ready
                            case .result(let result) where result.errors.contains(where: { $0.contains("No conversation found") }):
                                return .noConversation
                            default: continue
                            }
                        }
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: bound)
                return Task.isCancelled ? nil : .timedOut
            }
            var outcome: Readiness = .timedOut
            for await answer in group {
                if let answer { outcome = answer; break }
            }
            group.cancelAll()
            return outcome
        }
    }

    /// Reads the process's events for the input `id` to its result. Nothing before the input's
    /// echo is the turn's (a turn Claude Code ran of its own, a cancelled turn's end), and a result
    /// that names another input is not its end.
    ///
    /// Bounded twice, from when this listen began: no line at all for `silenceBound`, or no
    /// result within `turnBound`, and the turn is given up on (`stall`). Every line resets the
    /// silence, whatever it is, the turn's own or not, since any line is the process at work.
    private func listen(_ id: String, begun: Bool, to process: MindProcess, epoch: Int, model: String) async throws -> Reply {
        var begun = begun
        var words = MindWords()
        var answeredWith: String?
        var usage: (context: Int, output: Int)?
        var signedOut = false
        var thoughts = 0
        let deadline = ContinuousClock.now + configuration.turnBound
        while true {
            let left = deadline - ContinuousClock.now
            guard left > .zero else { throw stall(id, .tooLong(configuration.turnBound), begun: begun, process: process, epoch: epoch) }
            switch await process.stdout.next(within: min(configuration.silenceBound, left)) {
            case .timedOut:
                let stall: NativeBrainError.Stall = ContinuousClock.now >= deadline
                    ? .tooLong(configuration.turnBound) : .silent(configuration.silenceBound)
                throw self.stall(id, stall, begun: begun, process: process, epoch: epoch)
            case .cancelled:
                // The record stays as it is; a retry under the same nonce listens again.
                throw CancellationError()
            case .end:
                _ = await process.exited()
                if resident?.process === process { resident = nil }
                try current(epoch)
                guard ledger.pending?.input == id else { throw NativeBrainError.failed("the record moved while the turn ran") }
                if begun {
                    ledger.pending?.state = .unresolved
                    try? save()
                    throw NativeBrainError.unresolved("the process exited mid-turn")
                }
                ledger.pending = nil
                try? save()
                throw NativeBrainError.failed("Claude Code exited before it took the turn up")
            case .line(let line):
                for event in MindStream.events(in: line) {
                    if resident?.process === process { hearOwn(event, answering: begun) }
                    guard begun else {
                        if case .received(id) = event {
                            begun = true
                            stages?(.received)
                            if self.epoch == epoch, ledger.pending?.input == id {
                                ledger.pending?.state = .received
                                try? save()
                            }
                        }
                        continue
                    }
                    switch event {
                    case .started(_, let started):
                        answeredWith = started
                    case .text(let text, let message):
                        words.append(text, of: message)
                    case .writingBegan:
                        writes?(.message)
                    case .writing(let more):
                        writes?(.text(more))
                    case .toolCallBegan:
                        writes?(.tool)
                    case .thinking:
                        writes?(.thinking())
                    case .thought(let text):
                        // No block carries an id, so a thought's is the input's and its place among
                        // the turn's thoughts: unique across replies, as a call's `toolu_…` is.
                        thoughts += 1
                        let thought = "thought-\(id)-\(thoughts)"
                        keeps?(.thought(id: thought, text: text))
                        writes?(.thinking(id: thought))
                    case .toolUse(let name, let path, let id, let summary, let input):
                        if let id { keeps?(.call(id: id, input: input)) }
                        writes?(.using(name: name, path: path, id: id, summary: id == nil || summary.isEmpty ? nil : summary))
                    case .toolResult(let id, let isError, let text, let size):
                        if let id { keeps?(.result(id: id, ok: !isError, text: text)) }
                        writes?(.used(id: id, ok: id == nil ? nil : !isError, size: id == nil ? nil : size))
                    case .signedOut:
                        signedOut = true
                    case .usage(let context, let output):
                        usage = (context, output)
                    case .result(let result):
                        if let input = result.input, input != id { continue }
                        if signedOut, resident?.process === process {
                            // A login made since is read by a process started after it.
                            resident = nil
                            _ = await process.terminate()
                        }
                        return try finish(id, result, words: words, signedOut: signedOut, epoch: epoch,
                                          model: answeredWith ?? model, usage: usage)
                    default:
                        continue
                    }
                }
            }
        }
    }

    /// The turn given up on: the process is marked never to be asked again (`shutdown` or the next
    /// start tears it down), and the record says what the next request does. A turn the
    /// conversation took up may have run tools, so it is unresolved, as a process gone mid-turn
    /// leaves it; one never echoed is cleared, and the next request asks it again.
    private func stall(_ id: String, _ stall: NativeBrainError.Stall, begun: Bool, process: MindProcess,
                       epoch: Int) -> any Error {
        if resident?.process === process { resident?.stalled = true }
        guard self.epoch == epoch else { return CancellationError() }
        if ledger.pending?.input == id {
            if begun { ledger.pending?.state = .unresolved } else { ledger.pending = nil }
            try? save()
        }
        return NativeBrainError.stalled(stall)
    }

    // MARK: - A resident left behind

    /// Where the resident's pid and start time are kept while it runs: a hub that ended without
    /// tearing it down (killed, crashed) finds it at its next start, and reaps it first.
    private var residentFile: URL { configuration.stateDirectory.appending(path: "resident.json") }

    private struct ResidentRecord: Codable {
        var pid: Int32
        var started: String
    }

    private func recordResident(_ pid: pid_t) {
        guard let started = MindProcess.startTime(of: pid),
              let data = try? JSONEncoder().encode(ResidentRecord(pid: pid, started: started)) else { return }
        try? data.write(to: residentFile, options: .atomic)
    }

    private func forgetResident(_ pid: pid_t) {
        guard let data = try? Data(contentsOf: residentFile),
              let record = try? JSONDecoder().decode(ResidentRecord.self, from: data), record.pid == pid else { return }
        try? FileManager.default.removeItem(at: residentFile)
    }

    /// Kills the process the record names, its group and its descendants, when it is the one the
    /// record was written for (the same pid, started at the same moment) and not this brain's.
    private func reapLeftover() async {
        guard let data = try? Data(contentsOf: residentFile),
              let record = try? JSONDecoder().decode(ResidentRecord.self, from: data) else { return }
        if resident?.process.pid == record.pid { return }
        if MindProcess.startTime(of: record.pid) == record.started {
            await MindProcess.reap(left: record.pid)
        }
        try? FileManager.default.removeItem(at: residentFile)
    }

    /// The turn's result, recorded, then the cancel looked at: the result is read once, so a turn
    /// stopped as it came is told from the record, and no retry listens for a result already read.
    private func finish(_ id: String, _ result: MindEvent.Result, words: MindWords, signedOut: Bool, epoch: Int,
                        model: String, usage: (context: Int, output: Int)?) throws -> Reply {
        resultRead?()
        guard epoch == self.epoch else { throw CancellationError() }
        guard ledger.pending?.input == id else { throw NativeBrainError.failed("the record moved while the turn ran") }
        if signedOut {
            // Not counted: once signed in, the turn and what it carried are told again.
            ledger.pending = nil
            try? save()
            try Task.checkCancellation()
            throw NativeBrainError.notSignedIn(result.text ?? "Claude Code's login failed")
        }
        if result.isError {
            ledger.pending?.state = .unresolved
            ledger.pending?.session = result.session ?? ledger.pending?.session
            try? save()
            try Task.checkCancellation()
            throw NativeBrainError.unresolved("Claude Code ended the turn with an error (\(result.subtype))")
        }
        let text = words.text.isEmpty ? result.text ?? "" : words.text
        ledger.pending?.state = .answered
        ledger.pending?.text = text
        ledger.pending?.session = result.session ?? ledger.pending?.session
        try save()
        try Task.checkCancellation()
        return Reply(text: text, model: model, context: usage?.context ?? 0, outputTokens: usage?.output ?? 0)
    }

    private func current(_ epoch: Int) throws {
        guard epoch == self.epoch else { throw CancellationError() }
        try Task.checkCancellation()
    }

    @discardableResult
    private func readLedger() -> Bool {
        guard !loaded else { return true }
        do {
            ledger = try MindLedger.load(file)
            unread = nil
            loaded = true
            return true
        } catch {
            unread = String(describing: error)
            return false
        }
    }

    private func save() throws {
        ledgerBehind = true
        // In the save that says it answered, so a hub started again owing that reply has settled too.
        let left = ledger.settle()
        try ledger.save(file)
        ledgerBehind = false
        if let left { sessions?.remove(left) }
    }

    private func take() async {
        if busy { await withCheckedContinuation { queue.append($0) } } else { busy = true }
    }

    private func release() {
        if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
    }
}
