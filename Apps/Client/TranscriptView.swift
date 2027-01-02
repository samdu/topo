import SwiftUI
import TopoCore

/// The transcript, read-only, on whatever screen it is given. The phone, the
/// watch and the TV all show the same turns in the same order; what changes
/// between them is the `Look` each platform defaults to.
struct TranscriptView: View {
    let turns: [Turn]
    /// The reply being written, drawn as the newest turn: apart from the log's, so that a piece of
    /// text arriving leaves the log's rows alone (`LogRows`).
    var writing: Turn?
    var notice: String?
    /// What holding a turn offers. The default offers nothing, which is what a screen with no
    /// voice behind it — the watch, the television — shows.
    var replay = Replay()
    /// What holding one of the person's own turns offers beyond copy. The default offers
    /// nothing, which is what a screen with no draft to put the words back into shows.
    var actions = TurnActions()
    /// The person's next turn, drawn at the end of the transcript while the glass under it has
    /// no field for it, so it wraps as the turn it is about to become. Nil on a screen with
    /// nothing to write with — the watch, the television — and the row is then never
    /// drawn.
    var draft: Draft?
    /// Turns on their way that the row is not holding: said before its own, and said after it.
    /// Each is drawn as the row draws a turn on its way, with its margin, until the log has it
    /// and it is a turn.
    var queued: (before: [QueuedTurn], after: [QueuedTurn]) = ([], [])
    /// What the margin beside a queued turn does when pressed. The default does nothing, and its
    /// controls are then not drawn.
    var line = LineActions()
    /// The person's turns whose reply has stopped (`Harness.repliesStopped`), drawn failed with
    /// `line.askAgain` in their margin.
    var stopped: Set<TurnRef> = []
    /// The guest's reply to the turn the row holds, as far as it is written, while that turn is
    /// not in the log: drawn under the row, as the reply to a queued turn is under its words.
    var answer: Turn?
    /// The code block the voice has just reached (`Speaker.cue`): scrolled into view, and drawn
    /// pulsing by the reply it is in. Nil on a screen with no voice.
    var cue: CodeBlockCue?
    /// What the guest did before each reply, by the nonce of the person's turn it answers
    /// (`TurnWork`): drawn under that turn. Empty on a screen that ran no turn.
    var work: [String: [WorkStep]] = [:]
    /// The nonce of the turn the guest is answering now, whose row is live.
    var liveWork: String?
    /// The nonce of the turn the reply being written answers (`TurnWork.latest`), which stays drawn
    /// as written after the turn ends until the log has it: its steps stay between its words.
    var writingWork: String?
    /// What is open of the rows, held across the reply being drawn again (`TurnWork.opened`).
    var workOpened: WorkOpened?
    /// Asks for a hub's call in full as its line opens, by the turn's nonce and the call's id.
    var askStep: (@MainActor (_ nonce: String, _ id: String) -> Void)?
    /// The nonce of the turn the row holds, whose work is drawn between the row and its answer
    /// until the log has the turn (`rowWork`).
    var rowNonce: String?
    /// How many times the way back to the newest turn has been pressed (`JumpToLatest`): each
    /// press scrolls to whatever is drawn last, as a turn landing does.
    var jumps = 0
    /// Whether a control that sends a turn again stands over the pane, in the inset the turns
    /// scroll behind: one that comes while the reader is at the end takes the end up with it.
    var lineStands = false

    /// The row's turn whose work is drawn between the row and its answer: none once a turn of the
    /// log carries its nonce, whose own work row is drawn under it instead, so a turn's work is
    /// drawn once.
    var rowWork: String? {
        guard !layouts.holds(rowNonce, in: turns) else { return nil }
        return rowNonce
    }
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The turns whose rows the lazy stack has made, which a code block can be scrolled to by its
    /// own place, and the block waiting on its row to be made; a reference, so a row coming and
    /// going redraws nothing.
    @State var made = MadeRows()
    /// How many times the scroll view has been made again (`drawAgain`).
    @State private var rebuilt = 0
    /// How tall the scroll view is, which is how far past the last turn a tap still lowers the
    /// keyboard.
    @State private var height: CGFloat = 0

    /// The replies' layouts as last worked out; a reference, so keeping one redraws nothing.
    @State private var layouts = KeptLayouts()

    @MainActor final class MadeRows {
        var turns: Set<TurnRef> = []
        var pending: CodeBlockCue.Place?
        #if os(iOS)
        /// Where the reader is, which only a scroll changes: a layout moves the rows under them.
        var place = ReaderPlace.end
        /// Where each made row is on what is seen of the transcript, and how much of that there is.
        var frames: [AnyHashable: CGRect] = [:]
        /// The rows made, and where the lazy stack ends on what is seen.
        var drawn: [AnyHashable: RowMark] = [:]
        var stackBottom: CGFloat = 0
        var last: AnyHashable?
        var seen = ReaderPlace.Seen(size: .zero, content: 0, below: 0)
        var phase = ScrollPhase.idle
        /// The row the scroll view keeps at the top (`TopRowStays`): none after a scroll that is not a
        /// finger's, which it would undo at the next layout.
        let top = TopRow()
        /// Puts the reader back, for as long after a layout at another size as rows are being measured.
        var settle: (() -> Void)?
        var settling: Task<Void, Never>?
        private var asked = false
        /// When the transcript asked for an animated scroll to its end, until one stops, which is taken for
        /// it however late that is, or a finger or the voice takes the reader elsewhere.
        var askedToEnd = Date.distantPast
        /// When the voice last reached a block, which it takes the reader to: where that is, is known once
        /// the scroll to it stops.
        var cued = Date.distantPast
        /// How many times it has been drawn again, ever and since the reader was last where they are
        /// (`drawAgain`), and whether the scroll view appearing is one that was.
        var redraws = 0
        var redrawsInVain = 0
        var isRedrawn = false

        /// After the pass that is measuring them, which one of the calls in it stands for.
        func measured() {
            guard !asked, settle != nil else { return }
            asked = true
            DispatchQueue.main.async { self.asked = false; self.settle?() }
        }

        /// Whether the lazy stack is on the screen, or the screen is past the end, with no row made: at
        /// times it stops making them as its width changes. The scroll view then says it is at its end,
        /// and no scroll brings them back.
        var isBlank: Bool { !drawn.values.contains(where: \.isInStack) && (stackBottom > 0 || seen.below < -ReaderPlace.near) }

        /// Whether the lazy stack's last row is where the stack ends, for a stack whose end is seen. The
        /// scroll view can be at its end with that row elsewhere, or with room under it.
        var endsAtItsLastRow: Bool {
            guard stackBottom > 0, let last else { return true }
            return drawn[last] != nil && frames[last].map { abs($0.maxY - stackBottom) < ReaderPlace.near } ?? false
        }

        /// Whether what is seen is where the reader is.
        var isBack: Bool {
            guard !isBlank else { return false }
            return switch place {
            case .end: seen.content <= seen.size.height || abs(seen.below) < ReaderPlace.near && endsAtItsLastRow
            case .row(let id, let down): frames[id].map { ReaderPlace.anchor(down: down, frame: $0, edges: edges(id), seen: seen.size.height) == nil } ?? false
            }
        }

        /// Where the blocks of a row start and end, down the row.
        func edges(_ id: AnyHashable) -> [CGFloat] { drawn[id]?.edges ?? [] }

        func look() { place = .of(frames, edges: edges, seen: seen) ?? place }

        /// What is seen has changed under a finger, or as its scroll runs on. Only the scroll moves the
        /// reader, and not the end going further down as words come there.
        func moved(from was: ReaderPlace.Seen) { if abs(seen.top - was.top) > 0.5 { look() } }

        /// Whether the system has taken a reader at the end to the top, at a tap on the status bar, which it
        /// says nothing of but where the scroll view is. Nothing of the app's goes there.
        func wentToTop(from was: ReaderPlace.Seen) -> Bool {
            place == .end && phase == .idle && settle == nil && seen.content > seen.size.height && seen.top < 1 && was.top >= 1
        }

        /// After a finger's scroll has stopped: whether the reader is to be put back. One it left at the
        /// end is there still, and words that came under it are caught up with.
        func stopped() -> Bool {
            guard place == .end else { look(); return false }
            return seen.below >= ReaderPlace.near
        }

        /// Whether a finger is on the transcript, or its scroll still running.
        var isInHand: Bool { [.tracking, .interacting, .decelerating].contains(phase) }

        /// Whether the end takes the reader with it as it goes further down: one who is there, with no
        /// finger on the transcript, and not on the way to a block the voice has reached.
        var followsEnd: Bool {
            place == .end && !isInHand && Date.now.timeIntervalSince(cued) > 1
        }
        #endif
    }

