#if os(iOS)
import SwiftUI
import TopoAuth
import TopoCore
import TopoTurn

/// Single-device chat: the transcript from the log, the glass under it holding the microphone
/// and the field the next turn is written in, and the mute and the model in the bar above.
struct ChatView: View {
    @Environment(Harness.self) private var harness
    @Environment(SignIn.self) private var signIn
    @Environment(RoleSelector.self) private var roleSelector
    @Environment(Memory.self) private var memory
    @Environment(Connections.self) private var connections
    /// The first-run question has been answered on this device, so it is not asked twice.
    @AppStorage("firstRunAnswered") private var answered = false
    /// Whether the setup's meter stood a moment ago (`Setup.standing`).
    @State private var setupStood = false
    @Environment(VoiceInput.self) private var voice
    @Environment(Speaker.self) private var speaker
    @Environment(Conversation.self) private var conversation
    /// What the composer's `+` attaches, where the app made one; a canvas or a screen made
    /// without it offers nothing there.
    @Environment(ComposerAttachments.self) private var attachments: ComposerAttachments?
    @Environment(\.look) private var look
    /// Brings the Things forward, while they are not beside the chat (`ThingsBeside`).
    @Environment(\.toThings) private var toThings
    @Environment(\.chatIsShown) private var chatIsShown
    @Environment(\.chatBarIsInThings) private var barIsInThings
    @Environment(\.thingsFitBesideNotices) private var thingsFitBesideNotices
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Mascot.self) private var mascot
    /// What the guest did before each reply this device wrote, for the transcript's work row.
    @Environment(TurnWork.self) private var work: TurnWork?
    @AppStorage(Mute.key) private var readAloud = true
    /// The model chosen on the bar's slider, which is the head Topo wears between the guest's turns
    /// (during one, the model the guest reports).
    @AppStorage(Harness.modelKey) private var modelSetting = ClaudeModel.default.rawValue
    @AppStorage(Compaction.key) private var compactAt = 0
    /// The person's next turn: what is written, whether the keyboard is asked for, and the turn
    /// those words are on their way under. It is a `NextTurn` rather than this screen's own
    /// state because what it holds outlives the screen — an app killed with words on the line
    /// comes back to the row they were sent from.
    @State private var row = NextTurn()
    /// The pane's field holds focus: the pane is present while it does. Not `row.typing`, which
    /// outlives the field while a turn is on its way. It is the presence's and not the pane's
    /// form, because it changes in a transaction of its own ahead of the keyboard, so the
    /// surface fades in on the presence's time where it stands and then rides up with the pane.
    @State private var focused = false
    /// The field has held focus `ComposerForm.patience` with no keyboard on screen, so none is
    /// coming and the pane is a row for the focus alone.
    @State private var alone = false
    /// Where what the microphone hears goes, taken when its session began.
    @State private var dictation = Dictation.spoken
    /// Which way the press on the microphone went, so its release follows it.
    @State private var micPress = MicPress()
    /// The bottom of the screen's safe area with no keyboard in it, which is what the keyboard's
    /// is measured against (`KeyboardInset`). Nil until it has been measured.
    @State private var restingBottomInset: CGFloat?
    /// The model slider is open under the bar, and where its chosen stop is in the
    /// global space, which is what Topo hangs under while it is.
    @State private var modelsOpen = false
    @State private var modelStop: CGRect?
    @State private var showSettings = false
    @State private var showDiagnostics = false
    /// The edges the pane's presence is read from, which a scroll moves at each of its frames: held
    /// here and read by the pane (`PresentPane`) and a debug build's report, so a scroll does not run this view again.
    @State private var paneEdges = PaneEdges()
    /// Whether the transcript is scrolled far enough above its end for the way back to be
    /// offered (`JumpToLatest`), and how many times it has been pressed.
    @State private var jumpShown = false
    @State private var jumps = 0
    #if DEBUG
    /// How many times `jumpShown` has changed, which a UI suite reads to see a scroll tell the
    /// chat of a crossing and of nothing else.
    @State private var jumpCrossings = 0
    #endif
    #if DEBUG
    /// What a tap on a reply's link asked to be opened, over a fixture transcript.
    @State private var debugOpened: [URL] = []
    /// Whether `TOPO_DEBUG_WORK=landing`'s reply has landed (`DebugRun.landing`).
    @State private var debugLanded = false
    #endif
    /// Topo stands nowhere, as his roam last reported.
    @State private var topoNowhere = false
    /// Where the memory's folder lives, and the control that moves it: the settings sheet's
    /// Memory section, and what the offer card above the composer opens.
    @State private var showMemory = false
    /// The sheet the `+` puts up to share the screen from, holding the system's own button.
    @State private var showScreenShare = false
    /// The offer card's answer, once and for good: Choose folder or Not now. It is the chat's
    /// rather than the sheet's, because the card it answers is drawn here.
    @AppStorage("memoryOfferAnswered") private var memoryOfferAnswered = false
    #if DEBUG
    /// The last spoken turn's nonce, for the badge's debug report.
    @State private var spokenNonce: String?
    /// Where Topo stands, for the badge's debug report, which reports each of his frames: read by
    /// the badge alone.
    @State private var mascotReport = DebugRun.MascotReported()
    #endif

    /// How long the answering loop waits between passes. Five seconds, except in a debug build
    /// launched with `TOPO_DEBUG_LOOP_SECONDS`, which is how a device test tells a revision that
    /// arrived by push from one the loop would have fetched anyway.
    static var loopInterval: Duration {
        #if DEBUG
        if let seconds = DebugRun.loopSeconds() { return .seconds(seconds) }
        #endif
        return .seconds(5)
    }

    /// The chat, told whether the keyboard is on screen by the keyboard's own safe area. The
    /// reader is the whole screen, so what it reads is the bottom inset the keyboard sets, and it
    /// reads it inside the transaction the keyboard's rise and fall is animated in: the pane going
    /// short and tall again is laid out in that same transaction, so it moves on the keyboard's
    /// own curve and reaches its end with it, and the transcript is laid out once for both.
    var body: some View {
        GeometryReader { screen in
            #if DEBUG
            let _ = DebugRun.Runs.chatRan()
            #endif
            let keyboard = KeyboardInset.isUp(bottom: screen.safeAreaInsets.bottom, resting: restingBottomInset)
            // The keyboard's top edge is the bottom of this reader's frame while it is up.
            chat(keyboard: keyboard, keyboardTop: keyboard ? screen.frame(in: .global).maxY : nil)
                // A keyboard that is coming is on screen within a few frames of the focus; one
                // that has not come by then is not coming (`ComposerForm`). The pane takes the
                // focus alone on a curve of its own, there being no keyboard's to move on.
                .task(id: [focused, keyboard]) {
                    let take = { (now: Bool) in
                        guard alone != now else { return }
                        withAnimation(.easeInOut(duration: look.composer.duration)) { alone = now }
                    }
                    // Under a keyboard the form is the keyboard's, and nothing is drawn differently
                    // for the focus no longer being alone, so nothing is animated.
                    if let settled = ComposerForm.alone(focused: focused, keyboard: keyboard) {
                        if keyboard { alone = settled } else { take(settled) }
                        return
                    }
                    do { try await Task.sleep(for: ComposerForm.patience) } catch { return }
                    // A wait that ran out as the keyboard came is not the keyboard not coming.
                    guard !Task.isCancelled else { return }
                    take(true)
                }
        }
        // The same inset with the keyboard's region ignored, which is the screen's own.
        .background {
            GeometryReader { screen in
                Color.clear.onChange(of: screen.safeAreaInsets.bottom, initial: true) { _, bottom in
                    restingBottomInset = bottom
                }
            }
            .ignoresSafeArea(.keyboard)
        }
        .onChange(of: !standingSetup.isEmpty, initial: true) { _, stands in setupStood = stands }
        // The question goes once something of the person's is on the line or in the log, and is
        // not asked on this device again.
        .onChange(of: asking) { asked, _ in
            if FirstRun.answered(asked: asked, read: harness.hasRead, empty: harness.turns.isEmpty,
                                 waiting: harness.hasWaiting) { answered = true }
        }
    }

    /// Whether the first-run question stands: over a log that has been read and holds nothing,
    /// with nothing of the person's on its way. Topo holds it up on a sign and the line under the
    /// transcript says the rest; the chat is the chat throughout, so the answer is the person's
    /// first turn through the composer.
    private var asking: Bool {
        var fixture = false
        #if DEBUG
        fixture = DebugRun.transcript() != nil
        #endif
        return FirstRun.asks(read: harness.hasRead, empty: harness.turns.isEmpty, waiting: harness.hasWaiting,
                             busy: harness.busy, answered: answered, fixture: fixture)
    }

    /// The setup's lines while its meter stands, and none while it does not.
    private var standingSetup: [Setup.Line] {
        let lines = setupLines
        return Setup.standing(lines, stood: setupStood) ? lines : []
    }

    /// What the setup's meter draws, or nothing in a debug build whose ear or voice is a stand-in,
    /// which has no setup to show.
    private var setupLines: [Setup.Line] {
        #if DEBUG
        if let fixture = DebugRun.setup() { return fixture }
        if DebugRun.standsIn() { return [] }
        #endif
        return Setup.lines(ear: voice.ear, voice: speaker.voice)
    }

    private func chat(keyboard: Bool, keyboardTop: CGFloat?) -> some View {
        let draft = draft(row: ComposerForm.isRow(keyboard: keyboard, focused: focused, alone: alone))
        return NavigationStack {
            ChatColumn(keyboard: keyboard) {
                transcript(draft)
            } over: {
                WayBack(shown: jumpShown) { jumps += 1 }
            } line: {
                if harness.hasWaiting {
                    // The line stopped on a failure; what was said is kept and goes again from here.
                    lineButton(harness.waiting.count == 1 ? "Send \"\(harness.waiting[0])\" again"
                                                          : "Send \(harness.waiting.count) waiting") {
                        await harness.retry()
                    }
                } else if let unfinished = harness.unfinishedWords, !harness.busy {
                    // The guest was cut off answering this turn. It may have run tools, so it is
                    // never asked again by itself: only this, which the person chooses.
                    lineButton("Unfinished: ask \"\(unfinished)\" again") {
                        await harness.askAgain()
                    }
                } else if asking {
                    FirstRunLine(denied: voice.denied, unheld: topoNowhere,
                                 hearsFirst: FirstRun.hearsFirst(earReady: voice.ear.ready, voice: speaker.voice.state,
                                                                 installing: !standingSetup.isEmpty))
                }
            } card: {
                // Once, and only while the memory is still in this app's own folder and has
                // more than a handful in it. Not now is for good: no nag, no timer.
                if memory.offersICloudDrive(answered: memoryOfferAnswered) {
                    MemoryOfferCard(choose: {
                        memoryOfferAnswered = true
                        showMemory = true
                    }, notNow: {
                        memoryOfferAnswered = true
                    })
                    .mascotObstacle()
                }
            } pane: { room in
                composer(draft, room: room)
            }
            // The one space the transcript's content bottom and the pane's top edge are both
            // measured in, so the two numbers the presence is worked out from are comparable.
            .coordinateSpace(.named(Self.space))
            .overlay(alignment: .topLeading) { modelSlider }
            .animation(.easeInOut(duration: look.composer.duration), value: modelsOpen)
            // Topo, over all of it, where the look places him: roaming where the turns, the lines
            // over the pane and the glass leave him room, on the glass, or at a pin; holding the
            // first-run question up while it stands, which a thumb on the microphone does not
            // take away, since that is how it is answered.
            .mascotRoams(FirstRun.drawn(mascot.drawn, asks: asking), opacity: FirstRun.opacity(holding: micState.holding, asks: asking, held: look.composer.flank.heldOpacity),
                         covered: showSettings || showDiagnostics || showMemory, keyboardTop: keyboardTop,
                         stop: modelsOpen ? modelStop : nil, ready: transcriptRead, report: mascotReported,
                         // The facing each roost decides, off the view update it arrives in.
                         face: { facing in Task { @MainActor in mascot.facing = facing } },
                         // A drag let go of him: this device keeps the pin, over the vault's look.
                         pin: { pin in Tuning.shared.pin(at: pin) })
            // The mark says the name, so the title says it twice.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !barIsInThings { bar }
                middle
                // A notice that needs the button's room has it for as long as it stands.
                if let toThings, thingsFitBesideNotices || shownNotices.notice?.isShort != false {
                    ToolbarItem(placement: .topBarTrailing) { ChatBar.ThingsButton(open: toThings) }.inSideStrip()
                }
                // The jewel is the glass here, so the bar puts none of its own behind it. That is
                // a shape the bar draws rather than a value the badge does, so it is not a `Look`
                // field.
                if !barIsInThings { badgeItem.sharedBackgroundVisibility(.hidden).inSideStrip() }
            }
            .sheet(isPresented: $showSettings) { SettingsView(signOut: signOut) }
            // The diagnostics are the badge's own, held rather than tapped, so they open from
            // here as well as from the sheet: a screen that will not draw is still reachable.
            .sheet(isPresented: $showDiagnostics) { DiagnosticsView() }
            // The memory screen is the sheet's Memory section, and also what the offer card
            // above the composer opens, so the chat presents it too.
            .sheet(isPresented: $showMemory) { MemoryView() }
            .sheet(isPresented: $showScreenShare) { ScreenShareSheet() }
            // The pickers the `+` puts up and the sheet over what was picked, on a view of
            // their own so the chat's own sheets and theirs never share one presentation.
            .background {
                if let attachments {
                    Color.clear.modifier(ComposerPickers(attachments: attachments,
                                                         marks: ShareSheet.Marks(image: look.composer.flank.photo, file: look.composer.flank.file)))
                }
            }
        }
        .task {
            #if DEBUG && os(iOS)
            // Before the keyboard is first asked for: a suite that presses the short well asks
            // for the keyboard a phone has, not the Mac's.
            DebugRun.softwareKeyboard()
            #endif
            // The mirror runs on every pass of the loop below, which is what makes the folder
            // current with no push and no turn. It is installed before the first turn of all,
            // not after it: the first-run answer is a turn like any other, and a screen that
            // installed this after sending would leave that one turn's work for whatever cue
            // came next. What a revision's push wakes is put up with the login rather than with
            // this screen (`MemoryWake`, from `TopoApp`).
            harness.onPass = { [memory] in await memory.sync() }
            defer { harness.onPass = nil }
            Perf.mark("chat.appear")
            // The guest and its resident Claude Code are started beside the first read of the log
            // rather than after it: Claude Code takes longer to come up than the log takes to
            // read, and a question asked into a cold app waits for both. This waits for nothing.
            if let guest = harness.guest { Task { await guest.warm() } }
            await harness.refresh()
            Perf.mark("chat.log.read")
            // The row comes back before anything is sent from it: words on their way when the
            // app last went away are the row's again, under the nonce they were first said with,
            // so the way back from a turn that never landed is where it always is.
            row.resume(from: harness)
            // Words on their way when the app last went away go first, under their own nonce.
            if harness.hasWaiting { await harness.retry() }
            // From here the screen stays current and, as primary, answers what the other devices
            // write into the log. A limb's turn also wakes the loop by a silent push (`TurnPush`),
            // which runs its next pass now instead of beside it; the handler stands exactly as
            // long as the loop does, so a push after a sign-out or a takeover reaches nothing.
            // The subscription is saved beside the loop: cheap when it is already there, and a
            // failure costs only the acceleration, so it is not the screen's to report.
            PushWake.install { [harness] in await harness.wake() }
            // A turn that ended in a failure is owed no reply, so nothing waits for one.
            harness.onTurnFailed = { nonce in speaker.endAwaiting(nonce, "the turn failed") }
            defer { PushWake.remove() }
            // A spoken question gets a spoken answer, and the decision is the log's rather than
            // the screen's: behind the lock nothing is drawn, and whether a view's observer runs
            // is the framework's to decide. It fires for a reply this phone wrote and for one
            // another primary wrote that the log brought, once for either.
            // And before it lands: the reply to a spoken turn is read as the guest writes it.
            // Muted, neither is read: the mute is asked as each comes, off the defaults and not
            // this view's copy, which a task started earlier does not see change.
            SpokenReply.follow(harness, speaker: speaker) { Mute.readsAloud() }
            // An open microphone carried behind the lock sends through this screen's own send,
            // and only a session whose destination is a send is carried (`Conversation`).
            conversation.send = { heard in await sendSpoken(heard) }
            conversation.sends = { dictation.sends }
            defer {
                conversation.send = nil
                conversation.sends = nil
                // Sign-out, a takeover, the screen going: nothing here is going to read a reply
                // aloud any more, so nothing keeps the process awake for one.
                harness.onReply = nil
                harness.onWriting = nil
                harness.onTurnFailed = nil
                harness.onTurnFailure = nil
                speaker.settled = nil
                speaker.endAllWaits("the chat stopped answering")
            }
            await withDiscardingTaskGroup { group in
                group.addTask { try? await TurnPush.ensureSubscription() }
                await harness.answering(every: Self.loopInterval)
            }
        }
        .task {
            // The far end of a takeover: another device wrote this one's role as viewer, so it
            // stops answering, forgets its login, and the root shows the viewer screen.
            while !Task.isCancelled {
                if await roleSelector.demotionRecorded() {
                    await takeover.act()
                    return
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        // Topo on the glass wears the model the harness asks and the context of its last reply.
        .onChange(of: harnessFacts, initial: true) { _, facts in
            mascot.harness(model: facts.model, tokens: facts.context, limit: facts.limit)
        }
        // And under the open model slider, the model chosen there, which no turn's events change.
        .onChange(of: sliderChoice, initial: true) { _, chosen in mascot.chosen = chosen }
        // What the microphone has heard so far is written where its session is going: over the
        // draft for a turn that will be sent on the release, after what was written for one that
        // will not.
        .onChange(of: voice.text) { _, text in
            guard voice.owner == .chat, !text.isEmpty, dictation.standing(in: row.text) else { return }
            let written = dictation.written(hearing: text)
            if row.caption(written) { dictation.wrote = written }
        }
        // Typing into a draft the microphone is dictating into ends the dictation, as raising
        // the keyboard ends a spoken turn: what was heard so far stays, and what is typed is not
        // written over by the next caption.
        .onChange(of: row.text) { _, text in
            // Behind the lock the conversation's own sends write the row; nobody is typing.
            guard !conversation.on else { return }
            guard voice.owner == .chat, voice.listening, !dictation.standing(in: text) else { return }
            voice.cancel(.chat)
        }
        // The row holds the turn's words until the turn is in the log, and the log is what ends
        // it: a turn whose reply failed is in the log like any other, so the row clears and the
        // bubble that lands is the one that was being written in. A turn that never reached the
        // log is owed, so the row stays as it is and the outbox sends it again.
        .onChange(of: landed) { _, inTheLog in
            guard inTheLog else { return }
            row.clearIfLanded(in: harness)
        }
        .onChange(of: [String(readAloud), harness.name(of: chosenModel), String(modelsOpen)], initial: true) { ChatStrip.shared.controls = controls }
        // The Things have no field of the chat's in view, so nothing there would lower its keyboard.
        .onChange(of: chatIsShown, initial: true) { _, shown in
            row.isShown = shown
            if !shown { row.typing = false }
        }
        // The keyboard coming up ends a hands-free session: a person who has started typing is
        // not still talking. What was heard stays in the draft, to be finished by hand.
        .onChange(of: row.typing) { _, up in
            guard up else { return }
            if conversation.inFront { conversation.stop("the keyboard came up", sending: false) }
            voice.cancel(.chat)
        }
        // What the look calls the models is what the notice calls them.
        .onChange(of: look.mind, initial: true) { _, mind in harness.mind = mind }
        .onChange(of: scenePhase) { _, phase in
            // A microphone open when the scene goes is dropped, words and all: nobody is holding
            // it, so nothing said into it was meant. One already released is not: its words are
            // being decoded to be sent, and the release's hold carries them behind the lock
            // (`VoiceInput.drop`). A reply plays on — that is what the hold is for — and the press
            // that starts the next one is what stops it. A hands-free spoken turn the lock carries
            // into a call is the exception (`Conversation.scene`).
            conversation.scene(phase)
        }
        .onDisappear {
            if conversation.inFront { conversation.stop("the chat went", sending: false) }
            if !conversation.on { voice.cancel(.chat) }
        }
    }

    /// Whether a control that sends something again stands over the pane (`lineButton`).
    private var lineStands: Bool {
        harness.hasWaiting || (harness.unfinishedWords != nil && !harness.busy)
    }

    /// A control over the pane that sends something again: the line stopped on a failure,
    /// or a turn the guest was cut off answering.
    private func lineButton(_ title: String, _ action: @escaping @MainActor () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Label(title, systemImage: "arrow.clockwise")
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        // The turns scroll behind it, and its own fill lets them through.
        .background(Color(.systemBackground), in: Capsule())
        .font(.footnote)
        .mascotObstacle()
        .padding(.bottom, 8)
    }

    /// What the bar's buttons show and do, here or in the Things' bar (`ChatControls`).
    private var controls: ChatControls {
        ChatControls(readsAloud: readAloud, model: harness.name(of: chosenModel), modelsOpen: modelsOpen,
                     setReadsAloud: { on in
                         readAloud = on
                         SpokenReply.muteChanged(readsAloud: on, speaker: speaker)
                     },
                     setModelsOpen: { open in
                         if !open { modelStop = nil }
                         modelsOpen = open
                     },
                     openSettings: { showSettings = true }, openDiagnostics: { showDiagnostics = true })
    }

    /// The mute and the model, at the bar's leading edge or in the side strip, each an item of its own (`ChatBar`), so
    /// neither shares the other's glass. The model's control opens the slider and shuts it.
    /// Muting ends what is being read and what was waited for, as Stop does; a reply that lands
    /// muted is read by nobody (`SpokenReply`).
    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            ChatBar.Mute(readsAloud: readAloud,
                         setReadsAloud: controls.setReadsAloud)
        }
        .inSideStrip()
        // The bar draws neighbouring items on one piece of glass; the room between them is the
        // bar's to give, so it is not a `Look` field.
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItem(placement: .topBarLeading) {
            ChatBar.ModelButton(chosen: harness.name(of: chosenModel), open: modelsOpen,
                                setOpen: controls.setModelsOpen)
        }
        .inSideStrip()
    }

    /// The model the setting names, which is what the slider's knob is on and not what a debug
    /// build's pin makes of it.
    private var chosenModel: ClaudeModel { ClaudeModel(setting: modelSetting) ?? .default }

    /// The model chosen on the model slider while it is open, which is the head Topo wears under
    /// it in every build and through a turn (`Mascot.chosen`); nil while it is shut.
    private var sliderChoice: String? { modelsOpen ? chosenModel.rawValue : nil }

    /// The middle of the bar, between the controls and the badge: what the chat says it is doing
    /// (`ChatNotices`), or what a new install is still fetching and preparing (`SetupMeter`);
    /// `Setup.middle` says which. The item is there only while there is something to draw: an
    /// item the bar first laid out empty is one it never draws, whatever it later holds.
    @ToolbarContentBuilder private var middle: some ToolbarContent {
        if let middle = Setup.middle(said: shownNotices, standing: standingSetup) {
            ToolbarItem(placement: .principal) {
                switch middle {
                case .notices(let said): ChatNotices(notices: said)
                case .meter(let lines): SetupMeter(lines: lines)
                }
            }
        }
    }

    /// The model slider on its glass, which comes down from the top of the chat's
    /// leading edge while its control has it open, over the top of the transcript. A stop sets the
    /// harness's model, which is the setting.
    @ViewBuilder private var modelSlider: some View {
        if modelsOpen {
            ChatBar.Drop(models: ClaudeModel.allCases.map { .init(id: $0.rawValue, name: harness.name(of: $0)) },
                         chosen: chosenModel.rawValue,
                         choose: { alias in
                             if let model = ClaudeModel(setting: alias), model != harness.model { harness.model = model }
                         },
                         stop: { modelStop = $0 })
        }
    }

    /// The harness's notices, or in a debug build the fixture `TOPO_DEBUG_NOTICES` names.
    private var shownNotices: ChatNotices.Said {
        #if DEBUG
        if let fixture = DebugRun.notices { return fixture }
        #endif
        return ChatNotices.Said(harness)
    }

    /// The mark at the trailing edge, and what the spoken-turn test reads off it.
    private var badgeItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            TopoBadge(openSettings: { showSettings = true },
                      openDiagnostics: { showDiagnostics = true })
                #if DEBUG
                // What the spoken-turn UI test decodes: the last spoken turn, its reply, and
                // what the speaker did with it, as JSON (`DebugRun.ChatReport`).
                .accessibilityIdentifier(DebugRun.chatReportIdentifier)
                .modifier(ChatReported(report: DebugRun.chatReport(spoken: spokenNonce, turns: harness.turns,
                                                                   error: harness.error, speaker: speaker.report,
                                                                   voice: speaker.voice.state,
                                                                   facing: mascot.facing, clearance: look.mascot.clearance,
                                                                   placed: look.mascot,
                                                                   overridePlacement: Tuning.shared.placement,
                                                                   overridePin: Tuning.shared.pin,
                                                                   jumpCrossings: jumpCrossings,
                                                                   opened: debugOpened,
                                                                   guestHome: GuestImages.Mounts.shared.home,
                                                                   model: harness.model),
                                       mascot: mascotReport, edges: paneEdges, holds: paneHolds))
                #endif
        }
    }

    /// The far end of a takeover, built here for the same reason as the way out below.
    private var takeover: Takeover {
        Takeover(moveEpoch: { LoginLife.shared.moveEpoch() }, forgetShares: { ShareStore.shared()?.close() }, demoteHarness: { await harness.demote() }, acceptDemotion: { roleSelector.acceptDemotion() },
                 stopSpeaking: { speaker.stop() }, forgetMemory: { memory.forget() },
                 runTeardowns: { LoginLife.shared.runTeardowns() },
                 forgetSurfaces: { SurfaceReloader.shared.forget(SurfaceStore.shared(), because: .takeover) },
                 forgetConnections: { connections.forget() },
                 forgetLogin: { signIn.signOut(unfinished: connections.unforgotten) })
    }

    /// The way out, built here because this is where the things it ends are in scope, and
    /// handed to the settings sheet. The far end of a takeover, below, ends the same things by
    /// its own path, since a demotion writes what is waiting into the log first.
    private var signOut: SignOut {
        SignOut(moveEpoch: { LoginLife.shared.moveEpoch() }, stopSpeaking: { speaker.stop() }, forgetShares: { ShareStore.shared()?.close() }, forgetHarness: { await harness.forget() },
                forgetMemory: { memory.forget() }, runTeardowns: { LoginLife.shared.runTeardowns() }, forgetSurfaces: { SurfaceReloader.shared.forget(SurfaceStore.shared(), because: .signOut) },
                forgetConnections: { connections.forget() },
                forgetLogin: { signIn.signOut(unfinished: connections.unforgotten) })
    }

    /// What a session of the microphone heard, sent where the session was going when it began
    /// (`Dictation`). One begun over the row is written after what was there and sends nothing:
    /// the send in the glass sends it, as the typed turn it is.
    private func heard(_ heard: String, _ going: Dictation) async {
        guard going.sends else {
            // What the session last wrote is the screen's to know, where its captions went; a
            // draft typed into since is left as it is.
            var session = going
            if dictation.over == going.over { session.wrote = dictation.wrote }
            guard session.standing(in: row.text) else { return }
            let written = session.written(hearing: heard)
            if row.caption(written), dictation.over == going.over { dictation.wrote = written }
            return
        }
        await sendSpoken(heard)
    }

    private func sendSpoken(_ heard: String) async {
        // The caption goes; a turn the row is holding on its way stays, whatever was heard.
        row.endCaption()
        guard !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        #if DEBUG
        if DebugRun.keepsSpoken() {
            DebugRun.say("heard, not sent: \(heard)")
            return
        }
        #endif
        // The reply to this will be read aloud, so the process is held open from here, the wait
        // taking over from the release's hold: the turn is written, asked and answered behind
        // the lock. Nothing is held for a reply that could not be heard anyway — the setting
        // off, or a voice that is not resident.
        // The wait says whether the reply will be read aloud, which is what marks the turn as
        // spoken; whether the process is being kept running for it is its own answer, and this
        // screen states no condition of its own either way. The mute is asked of the defaults at
        // the send, not of this view's copy: the open microphone sends through the closure the
        // chat's task installed when the screen appeared, and once what holds the chat draws it
        // again that closure's copy of the view no longer sees the mute change (#793).
        // What was heard stands in the row as the turn on its way, rather than vanishing between
        // the release and the log: the bubble being written in is the bubble that lands.
        guard let nonce = row.send(heard: heard, via: harness) else { return }
        // Said into the microphone: its hearing is part of its time (`topo perf`).
        Perf.mark("turn.spoken \(Harness.turnMark(nonce))")
        if speaker.awaitReply(nonce, readAloud: Mute.readsAloud()).spoken { harness.markSpoken(nonce) }
        #if DEBUG
        spokenNonce = nonce
        #endif
        await harness.retry()
    }

    /// The name of the space both edges are measured in.
    private static let space = "chat"

    /// The transcript, and where its content ends and where its own top edge is.
    @ViewBuilder private func transcript(_ draft: Draft) -> some View {
        let queued = row.queued(in: harness)
        let turns = shownTurns, writing = shownReply
        let drawn = !turns.isEmpty || writing != nil || draft.drawer == .row || !queued.before.isEmpty || !queued.after.isEmpty
        let view = TranscriptView(turns: turns, writing: writing, notice: harness.notice,
                                  // Holding one of Topo's turns says it again, which is how a
                                  // typed turn's reply — never read aloud as it lands — is heard.
                                  replay: Replay(speaking: speaker.speaking,
                                                 canSpeak: speaker.voice.ready,
                                                 say: { [speaker] in speaker.speak($0.text, reply: $0.ref) },
                                                 stopSpeaking: { [speaker] in speaker.stop() }),
                                  actions: turnActions,
                                  draft: draft, queued: queued, line: lineActions, stopped: harness.repliesStopped,
                                  answer: row.answer(in: harness), cue: speaker.cue,
                                  work: shownWork, liveWork: look.work.shown ? work?.live : nil,
                                  writingWork: look.work.shown ? shownWriting : nil, workOpened: work?.opened,
                                  askStep: look.work.shown ? askStep : nil, rowNonce: row.sent,
                                  jumps: jumps, lineStands: lineStands)
            // Until the first read of the log returns, the empty page says it is being read. A
            // read that failed says so in the bar, and the loop's next pass reads again.
            .overlay {
                if ReadingLog.stands(read: transcriptRead, drawn: drawn) { ReadingLog().allowsHitTesting(false) }
            }
            // An image in a reply is read as the guest reads it, once there is a guest.
            .environment(\.replyImages, GuestImages.reader(epoch: GuestImages.Mounts.shared.epoch))
            #if DEBUG
            .recordingLinks { debugOpened.append($0) }
            // The landing fixture's reply lands a moment after a row is first opened.
            .task(id: work?.opened.rows.isEmpty) {
                guard DebugRun.lands(), !debugLanded, work?.opened.rows.isEmpty == false else { return }
                try? await Task.sleep(for: .seconds(1))
                debugLanded = true
            }
            #endif
        view
            // Where the transcript stops drawing, measured down from the transcript's own
            // top edge. `contentOffset` is the content's y at the top of the scroll view's
            // frame, which reaches under the navigation bar; taking the top inset off puts
            // the number back at the edge of the frame this view was laid out in, which is
            // what `PaneEdges.transcriptTop` is measured for. The stack's own trailing padding comes
            // off with it: those points are content and draw nothing, so a pane over them
            // is a pane over nothing.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height - geometry.contentOffset.y
                    - geometry.contentInsets.top - look.transcript.spacing
            } action: { _, bottom in paneEdges.contentBottom = bottom }
            // Whether the way back to the newest turn is offered: a `Bool` off the same geometry,
            // so the action runs when a scroll crosses the line and at none of its other frames.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                JumpToLatest.shown(geometry, screens: look.composer.jumpScreens)
            } action: { _, shown in
                jumpShown = shown
                #if DEBUG
                jumpCrossings += 1
                #endif
            }
            .topEdge(in: Self.space) { paneEdges.transcriptTop = $0 }
            .onChange(of: look.composer.presenceRise, initial: true) { _, rise in paneEdges.rise = rise }
    }

    /// The pane is drawn whole whatever the transcript's geometry: the microphone is open, the
    /// pane's field holds focus, which is the keyboard asked for, or Topo sits on the glass.
    private var paneHolds: PaneEdges.Holds {
        .init(open: micState.open, keyboard: focused, topo: look.mascot.placement == .glass)
    }

    /// What the composer's `+` offers: a file and a photo where the app made the attachments, the
    /// camera where the phone has one, the way to share the screen (the chat's own sheet), and
    /// none of those where the app made none; and the way to the Things, which is always here since
    /// a long notice takes the bar's button's room.
    private var composerMenu: ComposerMenu {
        guard let attachments else { return ComposerMenu(showThings: toThings) }
        var menu = ComposerMenu(attachFile: { attachments.pick(.file) }, choosePhoto: { attachments.pick(.photo) }, showThings: toThings)
        if attachments.hasCamera { menu.takePhoto = { attachments.pick(.camera) } }
        menu.shareScreen = { showScreenShare = true }
        return menu
    }

    /// What the glass draws the microphone from: `VoiceInput`'s four facts and the speaker's one.
    private var micState: Composer.MicState {
        Composer.MicState(voice, speaking: speaker.speaking)
    }

    /// The glass under the transcript. What the microphone is doing is four facts read off
    /// `VoiceInput` here, with whether Topo is speaking, and drawn there; the press is handed
    /// straight back to `MicPress.gesture` with the state the composer drew it in, which is the
    /// whole of this screen's part in a session. Its own top edge is read off its
    /// geometry rather than worked out, so the offer card above it and the keyboard's rise move
    /// the edge the presence is read against.
    @ViewBuilder private func composer(_ draft: Draft, room: CGFloat?) -> some View {
        let view = PresentPane(edges: paneEdges, holds: paneHolds) { presence in
                   Composer(draft: draft, mic: micState, presence: presence,
                            // Hold to talk and release to send; a tap opens the microphone until
                            // the next press. The session logic is `VoiceInput`'s and the routing
                            // `MicPress`'s; this only says where what a press hands back goes,
                            // which is settled as the session begins and kept to its end: each
                            // press carries it by value, so a later session's is never this one's.
                            micPressed: { down, drawn in
                                // A thumb on the microphone shuts the slider: Topo goes home, and
                                // the bar's middle is the notices' again for the turn.
                                if down {
                                    modelsOpen = false
                                    modelStop = nil
                                }
                                var going = dictation
                                if Dictation.begins(down: down, drawn: drawn) {
                                    going = .beginning(row: draft.row, inFlight: draft.state == .inFlight, written: row.text)
                                    dictation = going
                                }
                                micPress.gesture(down, drawn: drawn, speaker: speaker, voice: voice,
                                                 dictating: !going.sends,
                                                 speaks: going.sends && readAloud,
                                                 pressed: { conversation.pressed() },
                                                 send: { await heard($0, going) })
                            },
                            micHeld: { micPress.hold() },
                            micReport: micReport,
                            focused: { focused = $0; ThingsDesk.shared.chatIsWritten = $0 },
                            room: room)
        }
            .environment(\.composerMenu, composerMenu)
        view.topEdge(in: Self.space) { paneEdges.paneTop = $0 }
    }

    /// What the chat's harness says of the model and the context, for Topo: the model the debug
    /// build's pin makes of the setting, since that is the model that answers.
    private var harnessFacts: HarnessFacts {
        let setting = ClaudeModel(setting: modelSetting) ?? .default
        let limit = harness.window.map { Compaction.threshold(window: $0, setting: Compaction.Setting(kept: compactAt)) }
        return HarnessFacts(model: ClaudeModel.effective(setting).rawValue, context: harness.context, limit: limit)
    }

    private struct HarnessFacts: Equatable {
        var model: String
        var context: Int?
        /// The tokens the context is compacted at, once a reply has said the window.
        var limit: Int?
    }

    /// Whether what the transcript draws is the log's: once it has been read, or at once for a
    /// debug build's fixture.
    private var transcriptRead: Bool {
        #if DEBUG
        if DebugRun.transcript() != nil { return true }
        #endif
        return harness.hasRead
    }

    /// The turns the transcript draws: the log's, or in a debug build launched with
    /// `TOPO_DEBUG_TRANSCRIPT` the fixture it names. The harness's own array where nothing is
    /// drawn after it, which the transcript compares with the last at once.
    private var shownTurns: [Turn] {
        #if DEBUG
        if let fixture = DebugRun.transcript() {
            guard DebugRun.lands() else { return fixture }
            return DebugRun.landing(fixture, landed: debugLanded, writing: Self.writingRef).filter { $0.nonce != TranscriptView.writingNonce }
        }
        #endif
        let behind = row.behind(in: harness)
        return behind.isEmpty ? harness.turns : harness.turns + behind
    }

    /// The reply being written, drawn after them.
    private var shownReply: Turn? {
        #if DEBUG
        if let fixture = DebugRun.transcript() {
            guard DebugRun.lands() else { return nil }
            return DebugRun.landing(fixture, landed: debugLanded, writing: Self.writingRef).last { $0.nonce == TranscriptView.writingNonce }
        }
        #endif
        // What is being written for words not in the log yet is drawn under those words.
        guard let writing = harness.writing, !writing.isEmpty, !harness.writingAhead else { return nil }
        // The guest's own reply's row reads its pictures from the guest; a hub's stream's row reads none.
        let ref = harness.guestWriting == nil ? Self.streamingRef : Self.writingRef
        return Turn(ref: ref, parents: [], role: .assistant, text: writing, at: Date(), nonce: TranscriptView.writingNonce)
    }

    /// Asks the hub for a call in full, by the turn's nonce and the call's id.
    private var askStep: (@MainActor (String, String) -> Void)? {
        guard let work else { return nil }
        return { nonce, id in work.ask(id, of: nonce) }
    }

    /// The nonce of the turn the reply being written answers: the hub's stream the row draws
    /// (`Harness.streamedNonce`), which the next turn's steps beginning does not move, else
    /// `TurnWork.latest`, or the landing fixture's last turn of the person's until its reply lands.
    private var shownWriting: String? {
        #if DEBUG
        if DebugRun.lands(), !debugLanded { return shownTurns.last(where: { $0.role == .person })?.nonce }
        #endif
        if harness.guestWriting == nil, let nonce = harness.streamedNonce { return nonce }
        return work?.latest
    }

    /// What the guest did before each reply, by the person's nonce: this device's `TurnWork`, or
    /// in a debug build launched with `TOPO_DEBUG_WORK` the fixture's steps under the fixture
    /// transcript's last turn of the person's.
    private var shownWork: [String: [WorkStep]] {
        guard look.work.shown else { return [:] }
        #if DEBUG
        if let fixture = DebugRun.work(), let last = shownTurns.last(where: { $0.role == .person }) {
            return [last.nonce: fixture]
        }
        #endif
        return work?.steps ?? [:]
    }

    /// The row the reply is drawn in while the guest writes it (`Harness.writing`): no turn of
    /// the log's, so no device's sequence can name it.
    private static let writingRef = TurnRef(device: DeviceID("writing"), sequence: 0)
    /// The row a hub's reply is drawn in while it streams (`Harness.streamedWriting`).
    private static let streamingRef = TurnRef(device: ReplyOrigin.streaming, sequence: 0)

    /// Where Topo stands, into the badge's debug report, off the view update it arrives in. Nil in
    /// a release build, which reports nothing.
    /// What the roam reports, in every build: whether he stands anywhere, which the first-run
    /// line reads; and in a debug build the whole report, for the badge.
    private var mascotReported: ((MascotRoam.Report) -> Void)? {
        { report in
            Task { @MainActor in
                if topoNowhere != report.hidden { topoNowhere = report.hidden }
                #if DEBUG
                mascotReport.report = report
                #endif
            }
        }
    }

    /// What the UI suites decode off the microphone after a press. A debug build only, so
    /// VoiceOver on a release build hears the label alone.
    private var micReport: String? {
        #if DEBUG
        return voice.debugReport
        #else
        return nil
        #endif
    }

    private func send() {
        voice.cancel(.chat)
        guard row.send(via: harness) != nil else { return }
        Task { await harness.retry() }
    }

    /// What holding a turn in the transcript offers. Holding one of the person's own puts its
    /// words back into the row: the log is append-only, so this edits what is said next and never
    /// the turn that was said. It is offered only while the row is free to take them — the row
    /// draws the words being sent until they land or are taken back — and `NextTurn.edit` refuses
    /// them over a turn on its way whether or not the item is there.
    private var turnActions: TurnActions {
        guard !row.sending(in: harness) else { return TurnActions() }
        let take: @MainActor (Turn) -> Void = { [row, harness] in row.edit($0, in: harness) }
        return TurnActions(edit: take)
    }

    /// The person's next turn, as the glass's field and the row at the end of the transcript
    /// draw it. What is written and whether the keyboard is asked for are `NextTurn`'s own
    /// state, bound both ways; the rest is read off it and off the log, and `row` is the form
    /// the pane is in.
    private func draft(row form: Bool) -> Draft {
        let bindable = Bindable(row)
        return Draft(text: bindable.text, typing: bindable.typing,
                     sending: row.sending(in: harness), row: form, send: send, edit: editSending,
                     margin: row.margin(in: harness), cancel: cancelSending, resend: resend)
    }

    /// The margin's resend: the stopped line goes again from its head under the nonces it
    /// already carries, as the button under the transcript sends it.
    private func resend() {
        Task { await harness.retry() }
    }

    /// The margin beside a queued turn: its cancel, by the turn's nonce, and the line's resend.
    private var lineActions: LineActions {
        LineActions(cancel: { nonce in
            Task {
                // Not words the row has taken up meanwhile (`NextTurn.resume`): those are the
                // row's to take back, and a row holding words on no line is stuck on them.
                guard await harness.withdraw(nonce, unsent: true, while: { row.sent != nonce }) else { return }
                // Nothing is coming for a turn that was never said, so nothing waits for it.
                speaker.endAwaiting(nonce, "the turn was cancelled")
            }
        }, resend: resend, askAgain: { [harness] ref in Task { await harness.answerAgain(ref) } })
    }

    /// The margin's cancel beside the row's own turn: it comes off the line and its words go
    /// with it, so it is never sent. Nil where the row offers no way back.
    private var cancelSending: (@MainActor () -> Void)? {
        guard row.canWithdraw(in: harness) else { return nil }
        return {
            Task {
                guard let taken = await row.cancel(via: harness) else { return }
                speaker.endAwaiting(taken, "the turn was cancelled")
            }
        }
    }

    /// The turn the row is holding is in the log — answered, or answered by nothing, which are
    /// the same thing to the row: the words are said either way and a second send would be a
    /// second turn.
    private var landed: Bool {
        guard let sent = row.sent else { return false }
        return harness.said(sent)
    }

    /// The way back from a turn that never reached the log: the words come off the line and stay
    /// in the row to be changed, so what is said again is one turn under one nonce. Nil while
    /// there is nothing to take back, which is what leaves the row with no way out of a turn that
    /// is genuinely on its way.
    private var editSending: (@MainActor () -> Void)? {
        guard row.canWithdraw(in: harness) else { return nil }
        return {
            Task {
                guard let taken = await row.withdraw(via: harness) else { return }
                // Nothing is coming for a turn that was never said, so nothing waits for it.
                speaker.endAwaiting(taken, "the turn was taken back")
            }
        }
    }
}

