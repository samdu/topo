import Foundation
import TopoCore
import TopoTools
import UIKit

/// The app's side of a tap on one of the mind's widgets or controls, set as `WidgetIntents.handler`
/// at launch so an intent the system launched the app for finds it.
@MainActor
final class WidgetTaps: WidgetTapHandler {
    let cues: WidgetCues
    let actions: WidgetActions
    /// The drain the last turn tap started, which may still be running when the intent returns;
    /// kept for a test to await.
    private(set) var draining: Task<Void, Never>?

    init(cues: WidgetCues, actions: WidgetActions) {
        self.cues = cues
        self.actions = actions
    }

    /// The intent returns once the cue is recorded and the app is coming forward: the drain, and
    /// the turn it sends, run on without holding the intent open.
    func cued(_ cue: SurfaceStore.Cue, recorded: Bool) async {
        Task { await cues.drain() }
    }

    func run(slot: String, control: String, revision: Int, turningOn: Bool?, unlocked: Bool, inFront: Bool) async -> TapOutcome {
        // A tap made again in front came through the system's unlock to get there.
        await actions.tap(slot: slot, control: control, revision: revision, turningOn: turningOn,
                          unlocked: unlocked || inFront, inFront: inFront)
    }

    func open(_ url: URL) async {
        await Self.openInFront(url)
    }

    /// Opens a `url` action's URL. One the system would not open (no app takes its scheme) is
    /// said in the log, without the URL.
    static func openInFront(_ url: URL) async {
        if await !UIApplication.shared.open(url) {
            TopoLog(.tools).notice("widget: the system did not open a tap's URL")
        }
    }

    /// A control's tap, as the slot's document at the tap's revision says: a turn's cue recorded
    /// (under a nonce minted here, once) and a drain of it started, then Topo in front; `open` in
    /// front; a `url` opened in front; a `run` or a `request` through `WidgetActions`, in the
    /// background, or in front first when a permission is to be asked for. A press that needs the
    /// phone unlocked (`ControlDocument.needsUnlock`) does nothing, records no cue and runs
    /// nothing, until it is pressed again in front. A slot holding no document is a
    /// signed-out phone's, whose tap opens Topo and records nothing; a tap on another revision is
    /// `WidgetActions`' to refuse, whatever either revision's action is.
    func controlTapped(slot: String, revision: Int, turningOn: Bool?, inFront: Bool = false) async -> TapOutcome {
        guard ControlSlot.kind(of: slot) != nil, let store = cues.store(),
              let reading = store.readControl(slot: slot), reading.readable else { return .foreground }
        let stored = ControlSlot.stored(slot)
        let document = reading.document
        guard document.revision == revision else {
            return await actions.tap(slot: stored, control: ControlSlot.control, revision: revision, turningOn: turningOn,
                                     unlocked: inFront, inFront: inFront)
        }
        // A press that needs unlock records and sends nothing before the system's unlock, whatever
        // its action: it comes forward first, which on a locked phone is the unlock, and is pressed
        // again there. A turn's cue, once recorded, is drained in the background and sent, so it
        // would go out before the unlock, and cancelling the unlock could not take it back.
        if document.needsUnlock && !inFront {
            return .again
        }
        switch document.action {
        case .turn:
            let cue = SurfaceStore.Cue(nonce: UUID().uuidString, slot: stored, id: ControlSlot.control, revision: revision,
                                       turningOn: turningOn, time: Date())
            guard (try? store.recordCue(cue)) == true else { return .foreground }
            draining = Task { await cues.drain() }
            return .foreground
        case .open:
            return .foreground
        case .url(let text):
            return URL(string: text).map(TapOutcome.open) ?? .foreground
        case .run, .request:
            // The only way to the system's unlock a control has is to come forward.
            return await actions.tap(slot: stored, control: ControlSlot.control, revision: revision, turningOn: turningOn,
                                     unlocked: inFront, inFront: inFront)
        }
    }
}