    var body: some View {
        let drawing = self.drawing(laid)
        return ScrollViewReader { proxy in
            scrolled(drawing)
            #if os(iOS)
            .onScrollGeometryChange(for: ReaderPlace.Seen.self) { .init($0) } action: { was, now in
                made.seen = now
                if now.size != was.size {
                    if made.place == .end || now.size.width != was.size.width {
                        keep(proxy)
                    } else {
                        // Their turn is where it was, and the line is not.
                        DispatchQueue.main.async { if made.settle == nil { made.look() } }
                    }
                } else if made.isInHand {
                    (made.settle, made.askedToEnd, made.redrawsInVain) = (nil, .distantPast, 0)
                    made.moved(from: was)
                } else if made.wentToTop(from: was) {
                    made.look()
                }
                made.measured()
            }
            .onScrollPhaseChange { was, now in
                made.phase = now
                guard now == .idle else { return }
                let toEnd = was == .animating && made.askedToEnd != .distantPast
                made.askedToEnd = .distantPast
                if toEnd {
                    // It can stop short, by the heights guessed for rows not made.
                    if made.seen.below >= ReaderPlace.near { DispatchQueue.main.async { put(proxy) } }
                } else if was == .animating {
                    // The system animates its own layouts, a turn of the device with the keyboard up,
                    // and those take nobody anywhere: after the pass, which says whether it was one.
                    DispatchQueue.main.async { if made.settle == nil { made.look() } }
                } else if made.stopped() {
                    DispatchQueue.main.async { put(proxy) }
                }
            }
            // The control takes its room from the inset, which moves no turn, so the last would be
            // behind it. After the pass that lays it out; a reader further up is left there.
            .onChange(of: lineStands) { _, stands in
                guard stands, made.place == .end else { return }
                DispatchQueue.main.async { scroll(proxy, animated: false) }
            }
            .onChange(of: unsaved) { was, now in landed(was, now, proxy) }
            #endif
            #if os(iOS)
            // The log's beginning moves while a new phone's history is still arriving: the rows that
            // come or go above keep the scroll's offset and not the reader's place.
            .onChange(of: turns.first?.ref) { was, _ in if was != nil { keep(proxy) } }
            #endif
            .onAppear {
                #if os(iOS)
                // Drawn again under a reader further up.
                let isRedrawn = made.isRedrawn
                made.isRedrawn = false
                if isRedrawn, made.place != .end { return put(proxy) }
                // What is after the lazy stack, words in the draft's row, is aimed at by the heights
                // guessed for the rows before it, and a scroll to it stops short: so the stack's last
                // row is brought in first, and the end is then beside it.
                if let lastRow, end != lastRow {
                    made.place = .end
                    proxy.scrollTo(lastRow, anchor: .bottom)
                    DispatchQueue.main.async { scroll(proxy, animated: false) }
                    return
                }
                #endif
                scroll(proxy, animated: false)
            }
            .onChange(of: newest?.ref) { _, _ in if isAtEnd { scroll(proxy, animated: true) } }
            // The row appearing, and each line it grows by, keep it where the newest turn was.
            .onChange(of: draft?.drawer) { _, _ in if followsDraft { scroll(proxy, animated: true) } }
            // Only while the row draws them: words typed in the pane's field move nothing here,
            // so someone scrolled back to read an older turn while writing is left reading it.
            .onChange(of: draft?.followed) { _, _ in if followsDraft { scroll(proxy, animated: true) } }
            // Words said are in the row already, and sending them changes nothing else of it.
            .onChange(of: draft?.state == .inFlight) { _, sent in if sent { scroll(proxy, animated: true) } }
            // Words said here while the row holds others. One that has landed only leaves the line.
            .onChange(of: (queued.before + queued.after).map(\.id)) { was, now in
                if isAtEnd || !Set(now).isSubset(of: was) { scroll(proxy, animated: true) }
            }
            // A reply the guest wrote ahead of iCloud arrives under words already drawn.
            .onChange(of: end) { _, _ in if isAtEnd { scroll(proxy, animated: true) } }
            .onChange(of: growing) { _, _ in follow(proxy) }
            // The way back pressed: to the end, at once where motion is reduced.
            .onChange(of: jumps) { _, _ in scroll(proxy, animated: JumpToLatest.moves(reduceMotion: reduceMotion)) }
            // A block the voice reaches is brought into view, by as little as shows it whole: one
            // already on the screen does not move. A block inside a row the lazy stack has not
            // made has no place to be scrolled to yet, so its row is brought in first, and the
            // block once it says it has been made — however tall the row, and wherever in it.
            .onChange(of: cue?.serial) { _, _ in
                guard let cue else { return }
                #if os(iOS)
                (made.top.id, made.settle, made.cued, made.askedToEnd) = (nil, nil, .now, .distantPast)
                #endif
                guard made.turns.contains(cue.reply) else {
                    made.pending = cue.place
                    proxy.scrollTo(cue.reply, anchor: nil)
                    looked()
                    return
                }
                made.pending = nil
                #if os(iOS)
                made.askedToEnd = .distantPast
                #endif
                withAnimation { proxy.scrollTo(cue.place, anchor: nil) }
            }
            .environment(\.codeBlockAppeared) { place in
                guard made.pending == place else { return }
                made.pending = nil
                // Made in this pass, laid out by the next. Not animated: the stack is still measuring
                // the rows around it, and a re-layout during an animated scroll puts the transcript
                // back where the scroll to the row left it, with the block off the screen again.
                DispatchQueue.main.async { proxy.scrollTo(place, anchor: nil); looked() }
            }
            // The chat is drawn before the log is read. The scroll view the log's turns arrive in is
            // a new one, which opens at their end: a scroll to the end of an old one is aimed by the
            // heights the lazy stack guesses for rows it has not made, and can stop short.
            .id([newest == nil ? 0 : 1, rebuilt])
        }
    }