/// What the chat says it is doing, in the navigation bar beside the badge rather than over the
/// composer: the turn in flight and where it is, the last failure, and something that went right
/// but not the usual way. They are there to be read when something is slow or wrong, and the
/// glass under the transcript is the controls'. The bar is above the transcript's frame, which is
/// where Topo's room starts, so none of them is his obstacle.
struct ChatNotices: View {
    /// What there is to say, read off the harness.
    struct Said: Equatable {
        var busy = false
        var status: String?
        /// How many turns are on the line, the one in flight included.
        var waiting = 0
        var error: String?
        var info: String?

        /// The one notice the bar shows. The bar holds one, so they take turns: a failure first,
        /// since it is what needs doing something about; then the turn in flight; then a turn
        /// that went right another way, which a later turn's progress replaces.
        var notice: Notice? {
            if let error { return .trouble(error) }
            if busy { return .progress(status ?? "Working…", queued: waiting > 1 ? "· \(waiting - 1) waiting" : nil) }
            if let info { return .info(info) }
            return nil
        }

        /// Whether there is anything to say.
        var any: Bool { notice != nil }
    }

    enum Notice: Equatable {
        /// The last failure, in the look's trouble colour.
        case trouble(String)
        /// Where the turn in flight is — a spinner alone reads as nothing — and the turns behind it.
        case progress(String, queued: String?)
        /// Something that went right but not the usual way.
        case info(String)

