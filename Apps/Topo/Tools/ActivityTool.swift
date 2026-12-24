import Foundation
import TopoTools

/// `topo activity`: the mind's hand on the lock screen and the Dynamic Island (docs/widgets.md,
/// *Live Activities*). It starts a Live Activity from an `ActivityDocument` — a progress tracker,
/// the pane's JSON or where to poll it from, and `topo widget`'s node grammar per region —
/// updates one, ends one, and lists what is running. The system holds attributes and state under
/// 4 KB, so every start and update is judged against `ActivityPayload` first.
struct ActivityTool: Tool {
    var host: @MainActor @Sendable () -> ActivityHost
    var keeper: @MainActor @Sendable () -> ActivityKeeper
    var fetcher: TrackerFetcher = URLTrackerFetcher()
    var now: @Sendable () -> Date = { Date() }
    /// Judges each button's `run`, as a widget's is judged.
    var judge = WidgetRunJudge()
    /// Where what the buttons do is kept for their taps (`ActivitySlot`).
    var store: @Sendable () -> SurfaceStore? = { SurfaceStore.shared() }
    /// Awaited by a start, an update or an end before it goes to the main actor: a test parks the
    /// call there.
    var parked: @Sendable () async -> Void = {}

    let name = "activity"
    let summary = "a Live Activity on the lock screen and in the Dynamic Island: a progress tracker, or a countdown with no sound (a timer that sounds is topo timer)"
    var usage: String {
        """
        topo activity                            every activity running: id, slot, started, until, what it draws
        topo activity start SLOT JSON            start one (prints its id; status 6 when part or all of the document was
                                                 refused, the output saying what was kept; 2 when none of it could be read)
        topo activity update ID JSON             new content: what the document carries replaces, the rest stands
        topo activity end ID [--dismiss now|default|DATE] [JSON]
                                                 end one, with a last document if given; default leaves it on the
                                                 lock screen a while, now takes it off, DATE (ISO 8601) at that time
                                                 or four hours after the end, whichever is sooner;
                                                 one ended and still shown is taken down with now or DATE and no document
        topo activity taps [SLOT]                the last taps on an activity's buttons: time, slot, button, revision, kind, status
        topo activity example                    a tracker, a countdown and a button: the quickest way to the shape

        A SLOT is [a-z0-9-], at most 32 characters, one activity a slot. The document is an object with any of:
          "tracker": the decisions pane's progress tracker JSON (title, steps[label, state, note], current, eta…),
                     drawn as a segmented bar with the step in focus, its note and the estimate;
          "poll": an http(s) URL answering that JSON (GET /progress/<id>), fetched at the start (a tracker
                     given beside it is set aside, and nothing starts if the fetch fails) and every
                     \(Int(ActivityKeeper.interval.components.seconds)) s while Topo runs — in front or holding background time — and
                     never while it is suspended: locked away, the activity reads "updated N ago" rather than moving;
          "families": a node tree per region, in topo widget's grammar: lockScreen, islandExpanded,
                     islandCompactLeading, islandCompactTrailing, islandMinimal, and small (the watch's Smart
                     Stack). A region without one draws the tracker, or Topo's mark; small without one draws
                     the tracker, else lockScreen, else the two compact regions side by side. Text with "date" and "dateStyle": "timer" counts by itself, with no
                     update, so a countdown needs none; a timer that sounds at zero is topo timer, not an activity;
          "until": ISO 8601, at most 12 h ahead: the activity is taken off then while Topo runs, or when Topo
                     next comes to the screen, and reads stale past it meanwhile;
          "tint": a Theme token or #RRGGBB, the activity's background;  "relevance": 0–100, its order.
        Every region shows on a locked phone and on the watch: put nothing private in one.
        Buttons go in lockScreen and islandExpanded only, at most \(WidgetDocument.controlLimit) a region, as topo widget's:
          {"kind": "button", "id": "stop", "label": "Stop", "action": …}, the action a turn ("say", sent as
          activity SLOT: …), open, a run of any topo call with no turn, a request or a url; topo help widget has
          each one's fields and what asks for Face ID or the passcode on a locked phone. A button that ends or
          updates its own activity names the ID start prints, so give it in an update after the start.
          A tap on a drawing from before an update that changed what the button does runs and sends nothing.
        No toggle, link or image in an activity, and the watch draws no button.
        Budgets: \(ActivityDocument.payloadLimit) bytes for the state with the attributes (a long tracker keeps its steps and
        loses their labels), text \(WidgetDocument.accessoryTextLimit) characters, \(WidgetDocument.nodeLimit) nodes.
        An activity starts only while Topo is on the screen (status 1 otherwise); the system caps how many run,
        and the person can turn them off for Topo in Settings (status 5).
        """
    }