/// A slot's document as a tap reads it: a widget's control, or a control slot's own document,
/// chosen by the slot's store name (`ControlSlot.prefix`). This choice is the whole of what the
/// cues and the runs change for a control.
private struct Tapped {
    var revision: Int
    /// Whether the id names a control of the document; a widget's whole tap names none.
    var isControl: Bool
    var isToggle: Bool
    var on: Bool
    /// The call a tap makes, given the state a toggle is turning to.
    var argv: (Bool?) -> [String]?
    /// A control's request, given the state a toggle is turning to; nil when the action is no request.
    var request: (Bool?) -> ControlRequest.Form? = { _ in nil }
    /// A `url` action's URL; nil when the action is none.
    var url: URL? = nil
    /// Whether a tap runs only once the phone is unlocked.
    var unlock = false
    /// Whether a tap runs only with Topo in front (`WidgetAction.needsFront`).
    var front = false
    /// A turn's words, given the state a toggle is turning to; nil when the action is no turn.
    var turn: (Bool?) -> String?
    /// Asks for what shows the slot to be drawn again.
    var reload: @MainActor (SurfaceReloader) -> Void

    /// What a toggle's taps act on: its calls for on and for off. Two revisions of a slot with
    /// the same target act on the same device; a rewrite that changes it points the toggle at
    /// another.
    struct Target: Hashable {
        var on: [String]?
        var off: [String]?
        var requestOn: ControlRequest.Form?
        var requestOff: ControlRequest.Form?
    }
    var target: Target { Target(on: argv(true), off: argv(false), requestOn: request(true), requestOff: request(false)) }

    /// The tapped control `id` of the document in `slot`, as `read` or the store holds it now.
    @MainActor
    static func find(_ store: SurfaceStore, slot: String, id: String,
                     read: (SurfaceStore, String) -> WidgetDocument?) -> Tapped? {
        if let control = ControlSlot.slot(stored: slot) {
            guard id == ControlSlot.control, let document = store.readControl(slot: control)?.document else { return nil }
            return Tapped(revision: document.revision, isControl: true, isToggle: document.kind == .toggle, on: document.on,
                          argv: { document.argv(turningOn: $0) }, request: { document.request(turningOn: $0) },
                          url: Self.url(document.action), unlock: document.needsUnlock, front: document.action.needsFront,
                          turn: { document.turn(slot: control, turningOn: $0) },
                          reload: { $0.reloadControls(kind: document.kind.controlKind) })
        }
        // An activity's buttons are a widget's document under its own name (`ActivitySlot`).
        guard let document = read(store, slot) else { return nil }
        let reload: @MainActor (SurfaceReloader) -> Void = { reloadGone($0, slot: slot) }
        guard let control = document.controls[id] else {
            return Tapped(revision: document.revision, isControl: false, isToggle: false, on: false, argv: { _ in nil },
                          turn: { _ in document.turn(slot: slot, control: id, turningOn: nil) }, reload: reload)
        }
        return Tapped(revision: document.revision, isControl: true, isToggle: control.kind == .toggle, on: control.on,
                      argv: { control.argv(turningOn: $0) }, request: { control.request(turningOn: $0) },
                      url: Self.url(control.action), unlock: control.unlock || control.action.unlockReason != nil,
                      front: control.action.needsFront,
                      turn: { document.turn(slot: slot, control: id, turningOn: $0) }, reload: reload)
    }

    static func url(_ action: WidgetAction) -> URL? {
        guard case .url(let text) = action else { return nil }
        return URL(string: text)
    }

    /// What a slot that holds nothing now shows is drawn again. An activity is drawn from its own
    /// state, which no reload reads (`WidgetActions.redraw`).
    @MainActor
    static func reloadGone(_ reloader: SurfaceReloader, slot: String) {
        if let control = ControlSlot.slot(stored: slot), let kind = ControlSlot.kind(of: control) {
            reloader.reloadControls(kind: kind.controlKind)
        } else if ActivitySlot.slot(stored: slot) == nil {
            reloader.reload()
        }
    }
}

