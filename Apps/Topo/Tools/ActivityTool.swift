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
    /// The guest's home on the host, where a preview's pictures go.
    var home: @Sendable () -> URL = { GuestResident.homeDirectory }
    /// The appearance a preview draws the lock screen in when the call names none: the phone's own.
    var appearance: @MainActor @Sendable () -> PreviewSheet.Appearance = { .current }
    /// What a preview's pictures are drawn into, as `WidgetTool.canvas`, and with no default as it has none.
    var canvas: @MainActor @Sendable () -> PreviewSheet.Canvas
    /// This phone's screen and text size, which a preview is laid out at.
    var phone: @MainActor @Sendable () -> WidgetPreview.Phone = { .current }
    /// Awaited by a preview once its pictures are drawn and encoded, with the state they drew, before
    /// the login is judged and the files written: a test reads the state and ends the login there.
    var rendered: @MainActor @Sendable (ActivityState) async -> Void = { _ in }

    let name = "activity"
    let summary = "a Live Activity on the lock screen and in the Dynamic Island: a progress tracker, or a countdown with no sound (a timer that sounds is topo timer)"
    var usage: String {
        """
        topo activity                            every activity running: id, slot, started, until, what it draws
        topo activity start SLOT JSON            start one (prints its id; status 6 when part or all of the document was
                                                 refused, the output saying what was kept; 2 when none of it could be read)
        topo activity preview SLOT JSON [--appearance light|dark]
                                                 draw what start would send, one PNG a surface (the lock screen, the
                                                 island's three forms, the watch's Smart Stack), into \(PreviewFiles.guestHome)/\(PreviewFiles.folder),
                                                 and print each path with its caption and start's notes; nothing starts,
                                                 and it works with Topo not on the screen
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
                     \(Int(ActivityKeeper.interval.components.seconds)) s while Topo runs — in front or holding background time. A hub that is
                     the mind fetches it too, so it must answer the hub, and posts what changes, for a Topo that is
                     suspended: at once when it has posted for no activity in the last \(Int(ActivityWatcher.spacing / 60)) minutes, else when they
                     are up, and an end at once. iOS promises no wake to take a post, so steps may be missed, and the last one too.
                     With no hub it is fetched once at each background refresh, twice an hour at most and when iOS
                     chooses. An activity nothing has moved for a minute, or for \(Int(ActivityKeeper.staleAfterPost / 60)) after a hub's post that brought a tracker, reads "updated N ago";
          "families": a node tree per region, in topo widget's grammar: lockScreen, islandExpanded,
                     islandCompactLeading, islandCompactTrailing, islandMinimal, and small (the watch's Smart
                     Stack). A region without one draws the tracker, or Topo's mark; small without one draws
                     the tracker, else lockScreen, else the two compact regions side by side. Text with "date" and "dateStyle": "timer" counts by itself, with no
                     update, so a countdown needs none; a timer that sounds at zero is topo timer, not an activity;
          "until": ISO 8601, at most 12 h ahead: the activity is taken off then while Topo runs, or when iOS
                     next wakes Topo or it comes to the screen, and reads stale past it meanwhile;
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

        Previews: write the document, preview it, Read the PNGs to check the layout, and show the person the ones
        that matter in your reply as ![caption](path); change it and preview again, then start it with the same
        document when they say so. The lock screen is drawn in the phone's appearance unless --appearance names
        one, the island and the watch in dark, as they always are. Each caption names the surface, its size, what
        it is drawn from and what is approximate. The pictures go after \(Int(PreviewFiles.lasts / 86400)) days and at sign-out.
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
        case ("preview", 3):
            guard let login = Self.callLogin() else { return Self.noLogin }
            return await preview(slot: arguments[1], json: arguments[2], appearance: nil, login: login)
        case ("preview", 5) where arguments[3] == "--appearance":
            guard let named = PreviewSheet.Appearance(rawValue: arguments[4]) else {
                return .usage("topo: --appearance takes light or dark\n")
            }
            guard let login = Self.callLogin() else { return Self.noLogin }
            return await preview(slot: arguments[1], json: arguments[2], appearance: named, login: login)
        case ("update", 3):
            guard let login = Self.callLogin() else { return Self.noLogin }
            await parked()
            return await update(id: arguments[1], json: arguments[2], login: login)
        case ("end", let count) where (2...5).contains(count):
            guard let login = Self.callLogin() else { return Self.noLogin }
            await parked()
            return await end(Array(arguments.dropFirst()), login: login)
        default:
            return .usage("topo: activity takes nothing, start, preview, update, end, taps or example\n\n\(usage)\n")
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
    /// update with no `families` leaves the buttons and their revision standing.
    @MainActor
    private func keeping(_ state: ActivityState, of document: ActivityDocument, slot: String, starting: Bool = false) -> ActivityState? {
        guard starting || document.familiesGiven else { return state }
        var state = state
        let taps = state.layout.map(ActivityLayout.read)?.taps
        let revision: Int?
        do { revision = try store()?.writeButtons(taps, activity: slot, starting: starting) } catch { return nil }
        guard taps == nil || revision != nil else { return nil }
        if revision == nil || state.revision != revision { state.failed = nil }
        state.revision = revision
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
        let asked = ActivityState(document, tracker: tracker)
        let fitted = ActivityPayload.fit(asked, with: attributes)
        guard let state = fitted.state else {
            return .answered(Self.overBudget(fitted.note, notes, "nothing started"))
        }
        if let note = fitted.note { notes.append(note) }
        return .ready(Prepared(attributes: attributes, state: state, notes: notes, document: document, said: said))
    }

    // MARK: Previewing

    /// Draws what a start of `slot` with `json` would send, one picture a surface, and answers each
    /// picture's path with its caption and the notes a start would give. It asks nothing of the
    /// host or the keeper, so nothing starts and no slot is held; its only writes are the pictures,
    /// under the login the call carries, judged after the last await (`PreviewPictures.keep`).
    @MainActor
    private func preview(slot: String, json: String, appearance named: PreviewSheet.Appearance?, login: LoginLife.Epoch) async -> ToolReply {
        guard WidgetDocument.isSlot(slot) else {
            return .usage("topo: a slot is [a-z0-9-], at most 32 characters\n")
        }
        guard login.isCurrent else {
            return .failed("topo: the login has ended; nothing was drawn\n")
        }
        let now = now()
        let prepared: Prepared
        switch await prepare(slot: slot, json: json, login: login, started: Self.longest(now)) {
        case .answered(let reply): return reply
        case .ready(let ready): prepared = ready
        }
        let (tiles, advice) = ActivityPreview.tiles(prepared.state, slot: slot, on: phone(), appearance: named ?? appearance())
        let drawn = PreviewPictures.draw(tiles, on: canvas())
        await rendered(prepared.state)
        let paths: [String]
        switch await drawn.keep(slot: slot, at: now, under: home(), login: login) {
        case .kept(let made): paths = made
        case .answered(let reply): return reply
        }
        let lines = ["preview: \(slot): nothing was started; start with the same slot and document puts it live, or update ID with the document where the slot already has one"]
            + drawn.lines(paths) + drawn.missing + advice
        let said = lines.joined(separator: "\n") + "\n" + Self.notes(prepared.notes) + Self.lines(prepared.said)
            + PreviewPictures.closing.map { $0 + "\n" }.joined()
        return prepared.notes.isEmpty && drawn.undrawn.isEmpty ? .ok(said) : .refused(said)
    }

    /// A moment within a millisecond of `date` whose encoding is as long as any start's, so the
    /// payload budget a preview is judged by (`ActivityPayload.fit`) is never looser than the
    /// budget of the start that follows it.
    static func longest(_ date: Date) -> Date {
        (0..<64).map { date.addingTimeInterval(Double($0) * 1e-6) }
            .max { "\($0.timeIntervalSince1970)".count < "\($1.timeIntervalSince1970)".count } ?? date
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
            let polled = record.attributes.poll != nil, posted = ActivityPosting.current
            var tracker = document.tracker
            // A hub's post waited while Topo polled the source itself: what it read since stands.
            if posted, polled, let given = tracker, let card = record.state.card, given.updated < card.updated { tracker = nil }
            let asked = ActivityState(document, tracker: tracker, over: record.state)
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
            let updated = await host().update(id, keeper.notice(state, polled: polled, held: record.stale,
                                                                       // Only news from the source: a wake that carries nothing says nothing of it.
                                                                       posted: posted && reading.document.tracker != nil))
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
                let asked = ActivityState(document, tracker: document.tracker, over: record.state)
                let fitted = ActivityPayload.fit(asked, with: record.attributes)
                guard let fit = fitted.state else {
                    return Self.overBudget(fitted.note, notes, "nothing ended")
                }
                if let note = fitted.note { notes.append(note) }
                state = fit
            }
            if !record.ended { state = Self.shown(state ?? record.state, dismissal, now: now()) ?? state }
            // A sign-out that moved the epoch while this waited at the gate ends the activity next.
            guard epoch.isCurrent else { return .failed("topo: the login ended while the end waited; the sign-out ends it\n") }
            if let document = last?.document, let fit = state {
                guard let kept = keeping(fit, of: document, slot: record.attributes.slot) else {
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

    /// The last state with the `until` its dismissal leaves it, or nil where that is the one it has:
    /// a resume takes down what is past its `until`, an ended one included, and would take this one
    /// down before the dismissal asked for.
    static func shown(_ state: ActivityState, _ dismissal: ActivityDismissal, now: Date) -> ActivityState? {
        guard let until = state.until else { return nil }
        var state = state
        switch dismissal {
        case .at(let date) where until < date: state.until = date
        case .standard where until <= now: state.until = nil
        default: return nil
        }
        return state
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

    static func example(now: Date) -> String { ActivityExamples.text(now: now) }
    static func examples(now: Date) -> [(label: String, json: String)] { ActivityExamples.all(now: now) }
}
