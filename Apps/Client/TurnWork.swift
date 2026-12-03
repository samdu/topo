import Foundation
import Observation
import TopoCore
#if os(iOS)
import TopoUserland
#endif

/// One step of a turn's work as the transcript's work row draws it: a thought, or a tool call
/// with its outcome once that lands.
struct WorkStep: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// `text` is what the model thought, when the stream carried it.
        case thought(text: String?)
        case call(name: String, summary: String, input: String)
    }
    struct Outcome: Equatable, Sendable {
        let ok: Bool
        /// The size of what came back, as the result's UTF-8 text.
        let bytes: Int
        let text: String
    }
    /// Where a hub's call in full or a hub's thought's text is, for a step a hub's mind made. Nil
    /// for a step this device made, and for a hub's once it has come whole.
    enum Remote: Equatable, Sendable {
        /// On the hub until its line is opened.
        case waiting
        /// Asked for; the line says "Asking the Mac…".
        case asking
        /// The hub could not be reached, or was busy: opening the line again asks again.
        case unreached
        /// Its input came and the hub had no result for it yet (still running, or cut off before
        /// one): the line shows the input and "No result yet.", and opening it again asks again.
        case pending
        /// The hub does not have it: let go, its mind stopped, its streaming turned off.
        case gone(String)
    }
    let id: String
    var kind: Kind
    var outcome: Outcome?
    var remote: Remote?
    /// Where in the reply the step happened: how many characters of its words (`ReplyWords.text`)
    /// had been written when it began. The transcript draws the step at the paragraph break there
    /// (`ReplyLayout`); 0 is before any word, under the person's turn.
    var at = 0

    /// The glyph the closed row draws for the step: the web and the shell, then the keeper's own
    /// kinds of tool (`KeeperSounds.tone(forTool:)`), the glyphs the Discord strip and Daphne's
    /// row draw (buddy-channels `discord/classify.ts`).
    var glyph: String {
        switch kind {
        case .thought: return "💭"
        case .call(let name, _, _):
            // The keeper's own kinds of tool, with the web and the shell drawn apart.
            switch name {
            case "WebSearch", "WebFetch": return "🌐"
            case "Bash": return "💻"
            default:
                #if os(iOS)
                switch KeeperSounds.tone(forTool: name) {
                case .read: return "🔎"
                case .write: return "📝"
                case .delegate: return "🤖"
                default: return "🧰"
                }
                #else
                return "🧰"
                #endif
            }
        }
    }

    var isCall: Bool { if case .call = kind { true } else { false } }
}

/// Which work rows and which of their steps are open, by the id of a row's first step and by
/// each step's id: held beside the steps and not in the row's view, so a row opened in the reply
/// being written is still open when the log's reply is drawn in its place.
@MainActor @Observable
final class WorkOpened {
    var rows: Set<String> = []
    var steps: Set<String> = []
}

/// What the guest did between the words of each turn this device ran, and what a hub's mind did
/// on each turn this device handed it (`Harness.onHubWork`): the steps of the turn in flight,
/// and of the last few that ended, by the nonce of the person's turn they answer. A hub's call
/// comes as its name, summary and outcome, and a hub's thought as its id; a call's input and
/// result and a thought's text are asked of the hub when its line is opened (`ask`), and kept
/// here like the guest's once they come.
///
/// A step in full — a command, what it printed — can hold a connection's token, so the work is
/// this device's alone, kept in memory and never in the log, the disk or a line of the
/// diagnostics. A relaunch starts with none; the end of a login takes it all (`LoginLife.onEnd`,
/// which a takeover's and a viewer's arrival also run).
@MainActor @Observable
final class TurnWork {
    /// The steps of each turn, by the nonce of the person's turn they answer.
    private(set) var steps: [String: [WorkStep]] = [:]
    /// The nonce whose turn the guest is answering now; nil between turns.
    private(set) var live: String? {
        didSet { if let live { latest = live } }
    }
    /// The nonce of the turn answered last, running or ended: the reply still drawn as it was
    /// written once the turn ends, until the log has it, is that turn's (`TranscriptView.writingWork`).
    private(set) var latest: String?
    /// The turns kept, newest last; the oldest goes past `keep`.
    private var order: [String] = []
    static let keep = 40
    /// The most characters of steps kept across every turn: past it the oldest turns go, never
    /// the newest, since a turn can make any number of steps of up to 96K characters each.
    static let budget = 4_000_000
    private(set) var sizes: [String: Int] = [:]
    /// What the transcript has open of the rows (`WorkRow`).
    let opened = WorkOpened()
    /// The login the work is kept under, whose epoch a hub's answer is checked against.
    var login: LoginLife = .shared