/// The cues a `turn` control's tap recorded in the app group, put on the harness's line — the
/// row's one path to the outbox — each under the nonce the intent minted with it. A record goes
/// only once its nonce is on the line or in the log, and `Harness.willSend(_:nonce:)` does
/// nothing for a nonce already there, so a drain run twice (before a removal, after a crash) is
/// one turn. A harness that has not read the log reads it first, since before it the harness
/// cannot know what the log holds. The words are the slot's document's, but for
/// an activity's tap, whose cue kept them (`SurfaceStore.Cue.words`).
@MainActor
final class WidgetCues {
    let harness: Harness
    let store: @MainActor () -> SurfaceStore?
    let reloader: SurfaceReloader
    /// The slot's record owed the toggle's state (slot, control), laid on the record as it is:
    /// a toggle's state is part of its document, and the slot is the person's, whoever wrote it.
    let changed: @MainActor (String, String) -> Void
    /// Opens a `url` action's URL.
    let opener: @MainActor (URL) async -> Void

    init(harness: Harness, store: @escaping @MainActor () -> SurfaceStore? = { SurfaceStore.shared() },
         reloader: SurfaceReloader = .shared,
         changed: @escaping @MainActor (String, String) -> Void = { SurfaceSync.shared.toggled(slot: $0, control: $1) },
         opener: @escaping @MainActor (URL) async -> Void = { await WidgetTaps.openInFront($0) }) {
        self.harness = harness
        self.store = store
        self.reloader = reloader
        self.changed = changed
        self.opener = opener
    }

    /// A `topo://` URL a widget handed on, which any page may open too. One naming a Live
    /// Activity's buttons (`ActivitySlot`) does nothing: their taps come by an intent alone.
    ///
    /// `topo://open?…` opens the address the store's document holds for the control it names, at
    /// its revision, and nothing otherwise; an address of Topo's own scheme is not followed, since
    /// it could name itself.
    ///
    /// `topo://cue?…`, which a `link` hands on in place of an intent, is recorded as the intent
    /// records its cue, then drained, if it names a turn of a document the store holds now at its
    /// revision. One opened signed out, when the store holds nothing, is not kept for the next
    /// login's drain.
    func open(_ url: URL) async {
        if let slot = WidgetURL.opened(from: url)?.slot ?? WidgetURL.cue(from: url)?.slot, ActivitySlot.slot(stored: slot) != nil {
            TopoLog(.tools).notice("widget: a URL naming a Live Activity's button did nothing")
            return
        }
        if let named = WidgetURL.opened(from: url) {
            guard let document = store()?.read(slot: named.slot)?.document, document.revision == named.revision,
                  let target = document.url(control: named.control), target.scheme?.lowercased() != WidgetURL.scheme else {
                // Drawn from a layout since replaced, perhaps: the widgets are drawn again. The log
                // says so without the slot or the control, which any page could have written.
                TopoLog(.tools).notice("widget: a tap's URL opened nothing: no url action to follow at that slot, control and revision")
                reloader.reload()
                return
            }
            await opener(target)
            return
        }
        guard let cue = WidgetURL.cue(from: url), let store = store(),
              let document = store.read(slot: cue.slot)?.document, document.revision == cue.revision,
              document.turn(slot: cue.slot, control: cue.id, turningOn: cue.turningOn) != nil else { return }
        try? store.appendCue(cue)
        await drain()
    }