        /// Whether it is read whole beside the button to the Things on the narrowest phone: where a
        /// turn is, with none behind it, and a turn gone to another device by a short name, which
        /// stands until the next is sent. A failure and a count are longer.
        var isShort: Bool {
            switch self {
            case .trouble: false
            case .progress(_, let queued): queued == nil
            case .info(let words): words.count <= 40
            }
        }
    }

    let notices: Said
    /// The most lines the notice takes; nil only where a test lays it out unbounded, to hold that
    /// the bound cut nothing.
    var lineLimit: Int? = ChatNotices.lines
    @Environment(\.look) private var look

    /// What the UI suite finds the notices by.
    static let identifier = "topo-notices"

    /// The most lines the notice takes: the bar holds two beside the badge, and every notice the
    /// harness writes fits two at the largest `noticeFont` on the narrowest phone, drawn no
    /// smaller than `look.transcript.noticeLeastScale` of it.
    static let lines = 2

    /// The largest text setting the notices follow. The bar is a fixed height, so past this the
    /// words would reach down over the transcript; the system's own bar titles stop growing too.
    static let largestType = DynamicTypeSize.xLarge

    var body: some View {
        Group {
            switch notices.notice {
            case .trouble(let error):
                Text(error).foregroundStyle(look.transcript.trouble)
            case .progress(let where_, let queued):
                HStack {
                    ProgressView()
                    // One text, so the turns behind wrap with the status and take no width of
                    // their own beside it: between the bar's controls and the badge there is not
                    // the room for the longest status in two lines and a count beside it.
                    if let queued {
                        Text("\(Text(where_)) \(Text(queued).foregroundStyle(look.transcript.caption))")
                    } else {
                        Text(where_)
                    }
                }
            case .info(let info):
                Text(info).foregroundStyle(look.transcript.caption)
            case nil:
                EmptyView()
            }
        }
        .font(look.transcript.noticeFont)
        .lineLimit(lineLimit)
        // Between the bar's controls and the badge there is not the room for the longest notice
        // at the largest font in two lines, so one that does not fit is drawn smaller before
        // any of it is cut.
        .minimumScaleFactor(look.transcript.noticeLeastScale)
        .truncationMode(.tail)
        .dynamicTypeSize(...Self.largestType)
        .multilineTextAlignment(.center)
        // The bar offers its item one line; a notice is read whole, wrapping below it.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(Self.identifier)
    }
}