    #if os(iOS)
    /// Asks the hub for a call in full (`Harness.askHubStep`); nil, nothing is asked.
    var fetch: (@MainActor (_ nonce: String, _ id: String) async -> Harness.HubStepAnswer)?
    /// Which turn a guest turn answers, by the refs it names: the harness's turns know their
    /// nonces.
    private var nonceOf: (TurnRef) -> String? = { _ in nil }
    /// How many characters of the reply the guest has written so far (`Harness.guestWriting`),
    /// which says where a step it begins stands in the reply.
    private var written: () -> Int = { 0 }

    /// Follows the chat's guest beside Topo and the keeper's sounds: what the harness was already
    /// telling is told on, and the work hears of it after.
    func follow(_ harness: Harness, login: LoginLife = .shared) {
        nonceOf = { [weak harness] ref in harness?.turns.first { $0.ref == ref }?.nonce }
        written = { [weak harness] in harness?.guestWriting?.count ?? 0 }
        let before = harness.onGuest
        harness.onGuest = { [weak self] activity in
            before?(activity)
            self?.follow(activity)
        }
        let hubBefore = harness.onHubWork
        harness.onHubWork = { [weak self] nonce, work in
            hubBefore?(nonce, work)
            self?.follow(hub: work, for: nonce)
        }
        fetch = { [weak harness] nonce, id in await harness?.askHubStep(nonce: nonce, id: id) ?? .unreached }
        self.login = login
        login.onEnd { [weak self] in self?.forget() }
    }

    func follow(_ activity: GuestActivity) {
        switch activity {
        case .began(_, let answering, let heard):
            let nonce = heard ?? answering.last.flatMap(nonceOf)
            live = nonce
            if let nonce { begin(nonce) }
        case .update(.event(let event)):
            guard let live else { return }
            take(event, into: live, at: written())
        case .update(.ended), .gone:
            live = nil
            grew(nil, by: 0)
        }
    }

    /// One event of the guest's turn under `nonce`, `at` characters into its reply's words.
    func take(_ event: StreamEvent, into nonce: String, at: Int = 0) {
        switch event {
        case .thought(let text):
            steps[nonce, default: []].append(WorkStep(id: "\(nonce)-\(steps[nonce]?.count ?? 0)", kind: .thought(text: text), at: at))
            grew(nonce, by: text?.count ?? 0)
        case .toolInput(let id, let name, let summary, let input):
            steps[nonce, default: []].append(WorkStep(id: id, kind: .call(name: name, summary: summary, input: input), at: at))
            grew(nonce, by: input.count + summary.count)
        case .toolResult(let isError, let text, let id?):
            guard var list = steps[nonce], let i = list.firstIndex(where: { $0.id == id && $0.isCall }) else { return }
            list[i].outcome = .init(ok: !isError, bytes: text.utf8.count,
                                    text: ToolStep.cap(text, ToolStep.resultMax).text)
            steps[nonce] = list
            grew(nonce, by: list[i].outcome?.text.count ?? 0)
        default:
            break
        }
    }

    /// What a hub's stream says its mind did on the turn under `nonce`.
    func follow(hub work: Harness.HubWork, for nonce: String) {
        switch work {
        case .began:
            live = nonce
            begin(nonce)
        case .call(let id, let name, let summary, let at):
            guard steps[nonce] != nil, steps[nonce]?.contains(where: { $0.id == id }) == false else { return }
            steps[nonce]?.append(WorkStep(id: id, kind: .call(name: name, summary: summary, input: ""), remote: .waiting, at: at))
            grew(nonce, by: summary.count)
        case .result(let id, let ok, let size):
            guard var list = steps[nonce], let i = list.firstIndex(where: { $0.id == id && $0.isCall }) else { return }
            list[i].outcome = .init(ok: ok, bytes: size, text: "")
            steps[nonce] = list
        case .thought(let id, let at):
            guard steps[nonce] != nil, steps[nonce]?.contains(where: { $0.id == id }) == false else { return }
            steps[nonce]?.append(WorkStep(id: id, kind: .thought(text: nil), remote: .waiting, at: at))
        case .ended:
            if live == nonce { live = nil }
            grew(nil, by: 0)
        }
    }

