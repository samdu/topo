#if os(iOS)
import Foundation
import Observation
import TopoMascot
import TopoTurn
import TopoUserland

/// What Topo on the glass stands for: the model answering, how much context it holds, what it is
/// doing and the words on a sign. The engine (`Packages/TopoMascot`) draws him from it — the
/// model picks his head, the context's fill his colour and face, the activity his pose.
///
/// It is a value a pure function makes from events (`MascotMapping`), so which pose a turn puts
/// him in is a thing a test can hold over recorded stream-json rather than a view reading a
/// harness.
struct MascotState: Equatable, Sendable {
    /// The model as the setting's alias or the API's id names it (`sonnet`, `claude-haiku-5-5`):
    /// its family is the head, sonnet's and haiku's the smallest, then opus's, then fable's.
    var model: String
    /// The tokens of context the last message was written over: input and both cache counts.
    var tokens: Int = 0
    /// The tokens at which the context is compacted, once a reply has said the model's window:
    /// his colour is the context's fill on that scale. Nil, it is the engine's own scale.
    var limit: Int?
    var activity: Activity = .idle
    /// The chat's harness has a turn open: sent, and not yet answered, failed or handed to another
    /// device. It is the turn's own life rather than anything the guest wrote, so the wait before
    /// the guest has the words and the save after its last one are part of the turn he shows.
    var turnOpen = false
    /// Words on a sign he holds up: the first-run question while it stands (`FirstRun.drawn`).
    /// While it is nil he holds none.
    var sign: String?
    /// The side of the screen he stands on, which is the way the whole picture faces: on the right
    /// the engine mirrors him, so the sign comes out to the left, into the room. The engine takes a
    /// change only at rest at home; the events never touch it (`MascotMapping` copies it through).
    var facing: MascotFacing = .left

    /// The poses the engine has for work, and the one for none. A pose that is not idle is shown
    /// only while a turn is in flight: the working animation is the honest sign that work is.
    /// Thinking is also the wait on the model, with nothing from it yet to say what the work is.
    /// Yoga is not one: it is part of his rest, which the engine runs by itself while he is idle.
    enum Activity: String, CaseIterable, Sendable {
        case idle, thinking, searching, building, writing, calendar
    }

    /// The pose he is drawn in: what the guest's turn is doing, and thinking while a turn is open
    /// with nothing from the guest to say more. Idle only when no turn is open.
    var pose: Activity { activity == .idle && turnOpen ? .thinking : activity }

    /// What the engine is handed for this state, a frame at a time.
    var input: TopoInput {
        let load = limit.map { Compaction.load(context: tokens, limit: $0).rawValue }
        return TopoInput(model: model, tokens: load == nil ? Double(tokens) : nil, load: load,
                         activity: sign == nil ? pose.rawValue : "sign", sign: sign, facing: facing.rawValue)
    }
}

/// Which way Topo faces, named as the engine names it: the side of the screen he stands on.
/// `left` is the picture as it is drawn, the sign held out to his right; `right` is its mirror.
enum MascotFacing: String, CaseIterable, Sendable {
    case left, right

    /// The facing for where he stands: `centreX`, his body's axis at home, against `midlineX`,
    /// the transcript's vertical midline, both in one space. Right of the line is the right half
    /// of the screen, so he faces into it from there; on the line, or with either measure not a
    /// number, he keeps the picture as it is drawn.
    ///
    /// It is decided with each roost (`MascotRoam`), not per frame: a glide across the line
    /// changes it once, at the decision that sent him across.
    static func of(centreX: CGFloat, midlineX: CGFloat) -> MascotFacing {
        guard centreX.isFinite, midlineX.isFinite else { return .left }
        return centreX > midlineX ? .right : .left
    }
}

/// Events to state: the one place that says what a turn's events do to him.
///
/// The guest's events are Claude Code's stream-json (`StreamEvent`): `system/init` names the model,
/// each assistant message's usage the context, a thinking block is thinking, and a tool call's
/// name — and for a tool that writes a file, the file — is the pose. A turn's start is thinking,
/// and so is a tool's result going back: the model has the turn and has said nothing yet. A turn's
/// end, however it ended, is idle, so nothing of one turn's pose is carried into the next.
enum MascotMapping {
    /// What a turn is doing when it calls `tool`, which for a file tool names `path`; nil for a
    /// tool that says nothing about the work, which leaves the pose as it was.
    ///
    /// - Bash, and a file tool writing a file that is code by its extension, is building.
    /// - WebSearch and WebFetch are searching.
    /// - A file tool writing anything else is writing: prose, notes, the memory, a file named with
    ///   no path.
    /// - Nothing maps to calendar yet: the phone's own tools are not in the guest.
    static func activity(tool: String, path: String?) -> MascotState.Activity? {
        if StreamJSON.fileTools[tool] != nil {
            if let path, isCode(path) { return .building }
            return .writing
        }
        switch tool {
        case "Bash": return .building
        case "WebSearch", "WebFetch": return .searching
        default: return nil
        }
    }

    /// One of the turn's events onto the state.
    static func next(_ state: MascotState, _ event: StreamEvent) -> MascotState {
        var next = state
        switch event {
        case .started(_, let model):
            next.model = model
        case .usage(let usage):
            if !usage.model.isEmpty { next.model = usage.model }
            next.tokens = usage.context
        case .thinking:
            next.activity = .thinking
        case .toolUse(let name, let path, _):
            if let activity = activity(tool: name, path: path) { next.activity = activity }
        case .toolResult:
            // The tool is done and the model has what it found: the wait is on the model again.
            next.activity = .thinking
        case .compacted(let compacted):
            // What he carries is what is left after it.
            next.tokens = compacted.post
        case .text, .writing, .writingBegan, .toolCallBegan, .received, .backgroundTasks, .result, .controlResponse, .compactFailed,
             .requestBegan, .requestEnded, .retry, .other, .malformed, .toolInput, .thought:
            break
        }
        return next
    }