    /// The turns in their scroll view, before anything moves it. Apart from `body`, whose one
    /// expression is otherwise too long for the compiler to check.
    private func scrolled(_ drawing: RowDrawing) -> some View {
        ScrollView {
            // The draft's row is outside the lazy stack, so it is always made: over a
            // transcript taller than the screen, a row inside a lazy stack scrolled to it
            // loads, grows the stack, is scrolled out, unloads and shrinks it again inside
            // one layout pass, which never ends and freezes the app.
            VStack(alignment: .leading, spacing: look.transcript.spacing) {
                LazyVStack(alignment: .leading, spacing: look.transcript.spacing) {
                    if let notice {
                        Text(notice)
                            .font(look.transcript.noticeFont)
                            .foregroundStyle(look.transcript.caption)
                            .mascotObstacle()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    LogRows(log: layouts.log(logKey(drawing.laid), drawing))
                    ForEach(writing.map { [Row(kind: .turn($0), id: AnyHashable($0.ref))] } ?? []) { row in
                        VStack(alignment: .leading, spacing: 0) { drawing.drawn(row) }.placed(row.id, in: made)
                    }
                }
                #if os(iOS)
                .scrollTargetLayout()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { made.stackBottom = $0 }
                #endif
                ForEach(queued.before) { queued($0, drawing) }
                if let draft, draft.drawer == .row {
                    DraftRow(draft: draft).placed(Self.draftID, in: made, inStack: false).id(Self.draftID)
                }
                if let rowWork { drawing.workRow(rowWork).placed(Self.workID(rowWork), in: made, inStack: false) }
                if let answer { TurnRow(turn: answer, replay: replay, actions: actions, between: drawing.between(answer)).placed(answer.ref, in: made, inStack: false).id(answer.ref) }
                ForEach(queued.after) { queued($0, drawing) }
            }
            .padding(.horizontal, look.transcript.horizontalPadding)
            .padding(.vertical, look.transcript.spacing)
            .frame(maxWidth: look.transcript.maximumLineWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            #if os(iOS)
            .background(alignment: .top) { lowering }
            #endif
        }
        #if os(iOS)
        .modifier(TopRowStays(top: made.top, made: made))
        // A drag down the transcript takes the keyboard down with the finger.
        .scrollDismissesKeyboard(.interactively)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        #endif
        // Where Topo may stand, on a screen that draws him: the frame the turns scroll in.
        .mascotVisible()
    }

    /// The newest turn drawn in the lazy stack.
    private var newest: Turn? { writing ?? turns.last }

    /// One row of the lazy stack, known by what the transcript scrolls to it by.
    fileprivate struct Row: Identifiable {
        enum Kind { case turn(Turn), work(nonce: String) }
        let kind: Kind
        let id: AnyHashable
    }

    /// What the log's rows are drawn from, with this pass's layouts.
    func logKey(_ laid: Laid) -> LogKey {
        let log = layouts.log(turns, work: work).layouts
        return LogKey(turns: turns, work: work,
                      leads: laid.layouts.filter { log[$0.key] == nil }.mapValues { .init(steps: $0.lead, cut: $0.cut) },
                      cue: cue, stopped: stopped, liveWork: liveWork, opened: workOpened.map { ObjectIdentifier($0) },
                      speaking: replay.speaking, canSpeak: replay.canSpeak, edits: actions.edit != nil,
                      asksAgain: line.askAgain != nil, asksSteps: askStep != nil)
    }

    func drawing(_ laid: Laid) -> RowDrawing {
        RowDrawing(laid: laid, work: work, liveWork: liveWork, workOpened: workOpened, askStep: askStep, replay: replay,
                   actions: actions, cue: cue, stopped: stopped, askAgain: line.askAgain, made: made)
    }

    /// The row being written, as the transcript scrolls to it.
    static let draftID = "draft"

    #if os(iOS)
    /// A tap on the transcript's own empty space puts the keyboard down. It is a view behind the
    /// turns and not a gesture on them, so a turn's words, its links and its held menu are no
    /// part of it: a tap that lands on any of them never reaches what is behind. It runs the
    /// scroll view's height past the last turn, which is the empty space a short chat has most
    /// of, without the content being any taller for it.
    @ViewBuilder private var lowering: some View {
        if let draft {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { draft.typing = false }
                .padding(.bottom, -height)
                .accessibilityHidden(true)
        }
    }
    #endif

    /// What the transcript scrolls to: whatever is drawn last. That is a turn on its way said
    /// after the row's, or the guest's reply to it; then the reply to the row's own words, then
    /// the row while it is shown, then a turn on its way said before it or its reply, then the
    /// newest turn — so a caption arriving with no keyboard is scrolled to like anything else,
    /// and neither a turn still owed below the row nor a reply the log does not hold yet is left
    /// under the fold. A person's turn with a work row under it ends at the row.
    var end: AnyHashable? {
        if let last = queued.after.last { return end(of: last) }
        if let answer { return AnyHashable(answer.ref) }
        if let row = workEnd(rowWork) { return row }
        if draft?.drawer == .row { return AnyHashable(Self.draftID) }
        if let last = queued.before.last { return end(of: last) }
        return lastRow
    }

    /// The lazy stack's last row.
    private var lastRow: AnyHashable? {
        guard let last = newest else { return nil }
        return (last.role == .person ? workEnd(last.nonce) : nil) ?? AnyHashable(last.ref)
    }

    /// The work row drawn under the turn of this nonce, if one is.
    private func workEnd(_ nonce: String?) -> AnyHashable? {
        #if os(iOS)
        guard let nonce, work[nonce]?.isEmpty == false else { return nil }
        return AnyHashable(Self.workID(nonce))
        #else
        return nil
        #endif
    }

    static func workID(_ nonce: String) -> String { "work-\(nonce)" }

    /// The nonce of the reply being written, drawn as the newest turn (`ChatView.shownReply`).
    static let writingNonce = "writing"

    /// The words of every reply drawn below the log's turns, top to bottom: each grows as the
    /// guest writes it and moves whatever is drawn under it.
    var unsavedWords: [String] {
        queued.before.compactMap { $0.reply?.text } + (answer.map { [$0.text] } ?? []) + queued.after.compactMap { $0.reply?.text }
    }

    /// What grows at the end as a reply is written, top to bottom but for the work: the live turn's, which
    /// grows under the newest turn before any word of the reply.
    private var growing: [String?] {
        let steps = liveWork.flatMap { work[$0]?.count }.map { String($0) }
        #if os(iOS)
        return [steps, writing?.text] + unsavedWords
        #else
        return [steps] + unsavedWords
        #endif
    }

    private func end(of turn: QueuedTurn) -> AnyHashable {
        turn.reply.map { AnyHashable($0.ref) } ?? workEnd(turn.nonce) ?? AnyHashable(turn.id)
    }

    #if os(iOS)
    /// Puts the reader back where they were, after the transcript is laid out at another size: once
    /// that pass has measured the rows, and again while making others moves theirs.
    private func keep(_ proxy: ScrollViewProxy) {
        made.settle = { put(proxy) }
        made.last = lastRow
        made.settling?.cancel()
        made.settling = Task { [made] in
            // The last pass can leave them elsewhere and say nothing more, so it is looked at while rows
            // are being measured, and after that until they are back.
            var misses = 0
            for tenth in 1...11 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled || made.settle == nil { return }
                if made.isBack {
                    (misses, made.redrawsInVain) = (0, 0)
                    if tenth >= 6 { break }
                    continue
                }
                // One of its own scrolls to the end has not missed it until it stops.
                if !made.isBlank, made.phase == .animating, Date.now.timeIntervalSince(made.askedToEnd) < 1 { continue }
                misses += 1
                // No scroll brings back rows that are not made, and one to the end that has not got
                // there twice does not get there. Nor may another scroll view, so two are the most.
                if newest != nil, made.redrawsInVain < 2, made.isBlank ? misses > 1 : made.place == .end && made.seen.below > -ReaderPlace.near && misses > 2 {
                    misses = 0
                    drawAgain()
                } else {
                    made.settle?()
                }
            }
            made.settle = nil
        }
    }

    /// The rows that become others as their words reach the log, and the newest turns it has.
    private struct Unsaved: Equatable {
        struct Row: Equatable {
            let id: AnyHashable
            /// The person's turn it is, or answers, where that is known.
            var nonce: String?
            var isReply = false
        }
        var rows: [Row]
        var newest: TurnRef?
        var asked: TurnRef?
    }

    private var unsaved: Unsaved {
        let queued = (queued.before + queued.after).flatMap { turn in
            [Unsaved.Row(id: turn.id, nonce: turn.nonce)] + (turn.reply.map { [.init(id: $0.ref, nonce: turn.nonce, isReply: true)] } ?? [])
        }
        let draft = draft.flatMap { $0.drawer == .row ? Unsaved.Row(id: Self.draftID) : nil }
        let replies = [answer, writing].compactMap { $0 }.map { Unsaved.Row(id: $0.ref, isReply: true) }
        return Unsaved(rows: queued + (draft.map { [$0] } ?? []) + replies,
                       newest: turns.last?.ref, asked: turns.last { $0.role == .person }?.ref)
    }

    /// Keeps a reader of words that have reached the log at them: the row they were reading is gone, and
    /// another has the same words. One at the end is kept there as at another width: the lazy stack guesses
    /// the heights again with the row in it, and an animated scroll over that stops anywhere.
    private func landed(_ was: Unsaved, _ now: Unsaved, _ proxy: ScrollViewProxy) {
        if made.place == .end {
            let isGone = was.rows.contains { row in !now.rows.contains { $0.id == row.id } }
            if isGone, was.newest != now.newest, !made.isInHand { keep(proxy) }
            return
        }
        guard case .row(let id, let down) = made.place, let row = was.rows.first(where: { $0.id == id }),
              !now.rows.contains(where: { $0.id == id }) else { return }
        let asked = row.nonce.flatMap { nonce in turns.lastIndex { $0.nonce == nonce && $0.role == .person } }
        let turn: Turn? = if !row.isReply {
            asked.map { turns[$0] } ?? turns.last { $0.role == .person }
        } else if let asked {
            turns[asked...].first { $0.role == .assistant } ?? writing
        } else {
            writing ?? turns.last { $0.role == .assistant }
        }
        // Words taken back or moved to the pane, or a reply that stopped, have no other row here.
        guard let turn, turn.ref != was.newest, turn.ref != was.asked else { return looked() }
        made.place = .row(turn.ref, down: down)
        if !made.isInHand { keep(proxy) }
    }

    /// A new scroll view for one that draws nothing or is stuck short of its end, which puts the
    /// reader back as it appears.
    private func drawAgain() {
        (made.redraws, made.redrawsInVain, made.isRedrawn) = (made.redraws + 1, made.redrawsInVain + 1, true)
        (made.frames, made.phase, made.askedToEnd) = ([:], .idle, .distantPast)
        rebuilt += 1
    }

    /// A finger on the transcript has the say.
    private func put(_ proxy: ScrollViewProxy) {
        guard made.phase != .tracking, made.phase != .interacting else { return }
        switch made.place {
        case .end:
            // One of its own on the way there is left to finish: another over it leaves the scroll
            // view in the middle of an animation that never ends. One asked for in this pass has not
            // said it has begun, and one that moves nothing never will, so it is given the time to.
            let asked = Date.now.timeIntervalSince(made.askedToEnd)
            if made.phase == .animating, asked < 1 { return }
            if made.phase == .idle, asked < 0.1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { made.settle?() }
                return
            }
            scroll(proxy, animated: false)
        case .row(let id, let down):
            guard let frame = made.frames[id] else {
                proxy.scrollTo(id, anchor: .top)
                return
            }
            guard let anchor = ReaderPlace.anchor(down: down, frame: frame, edges: made.edges(id), seen: made.seen.size.height) else { return }
            proxy.scrollTo(RowTop(row: id), anchor: UnitPoint(x: 0, y: anchor))
        }
    }
    #endif

    /// Notes where a scroll that is not the reader's left them, after the pass that makes it.
    private func looked() {
        #if os(iOS)
        DispatchQueue.main.async { made.look() }
        #endif
    }

    /// Whether the row coming, going or growing takes the transcript to its end: for a turn on its way,
    /// and for a reader who is there with no finger on it. The keyboard moves unsent words between the row
    /// and the glass, and the microphone writes them there as they are said: a reader further up, or on
    /// the way, is left to read.
    private var followsDraft: Bool {
        #if os(iOS)
        draft?.state == .inFlight || isAtEnd
        #else
        true
        #endif
    }

    /// Whether what comes at the end of the transcript, or leaves it, takes the reader to where it then
    /// is: one who is there, with no finger on it. Any other is left to read, unless it is words of
    /// their own they have just sent.
    private var isAtEnd: Bool {
        #if os(iOS)
        made.place == .end && !made.isInHand
        #else
        true
        #endif
    }

