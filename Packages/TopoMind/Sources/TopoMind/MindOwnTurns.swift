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

    /// How long an agent's report is waited for once the agent has ended. Claude Code begins it
    /// within milliseconds; of one that ended while a tool of the person's turn ran there is none.
    static let reportGrace: Duration = .seconds(2)

    /// What it has said since this was last taken, oldest first.
    private(set) var said: [Said] = []
    private var speaking = false
    private var agents = 0
    /// When an agent ended whose report has not begun.
    private var reportDue: ContinuousClock.Instant?
    /// Whether one ended since the last `system/init`, so that a turn under way is not its report.
    private var agentLeft = false
    private var session: String?
    private var words = MindWords()
    private var message: String?

    /// Whether ending the process now would end an agent, or lose what is about to be said of one.
    func isWorking(at now: ContinuousClock.Instant) -> Bool {
        agents > 0 || speaking || reportDue.map { now - $0 < Self.reportGrace } ?? false
    }

    /// `answering` is whether the line is of the person's turn, from its input's echo to its result.
    mutating func hear(_ event: MindEvent, answering: Bool, at now: ContinuousClock.Instant) {
        if case .backgroundAgents(let count) = event {
            if count < agents { (reportDue, agentLeft) = (now, true) }
            agents = count
        }
        guard !answering else { return }
        switch event {
        case .started(let session, _):
            self.session = session
            (speaking, words, message) = (true, MindWords(), nil)
            agentLeft = false
        case .text(let text, let id) where speaking:
            words.append(text, of: id)
            message = id
        case .received:
            // An input can be taken up in the middle of such a turn, whose rest then answers it.
            if !words.text.isEmpty { reportDue = agentLeft ? now : nil }
            keep()
        case .result(let result) where speaking:
            // Another agent that ended during this turn has its own report coming.
            reportDue = agentLeft ? now : nil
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