    func run(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case (nil, _):
            guard let login = Self.callLogin() else { return Self.noLogin }
            return await list(login: login)
        case ("taps", 1...2):
            guard let login = Self.callLogin() else { return Self.noLogin }
            return await taps(arguments.dropFirst().first, login: login)
        case ("example", 1):
            return .ok(Self.example(now: now()) + "\n")
        case ("start", 3):
            guard let login = Self.callLogin() else { return Self.noLogin }
            await parked()
            return await start(slot: arguments[1], json: arguments[2], login: login)
        case ("update", 3):
            guard let login = Self.callLogin() else { return Self.noLogin }
            await parked()
            return await update(id: arguments[1], json: arguments[2], login: login)
        case ("end", let count) where (2...5).contains(count):
            guard let login = Self.callLogin() else { return Self.noLogin }
            await parked()
            return await end(Array(arguments.dropFirst()), login: login)
        default:
            return .usage("topo: activity takes nothing, start, update, end, taps or example\n\n\(usage)\n")
        }
    }

    /// The login a listing, a start, an update or an end is answered under: the mark its launch was started under,
    /// which the tool service's listener hands every call it accepts (`LaunchPorts`,
    /// `ToolCall.context`). One taken at the call's first hop to the main actor could be taken
    /// after a sign-out and the next sign-in both ran ahead of it, and would let the last login's
    /// call act on the next one's activities, or list them.
    private static func callLogin() -> LoginLife.Epoch? { ToolCall.context as? LoginLife.Epoch }

    private static let loginEnded = ToolReply.failed("topo: the login this call came from has ended (a sign-out since the resident started); nothing changed\n")

    private static let noLogin = ToolReply.failed("topo: this call carries no login; nothing changed\n")

    // MARK: Listing

    @MainActor
    private func list(login: LoginLife.Epoch) -> ToolReply {
        // An ended login's call is told nothing of what the next login has running.
        guard login.isCurrent else { return Self.loginEnded }
        let records = host().running()
        guard !records.isEmpty else { return .ok("no activity running\n") }
        var lines: [String] = []
        for record in records {
            var head = ["activity: \(record.id)", "slot \(record.attributes.slot)", record.ended ? "ended" : "running",
                        "started \(ToolDates.write(record.attributes.started))"]
            if let until = record.state.until { head.append("until \(ToolDates.write(until))") }
            if let poll = record.attributes.poll { head.append("polled from \(poll.host ?? poll.absoluteString)") }
            lines.append(PhoneTool.line(head))
            if let card = record.state.card {
                let focus = card.focus.map { ", at \($0.label.isEmpty ? "step \(card.current + 1)" : $0.label)" } ?? ""
                lines.append("  tracker: \(card.title), \(card.past) of \(card.steps.count) done, \(card.state.rawValue)\(focus)")
            }
            if let layout = record.state.layout.map(ActivityLayout.read), !layout.regions.isEmpty {
                lines.append("  families: " + ActivityRegion.allCases.filter { layout.regions[$0] != nil }.map(\.rawValue).joined(separator: ", "))
            }
        }
        return .ok(lines.joined(separator: "\n") + "\n")
    }

    /// The taps kept of the activities' buttons, as `topo widget taps` lists the widgets'.
    @MainActor
    private func taps(_ slot: String?, login: LoginLife.Epoch) -> ToolReply {
        guard login.isCurrent else { return Self.loginEnded }
        let lines = (store()?.taps() ?? []).compactMap { tap -> String? in
            guard let activity = ActivitySlot.slot(stored: tap.slot), slot == nil || slot == activity else { return nil }
            return PhoneTool.line([ToolDates.write(tap.time), activity, tap.id, "revision \(tap.revision)", tap.kind, tap.status]
                                  + (tap.code.map { ["HTTP \($0)"] } ?? []))
        }
        return .ok(PhoneTool.lines(lines, none: "no taps"))
    }

    // MARK: Buttons

    /// The document with each button's `run` judged as a widget's is (`WidgetSlotEdits.Runs`): a
    /// refused one opens Topo, with a note, and one that sets a lock's or a door's target asks for
    /// unlock. `said` is what is no refusal: the runs left unchecked, and which buttons ask.
    private func judged(_ document: ActivityDocument) async -> (document: ActivityDocument, notes: [String], said: [String]) {
        var document = document
        let runs = await WidgetSlotEdits.Runs.judge(document.layout.buttons) { await judge.judge($0) }
        for id in runs.opening { document.regions = document.regions.mapValues { $0.settingAction(.open, ofControl: id) } }
        for id in runs.unlocking { document.regions = document.regions.mapValues { $0.settingUnlock(ofControl: id) } }
        return (document, runs.notes, runs.unchecked + runs.unlocks)
    }

    /// `state` with what its buttons do kept for their taps, under the revision it then carries, or
    /// nil when they could not be kept. Called as the last step before the host is asked, with no
    /// hop between, so no tap finds one without the other. `document` is what the call carried: an
    /// update with no `families` leaves the buttons and their revision standing. An `ending` one that
    /// draws no button leaves what was kept, as an end with no document does: a turn already tapped
    /// is still to be sent.
    @MainActor
    private func keeping(_ state: ActivityState, of document: ActivityDocument, slot: String, starting: Bool = false,
                         ending: Bool = false) -> ActivityState? {
        guard starting || document.familiesGiven else { return state }
        var state = state
        let taps = state.layout.map(ActivityLayout.read)?.taps
        let revision: Int?
        if taps == nil, ending {
            state.revision = nil
            state.failed = nil
            return state
        }
        do { revision = try store()?.writeButtons(taps, activity: slot, starting: starting) } catch { return nil }
        guard taps == nil || revision != nil else { return nil }
        if revision == nil || state.revision != revision { state.failed = nil }
        state.revision = revision
        return state
    }

    /// `state` as the payload's budget judges it: one that draws a button with no revision yet has
    /// the longest a revision is given, so the one `keeping` puts in takes it over nothing.
    private static func weighed(_ state: ActivityState) -> ActivityState {
        guard state.revision == nil, state.layout.map(ActivityLayout.read)?.taps != nil else { return state }
        var state = state
        state.revision = 999_999_999
        return state
    }

    private static func unkept(_ outcome: String) -> ToolReply {
        .failed("topo: what the buttons do could not be kept on the phone, so a tap would do nothing; \(outcome)\n")
    }

    // MARK: Starting

    @MainActor
    private func start(slot: String, json: String, login: LoginLife.Epoch) async -> ToolReply {
        guard WidgetDocument.isSlot(slot) else {
            return .usage("topo: a slot is [a-z0-9-], at most 32 characters\n")
        }
        // Between a login's end and the next sign-in no epoch is current, and nothing starts; nor
        // does a call of a login that has ended, whatever stands now. Judged before the host is
        // read, so an ended login's start is not answered with the next login's activity in its slot.
        guard login.isCurrent else {
            return .failed("topo: the login has ended; nothing started\n")
        }
        guard host().enabled else {
            return .denied(Self.disabled)
        }
        if let running = host().running().first(where: { $0.attributes.slot == slot && !$0.ended }) {
            return .failed("topo: slot \(slot) is running as \(running.id); update or end it\n")
        }
        let keeper = keeper()
        // Held from here until the reply: a second start of the slot while this one fetches is refused.
        guard keeper.reserve(slot) else {
            return .failed("topo: slot \(slot) is starting; wait for it\n")
        }
        // Released only under the login that reserved it: after the login ends the slot is another
        // start's to hold, and this one lets go of nothing.
        let reserved = login
        defer { if reserved.isCurrent { keeper.release(slot) } }
        let prepared: Prepared
        switch await prepare(slot: slot, json: json, login: login) {
        case .answered(let reply): return reply
        case .ready(let ready): prepared = ready
        }
        let notes = prepared.notes
        let store = store()
        try? store?.removeButtons(except: Set(host().running().map(\.attributes.slot)))
        let before = store?.read(slot: ActivitySlot.stored(slot))?.document
        guard let state = keeping(prepared.state, of: prepared.document, slot: slot, starting: true) else {
            return Self.unkept("nothing started")
        }
        let notice = keeper.notice(state, polled: prepared.attributes.poll != nil)
        let started = Result { try host().start(prepared.attributes, notice) }
        switch started {
        case .success(let id):
            keeper.keep(id)
            let text = "started \(id) for slot \(slot)\n" + Self.notes(notes) + Self.lines(prepared.said)
            return notes.isEmpty ? .ok(text) : .refused(text)
        case .failure(let error):
            // Nothing has suspended since the buttons were written, so no tap has met the new ones.
            try? store?.restoreButtons(before, activity: slot)
            return Self.refused(error)
        }
    }

    /// What a start sends once its slot, login, the host and its reservation have been judged, or
    /// the answer it gives instead: the document read, its poll fetched (the login judged again
    /// after the fetch) and the attributes, started at `started` or else when the fetch is done, and
    /// the state fitted to the payload budget together (`ActivityPayload.fit`).
    enum Preparation {
        case ready(Prepared)
        case answered(ToolReply)
    }

    struct Prepared {
        let attributes: TopoActivityAttributes
        /// The state as fitted, which is what is sent and drawn, but for the revision its buttons are
        /// then kept under (`keeping`).
        let state: ActivityState
        let notes: [String]
        /// The document the state is of, its buttons judged, and what was said of them.
        let document: ActivityDocument
        let said: [String]
    }

    @MainActor
    func prepare(slot: String, json: String, login: LoginLife.Epoch, started: Date? = nil) async -> Preparation {
        let reading = ActivityDocument.read(json, now: now())
        guard case .read = reading.state else {
            return .answered(.usage("topo: the document " + Self.why(reading.state) + "\n" + Self.notes(reading.notes)))
        }
        let (document, refused, said) = await judged(reading.document)
        guard login.isCurrent else {
            return .answered(.failed("topo: the login has ended; nothing started\n"))
        }
        var notes = reading.notes + refused
        var tracker = document.tracker
        // A poll is fetched at the start whatever else the document carries, and what it answers
        // is the tracker drawn: it is what every later round draws too.
        if let poll = document.poll {
            if tracker != nil { notes.append(Self.trackerSetAside) }
            let epoch = login
            let data = await fetcher.fetch(poll)
            guard epoch.isCurrent else {
                return .answered(.failed("topo: the login ended while the tracker was fetched; nothing started\n"))
            }
            guard let data else {
                return .answered(.failed("topo: poll gave no tracker: no 2xx within \(Int(URLTrackerFetcher.deadline.components.seconds)) s and \(URLTrackerFetcher.cap / 1024) KB, redirects not followed\n"))
            }
            let fetched = ProgressTracker.read(data, now: now())
            guard let got = fetched.tracker else {
                return .answered(.failed("topo: poll gave no tracker: \(fetched.notes.joined(separator: "; "))\n"))
            }
            notes += fetched.notes
            tracker = got
        }
        let attributes = TopoActivityAttributes(slot: slot, poll: document.poll, started: started ?? now())
        let asked = Self.weighed(ActivityState(document, tracker: tracker))
        let fitted = ActivityPayload.fit(asked, with: attributes)
        guard let state = fitted.state else {
            return .answered(Self.overBudget(fitted.note, notes, "nothing started"))
        }
        if let note = fitted.note { notes.append(note) }
        return .ready(Prepared(attributes: attributes, state: state, notes: notes, document: document, said: said))
    }

    // MARK: Updating

    @MainActor
    private func update(id: String, json: String, login: LoginLife.Epoch) async -> ToolReply {
        let reading = ActivityDocument.read(json, now: now(), update: true)
        guard case .read = reading.state else {
            return .usage("topo: the document " + Self.why(reading.state) + "\n" + Self.notes(reading.notes))
        }
        let (document, refused, said) = await judged(reading.document)
        var notes = reading.notes + refused
        if document.poll != nil { notes.append(Self.pollStands) }
        let keeper = keeper()
        guard login.isCurrent else { return Self.loginEnded }
        let epoch = login
        // Merged over the state the host holds when the gate opens, not as it was before the
        // wait, so a poll's round that passed first keeps its card.
        let reply = await keeper.changing(id) { record -> ToolReply in
            let asked = Self.weighed(ActivityState(document, tracker: document.tracker, over: record.state))
            let fitted = ActivityPayload.fit(asked, with: record.attributes)
            guard let fit = fitted.state else {
                return Self.overBudget(fitted.note, notes, "nothing changed")
            }
            if let note = fitted.note { notes.append(note) }
            // A sign-out that moved the epoch while this waited at the gate ends the activity next.
            guard epoch.isCurrent else { return .failed("topo: the login ended while the update waited; nothing changed\n") }
            guard let state = keeping(fit, of: document, slot: record.attributes.slot) else {
                return Self.unkept("nothing changed")
            }
            keeper.touch(id)
            let updated = await host().update(id, keeper.notice(state, polled: record.attributes.poll != nil))
            guard updated else { return .failed("topo: no activity \(id) running\n") }
            // Kept only while the login that updated it stands: after an `endAll` nothing is restarted.
            if epoch.isCurrent { keeper.keep(id) }
            let text = "updated \(id)\n" + Self.notes(notes) + Self.lines(said)
            return notes.isEmpty ? .ok(text) : .refused(text)
        }
        return reply ?? .failed("topo: no activity \(id) running\n")
    }

    // MARK: Ending

    @MainActor
    private func end(_ arguments: [String], login: LoginLife.Epoch) async -> ToolReply {
        let id = arguments[0]
        var rest = Array(arguments.dropFirst())
        var dismissal = ActivityDismissal.standard
        if let flag = rest.firstIndex(of: "--dismiss") {
            guard flag + 1 < rest.count else { return .usage("topo: --dismiss takes now, default or an ISO 8601 date\n") }
            let value = rest[flag + 1]
            switch value {
            case "now": dismissal = .now
            case "default": dismissal = .standard
            default:
                guard let read = ToolDates.read(value), read.date > now() else {
                    return .usage("topo: --dismiss takes now, default or an ISO 8601 date and time still ahead\n")
                }
                dismissal = .at(read.date)
            }
            rest.removeSubrange(flag...(flag + 1))
        }
        guard rest.count <= 1 else { return .usage("topo: end takes an id, --dismiss and at most one document\n") }
        var last: (document: ActivityDocument, notes: [String], said: [String])?
        if let json = rest.first {
            let read = ActivityDocument.read(json, now: now(), update: true)
            guard case .read = read.state else {
                return .usage("topo: the document " + Self.why(read.state) + "\n" + Self.notes(read.notes))
            }
            let (document, refused, said) = await judged(read.document)
            last = (document, read.notes + refused, said)
        }
        // One ended and still shown can be taken down with `--dismiss now` or a date, and nothing
        // else: a last document or the default dismissal is for one still running.
        let takesDown = last == nil && dismissal != .standard
        let keeper = keeper()
        guard login.isCurrent else { return Self.loginEnded }
        let epoch = login
        // Judged at the gate as the host then holds it: another end that passed first leaves this
        // one ended, and no second end is sent.
        let reply = await keeper.changing(id, ended: takesDown) { record -> ToolReply in
            var state: ActivityState?
            var notes = last?.notes ?? []
            if let document = last?.document {
                if document.poll != nil { notes.append(Self.pollStands) }
                let asked = Self.weighed(ActivityState(document, tracker: document.tracker, over: record.state))
                let fitted = ActivityPayload.fit(asked, with: record.attributes)
                guard let fit = fitted.state else {
                    return Self.overBudget(fitted.note, notes, "nothing ended")
                }
                if let note = fitted.note { notes.append(note) }
                state = fit
            }
            // A sign-out that moved the epoch while this waited at the gate ends the activity next.
            guard epoch.isCurrent else { return .failed("topo: the login ended while the end waited; the sign-out ends it\n") }
            if let document = last?.document, let fit = state {
                guard let kept = keeping(fit, of: document, slot: record.attributes.slot, ending: true) else {
                    return Self.unkept("nothing ended")
                }
                state = kept
            }
            keeper.forget(id)
            guard await keeper.end(id, state, dismissal: dismissal) else { return .failed("topo: no activity \(id) running\n") }
            let said: String
            switch (record.ended, dismissal) {
            case (true, .at(let date)): said = "takes down \(id) at \(date.ISO8601Format())\n"
            case (true, _): said = "took down \(id)\n"
            default: said = "ended \(id)\n"
            }
            let text = said + Self.notes(notes) + Self.lines(last?.said ?? [])
            return notes.isEmpty ? .ok(text) : .refused(text)
        }
        return reply ?? .failed("topo: no activity \(id) running\n")
    }

    // MARK: Words

    static let disabled = "topo: Live Activities are off for Topo; they are turned on in Settings › Topo › Live Activities\n"
    static let pollStands = "poll is set at the start and stands; it was ignored"
    static let trackerSetAside = "tracker was set aside: poll is given, and the tracker it answers is the one drawn"

    /// Status 6: the whole document refused, since nothing of it fits beside the attributes.
    static func overBudget(_ note: String?, _ notes: [String], _ outcome: String) -> ToolReply {
        .refused("topo: the document " + (note ?? "is over the payload budget") + "; \(outcome)\n" + Self.notes(notes))
    }

    static func refused(_ error: Error) -> ToolReply {
        switch error as? ActivityRefusal {
        case .disabled: .denied(disabled)
        case .notOnScreen: .failed("topo: Topo is not on the screen, and a Live Activity starts only while it is; ask again with Topo in front\n")
        case .tooMany: .failed("topo: the system is showing as many Live Activities as it allows; end one first\n")
        case .tooLarge: .failed("topo: the system refused the activity as too large\n")
        case .other(let why): .failed("topo: the system would not start the activity: \(why)\n")
        case nil: .failed("topo: the system would not start the activity\n")
        }
    }

    static func why(_ state: ActivityDocument.State) -> String {
        if case .unreadable(let why) = state { return why }
        return "was read"
    }

    static func notes(_ notes: [String]) -> String {
        notes.isEmpty ? "" : notes.map { "note: \($0)\n" }.joined()
    }

    private static func lines(_ said: [String]) -> String { said.map { $0 + "\n" }.joined() }

    static func example(now: Date) -> String {
        examples(now: now).map { "\($0.label):\n\($0.json)" }.joined(separator: "\n")
    }

    static func examples(now: Date) -> [(label: String, json: String)] {
        let soon = ToolDates.write(now.addingTimeInterval(25 * 60), in: TimeZone(identifier: "UTC")!)
        let tracker = """
        {"version": 1, "tint": "primary", "until": "\(soon)",
         "tracker": {"title": "macOS update on buddybox",
                     "steps": [{"label": "Check for update", "state": "done", "note": "26.1 → 26.2 available"},
                               {"label": "Download", "state": "running"}, "Install and restart", "Verify versions"],
                     "current": 1, "eta": \(Int(now.timeIntervalSince1970) + 1500)}}
        """
        let polled = """
        {"version": 1, "poll": "https://pane.example.ts.net/decisions/progress/b36e250e", "until": "\(soon)"}
        """
        let timer = """
        {"version": 1, "until": "\(soon)", "families": {
          "lockScreen": {"kind": "hstack", "children": [
            {"kind": "glyph", "symbol": "cup.and.saucer.fill", "size": 28, "colour": "primary"},
            {"kind": "vstack", "alignment": "leading", "children": [
              {"kind": "text", "text": "Tea", "style": "headline"},
              {"kind": "text", "date": "\(soon)", "dateStyle": "timer", "style": "title2", "design": "rounded"}]},
            {"kind": "button", "id": "poured", "label": "Poured", "action": {"kind": "turn", "say": "the tea is poured"}}]},
          "islandExpanded": {"kind": "hstack", "children": [
            {"kind": "text", "text": "Tea", "date": "\(soon)", "dateStyle": "timer", "style": "title3"},
            {"kind": "button", "id": "poured", "label": "Poured", "action": {"kind": "turn", "say": "the tea is poured"}}]},
          "islandCompactLeading": {"kind": "glyph", "symbol": "cup.and.saucer.fill", "size": 14, "colour": "primary"},
          "islandCompactTrailing": {"kind": "text", "date": "\(soon)", "dateStyle": "timer", "style": "caption"},
          "islandMinimal": {"kind": "glyph", "symbol": "cup.and.saucer.fill", "size": 14, "colour": "primary"}}}
        """
        return [("a tracker given whole", tracker), ("a tracker polled from the pane", polled), ("a countdown with a button, which needs no update and makes no sound (topo timer sounds)", timer)]
    }
}