    /// Takes the reader along as what is at the end grows (`MadeRows.followsEnd`), after the pass that lays it out
    /// and only where that put some of it below the screen: an animated scroll that moves nothing never
    /// ends.
    private func follow(_ proxy: ScrollViewProxy) {
        #if os(iOS)
        DispatchQueue.main.async {
            if made.followsEnd, made.seen.below > look.transcript.spacing + 1 { scroll(proxy, animated: true) }
        }
        #else
        scroll(proxy, animated: true)
        #endif
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let end else { return }
        #if os(iOS)
        if made.top.id != nil { made.top.id = nil }
        made.place = .end
        // To this end: one put in place in a pass before a turn landed knows only the turns before it.
        if made.settle != nil { (made.settle, made.last) = ({ put(proxy) }, lastRow) }
        // While a layout is settling the end moves with it, and an animation is aimed at where it was.
        let animated = animated && made.settle == nil
        made.askedToEnd = animated ? .now : .distantPast
        // All of it is on the screen, but for the padding under it: a second scroll to the end of one
        // that fits puts it a top inset too low. One that no longer fits is put at its end once measured.
        if made.settle != nil, made.seen.content <= made.seen.size.height + look.transcript.spacing { return }
        #endif
        if animated {
            withAnimation { proxy.scrollTo(end, anchor: .bottom) }
        } else {
            proxy.scrollTo(end, anchor: .bottom)
        }
    }
}

#if os(iOS)
/// Keeps the row at the top of the screen there through a layout. Alone, the scroll view keeps its
/// offset, which is another place once the heights guessed for the rows above, not made, are guessed
/// again. It keeps the row's edge, not the words in it, and nothing of a reader at the end
/// (`ReaderPlace`). The rows are known by `AnyHashable`, and an ID of any other type finds none. With
/// the whole lazy stack over the screen, at a long reply the log does not have yet, none of its rows is at
/// the top, and the one the scroll view names would be brought back there.
private struct TopRowStays: ViewModifier {
    let top: TopRow
    let made: TranscriptView.MadeRows

    func body(content: Content) -> some View {
        content.scrollPosition(id: Binding(get: { top.id }, set: { top.id = made.stackBottom > 0 ? $0 : nil }), anchor: .top)
    }
}

/// Observed by `TopRowStays` alone, so a row passing the top runs nothing of the transcript.
@MainActor @Observable final class TopRow {
    var id: AnyHashable?
}
#endif

/// Where the reader is in the transcript: at its end, or so far down a row.
enum ReaderPlace: Equatable {
    case end
    /// What is this far `down` the row is on the line they read at.
    case row(AnyHashable, down: Down)

    /// How far the end can be under the edge of what is seen, which the pane and the keyboard are
    /// not, in points, with the reader still at it.
    static let near: CGFloat = 40
    /// The line they read at, as a share of the way down the screen.
    static let line: CGFloat = 1 / 3

    struct Seen: Equatable {
        var size: CGSize
        /// How tall the content is.
        var content: CGFloat
        /// How much of the content is below what is seen.
        var below: CGFloat
        /// Where in the content what is seen begins.
        var top: CGFloat { content - below - size.height }
    }

    static func of(_ frames: [AnyHashable: CGRect], edges: (AnyHashable) -> [CGFloat] = { _ in [] }, seen: Seen) -> ReaderPlace? {
        if seen.below < near { return .end }
        let line = seen.size.height * line
        func off(_ frame: CGRect) -> CGFloat { max(frame.minY - line, line - frame.maxY, 0) }
        return frames.filter { $0.value.height > 0 }.min { off($0.value) < off($1.value) }
            .map { .row($0.key, down: Down(line - $0.value.minY, edges: edges($0.key), height: $0.value.height)) }
    }

    /// A place down a row, counted in the stretches its blocks' edges cut it into and a share of the one
    /// it is in: the blocks take other heights at another width each by its own measure, a paragraph
    /// more and a picture the same, so a share of the whole row is other words there. Over the row and
    /// under it, in points. The count says nothing of a row cut otherwise, by a picture that has come
    /// since or with no block marked yet, and there the share of the whole is the place.
    struct Down: Equatable {
        var count: CGFloat
        var edges: Int
        var share: CGFloat

        init(_ y: CGFloat, edges: [CGFloat], height: CGFloat) {
            let all = [0] + edges + [height]
            (self.edges, share) = (edges.count, height > 0 ? y / height : 0)
            if y < 0 {
                count = y
            } else if y < height, let i = all.indices.dropLast().last(where: { all[$0] <= y }) {
                let tall = all[i + 1] - all[i]
                count = CGFloat(i) + (tall > 0 ? min((y - all[i]) / tall, 1) : 0)
            } else {
                count = CGFloat(all.count - 1) + y - height
            }
        }

        /// Where in the row that is, with the edges and height it has now.
        func y(edges: [CGFloat], height: CGFloat) -> CGFloat {
            guard edges.count == self.edges else { return share * height }
            let all = [0] + edges + [height]
            guard count >= 0 else { return count }
            guard count < CGFloat(all.count - 1) else { return height + count - CGFloat(all.count - 1) }
            let i = Int(count)
            return all[i] + (count - CGFloat(i)) * (all[i + 1] - all[i])
        }
    }

    /// Where to scroll the row's top (`RowTop`) to, as both its share and the screen's, which puts the
    /// words on the line. Nil when they are there already.
    static func anchor(down: Down, frame: CGRect, edges: [CGFloat] = [], seen: CGFloat) -> CGFloat? {
        let top = seen * line - down.y(edges: edges, height: frame.height)
        guard abs(frame.minY - top) > 1, seen > RowTop.height else { return nil }
        return top / (seen - RowTop.height)
    }
}

/// The top of a row, which the transcript scrolls to. The row itself has no place to be scrolled to
/// when it is as tall as the screen: its every share is then level with the screen's at once.
struct RowTop: Hashable {
    static let height: CGFloat = 1
    let row: AnyHashable
}

#if os(iOS)
extension ReaderPlace.Seen {
    init(_ geometry: ScrollGeometry) {
        // The container's size is without the insets.
        size = geometry.containerSize
        content = geometry.contentSize.height
        below = content - geometry.contentOffset.y - geometry.contentInsets.top - size.height
    }
}
#endif

/// Whether the way back to the newest turn is offered: while more of the transcript than
/// `screens` of its own visible height is below the bottom of what is seen. A pure function of
/// the scroll's numbers, so the chat reads it as a `Bool` off the scroll geometry and is told of a
/// scroll only when it crosses the line, not at each of its frames.
///
/// What is seen is the transcript between the bar over it and the pane under it, or the keyboard:
/// at the end its bottom is the content's, and nothing is below. A transcript that fits what is
/// seen has no end to be away from, and a pull past either end is at that end and no further.
enum JumpToLatest {
    static func shown(content: CGFloat, seenBottom: CGFloat, seen: CGFloat, screens: CGFloat) -> Bool {
        guard [content, seenBottom, seen, screens].allSatisfy(\.isFinite) else { return false }
        guard seen > 0, content > seen else { return false }
        let below = min(content - seenBottom, content - seen)
        return below > max(screens, 0) * seen
    }

    /// Whether the way back comes and goes, and its press scrolls, in motion: not where Reduce
    /// Motion is on, where both happen at once. The mark's animation and the scroll both ask here.
    static func moves(reduceMotion: Bool) -> Bool { !reduceMotion }
}

/// One turn: the person's on the right in a bubble, Topo's on the left as plain text. Which side
/// a turn is on and whether it is enclosed is what says who said it; there is no caption over it.
/// The time sits under the words, on the turn's own side.
struct TurnRow: View {
    let turn: Turn
    var replay = Replay()
    var actions = TurnActions()
    /// The code block of this turn the voice has reached, if any.
    var cue: CodeBlockCue?
    /// Asks again for the reply to one of the person's turns whose reply has stopped
    /// (`Harness.repliesStopped`): the turn is drawn in the look's failed enclosure with this in
    /// its margin, as a turn the line stopped on is. Nil for every other turn.
    var askAgain: (@MainActor () -> Void)?
    /// The steps taken between this reply's words, drawn where they happened. Nil draws the
    /// words whole.
    var between: Between?
    @Environment(\.look) private var look

    /// A reply's words laid out with the steps taken between them, as `TranscriptView` hands it.
    struct Between {
        let layout: ReplyLayout
        /// The reply is being written: the newest of its steps is live.
        let live: Bool
        var ask: (@MainActor (String) -> Void)?
        var held: WorkOpened?
    }

    private var mine: Bool { turn.role == .person }
    private var stopped: Bool { mine && askAgain != nil }
    /// The batch of a turn the hub's inbox sent (`Inbox.batch`): drawn folded to its first line
    /// under a label, and opened by a tap, since it is what the mind was told and not what the
    /// person said. Nil for every other turn.
    private var batch: String? { mine ? Inbox.batch(in: turn.text) : nil }
    @State private var open = false

    /// What the words are drawn on. The view chooses the side and the look chooses everything
    /// drawn on it, Topo's side included, which is why there is no number here.
    private var enclosure: Look.Enclosure { mine ? (stopped ? look.draft.failed : look.bubble) : look.plain }