extension ChatNotices.Said {
    @MainActor init(_ harness: Harness) {
        self.init(busy: harness.busy, status: harness.status, waiting: harness.waiting.count,
                  error: harness.error, info: harness.info)
    }
}

/// The composer's pane, handed the presence it is drawn at: the view that reads the
/// transcript's edges (`PaneEdges`), so what a scroll near the end runs again is the pane.
private struct PresentPane<Pane: View>: View {
    let edges: PaneEdges
    let holds: PaneEdges.Holds
    @ViewBuilder let pane: (Double) -> Pane

    var body: some View { pane(edges.presence(holds)) }
}

#if DEBUG
/// The chat's report on the badge with what moves at every frame put in it — where Topo stands,
/// the pane's edges, the runs counted — here so that a frame runs this modifier again and not the
/// chat. The report is held behind a pointer (`DebugRun.HeldReport`): it is kilobytes, and what is
/// kept inline on this screen is copied through the main thread's stack.
private struct ChatReported: ViewModifier {
    let report: DebugRun.HeldReport
    let mascot: DebugRun.MascotReported
    let edges: PaneEdges
    let holds: PaneEdges.Holds

    func body(content: Content) -> some View {
        content.accessibilityValue(DebugRun.encoded(report, mascot: mascot.report, presence: edges.presence(holds),
                                                    contentBottom: edges.reportedBottom))
    }
}
#endif

