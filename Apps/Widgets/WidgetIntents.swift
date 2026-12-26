import AppIntents
import Foundation
import TopoIdentity
import WidgetKit

/// What a control on one of the mind's widgets hands on when it is tapped, compiled into the app
/// and the extension alike so the widget can name them and the app can run them.
///
/// Separate types, because whether an intent brings the app forward, and whether it asks for the
/// phone to be unlocked, are static properties of its type: a `turn` has to open Topo, a `run`
/// must not, and a sensitive run asks for unlock (`WidgetUnlockedRunIntent`).
///
/// A `run` is a `LiveActivityIntent` because that is what runs in the app's process rather than
/// the extension's, with the app launched into the background if it is not running, and the app
/// is where the tool table, HomeKit's manager and EventKit's store are. Measured on the simulator
/// (the ledger's first ruling): a plain `AppIntent` from a widget runs in the extension, and
/// `ForegroundContinuableIntent` is unavailable in an extension at all.
#if os(watchOS)
/// What a tap on the watch's widgets hands on. The watch runs no widget intent in the app without
/// bringing it forward (`LiveActivityIntent` is not on watchOS), so both of these open `TopoWatch`.
enum WatchIntents {
    /// Set by `TopoWatchApp` at launch: puts what the cue intent recorded on the line.
    @MainActor static var drain: (@MainActor () async -> Void)?
}

/// A `turn` control on the watch: records the cue in the watch's group under a nonce minted here
/// and brings Topo forward, whose drain sends it (`WatchCues`).
struct WatchCueIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell Topo"
    static let openAppWhenRun = true
    static let isDiscoverable = false

    @Parameter(title: "Slot") var slot: String
    @Parameter(title: "Control") var control: String
    @Parameter(title: "Revision") var revision: Int
    @Parameter(title: "Turning on") var turningOn: Bool?

    init() {}

    init(slot: String, control: String, revision: Int, turningOn: Bool? = nil) {
        self.slot = slot
        self.control = control
        self.revision = revision
        self.turningOn = turningOn
    }

    func cue(nonce: String = UUID().uuidString, at time: Date = Date()) -> SurfaceStore.Cue {
        SurfaceStore.Cue(nonce: nonce, slot: slot, id: control, revision: revision, turningOn: turningOn, time: time)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let store = SurfaceStore.shared() { _ = try store.recordCue(cue()) }
        // The intent returns once the cue is recorded and the app is coming forward: the drain,
        // and the turn it sends, run on without holding the intent open.
        if let drain = WatchIntents.drain { Task { await drain() } }
        return .result()
    }
}

/// Every other control on the watch: opens Topo, and nothing else.
struct WatchOpenIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Topo"
    static let openAppWhenRun = true
    static let isDiscoverable = false

    init() {}

    func perform() async throws -> some IntentResult { .result() }
}
#else
enum WidgetIntents {
    /// What a tap does in the app, set by `TopoApp` at launch, which the system finishes before an
    /// intent it launched the app for runs. Nil in the extension, which never runs either intent.
    @MainActor static var handler: (any WidgetTapHandler)?
}

/// The app's side of a tap.
@MainActor
protocol WidgetTapHandler: AnyObject {
    /// A `turn` control's tap, recorded in the app group under its nonce (`recorded`, false where
    /// the process has no app group): put what is pending on the line.
    func cued(_ cue: SurfaceStore.Cue, recorded: Bool) async
    /// A `run`, `request` or `url` control's tap: judge the revision, run the call or the request,
    /// record the status, or answer the URL to open. `unlocked` is a tap the system authenticated
    /// (`WidgetUnlockedRunIntent`), or one made again in front; `inFront` is a tap made again with
    /// Topo in front, where a permission can be asked for.
    func run(slot: String, control: String, revision: Int, turningOn: Bool?, unlocked: Bool, inFront: Bool) async -> TapOutcome
    /// A placed control's tap on control slot `slot` (`button-3`), drawn at `revision`; a
    /// toggle's carries the state asked for. What it does is the slot's document's at that
    /// revision. Answers where Topo is to be.
    func controlTapped(slot: String, revision: Int, turningOn: Bool?, inFront: Bool) async -> TapOutcome
    /// Opens a `url` action's URL, with Topo in front.
    func open(_ url: URL) async
}

/// Where a tap leaves Topo: in the background (a `run` or a `request` done), in front (a turn, an
/// `open` or a signed-out phone's tap), in front and then tapped again there (`again`: the tap
/// needs the phone unlocked, or a permission asked for, which only an app in front can do), or in
/// front to open a URL.
enum TapOutcome: Sendable, Equatable {
    case background, foreground, again
    case open(URL)
}