    /// Nothing is drawn around the words, so what Topo stands clear of is the words themselves.
    private var bare: Bool { enclosure.drawsNothing }

    var body: some View {
        #if DEBUG && os(iOS)
        let _ = DebugRun.Runs.rowRan()
        #endif
        VStack(alignment: mine ? .trailing : .leading, spacing: look.transcript.captionSpacing) {
            if batch != nil {
                Text("INBOX")
                    .font(look.transcript.labelFont)
                    .foregroundStyle(look.transcript.caption)
                    .padding(.horizontal, enclosure.horizontalPadding)
            }
            if let batch {
                enclosed
                    .contentShape(Rectangle())
                    .onTapGesture { open.toggle() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(open ? "Folds the inbox batch" : "Opens the inbox batch")
                Label(open ? "fold" : Inbox.size(of: batch), systemImage: open ? "chevron.up" : "chevron.down")
                    .font(look.transcript.labelFont)
                    .foregroundStyle(look.transcript.caption)
                    .padding(.horizontal, enclosure.horizontalPadding)
            } else {
                enclosed
            }
            Text(turn.at, format: .dateTime.hour().minute())
                .font(look.transcript.labelFont)
                .foregroundStyle(look.transcript.caption)
                .padding(.horizontal, enclosure.horizontalPadding)
                .mascotObstacle(bare)
        }
        // An enclosed turn is its enclosure and the time as drawn, before the row takes the
        // column's width: Topo stands clear of them, and beside a short bubble is room for him.
        .mascotObstacle(!bare)
        // Topo's turns keep a margin on their trailing side, which is where he stands beside
        // them, and the person's the same on their leading side, so both are indented alike.
        .padding(.trailing, mine ? .zero : look.transcript.replyTrailingInset)
        .padding(.leading, mine ? look.transcript.personLeadingInset : .zero)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        #if os(iOS)
        // Held, never tapped: a turn brushed in passing must not start talking. What is offered
        // is `TurnMenu`'s to say, so which items a turn gets is a value a test can read rather
        // than a gesture nothing can press. A reply with steps between its words is held by its
        // words alone (`parts`), so a row's touches are the row's.
        .modifier(TurnHeld(items: between == nil ? items : nil))
        #endif
        #if os(tvOS)
        // The remote scrolls a tvOS list by moving focus, so every turn has
        // to be somewhere focus can land.
        .focusable()
        #endif
    }

    /// The words on their enclosure, and beside a turn whose reply has stopped, the margin's
    /// ask-again in the slot a turn on its way keeps.
    @ViewBuilder
    private var enclosed: some View {
        let drawn = words
            .padding(.horizontal, enclosure.horizontalPadding)
            .padding(.vertical, enclosure.verticalPadding)
            .background { TurnShape.fill(enclosure) }
        if stopped {
            HStack(alignment: .bottom, spacing: look.draft.spacing) {
                drawn.accessibilityValue(TurnMargin.resend.said)
                TurnMarginSlot(margin: .resend, resend: askAgain)
            }
        } else {
            drawn
        }
    }

    /// Topo's words are markdown, drawn as their blocks. The person's are drawn as they were
    /// typed: the row they are written in is drawn at the size the landed turn will be, which a
    /// turn restyled on landing would not be, and what they typed is theirs to see as typed. The
    /// one line drawn otherwise is an image's, drawn as the picture where it is on this device
    /// (`PersonWords`).
    /// Words with nothing drawn around them report their lines, so the room at the end of a
    /// short line is room for Topo.
    @ViewBuilder
    private var words: some View {
        if let batch {
            PersonWords(text: open ? batch : (batch.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? batch),
                        bare: bare)
                .lineLimit(open ? nil : 1)
        } else if mine {
            PersonWords(text: turn.text, bare: bare)
        } else if let between {
            parts(between)
        } else {
            MarkdownText(source: turn.text, bare: bare, reply: turn.ref, cue: cue, origin: ReplyOrigin.of(turn))
        }
    }

    #if os(iOS)
    /// What holding the turn offers, the whole turn's whichever part of it is held.
    private var items: [TurnMenu.Item] {
        TurnMenu.items(for: turn, replay: replay, actions: actions, copy: { UIPasteboard.general.string = $0 })
    }
    #endif

    /// The reply's words part by part, each part's steps in a work row under it. Every part is
    /// the same reply: its code blocks are numbered and cued as the whole reply's, and the turn's
    /// menu, its copy and its reading are the whole reply's words.
    @ViewBuilder
    private func parts(_ between: Between) -> some View {
        let parts = between.layout.parts
        let newest = parts.lastIndex { !$0.steps.isEmpty }
        let codes = parts.map { part in Markdown.cached(part.text).filter { $0.codeNumber != nil }.count }
        VStack(alignment: .leading, spacing: look.work.inlineSpacing) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                MarkdownText(source: part.text, bare: bare, reply: turn.ref, cue: cue, codeBefore: codes[..<i].reduce(0, +),
                             origin: ReplyOrigin.of(turn))
                    #if os(iOS)
                    .modifier(TurnHeld(items: items))
                    #endif
                #if os(iOS)
                if !part.steps.isEmpty {
                    WorkRow(steps: part.steps, live: between.live && i == newest, ask: between.ask, held: between.held).mascotObstacle(bare)
                }
                #endif
            }
        }
    }
}

/// Whether a row would be drawn the same: what is drawn is compared, and of each action whether
/// it is there. So a row keeps the actions of the copy it was last drawn from: an action captures
/// the objects it acts on and nothing of the view that made it, whose values would be old by the
/// time it runs. A reply being written, or the chat run again for anything else, then runs only
/// the rows it changed.
extension TurnRow: Equatable {
    nonisolated static func == (a: TurnRow, b: TurnRow) -> Bool {
        a.turn == b.turn && a.cue == b.cue && a.between == b.between
            && (a.askAgain == nil) == (b.askAgain == nil)
            && (a.actions.edit == nil) == (b.actions.edit == nil)
            && a.replay.speaking == b.replay.speaking && a.replay.canSpeak == b.replay.canSpeak
    }
}

extension TurnRow.Between: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.live == b.live && a.held === b.held && (a.ask == nil) == (b.ask == nil) && a.layout == b.layout
    }
}

/// Everything the log's rows are drawn from: of the actions, whether each is there, as a `TurnRow`
/// is compared. Two arrays that are one buffer are compared at once, and each read of the log makes an
/// equal one that is not: so what is kept against the log's turns takes the array it was last
/// compared with (`KeptLayouts`), and a log read again is gone through once and not at each piece.
struct LogKey: Equatable {
    /// What a person's turn of the log takes from the layout of a reply the log does not have.
    struct Lead: Equatable {
        let steps: [WorkStep]
        let cut: Bool
    }

    var turns: [Turn]
    let work: [String: [WorkStep]]
    let leads: [String: Lead]
    let cue: CodeBlockCue?
    let stopped: Set<TurnRef>
    let liveWork: String?
    let opened: ObjectIdentifier?
    let speaking, canSpeak, edits, asksAgain, asksSteps: Bool
}

/// The rows of the log and what draws them, one object for as long as its key is the same.
@MainActor
final class LogDrawn {
    fileprivate(set) var key: LogKey
    fileprivate let drawing: RowDrawing
    fileprivate let rows: [TranscriptView.Row]

    /// The log's turns, each of the person's followed by its work row where it has one.
    fileprivate init(_ key: LogKey, _ drawing: RowDrawing) {
        var rows: [TranscriptView.Row] = []
        rows.reserveCapacity(key.turns.count + key.work.count)
        for turn in key.turns {
            rows.append(.init(kind: .turn(turn), id: AnyHashable(turn.ref)))
            #if os(iOS)
            if turn.role == .person, !(drawing.laid.layouts[turn.nonce]?.lead ?? key.work[turn.nonce] ?? []).isEmpty {
                rows.append(.init(kind: .work(nonce: turn.nonce), id: AnyHashable(TranscriptView.workID(turn.nonce))))
            }
            #endif
        }
        (self.key, self.drawing, self.rows) = (key, drawing, rows)
    }
}

/// The rows of the log, a view of their own holding one reference, so that SwiftUI finds it the
/// same and runs it, and compares its rows, only when the log is drawn from something else. Never
/// `.equatable()`: the lazy stack takes that for one view, and makes every row of the log.
private struct LogRows: View {
    let log: LogDrawn

    var body: some View {
        #if DEBUG && os(iOS)
        let _ = DebugRun.Runs.logListed()
        #endif
        // One view to a row, whichever it is: over rows that may be one view or two, the lazy
        // stack makes every row of the log to count them, each time it runs.
        ForEach(log.rows) { row in
            VStack(alignment: .leading, spacing: 0) { log.drawing.drawn(row) }.placed(row.id, in: log.drawing.made)
        }
    }
}

private extension View {
    /// Keeps where this row is on the screen while it is made: one of the lazy stack's, or one under it,
    /// which always is.
    func placed(_ id: AnyHashable, in made: TranscriptView.MadeRows, inStack: Bool = true) -> some View {
        #if os(iOS)
        onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { made.frames[id] = $0; made.measured() }
            .modifier(MarksRow(id: id, made: made, mark: RowMark(isInStack: inStack)))
        #else
        self
        #endif
    }
}

