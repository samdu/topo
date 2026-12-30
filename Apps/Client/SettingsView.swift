#if os(iOS)
import SwiftUI
import TopoAuth
import TopoTurn

/// What the badge opens: where Topo sits, the vocabulary, the memory, the connections, the
/// microphone's noise suppression, the voice's temperature, the open microphone's wait, the clear
/// of the compiled models, the diagnostics, the acknowledgements, and the way out.
struct SettingsView: View {
    /// The way out, handed down from the chat because that is where the five things it ends are.
    let signOut: SignOut
    @Environment(\.dismiss) private var dismiss
    @Environment(\.look) private var look
    @Environment(\.thingsFitBesideChat) private var thingsFitBesideChat
    @State private var showDiagnostics = false
    @State private var showAbout = false
    @State private var showVocabulary = false
    @State private var showMemory = false
    @State private var showConnections = false
    @State private var showContext = false
    @AppStorage(NoiseSuppression.key) private var noiseSuppression = true
    @AppStorage(WorkingSounds.key) private var workingSounds = WorkingSounds.standard.rawValue
    @AppStorage(EarconsSetting.key) private var earcons = true
    @AppStorage(VoiceTemperature.key) private var voiceTemperature = VoiceTemperature.standard
    @AppStorage(VoiceSpeed.key) private var voiceSpeed = VoiceSpeed.standard
    @AppStorage(QuietWait.key) private var quietWait = QuietWait.standard
    @AppStorage(CompileCache.requested) private var clearRequested = false

    /// The toggle's identifier, for the UI suite.
    static let noiseSuppression = "settings-noise-suppression"
    static let workingSounds = "settings-working-sounds"
    static let earcons = "settings-earcons"
    /// The slider's identifier, for the UI suite.
    static let voiceTemperature = "settings-voice-temperature"
    static let voiceSpeed = "settings-voice-speed"
    /// The stepper's identifier, for the UI suite.
    static let quietWait = "settings-quiet-wait"
    static let chatSide = "settings-chat-side"
    /// The clear button's identifier, for the UI suite, which finds it whichever label it wears.
    static let clearCompiled = "settings-clear-compiled"