    /// Puts every cue on the harness's line and sends it. A harness that has not read the log —
    /// the app launched in the background for the intent, with no screen to have read it — reads
    /// it first, since only then does it know which nonces the log already holds; a read that
    /// fails leaves the cues for the next drain.
    func drain() async {
        guard let store = store() else { return }
        if !harness.hasRead {
            guard !store.cues().isEmpty, await harness.refresh() else { return }
        }
        var queued = false
        for cue in store.cues() {
            func record(_ status: String) {
                try? store.appendTap(SurfaceStore.Tap(time: cue.time, slot: cue.slot, id: cue.id, revision: cue.revision,
                                                     kind: "turn", status: status))
            }
            // An activity's was judged as it was tapped, and its words kept then. A login's end takes
            // the cues with the documents; one of an earlier login found here all the same is dropped below.
            if let words = cue.words, ActivitySlot.slot(stored: cue.slot) != nil, !store.isEarlierLogin(cue.revision) {
                guard harness.willSend(words, nonce: cue.nonce) else { continue }
                record("cued")
                try? store.removeCue(nonce: cue.nonce)
                queued = true
                continue
            }
            // The words are the document's at the revision the tap was drawn from, the app's
            // default included: a tap on an old timeline, or on a control the document does not
            // hold as a turn, sends nothing.
            // A cue outlives no layout: one whose slot holds no document at its revision (a
            // sign-out, an earlier login's, a slot written anew) is dropped with no record, the
            // rule the intent keeps it by (`SurfaceStore.recordCue`).
            guard let tapped = Tapped.find(store, slot: cue.slot, id: cue.id, read: { $0.read(slot: $1)?.document }),
                  tapped.revision == cue.revision else {
                try? store.removeCue(nonce: cue.nonce)
                Tapped.reloadGone(reloader, slot: cue.slot)
                continue
            }
            guard tapped.turn(nil) != nil else {
                record(String(ToolReply.refused))
                try? store.removeCue(nonce: cue.nonce)
                continue
            }
            // A toggle's new state is resolved once and written into the cue before the toggle
            // is set to it, so a drain after a crash anywhere here sets and says the same state;
            // a cue already sent sets nothing. A widget's toggle turns to the opposite of its
            // stored state; a control's to the state the person asked for, which Control Center
            // has already drawn.
            var turningOn: Bool?
            let sent = harness.said(cue.nonce) || harness.owed.contains { $0.nonce == cue.nonce }
            if !sent, tapped.isToggle {
                let asked = ControlSlot.slot(stored: cue.slot) == nil ? nil : cue.turningOn
                let resolved = cue.resolved ?? asked ?? !tapped.on
                do {
                    if cue.resolved == nil { try store.resolveCue(nonce: cue.nonce, resolved) }
                    // Owed before the write, in this job, so no pass reads the slot between them.
                    if ControlSlot.slot(stored: cue.slot) == nil { changed(cue.slot, cue.id) }
                    try store.setOn(resolved, slot: cue.slot, control: cue.id, revision: cue.revision)
                } catch {
                    continue
                }
                turningOn = resolved
                tapped.reload(reloader)
            }
            guard let words = tapped.turn(turningOn), harness.willSend(words, nonce: cue.nonce) else { continue }
            record("cued")
            try? store.removeCue(nonce: cue.nonce)
            queued = true
        }
        if queued { await harness.retry() }
    }
}

