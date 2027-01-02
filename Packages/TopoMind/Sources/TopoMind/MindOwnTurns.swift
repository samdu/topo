import Foundation
import TopoCore

/// What Claude Code says in turns of its own, when an agent or a command it left in the background
/// reports back, and whether an agent is at work: the phone's rules (`GuestSession.hearOwn` and
/// `isDue`), over the lines of one process in order.
struct MindOwnTurns: Sendable {
    /// The words of one such turn, under the id of its last message, with the session that said them.
    struct Said: Codable, Equatable, Sendable {
        var nonce: String
        var text: String
        var session: String?
    }

    /// How long the process is given to begin a turn of its own once an agent has ended, and again
    /// after each such turn, since another may follow. Claude Code begins one within a fifth of a second (2.1.358);
    /// of an agent that ended while a tool of the person's turn ran there is none.
    static let reportGrace: Duration = .seconds(2)

    /// What it has said since this was last taken, oldest first.
    private(set) var said: [Said] = []
    private var speaking = false
    /// How long an agent that has reported is waited for while a command of its own goes on. It may have
    /// said only that it is not done, and be started again when the command ends, or have left a server
    /// running, and nothing Claude Code says tells the two apart. Well short of the 30 minutes such a command
    /// has by default, at which its agent is started again and may begin another and report: as long as
    /// that, one wait would run into the next for as long as the process lives.
    static let ownerGrace: Duration = .seconds(20 * 60)

    /// The agents Claude Code lists, those with something of their own in the list, and when each that
    /// has reported did.
    private var listed: Set<String> = []
    private var owners: Set<String> = []
    private var over: [String: ContinuousClock.Instant] = [:]

    private func agents(at now: ContinuousClock.Instant) -> Set<String> {
        listed.union(owners.filter { owner in over[owner].map { now - $0 < Self.ownerGrace } ?? true })
    }
    /// Whether a report may be coming, and when the wait for it last began. One that may be as the
    /// person's turn begins comes after that turn.
    private var reportDue = false
    private var waitBegan: ContinuousClock.Instant?
    private var inPersonsTurn = false
    private var session: String?
    private var words = MindWords()
    private var message: String?

    /// Whether ending the process now would end an agent, or lose what is about to be said of one.
    func isWorking(at now: ContinuousClock.Instant) -> Bool {
        !agents(at: now).isEmpty || speaking || (reportDue && isAwaited(at: now))
    }

    private func isAwaited(at now: ContinuousClock.Instant) -> Bool {
        waitBegan.map { now - $0 < Self.reportGrace } ?? false
    }

    /// `answering` is whether the line is of the person's turn, from its input's echo to its result.
    mutating func hear(_ event: MindEvent, answering: Bool, at now: ContinuousClock.Instant) {
        if !speaking, !inPersonsTurn, !isAwaited(at: now) { reportDue = false }
        if case .taskOver(let id) = event { over[id] = now }
        if case .background(let listed, let owners) = event {
            let before = agents(at: now)
            (self.listed, self.owners) = (listed, owners)
            // One listed again is at work again, and one with nothing left in the list needs no time kept.
            over = over.filter { !listed.contains($0.key) && owners.contains($0.key) }
            if !before.isSubset(of: agents(at: now)) { (reportDue, waitBegan) = (true, now) }
        }
        if answering {
            inPersonsTurn = true
            if case .result = event { (inPersonsTurn, waitBegan) = (false, now) }
            return
        }
        switch event {
        case .started(let session, _):
            self.session = session
            (speaking, words, message) = (true, MindWords(), nil)
        case .text(let text, let id) where speaking:
            words.append(text, of: id)
            message = id
        case .received:
            // An input can be taken up in the middle of such a turn, whose rest then answers it.
            inPersonsTurn = true
            keep()
        case .result(let result) where speaking:
            // Another may follow at once: of two notices waiting together, Claude Code answers the
            // first with a turn that says nothing and both in the next (2.1.358, TopoUserland's
            // `Tests/StreamJSON/two-notices.jsonl`).
            (reportDue, waitBegan) = (true, now)
            if result.isError { words = MindWords() }
            keep()
        default:
            break
        }
    }

    mutating func take() -> [Said] {
        defer { said = [] }
        return said
    }

    private mutating func keep() {
        defer { (speaking, words, message) = (false, MindWords(), nil) }
        guard !words.text.isEmpty, !Inbox.isNothing(words.last) else { return }
        said.append(Said(nonce: "unasked/\(message ?? UUID().uuidString.lowercased())", text: words.text, session: session))
    }
}