private extension View {
    /// One view's top edge in a named space, reported as it moves. `onGeometryChange` rather
    /// than a `GeometryReader` behind the view: it is the view's own geometry, read after every
    /// layout, where a reader in a background reports the size it is given and can be read
    /// before there is one.
    func topEdge(in space: String, _ report: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minY } action: { report($0) }
    }
}

/// Which replies are read aloud as they land: one continuing from a turn this screen sent from
/// the microphone. A reply names that turn among its parents, not necessarily first: `answerPending`
/// joins every head of a forked log, sorted by ref, so another device's turn can come before it.
enum ReadAloud {
    /// The nonce of the spoken turn `reply` answers, or nil when it answers none.
    static func spokenTurn(answeredBy reply: Turn, in turns: [Turn], spoken: Set<String>) -> String? {
        guard reply.role == .assistant, !spoken.isEmpty else { return nil }
        return reply.parents.lazy
            .compactMap { ref in turns.first { $0.ref == ref } }
            .first { $0.role == .person && spoken.contains($0.nonce) }?
            .nonce
    }
}

/// Reads a reply that waited for the microphone once the microphone closes, however it closed —
/// a release, the keyboard, the scene going, a reset, a refused reopen — by watching
/// `VoiceInput.busy`. Not a view, so it runs behind the lock and whether or not the chat is drawn;
/// the app wires it once (`wire`), which is also what answers the speaker's question.
/// A press closes the microphone too and says so itself (`MicPress`), so the reply does not wait
/// on the watch's hop. It tells the speaker of an opening too, so the keeper's bed dips under a
/// microphone whatever opened it.
@MainActor
enum MicrophoneWatch {
    /// The speaker's question answered with `busy` — no reply is read into a microphone open or
    /// opening, whoever opened it — and the watch started.
    static func wire(_ voice: VoiceInput, _ speaker: Speaker) {
        speaker.microphoneOpen = { [weak voice] in voice?.busy ?? false }
        start(voice, speaker)
    }

