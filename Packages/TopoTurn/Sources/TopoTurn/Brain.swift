import Foundation
import TopoCore

/// What a brain is asked: the person's turns to answer, and the log they were said in.
public struct BrainRequest: Sendable, Equatable {
    /// The log as it was read for this answer, in order, without the turns being answered.
    public var context: [Turn]
    /// The person's turns the reply answers: the one just said, or the heads of the log waiting
    /// for a reply.
    public var answering: [Turn]
    /// The parents the reply is written with.
    public var parents: [TurnRef]
    /// The reply's nonce (`TurnRunner.replyNonce(for:)`), the same on every device.
    public var nonce: String
    public var model: ClaudeModel
    /// How long before the ask the lease last answered this pass that it is this device's, in
    /// seconds (`TurnRunner.answerPending`): never more than `TurnRunner.askWithin` of the lease's
    /// timing. Nil for a request no pass made, or one asked after the person's turn was saved
    /// under the lease in the same batch (`run`).
    public var leaseAge: TimeInterval?
    /// When `context` is the log's end alone, how many of each device's turns lie before it
    /// (`Transcript.before`): history the request leaves out. Empty when it leaves out none.
    public var before: [DeviceID: Int64]

    public init(context: [Turn], answering: [Turn], parents: [TurnRef], nonce: String, model: ClaudeModel,
                leaseAge: TimeInterval? = nil, before: [DeviceID: Int64] = [:]) {
        self.context = context
        self.answering = answering
        self.parents = parents
        self.nonce = nonce
        self.model = model
        self.leaseAge = leaseAge
        self.before = before
    }
}

/// A reply a brain finished that the log does not hold yet: found after a crash, after the log had
/// moved on from the request it answered. It is written, under its own nonce and parents, before
/// anything else is asked.
public struct OwedReply: Sendable, Equatable {
    public var parents: [TurnRef]
    public var nonce: String
    public var text: String

    public init(parents: [TurnRef], nonce: String, text: String) {
        self.parents = parents
        self.nonce = nonce
        self.text = text
    }
}

/// What a mind said with nobody waiting for it, when work it had left in the background reported back.
public struct UnaskedWords: Sendable, Equatable {
    public var nonce: String
    public var text: String

    public init(nonce: String, text: String) { (self.nonce, self.text) = (nonce, text) }
}