    var body: some View {
        NavigationStack {
            Form {
                // First: where Topo sits, and the Reset for this device's hand on the look.
                PlacementSection()
                if thingsFitBesideChat {
                    Section {
                        Picker("Chat sits", selection: Binding(get: { ThingsDesk.shared.chatFirst }, set: { ThingsDesk.shared.chatFirst = $0 })) {
                            Text("On the left").tag(true)
                            Text("On the right").tag(false)
                        }
                        .accessibilityIdentifier(SettingsView.chatSide)
                    } footer: {
                        Text("Which side the chat is on beside the Things. Drag the handle between them to give one more room, and tap it twice to put it back. With the screen upright on a folding iPhone the chat is always below. Kept on this device.")
                    }
                }
                // One row each, named for what is behind it, so no heading says it again.
                #if os(iOS)
                ScreenShareSection()
                #endif
                Section {
                    Button("Vocabulary") { showVocabulary = true }
                    Button("Memory") { showMemory = true }
                    Button("Connections") { showConnections = true }
                    Button("Context") { showContext = true }
                }
                Section {
                    Toggle("Noise suppression", isOn: $noiseSuppression)
                        .accessibilityIdentifier(SettingsView.noiseSuppression)
                } footer: {
                    Text("Cleans up the microphone before Topo hears it: for a bus, a street, a room with music. While it is on, Topo's voice is quieter on the phone's speaker; headphones are unaffected. Applies from the next press. Kept on this device.")
                }
                Section {
                    // The mode as the sounds read it, so one kept that is not a mode shows as the standard.
                    Picker("While Topo works", selection: Binding(get: { WorkingSounds.Mode(rawValue: workingSounds) ?? WorkingSounds.standard },
                                                                 set: { workingSounds = $0.rawValue })) {
                        ForEach(WorkingSounds.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier(SettingsView.workingSounds)
                } footer: {
                    Text("What a spoken turn sounds like while Topo works on it: a short tone as Topo searches, runs a command or writes, and under Sounds a soft bed whenever Topo is not speaking, until the reply has been read. Only while a spoken turn is waited for. With the phone locked or Topo behind another app, Sounds keeps the phone awake for as long as Topo is working on the answer (fifteen minutes at most); under Receipts or Off an answer to a held press is waited for two minutes at most, and one slower than that is read when you come back. An open-mic conversation keeps the phone awake as long as it lasts. Kept on this device.")
                }
                Section {
                    Toggle("Earcons", isOn: $earcons)
                        .accessibilityIdentifier(SettingsView.earcons)
                } footer: {
                    Text("A short tone as the microphone opens, as your words go, as a reply read aloud ends, and when a spoken turn fails. Kept on this device.")
                }
                Section {
                    // The value as the voice reads it, so one kept out of range shows as the
                    // standard it speaks at.
                    let worn = VoiceTemperature.judged(voiceTemperature) ?? VoiceTemperature.standard
                    LabeledContent("Voice temperature", value: VoiceTemperature.said(worn))
                    Slider(
                        value: Binding(get: { worn }, set: { voiceTemperature = $0 }),
                        in: VoiceTemperature.range, step: VoiceTemperature.step)
                        .accessibilityIdentifier(SettingsView.voiceTemperature)
                        .accessibilityLabel("Voice temperature")
                } footer: {
                    Text("How much chance Topo's voice is drawn with: lower is steadier, higher livelier. \(VoiceTemperature.said(VoiceTemperature.standard)) unless changed. Applies from the next reply. Kept on this device.")
                }
                Section {
                    // The value as the play queue reads it, so one kept out of range shows as the
                    // standard it plays at.
                    let pace = VoiceSpeed.judged(voiceSpeed) ?? VoiceSpeed.standard
                    LabeledContent("Voice speed", value: "\(VoiceSpeed.said(pace))×")
                    Slider(
                        value: Binding(get: { pace }, set: { voiceSpeed = $0 }),
                        in: VoiceSpeed.range, step: VoiceSpeed.step)
                        .accessibilityIdentifier(SettingsView.voiceSpeed)
                        .accessibilityLabel("Voice speed")
                } footer: {
                    Text("How fast Topo's voice is heard, its pitch kept. \(VoiceSpeed.said(VoiceSpeed.standard))× unless changed. Applies from the next words read aloud. Kept on this device.")
                }
                Section {
                    // The value as the rule reads it, so one kept out of range shows as the
                    // standard it waits for; each step is judged to a tenth, so the stepper's sums
                    // cannot drift past the end of the range.
                    let waits = QuietWait.judged(quietWait) ?? QuietWait.standard
                    Stepper("Open mic waits \(QuietWait.said(waits)) s",
                            value: Binding(get: { waits }, set: { quietWait = QuietWait.judged($0) ?? waits }),
                            in: QuietWait.range, step: QuietWait.step)
                        .accessibilityIdentifier(SettingsView.quietWait)
                } footer: {
                    Text("How long a pause has to be before Topo may decide you have finished, in a conversation with the open microphone. Topo still waits through a pause that sounds unfinished, up to 4 s. \(QuietWait.said(QuietWait.standard)) s unless changed. Kept on this device.")
                }
                Section {
                    Button(clearRequested ? "Clears at the next launch" : "Clear compiled model cache") {
                        clearRequested = true
                    }
                    .disabled(clearRequested)
                    .accessibilityIdentifier(SettingsView.clearCompiled)
                } footer: {
                    Text("What the ear and the voice were compiled to for the Neural Engine, kept across updates. A tap clears it at the next launch, which then compiles them again, the ear taking half a minute or so.")
                }
                Section {
                    Button("Diagnostics") { showDiagnostics = true }
                    Button("About Topo") { showAbout = true }
                }
                Section {
                    Button("Sign out", role: .destructive) { Task { await signOut.act() } }
                }
                #if DEBUG
                // Last, and a debug build's alone: the sliders.
                TuningSection()
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showDiagnostics) { DiagnosticsView() }
            .sheet(isPresented: $showAbout) { AboutView() }
            .sheet(isPresented: $showVocabulary) { VocabularyView() }
            .sheet(isPresented: $showMemory) { MemoryView() }
            .sheet(isPresented: $showConnections) { ConnectionsView() }
            .sheet(isPresented: $showContext) { ContextView() }
        }
        .tint(look.settings.tint)
    }
}

/// The context's sheet, behind its row in the settings.
struct ContextView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { ContextSection() }
                .navigationTitle("Context")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The mind's context: how full it is, when Claude Code compacts it by itself, and compacting it
/// now. The rows are the form's own controls.
struct ContextSection: View {
    @Environment(Harness.self) private var harness
    @AppStorage(Compaction.key) private var kept = 0

    var body: some View {
        Section {
            LabeledContent("Context", value: Self.fill(context: harness.context, window: harness.window))
                .accessibilityIdentifier("context-fill")
            Picker("Compact at", selection: Binding(get: { Compaction.Setting(kept: kept).kept },
                                                    set: { harness.compaction = Compaction.Setting(kept: $0) })) {
                ForEach(Self.stops(kept: kept), id: \.self) { Text(Self.title($0)).tag($0) }
            }
            .accessibilityIdentifier("context-compact-at")
            Button(harness.compacting ? "Compacting…" : "Compact now") { harness.compact() }
                .disabled(harness.guest == nil || harness.compacting || harness.leaving > 0)
                .accessibilityIdentifier("context-compact-now")
            if let last = harness.lastCompaction {
                LabeledContent("Last compaction", value: last)
                    .accessibilityIdentifier("context-last-compaction")
            }
        } footer: {
            Text("Topo's context is summarised when it fills to this share of the model's window. Automatic is Claude Code's own.")
        }
        MessageThreadsSection()
    }

    /// What the picker offers, as `Compaction.Setting.kept`: Automatic, half to 95% in fives, and
    /// the kept value where it is none of those (one the mind set with `topo context`).
    static func stops(kept: Int) -> [Int] {
        let offered = [0] + Array(stride(from: 50, through: 95, by: 5))
        let kept = Compaction.Setting(kept: kept).kept
        return offered.contains(kept) ? offered : [0] + (offered.dropFirst() + [kept]).sorted()
    }

    static func title(_ kept: Int) -> String { kept == 0 ? "Automatic" : "\(kept)%" }

    static func fill(context: Int?, window: Int?) -> String {
        func thousands(_ tokens: Int) -> String { "\((tokens + 500) / 1000)k" }
        guard let context else { return "not known yet" }
        return window.map { "\(thousands(context)) of \(thousands($0))" } ?? thousands(context)
    }
}

/// Message threads: on, each request carries only what is new and the conversation is held on
/// Anthropic's side between requests. Off is the way back from any name the mind set, since a
/// launch with it off sets no variable at all.
struct MessageThreadsSection: View {
    @Environment(Harness.self) private var harness
    @AppStorage(MessageThreads.key) private var on = true
    @AppStorage(MessageThreads.variableKey) private var variable = MessageThreads.defaultVariable

    var body: some View {
        Section {
            Toggle("Message threads", isOn: Binding(get: { on }, set: { harness.threads.on = $0 }))
                .accessibilityIdentifier("context-threads")
            if MessageThreads.Setting(on: on, variable: variable).variable != MessageThreads.defaultVariable {
                LabeledContent("Asked for with", value: MessageThreads.Setting(on: on, variable: variable).variable)
                    .accessibilityIdentifier("context-threads-variable")
                Button("Use Claude Code's own name") { harness.threads.variable = MessageThreads.defaultVariable }
                    .accessibilityIdentifier("context-threads-reset")
            }
        } footer: {
            Text("On, each request sends only what is new, which is quicker on a slow connection. The conversation is then held on Anthropic's servers, encrypted in memory, for up to an hour after its last request; it cannot be deleted sooner, and it is outside zero data retention. \(MessageThreads.alsoSent) \(MessageThreads.whenOff) Off asks for no threads, whatever name Topo set.")
        }
    }
}

/// Letting go of the login, which is several things and not one. It is a value rather than a block
/// in the button so that what it ends, and the order it ends them in, is something a test can
/// read: a call left out here is a reply still being read, or a memory still on disk, for an
/// account the app has just let go of.
struct SignOut {
    /// The login's epoch moves first (`LoginLife`), so work that checks it and lands from here
    /// on, while the harness below is waited on included, finds it gone and drops itself.
    var moveEpoch: @MainActor () -> Void
    /// The reply in the ear goes with the login: one still being read would otherwise carry on,
    /// holding the process open.
    var stopSpeaking: @MainActor () -> Void
    /// What was shared from another app and not yet sent, and the door a share comes in by. Before
    /// the harness, which is waited for: a share put on the line while it forgets would be a turn
    /// of the login that just ended, kept in the outbox for the next.
    var forgetShares: @MainActor () -> Void
    /// The transcript, the outbox and the spoken marks, the turn and the pass in flight, and what
    /// the guest kept of the conversation. Awaited, so the guest's session and the bridge's ledger
    /// are gone before the login is.
    var forgetHarness: @MainActor () async -> Void
    /// The memory is the person's and stays in their iCloud; the copy of it on this phone goes
    /// with the login.
    var forgetMemory: @MainActor () -> Void
    /// What features registered to end with the login (`LoginLife.onEnd`), started just before the
    /// surfaces go, with the epoch moved once more for work begun since the first step.
    var runTeardowns: @MainActor () -> Void
    /// The widgets' documents, images and pending taps, and every timeline read again at once, so
    /// no lock screen keeps the conversation of an account the phone no longer has.
    var forgetSurfaces: @MainActor () -> Void
    /// The connections (GitHub): a phone with no login holds none of its person's tokens. Before
    /// the login, so a connect still in flight is stopped while there is an account it was for.
    var forgetConnections: @MainActor () -> Void
    /// The tokens, last, so nothing above it runs without an account to run against.
    var forgetLogin: @MainActor () -> Void

    @MainActor func act() async {
        moveEpoch()
        stopSpeaking()
        forgetShares()
        await forgetHarness()
        forgetMemory()
        runTeardowns()
        forgetSurfaces()
        forgetConnections()
        forgetLogin()
    }
}

/// The far end of a takeover: another device wrote this one's role as viewer. A value for the same
/// reason `SignOut` is one, since what it ends is the login and everything held under it.
///
/// No step has a default, so a caller that leaves one out does not compile.
struct Takeover {
    /// The login's epoch, first, as at a sign-out.
    var moveEpoch: @MainActor () -> Void
    /// What was shared and not yet sent goes, and its door shuts, before anything is waited for.
    var forgetShares: @MainActor () -> Void
    /// What was waiting goes into the log first, while the chat and its task still stand.
    var demoteHarness: @MainActor () async -> Void
    /// Then the role flips.
    var acceptDemotion: @MainActor () -> Void
    /// The login goes, so the reply being read goes with it, as at a sign-out.
    var stopSpeaking: @MainActor () -> Void
    /// A viewer holds no login and keeps no memory.
    var forgetMemory: @MainActor () -> Void
    /// What features registered to end with the login, just before the surfaces go.
    var runTeardowns: @MainActor () -> Void
    /// Nor the widgets and controls the mind wrote, which would go on drawing and running.
    var forgetSurfaces: @MainActor () -> Void
    /// Nor any of its person's connections, and a connect in flight saves nothing after this.
    var forgetConnections: @MainActor () -> Void
    /// The tokens, last.
    var forgetLogin: @MainActor () -> Void

    @MainActor func act() async {
        moveEpoch()
        forgetShares()
        await demoteHarness()
        acceptDemotion()
        stopSpeaking()
        forgetMemory()
        runTeardowns()
        forgetSurfaces()
        forgetConnections()
        forgetLogin()
    }
}

/// A phone that finds itself a viewer at launch — the keychain outlives a delete of the app while
/// the lease or the role record names another device or says viewer, and a demotion decided at launch leaves an outbox on disk. What was waiting
/// goes into the log as a limb's turns and the login and the memory go; the surfaces and a
/// connection's token go whether or not there was a login, since the app group and the keychain
/// item are their own and outlive one. The epoch moves whether or not there was a login, and the
/// registered teardowns run unless the login's end has run them already: at a launch nothing has,
/// while the arrival a takeover's role change brings about follows the takeover's own teardowns.
struct ViewerArrival {
    var moveEpoch: @MainActor () -> Void
    var forgetShares: @MainActor () -> Void
    var holdsLogin: @MainActor () -> Bool
    var demoteHarness: @MainActor () async -> Void
    var forgetMemory: @MainActor () -> Void
    /// Whether the login's end has yet to run its teardowns (`LoginLife.standing`).
    var loginStands: @MainActor () -> Bool
    var runTeardowns: @MainActor () -> Void
    var forgetSurfaces: @MainActor () -> Void
    var forgetConnections: @MainActor () -> Void
    var forgetLogin: @MainActor () -> Void

    @MainActor func act() async {
        moveEpoch()
        forgetShares()
        let held = holdsLogin()
        if held {
            await demoteHarness()
            forgetMemory()
        }
        if loginStands() { runTeardowns() }
        forgetSurfaces()
        forgetConnections()
        if held { forgetLogin() }
    }
}
#endif