    /// A hub's call or thought opened: its input and result, or its text, asked of the hub once,
    /// and kept as they come.
    /// A call asked while it runs waits for its result, and a thought, whole when it is filed, is
    /// asked at once; an answer that lands after the login ended,
    /// or for a step let go meanwhile, keeps nothing.
    func ask(_ id: String, of nonce: String) {
        guard let fetch, let i = steps[nonce]?.firstIndex(where: { $0.id == id }), let step = steps[nonce]?[i],
              Self.askable(step), !step.isCall || step.outcome != nil || live != nonce else { return }
        steps[nonce]?[i].remote = .asking
        let epoch = login.epoch
        Task { @MainActor [weak self] in
            let answer = await fetch(nonce, id)
            guard let self, epoch.isCurrent, let i = self.steps[nonce]?.firstIndex(where: { $0.id == id }),
                  self.steps[nonce]?[i].remote == .asking, var step = self.steps[nonce]?[i] else { return }
            switch answer {
            case .step(let content):
                // What the step already held is counted already: only the change is counted now,
                // so a step asked again (one with no result yet) is not counted twice.
                func stored(_ step: WorkStep) -> Int {
                    switch step.kind {
                    case .thought(let text): return text?.count ?? 0
                    case .call(_, _, let input): return input.count + (step.outcome?.text.count ?? 0)
                    }
                }
                let before = stored(step)
                if case .thought = step.kind {
                    // A thought comes whole: its text, or none for one that carried no words.
                    let text = ToolStep.cap(content.input, ToolStep.inputMax).text
                    step.kind = .thought(text: text.isEmpty ? nil : text)
                    step.remote = nil
                    self.steps[nonce]?[i] = step
                    self.grew(nonce, by: stored(step) - before)
                    return
                }
                if case .call(let name, let summary, _) = step.kind {
                    step.kind = .call(name: name, summary: summary, input: ToolStep.cap(content.input, ToolStep.inputMax).text)
                }
                let text = ToolStep.cap(content.output, ToolStep.resultMax).text
                if let ok = content.ok {
                    step.outcome = .init(ok: ok, bytes: max(step.outcome?.bytes ?? 0, content.output.utf8.count), text: text)
                    step.remote = nil
                } else {
                    // No result yet is no success with nothing printed: the outcome stays unsaid.
                    step.remote = .pending
                }
                self.steps[nonce]?[i] = step
                self.grew(nonce, by: stored(step) - before)
            case .gone:
                self.steps[nonce]?[i].remote = .gone("The Mac no longer has this step.")
            case .unreached:
                self.steps[nonce]?[i].remote = .unreached
            }
        }
    }
    #endif

    /// Whether opening a hub's call or thought asks the hub for it.
    static func askable(_ step: WorkStep) -> Bool {
        [.waiting, .unreached, .pending].contains(step.remote)
    }

    /// A turn begun again (an answer asked for again) starts its steps again.
    func begin(_ nonce: String) {
        close(nonce)
        steps[nonce] = []
        sizes[nonce] = 0
        order.removeAll { $0 == nonce }
        order.append(nonce)
        while order.count > Self.keep { drop(order.removeFirst()) }
    }

    /// Counts what a turn's steps hold, and lets the oldest turns go past the budget. The newest
    /// turn with steps, running or ended, and the turn running are never let go by it: a turn's
    /// row does not vanish as its reply lands, and the next turn's first step lets it go if it
    /// is still over.
    func grew(_ nonce: String?, by characters: Int) {
        if let nonce { sizes[nonce, default: 0] += characters }
        // The newest turn with steps, which a turn begun after it and ending with none does not
        // displace, and the turn running.
        let kept = Set([order.last { steps[$0]?.isEmpty == false }, live].compactMap { $0 })
        while sizes.values.reduce(0, +) > Self.budget, let oldest = order.first(where: { !kept.contains($0) }) {
            order.removeAll { $0 == oldest }
            drop(oldest)
        }
    }

    private func drop(_ nonce: String) {
        close(nonce)
        steps[nonce] = nil
        sizes[nonce] = nil
        if latest == nonce { latest = nil }
    }

    /// A turn's rows and steps no longer held open: its steps are going, or beginning again under
    /// the same ids.
    private func close(_ nonce: String) {
        guard let ids = steps[nonce]?.map(\.id), !ids.isEmpty else { return }
        opened.rows.subtract(ids)
        opened.steps.subtract(ids)
    }

    /// Everything, at the end of a login.
    func forget() {
        steps = [:]
        order = []
        sizes = [:]
        live = nil
        latest = nil
        opened.rows = []
        opened.steps = []
    }

}