    static func start(_ voice: VoiceInput, _ speaker: Speaker) {
        withObservationTracking {
            _ = voice.busy
        } onChange: { [weak voice, weak speaker] in
            // Called as the value is about to change, so the answer is read on the next turn. An
            // open still in flight is neither: the microphone has closed once neither stands, a
            // reopen the speaker was never told of included.
            Task { @MainActor in
                guard let voice, let speaker else { return }
                if voice.listening { speaker.microphoneListening() } else if !voice.busy { speaker.microphoneClosed() }
                start(voice, speaker)
            }
        }
    }
}

/// Whether replies to spoken turns are read aloud: the glass's mute, kept in the defaults.
enum Mute {
    static let key = "readAloud"

    /// Read aloud unless muted: a phone that has never been asked reads them.
    static func readsAloud(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }
}

private extension View {
    #if DEBUG
    /// Over a debug build's fixture transcript (`TOPO_DEBUG_TRANSCRIPT`), a tap on a reply's
    /// link is handed to `record` and opens nothing, so a UI suite reads which taps were a
    /// link's. Anywhere else this is the view, and a link opens as the system opens one.
    @ViewBuilder func recordingLinks(_ record: @escaping @MainActor (URL) -> Void) -> some View {
        if DebugRun.transcript() != nil {
            environment(\.openURL, OpenURLAction { url in
                record(url)
                return .handled
            })
        } else {
            self
        }
    }
    #endif
}