/// A `run` control's tap: the revision judged, the call checked again (`WidgetAction.refusal`)
/// and, when the control needs the phone unlocked, run only for a tap that came through the
/// system's unlock; then run through `ToolService.bounded` over the widgets' own tool table — the
/// guest's tools, the same bound, cancellation and permission broker, with `home` setting a lock's
/// or a door's target, or running a scene that sets one, only for a tap that came unlocked — and
/// its status, never its words, written to `taps.jsonl`. A tap in the background asks for no
/// permission (`PermissionBroker.unasked`): a call that needs one never asked for does nothing,
/// and the tap is made again with Topo in front. A control slot's run is the same, read from its
/// `ControlDocument` and reloading its control kind; a `request` takes the same path up to the
/// call, where `ControlRequest.perform` takes the place of the tool table, and records its status
/// with the HTTP code. A `url` records nothing and is answered for the intent to open in front.
@MainActor
final class WidgetActions {
    /// The table a tap that has not come through the system's unlock runs on, whose `home`
    /// refuses a lock's and a door's target (`table(_:)`).
    let table: ToolTable
    /// The table an unlocked tap runs on: the guest's tools as they are.
    let unlockedTable: ToolTable
    /// Asks for local network access to a request's host at the next foreground, when it was
    /// never asked: a request in the background while it is undetermined is denied unasked.
    let askLocal: @MainActor (URL) -> Void
    let store: @MainActor () -> SurfaceStore?
    let reloader: SurfaceReloader
    let bound: Duration
    /// Makes a control's request (`ControlRequest.perform`); a suite hands one of its own secrets.
    let perform: @Sendable (ControlRequest.Form) async -> ControlRequest.Answer
    /// The slot's document as the tap finds it: the store's, read through the reader. A suite
    /// hands one the reader would not keep, to hold the tap's own checks.
    let read: @MainActor (SurfaceStore, String) -> WidgetDocument?
    /// The slot's record owed the toggle's state (slot, control), laid on the record as it is.
    let changed: @MainActor (String, String) -> Void
    /// Marks the buttons whose last tap failed on the Live Activity in a slot, which a reload does
    /// not draw again: awaited by the tap, since the process may be suspended once its intent ends.
    let redraw: @MainActor (String) async -> Void
    /// The login a run is made under: what its call carries, as a call from the guest carries its
    /// launch's (`ToolCall.context`), so a button can run a tool that asks for one.
    private let login: LoginLife
    /// Each control's last run, which its next waits on, so a control's effects land in the
    /// order its taps were handled.
    private var chains: [String: Task<Bool, Never>] = [:]
    /// Every run in flight, the ones a chain waits behind included, which a sign-out cancels.
    private var running: [UUID: Task<Bool, Never>] = [:]
    /// Each toggle's state as its device took it last while its runs are chained, kept per target,
    /// since a rewrite can point the toggle at another device: the last run that succeeded on it,
    /// whatever revision drew it, or the mind's word about it since (`confirm`).
    private var settled: [String: [Tapped.Target: Bool]] = [:]
    /// Each toggle's stored state at a revision before that revision's first tap: what a failure
    /// goes back to when no run has taken.
    private var baseline: [String: Bool] = [:]
    /// Each tap's number, and each control's latest, so a failed run knows whether a later tap
    /// stands to settle the toggle.
    private var sequence = 0
    private var latest: [String: Int] = [:]

    init(table: ToolTable, unlocked: ToolTable? = nil, store: @escaping @MainActor () -> SurfaceStore? = { SurfaceStore.shared() },
         reloader: SurfaceReloader = .shared, bound: Duration = ToolService.defaultBound,
         perform: @escaping @Sendable (ControlRequest.Form) async -> ControlRequest.Answer = {
             await ControlRequest.perform($0, secrets: ControlSecrets())
         },
         read: @escaping @MainActor (SurfaceStore, String) -> WidgetDocument? = { $0.read(slot: $1)?.document },
         changed: @escaping @MainActor (String, String) -> Void = { SurfaceSync.shared.toggled(slot: $0, control: $1) },
         askLocal: @escaping @MainActor (URL) -> Void = { url in
             if LocalNetworkAccess.shared.state == .notAsked { LocalNetworkAccess.shared.ask(for: url) }
         },
         redraw: @escaping @MainActor (String) async -> Void = { slot in
             guard let store = SurfaceStore.shared() else { return }
             await ActivityKeeper.shared.mark(slot: slot) { store.failed(slot: ActivitySlot.stored(slot), revision: $0) }
         },
         login: LoginLife = .shared) {
        self.table = table
        self.unlockedTable = unlocked ?? table
        self.askLocal = askLocal
        self.store = store
        self.reloader = reloader
        self.bound = bound
        self.perform = perform
        self.read = read
        self.changed = changed
        self.redraw = redraw
        self.login = login
        login.onEnd { [weak self] in self?.cancelAll() }
    }

    /// A sign-out: every run in flight is cancelled, so none takes its effect after the login
    /// has ended, and each one's record is dropped (`run`).
    func cancelAll() {
        running.values.forEach { $0.cancel() }
    }