/// Carries a tap's outcome out for an intent: continuing in the foreground where it says so (on a
/// locked phone the system asks for Face ID or the passcode first), tapping again in front for
/// `again`, and opening a URL once Topo is in front.
@MainActor
func settle<Intent: AppIntent>(_ intent: Intent, _ tap: @MainActor (_ inFront: Bool) async -> TapOutcome) async throws {
    var outcome = await tap(false)
    guard outcome != .background else { return }
    try await intent.continueInForeground(alwaysConfirm: false)
    if outcome == .again { outcome = await tap(true) }
    if case .open(let url) = outcome { await WidgetIntents.handler?.open(url) }
}

/// A placed Topo Button's tap. One intent type serves every action, because a control's template
/// takes one intent type whatever its value (`ControlWidgetTemplateBuilder` has no `if`): the app
/// reads what the tap does from the slot's document at the revision the value carried. A
/// `LiveActivityIntent`, so it runs in the app's process, launched into the background when it is
/// not running (measured from Control Center, backgrounded and killed); it continues
/// in the foreground when the app answers so, with no prompt. It keeps the default
/// authentication policy, since the template takes this one type for every slot: a press whose
/// document needs unlock (`ControlDocument.needsUnlock`) continues in the foreground before it
/// runs, which on a locked phone asks for Face ID or the passcode.
struct ControlButtonIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Press Topo's button"
    static let isDiscoverable = false
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Slot") var slot: String
    @Parameter(title: "Revision") var revision: Int

    init() {}

    init(slot: String, revision: Int) {
        self.slot = slot
        self.revision = revision
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await settle(self) { inFront in
            await WidgetIntents.handler?.controlTapped(slot: slot, revision: revision, turningOn: nil, inFront: inFront) ?? .foreground
        }
        return .result()
    }
}

/// A placed Topo Toggle's tap: `ControlButtonIntent`'s, with the state the person asked for,
/// which the system sets as `value` having already drawn it.
struct ControlToggleIntent: SetValueIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Switch Topo's toggle"
    static let isDiscoverable = false
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Slot") var slot: String
    @Parameter(title: "Revision") var revision: Int
    @Parameter(title: "On") var value: Bool

    init() {}

    init(slot: String, revision: Int) {
        self.slot = slot
        self.revision = revision
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await settle(self) { inFront in
            await WidgetIntents.handler?.controlTapped(slot: slot, revision: revision, turningOn: value, inFront: inFront) ?? .foreground
        }
        return .result()
    }
}

/// A `turn` control: records the cue in the app group under a nonce minted here and brings Topo
/// forward, where the drain puts it on the line (`WidgetCues`).
struct WidgetCueIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell Topo"
    static let openAppWhenRun = true
    static let isDiscoverable = false

    @Parameter(title: "Slot") var slot: String
    @Parameter(title: "Control") var control: String
    @Parameter(title: "Revision") var revision: Int
    @Parameter(title: "Turning on") var turningOn: Bool?

    init() {}

    init(slot: String, control: String, revision: Int, turningOn: Bool? = nil) {
        self.slot = slot
        self.control = control
        self.revision = revision
        self.turningOn = turningOn
    }

    /// The cue this tap records: which control, at which revision, and never words:
    /// an activity's are the store's to read (`SurfaceStore.recordCue`).
    func cue(nonce: String = UUID().uuidString, at time: Date = Date()) -> SurfaceStore.Cue {
        SurfaceStore.Cue(nonce: nonce, slot: slot, id: control, revision: revision, turningOn: turningOn, time: time)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let cue = cue()
        var recorded = false
        if let store = SurfaceStore.shared() {
            recorded = try store.recordCue(cue)
        }
        await WidgetIntents.handler?.cued(cue, recorded: recorded)
        return .result()
    }
}

/// A `run`, `request` or `url` control: any one `topo` call or one HTTP request, run in the app
/// with no turn, or a URL opened with Topo in front. A run that needs a permission never asked
/// for continues in the foreground and runs again there, where the prompt can show.
struct WidgetRunIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Run Topo's control"
    static let isDiscoverable = false
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Slot") var slot: String
    @Parameter(title: "Control") var control: String
    @Parameter(title: "Revision") var revision: Int
    @Parameter(title: "Turning on") var turningOn: Bool?

    init() {}

    init(slot: String, control: String, revision: Int, turningOn: Bool? = nil) {
        self.slot = slot
        self.control = control
        self.revision = revision
        self.turningOn = turningOn
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await settle(self) { inFront in
            await WidgetIntents.handler?.run(slot: slot, control: control, revision: revision, turningOn: turningOn,
                                             unlocked: false, inFront: inFront) ?? .foreground
        }
        return .result()
    }
}