/// A spoken turn's reply read aloud: the chat's `Harness.onReply`, answering whether the harness
/// is done with the reply.
@MainActor
enum SpokenReply {
    /// The chat's handlers for a spoken turn, as the screen installs them while it answers.
    static func follow(_ harness: Harness, speaker: Speaker, readsAloud: @escaping @MainActor () -> Bool) {
        wire(harness: harness, speaker: speaker, readsAloud: readsAloud)
        // A spoken turn that failed for the person sounds so: the speaker cues `failed` for a
        // wait standing for it, before the wait ends, and ends a reply it was reading with it.
        harness.onTurnFailure = { nonce in speaker.turnFailed(nonce) }
        // A turn that ended in a failure, or whose reply the guest finished with iCloud behind,
        // is owed no reply from the log, so nothing waits for one.
        harness.onTurnFailed = { nonce in speaker.endAwaiting(nonce, "the turn failed") }
    }

    /// The harness's reply and the guest's writing of it handed to the speaker, and the speaker's
    /// settling handed back, as the chat has them. `readsAloud` is asked each time: muted, a
    /// reply that lands is read by nobody (`read`), and what the guest writes is not read as it
    /// comes — and that is all a muted delta does, so a reply stopped by the mute stays stopped
    /// (`Speaker` keeps the turn it stopped) and is not begun again from the top when the mute
    /// is lifted.
    static func wire(harness: Harness, speaker: Speaker, readsAloud: @escaping @MainActor () -> Bool) {
        harness.onReply = { reply in
            read(reply, harness: harness, speaker: speaker, muted: !readsAloud())
        }
        harness.onWriting = { text, nonce in
            guard let text else { return speaker.writingEnded(nonce) }
            if readsAloud() { speaker.speak(writing: text, answering: nonce) }
        }
        speaker.settled = { nonce in harness.answeredAloud(nonce) }
    }

    /// The mute pressed: muting ends what is being read and what was waited for, as Stop does.
    static func muteChanged(readsAloud: Bool, speaker: Speaker) {
        // What the button asked for beside what the setting reads back, so a log says which of
        // the two held a stale value.
        AudioLog.say("mute pressed: \(readsAloud ? "read replies aloud" : "mute replies"); the setting reads \(Mute.readsAloud() ? "read aloud" : "muted")")
        if !readsAloud { speaker.stop() }
    }

    static func read(_ reply: Turn, harness: Harness, speaker: Speaker, muted: Bool = false) -> Bool {
        // The mark is the decision, made at the release: a reply whose turn is marked is read,
        // unless the person has muted replies since, which is them saying they will not hear it.
        guard let asked = harness.spokenTurn(answeredBy: reply) else { return true }
        if muted {
            speaker.endAwaiting(asked, "replies are muted")
            harness.answeredAloud(asked)
            return true
        }
        // Only a reply the speaker took is read: one it refused is still owed, so the turn stays
        // marked spoken and the next pass offers the reply again.
        guard speaker.speak(reply.text, answering: asked, reply: reply.ref) else { return false }
        // A reply waiting for the microphone keeps its turn marked until it is read
        // (`Speaker.settled`), so one the session refuses when the microphone closes is still owed.
        if !speaker.replyWaitsForMicrophone(asked) { harness.answeredAloud(asked) }
        return true
    }
}

extension Composer.MicState {
    /// What the chat's glass draws: the four facts read off `VoiceInput`, and whether the
    /// speaker is reading a reply.
    @MainActor init(_ voice: VoiceInput, speaking: Bool) {
        self.init(canListen: voice.canListen, listening: voice.listening, owner: voice.owner,
                  handsFree: voice.handsFree, speaking: speaking)
    }
}

/// The chat's press on the microphone, routed by the state the composer drew it in. While Topo
/// is speaking the button is Stop (`Composer.MicState.Appearance.stop`): the press ends the reply
/// and opens nothing, and its release is that press's own, so it reaches no session either, even
/// though the button is the microphone again by then. A press on the closed microphone stops a
/// reply still being read, so the microphone does not hear the speaker, and goes to `VoiceInput`;
/// one on the open microphone goes to `VoiceInput` alone, and closing it lets a reply that waited
/// for it be read (`Speaker.microphoneClosed`).
///
/// Every decision is made in the gesture's callback, in the order the callbacks come, and only
/// the call into `VoiceInput` is left to a task: a stop is over before the callback returns and
/// its release spawns nothing, so no scheduling of the tasks can put a release in front of its
/// press or turn one kind of press into the other.
@MainActor
final class MicPress {
    /// The last press down was a stop, so the release that follows it is one too. Set afresh on
    /// every press, so a release the gesture never delivered strands nothing.
    private var stopping = false
    /// The long press fired on the press now down (`hold`): its release is a hold, and without
    /// it a tap. Cleared at every press down.
    private var heldDown = false