    /// The mind has set a toggle's state itself (`topo control state`): while its runs are
    /// chained, a run failing after this puts the toggle back to what the mind said, not to what
    /// it was before.
    func confirm(_ on: Bool, slot: String, control id: String, revision: Int) {
        let key = "\(slot)/\(id)"
        // A state written at a stale revision wrote nothing, and settles nothing.
        guard chains[key] != nil, let store = store(),
              let current = Tapped.find(store, slot: slot, id: id, read: read), current.revision == revision else { return }
        settled[key, default: [:]][current.target] = on
    }

    /// The widgets' tool table for a tap not unlocked: the guest's tools, with `home` refusing a
    /// lock's and a door's target, and any scene that sets one (`HomeTool.widgetRefused`).
    static func table(_ tools: [any Tool]) -> ToolTable {
        ToolTable(tools.map { tool in
            guard var home = tool as? HomeTool else { return tool }
            home.refusing = HomeTool.widgetRefused
            return home
        })
    }

    /// A tap, as `tap` takes it, made in front and not unlocked: what a suite calls.
    func run(slot: String, control id: String, revision: Int, turningOn: Bool?, unlocked: Bool = false) async {
        _ = await tap(slot: slot, control: id, revision: revision, turningOn: turningOn, unlocked: unlocked, inFront: true)
    }