#if os(iOS)
/// One making of a row: a new scroll view's row is made before the old one's goes (`drawAgain`).
@MainActor final class RowMark {
    let isInStack: Bool
    /// Where each block drawn in the row is, down the row.
    var blocks: [ObjectIdentifier: ClosedRange<CGFloat>] = [:]
    var edges: [CGFloat] { blocks.values.flatMap { [$0.lowerBound, $0.upperBound] }.sorted() }

    init(isInStack: Bool) { self.isInStack = isInStack }
}

private struct RowMarkKey: EnvironmentKey {
    static let defaultValue: RowMark? = nil
}

private extension EnvironmentValues {
    var rowMark: RowMark? {
        get { self[RowMarkKey.self] }
        set { self[RowMarkKey.self] = newValue }
    }
}

/// Notes a row as made while it is.
private struct MarksRow: ViewModifier {
    static let space = "transcript row"
    let id: AnyHashable
    let made: TranscriptView.MadeRows
    @State var mark: RowMark

    func body(content: Content) -> some View {
        content
            .environment(\.rowMark, mark)
            .coordinateSpace(.named(Self.space))
            .background(alignment: .top) { Color.clear.frame(height: RowTop.height).id(RowTop(row: id)) }
            .onAppear { made.drawn[id] = mark }
            .onDisappear {
                guard made.drawn[id] === mark else { return }
                (made.frames[id], made.drawn[id]) = (nil, nil)
            }
    }
}

/// Notes where a block is in its row.
private struct MarksBlock: ViewModifier {
    final class Mark { var range: ClosedRange<CGFloat>? }
    @Environment(\.rowMark) private var row
    @State private var mark = Mark()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MarksRow.space)) } action: { mark.range = $0.minY...$0.maxY; note() }
            // A row scrolled back to is the one that went, and where its blocks are in it has not changed.
            .onAppear { note() }
            .onDisappear { row?.blocks[ObjectIdentifier(mark)] = nil }
    }

    private func note() { if let range = mark.range { row?.blocks[ObjectIdentifier(mark)] = range } }
}
#endif

extension View {
    /// A part of a turn that takes its height by its own measure: a paragraph, a picture, a code block
    /// (`ReaderPlace.Down`).
    func blockOfRow() -> some View {
        #if os(iOS)
        modifier(MarksBlock())
        #else
        self
        #endif
    }
}

/// What draws a row, and nothing of the transcript that made it: it is kept with the log's rows.
@MainActor
struct RowDrawing {
    let laid: TranscriptView.Laid
    let work: [String: [WorkStep]]
    let liveWork: String?
    let workOpened: WorkOpened?
    let askStep: (@MainActor (_ nonce: String, _ id: String) -> Void)?
    let replay: Replay
    let actions: TurnActions
    let cue: CodeBlockCue?
    let stopped: Set<TurnRef>
    let askAgain: (@MainActor (TurnRef) -> Void)?
    let made: TranscriptView.MadeRows

    @ViewBuilder fileprivate func drawn(_ row: TranscriptView.Row) -> some View {
        #if DEBUG && os(iOS)
        let _ = DebugRun.Runs.rowAsked()
        #endif
        switch row.kind {
        case .turn(let turn):
            TurnRow(turn: turn, replay: replay, actions: actions, cue: cue?.reply == turn.ref ? cue : nil,
                    askAgain: askAgain(turn), between: between(turn)).equatable()
                .onAppear { made.turns.insert(turn.ref) }
                .onDisappear { made.turns.remove(turn.ref) }
        case .work(let nonce):
            workRow(nonce)
        }
    }

    /// The margin's ask-again for a turn whose reply has stopped, and nil for any other.
    private func askAgain(_ turn: Turn) -> (@MainActor () -> Void)? {
        guard stopped.contains(turn.ref), let ask = askAgain else { return nil }
        let ref = turn.ref
        return { ask(ref) }
    }

    /// What the guest did answering the person's turn with this nonce, when this device ran it,
    /// before its reply's first word: the steps after it are drawn between the reply's words
    /// (`between`). With no reply drawn, every step is drawn here.
    @ViewBuilder func workRow(_ nonce: String) -> some View {
        #if os(iOS)
        let layout = laid.layouts[nonce]
        if let steps = layout?.lead ?? work[nonce], !steps.isEmpty {
            WorkRow(steps: steps, live: liveWork == nonce && layout?.cut != true,
                    ask: ask(of: nonce), held: workOpened).mascotObstacle().id(TranscriptView.workID(nonce))
        }
        #endif
    }

    /// Asks for one of the calls of the turn with this nonce, by the call's id.
    private func ask(of nonce: String) -> (@MainActor (String) -> Void)? {
        guard let askStep else { return nil }
        return { id in askStep(nonce, id) }
    }

    /// The steps drawn between this reply's words, when any are.
    func between(_ reply: Turn) -> TurnRow.Between? {
        guard reply.role == .assistant, let nonce = laid.nonces[reply.ref], let layout = laid.layouts[nonce], layout.cut else { return nil }
        return TurnRow.Between(layout: layout, live: liveWork == nonce, ask: ask(of: nonce), held: workOpened)
    }
}

/// Each reply's layout, by the nonce of the turn it answers, kept until its words or its steps
/// change: the transcript lays every reply out each time it runs, and one layout walks the
/// whole reply a character at a time.
final class KeptLayouts {
    private var kept: [String: (text: String, steps: [WorkStep], layout: ReplyLayout)] = [:]
    /// How many layouts have been worked out and not found kept, for the test that they are kept.
    private(set) var worked = 0
    /// How many times the log has been gone through, for its layouts or for a nonce.
    private(set) var walked = 0

    func of(_ text: String, steps: [WorkStep], for nonce: String) -> ReplyLayout {
        if let kept = kept[nonce], kept.text == text, kept.steps == steps { return kept.layout }
        let layout = ReplyLayout.of(text, steps: steps)
        worked += 1
        kept[nonce] = (text, steps, layout)
        return layout
    }

    /// The replies of the log laid out, kept while its turns and the steps are the same, and let go
    /// of with the steps: a step in full can hold a token, and a login's end takes them all.
    private(set) var lastLog: (turns: [Turn], work: [String: [WorkStep]], laid: TranscriptView.Laid)?

    func log(_ turns: [Turn], work: [String: [WorkStep]]) -> TranscriptView.Laid {
        guard !work.isEmpty else {
            lastLog = nil
            return .init()
        }
        if let lastLog, lastLog.turns == turns, lastLog.work == work {
            self.lastLog?.turns = turns
            return lastLog.laid
        }
        walked += 1
        var laid = TranscriptView.Laid(), persons: [TurnRef: String] = [:]
        for turn in turns where turn.role == .person { persons[turn.ref] = turn.nonce }
        for turn in turns where turn.role == .assistant {
            laid.lay(turn, turn.parents.compactMap { persons[$0] }.first { work[$0]?.isEmpty == false }, work, self)
        }
        lastLog = (turns, work, laid)
        return laid
    }

    /// Whether a turn of the log carries a nonce, as last found.
    private(set) var lastHeld: (turns: [Turn], nonce: String, holds: Bool)?

    /// Whether the row's turn is in the log, or there is none.
    func holds(_ nonce: String?, in turns: [Turn]) -> Bool {
        guard let nonce else {
            lastHeld = nil
            return true
        }
        if let lastHeld, lastHeld.nonce == nonce, lastHeld.turns == turns {
            self.lastHeld?.turns = turns
            return lastHeld.holds
        }
        walked += 1
        let holds = turns.contains { $0.nonce == nonce }
        lastHeld = (turns, nonce, holds)
        return holds
    }

    /// The log as last drawn, the same object while it is drawn from the same.
    private(set) var drawn: LogDrawn?

    @MainActor func log(_ key: LogKey, _ drawing: RowDrawing) -> LogDrawn {
        if let drawn, drawn.key == key {
            drawn.key.turns = key.turns
            return drawn
        }
        let new = LogDrawn(key, drawing)
        drawn = new
        return new
    }

    /// Lets go of every layout but those of `nonces`.
    func keep(_ nonces: Set<String>) {
        if kept.count > nonces.count { kept = kept.filter { nonces.contains($0.key) } }
    }
}

extension TranscriptView {
    /// A turn on its way, and under it the guest's reply when it has one the log does not.
    @ViewBuilder fileprivate func queued(_ turn: QueuedTurn, _ drawing: RowDrawing) -> some View {
        QueuedTurnRow(turn: turn, line: line).placed(turn.id, in: made, inStack: false).id(turn.id)
        drawing.workRow(turn.nonce).placed(Self.workID(turn.nonce), in: made, inStack: false)
        if let reply = turn.reply { TurnRow(turn: reply, replay: replay, actions: actions, between: drawing.between(reply)).placed(reply.ref, in: made, inStack: false).id(reply.ref) }
    }