    /// The microphone's long press of `VoiceInput.tapLimit` fired with the thumb still down: the
    /// release that follows is a hold. A stop's press has none to be.
    func hold() {
        if !stopping { heldDown = true }
    }

    /// The gesture's own call, as the finger lands or lifts, with the state the composer drew
    /// the button in: the press is what the person saw, not what the speaker says by the time
    /// the callback runs. Answers the task carrying the press to `VoiceInput`, and nil for a stop
    /// and its release, which reach nothing. What a release heard is handed to `send`; with
    /// `dictating`, `send` writes it into the row rather than sending it, so the release sounds
    /// no cue — nothing went — and only the microphone's own `listening` is heard.
    /// `held` overrides the verdict `hold` recorded, for a caller that knows it.
    @discardableResult
    func gesture(_ down: Bool, held: Bool? = nil, drawn: Composer.MicState, speaker: Speaker, voice: VoiceInput,
                 dictating: Bool = false, speaks: Bool = false,
                 pressed: @MainActor () -> Void = {},
                 send: @escaping @MainActor (String) async -> Void) -> Task<Void, Never>? {
        guard down else {
            if stopping {
                stopping = false
                return nil
            }
            // Every press but Stop's ends a conversation in front before it reaches the session
            // (`Conversation.pressed`); Stop's keeps it listening.
            pressed()
            // A release whose words will be read a reply is held from the thumb coming up, not
            // from the send after the final transcription: a lock in between would otherwise
            // suspend the process with the turn half made. Taken here, in the gesture's callback,
            // and let go as the send takes its turn's wait (`Speaker.sending(under:)`), or once
            // a send that took none returns.
            let release = speaks ? speaker.releasing() : nil
            // The gesture's verdict, taken here in the callback: whatever the task waits on, the
            // release is the hold or the tap the thumb made.
            let held = held ?? heldDown
            heldDown = false
            return Task {
                defer { release.map { speaker.released($0, "its send took no wait") } }
                let heard = await voice.pressUp(as: .chat, held: held)
                speaker.microphoneClosed()
                // Nil is a tap that left the microphone open, or a release that reached no
                // session: neither sends, and neither sounds.
                guard let heard else { return }
                if !dictating { speaker.sounded(release: heard) }
                speaker.sending(under: release)
                await send(heard)
            }
        }
        stopping = drawn.appearance == .stop
        heldDown = false
        if !stopping { pressed() }
        // A press on a closed microphone stops what is being read, so the mic does not hear it.
        // One on the open microphone leaves the speaker alone: nothing is read while it is open,
        // and a reply waiting for it to close is read once this press closes it.
        let opens = !stopping && !drawn.open
        if stopping {
            speaker.stop()
        } else if opens {
            // From here to `pressDown`'s answer the microphone is opening, and nothing is read.
            speaker.microphoneOpening()
        }
        if stopping { return nil }
        // A press on the open microphone closes it and sends what it heard, so it is that send's
        // release and is held the same way.
        let release = speaks && drawn.open ? speaker.releasing() : nil
        return Task {
            defer { release.map { speaker.released($0, "its send took no wait") } }
            #if DEBUG
            DebugRun.stallPress()
            #endif
            let heard = await voice.pressDown(as: .chat)
            speaker.microphoneOpened(counted: opens)
            guard let heard else {
                // Nil is a session begun or a press refused, and only the chat holding the
                // microphone (`owner`, which every refusal that begins no session clears), on a press that found it
                // closed, tells the two apart. The cue follows `VoiceInput`'s decision and never
                // makes it.
                if !drawn.open, voice.owner == .chat { speaker.earcons?.play(.listening) }
                return
            }
            // The press on the open microphone's waveform, which sends what it heard.
            if !dictating { speaker.sounded(release: heard) }
            speaker.sending(under: release)
            await send(heard)
        }
    }
}

/// What of the chat's column is the room the pane grows in.
enum ChatColumnRoom {
    /// What of a column `tall` is the pane's to grow in, with a line under the transcript and
    /// a card over the pane each taking its own height of it. A height that is not a number
    /// takes nothing.
    static func left(of tall: CGFloat, line: CGFloat, card: CGFloat) -> CGFloat {
        tall - (line.isFinite ? max(line, 0) : 0) - (card.isFinite ? max(card, 0) : 0)
    }
}

extension JumpToLatest {
    /// Off the scroll's own geometry. Its `visibleRect` is the scroll view's whole frame, which runs
    /// under the bar, the pane and the keyboard, so the insets that hold those come off it.
    static func shown(_ geometry: ScrollGeometry, screens: CGFloat) -> Bool {
        let insets = geometry.contentInsets
        return shown(content: geometry.contentSize.height, seenBottom: geometry.visibleRect.maxY - insets.bottom,
                     seen: geometry.visibleRect.height - insets.top - insets.bottom, screens: screens)
    }
}

/// The way back to the newest turn, while the chat offers it (`JumpToLatest`): a button over the bottom
/// of the transcript, drawn as the control that sends a turn again is, in the flanks' ink, pressed to scroll to its end. It
/// fades in and out, and comes and goes at once where motion is reduced.
struct WayBack: View {
    var shown: Bool
    var press: @MainActor () -> Void
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A stack that stays, so that there is something to animate the button's coming and going in.
        VStack(spacing: 0) {
            if shown {
                // The mark's room is what makes the button the 44 points a thumb needs.
                Button(action: press) { Image(systemName: look.composer.flank.jump).frame(width: 26, height: 26) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .tint(look.composer.flank.ink)
                    // The turns scroll behind it, and its own fill lets them through.
                    .background(Color(.systemBackground), in: Circle())
                    .accessibilityLabel("Jump to the newest message")
                    .accessibilityIdentifier("chat-jump")
                    .mascotObstacle()
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
        .animation(JumpToLatest.moves(reduceMotion: reduceMotion) ? .easeInOut(duration: look.composer.duration) : nil,
                   value: shown)
    }
}

/// The chat's column: the transcript with a line under it, and the pane as a bar under both
/// with a card over it. It measures the room the pane has to grow in and hands it to the pane.
struct ChatColumn<Transcript: View, Over: View, Line: View, Card: View, Pane: View>: View {
    /// Whether the keyboard is on the screen, when the card is not drawn: with the keyboard up
    /// the column has room for the transcript, the line and the pane and for no more, and an
    /// offer nobody answered is still there when the keyboard goes down.
    var keyboard: Bool
    @ViewBuilder var transcript: Transcript
    /// What is drawn over the bottom of the transcript, in the middle of it and above all that stands
    /// under it, or nothing: the way back to the newest turn. It takes no room, so its coming and
    /// going moves no turn.
    @ViewBuilder var over: Over
    /// What stands over the pane, or nothing: a turn to send or ask again.
    @ViewBuilder var line: Line
    /// What stands over the pane while the keyboard is down, or nothing: the memory's offer.
    @ViewBuilder var card: Card
    /// The pane, given the room it has to grow in.
    @ViewBuilder var pane: (CGFloat?) -> Pane

    @State private var lineTall: CGFloat = 0
    @State private var cardTall: CGFloat = 0

    var body: some View {
        // The room the pane has to grow in is this column's: from under the navigation bar to
        // the keyboard, less the line's and the card's heights. It is read from what the column
        // is offered and not from what it is laid out at, since a pane that outgrew the column
        // would push the column's own edges out and be measured as room.
        GeometryReader { column in
            transcript
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Inside the inset below, so it stands on whatever the inset holds.
                .overlay(alignment: .bottom) { over }
                // The composer is a bar under the transcript, and the inset is the whole of its
                // declaration: the transcript scrolls under it while there is more to scroll, and
                // at rest the last turn stops above it. What says whether anything is behind the
                // pane is the presence, and not the modifier. The line is in the inset with it and not
                // under the transcript: a scroll view made shorter by a line that comes while the
                // keyboard is up can lose its room for the keyboard, and the last turn is behind it.
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 0) {
                        // A stack of its own, so that a line taken away is measured as no height and
                        // not left at its last.
                        VStack(spacing: 0) { line }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lineTall = $0 }
                        VStack(spacing: 0) { if !keyboard { card } }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardTall = $0 }
                        pane(ChatColumnRoom.left(of: column.size.height, line: lineTall, card: cardTall))
                    }
                }
        }
    }
}
#endif