    /// A turn's update: its events, then its end. Answered, failed or abandoned, the end is idle.
    static func next(_ state: MascotState, _ update: GuestSession.TurnUpdate) -> MascotState {
        switch update {
        case .event(let event):
            return next(state, event)
        case .ended:
            return ended(state)
        }
    }

    /// A turn is sent: whatever the last one was doing is not what this one is doing, which is
    /// waiting on the model.
    static func began(_ state: MascotState) -> MascotState {
        var next = state
        next.activity = .thinking
        return next
    }

    /// A turn is over, or its updates stopped without an end: nothing is in flight.
    static func ended(_ state: MascotState) -> MascotState {
        var next = state
        next.activity = .idle
        return next
    }

    /// The chat's own harness: the model it asks and the context of the last reply it got, and
    /// no pose, since what a turn is doing comes from the guest's events. No context — no reply
    /// answered here yet, or a sign-out since — is an empty one: what he wore before was another
    /// login's.
    static func harness(_ state: MascotState, model: String, tokens: Int?, limit: Int? = nil) -> MascotState {
        var next = state
        next.model = model
        next.tokens = tokens ?? 0
        next.limit = limit
        return next
    }

    /// The harness's own turn opened or closed. The guest's events say what a turn is doing; the
    /// harness says only that there is one.
    static func turn(_ state: MascotState, open: Bool) -> MascotState {
        var next = state
        next.turnOpen = open
        return next
    }

    /// The extensions of files that are code, lower-cased. What is not here is writing.
    static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "rs", "go", "java", "kt", "kts", "scala",
        "py", "rb", "php", "pl", "lua", "js", "mjs", "cjs", "ts", "tsx", "jsx", "sh", "bash", "zsh",
        "fish", "sql", "html", "css", "scss", "json", "yaml", "yml", "toml", "xml", "plist", "ipynb",
        "gradle", "cmake", "make", "mk", "dockerfile", "r", "jl", "ex", "exs", "erl", "hs", "ml",
        "cs", "fs", "dart", "vue", "svelte", "zig", "nim",
    ]

    static func isCode(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if ["makefile", "dockerfile", "gemfile", "rakefile", "package.swift"].contains(name) { return true }
        let ext = (name as NSString).pathExtension
        return !ext.isEmpty && codeExtensions.contains(ext)
    }
}

/// Topo's state as the app holds it: one value the glass reads, moved by the chat's harness and
/// by the guest's turns — the chat's own, which the harness relays (`follow`), and a debug
/// launch's.
@MainActor
@Observable
final class Mascot {
    private(set) var state: MascotState {
        didSet {
            #if DEBUG
            // A debug run's sight of him without the screen: what he is drawn as, and whether
            // the harness has a turn open, at each change of either.
            guard state.pose != oldValue.pose || state.turnOpen != oldValue.turnOpen else { return }
            DebugRun.say("mascot: \(state.pose.rawValue), turn \(state.turnOpen ? "open" : "closed")")
            #endif
        }
    }

    init(model: String = ClaudeModel.effective(.default).rawValue) {
        state = MascotState(model: model)
    }

    /// The model chosen on the open model slider, which is the head he is drawn with while it is
    /// open, whatever the harness asks and whatever a guest's turn reports of itself: he hangs
    /// under the knob, and his head is the one it names. Nil with the slider shut.
    var chosen: String?

    /// What he is drawn as: his state, wearing the slider's model while it is open.
    var drawn: MascotState {
        guard let chosen else { return state }
        var drawn = state
        drawn.model = chosen
        return drawn
    }

    /// The chat's harness: the model it asks, and the context of the last reply it got.
    func harness(model: String, tokens: Int?, limit: Int? = nil) {
        state = MascotMapping.harness(state, model: model, tokens: tokens, limit: limit)
    }

    /// The side of the screen he stands on, as his roost decided it (`MascotRoam.facing`).
    var facing: MascotFacing {
        get { state.facing }
        set { if state.facing != newValue { state.facing = newValue } }
    }

    /// A guest turn was sent.
    func guestTurnBegan() { state = MascotMapping.began(state) }

    /// One of a guest turn's updates.
    func guest(_ update: GuestSession.TurnUpdate) {
        state = MascotMapping.next(state, update)
    }

    /// A guest turn's updates stopped, with or without an end: whatever it was doing, it is not
    /// doing it now.
    func guestTurnGone() { state = MascotMapping.ended(state) }

    /// Topo follows the chat's harness: every turn its brain sends the guest moves him, and he
    /// is at work for as long as a turn it sent is open, whatever screen is showing.
    func follow(_ harness: Harness) {
        harness.onGuest = { [self] activity in follow(activity) }
        harness.onHub = { [self] activity in follow(activity) }
        watchTurn(of: harness)
    }

    /// Takes whether the harness has a turn open, now and at each change: the harness is
    /// observed, so nothing has to be drawn for him to hear of it.
    private func watchTurn(of harness: Harness) {
        let open = withObservationTracking { harness.turnOpen } onChange: { [weak self, weak harness] in
            Task { @MainActor in
                guard let self, let harness else { return }
                self.watchTurn(of: harness)
            }
        }
        if state.turnOpen != open { state = MascotMapping.turn(state, open: open) }
    }

    /// What the chat's guest is doing, as the harness's brain tells it.
    func follow(_ activity: GuestActivity) {
        switch activity {
        case .began: guestTurnBegan()
        case .update(let update): guest(update)
        case .gone: guestTurnGone()
        }
    }
}
#endif