    /// Each drawn reply's steps laid out with its words (`ReplyLayout`), by the nonce of the
    /// person's turn they answer, and which nonce each reply is laid out with. A reply of the log
    /// answers the person's turns its parents name; the reply being written answers the turn the
    /// guest or a hub is answering (`liveWork`); a reply the log does not have yet answers the turn
    /// it is drawn under. A reply none of these names is drawn whole, its steps under the person's turn.
    struct Laid {
        var layouts: [String: ReplyLayout] = [:]
        var nonces: [TurnRef: String] = [:]

        /// Lays a reply out with the steps of the turn of this nonce, unless an earlier reply was.
        mutating func lay(_ reply: Turn, _ nonce: String?, _ work: [String: [WorkStep]], _ kept: KeptLayouts) {
            guard let nonce, let steps = work[nonce], !steps.isEmpty, layouts[nonce] == nil else { return }
            layouts[nonce] = kept.of(reply.text, steps: steps, for: nonce)
            nonces[reply.ref] = nonce
        }
    }

    var laid: Laid {
        var laid = layouts.log(turns, work: work)
        defer { layouts.keep(Set(laid.layouts.keys)) }
        guard !work.isEmpty else { return laid }
        if let writing { laid.lay(writing, writingWork ?? liveWork, work, layouts) }
        for turn in queued.before + queued.after { if let reply = turn.reply { laid.lay(reply, turn.nonce, work, layouts) } }
        if let answer { laid.lay(answer, rowWork ?? rowNonce, work, layouts) }
        return laid
    }
}

#if os(iOS)
/// A turn's menu on what holds it, or nothing for nil.
private struct TurnHeld: ViewModifier {
    let items: [TurnMenu.Item]?

    @ViewBuilder func body(content: Content) -> some View {
        if let items {
            content.contextMenu {
                ForEach(items) { item in
                    Button { item.act() } label: { Label(item.title, systemImage: item.systemImage) }
                }
            }
        } else {
            content
        }
    }
}
#endif

/// Words on the line that are not in the log and not in the row: a turn on its way that nothing
/// else draws.
struct QueuedTurn: Identifiable, Equatable {
    let text: String
    let nonce: String
    /// What the slot beside it holds (`Harness.margin`).
    var margin: TurnMargin = .sending
    /// It can be taken back (`Harness.canWithdraw`): holding it offers Cancel, which is the way
    /// back from a failed turn the row is not holding, whose margin is the resend.
    var withdrawable = false
    /// The guest's reply to these words, written before iCloud took the turn: no turn of the
    /// log's, drawn under the words until the log has both.
    var reply: Turn?
    var id: String { nonce }
}

/// A turn on its way that the row is not holding, drawn as the row draws a turn on its way: the
/// person's bubble indented as the landed turn's, in the colour of where it stands
/// (`look.draft.sending`, or `look.draft.failed` when the line stopped on it), with the slot
/// beside it holding what the margin offers. It is not a turn until the log has it, and then it
/// is drawn as one, in the person's own bubble.
struct QueuedTurnRow: View {
    let turn: QueuedTurn
    var line = LineActions()
    @Environment(\.look) private var look

    /// The margin's cancel, for this turn's nonce.
    private var cancel: (@MainActor () -> Void)? {
        guard let cancel = line.cancel else { return nil }
        let nonce = turn.nonce
        return { cancel(nonce) }
    }