/// `WidgetRunIntent` for a control whose tap needs the phone unlocked (`WidgetControl.unlock`):
/// the system asks for Face ID or the passcode before it runs, which it does only for a phone
/// that is locked. The policy is a static property of an intent's type, so this is a type of its
/// own, and the widget draws it in place of the other for such a control.
struct WidgetUnlockedRunIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Run Topo's control"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    @Parameter(title: "Slot") var slot: String
    @Parameter(title: "Control") var control: String
    @Parameter(title: "Revision") var revision: Int
    @Parameter(title: "Turning on") var turningOn: Bool?

    init() {}

    init(slot: String, control: String, revision: Int, turningOn: Bool? = nil) {
        self.slot = slot
        self.control = control
        self.revision = revision
        self.turningOn = turningOn
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await settle(self) { inFront in
            await WidgetIntents.handler?.run(slot: slot, control: control, revision: revision, turningOn: turningOn,
                                             unlocked: true, inFront: inFront) ?? .foreground
        }
        return .result()
    }
}
#endif

/// The URLs the widgets hand Topo (the scheme is the identity's, `topo-test` in Topo Test):
/// `topo://open` for any control that opens Topo, and for a `link` or the whole widget's `tap`,
/// which carry a URL and no intent, `topo://cue?…` for a turn and `topo://open?…` for a `url`.
/// The last two name a slot, a control and a revision, never the words or the address, which are
/// the slot's document's.
enum WidgetURL {
    static let scheme = TopoIdentity.current.scheme
    static let open = URL(string: "\(scheme)://open")!

    static func cue(slot: String, control: String, revision: Int) -> URL {
        naming("cue", slot: slot, control: control, revision: revision)
    }

    /// For a `url` action: Topo comes forward, and opens the address the document holds.
    static func opening(slot: String, control: String, revision: Int) -> URL {
        naming("open", slot: slot, control: control, revision: revision)
    }

    /// The whole widget's link, for its document's `tap`; nil for an action a link cannot carry.
    static func whole(_ action: WidgetAction, slot: String, revision: Int) -> URL? {
        switch action {
        case .open: open
        case .turn: cue(slot: slot, control: WidgetDocument.wholeTap, revision: revision)
        case .url: opening(slot: slot, control: WidgetDocument.wholeTap, revision: revision)
        case .run, .request: nil
        }
    }

    private static func naming(_ host: String, slot: String, control: String, revision: Int) -> URL {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        parts.queryItems = [URLQueryItem(name: "slot", value: slot), URLQueryItem(name: "control", value: control),
                            URLQueryItem(name: "revision", value: String(revision))]
        return parts.url!
    }

    /// The cue a `topo://cue` URL carries, under a nonce minted as it is read. Anything else the
    /// URL carries is ignored: the words are the document's.
    static func cue(from url: URL, nonce: String = UUID().uuidString, at time: Date = Date()) -> SurfaceStore.Cue? {
        named("cue", by: url).map {
            SurfaceStore.Cue(nonce: nonce, slot: $0.slot, id: $0.control, revision: $0.revision, time: time)
        }
    }

    /// The control a `topo://open?…` URL names; nil for a bare `topo://open`. An address the URL
    /// carries is ignored, since any page may open one.
    static func opened(from url: URL) -> (slot: String, control: String, revision: Int)? {
        named("open", by: url)
    }

    private static func named(_ host: String, by url: URL) -> (slot: String, control: String, revision: Int)? {
        guard url.scheme == scheme, url.host == host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let slot = value("slot"), let control = value("control"),
              let revision = value("revision").flatMap(Int.init) else { return nil }
        return (slot, control, revision)
    }
}

/// The one thing a placed widget is configured with: which of the mind's slots it shows.
struct SurfaceConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Topo"
    static let description = IntentDescription("Which of Topo's widgets this one shows.")

    @Parameter(title: "Widget", optionsProvider: SlotOptions())
    var slot: String?

    init() {}

    init(slot: String) {
        self.slot = slot
    }
}

/// The options as the person places a widget: the app's default first, listed as "Topo", then the
/// slots in the app group. The default is always there, so the picker has an option when the group
/// holds no slot (none written yet, or a copy emptied or not readable just now), and a widget
/// placed on it draws what an unpicked one does and keeps a value the list still offers.
struct SlotOptions: DynamicOptionsProvider {
    func results() async throws -> IntentItemCollection<String> {
        let items = Self.entries(SurfaceStore.shared()).map { IntentItem<String>($0.slot, title: LocalizedStringResource(stringLiteral: $0.title)) }
        return IntentItemCollection(sections: [IntentItemSection(items: items)])
    }

    /// Each option's stored value and the title it is listed under.
    static func entries(_ store: SurfaceStore?) -> [(slot: String, title: String)] {
        [(SurfaceStore.defaultSlot, "Topo")] + (store?.slots() ?? []).map { ($0, $0) }
    }
}

extension WidgetFamilyName {
    init(_ family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .systemSmall
        case .systemMedium: self = .systemMedium
        case .systemLarge: self = .systemLarge
        case .systemExtraLarge: self = .systemExtraLarge
        case .accessoryCircular: self = .accessoryCircular
        case .accessoryRectangular: self = .accessoryRectangular
        case .accessoryInline: self = .accessoryInline
        #if os(watchOS)
        case .accessoryCorner: self = .accessoryCorner
        #endif
        default: self = .default
        }
    }
}