/// What answers the person: the one seam between `TurnRunner` and a model. Everything about the
/// log — the lease, the nonces, the atomic append with its heartbeat — is the runner's; a brain
/// only turns a request into a reply, and hears when that reply is in the log.
public protocol Brain: Sendable {
    /// The reply to `request`. For a request bound to words the brain has heard (`hear`, `bind`)
    /// it is the reply to those words, waited for while it is still being written, and nothing
    /// is asked a second time.
    func answer(_ request: BrainRequest) async throws -> Reply
    /// The person's words, said under `nonce`, before their turn is in the log: the brain starts
    /// on them now. `context` is the log as this device last read it, which may be behind, and
    /// nil when it has not read it: a brain with no conversation of its own to go on waits.
    /// Returns once the words are recorded and handed over, not when they are answered; true
    /// when the brain has them, under this call or an earlier one for the nonce, and false when
    /// it did not begin, which leaves the turn to be asked by `answer` once it is saved.
    func hear(_ words: String, nonce: String, context: [Turn]?, model: ClaudeModel) async -> Bool
    /// The words heard under `nonce` are in the log as `person`, and their reply goes under the
    /// nonce `reply`. Nothing for a nonce the brain did not hear.
    func bind(nonce: String, person: Turn, reply: String) async
    /// The words heard under `nonce` were taken back: no turn of them will be saved.
    func withdrawn(nonce: String) async
    /// The words said under `nonce` are to be taken back unsent: true when the brain has not been
    /// given them, and from now is not, and false when it has them or may — an input recorded
    /// for them, which may already be with the model. What a cancel asks before it acts, since
    /// words the model has received cannot be called back.
    /// Whether the brain has been given the words said under `nonce` and their reply is not in
    /// the log: it has begun on them, tools and all, so a turn of theirs is never handed to
    /// another device to answer. False when it cannot tell.
    func began(nonce: String) async -> Bool
    func claim(nonce: String) async -> Bool
    /// A claim that came to nothing — the words stay on the line — so they may be given again.
    func unclaim(nonce: String) async
    /// Words said under `nonce` that are still on their way to the brain stop there: another
    /// device answers their turn. What the brain already has of them it keeps.
    func stopHearing(nonce: String) async
    /// The reply under `nonce` is in the log as `reply`: written now, or found there by its nonce.
    func landed(_ reply: Turn, nonce: String) async
    /// Person turns this brain holds as unresolved on this device: asked, and cut off with no
    /// answer. `answerPending` does not answer them; the person asks again.
    func unresolved() async -> Set<TurnRef>
    /// A reply this brain finished whose request the log has moved on from, if there is one.
    func owed() async -> OwedReply?
    /// The oldest words this brain said unasked that the log does not hold, if there are any
    /// (`TurnRunner.sayUnasked`); `landed` says when they are there.
    func unasked() async -> UnaskedWords?
    /// The first turn of each device the brain's conversation has not been told, given each one's
    /// newest, for a read of the log's end to reach back to (`TurnTail`). None for a brain with
    /// no conversation to go on, which is told the log's last turns.
    func firstUntold(upTo newest: [DeviceID: Int64]) async -> [DeviceID: Int64]
    /// The model setting changed; a brain that holds a process may restart it once idle.
    func use(model: ClaudeModel) async
    /// The turns about to be asked about and the log they are asked in, told before every ask of
    /// words the brain did not hear ahead, and in `answerPending` before the lease is judged for it, so a brain that brings something of theirs from the store (a file a
    /// turn names) does it before the lease's last word rather than between that word and the ask.
    func prepare(_ answering: [Turn], context: [Turn]) async
    /// The compaction setting changed; a brain that holds a process may restart it once idle.
    func use(compaction: Compaction.Setting) async
    /// The message threads setting changed; a brain that holds a process may restart it once idle.
    func use(threads: MessageThreads.Setting) async
    /// Sign-out: whatever the brain keeps of the last login's conversation goes.
    func forget() async
    /// One line for the diagnostics screen: what the brain is and where it stands.
    func describe() async -> String
}

extension Brain {
    public func hear(_ words: String, nonce: String, context: [Turn]?, model: ClaudeModel) async -> Bool { false }
    public func bind(nonce: String, person: Turn, reply: String) async {}
    public func withdrawn(nonce: String) async {}
    public func began(nonce: String) async -> Bool { false }
    public func claim(nonce: String) async -> Bool { true }
    public func unclaim(nonce: String) async {}
    public func stopHearing(nonce: String) async {}
    public func landed(_ reply: Turn, nonce: String) async {}
    public func unresolved() async -> Set<TurnRef> { [] }
    public func owed() async -> OwedReply? { nil }
    public func unasked() async -> UnaskedWords? { nil }
    public func firstUntold(upTo newest: [DeviceID: Int64]) async -> [DeviceID: Int64] { [:] }
    public func use(model: ClaudeModel) async {}
    public func prepare(_ answering: [Turn], context: [Turn]) async {}
    public func use(compaction: Compaction.Setting) async {}
    public func use(threads: MessageThreads.Setting) async {}
    public func forget() async {}
}

/// A reply as the harness keeps it.
public struct Reply: Sendable, Equatable {
    public var text: String
    public var model: String
    /// Every token of context the reply was written over, cached or not.
    public var context: Int
    public var outputTokens: Int

    public init(text: String, model: String, context: Int, outputTokens: Int) {
        self.text = text
        self.model = model
        self.context = context
        self.outputTokens = outputTokens
    }

    /// A reply found already in the log: its text is the turn's, and nothing else is known.
    init(recovered turn: Turn, model: ClaudeModel) {
        self.init(text: turn.text, model: model.rawValue, context: 0, outputTokens: 0)
    }
}