    var body: some View {
        let enclosure: Look.Enclosure = look.draft.onItsWay(stopped: turn.margin == .resend)
        return DraftInset(inset: look.transcript.personLeadingInset, keep: DraftRow.kept(look.draft)) {
            HStack(alignment: .bottom, spacing: look.draft.spacing) {
                // The line's words as typed, put in the log's form so `PersonWords` gives them back whole.
                PersonWords(text: SpokenMark.typed(turn.text))
                    .padding(.horizontal, enclosure.horizontalPadding)
                    .padding(.vertical, enclosure.verticalPadding)
                    .background { TurnShape.fill(enclosure) }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(turn.margin.said)
                    #if os(iOS)
                    .contextMenu {
                        if turn.withdrawable, let cancel {
                            Button(role: .destructive) { cancel() } label: {
                                Label("Cancel", systemImage: look.draft.cancelSymbol)
                            }
                        }
                    }
                    #endif
                TurnMarginSlot(margin: turn.margin, cancel: cancel, resend: line.resend)
            }
            .mascotObstacle()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// What the margin beside a queued turn does: take it back, by its nonce, or send the stopped
/// line again from its head. Nil where the screen has nothing behind it.
struct LineActions {
    var cancel: (@MainActor (String) -> Void)?
    var resend: (@MainActor () -> Void)?
    /// Asks again for the reply to a landed turn whose reply has stopped (`Harness.answerAgain`).
    var askAgain: (@MainActor (TurnRef) -> Void)?
}

/// What the slot beside a turn on its way holds. Which it is, is the harness's word
/// (`Harness.margin`): the spinner while an attempt may be writing the turn or nothing can take
/// it back, a cancel while it waits and can be, and a resend once the line stopped on it with
/// something failed. Never the spinner on a turn that has stopped.
enum TurnMargin: String, Equatable, Sendable {
    case sending
    case cancel
    case resend

    /// What the turn's words say they are to whoever reads the screen.
    var said: String {
        switch self {
        case .sending: "Sending"
        case .cancel: "Waiting to send"
        case .resend: "Not sent"
        }
    }
}

/// The slot itself, one size in every state so nothing moves as the state changes. A control
/// with no action behind it is drawn as the spinner, since a button that does nothing is not one.
struct TurnMarginSlot: View {
    var margin: TurnMargin
    var cancel: (@MainActor () -> Void)?
    var resend: (@MainActor () -> Void)?
    @Environment(\.look) private var look

    /// What the margin's controls say they are to whoever reads the screen.
    static let cancelLabel = "Cancel sending"
    static let resendLabel = "Send again"

    var body: some View {
        Color.clear
            .frame(width: look.draft.slot, height: look.draft.slot)
            .overlay { control }
    }

    @ViewBuilder private var control: some View {
        switch margin {
        case .resend where resend != nil:
            button(look.draft.resendSymbol, ink: look.draft.resendInk, label: Self.resendLabel) { resend?() }
        case .cancel where cancel != nil:
            button(look.draft.cancelSymbol, ink: look.draft.cancelInk, label: Self.cancelLabel) { cancel?() }
        default:
            ProgressView()
                .tint(look.draft.sendInk)
                .accessibilityLabel("Sending")
        }
    }

    private func button(_ symbol: String, ink: Color, label: String, act: @escaping @MainActor () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(look.draft.marginFont)
                .foregroundStyle(ink)
                .frame(width: look.draft.slot, height: look.draft.slot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// What holding a turn offers, as values rather than as a block of buttons inside a view: a
/// context menu is a gesture no test can press, so which items each role gets is decided here and
/// read there.
///
/// Topo's turns offer saying them again — or stopping, while something is being said — and copy;
/// the person's own offer edit, where there is a row to put the words back into, and copy. A
/// person's own words are not Topo's to say, which is `Replay`'s answer and not this one's.
enum TurnMenu {
    /// One item: what it reads, the mark beside it, and what it does.
    struct Item: Identifiable {
        let title: String
        let systemImage: String
        let act: @MainActor () -> Void

        var id: String { title }
    }

    /// Where Copy's text goes is handed in rather than reached for, so the items can be read
    /// without a pasteboard behind them.
    static func items(for turn: Turn, replay: Replay = Replay(), actions: TurnActions = TurnActions(),
                      copy: @escaping @MainActor (String) -> Void) -> [Item] {
        var items: [Item] = []
        if let offer = replay.offer(for: turn) {
            items.append(Item(title: offer.title, systemImage: offer.systemImage, act: offer.act))
        }
        if turn.role == .person, let edit = actions.edit {
            items.append(Item(title: "Edit", systemImage: "pencil", act: { edit(turn) }))
        }
        // A person's words are copied as said, without a spoken turn's mark (`SpokenMark`).
        let text = turn.role == .person ? SpokenMark.words(in: turn.text) : turn.text
        items.append(Item(title: "Copy", systemImage: "doc.on.doc", act: { copy(text) }))
        return items
    }
}

/// What a turn's words sit on, drawn entirely from the look: a tint under an outline, over one
/// of the system's backdrops or over nothing. The person's enclosure draws a bubble; Topo's is
/// the same shape with no outline, no tint and no backdrop, so it draws nothing at all.
enum TurnShape {
    @ViewBuilder
    static func fill(_ look: Look.Enclosure) -> some View {
        let shape = RoundedRectangle(cornerRadius: look.cornerRadius, style: .continuous)
        ZStack {
            switch look.surface {
            case .flat: Color.clear
            case .material: shape.fill(.regularMaterial)
            case .glass: shape.fill(.ultraThinMaterial)
            }
            shape.fill(look.accent.opacity(look.fillOpacity))
            shape.strokeBorder(look.accent, lineWidth: look.strokeWidth)
        }
    }
}

/// The person's next turn, before it is one: what is written, what has become of it, and which
/// of the two places that can draw it does. The field in the glass and the row at the end of
/// the transcript are both drawn from this and nothing else, so each state is a value a test can
/// make rather than a screen a test has to photograph.
struct Draft {
    /// What is written. Bound, because the field is where it is typed and a caption from the
    /// microphone is written into it.
    @Binding var text: String
    /// The keyboard is asked for. Bound both ways: the control that raises the keyboard sets it,
    /// a tap on the row does, and the keyboard going down clears it.
    @Binding var typing: Bool
    /// The turn is said and on its way, and not yet in the log.
    var sending = false
    /// The pane under the transcript is a row, so its field has what is written
    /// (`ComposerForm`).
    var row = false
    /// Sends what is written.
    var send: @MainActor () -> Void = {}
    /// Takes the turn on its way back, so its words can be changed and said once. Nil while
    /// there is nothing to take back — nothing on its way, an attempt in flight that may be
    /// landing as it is asked, or a turn already known to be in the log.
    var edit: (@MainActor () -> Void)?
    /// What the slot beside a turn on its way holds (`Harness.margin`).
    var margin: TurnMargin = .sending
    /// Takes the turn on its way back and its words with it, so it is never sent: the margin's
    /// cancel. Nil where `edit` is, and for the same reasons.
    var cancel: (@MainActor () -> Void)?
    /// Sends the stopped line again from its head, under the nonces it already carries: the
    /// margin's resend.
    var resend: (@MainActor () -> Void)?

    /// The three states of the draft.
    enum State: String, Equatable, Sendable {
        /// Nothing written and no keyboard asked for.
        case hidden
        /// Being written, or holding what the microphone has heard so far.
        case writing
        /// Said, and not yet in the log.
        case inFlight
    }

    var state: State {
        if sending { return .inFlight }
        return typing || !text.isEmpty ? .writing : .hidden
    }

    /// Where what is written is drawn, which is in one place or none.
    enum Drawer: String, Equatable, Sendable {
        case none
        /// The field in the glass.
        case pane
        /// The row at the end of the transcript.
        case row
    }

    /// A turn on its way is the row's, whatever form the pane is in: the field is closed to it.
    /// What is being written is the field's while the pane is a row, and the row's otherwise,
    /// where there is anything to draw: a caption the microphone is writing with the keyboard
    /// down, words typed and left when the keyboard was lowered, or words typed with a hardware
    /// keyboard in the moment before the pane takes the focus as its row.
    var drawer: Drawer {
        switch state {
        case .hidden: .none
        case .inFlight: .row
        case .writing: row ? .pane : text.isEmpty ? .none : .row
        }
    }

    /// The words the transcript keeps its end at: the row's, while it is the row that draws
    /// them, and none while they are the field's.
    var followed: String? { drawer == .row ? text : nil }

    /// What the field says it holds to whoever reads the screen: the words while it is the
    /// field that draws them, and none at rest or while a turn is on its way, whatever form the
    /// pane is in, since those are the row's and are read there.
    var fieldValue: String { drawer == .pane ? text : "" }
}

/// The person's next turn at the end of the transcript, while the glass has no field for it: a
/// caption the microphone is writing with the keyboard down, and the turn on its way. It is
/// drawn at the size the turn will be — the same type, the same width for the same words, an
/// enclosure of the same shape — so nothing moves when it lands. What it is not yet is a turn,
/// and the colour says so: it is drawn in `look.draft.written` while it is being written and in
/// `look.draft.sending` while it is on its way (`look.draft.failed` once the line stopped on it),
/// and becomes the person's own `look.bubble` by landing in the log.
///
/// It is words and no field. A tap on what is being written raises the keyboard, and the words
/// are then the glass's field's. The margin beside a turn on its way says so a second way (`TurnMargin`), and
/// holding the row is the way back from that: it takes the words out of the outbox and puts them
/// back to be changed, so what is said again is one turn and not two.
struct DraftRow: View {
    var draft: Draft
    @Environment(\.look) private var look

    var body: some View {
        // Indented as the person's turn it is about to become, so it wraps where that will, as
        // far as leaves the bubble its minimum width and the margin its slot.
        DraftInset(inset: look.transcript.personLeadingInset, keep: Self.kept(look.draft)) {
            HStack(alignment: .bottom, spacing: look.draft.spacing) {
                bubble
                slot
            }
            .mascotObstacle()
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// What the row keeps of its width whatever the person's inset: the bubble at its minimum,
    /// the room beside it and the margin's slot.
    static func kept(_ draft: Look.Draft) -> CGFloat {
        draft.minimumWidth + draft.spacing + draft.slot
    }

    /// The person's inset as the row takes it in `width`: all of it where it leaves `kept`, and
    /// only as much as does where it would not, so the inset yields and the margin stays in
    /// the column.
    static func inset(_ inset: CGFloat, keeping kept: CGFloat, in width: CGFloat) -> CGFloat {
        guard inset.isFinite, width.isFinite else { return 0 }
        return min(max(inset, 0), max(width - kept, 0))
    }

    /// What the words are drawn on: the draft's own enclosure, in the colour of the state it is
    /// in. The view picks between two values the look names rather than changing one of them, so
    /// a look that wants a draft drawn differently in either state says so there.
    private var enclosure: Look.Enclosure {
        draft.sending ? look.draft.onItsWay(stopped: draft.margin == .resend) : look.draft.written
    }

    /// What the UI suites find the row's words by.
    static let identifier = "draft-row"

    /// The words, hugged by the bubble and broken where the landed turn will break them: in the
    /// width the row has, which is the transcript's less the slot beside it.
    private var bubble: some View {
        Text(draft.text)
            .font(look.transcript.bodyFont)
            .foregroundStyle(look.transcript.text)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, enclosure.horizontalPadding)
            .padding(.vertical, enclosure.verticalPadding)
            .background { TurnShape.fill(enclosure) }
            .accessibilityIdentifier(Self.identifier)
            #if os(iOS)
            .contextMenu {
                if let edit = draft.edit {
                    Button { edit() } label: { Label("Edit", systemImage: "pencil") }
                }
            }
            // What is being written goes on being written in the glass; a turn on its way is
            // not to be typed into.
            .onTapGesture { if draft.state != .inFlight { draft.typing = true } }
            #endif
    }

    /// One slot beside the bubble at every state, so the row does not move when the turn goes:
    /// empty while the words are written, and what the margin holds while they are on their way.
    @ViewBuilder private var slot: some View {
        if draft.state == .inFlight {
            TurnMarginSlot(margin: draft.margin, cancel: draft.cancel, resend: draft.resend)
        } else {
            Color.clear.frame(width: look.draft.slot, height: look.draft.slot)
        }
    }
}

/// The draft row's leading inset, taken out of the width it is offered as far as leaves `keep`
/// of it: one pass of layout, so the row is laid out at its inset from the frame it appears in.
struct DraftInset: Layout {
    var inset: CGFloat
    var keep: CGFloat

    private func taken(_ proposal: ProposedViewSize) -> CGFloat {
        proposal.width.map { DraftRow.inset(inset, keeping: keep, in: $0) } ?? max(inset, 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let row = subviews.first else { return .zero }
        let inset = taken(proposal)
        let size = row.sizeThatFits(ProposedViewSize(width: proposal.width.map { max($0 - inset, 0) },
                                                     height: proposal.height))
        return CGSize(width: size.width + inset, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let row = subviews.first else { return }
        let inset = taken(proposal)
        row.place(at: CGPoint(x: bounds.minX + inset, y: bounds.minY), anchor: .topLeading,
                  proposal: ProposedViewSize(width: max(bounds.width - inset, 0), height: bounds.height))
    }
}

/// What holding one of the person's own turns offers beyond copy. Nil where the screen has
/// nothing behind it, and the item is then not shown.
struct TurnActions {
    /// The turn's words go back into the chat's draft, to be changed and said again. The log is
    /// append-only, so this edits what will be said next and never the turn that was.
    var edit: (@MainActor (Turn) -> Void)?
}

/// Saying a turn again on demand. Only a spoken turn's reply is read aloud as it arrives, so a
/// typed turn's reply is silent; holding it is how it gets heard. The speaker belongs to the
/// chat screen and is threaded down to the rows from there, so nothing here reaches for it.
struct Replay {
    /// True while the speaker is reading something, whichever turn started it: the offer on
    /// every row is then the one that stops it, since two replies over each other is noise.
    var speaking = false
    /// Whether the phone can say anything at all: the voice is resident. A phone still
    /// still copying or compiling the voice is offered nothing rather than offered an item it would hear nothing
    /// from, and the diagnostics `voice` row says how far along it is.
    var canSpeak = false
    /// Says a turn again; the turn rather than its words, so what the voice reaches in it is
    /// shown on it (`CodeBlockCue`).
    var say: @MainActor (Turn) -> Void = { _ in }
    var stopSpeaking: @MainActor () -> Void = {}

    /// What holding `turn` offers, or nothing at all. A person's own turn offers nothing: their
    /// words are not Topo's to say.
    func offer(for turn: Turn) -> Offer? {
        guard canSpeak, turn.role == .assistant else { return nil }
        if speaking {
            return Offer(title: "Stop", systemImage: "stop.fill", act: stopSpeaking)
        }
        return Offer(title: "Say again", systemImage: "speaker.wave.2", act: { say(turn) })
    }

    /// One menu item: what it reads and what it does.
    struct Offer {
        let title: String
        let systemImage: String
        let act: @MainActor () -> Void
    }
}