    /// A tap: `unlocked` when it came through the system's unlock, `inFront` when Topo is in front,
    /// where a permission can be asked for. Answers `again` when it is to be made again in front
    /// (it needs the phone unlocked, a permission asked for, or Topo in front to put something up
    /// on the screen, `WidgetAction.needsFront`), having done nothing, and `open`
    /// for a URL.
    func tap(slot: String, control id: String, revision: Int, turningOn: Bool?, unlocked: Bool, inFront: Bool) async -> TapOutcome {
        guard let store = store() else { return .background }
        let read = read
        func find() -> Tapped? { Tapped.find(store, slot: slot, id: id, read: read) }
        func reload() { Tapped.reloadGone(reloader, slot: slot) }
        func record(_ status: String, kind: String = "run", code: Int? = nil) {
            try? store.appendTap(SurfaceStore.Tap(time: Date(), slot: slot, id: id, revision: revision, kind: kind, status: status,
                                                  code: code))
            reload()
        }
        guard let tapped = find(), tapped.revision == revision, tapped.isControl else {
            // A tap drawn in an earlier login — a widget still showing after a sign-out — is
            // recorded nowhere, so nothing of it reaches the next login's taps.
            if store.isEarlierLogin(revision) { reload(); return .background }
            record("stale")
            return .background
        }
        // A URL opens with Topo in front, which on a locked phone asks for unlock by itself.
        if let url = tapped.url { return .open(url) }
        // The kept copy was read through the reader, which takes a call that is none back to
        // `open`; it is checked again here all the same. A request was judged by the same reader.
        let isRequest = tapped.request(nil) != nil
        guard isRequest || (tapped.argv(true).map({ WidgetAction.refusal($0) == nil }) == true
                            && tapped.argv(false).map({ WidgetAction.refusal($0) == nil }) == true) else {
            record(String(ToolReply.refused))
            return .background
        }
        // Nothing is flipped or run before the system's unlock: the tap is made again once it has
        // come through it, and a control's drawn state is read again meanwhile.
        // Nor is a call that puts something up on the screen run in the background, where nothing
        // can show: the tap is made again with Topo in front, which runs it.
        if (tapped.unlock && !unlocked) || (tapped.front && !inFront) {
            tapped.reload(reloader)
            return .again
        }
        // A widget's toggle turns to the opposite of its stored state, flipped as the tap is
        // handled, not of the state the tapped entry drew; a control's to the state the person
        // asked for. The last tap's run settles it at the state the device took last.
        let key = "\(slot)/\(id)"
        let state = "\(key)/\(revision)"
        var was: Bool?
        var now: Bool?
        if tapped.isToggle {
            let control = ControlSlot.slot(stored: slot)
            let stored: Bool?
            // A widget slot's record is owed before the write, in this job, so no pass reads the
            // slot between them; a control's slot has no record.
            if control == nil { changed(slot, id) }
            do {
                if let control {
                    stored = try store.setControl(turningOn, slot: control, revision: revision)
                } else {
                    stored = try store.flip(slot: slot, control: id, revision: revision)
                }
            } catch {
                record("stale")
                return .background
            }
            guard let stored else { record("stale"); return .background }
            was = stored
            now = (control == nil ? nil : turningOn) ?? !stored
            // The state before the first tap at this revision, whatever chain an older revision's
            // tap left running.
            if baseline[state] == nil { baseline[state] = stored }
        }
        let argv = tapped.argv(now)
        let form = tapped.request(now)
        let target = tapped.target
        guard argv != nil || form != nil else { record(String(ToolReply.refused)); return .background }
        // After the control's last run, whatever it answered, so two quick taps' writes land in
        // the order they were flipped and a failed one holds up none after it.
        // Numbered only once the tap has a run, so a tap refused above never stands as the latest.
        sequence += 1
        let tap = sequence
        latest[key] = tap
        let previous = chains[key]
        let (table, bound, perform, askLocal) = (unlocked ? unlockedTable : table, bound, perform, askLocal)
        // In the background no permission is asked for: one never asked makes the call do nothing,
        // and the tap is made again in front.
        let unasked = inFront ? nil : Unasked()
        // The revision found above is this login's, since its end takes every document away.
        let epoch = login.epoch
        let task = Task { @MainActor () -> Bool in
            _ = await previous?.value
            let status: Int32
            var code: Int?
            if let form {
                let answer = await perform(form)
                (status, code) = (answer.status, answer.code)
                if let url = URL(string: form.url), LocalNetworkAccess.mayBeLocal(url) { askLocal(url) }
            } else {
                status = await PermissionBroker.$unasked.withValue(unasked) {
                    await ToolCall.$context.withValue(epoch) {
                        await ToolService.bounded(argv ?? [], table: table, until: .now + bound, bound: bound).status
                    }
                }
            }
            let deferred = unasked?.isEmpty == false
            // A run that outlived its slot's document — a sign-out cleared it — writes nothing, so
            // the next login sees no tap of this one's controls.
            guard !Task.isCancelled, let current = find() else { return false }
            // The runs end in the taps' order, so the device is in the state of the last one that
            // took, whatever revision drew it, or the mind's word since. Only the last tap writes
            // the toggle, at the revision the slot holds now, since a later tap drew its own state
            // and its run settles it: at that state, or, when no run has taken, at the state before
            // its revision's first tap — and a slot written anew since, with nothing taken, keeps
            // the state the rewrite gave it.
            // A success settles the target the tap's document named, which is the device the run
            // touched; the slot draws what its own target took, so a rewrite that points the
            // toggle at another device draws nothing of the old one's.
            if let was, let now {
                if status == 0 { settled[key, default: [:]][target] = now }
                if latest[key] == tap {
                    let own = current.revision == revision ? baseline[state] ?? was : nil
                    if let on = settled[key]?[current.target] ?? own {
                        if ControlSlot.slot(stored: slot) == nil { changed(slot, id) }
                        try? store.setOn(on, slot: slot, control: id, revision: current.revision)
                    }
                }
            }
            // A slot written anew since keeps no tap of the revision it replaced; a call that waits
            // on a permission is recorded when it is made again in front.
            guard current.revision == revision, !deferred else { reload(); return deferred }
            record(String(status), kind: form == nil ? "run" : "request", code: code)
            return false
        }
        chains[key] = task
        let token = UUID()
        running[token] = task
        let again = await task.value
        running[token] = nil
        if chains[key] == task {
            chains[key] = nil
            settled[key] = nil
            baseline = baseline.filter { !$0.key.hasPrefix(key + "/") }
            latest[key] = nil
        }
        if let activity = ActivitySlot.slot(stored: slot) { await redraw(activity) }
        return again ? .again : .background
    }
}
